import Foundation

// Brand table styling via EXPLICIT per-cell fills + a:tcPr padding + the Phase-1
// text path — no tableStyles.xml part, so it stays lossless, byte-deterministic,
// and repair-free. Colors/spacing resolve from DeckStyle, matching the deck's
// brand. Trade-off (intended for a brand-locked authoring tool): explicit fills
// don't auto-recolor when a user later edits the theme in PowerPoint.

private struct PreparedCellStyle {
    enum TrackingAction {
        case clear
        case set(String)
        case preserve
    }

    static let fillChoiceNameSet = Set(Fill.choiceNames)
    static let tcPrFillSuccessors = ["a:headers", "a:extLst"]
    private static let txBodySuccessors = ["a:tcPr"]
    private static let runTextSuccessors = ["a:t"]
    private static let lnSpcSuccessors = OOXMLSchema.childSuccessors["a:pPr"]?["a:lnSpc"] ?? []
    private static let latinSuccessors = OOXMLSchema.childSuccessors["a:rPr"]?["a:latin"] ?? []
    private static let solidFillSuccessors = OOXMLSchema.childSuccessors["a:rPr"]?["a:solidFill"] ?? []

    let fillHex: String
    let anchorValue: String
    let alignValue: String
    let lineSpacingValue: String?
    let fontName: String
    let fontSizeValue: String?
    let boldValue: String?
    let textColorHex: String
    let tracking: TrackingAction

    init(fill: Color, textStyle: TextStyle, align: TextAlignment, anchor: VerticalAnchor) {
        fillHex = fill.hex
        anchorValue = anchor.rawValue
        alignValue = align.rawValue
        if textStyle.lineHeight.isFinite {
            let clamped = Swift.min(Swift.max(textStyle.lineHeight, 0.0), 132.0)
            let val = Swift.min(Swift.max(Int((clamped * 100_000).rounded()), 0), 13_200_000)
            lineSpacingValue = String(val)
        } else {
            lineSpacingValue = nil
        }
        fontName = textStyle.font
        if textStyle.sizePt.isFinite {
            let clamped = Swift.min(Swift.max(textStyle.sizePt, 1.0), 4000.0)
            let val = Swift.min(Swift.max(Int((clamped * 100).rounded()), 100), 400_000)
            fontSizeValue = String(val)
        } else {
            fontSizeValue = nil
        }
        boldValue = textStyle.bold ? "1" : nil
        textColorHex = textStyle.color.hex
        if textStyle.trackingPt == 0 {
            tracking = .clear
        } else if textStyle.trackingPt.isFinite {
            let clamped = Swift.min(Swift.max(textStyle.trackingPt, -4000.0), 4000.0)
            let val = Swift.min(Swift.max(Int((clamped * 100).rounded()), -400_000), 400_000)
            tracking = .set(String(val))
        } else {
            tracking = .preserve
        }
    }

    func apply(to tc: XML.Element) {
        let pr = tc.getOrAddChild("a:tcPr")
        pr.children.removeAll {
            if case .element(let child) = $0 { return Self.fillChoiceNameSet.contains(child.name) }
            return false
        }
        let fill = XML.Element("a:solidFill", children: [
            .element(XML.Element("a:srgbClr", attributes: [("val", fillHex)])),
        ])
        pr.insertChild(fill, beforeAnyOf: Self.tcPrFillSuccessors)
        pr[attribute: "anchor"] = anchorValue

        let txBody = tc.getOrAddChild("a:txBody", beforeAnyOf: Self.txBodySuccessors)
        for node in txBody.children {
            guard case .element(let p) = node, p.name == "a:p" else { continue }
            let pPr: XML.Element
            if let existing = p.firstChild(named: "a:pPr") {
                pPr = existing
            } else {
                pPr = XML.Element("a:pPr")
                p.children.insert(.element(pPr), at: 0)
            }
            pPr[attribute: "algn"] = alignValue
            if let lineSpacingValue {
                let lnSpc = pPr.getOrAddChild("a:lnSpc", beforeAnyOf: Self.lnSpcSuccessors)
                lnSpc.children.removeAll {
                    if case .element(let child) = $0 {
                        return child.name == "a:spcPct" || child.name == "a:spcPts"
                    }
                    return false
                }
                lnSpc.appendElement(XML.Element("a:spcPct", attributes: [("val", lineSpacingValue)]))
            }
            for child in p.children {
                guard case .element(let r) = child, r.name == "a:r" else { continue }
                let rPr: XML.Element
                if let existing = r.firstChild(named: "a:rPr") {
                    rPr = existing
                } else {
                    rPr = XML.Element("a:rPr", attributes: [("lang", "en-US"), ("dirty", "0")])
                    r.insertChild(rPr, beforeAnyOf: Self.runTextSuccessors)
                }
                rPr.removeChildren(named: "a:latin")
                rPr.insertChild(XML.Element("a:latin", attributes: [("typeface", fontName)]),
                                beforeAnyOf: Self.latinSuccessors)
                if let fontSizeValue { rPr[attribute: "sz"] = fontSizeValue }
                rPr[attribute: "b"] = boldValue
                rPr.children.removeAll {
                    if case .element(let element) = $0 { return Self.fillChoiceNameSet.contains(element.name) }
                    return false
                }
                let runFill = XML.Element("a:solidFill", children: [
                    .element(XML.Element("a:srgbClr", attributes: [("val", textColorHex)])),
                ])
                rPr.insertChild(runFill, beforeAnyOf: Self.solidFillSuccessors)
                switch tracking {
                case .clear: rPr[attribute: "spc"] = nil
                case .set(let value): rPr[attribute: "spc"] = value
                case .preserve: break
                }
            }
        }
    }
}

public extension Table {
    /// Style row 0 as a brand header: primary fill with auto-contrast text.
    /// Tolerant by contract: a cell `a:tblGrid` declares but the row does not
    /// have — which a table written elsewhere can be — is skipped, not an error.
    @discardableResult
    func header(style: DeckStyle, fill: Color? = nil, textColor: Color? = nil,
                role: TypeRole = .heading, align: TextAlignment = .left,
                anchor: VerticalAnchor = .middle) -> Table {
        clearBuiltInStyle()
        let colCount = columnCount
        guard colCount > 0 else { return self }
        var firstRow: XML.Element?
        for node in tbl.children {
            if case .element(let row) = node, row.name == "a:tr" {
                firstRow = row
                break
            }
        }
        guard let firstRow else { return self }
        let bg = fill ?? style.primary
        var ts = style.type(role)
        ts.color = textColor ?? style.textColor(on: bg)
        let prepared = PreparedCellStyle(fill: bg, textStyle: ts, align: align, anchor: anchor)
        // Bulk styling is tolerant of a ragged foreign row: a cell the grid
        // declares but the row does not have is skipped, not an error.
        var c = 0
        for node in firstRow.children {
            guard case .element(let tc) = node, tc.name == "a:tc" else { continue }
            if c >= colCount { break }
            prepared.apply(to: tc)
            c += 1
        }
        if c > 0 { part.markDirty() }
        return self
    }

    /// Alternate body-row fills (banded), auto-contrasting text per row, with an
    /// optional brand header row. Skips cells a ragged row does not have, as
    /// `header` does.
    @discardableResult
    func styleBanded(style: DeckStyle, header: Bool = true, band1: Color? = nil, band2: Color? = nil,
                     role: TypeRole = .body, align: TextAlignment = .left,
                     anchor: VerticalAnchor = .middle) -> Table {
        clearBuiltInStyle()
        let colCount = columnCount
        guard colCount > 0 else { return self }
        let headerPrepared: PreparedCellStyle?
        if header {
            let bg = style.primary
            var hts = style.type(.heading)
            hts.color = style.textColor(on: bg)
            headerPrepared = PreparedCellStyle(fill: bg, textStyle: hts, align: align, anchor: anchor)
        } else {
            headerPrepared = nil
        }
        let b1 = band1 ?? style.surface
        let b2 = band2 ?? style.primary.mixed(with: style.surface, amount: 0.90)
        var ts1 = style.type(role)
        ts1.color = style.textColor(on: b1)
        let band1Prepared = PreparedCellStyle(fill: b1, textStyle: ts1, align: align, anchor: anchor)
        var ts2 = style.type(role)
        ts2.color = style.textColor(on: b2)
        let band2Prepared = PreparedCellStyle(fill: b2, textStyle: ts2, align: align, anchor: anchor)

        var rowIndex = 0
        var band = 0
        var mutated = false
        for node in tbl.children {
            guard case .element(let tr) = node, tr.name == "a:tr" else { continue }
            let prepared: PreparedCellStyle
            if rowIndex == 0, let headerPrepared {
                prepared = headerPrepared
            } else {
                prepared = band % 2 == 0 ? band1Prepared : band2Prepared
                band += 1
            }
            var c = 0
            for child in tr.children {
                guard case .element(let tc) = child, tc.name == "a:tc" else { continue }
                if c >= colCount { break }
                prepared.apply(to: tc)
                c += 1
                mutated = true
            }
            rowIndex += 1
        }
        if mutated { part.markDirty() }
        return self
    }

    /// Uniform cell padding on every cell a row actually has.
    @discardableResult
    func cellPadding(_ inset: EMU) -> Table {
        cellPadding(left: inset, top: inset, right: inset, bottom: inset)
    }

    /// Per-edge cell padding on every cell a row actually has.
    @discardableResult
    func cellPadding(left: EMU, top: EMU, right: EMU, bottom: EMU) -> Table {
        let colCount = columnCount
        guard colCount > 0 else { return self }
        let marL = String(left.rawValue)
        let marT = String(top.rawValue)
        let marR = String(right.rawValue)
        let marB = String(bottom.rawValue)
        var mutated = false
        for node in tbl.children {
            guard case .element(let tr) = node, tr.name == "a:tr" else { continue }
            var c = 0
            for child in tr.children {
                guard case .element(let tc) = child, tc.name == "a:tc" else { continue }
                if c >= colCount { break }
                let pr = tc.getOrAddChild("a:tcPr")
                pr[attribute: "marL"] = marL
                pr[attribute: "marT"] = marT
                pr[attribute: "marR"] = marR
                pr[attribute: "marB"] = marB
                c += 1
                mutated = true
            }
        }
        if mutated { part.markDirty() }
        return self
    }
}

public extension TableCell {
    /// A solid-color fill (non-throwing convenience alongside `setFill(_:Fill)`),
    /// inserted in schema order (before a:headers/a:extLst).
    @discardableResult
    func setFill(_ color: Color) -> TableCell {
        let pr = tcPr
        pr.children.removeAll {
            if case .element(let child) = $0 { return PreparedCellStyle.fillChoiceNameSet.contains(child.name) }
            return false
        }
        let fill = XML.Element("a:solidFill")
        fill.appendElement(color.srgbElement())
        pr.insertChild(fill, beforeAnyOf: PreparedCellStyle.tcPrFillSuccessors)
        part.markDirty()
        return self
    }

    /// Cell padding as `a:tcPr` margin attributes.
    @discardableResult
    func setPadding(left: EMU, top: EMU, right: EMU, bottom: EMU) -> TableCell {
        let pr = tcPr
        pr[attribute: "marL"] = String(left.rawValue)
        pr[attribute: "marT"] = String(top.rawValue)
        pr[attribute: "marR"] = String(right.rawValue)
        pr[attribute: "marB"] = String(bottom.rawValue)
        part.markDirty()
        return self
    }

    /// Set the cell's text and apply a `TextStyle` to it.
    @discardableResult
    func setText(_ text: String, style: TextStyle, align: TextAlignment? = nil) -> TableCell {
        self.text = style.uppercase ? text.uppercased() : text
        return applyTextStyle(style, align: align)
    }

    /// Apply a `TextStyle` (font/size/bold/color/tracking/line-height) to every
    /// paragraph/run already in the cell.
    @discardableResult
    func applyTextStyle(_ style: TextStyle, align: TextAlignment? = nil) -> TableCell {
        for p in textFrame.paragraphs {
            if let align { p.alignment = align }
            p.apply(style)
        }
        part.markDirty()
        return self
    }

    /// Internal helper: set anchor + text style in one chainable call.
    @discardableResult
    func verticalAnchorAndStyle(_ style: TextStyle, align: TextAlignment,
                                anchor: VerticalAnchor) -> TableCell {
        verticalAnchor = anchor
        return applyTextStyle(style, align: align)
    }
}
