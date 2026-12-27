import Foundation
import Testing
import Rostrum
@testable import LecternCore

@Suite struct GeneratedAltTextTests {
    /// Render, save and reopen, so the checks see what PowerPoint would.
    private func reopened(_ slides: [IRSlide], template: PowerPointTemplate? = nil) async throws -> Presentation {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let result = try await DeckRenderer().render(DeckIR(meta: Meta(title: "Alt text"), slides: slides),
            designURL: nil, notesEnabled: false, into: directory, useSmartArt: true, template: template)
        #expect(result.schemaIssues.isEmpty)
        return try Presentation(data: Data(contentsOf: result.url))
    }

    private func descriptions(_ deck: Presentation, _ kind: ShapeKind) throws -> [String?] {
        try (0..<deck.slides.count).flatMap { index in
            try deck.slides[index].shapes.all.filter { $0.kind == kind }.map(\.altText)
        }
    }

    private func chart(_ kind: String, _ categories: [String], _ series: [IRSeries]) -> IRSlide {
        IRSlide(id: "chart", layout: "chart", title: "Results",
                body: Body(chart: IRChart(kind: kind, categories: categories, series: series)))
    }

    @Test func designedChartsAndSmartArtDescribeTheirData() async throws {
        let deck = try await reopened([
            chart("bar", ["Q1", "Q2\nlate"], [IRSeries(name: "ARR", values: [12.5, 14]), IRSeries(name: "", values: [8, 9])]),
            IRSlide(id: "flow", layout: "diagram", title: "Flow",
                    body: Body(diagram: IRDiagram(kind: "process", items: ["Plan", "Build & test"]))),
            IRSlide(id: "loop", layout: "diagram", title: "Loop",
                    body: Body(diagram: IRDiagram(kind: "cycle", items: ["Ask", "Learn", "Adjust"]))),
            IRSlide(id: "layers", layout: "bands", title: "Layers", body: Body(items: ["Edge", "Core"])),
        ])
        #expect(try descriptions(deck, .chart) == ["Column chart. ARR: Q1 12.5, Q2 late 14. Series 2: Q1 8, Q2 late 9."])
        #expect(try descriptions(deck, .diagram) == [
            "Process diagram, 2 steps: Plan, Build & test.",
            "Cycle diagram, 3 steps: Ask, Learn, Adjust.",
            "List diagram, 2 items: Edge, Core.",
        ])
    }

    @Test func templateChartsDescribeTheirData() async throws {
        let source = try Presentation()
        source.documentKind = .template
        let template = try PowerPointTemplate(data: source.serializedData(), name: "Corporate")
        let deck = try await reopened([chart("line", ["A", "B"], [IRSeries(name: "Test", values: [1, 2.25])])], template: template)
        #expect(try descriptions(deck, .chart) == ["Line chart. Test: A 1, B 2.25."])
    }

    @Test func largeChartsAreSummarizedAndPiesDescribeOnlyWhatTheyDraw() {
        let months = (1...30).map { "Day \($0)" }
        #expect(GraphicDescription.chart(.line, IRChart(kind: "line", categories: months,
            series: [IRSeries(name: "Visits", values: (1...30).map { Double($0 * 10) })]))
            == "Line chart. 30 categories, from Day 1 to Day 30. Visits ranges from 10 to 300.")
        #expect(GraphicDescription.chart(.pie, IRChart(kind: "pie", categories: ["Yes", "No"],
            series: [IRSeries(name: "Votes", values: [60, 40]), IRSeries(name: "Unused", values: [1, 2])]))
            == "Pie chart. Votes: Yes 60, No 40.")
    }

    @Test func numbersReadAsTheChartStoresThem() async throws {
        let values = [0.1 + 0.2, -0.0, -1.5, 1_000_000_000_000_001]
        let deck = try await reopened([chart("bar", ["Sum", "Zero", "Loss", "Big"], [IRSeries(name: "Rate", values: values)])])
        #expect(try descriptions(deck, .chart) == ["Column chart. Rate: Sum 0.3, Zero 0, Loss -1.5, Big 1000000000000001."])
        // What the reopened chart holds, so the two cannot drift apart unnoticed.
        #expect(try deck.slides[0].charts.first?.series.first?.values == [0.3, 0, -1.5, 1_000_000_000_000_001])
    }
}
