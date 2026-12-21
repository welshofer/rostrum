import Foundation
import Rostrum

/// A read-only projection of actual table payloads, independent of prefix spelling.
/// Matches DeckOutline's physical-cell policy: merge continuations keep their
/// stored text, absent grid cells are blank, and paragraphs retain line breaks.
enum TableTextExtractor {
    static let maximumTotalCells = 1_000_000
    struct Result {
        var tables: [TableInspection] = []
        var warnings: [String] = []
        var budgetExceeded = false
    }
    struct BudgetError: Swift.Error, CustomStringConvertible {
        var description: String { "Table text exceeds the \(maximumTotalCells)-cell inspection budget." }
    }
    private static let presentation = "http://schemas.openxmlformats.org/presentationml/2006/main"
    private static let drawing = "http://schemas.openxmlformats.org/drawingml/2006/main"

    /// Check before the legacy outline can materialize a ragged dense matrix.
    /// Its lexical readers may also recognize namespace lookalikes; conservatively
    /// bound that matrix independently, without treating it as semantic table text.
    static func preflight(_ deck: Presentation) throws {
        var semanticCells = maximumTotalCells, lexicalCells = maximumTotalCells
        try Task.checkCancellation()
        for entry in deck.slides.indexedSnapshot() {
            try Task.checkCancellation()
            guard let slide = try? entry.get() else { continue }
            if let root = try? slide.part.dom(),
               extract(in: root, remainingCells: &semanticCells, includeText: false).budgetExceeded {
                throw BudgetError()
            }
            for shape in DeckDetailExtractor.flatten(slide.shapes.all) {
                guard let table = (shape as? TableFrame)?.table else { continue }
                let rows = table.rowCount, columns = table.columnCount
                guard columns > 0 else { continue }
                guard rows <= lexicalCells / columns else { throw BudgetError() }
                lexicalCells -= rows * columns
            }
        }
    }

    static func extract(in root: XML.Element, remainingCells: inout Int, includeText: Bool = true) -> Result {
        var result = Result()
        let slide = ScopedXMLElement(root)
        guard slide.matches("sld", namespace: presentation),
              let common = slide.first("cSld", namespace: presentation),
              let tree = common.first("spTree", namespace: presentation) else { return result }
        var pending = tree.children.reversed()
        while let shape = pending.popLast() {
            if shape.matches("grpSp", namespace: presentation) {
                pending.append(contentsOf: shape.children.reversed())
                continue
            }
            guard shape.matches("graphicFrame", namespace: presentation),
                  let graphic = shape.first("graphic", namespace: drawing),
                  let data = graphic.first("graphicData", namespace: drawing),
                  data.element[attribute: "uri"] == GraphicDataURI.table,
                  let table = data.first("tbl", namespace: drawing) else { continue }
            let index = result.tables.count
            let rows = table.childCount("tr", namespace: drawing)
            let columns = table.first("tblGrid", namespace: drawing)?.childCount("gridCol", namespace: drawing) ?? 0
            guard rows > 0, columns > 0 else {
                result.tables.append(TableInspection(index: index, rows: []))
                result.warnings.append("table \(index + 1): no readable rows or grid columns")
                continue
            }
            // A small ragged XML table can otherwise demand rows × grid-width
            // blank strings. Share this budget across all slides in an operation.
            guard remainingCells >= 0, rows <= remainingCells / columns else {
                result.budgetExceeded = true
                result.tables.append(TableInspection(index: index, rows: []))
                result.warnings.append("table \(index + 1): text omitted because the \(maximumTotalCells)-cell inspection budget was exceeded")
                continue
            }
            remainingCells -= rows * columns
            guard includeText else { continue }
            var values: [[String]] = []
            values.reserveCapacity(rows)
            for row in table.children where row.matches("tr", namespace: drawing) {
                var cells = Array(repeating: "", count: columns)
                var column = 0
                for cell in row.children where cell.matches("tc", namespace: drawing) {
                    if let body = cell.first("txBody", namespace: drawing) {
                        cells[column] = body.children("p", namespace: drawing).map(paragraphText)
                            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    column += 1
                    if column == columns { break }
                }
                values.append(cells)
            }
            result.tables.append(TableInspection(index: index, rows: values))
        }
        return result
    }

    private static func paragraphText(_ paragraph: ScopedXMLElement) -> String {
        var result = ""
        for child in paragraph.children {
            if child.matches("r", namespace: drawing) || child.matches("fld", namespace: drawing) {
                result += child.first("t", namespace: drawing)?.element.textContent ?? ""
            } else if child.matches("br", namespace: drawing) { result += "\n" }
        }
        return result
    }
}
