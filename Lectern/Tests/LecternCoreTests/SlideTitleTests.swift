import Foundation
import Testing
import Rostrum
@testable import LecternCore

/// PowerPoint's outline, its slide navigator and screen readers know a slide by
/// its title. Section, quote, statement, number and closing slides had none.
@Suite struct SlideTitleTests {
    @Test func everySlideHasATitle() async throws {
        let slides = [
            IRSlide(id: "t", layout: "title", title: "Cover", body: Body(subtitle: "Sub")),
            IRSlide(id: "x", layout: "sectionHeader", title: "Part one", body: Body(kicker: "What changed")),
            IRSlide(id: "b", layout: "bullets", title: "Points", body: Body(bullets: [Bullet(text: "One")])),
            IRSlide(id: "q", layout: "quote", title: "Voices", body: Body(quote: "It worked", attribution: "A partner", source: "Interview")),
            IRSlide(id: "s", layout: "statement", title: "Thesis", body: Body(claim: "Renewals are the business")),
            IRSlide(id: "k", layout: "statement", title: "Thesis", body: Body(kicker: "In short", claim: "New business slowed", lead: "Everywhere")),
            IRSlide(id: "n", layout: "bigNumber", title: "Growth", body: Body(value: "42%", label: "more orders")),
            IRSlide(id: "u", layout: "bigNumber", body: Body(value: "42%", label: "more orders")),
            IRSlide(id: "g", layout: "table", title: "Regions", body: Body(table: IRTable(headers: ["Region"], rows: [["EMEA"]]))),
            IRSlide(id: "c", layout: "closing", title: "Next steps", body: Body(callToAction: "Start Monday")),
            // A source says where something comes from, not what the slide is.
            IRSlide(id: "e", layout: "sectionHeader", body: Body(source: "Annual report")),
        ]
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let result = try await DeckRenderer().render(DeckIR(meta: Meta(title: "Titles"), slides: slides), designURL: nil, notesEnabled: true, into: root)
        let titles = try Presentation(contentsOf: result.url).slides.map { slide in
            slide.shapes.all.filter { ["title", "ctrTitle"].contains($0.placeholder?.type) }.map { $0.textFrame?.text ?? "" }
        }
        #expect(titles == [["Cover"], ["Part one"], ["Points"], ["“It worked”"], ["Renewals are the business"], ["New business slowed"],
                           ["GROWTH"], ["42%\nmore orders"], ["Regions"], ["Next steps"], []])
    }
}
