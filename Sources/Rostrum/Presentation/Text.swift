import Foundation

public enum TextAlignment: String, Sendable {
    case left = "l"
    case center = "ctr"
    case right = "r"
    case justified = "just"
}

/// DrawingML tab alignment. Decimal preview alignment currently uses a period.
public enum TextTabAlignment: String, Sendable {
    case left = "l", center = "ctr", right = "r", decimal = "dec"
}

public struct TextTabStop: Equatable, Sendable {
    public var position: EMU
    public var alignment: TextTabAlignment

    public init(position: EMU, alignment: TextTabAlignment = .left) {
        self.position = position
        self.alignment = alignment
    }
}

public enum VerticalAnchor: String, Sendable {
    case top = "t"
    case middle = "ctr"
    case bottom = "b"
}

/// Vertical text orientation on a shape or table cell (`a:bodyPr@vert`).
public enum BodyTextDirection: String, Sendable {
    case horizontal = "horz"
    case vertical = "vert"
    case vertical270 = "vert270"
}

/// Capitalization mode on a text run (`a:rPr@cap`).
public enum TextCaps: String, Sendable {
    case none = "none"
    case small = "small"
    case all = "all"
}

/// Strikethrough mode on a text run (`a:rPr@strike`).
public enum StrikethroughStyle: String, Sendable {
    case none = "noStrike"
    case single = "sngStrike"
    case double = "dblStrike"
}

/// A shape's text body (`p:txBody`).
public final class TextFrame {
    let txBody: XML.Element
    let part: Part
    let tableCell: TableCell?
    let package: OPCPackage?
    let shapeElement: XML.Element?

    init(txBody: XML.Element, part: Part, tableCell: TableCell? = nil,
         package: OPCPackage? = nil, shapeElement: XML.Element? = nil) {
        self.txBody = txBody
        self.part = part
        self.tableCell = tableCell
        self.package = package
        self.shapeElement = shapeElement
    }

    private var existingBodyPr: XML.Element? {
        txBody.firstChild(named: "a:bodyPr")
    }

    private var bodyPr: XML.Element {
        txBody.getOrAddChild("a:bodyPr", beforeAnyOf: ["a:lstStyle", "a:p"])
    }

    public var wordWrap: Bool {
        get { existingBodyPr?[attribute: "wrap"] != "none" }
        set {
            bodyPr[attribute: "wrap"] = newValue ? "square" : "none"
            part.markDirty()
        }
    }

    /// Native PowerPoint text autofit. Scale is relative to the inherited font
    /// sizes; it does not replace those sizes or detach text from its theme.
    public func setAutoFit(fontScale: Double = 1) {
        guard fontScale.isFinite else { return }
        for name in ["a:noAutofit", "a:normAutofit", "a:spAutoFit"] { bodyPr.removeChildren(named: name) }
        let fit = bodyPr.getOrAddChild("a:normAutofit", beforeAnyOf: ["a:scene3d", "a:sp3d", "a:flatTx", "a:extLst"])
        fit[attribute: "fontScale"] = String(Int((min(1, max(0.01, fontScale)) * 100000).rounded()))
        part.markDirty()
    }

    /// Whether the shape resizes vertically to fit its text (`a:spAutoFit`).
    public var shapeAutoFit: Bool {
        get { existingBodyPr?.firstChild(named: "a:spAutoFit") != nil }
        set {
            for name in ["a:noAutofit", "a:normAutofit", "a:spAutoFit"] { bodyPr.removeChildren(named: name) }
            if newValue {
                _ = bodyPr.getOrAddChild("a:spAutoFit", beforeAnyOf: ["a:scene3d", "a:sp3d", "a:flatTx", "a:extLst"])
            }
            part.markDirty()
        }
    }

    /// Enable `a:spAutoFit` and update the owning shape's height (`a:ext/@cy`)
    /// to fit the laid-out text lines plus top/bottom text insets.
    public func fitShapeToText(fonts: FontLibrary = FontLibrary()) {
        shapeAutoFit = true
        guard let shapeElement,
              let spPr = shapeElement.firstChild(named: "p:spPr"),
              let xfrm = spPr.firstChild(named: "a:xfrm"),
              let ext = xfrm.firstChild(named: "a:ext") else { return }
        let widthEMU = ext.coordinate("cx") ?? 0
        guard widthEMU > 0 else { return }
        let styles = package.map { RichTextLayout.inheritedStyles(for: shapeElement, owner: part, package: $0) } ?? []
        var resolvedTheme: Theme?
        if let package,
           let layout = try? part.related(by: RelType.slideLayout, in: package),
           let master = try? layout.related(by: RelType.slideMaster, in: package),
           let themePart = try? master.related(by: RelType.theme, in: package) {
            resolvedTheme = Theme(part: themePart, master: master)
        }
        let bodyChain = [bodyPr] + styles.filter { $0.name == "a:bodyPr" }
        let topInset = max(0, bodyChain.lazy.compactMap { $0.coordinate("tIns") }.first ?? 45720)
        let bottomInset = max(0, bodyChain.lazy.compactMap { $0.coordinate("bIns") }.first ?? 45720)
        let layout = RichTextLayout(
            textBody: txBody,
            width: Double(widthEMU) / Double(EMU.perPoint),
            height: 10000.0,
            fonts: fonts,
            theme: resolvedTheme,
            inheritedStyles: styles,
            maxLines: 256
        )
        let contentPoints = layout.contentHeight.isFinite ? max(18.0, layout.contentHeight) : 18.0
        let contentEMU = EMU.points(contentPoints).rawValue
        let maxEMU = OOXMLBounds.coordinate.upperBound
        let clampedTop = min(maxEMU, topInset)
        let clampedBottom = min(maxEMU - clampedTop, bottomInset)
        let insetSum = clampedTop + clampedBottom
        let neededEMU = min(maxEMU, max(12700, contentEMU >= maxEMU - insetSum ? maxEMU : contentEMU + insetSum))
        ext[attribute: "cy"] = String(neededEMU)
        part.markDirty()
    }

    public var verticalAnchor: VerticalAnchor {
        get { existingBodyPr?[attribute: "anchor"].flatMap(VerticalAnchor.init(rawValue:)) ?? .top }
        set {
            bodyPr[attribute: "anchor"] = newValue.rawValue
            part.markDirty()
        }
    }

    /// Vertical text orientation (`a:bodyPr@vert`).
    public var textDirection: BodyTextDirection {
        get { existingBodyPr?[attribute: "vert"].flatMap(BodyTextDirection.init(rawValue:)) ?? .horizontal }
        set {
            bodyPr[attribute: "vert"] = newValue == .horizontal ? nil : newValue.rawValue
            part.markDirty()
        }
    }

    /// Number of text columns (`a:bodyPr@numCol`, 1...16).
    public var columnCount: Int {
        get { max(1, min(16, existingBodyPr?.boundedInt("numCol", in: 1...16) ?? 1)) }
        set {
            let clamped = max(1, min(16, newValue))
            bodyPr[attribute: "numCol"] = clamped == 1 ? nil : String(clamped)
            part.markDirty()
        }
    }

    /// Spacing between text columns (`a:bodyPr@spcCol`).
    public var columnSpacing: EMU {
        get { EMU(existingBodyPr?.coordinate("spcCol") ?? 0) }
        set {
            let clamped = max(0, min(Int(Int32.max), newValue.rawValue))
            bodyPr[attribute: "spcCol"] = clamped == 0 ? nil : String(clamped)
            part.markDirty()
        }
    }

    /// Inner margins (left, top, right, bottom). PowerPoint defaults are
    /// 0.1"/0.05" — set `.zero` for edge-to-edge design text.
    public func setMargins(left: EMU, top: EMU, right: EMU, bottom: EMU) {
        bodyPr[attribute: "lIns"] = String(left.rawValue)
        bodyPr[attribute: "tIns"] = String(top.rawValue)
        bodyPr[attribute: "rIns"] = String(right.rawValue)
        bodyPr[attribute: "bIns"] = String(bottom.rawValue)
        part.markDirty()
    }

    public var paragraphs: [Paragraph] {
        txBody.children(named: "a:p").map { Paragraph(p: $0, part: part, package: package) }
    }

    /// Plain-text view: concatenated on read; replaces all content with a
    /// single paragraph/run on write.
    public var text: String {
        get {
            paragraphs.map(\.plainText).joined(separator: "\n")
        }
        set {
            clear()
            let paragraph = addParagraph()
            paragraph.addRun(newValue)
        }
    }

    /// Remove all paragraphs. (`p:txBody` requires at least one `a:p`, so a
    /// subsequent save without `addParagraph()` gets one back implicitly.)
    public func clear() {
        txBody.removeChildren(named: "a:p")
        part.markDirty()
    }

    @discardableResult
    public func addParagraph() -> Paragraph {
        let p = XML.Element("a:p")
        txBody.appendElement(p)
        part.markDirty()
        return Paragraph(p: p, part: part, package: package)
    }

    /// Apply a foreground to both ordinary text and native fields such as the
    /// slide number. Useful when a photographic background changes contrast.
    public func setColor(_ color: Color) {
        for paragraph in txBody.children(named: "a:p") {
            for item in paragraph.childElements where item.name == "a:r" || item.name == "a:fld" {
                let properties = item.getOrAddChild("a:rPr", beforeAnyOf: ["a:pPr", "a:t"])
                for name in ["a:noFill", "a:solidFill", "a:gradFill", "a:blipFill", "a:pattFill", "a:grpFill"] {
                    properties.removeChildren(named: name)
                }
                let fill = properties.getOrAddChild("a:solidFill")
                fill.appendElement(color.srgbElement())
            }
        }
        part.markDirty()
    }

    /// Ensure the body is schema-valid (at least one `a:p` preceded by `a:bodyPr`).
    func ensureNonEmpty() {
        if txBody.firstChild(named: "a:p") == nil {
            _ = txBody.getOrAddChild("a:bodyPr", beforeAnyOf: ["a:lstStyle", "a:p"])
            txBody.appendElement(XML.Element("a:p"))
        }
    }
}

/// One paragraph (`a:p`).
public final class Paragraph {
    let p: XML.Element
    let part: Part
    let package: OPCPackage?

    init(p: XML.Element, part: Part, package: OPCPackage? = nil) {
        self.p = p
        self.part = part
        self.package = package
    }

    /// `a:pPr` must be the first child of `a:p`.
    private var pPr: XML.Element {
        if let existing = p.firstChild(named: "a:pPr") { return existing }
        let pPr = XML.Element("a:pPr")
        p.children.insert(.element(pPr), at: 0)
        return pPr
    }

    public var alignment: TextAlignment? {
        get { p.firstChild(named: "a:pPr")?[attribute: "algn"].flatMap(TextAlignment.init(rawValue:)) }
        set {
            pPr[attribute: "algn"] = newValue?.rawValue
            part.markDirty()
        }
    }

    /// Explicit stops in increasing position order. Nil inherits; an empty list
    /// overrides inherited custom stops. Reading never modifies unknown XML.
    /// Setting replaces the owned tab entries, preserving extension children.
    /// Positions are clamped to the nonnegative DrawingML coordinate32 range.
    public var tabStops: [TextTabStop]? {
        get {
            guard let list = p.firstChild(named: "a:pPr")?.firstChild(named: "a:tabLst") else { return nil }
            return list.children(named: "a:tab").compactMap { tab in
                guard let position = tab.coordinate("pos"),
                      let alignment = TextTabAlignment(rawValue: tab[attribute: "algn"] ?? "l") else { return nil }
                return TextTabStop(position: EMU(position), alignment: alignment)
            }.sorted { $0.position < $1.position }
        }
        set {
            guard let newValue else {
                p.firstChild(named: "a:pPr")?.removeChildren(named: "a:tabLst")
                part.markDirty()
                return
            }
            let list = pPr.getOrAddChild("a:tabLst", beforeAnyOf: ["a:defRPr", "a:extLst"])
            list.removeChildren(named: "a:tab")
            for stop in newValue.sorted(by: { $0.position < $1.position }) {
                list.insertChild(XML.Element("a:tab", attributes: [
                    ("pos", String(max(0, min(Int(Int32.max), stop.position.rawValue)))),
                    ("algn", stop.alignment.rawValue)
                ]), beforeAnyOf: ["a:extLst"])
            }
            part.markDirty()
        }
    }

    /// Explicit default interval; nil inherits. Set values are clamped to
    /// 1…Int32.max EMU so malformed input cannot introduce a zero interval.
    public var defaultTabInterval: EMU? {
        get { p.firstChild(named: "a:pPr")?.coordinate("defTabSz").map { EMU($0) } }
        set {
            if let newValue {
                pPr[attribute: "defTabSz"] = String(max(1, min(Int(Int32.max), newValue.rawValue)))
            } else { p.firstChild(named: "a:pPr")?[attribute: "defTabSz"] = nil }
            part.markDirty()
        }
    }

    /// Space before/after the paragraph, in points.
    public func setSpacing(beforePoints: Double? = nil, afterPoints: Double? = nil) {
        // No explicit beforeAnyOf: the generated schema places a:spcBef/a:spcAft
        // ahead of ALL the bullet elements (buFont/buAutoNum/buChar/…). A
        // hand-written list omitting those mis-orders spacing after a bullet.
        var mutated = false
        if let beforePoints, beforePoints.isFinite {
            let spcBef = pPr.getOrAddChild("a:spcBef")
            spcBef.removeChildren(named: "a:spcPts")
            spcBef.removeChildren(named: "a:spcPct")
            let clamped = Swift.min(Swift.max(beforePoints, 0.0), 1584.0)
            let val = Swift.min(Swift.max(Int((clamped * 100).rounded()), 0), 158_400)
            spcBef.appendElement(XML.Element("a:spcPts", attributes: [("val", String(val))]))
            mutated = true
        }
        if let afterPoints, afterPoints.isFinite {
            let spcAft = pPr.getOrAddChild("a:spcAft")
            spcAft.removeChildren(named: "a:spcPts")
            spcAft.removeChildren(named: "a:spcPct")
            let clamped = Swift.min(Swift.max(afterPoints, 0.0), 1584.0)
            let val = Swift.min(Swift.max(Int((clamped * 100).rounded()), 0), 158_400)
            spcAft.appendElement(XML.Element("a:spcPts", attributes: [("val", String(val))]))
            mutated = true
        }
        if mutated { part.markDirty() }
    }

    /// Line spacing as a multiple of single spacing (1.0 = single).
    public func setLineSpacing(_ multiple: Double) {
        guard multiple.isFinite else { return }
        // a:lnSpc is the first child of a:pPr; the generated schema's full
        // successor list keeps it ahead of spacing AND bullet elements even
        // when those were added first (an explicit [spcBef, spcAft] would not).
        let lnSpc = pPr.getOrAddChild("a:lnSpc")
        lnSpc.removeChildren(named: "a:spcPct")
        lnSpc.removeChildren(named: "a:spcPts")
        let clamped = Swift.min(Swift.max(multiple, 0.0), 132.0)
        let val = Swift.min(Swift.max(Int((clamped * 100_000).rounded()), 0), 13_200_000)
        lnSpc.appendElement(XML.Element("a:spcPct", attributes: [("val", String(val))]))
        part.markDirty()
    }

    // MARK: - Bullets & indentation

    /// Paragraph indentation, independent of the outline level.
    public func setIndentation(left: EMU, hanging: EMU = .zero) {
        // ECMA-376 ST_TextMargin (0...51_206_400) and ST_TextIndent (-51_206_400...51_206_400).
        let clampedLeft = Swift.min(Swift.max(left.rawValue, 0), 51_206_400)
        let clampedHanging = Swift.min(Swift.max(hanging.rawValue, -51_206_400), 51_206_400)
        pPr[attribute: "marL"] = String(clampedLeft)
        pPr[attribute: "indent"] = String(-clampedHanging)
        part.markDirty()
    }

    /// Outline/indent level, 0…8 (`a:pPr@lvl`).
    public var indentLevel: Int {
        get { p.firstChild(named: "a:pPr")?[attribute: "lvl"].flatMap { Int($0) } ?? 0 }
        set {
            let clamped = Swift.min(Swift.max(newValue, 0), 8)
            pPr[attribute: "lvl"] = clamped == 0 ? nil : String(clamped)
            part.markDirty()
        }
    }

    /// The bullet/numbering choice group and everything that follows it.
    private static let bulletSuccessors = ["a:tabLst", "a:defRPr", "a:extLst"]

    private func clearBulletChildren() {
        for name in ["a:buNone", "a:buAutoNum", "a:buChar", "a:buBlip", "a:buFontTx", "a:buFont"] {
            pPr.removeChildren(named: name)
        }
    }

    /// A character bullet (default a round bullet in Arial).
    public func setBullet(_ char: String = "\u{2022}", font: String = "Arial") {
        clearBulletChildren()
        pPr.insertChild(XML.Element("a:buFont", attributes: [("typeface", font)]),
                        beforeAnyOf: ["a:buNone", "a:buAutoNum", "a:buChar", "a:buBlip"] + Self.bulletSuccessors)
        pPr.insertChild(XML.Element("a:buChar", attributes: [("char", char)]),
                        beforeAnyOf: Self.bulletSuccessors)
        part.markDirty()
    }

    /// Whether this paragraph uses an embedded picture bullet (`a:buBlip`).
    public var hasPictureBullet: Bool {
        p.firstChild(named: "a:pPr")?.firstChild(named: "a:buBlip") != nil
    }

    /// An image bullet (`a:buBlip/a:blip`), embedding the image into the package.
    public func setPictureBullet(_ imageData: Data) throws {
        guard let package else {
            throw RostrumError.packageInvalid("picture bullet requires an attached package")
        }
        guard let info = ImageSniffer.sniff(imageData) else {
            throw RostrumError.packageInvalid("unrecognized image format for picture bullet")
        }
        clearBulletChildren()
        let image = package.imagePart(for: imageData, info: info)
        let rId = part.rels.add(
            type: RelType.image,
            target: part.uri.relativeReference(to: image.uri))
        let buBlip = XML.Element("a:buBlip", children: [
            .element(XML.Element("a:blip", attributes: [("r:embed", rId)]))
        ])
        pPr.insertChild(buBlip, beforeAnyOf: Self.bulletSuccessors)
        part.markDirty()
    }

    /// An auto-numbered bullet, e.g. "arabicPeriod" (1.), "alphaLcParenR" (a)).
    public func setNumbered(_ type: String = "arabicPeriod") {
        clearBulletChildren()
        pPr.insertChild(XML.Element("a:buAutoNum", attributes: [("type", type)]),
                        beforeAnyOf: Self.bulletSuccessors)
        part.markDirty()
    }

    /// Explicitly suppress a bullet (overrides an inherited list style).
    public func setNoBullet() {
        clearBulletChildren()
        pPr.insertChild(XML.Element("a:buNone"), beforeAnyOf: Self.bulletSuccessors)
        part.markDirty()
    }

    public var runs: [Run] {
        p.children(named: "a:r").map { Run(r: $0, part: part) }
    }

    /// The paragraph's text as it reads on the slide.
    ///
    /// `runs` is the typed model and returns only `a:r`, which is right for
    /// styling and wrong for reading: a manual line break is an `a:br`
    /// *between* two runs, and a slide number, date or filename is an `a:fld`
    /// that is not a run at all. Joining the runs welds the halves of a broken
    /// line together — "Q3" + break + "results" comes back as "Q3results" —
    /// and drops every field silently. This walks the children in document
    /// order instead, which is what anyone extracting the deck's words wants.
    ///
    /// A field's text is the value PowerPoint cached when the file was last
    /// saved; nothing here recomputes it.
    public var plainText: String { Self.plainText(in: p) }

    static func plainText(in p: XML.Element) -> String {
        var out = ""
        for child in p.childElements {
            switch child.name {
            case "a:r", "a:fld": out += child.firstChild(named: "a:t")?.textContent ?? ""
            case "a:br": out += "\n"
            default: break
            }
        }
        return out
    }

    /// Author an explicit soft break for each input line ending. Literal line
    /// feeds in a:t are interpreted as paragraph boundaries by PowerPoint,
    /// including paragraph spacing; a:br retains the containing paragraph.
    /// Used by template composition, whose paragraphs are already explicit.
    /// CR and CRLF are normalized to the plain-text view's LF convention.
    package static func textChildren(_ text: String, properties: XML.Element? = nil) -> [XML.Node] {
        if !text.utf8.contains(where: { $0 == 10 || $0 == 13 }) {
            let nodes: [XML.Node] = (properties.map { [.element($0.deepCopy())] } ?? [])
                + [.element(XML.Element("a:t", children: [.text(text)]))]
            return [.element(XML.Element("a:r", children: nodes))]
        }
        var children: [XML.Node] = [], segment = ""
        func appendRun() {
            var nodes: [XML.Node] = properties.map { [.element($0.deepCopy())] } ?? []
            nodes.append(.element(XML.Element("a:t", children: [.text(segment)])))
            children.append(.element(XML.Element("a:r", children: nodes)))
            segment = ""
        }
        for character in text {
            if character == "\n" || character == "\r" || character == "\r\n" {
                appendRun()
                children.append(.element(XML.Element("a:br", children:
                    properties.map { [.element($0.deepCopy())] } ?? [])))
            } else { segment.append(character) }
        }
        appendRun()
        return children
    }

    @discardableResult
    public func addRun(_ text: String) -> Run {
        let r = XML.Element("a:r")
        let t = XML.Element("a:t")
        t.children = [.text(text)]
        r.appendElement(t)
        p.insertChild(r, beforeAnyOf: ["a:endParaRPr", "a:extLst"])
        part.markDirty()
        return Run(r: r, part: part)
    }
}

/// One text run (`a:r`) and its character properties (`a:rPr`).
public final class Run {
    let r: XML.Element
    let part: Part

    init(r: XML.Element, part: Part) {
        self.r = r
        self.part = part
    }

    private var existingRPr: XML.Element? {
        r.firstChild(named: "a:rPr")
    }

    /// `a:rPr` must precede `a:t`.
    private var rPr: XML.Element {
        if let existing = existingRPr { return existing }
        let rPr = XML.Element("a:rPr", attributes: [("lang", "en-US"), ("dirty", "0")])
        r.insertChild(rPr, beforeAnyOf: ["a:t"])
        return rPr
    }

    public var text: String {
        get { r.firstChild(named: "a:t")?.textContent ?? "" }
        set {
            let t = r.getOrAddChild("a:t")
            t.children = [.text(newValue)]
            part.markDirty()
        }
    }

    /// Font size in points.
    public var fontSize: Double? {
        get { existingRPr?[attribute: "sz"].flatMap { Int($0) }.map { Double($0) / 100 } }
        set {
            if let newValue {
                guard newValue.isFinite else { return }
                let clamped = Swift.min(Swift.max(newValue, 1.0), 4000.0)
                let val = Swift.min(Swift.max(Int((clamped * 100).rounded()), 100), 400_000)
                rPr[attribute: "sz"] = String(val)
            } else {
                rPr[attribute: "sz"] = nil
            }
            part.markDirty()
        }
    }

    public var bold: Bool {
        get {
            let v = existingRPr?[attribute: "b"]
            return v == "1" || v == "true"
        }
        set {
            rPr[attribute: "b"] = newValue ? "1" : nil
            part.markDirty()
        }
    }

    public var italic: Bool {
        get {
            let v = existingRPr?[attribute: "i"]
            return v == "1" || v == "true"
        }
        set {
            rPr[attribute: "i"] = newValue ? "1" : nil
            part.markDirty()
        }
    }

    /// Letter spacing (tracking) in points; positive spreads, negative tightens.
    public var letterSpacing: Double? {
        get { existingRPr?[attribute: "spc"].flatMap { Int($0) }.map { Double($0) / 100 } }
        set {
            if let newValue {
                guard newValue.isFinite else { return }
                let clamped = Swift.min(Swift.max(newValue, -4000.0), 4000.0)
                let val = Swift.min(Swift.max(Int((clamped * 100).rounded()), -400_000), 400_000)
                rPr[attribute: "spc"] = String(val)
            } else {
                rPr[attribute: "spc"] = nil
            }
            part.markDirty()
        }
    }

    /// Capitalization style (`a:rPr@cap`: `.none`, `.small`, `.all`).
    public var caps: TextCaps? {
        get { existingRPr?[attribute: "cap"].flatMap(TextCaps.init(rawValue:)) }
        set {
            rPr[attribute: "cap"] = (newValue == nil || newValue == TextCaps.none) ? nil : newValue?.rawValue
            part.markDirty()
        }
    }

    /// Typeface name (e.g. "Avenir Next"). Sets latin script fonts.
    public var fontName: String? {
        get { existingRPr?.firstChild(named: "a:latin")?[attribute: "typeface"] }
        set {
            rPr.removeChildren(named: "a:latin")
            if let newValue {
                // insertChild (no explicit successors) consults the generated
                // schema, so a:latin lands before a:ea/a:cs/a:sym/a:hlinkClick…
                // even when the hyperlink or color was set first. Appending
                // here would emit a:latin after a:hlinkClick — invalid order.
                rPr.insertChild(XML.Element("a:latin", attributes: [("typeface", newValue)]))
            }
            part.markDirty()
        }
    }

    public var color: Color? {
        get {
            existingRPr?.firstChild(named: "a:solidFill")?
                .firstChild(named: "a:srgbClr")?[attribute: "val"]
                .flatMap { Color(validating: $0) }
        }
        set {
            for name in Fill.choiceNames { rPr.removeChildren(named: name) }
            if let newValue {
                let fill = XML.Element("a:solidFill")
                fill.appendElement(newValue.srgbElement())
                // The generated schema places a:solidFill ahead of a:latin AND
                // a:hlinkClick; a hand-written list omitting hlinkClick would
                // mis-order a color set after a hyperlink.
                rPr.insertChild(fill)
            }
            part.markDirty()
        }
    }

    /// Underline (`a:rPr@u`; sng/dbl/none/…).
    public var underline: Bool {
        get { let u = existingRPr?[attribute: "u"]; return u != nil && u != "none" }
        set {
            rPr[attribute: "u"] = newValue ? "sng" : nil
            part.markDirty()
        }
    }

    /// Strikethrough (`a:rPr@strike`).
    public var strikethrough: Bool {
        get { let s = existingRPr?[attribute: "strike"]; return s != nil && s != "noStrike" }
        set {
            rPr[attribute: "strike"] = newValue ? "sngStrike" : nil
            part.markDirty()
        }
    }

    /// Strikethrough style (`a:rPr@strike`: `.none`, `.single`, `.double`).
    public var strikethroughStyle: StrikethroughStyle {
        get { existingRPr?[attribute: "strike"].flatMap(StrikethroughStyle.init(rawValue:)) ?? .none }
        set {
            rPr[attribute: "strike"] = newValue == .none ? nil : newValue.rawValue
            part.markDirty()
        }
    }

    /// Baseline shift as a percent of font size (`a:rPr@baseline`): positive
    /// raises (superscript), negative lowers (subscript), nil is normal.
    public var baselinePercent: Double? {
        get { existingRPr?[attribute: "baseline"].flatMap { Int($0) }.map { Double($0) / 1000 } }
        set {
            if let newValue {
                guard newValue.isFinite else { return }
                let clamped = Swift.min(Swift.max(newValue, -100.0), 100.0)
                let val = Swift.min(Swift.max(Int((clamped * 1000).rounded()), -100_000), 100_000)
                rPr[attribute: "baseline"] = String(val)
            } else {
                rPr[attribute: "baseline"] = nil
            }
            part.markDirty()
        }
    }

    public func setSuperscript() { baselinePercent = 30 }
    public func setSubscript() { baselinePercent = -25 }

    /// Turn this run into a hyperlink to `url` (an external target). Adds the
    /// relationship on the owning part and an `a:hlinkClick` to the run.
    public func setHyperlink(_ url: String) {
        let rId = part.rels.add(type: RelType.hyperlink, target: url, isExternal: true)
        rPr.removeChildren(named: "a:hlinkClick")
        rPr.insertChild(XML.Element("a:hlinkClick", attributes: [("r:id", rId)]),
                        beforeAnyOf: ["a:hlinkMouseOver", "a:rtl", "a:extLst"])
        part.markDirty()
    }

    /// The hyperlink target if this run is a link, resolved through the part's
    /// relationships (or `action` URI when no relationship target is used).
    public var hyperlink: String? {
        guard let hlink = existingRPr?.firstChild(named: "a:hlinkClick") else { return nil }
        if let rId = hlink[attribute: "r:id"], !rId.isEmpty,
           let target = part.rels.relationship(withId: rId)?.target {
            return target
        }
        return hlink[attribute: "action"]
    }

    /// Link this run to another slide in the same deck — PowerPoint's "go to
    /// slide" jump. Unlike `setHyperlink` this is an *internal* relationship
    /// plus the jump action, so it survives the file being moved or renamed.
    public func setSlideLink(to slide: Slide) {
        let rId = part.rels.add(type: RelType.slide,
                                target: part.uri.relativeReference(to: slide.part.uri))
        rPr.removeChildren(named: "a:hlinkClick")
        rPr.insertChild(XML.Element("a:hlinkClick", attributes: [
            ("r:id", rId), ("action", "ppaction://hlinksldjump"),
        ]), beforeAnyOf: ["a:hlinkMouseOver", "a:rtl", "a:extLst"])
        part.markDirty()
    }

    /// Link this run to a built-in slide show navigation action (next/previous/first/last/endShow).
    public func setActionLink(_ action: SlideAction) {
        rPr.removeChildren(named: "a:hlinkClick")
        rPr.insertChild(XML.Element("a:hlinkClick", attributes: [
            ("r:id", ""), ("action", action.rawValue),
        ]), beforeAnyOf: ["a:hlinkMouseOver", "a:rtl", "a:extLst"])
        part.markDirty()
    }
}
