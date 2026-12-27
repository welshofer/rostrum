import Foundation

/// Read-only fallback for classic chart references whose XML cache is absent.
/// Only local A1 cells and one-dimensional ranges are supported. Formula cells
/// contribute their stored result; no formula evaluation or external I/O occurs.
final class ChartWorkbookReader {
    struct Cell {
        let text: String
        let number: Double?
    }
    struct Address: Hashable {
        let column: Int
        let row: Int
        init?(_ reference: String) {
            let utf8 = reference.utf8
            guard !utf8.isEmpty, utf8.count <= 12 else { return nil }
            var index = utf8.startIndex
            let end = utf8.endIndex
            if utf8[index] == 0x24 { // '$'
                index = utf8.index(after: index)
            }
            var column = 0
            var letters = 0
            while index < end {
                let byte = utf8[index]
                if byte >= 65 && byte <= 90 {
                    column = column * 26 + Int(byte - 64)
                } else if byte >= 97 && byte <= 122 {
                    column = column * 26 + Int(byte - 96)
                } else {
                    break
                }
                letters += 1
                if letters > 3 { return nil }
                index = utf8.index(after: index)
            }
            guard letters >= 1, column <= 16_384, index < end else { return nil }
            if utf8[index] == 0x24 { // '$'
                index = utf8.index(after: index)
                guard index < end else { return nil }
            }
            let firstDigit = utf8[index]
            guard firstDigit >= 49 && firstDigit <= 57 else { return nil } // '1'...'9'
            var row = Int(firstDigit - 48)
            var digits = 1
            index = utf8.index(after: index)
            while index < end {
                let byte = utf8[index]
                guard byte >= 48 && byte <= 57 else { return nil } // '0'...'9'
                digits += 1
                if digits > 7 { return nil }
                row = row * 10 + Int(byte - 48)
                index = utf8.index(after: index)
            }
            guard row <= 1_048_576 else { return nil }
            self.column = column; self.row = row
        }
        init(column: Int, row: Int) { self.column = column; self.row = row }
    }
    struct Range {
        let sheet: String
        let start: Address
        let end: Address
        var count: Int { max(end.row - start.row, end.column - start.column) + 1 }
        init?(_ formula: String) {
            guard formula.utf8.count <= 1024 else { return nil }
            let formula = formula.hasPrefix("(") && formula.hasSuffix(")") && formula.count >= 2
                ? String(formula.dropFirst().dropLast()) : formula
            guard !formula.contains("["), !formula.contains("]"),
                  let bang = formula.lastIndex(of: "!") else { return nil }
            var sheet = String(formula[..<bang])
            if sheet.hasPrefix("'") && sheet.hasSuffix("'") && sheet.count >= 2 {
                let inner = String(sheet.dropFirst().dropLast())
                guard !inner.replacingOccurrences(of: "''", with: "").contains("'") else { return nil }
                sheet = inner.replacingOccurrences(of: "''", with: "'")
            } else if !sheet.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "." }) { return nil }
            guard !sheet.isEmpty, !sheet.contains(":"), !sheet.contains("/") else { return nil }
            let cells = formula[formula.index(after: bang)...].split(separator: ":", omittingEmptySubsequences: false)
            guard (1...2).contains(cells.count), let start = Address(String(cells[0])),
                  let end = Address(String(cells.last!)), end.row >= start.row, end.column >= start.column,
                  end.row == start.row || end.column == start.column,
                  max(end.row - start.row, end.column - start.column) < 100_000 else { return nil }
            self.sheet = sheet; self.start = start; self.end = end
        }
    }

    private let sheets: [String: Part]
    private let sharedStrings: [String]
    private var sheetCache: [String: [Address: Cell]] = [:]
    private var unreadableSheets: Set<String> = []

    private static let officeDocumentRelTypes: Set<String> = [
        RelType.officeDocument,
        "http://purl.oclc.org/ooxml/officeDocument/relationships/officeDocument",
    ]
    private static let spreadsheetNamespaces: Set<String> = [
        "http://schemas.openxmlformats.org/spreadsheetml/2006/main",
        "http://purl.oclc.org/ooxml/spreadsheetml/main",
    ]
    private static let relationshipNamespaces: Set<String> = [
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships",
        "http://purl.oclc.org/ooxml/officeDocument/relationships",
    ]
    private static let worksheetRelTypes: Set<String> = [
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet",
        "http://purl.oclc.org/ooxml/officeDocument/relationships/worksheet",
    ]
    private static let sharedStringsRelTypes: Set<String> = [
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships/sharedStrings",
        "http://purl.oclc.org/ooxml/officeDocument/relationships/sharedStrings",
    ]

    private struct Node {
        let element: XML.Element
        let namespaces: [String: String]
        let local: String
        let uri: String

        init(_ element: XML.Element, inherited: [String: String] = [:]) {
            self.element = element
            let hasNS = element.attributes.contains { $0.name == "xmlns" || $0.name.hasPrefix("xmlns:") }
            let scope: [String: String]
            if hasNS {
                var updated = inherited
                for (key, value) in element.attributes {
                    if key == "xmlns" { updated[""] = value }
                    else if key.hasPrefix("xmlns:") { updated[String(key.dropFirst(6))] = value }
                }
                scope = updated
            } else {
                scope = inherited
            }
            self.namespaces = scope
            let (prefix, localName) = Self.splitQName(element.name)
            self.local = localName
            self.uri = scope[prefix] ?? ""
        }

        var children: [Node] {
            var out: [Node] = []
            for child in element.children {
                if case .element(let el) = child { out.append(Node(el, inherited: namespaces)) }
            }
            return out
        }
        func isSheet(_ name: String) -> Bool {
            local == name && ChartWorkbookReader.spreadsheetNamespaces.contains(uri)
        }
        func firstSheetChild(_ name: String) -> Node? {
            for child in element.children {
                guard case .element(let el) = child else { continue }
                let node = Node(el, inherited: namespaces)
                if node.isSheet(name) { return node }
            }
            return nil
        }
        var relationshipID: String? {
            let matches = element.attributes.filter { key, _ in
                let (prefix, localName) = Self.splitQName(key)
                return !prefix.isEmpty && localName == "id"
                    && ChartWorkbookReader.relationshipNamespaces.contains(namespaces[prefix] ?? "")
            }
            return matches.count == 1 ? matches[0].value : nil
        }
        private static func splitQName(_ name: String) -> (prefix: String, local: String) {
            guard let colon = name.firstIndex(of: ":") else { return ("", name) }
            return (String(name[..<colon]), String(name[name.index(after: colon)...]))
        }
    }

    init(data: Data) throws {
        guard data.count <= 64 << 20 else { throw RostrumError.packageInvalid("chart workbook exceeds read budget") }
        let package = try OPCPackage.read(data: data, limits: .init(totalUncompressedBytes: 64 << 20))
        let rootRels = package.rels.items.filter { Self.officeDocumentRelTypes.contains($0.type) }
        guard !rootRels.isEmpty, !rootRels.contains(where: \.isExternal) else {
            throw RostrumError.packageInvalid("chart workbook has no internal workbook part")
        }
        let workbook = try package.part(at: PackURI.resolve(target: rootRels[0].target, relativeTo: "/"))
        let root = Node(try workbook.dom())
        guard root.isSheet("workbook") else { throw RostrumError.packageInvalid("chart data is not a workbook") }
        var sheets: [String: Part] = [:]
        for sheet in root.firstSheetChild("sheets")?.children ?? [] where sheet.isSheet("sheet") {
            guard let name = sheet.element[attribute: "name"], let id = sheet.relationshipID,
                  let rel = workbook.rels.relationship(withId: id), !rel.isExternal,
                  Self.worksheetRelTypes.contains(rel.type),
                  let part = try? package.part(at: PackURI.resolve(target: rel.target, relativeTo: workbook.uri.baseURI)) else { continue }
            sheets[name.lowercased()] = part
        }
        self.sheets = sheets
        if let rel = workbook.rels.items.first(where: { Self.sharedStringsRelTypes.contains($0.type) && !$0.isExternal }),
           let part = try? package.part(at: PackURI.resolve(target: rel.target, relativeTo: workbook.uri.baseURI)),
           let stringsDOM = try? part.dom() {
            let stringsRoot = Node(stringsDOM)
            if stringsRoot.isSheet("sst") {
                let items = stringsRoot.children.filter { $0.isSheet("si") }
                guard items.count <= 1_000_000 else { throw RostrumError.packageInvalid("too many shared chart strings") }
                sharedStrings = items.map(Self.stringContent)
            } else {
                sharedStrings = []
            }
        } else { sharedStrings = [] }
    }

    func cells(for formula: String, limit: Int = .max) -> [Cell?]? {
        guard let range = Range(formula), let part = sheets[range.sheet.lowercased()] else { return nil }
        let name = range.sheet.lowercased()
        guard !unreadableSheets.contains(name) else { return nil }
        if sheetCache[name] == nil {
            guard let dom = try? part.dom() else {
                unreadableSheets.insert(name)
                return nil
            }
            let root = Node(dom)
            guard root.isSheet("worksheet") else {
                unreadableSheets.insert(name)
                return nil
            }
            var values: [Address: Cell] = [:]
            var visited = 0
            for row in root.firstSheetChild("sheetData")?.children ?? [] where row.isSheet("row") {
                for cell in row.children where cell.isSheet("c") {
                    visited += 1
                    guard visited <= 1_000_000 else {
                        unreadableSheets.insert(name)
                        return nil
                    }
                    guard let ref = cell.element[attribute: "r"], let address = Address(ref) else { continue }
                    let raw = cell.firstSheetChild("v")?.element.textContent
                    let result: Cell?
                    switch cell.element[attribute: "t"] ?? "n" {
                    case "s":
                        if let index = raw.flatMap(Int.init), sharedStrings.indices.contains(index) {
                            result = Cell(text: sharedStrings[index], number: nil)
                        } else { result = nil }
                    case "inlineStr": result = cell.firstSheetChild("is").map { Cell(text: Self.stringContent($0), number: nil) }
                    case "str", "d": result = raw.map { Cell(text: SpreadsheetText.unescape($0), number: nil) }
                    case "b": result = raw.flatMap { $0 == "1" ? Cell(text: "TRUE", number: nil) : $0 == "0" ? Cell(text: "FALSE", number: nil) : nil }
                    case "n":
                        if let raw, let number = Self.parseDecimalNumber(raw) { result = Cell(text: raw, number: number) }
                        else { result = nil }
                    default: result = nil // errors and unknown cell types remain gaps
                    }
                    values[address] = result
                }
            }
            sheetCache[name] = values
        }
        let values = sheetCache[name] ?? [:]
        return (0..<min(range.count, max(0, limit))).map { index in
            values[Address(column: range.start.column + (range.start.row == range.end.row ? index : 0),
                           row: range.start.row + (range.start.column == range.end.column ? index : 0))]
        }
    }

    private static func parseDecimalNumber(_ raw: String) -> Double? {
        let bytes = Array(raw.utf8)
        var start = 0
        var end = bytes.count
        while start < end, isXMLWhitespace(bytes[start]) { start += 1 }
        while end > start, isXMLWhitespace(bytes[end - 1]) { end -= 1 }
        guard start < end else { return nil }
        let slice = bytes[start..<end]
        for byte in slice {
            switch byte {
            case 48...57, 43, 45, 46, 69, 101: continue
            default: return nil
            }
        }
        guard let number = Double(String(decoding: slice, as: UTF8.self)),
              number.isFinite else { return nil }
        return number
    }

    private static func isXMLWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }

    private static func stringContent(_ node: Node) -> String {
        SpreadsheetText.unescape(node.children.map { part in
            if part.isSheet("t") { return part.element.textContent }
            if part.isSheet("r") { return part.firstSheetChild("t")?.element.textContent ?? "" }
            return "" // exclude phonetic annotations and foreign namespaces
        })
    }
}
