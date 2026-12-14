import Foundation
import Testing
@testable import Rostrum

@Suite struct TableStyleCascadeAndPerfTests {
    private let frame = Rect(x: .inches(0.5), y: .inches(0.5), width: .inches(6), height: .inches(3))

    private func solidColor(_ fill: ReadFill?) -> Color? {
        if case .solid(let color, _) = fill { return color }
        return nil
    }

    @Test func ecma376TableStyleCascadePrecedence() throws {
        let styleXML = """
        <a:tblStyle xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" styleId="{AA000001-0000-4000-8000-000000000001}" styleName="Cascade">
          <a:wholeTbl><a:tcStyle><a:fill><a:solidFill><a:srgbClr val="101010"/></a:solidFill></a:fill></a:tcStyle></a:wholeTbl>
          <a:lastCol><a:tcStyle><a:fill><a:solidFill><a:srgbClr val="202020"/></a:solidFill></a:fill></a:tcStyle></a:lastCol>
          <a:firstCol><a:tcStyle><a:fill><a:solidFill><a:srgbClr val="303030"/></a:solidFill></a:fill></a:tcStyle></a:firstCol>
          <a:lastRow><a:tcStyle><a:fill><a:solidFill><a:srgbClr val="404040"/></a:solidFill></a:fill></a:tcStyle></a:lastRow>
          <a:seCell>
            <a:tcTxStyle><a:srgbClr val="505050"/></a:tcTxStyle>
            <a:tcStyle>
              <a:tcBdr><a:left><a:ln w="12700"><a:solidFill><a:srgbClr val="505050"/></a:solidFill></a:ln></a:left></a:tcBdr>
              <a:fill><a:solidFill><a:srgbClr val="505050"/></a:solidFill></a:fill>
            </a:tcStyle>
          </a:seCell>
          <a:swCell>
            <a:tcTxStyle><a:srgbClr val="606060"/></a:tcTxStyle>
            <a:tcStyle>
              <a:tcBdr>
                <a:top><a:ln w="12700"><a:solidFill><a:srgbClr val="606060"/></a:solidFill></a:ln></a:top>
                <a:right><a:ln w="12700"><a:solidFill><a:srgbClr val="606060"/></a:solidFill></a:ln></a:right>
              </a:tcBdr>
              <a:fill><a:solidFill><a:srgbClr val="606060"/></a:solidFill></a:fill>
            </a:tcStyle>
          </a:swCell>
          <a:firstRow>
            <a:tcTxStyle><a:srgbClr val="707070"/></a:tcTxStyle>
            <a:tcStyle><a:fill><a:solidFill><a:srgbClr val="707070"/></a:solidFill></a:fill></a:tcStyle>
          </a:firstRow>
          <a:neCell>
            <a:tcTxStyle><a:srgbClr val="808080"/></a:tcTxStyle>
            <a:tcStyle>
              <a:tcBdr><a:left><a:ln w="12700"><a:solidFill><a:srgbClr val="808080"/></a:solidFill></a:ln></a:left></a:tcBdr>
              <a:fill><a:solidFill><a:srgbClr val="808080"/></a:solidFill></a:fill>
            </a:tcStyle>
          </a:neCell>
          <a:nwCell>
            <a:tcTxStyle><a:srgbClr val="909090"/></a:tcTxStyle>
            <a:tcStyle>
              <a:tcBdr>
                <a:bottom><a:ln w="25400"><a:solidFill><a:srgbClr val="909090"/></a:solidFill></a:ln></a:bottom>
                <a:right><a:ln w="25400"><a:solidFill><a:srgbClr val="909090"/></a:solidFill></a:ln></a:right>
              </a:tcBdr>
              <a:fill><a:solidFill><a:srgbClr val="909090"/></a:solidFill></a:fill>
            </a:tcStyle>
          </a:nwCell>
        </a:tblStyle>
        """

        // 1. 1-row x 2-col table: nwCell > neCell > firstRow > swCell > seCell > lastRow.
        let deck1 = try Presentation()
        let oneRow = try deck1.slides[0].shapes.addTable(rows: 1, columns: 2, frame: frame)
        oneRow.clearBuiltInStyle()
        oneRow.firstRowHeader = true; oneRow.lastRowFooter = true
        oneRow.firstColumnHeader = true; oneRow.lastColumnFooter = true
        try oneRow.setStyleDefinition(XML.parse(Data(styleXML.utf8)))
        let r1 = TableStyleResolver(table: oneRow, theme: deck1.theme)
        #expect(solidColor(try r1.fill(row: 0, column: 0)) == Color("909090")) // nwCell beats swCell/firstRow
        #expect(solidColor(try r1.fill(row: 0, column: 1)) == Color("808080")) // neCell beats seCell/firstRow
        var fit1 = TableStyleResolver.FittingSession(table: oneRow, theme: deck1.theme)
        #expect(fit1.effective(row: 0, column: 0).text.firstChild(named: "a:solidFill")?.firstChild(named: "a:srgbClr")?[attribute: "val"] == "909090")

        // Without nwCell/neCell on a 1-row table, firstRow must still beat swCell and seCell.
        let noTopCorners = try XML.parse(Data(styleXML.utf8))
        noTopCorners.removeChildren(named: "a:nwCell")
        noTopCorners.removeChildren(named: "a:neCell")
        try oneRow.setStyleDefinition(noTopCorners)
        let r1NoTop = TableStyleResolver(table: oneRow, theme: deck1.theme)
        #expect(solidColor(try r1NoTop.fill(row: 0, column: 0)) == Color("707070")) // firstRow beats swCell
        #expect(solidColor(try r1NoTop.fill(row: 0, column: 1)) == Color("707070")) // firstRow beats seCell

        // 2. 2-row x 1-col table: nwCell beats neCell; swCell beats seCell.
        let deck2 = try Presentation()
        let oneCol = try deck2.slides[0].shapes.addTable(rows: 2, columns: 1, frame: frame)
        oneCol.clearBuiltInStyle()
        oneCol.firstRowHeader = true; oneCol.lastRowFooter = true
        oneCol.firstColumnHeader = true; oneCol.lastColumnFooter = true
        try oneCol.setStyleDefinition(XML.parse(Data(styleXML.utf8)))
        let r2 = TableStyleResolver(table: oneCol, theme: deck2.theme)
        #expect(solidColor(try r2.fill(row: 0, column: 0)) == Color("909090")) // nwCell beats neCell
        #expect(solidColor(try r2.fill(row: 1, column: 0)) == Color("606060")) // swCell beats seCell

        // 3. 2-row x 2-col table: corner border propagation honors strict ECMA-376 rank order.
        let deck3 = try Presentation()
        let twoByTwo = try deck3.slides[0].shapes.addTable(rows: 2, columns: 2, frame: frame)
        twoByTwo.clearBuiltInStyle()
        twoByTwo.firstRowHeader = true; twoByTwo.lastRowFooter = true
        twoByTwo.firstColumnHeader = true; twoByTwo.lastColumnFooter = true
        try twoByTwo.setStyleDefinition(XML.parse(Data(styleXML.utf8)))
        let r3 = TableStyleResolver(table: twoByTwo, theme: deck3.theme)
        // nwCell (10) beats swCell (7) across (0,0)/(1,0) boundary.
        #expect(try r3.border(.bottom, row: 0, column: 0)?.color == Color("909090"))
        #expect(try r3.border(.top, row: 1, column: 0)?.color == Color("909090"))
        // nwCell (10) beats neCell (9) across (0,0)/(0,1) boundary.
        #expect(try r3.border(.right, row: 0, column: 0)?.color == Color("909090"))
        #expect(try r3.border(.left, row: 0, column: 1)?.color == Color("909090"))
        // swCell (7) beats seCell (6) across (1,0)/(1,1) boundary.
        #expect(try r3.border(.right, row: 1, column: 0)?.color == Color("606060"))
        #expect(try r3.border(.left, row: 1, column: 1)?.color == Color("606060"))
        // RenderSession matches effective() identically.
        var session = TableStyleResolver.RenderSession(r3)
        #expect(session.effective(row: 1, column: 0).properties.firstChild(named: "a:lnT")?.firstChild(named: "a:solidFill")?.firstChild(named: "a:srgbClr")?[attribute: "val"] == "909090")
    }

    @Test func fillRefZeroAndThousandAndLnRefZeroOverrideInheritedPaint() throws {
        let deck = try Presentation()
        let table = try deck.slides[0].shapes.addTable(rows: 3, columns: 2, frame: frame)
        table.clearBuiltInStyle()
        table.firstRowHeader = true
        table.lastRowFooter = true
        table.firstColumnHeader = true

        let styleXML = """
        <a:tblStyle xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" styleId="{AA000001-0000-4000-8000-000000000002}" styleName="ZeroRefs">
          <a:tblBg><a:fillRef idx="1000"><a:srgbClr val="ABCDEF"/></a:fillRef></a:tblBg>
          <a:wholeTbl><a:tcStyle>
            <a:tcBdr>
              <a:left><a:ln w="25400"><a:solidFill><a:srgbClr val="00AA00"/></a:solidFill></a:ln></a:left>
              <a:insideH><a:ln w="25400"><a:solidFill><a:srgbClr val="00AA00"/></a:solidFill></a:ln></a:insideH>
            </a:tcBdr>
            <a:fill><a:solidFill><a:srgbClr val="112233"/></a:solidFill></a:fill>
          </a:tcStyle></a:wholeTbl>
          <a:firstCol><a:tcStyle>
            <a:tcBdr><a:left><a:lnRef idx="999"/></a:left></a:tcBdr>
            <a:fillRef idx="999"/>
          </a:tcStyle></a:firstCol>
          <a:firstRow><a:tcStyle>
            <a:tcBdr><a:bottom><a:lnRef idx="0"><a:srgbClr val="FF0000"/></a:lnRef></a:bottom></a:tcBdr>
            <a:fillRef idx="0"><a:srgbClr val="FF0000"/></a:fillRef>
          </a:tcStyle></a:firstRow>
          <a:lastRow><a:tcStyle>
            <a:fillRef idx="1000"><a:srgbClr val="FF0000"/></a:fillRef>
          </a:tcStyle></a:lastRow>
        </a:tblStyle>
        """
        try table.setStyleDefinition(XML.parse(Data(styleXML.utf8)))
        let resolver = TableStyleResolver(table: table, theme: deck.theme)

        // Middle cell retains wholeTbl solid fill & green borders.
        #expect(solidColor(try resolver.fill(row: 1, column: 1)) == Color("112233"))
        // Out-of-range idx="999" in firstCol stays unresolved, leaving wholeTbl fill & border intact.
        #expect(solidColor(try resolver.fill(row: 1, column: 0)) == Color("112233"))
        #expect(try resolver.border(.left, row: 1, column: 0)?.color == Color("00AA00"))
        // firstRow fillRef idx="0" overrides wholeTbl to explicit noFill.
        #expect(try resolver.fill(row: 0, column: 1) == .noFill)
        // firstRow lnRef idx="0" overrides wholeTbl insideH to explicit no-line on both sides of the boundary.
        #expect(try resolver.border(.bottom, row: 0, column: 1)?.isNone == true)
        #expect(try resolver.border(.top, row: 1, column: 1)?.isNone == true)
        // lastRow fillRef idx="1000" overrides wholeTbl to explicit noFill.
        #expect(try resolver.fill(row: 2, column: 1) == .noFill)
        // tblBg fillRef idx="1000" yields noFill and does not fabricate a theme reference.
        #expect(ReadFill(container: resolver.background().properties) == .noFill)
        if let active = resolver.activeDefinition() {
            #expect(resolver.themeReferences(in: active).isEmpty)
        }

        // ImageFillSession: fillRef idx="0" and idx="1000" clear an inherited blipFill.
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScLbtAAAAABJRU5ErkJggg==")!
        let mediaURI = PackURI("/ppt/media/image1.png")
        deck.package.addPart(uri: mediaURI, contentType: ContentType.png, blob: png)
        let stylePart = try #require(resolver.stylePart)
        let relID = stylePart.rels.add(type: RelType.image, target: "media/image1.png")
        let blipStyle = """
        <a:tblStyle xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" styleId="{AA000001-0000-4000-8000-000000000003}" styleName="ImageClear">
          <a:wholeTbl><a:tcStyle><a:fill><a:blipFill><a:blip r:embed="\(relID)"/><a:stretch><a:fillRect/></a:stretch></a:blipFill></a:fill></a:tcStyle></a:wholeTbl>
          <a:firstRow><a:tcStyle><a:fillRef idx="0"/></a:tcStyle></a:firstRow>
          <a:lastRow><a:tcStyle><a:fillRef idx="1000"/></a:tcStyle></a:lastRow>
        </a:tblStyle>
        """
        let stylesRoot = try stylePart.dom()
        stylesRoot.appendElement(try XML.parse(Data(blipStyle.utf8)))
        stylePart.markDirty()
        table.styleID = "{AA000001-0000-4000-8000-000000000003}"
        let imageResolver = TableStyleResolver(table: table, theme: deck.theme)
        var imageSession = TableStyleResolver.ImageFillSession(imageResolver, namespaces: TableStyleXML.defaults)
        #expect(imageSession.selected(row: 1, column: 0).fill?.name == "a:blipFill")
        #expect(imageSession.selected(row: 0, column: 0).fill == nil)
        #expect(imageSession.selected(row: 2, column: 0).fill == nil)
    }

    @Test func bulkTableStylingAndAccessorsMatchCellByCellSemantics() throws {
        let deckBulk = try Presentation()
        let deckManual = try Presentation()
        let style = deckBulk.style

        let tBulk = try deckBulk.slides[0].shapes.addTable(rows: 4, columns: 3, frame: frame)
        let tManual = try deckManual.slides[0].shapes.addTable(rows: 4, columns: 3, frame: frame)

        // Add an existing fill and a:extLst to a cell so schema order and replacement are exercised.
        try tBulk.cell(1, 1).tcPr.appendElement(XML.Element("a:extLst"))
        try tManual.cell(1, 1).tcPr.appendElement(XML.Element("a:extLst"))
        try tBulk.cell(1, 1).setFill(.solid(Color("ABCDEF")))
        try tManual.cell(1, 1).setFill(.solid(Color("ABCDEF")))

        let contents = [
            ["Metric", "Q1", "Q2"],
            ["Revenue", "12.4", "14.1"],
            ["Margin", "62%", "64%"],
            ["NRR", "118%", "121%"]
        ]
        tBulk.setContents(contents)
            .styleBanded(style: style, header: true, align: .right, anchor: .bottom)
            .cellPadding(left: .points(5), top: .points(3), right: .points(7), bottom: .points(4))
            .rowHeights([.inches(0.5), .inches(0.4), .inches(0.4), .inches(0.4)])

        // Equivalent manual cell-by-cell operations on deckManual.
        tManual.clearBuiltInStyle()
        for r in 0..<4 {
            for c in 0..<3 {
                let cell = try tManual.cell(r, c)
                cell.text = contents[r][c]
                let bg: Color
                var ts: TextStyle
                if r == 0 {
                    bg = style.primary
                    ts = style.type(.heading)
                } else {
                    bg = (r - 1) % 2 == 0 ? style.surface : style.primary.mixed(with: style.surface, amount: 0.90)
                    ts = style.type(.body)
                }
                ts.color = style.textColor(on: bg)
                cell.setFill(bg)
                    .verticalAnchorAndStyle(ts, align: .right, anchor: .bottom)
                    .setPadding(left: .points(5), top: .points(3), right: .points(7), bottom: .points(4))
            }
        }
        tManual.setRowHeight(0, .inches(0.5))
        tManual.setRowHeight(1, .inches(0.4))
        tManual.setRowHeight(2, .inches(0.4))
        tManual.setRowHeight(3, .inches(0.4))

        #expect(tBulk.tbl.serialized() == tManual.tbl.serialized())
        #expect(try tBulk.rowHeight(0) == .inches(0.5))
        #expect(try tBulk.rowHeight(3) == .inches(0.4))
        #expect(try tBulk.columnWidth(0) == .inches(2))
        #expect(tBulk.rowCount == 4 && tBulk.columnCount == 3)
        #expect(throws: RostrumError.self) { _ = try tBulk.rowHeight(-1) }
        #expect(throws: RostrumError.self) { _ = try tBulk.rowHeight(4) }
        #expect(throws: RostrumError.self) { _ = try tBulk.columnWidth(-1) }
        #expect(throws: RostrumError.self) { _ = try tBulk.columnWidth(3) }
    }

    @Test func unmergedAndOrphanMergeTopologyValidationParity() throws {
        let deck = try Presentation()
        let table = try deck.slides[0].shapes.addTable(rows: 3, columns: 3, frame: frame)
        #expect(try table.mergedRegions.isEmpty)

        // Orphan hMerge without a owning region must throw even when regions is empty.
        try table.cell(0, 1).tc[attribute: "hMerge"] = "1"
        #expect(throws: RostrumError.self) { _ = try table.mergedRegions }
        try table.cell(0, 1).tc[attribute: "hMerge"] = nil

        // Orphan vMerge without an owning region must throw.
        try table.cell(1, 0).tc[attribute: "vMerge"] = "1"
        #expect(throws: RostrumError.self) { _ = try table.mergedRegions }
        try table.cell(1, 0).tc[attribute: "vMerge"] = nil

        // Invalid span attribute on an unmerged cell must still throw.
        try table.cell(2, 2).tc[attribute: "gridSpan"] = "0"
        #expect(throws: RostrumError.self) { _ = try table.mergedRegions }
        try table.cell(2, 2).tc[attribute: "gridSpan"] = nil

        // Valid merge still resolves cleanly.
        try table.merge(row: 0, column: 0, rowSpan: 2, columnSpan: 2)
        #expect(try table.mergedRegions == [TableMergeRegion(row: 0, column: 0, rowSpan: 2, columnSpan: 2)])
    }
}
