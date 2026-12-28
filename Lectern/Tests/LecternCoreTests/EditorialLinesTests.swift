import Foundation
import Testing
import Rostrum
import RostrumLayout
@testable import LecternCore

/// The model is asked for a sentence under the title on most slides, and may
/// add a line above it. Both are paid for, so both are shown or reported.
@Suite struct EditorialLinesTests {
    private static let kicker = "Market context"
    private static let lead = "Renewals carried the year while new business slowed."

    /// A slide of every kind the model can choose, with content that fits.
    private static func slides(chart: Bool = true) -> [IRSlide] {
        let bullets = [Bullet(text: "First point"), Bullet(text: "Second point")]
        let panels = [("One", "Alpha"), ("Two", "Beta"), ("Three", "Gamma")].map { IRPanel(heading: $0.0, detail: $0.1) }
        func body(_ kind: SlideLayoutKind) -> Body {
            var body = Body()
            switch kind {
            case .title, .sectionHeader: break
            case .agenda: body.items = ["Results", "Outlook"]
            case .bullets, .imageLeft, .imageRight: body.bullets = bullets
            case .twoColumn, .comparison:
                body.left = Column(heading: "Before", bullets: ["Slow"]); body.right = Column(heading: "After", bullets: ["Fast"])
            case .quote: body.quote = "Keep it simple"; body.attribution = "Someone"
            case .bigNumber: body.value = "47"; body.label = "Net promoter score"
            case .metrics: body.stats = [IRStat(value: "12%", label: "Growth"), IRStat(value: "3", label: "Regions")]
            case .chart: body.chart = IRChart(kind: "bar", categories: ["A", "B"], series: [.init(name: "Units", values: [1, 2])])
            case .bands: body.items = ["Plan", "Build", "Ship"]
            case .diagram: body.diagram = IRDiagram(kind: "process", items: ["Plan", "Build", "Ship"])
            case .timeline: body.milestones = [IRMilestone(label: "Q1", detail: "Start"), IRMilestone(label: "Q2", detail: "Finish")]
            case .quadrant: body.quadrants = (1...4).map { IRQuadrant(heading: "Q\($0)", detail: "Detail \($0)") }
            case .cards, .threeColumn, .numberedSteps: body.panels = panels
            case .statement: body.claim = "Renewals are the business"
            case .callout: body.band = "ARR = customers × price"; body.bullets = bullets
            case .table: body.table = IRTable(headers: ["Region", "ARR"], rows: [["EMEA", "4"]])
            case .closing: body.callToAction = "Approve the plan"
            case .unknown: break
            }
            body.kicker = kicker; body.lead = lead
            return body
        }
        return SlideLayoutKind.knownCases.map { IRSlide(id: $0.name, layout: $0.name, title: "Title of \($0.name)", body: body($0)) }
    }

    /// `titleStyle` is that of a design whose font no machine has, so that a
    /// title takes the same room on all of them.
    private func render(_ slides: [IRSlide], smartArt: Bool = false, deckTitle: String = "Lines", sections: [IRSection]? = nil,
                        titleStyle: String? = nil) async throws -> (DeckResult, DeckIR, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let design = titleStyle.map { _ in root.appendingPathComponent("design.md") }
        if let design, let titleStyle {
            try "# Unknown\n## Typography\n- title: family No Such Face, \(titleStyle)".write(to: design, atomically: true, encoding: .utf8)
        }
        let ir = DeckIR(meta: Meta(title: deckTitle), sections: sections, slides: slides)
        return (try await DeckRenderer().render(ir, designURL: design, notesEnabled: true, into: root, useSmartArt: smartArt), ir, root)
    }

    @Test(arguments: [false, true])
    func everyLayoutShowsOrReportsThem(smartArt: Bool) async throws {
        let (result, ir, root) = try await render(Self.slides(), smartArt: smartArt)
        defer { try? FileManager.default.removeItem(at: root) }
        let missing = try RenderContentCheck.inspect(result.url, expected: ir).issues
        for line in [("kicker", Self.kicker), ("lead", Self.lead)] {
            let unseen = missing.filter { $0.hasSuffix("at body.\(line.0).") }
                .compactMap { $0.split(separator: " ").dropFirst().first?.dropLast() }.map(String.init)
            let reported = SlideLayoutKind.knownCases.map(\.name).filter { name in
                result.droppedContent.contains { $0.hasPrefix("\"Title of \(name)\":") && $0.contains("“\(line.1)”") }
            }
            #expect(Set(unseen) == Set(reported), "\(line.0) is missing without a word, or reported though shown")
        }
        // Only slides that are a single large line have no room for them.
        #expect(Set(result.droppedContent.compactMap { $0.split(separator: "\"").first.map(String.init) })
                == ["Title of sectionHeader", "Title of quote", "Title of bigNumber", "Title of closing"])
        #expect(result.schemaIssues.isEmpty)
    }

    /// What the model wrote twice and the slide shows once is not missing.
    @Test func aLineTheSlideShowsElsewhereIsNotReported() {
        func reported(_ layout: String, _ body: Body = Body(), title: String? = "Title", kicker: String? = nil, summary: String? = nil) -> Int {
            var dropped: [String] = []
            DeckRenderer.noteNoRoom(on: IRSlide(id: "s", layout: layout, title: title, body: body), kicker: kicker, summary: summary, into: &dropped)
            return dropped.count
        }
        #expect(reported("closing", Body(callToAction: "Approve the plan"), summary: "Approve the plan") == 0)
        #expect(reported("timeline", Body(kicker: "Same"), summary: "Same") == 0)
        #expect(reported("closing", title: nil, summary: "Thank you") == 0)
        #expect(reported("quote", Body(quote: "Health matters.", source: "WHO 2025"), kicker: "WHO 2025") == 0)
        #expect(reported("agenda", Body(items: ["Results"]), title: nil, kicker: "Agenda", summary: "Results") == 0)
        #expect(reported("quadrant", Body(quadrants: (1...4).map { IRQuadrant(heading: "Q\($0)", detail: "Now") }, xAxis: "Effort", yAxis: "Impact"), kicker: "Impact", summary: "Effort") == 0)
        #expect(reported("diagram", Body(diagram: IRDiagram(kind: "process", items: ["Plan", "Do"])), kicker: "Plan", summary: "Check") == 1)
        // A quote slide has no title, and a timeline no subtitle.
        #expect(reported("quote", Body(quote: "Keep it simple"), kicker: "Title", summary: "Keep it simple") == 1)
        #expect(reported("timeline", Body(subtitle: "Same"), kicker: "Same", summary: "Same") == 1)
    }

    /// A drawing that fits only without the lines around its title stays a
    /// drawing, and those lines are reported word for word.
    @Test(arguments: [("timeline", 10), ("diagram", 25)])
    func aFullDrawingKeepsItsDesign(layout: String, sentences: Int) async throws {
        var slide = try #require(Self.slides().first { $0.layout == layout })
        if layout == "timeline" { slide.body?.milestones = (1...5).map { IRMilestone(label: "Phase \($0)", detail: "Customers move to the new contract and partners are trained on it") } }
        let lead = String(repeating: "A long sentence about what this slide shows takes several lines. ", count: sentences)
        slide.body?.lead = lead
        let (result, ir, root) = try await render([slide])
        defer { try? FileManager.default.removeItem(at: root) }
        let issues = try RenderContentCheck.inspect(result.url, expected: ir).issues
        #expect(issues == ["Slide \(layout): missing or changed text at body.lead."])
        #expect(result.droppedContent.count == 1 && result.droppedContent[0].contains(lead))
        #expect(result.slideCount == 1 && result.warnings.isEmpty)
    }

    /// The lead is about both columns, so it never becomes a point of the left
    /// one, however long the columns are.
    @Test func aComparisonsLeadStaysAboveBothColumns() async throws {
        let point = "The team moves every remaining customer to the new contract before the winter season begins."
        var slide = try #require(Self.slides().first { $0.kind == .comparison })
        for points in [2, 12] {
            slide.body?.left?.bullets = (1...points).map { "Before \($0): \(point)" }
            slide.body?.right?.bullets = (1...points).map { "After \($0): \(point)" }
            let (result, ir, root) = try await render([slide])
            defer { try? FileManager.default.removeItem(at: root) }
            #expect(try RenderContentCheck.inspect(result.url, expected: ir).issues.isEmpty)
            #expect(result.droppedContent.isEmpty && (result.slideCount > 1) == (points > 2))
            let deck = try Presentation(contentsOf: result.url)
            let leads = deck.slides.flatMap { $0.shapes.all }.compactMap { $0.textFrame?.text }.filter { $0.contains(Self.lead) }
            #expect(leads == [Self.lead], "\(points) points: \(leads)")
        }
    }

    /// Later pages have the room the lead took on the first.
    @Test func onlyTheFirstPageOfColumnsMakesRoomForTheLead() throws {
        let points = (1...10).map { "Point \($0)" }
        let slide = IRSlide(id: "c", layout: "comparison", title: "Compare",
                            body: Body(left: Column(heading: "Before", bullets: points), right: Column(heading: "After", bullets: points), lead: Self.lead))
        let result = try AuthoredPagination.prepare(DeckIR(meta: Meta(title: "C"), slides: [slide]), images: [:]) { slide, _ in
            (slide.body?.left?.bullets.count ?? 0) <= (slide.body?.lead == nil ? 7 : 3)
        }
        #expect(result.deck.slides.map { $0.body?.left?.bullets.count } == [3, 7])
        #expect(result.deck.slides.map { $0.body?.lead } == [Self.lead, nil])
    }

    /// A column goes on at full width when the other is done, where a paragraph
    /// that was split for the narrow column fits again.
    @Test func piecesOfABulletThatShareASlideAreOneBullet() throws {
        let words = (1...12).map { "word\($0)" }.joined(separator: " ")
        let slide = IRSlide(id: "c", layout: "comparison", title: "Compare",
                            body: Body(left: Column(heading: "Before", bullets: ["Slow"]), right: Column(heading: "After", bullets: ["Fast", words, "Last"])))
        let result = try AuthoredPagination.prepare(DeckIR(meta: Meta(title: "C"), slides: [slide]), images: [:]) { slide, _ in
            let text = (slide.body?.bullets?.map(\.text) ?? slide.body?.right?.bullets ?? []).joined(separator: " ")
            return text.split(separator: " ").count <= (slide.kind == .bullets ? 20 : 5)
        }
        #expect(result.deck.slides.map(\.layout) == ["comparison", "bullets"])
        #expect(result.deck.slides.last?.body?.bullets?.map(\.text) == [words, "Last"], "\(result.deck.slides.map { $0.body?.bullets?.map(\.text) ?? [] })")
    }

    /// A kicker that fits its line can still take the row the columns need.
    @Test func columnsThatNeedTheKickersRowGetIt() throws {
        let slide = IRSlide(id: "c", layout: "comparison", title: "Compare",
                            body: Body(kicker: Self.kicker, left: Column(heading: "Before", bullets: ["Slow"]), right: Column(heading: "After", bullets: ["Fast"])))
        let result = try AuthoredPagination.prepare(DeckIR(meta: Meta(title: "C"), slides: [slide]), images: [:]) { slide, _ in
            slide.kind == .bullets || slide.body?.kicker == nil
        }
        #expect(result.deck.slides.map(\.layout) == ["bullets", "comparison"] && result.deck.slides[0].body?.bullets?.map(\.text) == [Self.kicker])
        #expect(result.deck.slides[1].body?.left?.bullets == ["Slow"] && result.omitted.isEmpty)
    }

    /// Rows and columns that fit without the lines around the title are not
    /// lost over them, on one slide or several.
    @Test func linesThatFitNowhereDoNotCostTheRows() throws {
        func prepare(_ layout: String, _ body: Body, fits: (IRSlide) -> Bool) throws -> AuthoredPagination.Result {
            try AuthoredPagination.prepare(DeckIR(meta: Meta(title: "C"), slides: [IRSlide(id: "s", layout: layout, title: "Title", body: body)]), images: [:]) { slide, _ in
                slide.body?.kicker == nil && slide.body?.items?.contains { $0.contains("\n") } != true && fits(slide)
            }
        }
        for (rows, pages) in [(["One"], [["One"]]), (["One", "Two", "Three"], [["One", "Two"], ["Three"]])] {
            let agenda = try prepare("agenda", Body(items: rows, lead: "Today\nTomorrow")) { $0.body?.lead == nil && ($0.body?.items?.count ?? 0) <= 2 }
            #expect(agenda.deck.slides.map { $0.body?.items } == pages && agenda.omitted.count == 1 && agenda.omitted[0].contains("Today\nTomorrow"))
        }
        let columns = Body(kicker: Self.kicker, left: Column(heading: "Before", bullets: ["Slow"]), right: Column(heading: "After", bullets: ["Fast"]), lead: Self.lead)
        let comparison = try prepare("comparison", columns) { $0.kind == .comparison }
        #expect(comparison.deck.slides.count == 1 && comparison.deck.slides[0].body?.lead == Self.lead && comparison.omitted.count == 1)
        // A blank row leaves nothing to flow. That is an error, not a deck without the slide.
        #expect(throws: LayoutError.self) { try prepare("agenda", Body(items: [""])) { _ in false } }
    }

    /// The title leaves the rows a single line, and the lead has two. It is
    /// left out, but its place in the list was never taken.
    @Test func anAgendaKeepsItsLinksWithoutItsLead() async throws {
        let agenda = IRSlide(id: "agenda", layout: "agenda", title: Array(repeating: "Plan", count: 60).joined(separator: " "), body: Body(items: ["Introduction"], lead: "Today\nTomorrow"))
        let topic = IRSlide(id: "t", layout: "bullets", title: "Introduction", body: Body(bullets: [Bullet(text: "Point")]))
        let (result, ir, root) = try await render([agenda, topic], sections: [IRSection(id: "a", title: "Introduction", slideIds: ["t"])], titleStyle: "size 40pt, line 1.4")
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(try RenderContentCheck.inspect(result.url, expected: ir).issues.count == result.droppedContent.count, "\(result.droppedContent)")
        let deck = try Presentation(contentsOf: result.url)
        let linked = deck.slides.flatMap { $0.shapes.all }.compactMap(\.textFrame).flatMap(\.paragraphs).filter { $0.runs.contains { $0.hyperlink != nil } }
        #expect(linked.map(\.plainText) == ["Introduction"])
    }

    /// The deck's title stands at the foot of every slide but the first. One
    /// that is too long for the line is left out there, also where a single
    /// slide has become two.
    @Test(arguments: ["comparison", "bullets"])
    func aLongDeckTitleCostsTheFooterNotTheDeck(layout: String) async throws {
        var slide = try #require(Self.slides().first { $0.layout == layout })
        slide.body?.kicker = "FY26\nOutlook"
        let title = Array(repeating: "operations", count: 40).joined(separator: " ")
        let (result, ir, root) = try await render(layout == "bullets" ? [slide, Self.slides()[1]] : [slide], deckTitle: title)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(try RenderContentCheck.inspect(result.url, expected: ir).issues.isEmpty && result.schemaIssues.isEmpty)
        let deck = try Presentation(contentsOf: result.url)
        #expect(deck.slides.count > 1 && !deck.slides.flatMap { $0.shapes.all }.contains { $0.textFrame?.text == title })
    }

    /// A drawing alone in its deck has no footer. On a second slide it could
    /// run into the source, which does not share its line on a single one.
    @Test func aDrawingAloneHasNoFooterOnItsSecondSlide() async throws {
        var chart = try #require(Self.slides().first { $0.kind == .chart })
        chart.title = Array(repeating: "Plan", count: 60).joined(separator: " ")
        chart.body?.source = "Source: Quarterly Operations Review, North America, FY 2026"
        let title = Array(repeating: "operations", count: 15).joined(separator: " ")
        let (result, _, root) = try await render([chart], deckTitle: title, titleStyle: "size 40pt")
        defer { try? FileManager.default.removeItem(at: root) }
        let deck = try Presentation(contentsOf: result.url)
        #expect(deck.slides.count == 2 && !deck.slides.flatMap { $0.shapes.all }.contains { $0.textFrame?.text == title })
    }

    /// A drawing with too many items that cannot become text either says which
    /// ones it has no place for, even if a line around its title says the same.
    @Test func itemsPastTheCapacityAreQuoted() async throws {
        let steps = ["Plan", "Build", "Test", "Ship", "Learn", "Repeat", "Archive"]
        let slide = IRSlide(id: "s", layout: "diagram", title: Array(repeating: "Plan", count: 90).joined(separator: " "),
                            body: Body(kicker: "Archive", diagram: IRDiagram(kind: "process", items: steps)))
        let (result, _, root) = try await render([slide], smartArt: true, titleStyle: "size 40pt")
        defer { try? FileManager.default.removeItem(at: root) }
        let shown = try Presentation(contentsOf: result.url).outline().slides.flatMap { $0.body.flatMap { $0.paragraphs.map(\.text) } + $0.diagrams.flatMap { $0 } }
        #expect(shown.contains { $0.contains("Archive") } || result.droppedContent.contains { $0.contains("“7. Archive”") }, "\(shown) \(result.droppedContent)")
    }

    /// A kicker that needs two lines would not fit on any page it is repeated on.
    @Test(arguments: ["agenda", "bullets", "comparison", "timeline"])
    func anOversizedKickerDoesNotFailTheDeck(layout: String) async throws {
        var slide = try #require(Self.slides().first { $0.layout == layout })
        slide.body?.kicker = "A line above the title is meant to be a few words long, and this one is a whole sentence that keeps going well past the edge of the slide"
        let (result, ir, root) = try await render([slide])
        defer { try? FileManager.default.removeItem(at: root) }
        let missing = try RenderContentCheck.inspect(result.url, expected: ir).issues
        #expect(missing.count == result.droppedContent.count && missing.allSatisfy { $0.contains("body.kicker") }, "\(missing) \(result.droppedContent)")
    }

    /// Text is measured, but a chart would be drawn at any height, even none.
    @Test(arguments: [false, true])
    func aLongLeadCannotSqueezeAGraphicToAStrip(smartArt: Bool) async throws {
        var slide = try #require(Self.slides().first { $0.kind == (smartArt ? .diagram : .chart) })
        let lead = Array(repeating: "A sentence that belongs above the graphic.", count: 28).joined(separator: " ")
        slide.body?.lead = lead
        let (result, _, root) = try await render([slide], smartArt: smartArt)
        defer { try? FileManager.default.removeItem(at: root) }
        let graphic = try #require(try Presentation(contentsOf: result.url).slides[0].shapes.all.first { [.chart, .diagram].contains($0.kind) })
        #expect(graphic.frame.height >= .points(144))
        #expect(result.droppedContent.count == 1 && result.droppedContent[0].contains(lead))
    }

    /// Row i of an agenda opens section i, on whichever page the row lands and
    /// whatever the slides and lines around it say.
    @Test(arguments: [2, 14])
    func agendaRowsOpenTheirOwnSections(count: Int) async throws {
        let rows = (1...count).map { $0 == 1 ? "MARKET CONTEXT" : "Agenda \($0): what changed, what it cost, and what each region should do about it next year" }
        let cover = IRSlide(id: "agenda-continued-2", layout: "title", title: rows[0])
        let agenda = IRSlide(id: "agenda", layout: "agenda", title: nil, body: Body(items: rows, kicker: Self.kicker, lead: Self.lead, source: "Agenda"))
        let topics = (1...count).map { IRSlide(id: "t\($0)", layout: "bullets", title: "Topic \($0)", body: Body(bullets: [Bullet(text: "Point")])) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let ir = DeckIR(meta: Meta(title: "Links"), sections: (1...count).map { IRSection(id: "s\($0)", title: "Topic \($0)", slideIds: ["t\($0)"]) }, slides: [cover, agenda] + topics)
        let result = try await DeckRenderer().render(ir, designURL: nil, notesEnabled: true, into: root)
        let deck = try Presentation(contentsOf: result.url)
        let pages = result.slideCount - count
        #expect((pages > 2) == (count > 2))
        var links: [(row: String, title: String)] = []
        for slide in deck.slides.prefix(pages) {
            for run in slide.shapes.all.compactMap(\.textFrame).flatMap(\.paragraphs).flatMap(\.runs) {
                guard let target = run.hyperlink else { continue }
                let page = try #require(deck.slides.first { $0.part.uri.value.hasSuffix("/" + target) })
                links.append((run.text, try #require(page.shapes.all.first { $0.placeholder?.type == "title" }?.textFrame?.text)))
            }
        }
        #expect(links.map(\.row) == rows && links.map(\.title) == topics.compactMap(\.title), "\(links)")
    }

    /// A template leaves out an empty title, a source can say what a row says,
    /// and a section without slides has nothing to open.
    @Test func aTemplateAgendaLinksItsRowsAndNothingElse() async throws {
        let source = try Presentation()
        source.documentKind = .template
        let template = try PowerPointTemplate(data: source.serializedData(), name: "Native")
        let agenda = IRSlide(id: "agenda", layout: "agenda", title: nil, body: Body(items: ["Old", "WHO"], source: "WHO"))
        let topic = IRSlide(id: "t", layout: "bullets", title: "Health", body: Body(bullets: [Bullet(text: "Point")]))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let ir = DeckIR(meta: Meta(title: "Links"), sections: [IRSection(id: "a", title: "Old", slideIds: []), IRSection(id: "b", title: "WHO", slideIds: ["t"])], slides: [agenda, topic])
        let result = try await DeckRenderer().render(ir, designURL: nil, notesEnabled: true, into: root, template: template)
        let paragraphs = try Presentation(contentsOf: result.url).slides[0].shapes.all.compactMap(\.textFrame).flatMap(\.paragraphs).filter { !$0.plainText.isEmpty }
        #expect(paragraphs.map(\.plainText) == ["Old", "WHO", "WHO"])
        #expect(paragraphs.map { $0.runs.contains { $0.hyperlink != nil } } == [false, true, false])
    }
}
