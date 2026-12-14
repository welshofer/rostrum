import Foundation
import Rostrum

/// One editable native table. The leading headerRowCount rows repeat;
/// bodyRows indexes the original TemplateTableContent.rows and excludes them.
public struct TemplateTablePagePlan {
    public let slide: TemplateSlidePlan
    public let bodyRows: Range<Int>
    public let headerRowCount: Int
}

/// A read-only plan for one table continued across a single template layout.
/// Titles and captions repeat verbatim. Callers own notes, sections and source
/// metadata; returned row ranges let them associate pages with their content.
public struct TemplateTablePaginationPlan {
    public let pages: [TemplateTablePagePlan]
    public let title: String
    public let caption: String
    fileprivate let content: TemplateTableContent
}

extension TemplateLayoutEngine {
    /// Measures full-size plain cells with bounded reuse across candidate layouts,
    /// then partitions between connected row groups. Reserves caption space on every page.
    /// The leading headerRowCount rows repeat; even a header-only grid makes one
    /// page. A body row or merged group that cannot fit beside its header throws
    /// before mutation. Vertical merges cannot cross the header/body boundary.
    /// Band/edge text styles use a conservative height envelope, so a custom
    /// style can leave extra space. Columns keep identical widths on every page.
    public func planTablePages(title: String, table: TemplateTableContent,
                               caption: String = "", preferredTypes: [String] = ["obj"],
                               masterURI: String? = nil, layoutURI: String? = nil) throws -> TemplateTablePaginationPlan {
        try planTablePagesImpl(title: title, table: table, caption: caption, preferredTypes: preferredTypes,
            masterURI: masterURI, layoutURI: layoutURI, fixedColumnWidths: nil)
    }

    private func planTablePagesImpl(title: String, table: TemplateTableContent,
                                    caption: String, preferredTypes: [String],
                                    masterURI: String?, layoutURI: String?,
                                    fixedColumnWidths: [EMU]?) throws -> TemplateTablePaginationPlan {
        try Task.checkCancellation()
        let precomputed = try table.validatedWeights()
        _ = try table.widths(for: presentation.bounds.width, precomputed: precomputed)
        let groups = try TableRowGroups(merges: table.merges, headerRowCount: table.headerRowCount)
        let fontSize = 18 * objectScale
        struct Key: Hashable { let width: EMU; let font: Data; let theme: PackURI; let availableHeight: EMU? }
        struct Winner {
            let base: TemplateSlidePlan
            let geometry: TableLayoutPlan
            let ranges: [Range<Int>]
            let score: Double
        }
        var measured: [Key: TableLayoutPlan] = [:], remainingCells = 8192
        var prototypes: [Data: Table] = [:]
        var winner: Winner?
        var failures: [String] = []
        for layout in presentation.allLayouts where
            (masterURI == nil || layout.master?.part.uri.value == masterURI)
                && (layoutURI == nil || layout.part.uri.value == layoutURI) {
            try Task.checkCancellation()
            do {
                let base = try planLayouts([layout], title: title, columns: [], preferredTypes: preferredTypes,
                    object: "tbl", objectCaption: caption, minimumObjectHeight: 0)
                guard let frame = base.objectFrame else { continue }
                let style = objectStyle(layout: layout, slot: base.objectSlot?.index)
                let theme = layout.master?.theme ?? presentation.theme
                let fontData = Data(style.bodyFont.utf8)
                let acceptedFixed: [EMU]?
                if let fixedColumnWidths,
                   fixedColumnWidths.count == precomputed.columnCount,
                   fixedColumnWidths.reduce(.zero, +) == frame.width {
                    acceptedFixed = fixedColumnWidths
                } else {
                    acceptedFixed = nil
                }
                let key = Key(width: frame.width, font: fontData, theme: theme.part.uri,
                    availableHeight: acceptedFixed == nil && table.measuresColumns ? frame.height : nil)
                let geometry: TableLayoutPlan
                if let cached = measured[key] { geometry = cached }
                else {
                    let proto: Table
                    if let cachedProto = prototypes[fontData] {
                        proto = cachedProto
                    } else {
                        proto = try table.makePrototype(in: presentation, width: frame.width, font: style.bodyFont, size: fontSize)
                        if prototypes.count < 16 { prototypes[fontData] = proto }
                    }
                    geometry = try table.planned(in: presentation, width: frame.width, font: style.bodyFont,
                        size: fontSize, theme: theme, pagination: true, availableHeight: key.availableHeight,
                        fixedColumnWidths: acceptedFixed, precomputedWeights: precomputed, prototype: proto)
                    if measured.count < 64, geometry.cells.count <= remainingCells {
                        measured[key] = geometry; remainingCells -= geometry.cells.count
                    }
                }
                guard geometry.fits else {
                    let cell = geometry.cells.first { !$0.issues.isEmpty }
                    throw LayoutError.cannotFit(cell.map { "Unsupported or overflowing table cell at row \($0.row), column \($0.column): \($0.issues)." }
                        ?? "Table geometry exceeds the supported dimensions.")
                }
                let ranges = try Self.tablePageRanges(heights: geometry.rowHeights, available: frame.height,
                    groups: groups, headerRowCount: table.headerRowCount)
                if winner == nil || ranges.count < winner!.ranges.count
                    || (ranges.count == winner!.ranges.count && base.score.penalty < winner!.score) {
                    winner = Winner(base: base, geometry: geometry, ranges: ranges, score: base.score.penalty)
                }
            } catch is CancellationError { throw CancellationError() }
            catch { if failures.count < 4 { failures.append("\(layout.name): \(error)") } }
        }
        guard let winner else { throw LayoutError.cannotFit("No template layout can paginate the table. " + failures.joined(separator: "; ")) }
        let headerRows = Array(0..<table.headerRowCount)
        let mergesByRow = table.merges.isEmpty ? [:] : Dictionary(grouping: table.merges, by: \.row)
        let directionsByRow = table.textDirections.isEmpty ? [:] : Dictionary(grouping: table.textDirections, by: \.row)
        let geometry = winner.geometry
        let columns = geometry.columnWidths.count
        let widthWeights = geometry.columnWidths.map { Double($0.rawValue) }
        let pages = winner.ranges.map { range -> TemplateTablePagePlan in
            let indices = headerRows + Array(range)
            let heights = indices.map { geometry.rowHeights[$0] }
            let cells = indices.enumerated().flatMap { localRow, sourceRow in
                geometry.cells[(sourceRow * columns)..<((sourceRow + 1) * columns)].map {
                    TableCellLayout(row: localRow, column: $0.column, requiredHeight: $0.requiredHeight,
                        issues: $0.issues, diagnostics: $0.diagnostics,
                        columnSpan: $0.columnSpan, rowSpan: $0.rowSpan, isMergeContinuation: $0.isMergeContinuation)
                }
            }
            var page = winner.base
            page.tableContent = TemplateTableContent(rows: indices.map { table.rows[$0] },
                columnWeights: widthWeights,
                columnSizing: table.columnSizing,
                merges: mergesByRow.isEmpty ? [] : indices.enumerated().flatMap { localRow, sourceRow in
                    (mergesByRow[sourceRow] ?? []).map { merge in
                        TableMergeRegion(row: localRow, column: merge.column, rowSpan: merge.rowSpan, columnSpan: merge.columnSpan)
                    }
                }, headerRowCount: table.headerRowCount,
                textDirections: directionsByRow.isEmpty ? [] : indices.enumerated().flatMap { localRow, sourceRow in
                    (directionsByRow[sourceRow] ?? []).map {
                        TableCellTextDirection(row: localRow, column: $0.column, direction: $0.direction)
                    }
                })
            page.tableLayout = TableLayoutPlan(columnWidths: geometry.columnWidths, rowHeights: heights,
                cells: cells, totalHeight: heights.reduce(.zero, +), fits: true, columnSearch: geometry.columnSearch)
            return TemplateTablePagePlan(slide: page, bodyRows: range, headerRowCount: table.headerRowCount)
        }
        return TemplateTablePaginationPlan(pages: pages, title: title, caption: caption, content: table)
    }

    /// Freshly checks all cells, fonts, styles, title and caption before adding
    /// any slides. Changed page boundaries or geometry require a new plan.
    /// Writes the repeated title, native table and caption on each returned page.
    public func composeTablePages(_ plan: TemplateTablePaginationPlan) throws -> [Slide] {
        try Task.checkCancellation()
        guard let first = plan.pages.first else { throw LayoutError.cannotFit("The table plan has no pages.") }
        let current = try planTablePagesImpl(title: plan.title, table: plan.content, caption: plan.caption,
            preferredTypes: ["obj"], masterURI: nil, layoutURI: first.slide.layout.part.uri.value,
            fixedColumnWidths: plan.content.measuresColumns ? first.slide.tableLayout?.columnWidths : nil)
        guard current.pages.count == plan.pages.count,
              zip(current.pages, plan.pages).allSatisfy({ a, b in
                  let aTitleFit = a.slide.textFits[a.slide.title.index]
                  let bTitleFit = b.slide.textFits[b.slide.title.index]
                  return a.bodyRows == b.bodyRows && a.headerRowCount == b.headerRowCount
                      && a.slide.objectSlot?.index == b.slide.objectSlot?.index
                      && a.slide.objectFrame == b.slide.objectFrame
                      && a.slide.captionFrame == b.slide.captionFrame
                      && a.slide.title.index == b.slide.title.index
                      && a.slide.title.frame == b.slide.title.frame
                      && aTitleFit?.frame == bTitleFit?.frame
                      && aTitleFit?.fontScale == bTitleFit?.fontScale
                      && a.slide.tableLayout?.columnWidths == b.slide.tableLayout?.columnWidths
                      && a.slide.tableLayout?.rowHeights == b.slide.tableLayout?.rowHeights
              }) else { throw LayoutError.cannotFit("The table pagination geometry changed. Plan again before composing.") }
        // All freshly planned pages share one layout, title, and object slot.
        // Prepare page 0 once and deep-copy its verified title bodies for continuation slides.
        let source = current.pages[0].slide
        let style = objectStyle(layout: source.layout, slot: source.objectSlot?.index)
        let firstPrepared = try prepare(source, title: current.title, columns: [],
            measuredTable: source.tableLayout, resolvedTableStyle: style)
        var prepared: [PreparedSlide] = []
        prepared.reserveCapacity(current.pages.count)
        prepared.append(firstPrepared)
        for page in current.pages.dropFirst() {
            try Task.checkCancellation()
            guard let frame = page.slide.objectFrame,
                  let tableLayout = page.slide.tableLayout,
                  tableLayout.fits, tableLayout.totalHeight <= frame.height else {
                throw LayoutError.cannotFit("The table no longer fits its plan. Plan the slide again before composing it.")
            }
            prepared.append(PreparedSlide(
                bodies: firstPrepared.bodies.map { ($0.0, $0.1.deepCopy()) },
                tableStyle: firstPrepared.tableStyle,
                tableLayout: tableLayout))
        }
        return try writeTablePages(current, prepared: prepared, style: style)
    }

    func writeTablePages(_ current: TemplateTablePaginationPlan, prepared: [PreparedSlide],
                         style: DeckStyle) throws -> [Slide] {
        let initialSlideCount = presentation.slides.count
        var created: [Slide] = []
        do {
            for (page, preparedSlide) in zip(current.pages, prepared) {
                let slide = try write(page.slide, prepared: preparedSlide)
                created.append(slide)
                if let frame = page.slide.captionFrame {
                    let captionShape = try slide.addText(current.caption, in: frame, role: .caption,
                        style: style)
                    captionShape.textFrame?.setMargins(left: .zero, top: .zero, right: .zero, bottom: .zero)
                }
            }
            return created
        } catch {
            for slide in created.reversed() {
                let index = presentation.slides.count - 1
                guard index >= initialSlideCount,
                      let added = try? presentation.slides[index],
                      added.part.uri == slide.part.uri else { break }
                if (try? presentation.slides.remove(at: index)) == nil { break }
            }
            throw error
        }
    }

    // Integer EMU arithmetic accepts exact fits without a floating-point epsilon.
    // Each source row is visited once; no prefix copying or candidate reshaping.
    static func tablePageRanges(heights: [EMU], available: EMU, groups: TableRowGroups = .empty,
                                headerRowCount: Int = 1) throws -> [Range<Int>] {
        guard headerRowCount > 0, headerRowCount <= heights.count,
              let header = groups.height(0..<headerRowCount, in: heights, capacity: available) else {
            throw LayoutError.cannotFit("The repeated header is taller than the available table area.")
        }
        var ranges: [Range<Int>] = [], start = headerRowCount, used = header
        var row = headerRowCount
        while row < heights.count {
            let end = groups.end(startingAt: row)
            guard let height = groups.height(row..<end, in: heights, capacity: available - header) else {
                if end == row + 1 {
                    throw LayoutError.cannotFit("Table row \(row) cannot fit with its repeated header at full text size.")
                }
                throw LayoutError.cannotFit("Table row group \(row)..<\(end) cannot fit with its repeated header at full text size.")
            }
            if height > available - used {
                ranges.append(start..<row); start = row; used = header
            }
            used += height; row = end
        }
        ranges.append(start..<heights.count)
        return ranges
    }
}
