import Foundation
import Rostrum

/// Width-independent inputs. Keep exact XML bytes in the measurement identity:
/// Swift String equality would alias canonically equivalent source text.
struct TableCellInput {
    struct Key: Hashable {
        let body: Data, style: Data
        let left: Double, top: Double, right: Double, bottom: Double
        let rotated: Bool
        // Width trials reuse immutable bytes. Hash them once per input; retain
        // exact equality so hash collisions cannot alias text or geometry.
        private let fingerprint: Int

        init(body: Data, style: Data, left: Double, top: Double, right: Double, bottom: Double, rotated: Bool) {
            self.body = body; self.style = style
            self.left = left; self.top = top; self.right = right; self.bottom = bottom
            self.rotated = rotated
            var hasher = Hasher()
            hasher.combine(body); hasher.combine(style)
            hasher.combine(left); hasher.combine(top); hasher.combine(right); hasher.combine(bottom)
            hasher.combine(rotated)
            fingerprint = hasher.finalize()
        }

        func hash(into hasher: inout Hasher) { hasher.combine(fingerprint) }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.fingerprint == rhs.fingerprint && lhs.body == rhs.body && lhs.style == rhs.style
                && lhs.left == rhs.left && lhs.top == rhs.top && lhs.right == rhs.right
                && lhs.bottom == rhs.bottom && lhs.rotated == rhs.rotated
        }
    }
    var body: XML.Element
    var style: XML.Element
    let insets: (left: Double, top: Double, right: Double, bottom: Double)
    let rotated: Bool
    let issues: [TableLayoutIssue]
    let key: Key?
    var preparation: RichTextLayout.Preparation?

    private static func hasNonZeroLineSpacingReduction(_ bodyPr: XML.Element?) -> Bool {
        guard let raw = bodyPr?.firstChild(named: "a:normAutofit")?[attribute: "lnSpcReduction"] else {
            return false
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let numeric = trimmed.hasSuffix("%") ? Substring(trimmed.dropLast()) : Substring(trimmed)
        guard let value = Double(numeric), value.isFinite else { return false }
        return value != 0
    }

    private static func hasDynamicField(in body: XML.Element) -> Bool {
        for node in body.children {
            guard case .element(let p) = node, p.name == "a:p" else { continue }
            for child in p.children {
                if case .element(let el) = child, el.name == "a:fld" { return true }
            }
        }
        return false
    }

    static func resolve(source: inout TableLayoutSource, row: Int, column: Int,
                        pagination: Bool) -> [TableCellInput] {
        // For body rows (row > 0), (1, 3), (2, 4), and (1, 2) cover every distinct
        // bandRow parity and lastRow state; (2, 3) always matches (1, 2) or (2, 4).
        let positions: [(Int, Int)] = pagination
            ? (row == 0 ? [(0, source.rowCount == 1 ? 1 : 2)] : [(1, 3), (2, 4), (1, 2)])
            : [(row, source.rowCount)]
        var seenStyles: [Data] = []
        seenStyles.reserveCapacity(positions.count)
        var result: [TableCellInput] = []
        result.reserveCapacity(positions.count)
        var bodyBytes: Data?
        var cellBody: XML.Element?
        var margins: (left: Double, top: Double, right: Double, bottom: Double) = (0, 0, 0, 0)
        var rotated = false
        var issues: [TableLayoutIssue] = []
        for (index, (styleRow, count)) in positions.enumerated() {
            let cell = source.cell(row: row, column: column, styleRow: styleRow, styleRowCount: count)
            if index == 0 {
                cellBody = cell.body
                margins = cell.insets
                let bodyPr = cell.body.firstChild(named: "a:bodyPr")
                rotated = cell.direction == "vert" || cell.direction == "vert270"
                if (!rotated && cell.direction != "horz") || (bodyPr?[attribute: "vert"].map { $0 != "horz" } ?? false) {
                    issues.append(.verticalText)
                }
                if Double(bodyPr?[attribute: "rot"] ?? "0") != 0 { issues.append(.rotatedText) }
                if Int(bodyPr?[attribute: "numCol"] ?? "1") != 1 { issues.append(.multipleTextColumns) }
                if hasDynamicField(in: cell.body) { issues.append(.dynamicField) }
                if hasNonZeroLineSpacingReduction(bodyPr) { issues.append(.lineSpacingReduction) }
                if !margins.left.isFinite || margins.left < 0
                    || !margins.top.isFinite || margins.top < 0
                    || !margins.right.isFinite || margins.right < 0
                    || !margins.bottom.isFinite || margins.bottom < 0 {
                    issues.append(.invalidInsets)
                }
                if !issues.isEmpty {
                    // Issues depend only on the physical cell, not its pagination style position.
                    return [TableCellInput(body: cell.body, style: cell.textStyle, insets: margins,
                                           rotated: rotated, issues: issues, key: nil)]
                }
            }
            let style = cell.textStyleBytes
            if seenStyles.contains(style) { continue }
            seenStyles.append(style)
            let resolvedBody = cellBody ?? cell.body
            if bodyBytes == nil { bodyBytes = Data(resolvedBody.serialized().utf8) }
            let key = Key(body: bodyBytes!, style: style, left: margins.left, top: margins.top,
                          right: margins.right, bottom: margins.bottom, rotated: rotated)
            result.append(TableCellInput(body: resolvedBody, style: cell.textStyle, insets: margins,
                                         rotated: rotated, issues: issues, key: key))
        }
        return result
    }
}

/// Belongs to one immutable table/search, never to the engine or presentation.
/// These payload budgets complement the entry limits; they are not heap sizes.
final class TableCellPreparation {
    private struct Position: Hashable { let row: Int, column: Int; let pagination: Bool }
    private struct Text {
        let body: XML.Element, style: XML.Element
        let preparation: RichTextLayout.Preparation
    }
    private struct Cell { let inputs: [TableCellInput]; let prepared: Bool }
    private var cells: [Position: Cell] = [:]
    private var texts: [TableCellInput.Key: Text] = [:]
    private var remainingCells = 2_097_152, remainingText = 1_048_576
    let fragments = RichTextLayout.FragmentMeasurements()
    var cellCount: Int { cells.count }
    var textCount: Int { texts.count }

    func inputs(source: inout TableLayoutSource, row: Int, column: Int, pagination: Bool,
                prepareText: Bool) -> [TableCellInput] {
        let position = Position(row: row, column: column, pagination: pagination)
        let cached = cells[position]
        if let cached, cached.prepared || !prepareText { return cached.inputs }
        var inputs = cached?.inputs ?? TableCellInput.resolve(source: &source, row: row, column: column, pagination: pagination)
        if prepareText {
            for index in inputs.indices {
                guard let text = text(for: inputs[index]) else { continue }
                inputs[index].body = text.body
                inputs[index].style = text.style
                inputs[index].preparation = text.preparation
            }
        }
        if cached != nil { cells[position] = Cell(inputs: inputs, prepared: prepareText) }
        else {
            let cost = inputs.reduce(0) { $0 + ($1.key.map { $0.body.count + $0.style.count } ?? 0) + 256 }
            if cells.count < 8192, cost <= remainingCells {
                cells[position] = Cell(inputs: inputs, prepared: prepareText); remainingCells -= cost
            }
        }
        return inputs
    }

    /// Text preparation begins after the baseline. Retained cells hold the
    /// resolved context, so later trials need no canonical-text dictionary lookup.
    private func text(for input: TableCellInput) -> Text? {
        guard let key = input.key else { return nil }
        if let cached = texts[key] { return cached }
        let bytes = key.body.count + key.style.count + 256
        guard texts.count < 1024, bytes <= remainingText else { return nil }
        // Equal bytes share one canonical read-only body. Preparation keys
        // paragraphs by identity, and each inherited style has its own Text.
        let text = Text(body: input.body, style: input.style,
            preparation: .init(fragments: fragments))
        texts[key] = text; remainingText -= bytes
        return text
    }
}
