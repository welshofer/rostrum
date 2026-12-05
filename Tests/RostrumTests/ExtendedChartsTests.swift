import Foundation
import Testing
@testable import Rostrum

@Suite struct ExtendedChartsTests {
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
