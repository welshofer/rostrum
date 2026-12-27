import Foundation
import Testing
@testable import Rostrum

@Suite struct ChartInputTests {
    private let frame = Rect(x: .inches(1), y: .inches(1), width: .inches(6), height: .inches(4))

    /// `series` and `categories` are mutable, so the checks in the initializers
    /// do not cover data that was emptied afterwards. That has to be an error a
    /// caller can catch, and it must not leave half a chart behind.
    @Test(arguments: ChartKind.allCases)
    func emptiedDataThrowsAndLeavesTheSlideAlone(kind: ChartKind) throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        let before = try deck.serializedData()
        var noSeries = ChartData(categories: ["A"], values: [1])
        noSeries.series = []
        var noCategories = ChartData(categories: ["A"], values: [1])
        noCategories.categories = []
        for data in [noSeries, noCategories] {
            #expect(throws: RostrumError.self) { try slide.shapes.addChart(kind, data: data, frame: frame) }
        }
        #expect(try deck.serializedData() == before)
    }

    @Test func emptiedComboDataThrowsAndLeavesTheSlideAlone() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        let before = try deck.serializedData()
        let combo = ComboChartData(categories: ["A"], groups: [
            .init(kind: .barClustered, series: [.init(name: "One", values: [1])]),
            .init(kind: .line, series: [.init(name: "Two", values: [2])], axis: .secondary)])
        var broken = [combo, combo, combo, combo, combo]
        broken[0].categories = []
        broken[1].groups[0].series = []
        broken[2].groups[1].series = []   // the other group alone would still draw
        broken[3].groups[1].series[0].values = [2, 3]
        broken[4].groups = []
        for data in broken {
            #expect(throws: (any Error).self) { try slide.shapes.addComboChart(data, frame: frame) }
        }
        #expect(try deck.serializedData() == before)
        try slide.shapes.addComboChart(combo, frame: frame)
        #expect(try deck.charts.count == 1)
    }

    @Test func emptiedXYDataThrowsAndLeavesTheSlideAlone() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        let before = try deck.serializedData()
        var scatter = XYChartData(points: [(1, 2)])
        scatter.series = []
        var bubble = BubbleChartData(points: [.init(x: 1, y: 2, size: 3)])
        bubble.series = []
        #expect(throws: RostrumError.self) { try slide.shapes.addScatterChart(scatter, frame: frame) }
        #expect(throws: RostrumError.self) { try slide.shapes.addBubbleChart(bubble, frame: frame) }
        #expect(try deck.serializedData() == before)
    }
}
