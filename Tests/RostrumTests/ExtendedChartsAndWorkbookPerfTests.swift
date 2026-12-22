import Foundation
import Testing
@testable import Rostrum

@Suite struct ExtendedChartsAndWorkbookPerfTests {
    private let frame = Rect(x: .inches(1), y: .inches(1), width: .inches(8), height: .inches(4))

    @Test func slideExtendedChartsUnwrapsAlternateContentChoiceAndGroups() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        let data = ChartData(categories: ["A", "B", "C"], values: [10, 20, 30])
        let gf1 = try slide.shapes.addExtendedChart(.waterfall, data: data, frame: frame, title: "ChoiceChart")
        let gf2 = try slide.shapes.addExtendedChart(.funnel, data: data, frame: frame, title: "GroupedChoiceChart")
        let gf3 = try slide.shapes.addExtendedChart(.histogram, data: data, frame: frame, title: "FallbackChart")

        let spTree = try #require(slide.part.dom().firstChild(named: "p:cSld")?.firstChild(named: "p:spTree"))
        spTree.removeChild(gf1.element)
        spTree.removeChild(gf2.element)
        spTree.removeChild(gf3.element)

        // 1. Standard PowerPoint AlternateContent with two Choice branches (must not double-count).
        let ac1 = XML.Element("mc:AlternateContent", attributes: [
            ("xmlns:mc", "http://schemas.openxmlformats.org/markup-compatibility/2006"),
        ], children: [
            .element(XML.Element("mc:Choice", attributes: [("Requires", "cx1")], children: [.element(gf1.element)])),
            .element(XML.Element("mc:Choice", attributes: [("Requires", "cx2")], children: [.element(gf1.element.deepCopy())])),
            .element(XML.Element("mc:Fallback", children: [.element(XML.Element("p:sp"))])),
        ])
        spTree.appendElement(ac1)

        // 2. AlternateContent nested inside a p:grpSp.
        let ac2 = XML.Element("mc:AlternateContent", attributes: [
            ("xmlns:mc", "http://schemas.openxmlformats.org/markup-compatibility/2006"),
        ], children: [
            .element(XML.Element("mc:Choice", attributes: [("Requires", "cx1")], children: [.element(gf2.element)])),
            .element(XML.Element("mc:Fallback", children: [.element(XML.Element("p:sp"))])),
        ])
        let grp = XML.Element("p:grpSp", children: [
            .element(XML.Element("p:nvGrpSpPr")),
            .element(XML.Element("p:grpSpPr")),
            .element(ac2),
        ])
        spTree.appendElement(grp)

        // 3. AlternateContent whose Choice holds a non-chart shape and Fallback holds an extended chart.
        let ac3 = XML.Element("mc:AlternateContent", attributes: [
            ("xmlns:mc", "http://schemas.openxmlformats.org/markup-compatibility/2006"),
        ], children: [
            .element(XML.Element("mc:Choice", attributes: [("Requires", "other")], children: [.element(XML.Element("p:sp"))])),
            .element(XML.Element("mc:Fallback", children: [.element(gf3.element)])),
        ])
        spTree.appendElement(ac3)

        let found = slide.extendedCharts
        #expect(found.count == 3)
        #expect(found.map(\.title) == ["ChoiceChart", "GroupedChoiceChart", "FallbackChart"])
        #expect(deck.extendedCharts.count == 3)
    }

    @Test func treemapAndSunburstUseSizeNumericDimensionAndValidateWaterfallSubtotals() throws {
        let data = ChartData(categories: ["Alpha", "Beta", "Gamma"], values: [10, 20, 30])
        for kind in ExtendedChartKind.allCases {
            let deck = try Presentation()
            _ = try deck.slides[0].shapes.addExtendedChart(kind, data: data, frame: frame)
            let chart = try #require(deck.extendedCharts.first)
            let numDim = try #require(chart.dataElements.first?.firstChild(named: "cx:numDim"))
            let expectedType = (kind == .treemap || kind == .sunburst) ? "size" : "val"
            #expect(numDim[attribute: "type"] == expectedType, "expected \(expectedType) for \(kind.rawValue)")
        }

        // Invalid waterfall subtotals must throw atomically without leaving orphan parts or rels.
        let deck = try Presentation()
        let slide = try deck.slides[0]
        let beforeParts = Set(deck.package.parts.keys)
        let beforeRels = slide.part.rels.items.count
        for badSubtotals in [[-1], [3], [0, 99]] {
            #expect(throws: RostrumError.self) {
                _ = try slide.shapes.addExtendedChart(.waterfall, data: data, frame: frame, subtotals: badSubtotals)
            }
        }
        #expect(Set(deck.package.parts.keys) == beforeParts)
        #expect(slide.part.rels.items.count == beforeRels)

        // Valid waterfall subtotals succeed.
        _ = try slide.shapes.addExtendedChart(.waterfall, data: data, frame: frame, subtotals: [0, 2])
        #expect(deck.extendedCharts.first?.subtotalIndices == [0, 2])
    }

    @Test func boundedChartExReadsKeepMappedSparseSlotsAndFullData() throws {
        let deck = try Presentation()
        let data = ChartData(categories: ["A", "B", "C"], series: [
            .init(name: "First", values: [10, 20, 30]), .init(name: "Other", values: [1, nil, 3])
        ])
        try deck.slides[0].shapes.addExtendedChart(.funnel, data: data, frame: frame)
        let chart = try #require(deck.extendedCharts.first)
        chart.seriesElements[0].firstChild(named: "cx:dataId")?[attribute: "val"] = "1"
        let mapped = chart.dataElements[1]
        let level = try #require(mapped.firstChild(named: "cx:numDim")?.firstChild(named: "cx:lvl"))
        level[attribute: "ptCount"] = nil
        level.children.insert(.element(try XML.parse(Data("<cx:pt idx=\"99999\">7</cx:pt>".utf8))), at: 0)
        level.appendElement(try XML.parse(Data("<cx:pt idx=\"0\">99</cx:pt>".utf8)))
        let strings = try #require(mapped.firstChild(named: "cx:strDim")?.firstChild(named: "cx:lvl"))
        strings[attribute: "ptCount"] = "100000"
        strings.appendElement(try XML.parse(Data("<cx:pt idx=\"1\">Mapped</cx:pt>".utf8)))
        chart.part.markDirty()
        let saved = try deck.serializedData()
        let reopened = try Presentation(data: saved)
        let copy = try #require(reopened.extendedCharts.first)
        let prefix = copy.readSeries(seriesLimit: 1, pointLimit: 3)
        #expect(prefix.map(\.values) == [[99, nil, 3]])
        #expect(copy.readCategories(limit: 2) == ["A", "Mapped"])
        let full = copy.series
        try #require(full.count == 2 && full.first?.values.count == 100000)
        #expect(full[0].values[99999] == 7)
        #expect(copy.categories.count == 100000)
        #expect(try reopened.renderSVG(slideAt: 0).contains("data-rostrum-chart=\"extended\""))
        #expect(try reopened.serializedData() == saved)
        level[attribute: "ptCount"] = "100001"
        #expect(chart.readSeries(seriesLimit: 1, pointLimit: 3).first?.values.isEmpty == true)
    }

    @Test func extendedChartSeriesReadsRichTextNames() throws {
        let deck = try Presentation()
        let data = ChartData(categories: ["A", "B"], values: [1, 2])
        _ = try deck.slides[0].shapes.addExtendedChart(.funnel, data: data, frame: frame)
        let chart = try #require(deck.extendedCharts.first)
        let tx = try #require(chart.seriesElements.first?.firstChild(named: "cx:tx"))
        tx.removeChildren(named: "cx:txData")
        tx.appendElement(try XML.parse(Data("""
        <cx:rich><a:bodyPr/><a:lstStyle/><a:p><a:r><a:t>Rich</a:t></a:r><a:br/><a:r><a:t>Series</a:t></a:r></a:p></cx:rich>
        """.utf8)))
        #expect(chart.series.first?.name == "Rich\nSeries")
    }

    @Test func workbookPrecompressedStaticPartsAndAddressParserParity() throws {
        let catData = ChartData(categories: ["Q1", "Q2"], series: [
            .init(name: "S1", values: [12.5, nil]),
            .init(name: "S2", values: [3, 4.25]),
        ])
        let wb1 = try ChartWorkbook.make(data: catData)
        let wb2 = try ChartWorkbook.make(data: catData)
        #expect(wb1 == wb2)
        let reader = try ChartWorkbookReader(data: wb1)
        #expect(reader.cells(for: "Sheet1!$A$2:$A$3")?.map { $0?.text } == ["Q1", "Q2"])
        #expect(reader.cells(for: "Sheet1!$B$2:$B$3")?.map { $0?.number } == [12.5, nil])
        #expect(reader.cells(for: "Sheet1!$C$1")?.map { $0?.text } == ["S2"])

        let xy = XYChartData(series: [.init(name: "XY", points: [(1.5, 2.5), (3.0, 4.0)])])
        let xyReader = try ChartWorkbookReader(data: try ChartWorkbook.makeXY(data: xy))
        #expect(xyReader.cells(for: "Sheet1!$B$2:$B$3")?.map { $0?.number } == [1.5, 3.0])
        #expect(xyReader.cells(for: "Sheet1!$C$2:$C$3")?.map { $0?.number } == [2.5, 4.0])

        let bubble = BubbleChartData(series: [.init(name: "B", points: [.init(x: 1, y: 2, size: 5)])])
        let bReader = try ChartWorkbookReader(data: try ChartWorkbook.makeBubble(data: bubble))
        #expect(bReader.cells(for: "Sheet1!$D$2")?.map { $0?.number } == [5.0])

        // Exact A1 address parser parity.
        #expect(ChartWorkbookReader.Address("A1") == .init(column: 1, row: 1))
        #expect(ChartWorkbookReader.Address("$XFD$1048576") == .init(column: 16_384, row: 1_048_576))
        #expect(ChartWorkbookReader.Address("$aa$12") == .init(column: 27, row: 12))
        #expect(ChartWorkbookReader.Address("z9") == .init(column: 26, row: 9))
        for invalid in ["", "A0", "A01", "XFE1", "A1048577", "AAAA1", "1A", "A$1$", "$A$1 ", " A1", "A-1", "A12345678", "$$A1", "A$$1"] {
            #expect(ChartWorkbookReader.Address(invalid) == nil, "expected nil for \(invalid)")
        }
    }
}
