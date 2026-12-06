import Foundation
import Rostrum

/// An explicit text direction at a source-grid cell. Merge anchors own visible
/// text; directions on covered cells are refused rather than silently ignored.
public struct TableCellTextDirection: Sendable {
    public var row: Int
    public var column: Int
    public var direction: TableTextDirection
    public init(row: Int, column: Int, direction: TableTextDirection) {
        self.row = row; self.column = column; self.direction = direction
    }
}

/// Plain editable cells for a template object slot. Native table styles supply
/// first-row weight, bands and theme references. Columns default
/// to half equal share, half text-length weight; supply weights to choose them.
public struct TemplateTableContent: Sendable {
    public var rows: [[String]]
    public var columnWeights: [Double]?
    public var columnSizing: TableColumnSizing
    /// Rectangular merges in source-grid coordinates. Covered cells must be
    /// empty; no words are discarded. Pagination keeps connected body-row
    /// groups together and repeats merges wholly inside the header prefix.
    /// A merge crossing the header/body boundary requires single-slide composition.
    public var merges: [TableMergeRegion]
    /// Leading source rows repeated on every continuation. Must be in 1...rows.count.
    /// This controls pagination, not styling: native firstRow styling still applies
    /// only to row zero. Additional header rows retain native band/edge styles.
    public var headerRowCount: Int
    /// Sparse source-grid overrides; all other cells remain horizontal.
    /// Measured composition supports horizontal, vertical (90°), and vertical270.
    public var textDirections: [TableCellTextDirection]
    public init(rows: [[String]], columnWeights: [Double]? = nil, columnSizing: TableColumnSizing = .estimated,
                merges: [TableMergeRegion] = [], headerRowCount: Int = 1,
                textDirections: [TableCellTextDirection] = []) {
        self.rows = rows; self.columnWeights = columnWeights; self.columnSizing = columnSizing
        self.merges = merges
        self.headerRowCount = headerRowCount
        self.textDirections = textDirections
    }

    var measuresColumns: Bool { if case .measured = columnSizing { return true }; return false }

    func widths(for width: EMU) throws -> [EMU] {
        let count = try validate()
        let weights: [Double]
        if let columnWeights {
            guard columnWeights.count == count, columnWeights.allSatisfy({ $0.isFinite && $0 > 0 }),
                  columnWeights.reduce(0, +).isFinite else {
                throw LayoutError.cannotFit("Table column weights must be finite, positive and match the grid.")
            }
            weights = columnWeights
        } else {
            let lengths = (0..<count).map { column in
                sqrt(Double(max(4, min(160, rows.map { $0[column].count }.max() ?? 4))))
            }
            let total = lengths.reduce(0, +)
            weights = lengths.map { 0.5 / Double(count) + 0.5 * $0 / total }
        }
        guard width.rawValue >= count else {
            throw LayoutError.cannotFit("Table width is too narrow for \(count) columns.")
        }
        let total = weights.reduce(0, +)
        // Reserve 1 EMU per column so extreme positive weights never round a column
        // to zero, then distribute the remaining EMUs with cumulative rounding so
        // the exact requested width is preserved.
        let distributable = width.rawValue - count
        var offset = 0, cumulative = 0.0
        return weights.enumerated().map { index, weight in
            cumulative += weight
            let end: Int
            if index == count - 1 || distributable == 0 {
                end = distributable
            } else {
                let ratio = min(1.0, max(0.0, cumulative / total))
                let scaled = (Double(distributable) * ratio).rounded()
                if !scaled.isFinite || scaled >= Double(distributable) {
                    end = distributable
                } else {
                    end = min(distributable, max(offset, Int(scaled)))
                }
            }
            defer { offset = end }
            return EMU(1 + (end - offset))
        }
    }

    private func validate() throws -> Int {
        guard let count = rows.first?.count, count > 0, rows.allSatisfy({ $0.count == count }) else {
            throw LayoutError.cannotFit("Table content must be a nonempty rectangular grid.")
        }
        guard headerRowCount > 0, headerRowCount <= rows.count else {
            throw LayoutError.cannotFit("The repeated header count must be between one and the source row count.")
        }
        try validateMerges(columnCount: count)
        var directed = Set<Int>()
        for cell in textDirections {
            guard cell.row >= 0, cell.row < rows.count, cell.column >= 0, cell.column < count,
                  directed.insert(cell.row * count + cell.column).inserted else {
                throw LayoutError.cannotFit("Cell text directions must have unique coordinates inside the table grid.")
            }
            guard [.horizontal, .vertical, .vertical270].contains(cell.direction) else {
                throw LayoutError.cannotFit("Measured tables support only horizontal and 90°/270° cell text.")
            }
        }
        if !directed.isEmpty {
            for merge in merges {
                for row in merge.row..<(merge.row + merge.rowSpan) {
                    for column in merge.column..<(merge.column + merge.columnSpan)
                        where row != merge.row || column != merge.column {
                        guard !directed.contains(row * count + column) else {
                            throw LayoutError.cannotFit("Set text direction on the merge anchor, not a covered cell.")
                        }
                    }
                }
            }
        }
        return count
    }

    private func validateMerges(columnCount: Int) throws {
        if merges.contains(where: { $0.rowSpan != 1 }) {
            var covered = Set<Int>()
            for merge in merges {
                guard merge.row >= 0, merge.row < rows.count, merge.column >= 0, merge.column < columnCount,
                      merge.rowSpan >= 1, merge.rowSpan <= rows.count - merge.row,
                      merge.columnSpan >= 1, merge.columnSpan <= columnCount - merge.column,
                      merge.rowSpan > 1 || merge.columnSpan > 1 else {
                    throw LayoutError.cannotFit("Table merges must be nonoverlapping rectangles inside the grid.")
                }
                for row in merge.row..<(merge.row + merge.rowSpan) {
                    for column in merge.column..<(merge.column + merge.columnSpan) {
                        guard covered.insert(row * columnCount + column).inserted else {
                            throw LayoutError.cannotFit("Table merge rectangles cannot overlap.")
                        }
                        guard (row == merge.row && column == merge.column) || rows[row][column].isEmpty else {
                            throw LayoutError.cannotFit("Covered table cells must be empty; merging cannot discard source text.")
                        }
                    }
                }
            }
            return
        }
        // Keep the existing horizontal-only path allocation-light.
        var previousRow = -1, previousEnd = 0
        for merge in merges.sorted(by: { $0.row == $1.row ? $0.column < $1.column : $0.row < $1.row }) {
            guard merge.row >= 0, merge.row < rows.count, merge.column >= 0, merge.column < columnCount,
                  merge.rowSpan == 1, merge.columnSpan >= 2, merge.columnSpan <= columnCount - merge.column,
                  merge.row != previousRow || merge.column >= previousEnd else {
                throw LayoutError.cannotFit("Table merges must be nonoverlapping horizontal spans inside the grid.")
            }
            let end = merge.column + merge.columnSpan
            guard rows[merge.row][(merge.column + 1)..<end].allSatisfy(\.isEmpty) else {
                throw LayoutError.cannotFit("Covered table cells must be empty; merging cannot discard source text.")
            }
            previousRow = merge.row; previousEnd = end
        }
    }

    func planned(in presentation: Presentation, width: EMU, font: String, size: Double,
                 theme: Theme, pagination: Bool = false, availableHeight: EMU? = nil,
                 fixedColumnWidths: [EMU]? = nil) throws -> TableLayoutPlan {
        guard size.isFinite, (1...4000).contains(size) else { throw LayoutError.cannotFit("Invalid table font size.") }
        // Validate content even when fresh composition uses the accepted widths.
        let widths: [EMU]
        if let fixedColumnWidths { _ = try validate(); widths = fixedColumnWidths }
        else { widths = try self.widths(for: width) }
        let prototype = try Table.layoutPrototype(contents: rows, width: width, font: font, size: size, package: presentation.package)
        try prototype.merge(merges)
        try applyTextDirections(to: prototype)
        if fixedColumnWidths == nil, case .measured(let constraints) = columnSizing {
            return try TableColumnOptimizer(presentation: presentation, table: prototype, theme: theme,
                pagination: pagination, availableHeight: availableHeight,
                headerRowCount: headerRowCount).plan(initial: widths, constraints: constraints)
        }
        return try TableLayoutEngine(presentation: presentation).plan(prototype, columnWidths: widths,
            minimumRowHeight: .points(30), theme: theme, pagination: pagination)
    }

    func applyTextDirections(to table: Table) throws {
        try table.setLayoutTextDirections(textDirections.map { ($0.row, $0.column, $0.direction) })
    }
}
