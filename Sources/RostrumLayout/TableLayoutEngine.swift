import Foundation
import Rostrum

public enum TableLayoutIssue: String, Sendable {
    case mergedCell, verticalText, rotatedText, multipleTextColumns, dynamicField, lineSpacingReduction
    case horizontalOverflow, lineLimit, invalidInsets, heightLimit
    /// Rotated-height selection could not preserve the normal word boundaries.
    case wordSplit
}

public struct TableCellLayout: Sendable {
    public let row: Int
    public let column: Int
    /// Full height required by this visible cell, across all rowSpan rows.
    /// Merge continuations contribute zero.
    public let requiredHeight: EMU
    public let issues: [TableLayoutIssue]
    public let diagnostics: [ShapingDiagnostic]
    /// Rows measured together at a merge's anchor, otherwise one.
    public var rowSpan: Int { Int(rows) }
    /// Columns measured together at a merge's anchor, otherwise one.
    public var columnSpan: Int { Int(max(1, span)) }
    /// Covered cells contribute no height, issues or diagnostics.
    /// Their source XML remains untouched by planning.
    public var isMergeContinuation: Bool { span == 0 }
    // OOXML rowSpan/gridSpan are positive xsd:int values. Keep both in the
    // original metadata word so ordinary cell arrays/caches do not grow.
    // Zero columns marks a continuation. The planner validates the range.
    private let rows: Int32
    private let span: Int32

    init(row: Int, column: Int, requiredHeight: EMU, issues: [TableLayoutIssue], diagnostics: [ShapingDiagnostic],
         columnSpan: Int = 1, rowSpan: Int = 1, isMergeContinuation: Bool = false) {
        self.row = row; self.column = column; self.requiredHeight = requiredHeight
        self.issues = issues; self.diagnostics = diagnostics
        rows = Int32(rowSpan)
        span = isMergeContinuation ? 0 : Int32(columnSpan)
    }
}

/// A read-only measurement of native cells with horizontal or quarter-turn text, including row
/// and column spans. Cells remain in physical row-major order. Apply
/// columnWidths and rowHeights only after checking fits. No font shrinking or
/// pagination is implied; diagnostics retain font substitution information.
public struct TableLayoutPlan: Sendable {
    public let columnWidths: [EMU]
    public let rowHeights: [EMU]
    public let cells: [TableCellLayout]
    public let totalHeight: EMU
    public let fits: Bool
    /// Present only when measured column sizing was requested.
    public internal(set) var columnSearch: TableColumnSearchSummary? = nil
}

/// Operation-local reuse for column trials on one immutable prospective table.
/// No entry survives changes to content, styles, themes or registered fonts.
final class TableColumnMeasurements {
    private struct UnmergedKey: Hashable { let column: Int; let width: EMU }
    struct Key: Hashable { let column: Int; let width: EMU; var spanWidths: [EMU] = [] }
    struct Column {
        let cells: [TableCellLayout]; let occupiedWidth: EMU
        var spanningOccupiedWidths: [Int: EMU] = [:]
    }
    var source: TableLayoutSource
    private var unmergedColumns: [UnmergedKey: Column] = [:]
    private(set) var columns: [Key: Column] = [:]
    var occupiedWidths: [EMU] = []
    var measuredCells = 0, reusedCells = 0
    // Source-grid indices are width-independent within this immutable search.
    var rotatedCells: Set<Int> = []
    private var remainingCells = 32_768
    private let spans: [Int: [Int]]
    var hasSpans: Bool { !spans.isEmpty }
    let preparation = TableCellPreparation()
    init(table: Table, theme: Theme) throws {
        source = try TableLayoutSource(table: table, theme: theme)
        var spans: [Int: Set<Int>] = [:]
        for region in source.merges where region.columnSpan > 1 {
            spans[region.column, default: []].insert(region.columnSpan)
        }
        self.spans = spans.mapValues { $0.sorted() }
    }
    private func spannedKey(for column: Int, widths: [EMU], columnSpans: [Int]) -> Key {
        Key(column: column, width: widths[column], spanWidths: columnSpans.map {
            widths[column..<(column + $0)].reduce(.zero, +)
        })
    }
    func cachedColumn(at column: Int, widths: [EMU]) -> Column? {
        if let columnSpans = spans[column] {
            return columns[spannedKey(for: column, widths: widths, columnSpans: columnSpans)]
        }
        return unmergedColumns[UnmergedKey(column: column, width: widths[column])]
    }
    func missingCells(for widths: [EMU]) -> Int {
        var missing = 0
        for column in widths.indices where cachedColumn(at: column, widths: widths) == nil {
            missing += 1
        }
        return missing * source.rowCount
    }
    func retain(_ columnData: Column, at column: Int, widths: [EMU]) {
        guard columns.count + unmergedColumns.count < 128, columnData.cells.count <= remainingCells else { return }
        if let columnSpans = spans[column] {
            columns[spannedKey(for: column, widths: widths, columnSpans: columnSpans)] = columnData
        } else {
            unmergedColumns[UnmergedKey(column: column, width: widths[column])] = columnData
        }
        remainingCells -= columnData.cells.count
    }
}

public final class TableLayoutEngine {
    public let presentation: Presentation
    public init(presentation: Presentation) { self.presentation = presentation }

    /// Uses registered fonts and the table's owning theme (or an explicit theme).
    /// Fixed column widths are caller supplied; nil retains the saved grid.
    /// Invalid grids/dimensions throw. Unsupported cells produce a non-fitting
    /// plan with cell coordinates and issues, without changing the document.
    /// Ordinary cells and minimumRowHeight establish row minima. Multi-row
    /// anchors then share any height deficit equally across their rows, in
    /// row-major order; indivisible EMUs go to earlier rows. Saved heights are
    /// not minima. This is deterministic fitting, not PowerPoint native autofit.
    public func plan(_ table: Table, columnWidths: [EMU]? = nil,
                     minimumRowHeight: EMU = .zero, maximumHeight: EMU? = nil,
                     theme: Theme? = nil) throws -> TableLayoutPlan {
        try plan(table, columnWidths: columnWidths, minimumRowHeight: minimumRowHeight,
                 maximumHeight: maximumHeight, theme: theme, pagination: false)
    }

    // Pagination keeps native first-row styling and may move body rows between
    // band/edge regions. Additional header rows use the same conservative envelope. Measure each distinct effective style once per cell, reserving
    // the largest height. This bounded envelope keeps partitioning linear.
    func plan(_ table: Table, columnWidths: [EMU]?, minimumRowHeight: EMU,
              maximumHeight: EMU? = nil, theme: Theme?, pagination: Bool,
              reuse: TableColumnMeasurements? = nil) throws -> TableLayoutPlan {
        try Task.checkCancellation()
        let theme = theme ?? table.layoutTheme(fallback: presentation.theme)
        var source = try reuse?.source ?? TableLayoutSource(table: table, theme: theme)
        defer { reuse?.source = source }
        let widths = columnWidths ?? source.columnWidths
        let limit = EMU.points(1_000_000)
        var totalWidthRaw = 0
        var widthsValid = !widths.isEmpty && widths.count == source.columnWidths.count
        if widthsValid {
            for w in widths {
                if w.rawValue <= 0 || w.rawValue > limit.rawValue || w.rawValue > limit.rawValue - totalWidthRaw {
                    widthsValid = false
                    break
                }
                totalWidthRaw += w.rawValue
            }
        }
        guard widthsValid, source.rowCount > 0,
              source.merges.allSatisfy({ $0.rowSpan <= Int(Int32.max) && $0.columnSpan <= Int(Int32.max) }),
              minimumRowHeight >= .zero, minimumRowHeight <= limit,
              maximumHeight.map({ $0 >= .zero && $0 <= limit }) ?? true else {
            throw LayoutError.cannotFit("Table dimensions must be positive, bounded and match its grid.")
        }
        struct Key: Hashable {
            let input: TableCellInput.Key
            let width: EMU
        }
        struct Measurement { let height: EMU; let occupiedWidth: EMU; let issues: [TableLayoutIssue]; let diagnostics: [ShapingDiagnostic] }
        // Exact bytes avoid Swift String's canonical-equivalence aliasing. This
        // cache belongs to one operation: edits and newly registered fonts are live.
        var cache: [Key: Measurement] = [:], remainingBytes = 262_144
        var heights = [EMU](repeating: minimumRowHeight, count: source.rowCount)
        var cells: [TableCellLayout] = []
        // The physical grid is already validated. Allocate once instead of
        // repeatedly copying cell metadata as every width trial grows its array.
        cells.reserveCapacity(source.rowCount * widths.count)
        let cachedColumns = reuse.map { reuse in widths.indices.map { reuse.cachedColumn(at: $0, widths: widths) } }
        var occupiedWidths = reuse.map { _ in [EMU](repeating: .zero, count: widths.count) } ?? []
        if let cachedColumns {
            for column in widths.indices {
                if let cached = cachedColumns[column] {
                    occupiedWidths[column] = cached.occupiedWidth
                }
            }
        }
        var occupiedSpans = reuse?.hasSpans == true
            ? cachedColumns!.map { $0?.spanningOccupiedWidths ?? [:] } : []
        let hasSpans = !source.merges.isEmpty
        let hasRowSpans = source.merges.contains { $0.rowSpan > 1 }
        var rotatedCells = Set<Int>()
        var uncachedRotatedInputs: [Int: [TableCellInput]] = [:]
        for row in 0..<source.rowCount {
            try Task.checkCancellation()
            for column in widths.indices {
                if let cached = cachedColumns?[column] {
                    let cell = cached.cells[row]
                    if !hasRowSpans || cell.rowSpan == 1 { heights[row] = max(heights[row], cell.requiredHeight) }
                    cells.append(cell)
                    continue
                }
                let extent = hasSpans ? source.span(row: row, column: column) : (rows: 1, columns: 1)
                let span = extent.columns
                if span == 0 {
                    cells.append(TableCellLayout(row: row, column: column, requiredHeight: .zero,
                        issues: [], diagnostics: [], isMergeContinuation: true))
                    continue
                }
                let cellWidth = span == 1 ? widths[column] : widths[column..<(column + span)].reduce(.zero, +)
                var inputs = reuse?.preparation.inputs(source: &source, row: row, column: column, pagination: pagination,
                    prepareText: (reuse?.measuredCells ?? 0) > 0)
                    ?? TableCellInput.resolve(source: &source, row: row, column: column, pagination: pagination)
                var cellHeight = EMU.zero
                var cellIssues: [TableLayoutIssue] = [], diagnostics: [ShapingDiagnostic] = []
                let cellIndex = cells.count
                let isRotated = inputs.first?.rotated == true
                if isRotated {
                    rotatedCells.insert(cellIndex)
                    if reuse == nil {
                        for idx in inputs.indices where inputs[idx].preparation == nil && inputs[idx].issues.isEmpty {
                            inputs[idx].preparation = .init(fragments: reuse?.preparation.fragments ?? .init())
                        }
                        uncachedRotatedInputs[cellIndex] = inputs
                    }
                }
                for input in inputs {
                    let margins = input.insets
                    var issues = input.issues
                    let measurement: Measurement
                    if !issues.isEmpty { measurement = Measurement(height: .zero, occupiedWidth: .zero, issues: issues, diagnostics: []) }
                    else {
                        let key = Key(input: input.key!, width: cellWidth)
                        if let cached = cache[key] { measurement = cached }
                        else {
                            if input.rotated {
                                let rotated = RotatedTableCellMeasurement(input: input, width: cellWidth,
                                    fonts: presentation.fonts, theme: theme,
                                    fragments: reuse?.preparation.fragments)
                                measurement = Measurement(height: rotated.height, occupiedWidth: rotated.occupiedWidth,
                                    issues: rotated.issues, diagnostics: rotated.diagnostics)
                            } else {
                                let geometry = RichTextLayout(textBody: input.body, width: cellWidth.points, height: limit.points,
                                    fonts: presentation.fonts, theme: theme, inheritedStyles: [input.style], maxLines: 65,
                                    insets: margins, verticalAnchor: "t", context: .tableCell, preparation: input.preparation)
                                if geometry.truncated || geometry.lines.count > 64 { issues.append(.lineLimit) }
                                if geometry.overflowsWidth { issues.append(.horizontalOverflow) }
                                if margins.left + margins.right >= cellWidth.points { issues.append(.horizontalOverflow) }
                                let required = geometry.contentHeight + margins.top + margins.bottom
                                let measuredHeight: EMU
                                if !required.isFinite || required > limit.points {
                                    issues.append(.heightLimit)
                                    measuredHeight = limit
                                } else if required <= 0 {
                                    measuredHeight = .zero
                                } else {
                                    // Round upwards at EMU precision so serialization cannot make
                                    // a measured cell shorter than the accepted line geometry.
                                    let emu = ceil(required * Double(EMU.perPoint))
                                    measuredHeight = emu >= Double(limit.rawValue) ? limit : EMU(Int(emu))
                                }
                                measurement = Measurement(height: measuredHeight,
                                    occupiedWidth: reuse == nil ? .zero : .points(ceil((geometry.lines.map(\.width).max() ?? 0)
                                        + margins.left + margins.right)),
                                    issues: issues, diagnostics: geometry.diagnostics)
                            }
                            let cost = key.input.body.count + key.input.style.count + 256
                            if cache.count < 1024 && cost <= remainingBytes {
                                cache[key] = measurement; remainingBytes -= cost
                            }
                        }
                    }
                    cellHeight = max(cellHeight, measurement.height)
                    if reuse != nil {
                        if span == 1 { occupiedWidths[column] = max(occupiedWidths[column], measurement.occupiedWidth) }
                        else { occupiedSpans[column][span] = max(occupiedSpans[column][span] ?? .zero, measurement.occupiedWidth) }
                    }
                    for issue in measurement.issues where !cellIssues.contains(issue) { cellIssues.append(issue) }
                    for diagnostic in measurement.diagnostics where !diagnostics.contains(diagnostic) { diagnostics.append(diagnostic) }
                }
                if !hasRowSpans || extent.rows == 1 { heights[row] = max(heights[row], cellHeight) }
                cells.append(TableCellLayout(row: row, column: column, requiredHeight: cellHeight,
                    issues: cellIssues, diagnostics: diagnostics, columnSpan: span, rowSpan: extent.rows))
            }
        }
        if let reuse {
            reuse.rotatedCells.formUnion(rotatedCells)
            rotatedCells = reuse.rotatedCells
        }
        if hasRowSpans {
            // Recompute after every width trial, including column-cache hits:
            // a span's deficit depends on ordinary cells in other columns too.
            // Only grow rows, so intersecting row ranges retain earlier fits.
            // source.merges is guaranteed row-major by TableMergeTopology.
            for region in source.merges where region.rowSpan > 1 {
                let cell = cells[region.row * widths.count + region.column]
                let rows = cell.row..<(cell.row + cell.rowSpan)
                var deficit = cell.requiredHeight
                for row in rows { deficit -= min(deficit, heights[row]) }
                guard deficit > .zero else { continue }
                let share = deficit.rawValue / cell.rowSpan, remainder = deficit.rawValue % cell.rowSpan
                for row in rows {
                    heights[row] += EMU(share + (row - cell.row < remainder ? 1 : 0))
                }
            }
        }
        if let reuse, let cachedColumns {
            for column in widths.indices {
                if cachedColumns[column] != nil { reuse.reusedCells += source.rowCount }
                else {
                    reuse.measuredCells += source.rowCount
                    reuse.retain(.init(cells: (0..<source.rowCount).map { cells[$0 * widths.count + column] },
                        occupiedWidth: occupiedWidths[column],
                        spanningOccupiedWidths: occupiedSpans.isEmpty ? [:] : occupiedSpans[column]), at: column, widths: widths)
                }
            }
            // A span constrains the combined width, not each constituent column.
            // Reserve any unmet demand in the column with the greatest ordinary
            // text demand, leaving short columns free to donate within a span.
            // These deterministic hints only seed trials; actual wrapping still
            // decides fit and score. Recompute them even on column-cache hits.
            let ordinaryWidths = occupiedWidths
            for column in occupiedSpans.indices {
                for span in occupiedSpans[column].keys.sorted() {
                    let occupied = occupiedSpans[column][span]!
                    let columns = column..<(column + span)
                    var remaining = occupied
                    for index in columns { remaining -= min(remaining, occupiedWidths[index]) }
                    guard remaining > .zero else { continue }
                    let receiver = columns.max {
                        ordinaryWidths[$0] == ordinaryWidths[$1] ? $0 > $1 : ordinaryWidths[$0] < ordinaryWidths[$1]
                    }!
                    occupiedWidths[receiver] += remaining
                }
            }
            reuse.occupiedWidths = occupiedWidths
        }
        // Neighboring cells and intersecting row spans can increase a rotated
        // cell's final inline extent. Recheck that exact saved rectangle after
        // distributing every deficit; mixed metrics need not wrap monotonically.
        // Do not retain these final-fit issues in the per-column cache: another
        // column trial can produce different shared row heights.
        for index in rotatedCells.sorted() {
            try Task.checkCancellation()
            let cell = cells[index]
            guard cell.issues.isEmpty else { continue }
            let width = widths[cell.column..<(cell.column + cell.columnSpan)].reduce(.zero, +)
            let height = heights[cell.row..<(cell.row + cell.rowSpan)].reduce(.zero, +)
            let inputs = reuse?.preparation.inputs(source: &source, row: cell.row, column: cell.column,
                pagination: pagination, prepareText: true)
                ?? uncachedRotatedInputs[index]
                ?? TableCellInput.resolve(source: &source, row: cell.row, column: cell.column, pagination: pagination)
            // Single-style rotated cells were already verified at their exact requiredHeight.
            if inputs.count == 1 && height == cell.requiredHeight { continue }
            var issues = cell.issues, diagnostics = cell.diagnostics
            for input in inputs {
                let geometry = RotatedTableCellMeasurement.layout(input, width: width, height: height,
                    fonts: presentation.fonts, theme: theme)
                for issue in RotatedTableCellMeasurement.issues(geometry, input: input, width: width, height: height)
                    where !issues.contains(issue) { issues.append(issue) }
                for diagnostic in geometry.diagnostics where !diagnostics.contains(diagnostic) { diagnostics.append(diagnostic) }
            }
            cells[index] = TableCellLayout(row: cell.row, column: cell.column, requiredHeight: cell.requiredHeight,
                issues: issues, diagnostics: diagnostics, columnSpan: cell.columnSpan, rowSpan: cell.rowSpan)
        }
        var totalRaw = 0
        var totalExceedsLimit = false
        for h in heights {
            if h.rawValue > limit.rawValue - totalRaw {
                totalRaw = limit.rawValue
                totalExceedsLimit = true
                break
            }
            totalRaw += h.rawValue
        }
        let totalHeight = EMU(totalRaw)
        return TableLayoutPlan(columnWidths: widths, rowHeights: heights, cells: cells, totalHeight: totalHeight,
            fits: !totalExceedsLimit && cells.allSatisfy { $0.issues.isEmpty }
                && (maximumHeight.map { totalHeight <= $0 } ?? true))
    }
}
