import Foundation
import Testing
@testable import Rostrum

@Suite struct ChartWorkbookReaderTests {
    private let frame = Rect(x: .zero, y: .zero, width: .inches(8), height: .inches(4))
    private let data = ChartData(categories: ["A", "B", "C"], series: [.init(name: "Sales", values: [10, nil, 30])])

    private func fixture() throws -> (Presentation, Chart) {
        let deck = try Presentation()
        try deck.slides[0].shapes.addChart(.barClustered, data: data, frame: frame)
        return (deck, try #require(deck.charts.first))
    }
    private func removeCaches(_ chart: Chart) throws {
        var stack = [try chart.part.dom()]
        while let element = stack.popLast() {
            element.removeChildren(named: "c:strCache")
            element.removeChildren(named: "c:numCache")
            stack.append(contentsOf: element.childElements)
        }
        chart.part.markDirty()
    }

    @Test func absentCachesReadEmbeddedDataAndKeepDeckBytesUnchanged() throws {
        let (deck, chart) = try fixture()
        let cachedPreview = try deck.renderSVG(slideAt: 0)
        try removeCaches(chart)
        let before = try deck.serializedData()
        #expect(chart.categories == ["A", "B", "C"])
        #expect(chart.series[0].name == "Sales")
        #expect(chart.series[0].values == [10, nil, 30])
        #expect(chart.data != nil)
        #expect(try deck.serializedData() == before)
        #expect(try deck.renderSVG(slideAt: 0) == cachedPreview)
        #expect(chart.replacementProblem(for: data) != nil)
    }

    @Test func missingXYCachesReadAllNumericAxesAndLinkedTitle() throws {
        let deck = try Presentation()
        try deck.slides[0].shapes.addBubbleChart(BubbleChartData(series: [
            .init(name: "Markets", points: [.init(x: 1,y: 2,size: 10), .init(x: 3,y: 4,size: 20)])]), frame: frame)
        let chart = try #require(deck.charts.first)
        try removeCaches(chart)
        #expect(chart.xySeries[0].name == "Markets")
        #expect(chart.xySeries[0].points == [.init(x: 1,y: 2,size: 10), .init(x: 3,y: 4,size: 20)])
        let title = try XML.parse(Data("<c:title xmlns:c=\"http://schemas.openxmlformats.org/drawingml/2006/chart\"><c:tx><c:strRef><c:f>Sheet1!$C$1</c:f></c:strRef></c:tx></c:title>".utf8))
        let chartElement = try #require(chart.root?.firstChild(named: "c:chart"))
        chartElement.removeChildren(named: "c:title")
        chartElement.insertChild(title)
        chart.part.markDirty()
        #expect(chart.title == "Markets")
    }

    @Test func cachePresenceTakesPrecedenceEvenWhenEmptyOrSparse() throws {
        let (_, chart) = try fixture()
        let wrapper = try #require(chart.seriesElements[0].firstChild(named: "c:val"))
        let cache = try #require(Chart.numberCache(in: wrapper))
        cache.removeChildren(named: "c:pt")
        #expect(chart.series[0].values == [nil, nil, nil])
        cache.firstChild(named: "c:ptCount")?[attribute: "val"] = "0"
        #expect(chart.series[0].values.isEmpty)
    }

    @Test func replacingWorkbookBytesInvalidatesTheReadSnapshot() throws {
        let (_, chart) = try fixture()
        try removeCaches(chart)
        #expect(chart.series[0].values == [10, nil, 30])
        let workbook = try #require(chart.workbookPart)
        workbook.replaceBlob(try ChartWorkbook.make(data: ChartData(categories: ["X", "Y", "Z"], series: [.init(name: "Updated", values: [1,2,3])])))
        #expect(chart.categories == ["X", "Y", "Z"])
        #expect(chart.series[0].name == "Updated")
        #expect(chart.series[0].values == [1,2,3])
    }

    @Test func externalAndMalformedWorkbooksStayUnreadableWithoutFollowingLinks() throws {
        let (_, chart) = try fixture()
        try removeCaches(chart)
        let workbook = try #require(chart.workbookPart)
        workbook.replaceBlob(Data("not a workbook".utf8))
        #expect(chart.series[0].values.isEmpty)
        let id = try #require(chart.root?.firstChild(named: "c:externalData")?[attribute: "r:id"])
        let old = try #require(chart.part.rels.relationship(withId: id))
        chart.part.rels.remove(rId: id)
        chart.part.rels.add(rId: id, type: old.type, target: old.target, isExternal: true)
        #expect(chart.workbookPart == nil)
        #expect(chart.categories.isEmpty)
    }

    @Test func rangeParserRejectsUnsupportedAndUnboundedFormulas() {
        for formula in ["Sheet1!A1:B3", "Sheet1!B3:B1", "Sheet1!A1:A1048576", "Sheet1!XFE1", "Sheet1!A0",
                        "'[remote.xlsx]Sheet1'!A1", "SUM(Sheet1!A1)", "NamedRange", "Sheet1!A:A", "Sheet1!A1,Sheet1!A3"] {
            #expect(ChartWorkbookReader.Range(formula) == nil, "accepted unsupported formula: \(formula)")
        }
        let range = ChartWorkbookReader.Range("'O''Brien Data'!$B$2:$D$2")
        #expect(range?.sheet == "O'Brien Data")
        #expect(range?.count == 3)
    }

    @Test func readsHorizontalQuotedSheetRangesAndTypedCells() throws {
        let package = try OPCPackage.read(data: ChartWorkbook.make(data: data))
        let workbook = try package.mainDocumentPart()
        let root = try workbook.dom()
        root.firstChild(named: "sheets")?.firstChild(named: "sheet")?[attribute: "name"] = "O'Brien Data"
        workbook.markDirty()
        let sheet = try package.part(at: PackURI("/xl/worksheets/sheet1.xml"))
        sheet.replaceBlob(Data("""
        <s:worksheet xmlns:s="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><s:sheetData><s:row r="2">
        <s:c r="A2" t="inlineStr"><s:is><s:r><s:t>Inline </s:t></s:r><s:r><s:t>label</s:t></s:r><s:rPh><s:t>ignored</s:t></s:rPh></s:is></s:c>
        <s:c r="B2"><s:f>5+7</s:f><s:v>12</s:v></s:c>
        <s:c r="C2" t="e"><s:v>#DIV/0!</s:v></s:c>
        <s:c r="D2" t="s"><s:v>0</s:v></s:c>
        <s:c r="E2" t="n"><s:v>NaN</s:v></s:c>
        </s:row></s:sheetData></s:worksheet>
        """.utf8))
        let reader = try ChartWorkbookReader(data: package.serialize())
        let cells = try #require(reader.cells(for: "'O''Brien Data'!A2:E2"))
        #expect(cells[0]?.text == "Inline label")
        #expect(cells[1]?.number == 12)
        #expect(cells[2] == nil)
        #expect(cells[3]?.text == "A")
        #expect(cells[4] == nil)
        #expect(reader.cells(for: "Missing!A1") == nil)
    }

    /// Excel reads `_x0041_` in a cell as "A". Without the escape the chart kept
    /// the label as typed and Edit Data showed something else.
    @Test func labelsThatLookLikeExcelEscapesStayAsTyped() throws {
        let labels = ["_x0041_", "_x0041_x0042_", "_x005F_", "_xZZZZ_", "snake_case_name", "_x004", "😀_x0041_"]
        let deck = try Presentation()
        try deck.slides[0].shapes.addChart(.barClustered,
            data: ChartData(categories: labels, series: [ChartData.Series(name: "_x000D_", values: labels.map { _ in 1.0 })]),
            frame: Rect(x: .inches(1), y: .inches(1), width: .inches(6), height: .inches(4)))
        let chart = try #require(try Presentation(data: deck.serializedData()).slides[0].charts.first)
        #expect(chart.categories == labels && chart.series.map(\.name) == ["_x000D_"])
        let workbook = try ZipReader(data: #require(chart.workbookPart).blob)
        let strings = String(decoding: try workbook.data(forEntry: "xl/sharedStrings.xml"), as: UTF8.self)
        for written in ["_x005F_x0041_<", ">_x005F_x0041_x005F_x0042_<", ">_x005F_x005F_<", ">_xZZZZ_<", ">snake_case_name<", ">_x005F_x000D_<"] {
            #expect(strings.contains(written), "missing \(written)")
        }
        // What Excel would show, including escapes it wrote itself.
        #expect(labels.map { SpreadsheetText.unescape(SpreadsheetText.escape($0)) } == labels)
        #expect(SpreadsheetText.unescape("A_x000A_B _xD83D__xDE00_ _x41_") == "A\nB 😀 _x41_")
        #expect(SpreadsheetText.unescape(["snake_", "x0041_ _xD83D_", "_xDE00_"]) == "snake_x0041_ 😀")
    }

    @Test func workbookStripsIllegalXMLCharactersAndPreservesBoundaryWhitespace() throws {
        let dirtyCat = "\u{0000} Q2 \u{000B}"
        let dirtySeries = "Rev\u{001F}\rLine"
        let chartData = ChartData(categories: [dirtyCat, " Q3 "], series: [.init(name: dirtySeries, values: [1, 2])])
        let xyData = XYChartData(series: [.init(name: dirtyCat, points: [(1, 2)])])
        let bubbleData = BubbleChartData(series: [.init(name: dirtySeries, points: [.init(x: 1, y: 2, size: 3)])])

        for workbook in [try ChartWorkbook.make(data: chartData),
                         try ChartWorkbook.makeXY(data: xyData),
                         try ChartWorkbook.makeBubble(data: bubbleData)] {
            let pkg = try OPCPackage.read(data: workbook)
            let sstPart = try pkg.part(at: PackURI("/xl/sharedStrings.xml"))
            let sst = try sstPart.dom()
            let texts = sst.children(named: "si").compactMap { $0.firstChild(named: "t") }
            #expect(!texts.isEmpty)
            for t in texts {
                let content = t.textContent
                #expect(!content.unicodeScalars.contains { !XML.isXMLChar($0.value) })
            }
        }

        // Verify ChartWorkbookReader preserves leading/trailing whitespace and strips control chars.
        let mainWorkbook = try ChartWorkbook.make(data: chartData)
        let sstXML = String(decoding: try ZipReader(data: mainWorkbook).data(forEntry: "xl/sharedStrings.xml"), as: UTF8.self)
        #expect(sstXML.contains("xml:space=\"preserve\""))
        let reader = try ChartWorkbookReader(data: mainWorkbook)
        let cats = try #require(reader.cells(for: "Sheet1!A2:A3"))
        #expect(cats[0]?.text == " Q2 ")
        #expect(cats[1]?.text == " Q3 ")
        let seriesHeader = try #require(reader.cells(for: "Sheet1!B1:B1"))
        #expect(seriesHeader[0]?.text == "Rev\rLine")
    }
}
