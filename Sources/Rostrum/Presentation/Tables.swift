import Foundation

extension ShapeCollection {
    /// Add a table. Column widths and row heights start uniform within
    /// `frame`; adjust with `setColumnWidth`/`setRowHeight`. New cells center
    /// their text vertically; override with `TableCell.verticalAnchor`.
    /// Throws before allocation for nonpositive dimensions or a grid whose
    /// empty cells alone cannot fit in a single package entry.
    @discardableResult
    public func addTable(rows: Int, columns: Int, frame: Rect) throws -> Table {
        guard rows > 0, columns > 0 else {
            throw RostrumError.packageInvalid("table needs at least one row and one column")
        }
        guard rows <= Table.maximumEmptyCells / columns else {
            throw RostrumError.packageInvalid("empty table grid exceeds the package entry size limit")
        }
        let id = try Slide.nextShapeID(of: part)

        let graphicFrame = XML.Element("p:graphicFrame")
        let nvPr = XML.Element("p:nvGraphicFramePr")
        nvPr.appendElement(XML.Element("p:cNvPr", attributes: [
            ("id", String(id)), ("name", "Table \(id)"),
        ]))
        let cNv = XML.Element("p:cNvGraphicFramePr")
        cNv.appendElement(XML.Element("a:graphicFrameLocks", attributes: [("noGrp", "1")]))
        nvPr.appendElement(cNv)
        nvPr.appendElement(XML.Element("p:nvPr"))
        graphicFrame.appendElement(nvPr)

        // graphicFrame carries its transform directly (p:xfrm, not inside spPr).
        let clampedWidth = Swift.max(0, frame.width.rawValue)
        let clampedHeight = Swift.max(0, frame.height.rawValue)
        let xfrm = XML.Element("p:xfrm")
        xfrm.appendElement(XML.Element("a:off", attributes: [
            ("x", String(frame.x.rawValue)), ("y", String(frame.y.rawValue)),
        ]))
        xfrm.appendElement(XML.Element("a:ext", attributes: [
            ("cx", String(clampedWidth)), ("cy", String(clampedHeight)),
        ]))
        graphicFrame.appendElement(xfrm)

        let graphic = XML.Element("a:graphic")
        let graphicData = XML.Element("a:graphicData", attributes: [
            ("uri", "http://schemas.openxmlformats.org/drawingml/2006/table"),
        ])
        let tbl = XML.Element("a:tbl")
        let tblPr = XML.Element("a:tblPr", attributes: [("firstRow", "1"), ("bandRow", "1")])
        let styleId = XML.Element("a:tableStyleId")
        styleId.children = [.text(Table.defaultStyleGUID)]
        tblPr.appendElement(styleId)
        tbl.appendElement(tblPr)

        let grid = XML.Element("a:tblGrid")
        let colWidth = clampedWidth / columns
        for column in 0..<columns {
            let width = column == columns - 1 ? clampedWidth - colWidth * (columns - 1) : colWidth
            grid.appendElement(XML.Element("a:gridCol", attributes: [("w", String(width))]))
        }
        tbl.appendElement(grid)

        let rowHeight = clampedHeight / rows
        for row in 0..<rows {
            let height = row == rows - 1 ? clampedHeight - rowHeight * (rows - 1) : rowHeight
            let tr = XML.Element("a:tr", attributes: [("h", String(height))])
            for _ in 0..<columns {
                tr.appendElement(Table.makeCell())
            }
            tbl.appendElement(tr)
        }

        graphicData.appendElement(tbl)
        graphic.appendElement(graphicData)
        graphicFrame.appendElement(graphic)

        try appendShapeElement(graphicFrame)
        part.markDirty()
        return Table(tbl: tbl, part: part, graphicFrame: graphicFrame, package: package)
    }
}

/// A table (`a:tbl` inside a graphic frame).
public final class Table {
    /// PowerPoint's built-in "Medium Style 2 - Accent 1".
    static let defaultStyleGUID = "{5C22544A-7EE6-4342-B048-85BDC9FD1C3A}"
    /// The built-in "No Style, No Grid" — needs no tableStyles.xml part, so
    /// explicit per-cell fills are the single source of truth.
    static let noStyleGUID = "{2D5ABB26-0587-4C30-8999-92F81FD0307C}"

    let tbl: XML.Element
    let part: Part
    /// The owning graphic frame, when known — so width/height helpers can keep
    /// its extent in sync. `nil` when reconstructed from a parsed table.
    let graphicFrame: XML.Element?

    let package: OPCPackage?

    init(tbl: XML.Element, part: Part, graphicFrame: XML.Element? = nil, package: OPCPackage? = nil) {
        self.tbl = tbl
        self.part = part
        self.graphicFrame = graphicFrame
        self.package = package
    }

    /// Set column widths (left to right) and resize the frame to match.
    @discardableResult
    public func columnWidths(_ widths: [EMU]) -> Table {
        let cols = tbl.firstChild(named: "a:tblGrid")?.children(named: "a:gridCol") ?? []
        for (i, w) in widths.enumerated() where i < cols.count { cols[i][attribute: "w"] = String(max(0, w.rawValue)) }
        syncFrameExtent()
        part.markDirty()
        return self
    }

    /// Set row heights (top to bottom) and resize the frame to match.
    @discardableResult
    public func rowHeights(_ heights: [EMU]) -> Table {
        var i = 0
        for node in tbl.children {
            guard case .element(let row) = node, row.name == "a:tr" else { continue }
            if i >= heights.count { break }
            row[attribute: "h"] = String(max(0, heights[i].rawValue))
            i += 1
        }
        syncFrameExtent()
        part.markDirty()
        return self
    }

    /// Fill cell text row-major; tolerant of size mismatch.
    @discardableResult
    public func setContents(_ grid: [[String]]) -> Table {
        let colCount = columnCount
        guard colCount > 0, !grid.isEmpty else { return self }
        var r = 0
        var mutated = false
        for node in tbl.children {
            guard case .element(let tr) = node, tr.name == "a:tr" else { continue }
            if r >= grid.count { break }
            let rowValues = grid[r]
            let limit = Swift.min(colCount, rowValues.count)
            var c = 0
            for child in tr.children {
                guard case .element(let tc) = child, tc.name == "a:tc" else { continue }
                if c >= limit { break }
                let txBody = tc.getOrAddChild("a:txBody", beforeAnyOf: ["a:tcPr"])
                txBody.removeChildren(named: "a:p")
                let t = XML.Element("a:t", children: [.text(rowValues[c])])
                let run = XML.Element("a:r", children: [.element(t)])
                txBody.appendElement(XML.Element("a:p", children: [.element(run)]))
                c += 1
                mutated = true
            }
            r += 1
        }
        if mutated { part.markDirty() }
        return self
    }

    /// Switch to the built-in "No Style, No Grid" and clear the header/band
    /// flags, so explicit per-cell fills fully control the look.
    @discardableResult
    public func clearBuiltInStyle() -> Table {
        let tblPr = tbl.getOrAddChild("a:tblPr", beforeAnyOf: ["a:tblGrid"])
        for flag in ["firstRow", "lastRow", "firstCol", "lastCol", "bandRow", "bandCol"] {
            tblPr[attribute: flag] = nil
        }
        styleID = Table.noStyleGUID
        return self
    }

    /// Resize the graphic frame's extent to the sum of column widths / row
    /// heights, so the table never over/under-flows its frame.
    func syncFrameExtent() {
        guard let ext = graphicFrame?.firstChild(named: "p:xfrm")?.firstChild(named: "a:ext") else { return }
        // Bounded: these are file-supplied on an opened deck, and a running
        // Int sum over unbounded widths overflows — which is a crash, not an
        // error the caller can handle.
        var cx = 0
        if let grid = tbl.firstChild(named: "a:tblGrid") {
            for node in grid.children {
                if case .element(let col) = node, col.name == "a:gridCol" {
                    cx += max(0, col.coordinate("w") ?? 0)
                }
            }
        }
        var cy = 0
        for node in tbl.children {
            if case .element(let row) = node, row.name == "a:tr" {
                cy += max(0, row.coordinate("h") ?? 0)
            }
        }
        ext[attribute: "cx"] = String(cx)
        ext[attribute: "cy"] = String(cy)
    }

    // The ZIP writer reserves UInt32.max as the ZIP64 size sentinel. This
    // necessary bound excludes row wrappers, grid widths and other shapes.
    fileprivate static let maximumEmptyCells = Int((UInt32.max - 1) / UInt32(makeCell().serialized().utf8.count))

    static func makeCell() -> XML.Element {
        let tc = XML.Element("a:tc")
        let txBody = XML.Element("a:txBody")
        txBody.appendElement(XML.Element("a:bodyPr"))
        txBody.appendElement(XML.Element("a:lstStyle"))
        txBody.appendElement(XML.Element("a:p"))
        tc.appendElement(txBody)
        // Author the default on new cells only. Missing anchors in imported
        // tables must retain DrawingML's top-aligned interpretation.
        tc.appendElement(XML.Element("a:tcPr", attributes: [("anchor", "ctr")]))
        return tc
    }

    public var rowCount: Int {
        var count = 0
        for node in tbl.children {
            if case .element(let child) = node, child.name == "a:tr" { count += 1 }
        }
        return count
    }

    public var columnCount: Int {
        guard let grid = tbl.firstChild(named: "a:tblGrid") else { return 0 }
        var count = 0
        for node in grid.children {
            if case .element(let child) = node, child.name == "a:gridCol" { count += 1 }
        }
        return count
    }

    /// The cell at `row`, `column`.
    ///
    /// Throws rather than trapping, because the indices a caller iterates
    /// (`0..<rowCount`, `0..<columnCount`) come from the file: `columnCount`
    /// reports what `a:tblGrid` declares, and a **ragged** table written
    /// elsewhere can have a row with fewer `a:tc` than that. Reading a foreign
    /// deck must never abort the host process, so this follows the same rule
    /// as `Slides.subscript`.
    public func cell(_ row: Int, _ column: Int) throws -> TableCell {
        if row >= 0, column >= 0 {
            var remainingRows = row
            for node in tbl.children {
                guard case .element(let candidateRow) = node, candidateRow.name == "a:tr" else { continue }
                if remainingRows == 0 {
                    var remainingCells = column
                    for child in candidateRow.children {
                        guard case .element(let cell) = child, cell.name == "a:tc" else { continue }
                        if remainingCells == 0 {
                            return TableCell(tc: cell, part: part, package: package, owner: self)
                        }
                        remainingCells -= 1
                    }
                    break
                }
                remainingRows -= 1
            }
        }
        throw RostrumError.packageInvalid("table cell (\(row), \(column)) is missing")
    }

    public func setColumnWidth(_ column: Int, _ width: EMU) {
        guard column >= 0, let grid = tbl.firstChild(named: "a:tblGrid") else { return }
        var remaining = column
        for node in grid.children {
            guard case .element(let col) = node, col.name == "a:gridCol" else { continue }
            if remaining == 0 {
                col[attribute: "w"] = String(max(0, width.rawValue))
                syncFrameExtent()
                part.markDirty()
                return
            }
            remaining -= 1
        }
    }

    public func setRowHeight(_ row: Int, _ height: EMU) {
        guard row >= 0 else { return }
        var remaining = row
        for node in tbl.children {
            guard case .element(let candidate) = node, candidate.name == "a:tr" else { continue }
            if remaining == 0 {
                candidate[attribute: "h"] = String(max(0, height.rawValue))
                syncFrameExtent()
                part.markDirty()
                return
            }
            remaining -= 1
        }
    }

    /// Header-row and banded-row style flags (rendering follows the table
    /// style).
    public var firstRowHeader: Bool {
        get { tbl.firstChild(named: "a:tblPr").map { TableMergeTopology.flag($0, "firstRow") } ?? false }
        set {
            tbl.getOrAddChild("a:tblPr", beforeAnyOf: ["a:tblGrid"])[attribute: "firstRow"] = newValue ? "1" : nil
            part.markDirty()
        }
    }

    public var bandedRows: Bool {
        get { tbl.firstChild(named: "a:tblPr").map { TableMergeTopology.flag($0, "bandRow") } ?? false }
        set {
            tbl.getOrAddChild("a:tblPr", beforeAnyOf: ["a:tblGrid"])[attribute: "bandRow"] = newValue ? "1" : nil
            part.markDirty()
        }
    }

    /// Merge a rectangular region. The origin cell absorbs the span; covered
    /// cells become merge continuations (their text is discarded).
    ///
    /// - Throws: if any cell in the region is missing — which a ragged foreign
    ///   table can be. Every cell is resolved *before* the first one is
    ///   modified, so a region that cannot be merged leaves the table exactly
    ///   as it was rather than half-merged with text already destroyed.
    public func merge(row: Int, column: Int, rowSpan: Int, columnSpan: Int) throws {
        try merge([TableMergeRegion(row: row, column: column, rowSpan: rowSpan, columnSpan: columnSpan)])
    }

    /// Validate and write a batch once for template composition. The caller
    /// checks its content policy; this retains the native merge API's semantics.
    package func merge(_ regions: [TableMergeRegion]) throws {
        guard !regions.isEmpty else { return }
        let snapshot = TableGridSnapshot(tbl)
        let topology = try snapshot.topology()
        var occupied = Set<TableCellPosition>()
        for region in regions {
            let row = region.row, column = region.column
            let rowSpan = region.rowSpan, columnSpan = region.columnSpan
            guard row >= 0, column >= 0, rowSpan > 0, columnSpan > 0,
                  row < snapshot.rows.count, column < snapshot.columns.count,
                  rowSpan <= snapshot.rows.count - row, columnSpan <= snapshot.columns.count - column else {
                throw RostrumError.packageInvalid("table merge region is out of range")
            }
            for r in row..<(row + rowSpan) { for c in column..<(column + columnSpan) {
                _ = try snapshot.cell(r, c)
                guard topology.region(row: r, column: c) == nil,
                      occupied.insert(TableCellPosition(row: r, column: c)).inserted else {
                    throw RostrumError.packageInvalid("table merge overlaps an existing merge; unmerge it first")
                }
            } }
        }
        let additions = regions.filter { $0.rowSpan > 1 || $0.columnSpan > 1 }
        guard !additions.isEmpty else { return }
        TableMergeTopology.write(topology.regions + additions, cells: snapshot.cells)
        for region in additions {
            for r in region.row..<(region.row + region.rowSpan) { for c in region.column..<(region.column + region.columnSpan) {
                if r == region.row && c == region.column { continue }
                if let txBody = snapshot.cells[r][c].firstChild(named: "a:txBody") {
                    txBody.removeChildren(named: "a:p")
                    txBody.appendElement(XML.Element("a:p"))
                }
            } }
        }
        part.markDirty()
    }

}

/// One table cell (`a:tc`).
public final class TableCell {
    let tc: XML.Element
    let part: Part

    let package: OPCPackage?
    let owner: Table?

    init(tc: XML.Element, part: Part, package: OPCPackage? = nil, owner: Table? = nil) {
        self.tc = tc
        self.part = part
        self.package = package
        self.owner = owner
    }

    /// The cell's text body, created if absent. Writing accessor: use
    /// `existingTextFrame` (or `text`) to read without touching the DOM.
    public var textFrame: TextFrame {
        TextFrame(txBody: tc.getOrAddChild("a:txBody", beforeAnyOf: ["a:tcPr"]), part: part, tableCell: self)
    }

    /// The cell's text body if it has one — a pure read. `a:txBody` is
    /// optional in `CT_TableCell`, and reading a foreign deck's table must
    /// not invent one.
    public var existingTextFrame: TextFrame? {
        tc.firstChild(named: "a:txBody").map { TextFrame(txBody: $0, part: part, tableCell: self) }
    }

    public var text: String {
        get { existingTextFrame?.text ?? "" }
        set {
            textFrame.text = newValue
            part.markDirty()
        }
    }

    /// tcPr children follow schema order: border lines first, then fill.
    var tcPr: XML.Element {
        tc.getOrAddChild("a:tcPr")
    }

    private static let fillChoiceNameSet = Set(Fill.choiceNames)
    private static let tcPrFillSuccessors = ["a:headers", "a:extLst"]

    public func setFill(_ fill: Fill) throws {
        let element = try fill.fillElement(embeddingInto: part, package: package)
        let pr = tcPr
        pr.children.removeAll {
            if case .element(let child) = $0 { return Self.fillChoiceNameSet.contains(child.name) }
            return false
        }
        pr.insertChild(element, beforeAnyOf: Self.tcPrFillSuccessors)
        part.markDirty()
    }

    public var verticalAnchor: VerticalAnchor {
        get { tc.firstChild(named: "a:tcPr")?[attribute: "anchor"].flatMap(VerticalAnchor.init(rawValue:)) ?? .top }
        set {
            tcPr[attribute: "anchor"] = newValue.rawValue
            part.markDirty()
        }
    }
}
