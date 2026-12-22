import Foundation
import Testing
@testable import Rostrum

@Suite struct ExtendedChartsTests {
    @Test func histogramBinningSurvivesEditsAndDoesNotMislabelOtherColumns() throws {
        let deck = try Presentation()
        try deck.slides[0].shapes.addExtendedChart(.histogram,
            data: .init(categories: ["A", "B", "C"], name: "Delay", values: [-1, 2, 2]),
            frame: .init(x: .zero, y: .zero, width: .inches(6), height: .inches(4)))
        let saved = try deck.serializedData()
        let reopened = try Presentation(data: saved)
        let chart = try #require(reopened.extendedCharts.first)
        #expect(chart.rawLayoutId == "clusteredColumn")
        #expect(chart.kind == .histogram)
        #expect(reopened.outline().slides.first?.charts.first?.kind == "histogram")
        let series = try #require(chart.firstSeriesElement)
        let layout = try #require(series.firstChild(named: "cx:layoutPr"))
        let bins = try #require(layout.firstChild(named: "cx:binning"))
        #expect(bins[attribute: "intervalClosed"] == "r")
        #expect(try reopened.serializedData() == saved)
        bins.appendElement(XML.Element("cx:binCount", children: [.text("3")]))
        try chart.replaceData(.init(categories: ["X", "Y"], name: "Trial", values: [0, 4]))
        let edited = try Presentation(data: reopened.serializedData())
        let result = try #require(edited.extendedCharts.first)
        #expect(result.kind == .histogram)
        #expect(result.series.first?.values == [0, 4])
        #expect(result.firstSeriesElement?.firstChild(named: "cx:layoutPr")?.firstChild(named: "cx:binning")?
            .firstChild(named: "cx:binCount")?.textContent == "3")
        layout.removeChild(bins)
        #expect(chart.kind == nil)
        layout.appendElement(XML.Element("cx:aggregation"))
        #expect(chart.kind == nil)
        series.removeChild(layout)
        series[attribute: "layoutId"] = "histogram"
        #expect(chart.kind == .histogram)
    }

    @Test func waterfallOwnsBothNativeStylesWithoutReplacingExistingParts() throws {
        let deck = try Presentation()
        let foreign = PackURI("/ppt/charts/STYLE1.xml")
        let original = Data("<custom/>".utf8)
        deck.package.addPart(uri: foreign, contentType: "application/xml", blob: original)
        let slide = try deck.slides[0]
        try slide.shapes.addExtendedChart(.waterfall,
            data: .init(categories: ["A", "B", "Total"], name: "Units", values: [9, -3, 6]),
            frame: .init(x: .inches(1), y: .inches(1), width: .inches(6), height: .inches(4)),
            subtotals: [2])
        _ = try deck.slides.duplicate(at: 0)
        let saved = try deck.serializedData()
        let reopened = try Presentation(data: saved)
        #expect(try reopened.package.part(at: foreign).decodedData() == original)
        let charts = reopened.extendedCharts
        try #require(charts.count == 2)
        var owned = Set<PackURI>()
        for chart in charts {
            let style = try chart.part.related(by: "http://schemas.microsoft.com/office/2011/relationships/chartStyle", in: reopened.package)
            let colors = try chart.part.related(by: "http://schemas.microsoft.com/office/2011/relationships/chartColorStyle", in: reopened.package)
            owned.insert(style.uri)
            owned.insert(colors.uri)
            #expect(style.contentType == "application/vnd.ms-office.chartstyle+xml")
            #expect(colors.contentType == "application/vnd.ms-office.chartcolorstyle+xml")
            let point = try #require(style.dom().firstChild(named: "cs:dataPoint"))
            #expect(point.firstChild(named: "cs:fillRef")?.firstChild(named: "cs:styleClr")?[attribute: "val"] == "auto")
            let accents = try colors.dom().children(named: "a:schemeClr").compactMap { $0[attribute: "val"] }
            #expect(accents == (1...6).map { "accent\($0)" })
            #expect(chart.workbookPart != nil && chart.subtotalIndices == [2])
        }
        #expect(owned.count == 4)
        #expect(try reopened.serializedData() == saved)
    }

    @Test func replacementProblemMatchesReplaceDataPreflight() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        _ = try slide.shapes.addExtendedChart(
            .waterfall,
            data: ChartData(categories: ["Q1", "Q2", "Total"], name: "ARR", values: [10, 20, 30]),
            frame: Rect(x: .inches(1), y: .inches(1), width: .inches(5), height: .inches(3)),
            title: "ARR Bridge",
            subtotals: [2]
        )
        let chart = try #require(deck.extendedCharts.first)
        let current = try #require(chart.data)

        // Valid replacement reports no problem.
        #expect(chart.replacementProblem(for: current) == nil)

        // Series count mismatch.
        let twoSeries = ChartData(categories: ["Q1", "Q2", "Total"], series: [
            .init(name: "A", values: [1, 2, 3]),
            .init(name: "B", values: [4, 5, 6]),
        ])
        #expect(chart.replacementProblem(for: twoSeries) == .seriesCountMismatch(chart: 1, replacement: 2))

        // Empty categories and mismatched series value count.
        var emptyCats = current
        emptyCats.categories = []
        #expect(chart.replacementProblem(for: emptyCats) == .categoryCountMismatch(chart: 3, replacement: 0))

        var shortValues = current
        shortValues.series[0].values = [10]
        #expect(chart.replacementProblem(for: shortValues) == .seriesValueCountMismatch(index: 0, chart: 3, replacement: 1))

        // Foreign workbook formula on cx:numDim is diagnosed before write.
        let numF = try #require(chart.dataElements[0].firstChild(named: "cx:numDim")?.firstChild(named: "cx:f"))
        numF.children = [.text("OtherSheet!$C$4:$C$6")]
        #expect(chart.replacementProblem(for: current) == .workbookLayoutNotRecognized(formula: "OtherSheet!$C$4:$C$6"))

        // Multi-level cx:strDim is diagnosed before workbook formula on cx:numDim.
        let strDim = try #require(chart.dataElements[0].firstChild(named: "cx:strDim"))
        let extraLevel = XML.Element("cx:lvl", attributes: [("ptCount", "3")])
        strDim.appendElement(extraLevel)
        #expect(chart.replacementProblem(for: current) == .categoryEncodingUnsupported(index: 0))
    }
}
