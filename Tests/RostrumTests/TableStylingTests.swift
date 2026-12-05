import Foundation
import Testing
@testable import Rostrum

@Suite struct TableStylingTests {
    private let frame = Rect(x: .inches(1), y: .inches(1), width: .inches(9), height: .inches(4))

    private func tableDOM(_ deck: Presentation) throws -> XML.Element {
        try deck.slides[0].part.dom().firstChild(named: "p:cSld")!.firstChild(named: "p:spTree")!
            .firstChild(named: "p:graphicFrame")!
    }
    private func tbl(_ gf: XML.Element) -> XML.Element {
        gf.firstChild(named: "a:graphic")!.firstChild(named: "a:graphicData")!.firstChild(named: "a:tbl")!
    }
    private func cellFill(_ t: XML.Element, _ r: Int, _ c: Int) -> String? {
        t.children(named: "a:tr")[r].children(named: "a:tc")[c]
            .firstChild(named: "a:tcPr")?.firstChild(named: "a:solidFill")?.firstChild(named: "a:srgbClr")?[attribute: "val"]
    }

    @Test func columnWidthsSetGridColsAndFrameExtent() throws {
        let deck = try Presentation()
        let table = try deck.slides[0].shapes.addTable(rows: 2, columns: 3, frame: frame)
        table.columnWidths([.inches(4), .inches(2.5), .inches(2.5)])
        let gf = try tableDOM(deck)
        let cols = tbl(gf).firstChild(named: "a:tblGrid")!.children(named: "a:gridCol")
        #expect(cols[0][attribute: "w"] == String(EMU.inches(4).rawValue))
        #expect(cols[2][attribute: "w"] == String(EMU.inches(2.5).rawValue))
        // The graphic frame's extent tracks the sum.
        let cx = gf.firstChild(named: "p:xfrm")!.firstChild(named: "a:ext")![attribute: "cx"]
        #expect(cx == String(EMU.inches(9).rawValue))
    }

    @Test func brandHeaderFillsPrimaryWithAutoContrastText() throws {
        let deck = try Presentation()
        let s = deck.style
        let table = try deck.slides[0].shapes.addTable(rows: 3, columns: 2, frame: frame)
        table.setContents([["Metric", "Value"], ["ARR", "18.4"], ["NPS", "47"]]).header(style: s)
        let t = tbl(try tableDOM(deck))
        #expect(cellFill(t, 0, 0) == s.primary.hex)
        // Header text auto-contrasts on the primary fill.
        let run = t.children(named: "a:tr")[0].children(named: "a:tc")[0]
            .firstChild(named: "a:txBody")!.firstChild(named: "a:p")!.firstChild(named: "a:r")!
        #expect(run.firstChild(named: "a:rPr")?.firstChild(named: "a:solidFill")?.firstChild(named: "a:srgbClr")?[attribute: "val"]
                == s.textColor(on: s.primary).hex)
        // Built-in style neutralized: no firstRow/bandRow flags.
        let tblPr = t.firstChild(named: "a:tblPr")!
        #expect(tblPr[attribute: "firstRow"] == nil && tblPr[attribute: "bandRow"] == nil)
        #expect(tblPr.firstChild(named: "a:tableStyleId")?.textContent == Table.noStyleGUID)
    }

    @Test func bandedRowsAlternateFills() throws {
        let deck = try Presentation()
        let s = deck.style
        let table = try deck.slides[0].shapes.addTable(rows: 5, columns: 2, frame: frame)
        table.styleBanded(style: s)
        let t = tbl(try tableDOM(deck))
        #expect(cellFill(t, 0, 0) == s.primary.hex)                                    // header
        let band1 = s.surface.hex
        let band2 = s.primary.mixed(with: s.surface, amount: 0.90).hex
        #expect(cellFill(t, 1, 0) == band1)
        #expect(cellFill(t, 2, 0) == band2)
        #expect(cellFill(t, 3, 0) == band1)
    }

    @Test func cellPaddingWritesMarginsAndKeepsSchemaOrder() throws {
        let deck = try Presentation()
        let table = try deck.slides[0].shapes.addTable(rows: 2, columns: 2, frame: frame)
        table.styleBanded(style: deck.style)
            .cellPadding(left: .points(6), top: .points(4), right: .points(6), bottom: .points(4))
        let tcPr = tbl(try tableDOM(deck)).children(named: "a:tr")[0].children(named: "a:tc")[0].firstChild(named: "a:tcPr")!
        #expect(tcPr[attribute: "marL"] == String(EMU.points(6).rawValue))
        #expect(tcPr[attribute: "marT"] == String(EMU.points(4).rawValue))
        // Fill is the only tcPr child (before any a:headers/a:extLst).
        #expect(tcPr.childElements.map(\.name) == ["a:solidFill"])
        // No schema violations anywhere.
        #expect(try deck.validate().isEmpty)
    }

    @Test func styledTableIsDeterministicAndReopens() throws {
        func build() throws -> Data {
            let deck = try Presentation()
            let table = try deck.slides[0].shapes.addTable(rows: 4, columns: 3, frame: frame)
            table.setContents([["Region", "2024", "Δ"], ["Arctic", "18.1", "−12%"],
                               ["Boreal", "22.4", "+3%"], ["Tropic", "31.0", "+1%"]])
                .columnWidths([.inches(4), .inches(2.5), .inches(2.5)])
                .cellPadding(deck.style.spacing.sm)
                .styleBanded(style: deck.style)
            return try deck.serializedData()
        }
        let a = try build(), b = try build()
        #expect(a == b)
        _ = try Presentation(data: a)
    }

    @Test func tableStylesAvoidsCaseCollisionOrdersTblPrBeforeTrAndClampsUpdatesBorders() throws {
        // 1. Uppercase /ppt/TableStyles.xml must not collide case-insensitively (M1.12) on setStyleDefinition.
        let deck = try Presentation()
        let table = try deck.slides[0].shapes.addTable(rows: 2, columns: 2, frame: frame)
        let upperURI = PackURI("/ppt/TableStyles.xml")
        deck.package.addPart(
            uri: upperURI,
            contentType: ContentType.tableStyles,
            blob: Data("<a:tblStyleLst xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\"/>".utf8)
        )
        let customStyle = try XML.parse(Data("""
        <a:tblStyle xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" styleId="{11111111-2222-3333-4444-555555555555}" styleName="Custom"/>
        """.utf8))
        try table.setStyleDefinition(customStyle)
        let styleParts = deck.package.parts.keys.filter { $0.value.lowercased().hasPrefix("/ppt/tablestyles") }
        #expect(styleParts.count == 2)
        #expect(Set(styleParts.map { $0.value.lowercased() }).count == 2, "M1.12 case collision in tableStyles URI")
        #expect(try Presentation(data: try deck.serializedData()).validate().isEmpty)

        // 2. a:tblPr must insert before a:tr when a:tblGrid is absent (both styleID and table flags).
        let gridlessDeck = try Presentation()
        let gridless = try gridlessDeck.slides[0].shapes.addTable(rows: 1, columns: 1, frame: frame)
        gridless.tbl.removeChildren(named: "a:tblPr")
        gridless.tbl.removeChildren(named: "a:tblGrid")
        gridless.styleID = "{AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE}"
        let namesAfterStyle = gridless.tbl.childElements.map(\.name)
        #expect(namesAfterStyle.first == "a:tblPr", "a:tblPr must precede a:tr")

        gridless.tbl.removeChildren(named: "a:tblPr")
        gridless.lastRowFooter = true
        let namesAfterFlag = gridless.tbl.childElements.map(\.name)
        #expect(namesAfterFlag.first == "a:tblPr", "a:tblPr must precede a:tr on flag write")

        // 3. setBorder clamps negative/oversized width and updates headEnd/tailEnd in schema order on existing borders.
        let cell = try table.cell(0, 0)
        cell.setBorder(.top, line: Line(color: .black, width: EMU(-500), headEnd: Arrowhead(.triangle)))
        let border = try #require(cell.tcPr.firstChild(named: "a:lnT"))
        #expect(border[attribute: "w"] == "0", "negative border width must clamp to 0")
        border.appendElement(XML.Element("a:extLst"))
        cell.setBorder(.top, line: Line(color: Color("FF0000"), width: EMU(99_999_999), headEnd: Arrowhead(.stealth), tailEnd: Arrowhead(.oval)))
        #expect(border[attribute: "w"] == "20116800", "excessive border width must clamp to ST_LineWidth max")
        #expect(border.firstChild(named: "a:headEnd")?[attribute: "type"] == "stealth")
        #expect(border.firstChild(named: "a:tailEnd")?[attribute: "type"] == "oval")
        let borderChildren = border.childElements.map(\.name)
        let headIdx = try #require(borderChildren.firstIndex(of: "a:headEnd"))
        let tailIdx = try #require(borderChildren.firstIndex(of: "a:tailEnd"))
        let extIdx = try #require(borderChildren.firstIndex(of: "a:extLst"))
        #expect(headIdx < tailIdx && tailIdx < extIdx)

        // Updating without headEnd/tailEnd preserves existing ends; specifying .none updates them explicitly.
        cell.setBorder(.top, line: Line(color: Color("00FF00"), width: .points(2)))
        #expect(border.firstChild(named: "a:headEnd")?[attribute: "type"] == "stealth")
        #expect(border.firstChild(named: "a:tailEnd")?[attribute: "type"] == "oval")
        cell.setBorder(.top, line: Line(color: Color("0000FF"), width: .points(1), headEnd: Arrowhead(.none), tailEnd: Arrowhead(.none)))
        #expect(border.firstChild(named: "a:headEnd")?[attribute: "type"] == "none")
        #expect(border.firstChild(named: "a:tailEnd")?[attribute: "type"] == "none")

        // 4. Case collision against untypedEntries is also avoided when allocating tableStyles URI.
        let baseData = try Presentation().serializedData()
        let reader = try ZipReader(data: baseData)
        var writer = ZipWriter()
        for name in reader.entryNames {
            var bytes = try reader.data(forEntry: name)
            if name == "[Content_Types].xml" {
                let text = String(decoding: bytes, as: UTF8.self)
                    .replacingOccurrences(of: #"<Default Extension="xml" ContentType="application/xml"/>"#, with: "")
                bytes = Data(text.utf8)
            }
            writer.addFile(name: name, data: bytes)
        }
        writer.addFile(name: "ppt/TableStyles.xml", data: Data("<junk/>".utf8))
        let untypedDeck = try Presentation(data: try writer.finalize())
        #expect(untypedDeck.package.untypedEntries.contains { $0.name == "ppt/TableStyles.xml" })
        let untypedTable = try untypedDeck.slides[0].shapes.addTable(rows: 1, columns: 1, frame: frame)
        try untypedTable.setStyleDefinition(customStyle)
        let allocatedURIs = untypedDeck.package.parts.keys.filter { $0.value.lowercased().hasPrefix("/ppt/tablestyles") }
        #expect(allocatedURIs.count == 1)
        #expect(allocatedURIs[0].value.lowercased() != "/ppt/tablestyles.xml", "must avoid case collision with untypedEntries")

        // 5. External tableStyles relationship on presentation must be rejected even when placed after an internal one.
        let extDeck = try Presentation()
        let extTable = try extDeck.slides[0].shapes.addTable(rows: 1, columns: 1, frame: frame)
        try extTable.setStyleDefinition(customStyle)
        extDeck.presentationPart.rels.add(type: RelType.tableStyles, target: "https://example.invalid/tableStyles.xml", isExternal: true)
        #expect(throws: RostrumError.self) {
            try extTable.setStyleDefinition(customStyle)
        }
    }
}
