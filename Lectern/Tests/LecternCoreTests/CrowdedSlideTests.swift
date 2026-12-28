import Foundation
import Testing
import Rostrum
import RostrumLayout
@testable import LecternCore

/// One slide with more words than its drawing holds used to fail the whole
/// deck, after the user had paid for every slide in it.
@Suite struct CrowdedSlideTests {
    private static let sentence = "The team moves every remaining customer to the new contract, trains the regional partners, "
        + "and closes the old portal before the winter season begins in earnest."

    /// Every layout that is drawn once and cannot continue, filled well past
    /// what fits at a readable size.
    private static let crowded: [(String, Body)] = [
        ("timeline", Body(milestones: (1...5).map { IRMilestone(label: "Phase \($0)", detail: sentence) })),
        ("quadrant", Body(quadrants: (1...4).map { IRQuadrant(heading: "Corner \($0)", detail: sentence + " " + sentence) },
                          xAxis: "Effort", yAxis: "Impact")),
        ("diagram", Body(diagram: IRDiagram(kind: "pyramid", items: (1...5).map { "Level \($0) — \(sentence)" }))),
        ("diagram", Body(diagram: IRDiagram(kind: "process", items: (1...5).map { "Step \($0) — \(sentence) \(sentence)" }))),
        ("bands", Body(items: (1...6).map { "Band \($0) — \(sentence) \(sentence)" })),
        ("metrics", Body(stats: (1...4).map { IRStat(value: "\($0) in every ten customers we asked", label: sentence + " " + sentence) })),
        ("bigNumber", Body(value: "$47M", label: Array(repeating: sentence, count: 12).joined(separator: " "))),
        ("statement", Body(claim: sentence + " " + sentence, lead: "Because every customer asked for it.")),
        ("callout", Body(bullets: (1...6).map { Bullet(text: "Reason \($0): \(sentence) \(sentence)") }, band: sentence + " " + sentence)),
        ("quote", Body(quote: Array(repeating: sentence, count: 4).joined(separator: " "), attribution: "A regional partner")),
        ("title", Body(subtitle: Array(repeating: sentence, count: 3).joined(separator: " "))),
        ("closing", Body(callToAction: Array(repeating: sentence, count: 3).joined(separator: " "), contact: "team@example.com")),
    ]

    private func render(_ slides: [IRSlide], design: String? = nil, smartArt: Bool = false, template: Bool = false,
                        images: [String: Data] = [:], sections: [IRSection]? = nil) async throws -> (DeckResult, DeckIR, URL) {
        let styles = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("App/Resources/Styles")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let ir = DeckIR(meta: Meta(title: "Crowded"), sections: sections, slides: slides)
        let source = try Presentation()
        source.documentKind = .template
        let native = template ? try PowerPointTemplate(data: source.serializedData(), name: "Native") : nil
        let result = try await DeckRenderer().render(ir, designURL: design.map { styles.appendingPathComponent($0 + ".md") },
                                                       notesEnabled: true, into: root, images: images, useSmartArt: smartArt, template: native)
        return (result, ir, root)
    }

    @Test(arguments: crowded.indices, [false, true])
    func aCrowdedSlideKeepsItsWordsAndTheDeck(index: Int, template: Bool) async throws {
        let (layout, body) = Self.crowded[index]
        let slide = IRSlide(id: "full", layout: layout, title: "How the migration unfolds", body: body, notes: "Say this")
        let after = IRSlide(id: "after", layout: "bullets", title: "What comes next", body: Body(bullets: [Bullet(text: "One more thing")]))
        let (result, ir, root) = try await render([slide, after], template: template)
        defer { try? FileManager.default.removeItem(at: root) }
        let issues = try RenderContentCheck.inspect(result.url, expected: ir).issues
        #expect(issues.isEmpty, "\(layout): \(issues)")
        // Some template layouts have room for all of it, which is fine too.
        #expect(template || result.warnings.contains { $0.hasPrefix("How the migration unfolds: too much text for its design") }, "\(result.warnings)")
        #expect(result.droppedContent.isEmpty && result.schemaIssues.isEmpty)
    }

    /// In the order someone would read the slide aloud.
    @Test func wordsFlowInReadingOrder() {
        func words(_ layout: String, _ body: Body) -> [String]? {
            PanelPagination.blocks(IRSlide(id: "s", layout: layout, title: "Title", body: body))?.map(\.visibleText)
        }
        #expect(words("statement", Body(claim: "Claim", lead: "Reason")) == ["Claim", "Reason"])
        #expect(words("diagram", Body(diagram: IRDiagram(kind: "cycle", items: ["Plan", "Do"]))) == ["1. Plan", "2. Do"])
        #expect(words("diagram", Body(diagram: IRDiagram(kind: "pyramid", items: ["Peak", "Base"]))) == ["Peak", "Base"])
        #expect(words("quadrant", Body(quadrants: [IRQuadrant(heading: "Do", detail: "Now")], xAxis: "Effort", yAxis: "Impact")) == ["Effort × Impact", "Do\nNow"])
        #expect(words("timeline", Body(bullets: [Bullet(text: "Only bullets", subBullets: ["Below"])])) == ["Only bullets", "– Below"])
        #expect(words("sectionHeader", Body(items: ["First"], bullets: [Bullet(text: "Second")])) == ["First", "Second"])
        #expect(words("chart", Body()) == nil && words("bullets", Body()) == nil)
    }

    /// A heading is repeated with every part of its detail, unless it is too
    /// long for that. Then it goes on like any other words.
    @Test func aHeadingTooLongToRepeatIsWrittenOnce() throws {
        func words(_ name: String, _ count: Int) -> String { (1...count).map { "\(name)\($0)" }.joined(separator: " ") }
        let slide = IRSlide(id: "t", layout: "timeline", title: "Title", body: Body(milestones: [IRMilestone(label: words("heading", 30), detail: words("detail", 15))]))
        let pages = try PanelPagination.reflow(slide) { page in
            (page.body?.bullets ?? []).reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count } <= 12
        }
        #expect(pages.count == 4 && pages.flatMap { $0.body?.bullets ?? [] }.map(\.text).joined() == words("heading", 30) + "\n" + words("detail", 15))
    }

    /// Where not even text fits, a drawing gets the chance it always had, and
    /// the lines around its title are only kept where the layout is made of them.
    @Test func aDrawingThatCannotBecomeTextStaysADrawing() throws {
        func prepare(_ layout: String, _ body: Body) throws -> AuthoredPagination.Result {
            try AuthoredPagination.prepare(DeckIR(meta: Meta(title: "T"), slides: [IRSlide(id: "s", layout: layout, title: "Title", body: body)]),
                                           images: ["s": Data([1])]) { _, _ in false }
        }
        let kept = try prepare("timeline", Body(milestones: [IRMilestone(label: "Q1", detail: "Start")]))
        #expect(kept.deck.slides.map(\.layout) == ["timeline"] && kept.images.keys.sorted() == ["s"] && kept.warnings.isEmpty)
        #expect(throws: LayoutError.self) { try prepare("bullets", Body(bullets: [Bullet(text: "Point")])) }
        for (layout, kicker, lead) in [("title", nil, nil), ("sectionHeader", "Q1", nil), ("statement", "Q1", "Up")] as [(String, String?, String?)] {
            let result = try prepare(layout, Body(kicker: "Q1", claim: "Claim", lead: "Up"))
            #expect(result.deck.slides[0].body?.kicker == kicker && result.deck.slides[0].body?.lead == lead, "\(layout)")
            #expect(result.omitted.count == [kicker, lead].filter { $0 == nil }.count, "\(layout): \(result.omitted)")
        }
    }

    /// Six steps drawn as five would be a different process.
    @Test(arguments: [false, true])
    func aDrawingNeverLeavesOutTheItemsItHasNoPlaceFor(smartArt: Bool) async throws {
        func items(_ count: Int) -> [String] { (1...count).map { "Item \($0)" } }
        let bodies: [(String, Body, Int)] = [
            ("metrics", Body(stats: items(6).map { IRStat(value: $0, label: "Label") }), 1),
            ("diagram", Body(diagram: IRDiagram(kind: "process", items: items(6))), smartArt ? 0 : 1),
            ("diagram", Body(diagram: IRDiagram(kind: "pyramid", items: items(7))), 1),
            ("timeline", Body(milestones: items(7).map { IRMilestone(label: $0, detail: "Done") }), 1),
            ("quadrant", Body(quadrants: items(5).map { IRQuadrant(heading: $0, detail: "Detail") }), 1),
        ]
        for (index, (layout, body, flowed)) in bodies.enumerated() {
            let (result, ir, root) = try await render([IRSlide(id: "s", layout: layout, title: "Title \(index)", body: body)], smartArt: smartArt)
            defer { try? FileManager.default.removeItem(at: root) }
            #expect(try RenderContentCheck.inspect(result.url, expected: ir).issues.isEmpty, "\(layout)")
            #expect(result.droppedContent.isEmpty && result.warnings.count == flowed, "\(layout): \(result.warnings)")
        }
    }

    /// Points without bands of their own are drawn as bands, below them too.
    @Test(arguments: [false, true])
    func bandsKeepTheirSubPoints(template: Bool) async throws {
        let body = Body(items: [], bullets: (1...3).map { Bullet(text: "Point \($0)", subBullets: ["Reason \($0)"]) })
        let (result, ir, root) = try await render([IRSlide(id: "b", layout: "bands", title: "Title", body: body)], template: template)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(try RenderContentCheck.inspect(result.url, expected: ir).issues.isEmpty)
    }

    /// A headline too long to leave a chart any height goes ahead of it.
    @Test(arguments: [(9, 1, true), (17, 2, true), (17, 2, false), (60, 4, true)])
    func aChartKeepsItsHeightUnderAnyHeadline(repeats: Int, slides: Int, hasLines: Bool) async throws {
        let chart = IRChart(kind: "bar", categories: ["A", "B"], series: [.init(name: "Units", values: [1, 2])])
        let title = Array(repeating: "A headline that will not stop", count: repeats).joined(separator: " ")
        let body = Body(kicker: hasLines ? "Results" : nil, chart: chart, lead: hasLines ? Self.sentence + " " + Self.sentence : nil, source: "Example data")
        let (result, ir, root) = try await render([IRSlide(id: "c", layout: "chart", title: title, body: body)])
        defer { try? FileManager.default.removeItem(at: root) }
        let deck = try Presentation(contentsOf: result.url)
        let frame = try #require(try deck.slides[deck.slides.count - 1].shapes.all.first { $0.kind == .chart }?.frame)
        #expect(frame.height >= .points(60) && deck.slides.count == slides, "\(frame.height.points) on \(deck.slides.count)")
        // One slide has no room for the lines and says so. Two show everything.
        #expect(result.droppedContent.count == (slides == 1 ? 2 : 0), "\(result.droppedContent)")
        #expect(try RenderContentCheck.inspect(result.url, expected: ir).issues.count == result.droppedContent.count)
    }

    /// A closing slide ignores its picture, so its overflow must as well.
    @Test func flowingDoesNotBringBackAPictureTheLayoutLeavesOut() async throws {
        let picture = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/iZk9HQAAAABJRU5ErkJggg=="))
        func pictures(_ index: Int) async throws -> Int {
            let (layout, body) = Self.crowded[index]
            let (result, _, root) = try await render([IRSlide(id: "p", layout: layout, title: "Title", body: body)], images: ["p": picture])
            defer { try? FileManager.default.removeItem(at: root) }
            let deck = try Presentation(contentsOf: result.url)
            return deck.slides.flatMap { $0.shapes.all }.filter { $0.kind == .picture }.count
        }
        #expect(Self.crowded[11].0 == "closing" && Self.crowded[7].0 == "statement")
        #expect(try await pictures(11) == 0)
        #expect(try await pictures(7) > 0)
    }

    /// A design can set titles so large that one line of them fills the slide.
    /// They leave room for the content, also on a slide without a title and on
    /// the ones that a chart's long headline moves to.
    @Test(arguments: [(1, 1.45, 2), (7, 1.8, 3)])
    func aGiantTitleLeavesRoomForItsContent(repeats: Int, lineHeight: Double, slides: Int) async throws {
        let title = repeats == 1 ? "Results" : Array(repeating: "Results in every region", count: repeats).joined(separator: " ")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let design = root.appendingPathComponent("giant.md")
        let giant = "# Giant\n## Typography\n- title: family Inter, size 180pt, line \(lineHeight)"
        #expect(Design.parse(giant).typeScale["title"]?.sizePt == 180)
        try giant.write(to: design, atomically: true, encoding: .utf8)
        let chart = IRChart(kind: "bar", categories: ["A", "B"], series: [.init(name: "Units", values: [1, 2])])
        let body = Body(kicker: "FY26", chart: chart, lead: String(repeating: "Plan ", count: 60))
        let ir = DeckIR(meta: Meta(title: "Giant"), slides: [
            IRSlide(id: "b", layout: "bullets", body: Body(bullets: [Bullet(text: "OK")])),
            IRSlide(id: "c", layout: "chart", title: title, body: body)])
        let result = try await DeckRenderer().render(ir, designURL: design, notesEnabled: true, into: root)
        let deck = try Presentation(contentsOf: result.url)
        let frame = try #require(try deck.slides[deck.slides.count - 1].shapes.all.first { $0.kind == .chart }?.frame)
        #expect(deck.slides.count >= slides && frame.height >= .points(144), "\(deck.slides.count) \(frame.height.points)")
        // Either a line had no room and is reported, or everything is on the slides.
        #expect(try RenderContentCheck.inspect(result.url, expected: ir).issues.count == result.droppedContent.count, "\(result.droppedContent)")
    }

    /// Nowhere is there room for the headline, so the chart keeps it.
    @Test func aChartKeepsAHeadlineThatFitsNowhere() throws {
        let chart = IRChart(kind: "bar", categories: ["A"], series: [.init(name: "Units", values: [1])])
        let slide = IRSlide(id: "c", layout: "chart", title: "Results", body: Body(kicker: "FY26", chart: chart, lead: "Up"))
        let result = try AuthoredPagination.prepare(DeckIR(meta: Meta(title: "T"), slides: [slide]), images: [:]) { page, _ in page.kind == .chart && page.title == nil }
        #expect(result.deck.slides.map(\.title) == ["Results"] && result.deck.slides[0].body?.chart == chart)
        #expect(result.omitted.count == 2 && result.omitted[0].contains("FY26") && result.omitted[1].contains("Up"))
    }

    /// Words that only fit without their picture are worth more than an error.
    @Test func aTemplateWithoutRoomForThePictureKeepsTheWords() async throws {
        let source = try Presentation()
        source.documentKind = .template
        try Self.setPlaceholders([(0, "title", (48, 28, 864, 60)), (1, "obj", (48, 126, 864, 120))], on: "obj", in: source)
        try Self.setPlaceholders([(0, "title", (48, 28, 864, 60)), (1, "body", (48, 126, 400, 40)), (2, "pic", (480, 126, 432, 378))], on: "blank", as: "picTx", in: source)
        let template = try PowerPointTemplate(data: source.serializedData(), name: "Small")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let ir = DeckIR(meta: Meta(title: "Small"), slides: [IRSlide(id: "n", layout: "bigNumber", title: "Orders", body: Body(value: "42", label: "Orders this year"))])
        let result = try await DeckRenderer().render(ir, designURL: nil, notesEnabled: true, into: root, images: ["n": FeaturePipelineFixture.pixels], template: template)
        #expect(try RenderContentCheck.inspect(result.url, expected: ir).issues.isEmpty)
        #expect(result.warnings.contains { $0.contains("picture") }, "\(result.warnings)")
    }

    /// Replace a native layout's placeholders with (index, type, frame) in points.
    /// Text does not flow through a body with `columns`, so only drawings fit there.
    private static func setPlaceholders(_ placeholders: [(Int, String, (Int, Int, Int, Int))], on layout: String, as type: String? = nil, columns: Int = 1, size: Int? = nil, in deck: Presentation) throws {
        let part = try #require(deck.allLayouts.first { $0.type == layout }).part
        let dom = try part.dom()
        if let type { dom[attribute: "type"] = type }
        let tree = try #require(dom.firstChild(named: "p:cSld")?.firstChild(named: "p:spTree"))
        tree.children.removeAll { if case .element(let shape) = $0 { shape.name == "p:sp" } else { false } }
        for (index, type, frame) in placeholders {
            let style = type == "obj" ? size.map { "<a:lvl1pPr><a:defRPr sz=\"\($0)00\"/></a:lvl1pPr>" } ?? "" : ""
            let (x, y, width, height) = (frame.0 * 12700, frame.1 * 12700, frame.2 * 12700, frame.3 * 12700)
            tree.appendElement(try XML.parse(Data("""
            <p:sp xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"><p:nvSpPr><p:cNvPr id="\(index + 20)" name="\(type)"/><p:cNvSpPr/><p:nvPr><p:ph type="\(type)" idx="\(index)"/></p:nvPr></p:nvSpPr><p:spPr><a:xfrm><a:off x="\(x)" y="\(y)"/><a:ext cx="\(width)" cy="\(height)"/></a:xfrm></p:spPr><p:txBody><a:bodyPr\(columns > 1 && type == "obj" ? " numCol=\"\(columns)\"" : "")/><a:lstStyle>\(style)</a:lstStyle><a:p/></p:txBody></p:sp>
            """.utf8)))
        }
        part.markDirty()
    }

    /// The template has a roomier layout without a picture. Words that need
    /// more than one slide anyway do not push the picture out.
    @Test(arguments: [("quote", 0), ("cards", 0), ("timeline", 0), ("quote", 1)])
    func everyPageOfATemplateSlideShowsItsPicture(layout: String, variant: Int) async throws {
        let source = try Presentation()
        try Self.setPlaceholders([(0, "title", (48, 28, 864, 90)), (1, "body", (48, 126, 400, 180)), (2, "pic", (480, 126, 432, 378))], on: "blank", as: "picTx", in: source)
        let words = Array(repeating: Self.sentence, count: 28).joined(separator: " ")
        var body = Body(quote: words, attribution: "A partner", milestones: (1...3).map { IRMilestone(label: "Phase \($0)", detail: words) })
        body.panels = (1...3).map { .init(heading: "Card \($0)", detail: words) }
        source.documentKind = .template
        let template = try PowerPointTemplate(data: source.serializedData(), name: "Native")
        let deck = try Presentation.fromTemplate(data: template.data)
        var images = ["q": FeaturePipelineFixture.pixels, "q-continued-2": Data([2])], warnings: [String] = []
        let ir = DeckIR(meta: Meta(title: "Pages"), slides: [IRSlide(id: "q", layout: layout, title: "Title", body: body)])
        // Recovery can ask for another layout for the first page, here one
        // that has no place for the picture.
        var variants = ["q": variant]
        let prepared = try TemplateRendering.prepare(ir, in: deck, template: template, warnings: &warnings, layoutVariants: &variants, images: &images)
        let pictures = try prepared.slides.map { page in
            try TemplateRendering.build(page, in: deck, template: template, image: images[page.id], warnings: &warnings,
                                        variant: variants[page.id] ?? 0).shapes.all.filter { $0.kind == .picture }.count
        }
        #expect(pictures.count > 1 && pictures.allSatisfy { $0 == 1 }, "\(pictures) \(warnings)")
    }

    /// A template can have room for drawings only. Then bands do without the
    /// points below them, which are reported, and four cards become two and two.
    @Test func aTemplateForDrawingsOnlyKeepsItsDrawings() throws {
        let source = try Presentation()
        for layout in source.allLayouts.compactMap(\.type) {
            try Self.setPlaceholders([(0, "title", (48, 28, 864, 60)), (1, "obj", (48, 126, 400, 160)), (2, "pic", (480, 126, 432, 378))], on: layout, columns: 2, in: source)
        }
        source.documentKind = .template
        let template = try PowerPointTemplate(data: source.serializedData(), name: "Drawings")
        let deck = try Presentation.fromTemplate(data: template.data)
        func pages(_ layout: String, _ body: Body) throws -> (pictures: [Int], warnings: [String]) {
            var images = ["s": FeaturePipelineFixture.pixels], warnings: [String] = [], variants: [String: Int] = [:]
            let ir = DeckIR(meta: Meta(title: "T"), slides: [IRSlide(id: "s", layout: layout, title: "Title", body: body)])
            let prepared = try TemplateRendering.prepare(ir, in: deck, template: template, warnings: &warnings, layoutVariants: &variants, images: &images)
            return (try prepared.slides.map { page in
                try TemplateRendering.build(page, in: deck, template: template, image: images[page.id], warnings: &warnings).shapes.all.filter { $0.kind == .picture }.count
            }, warnings)
        }
        let bands = try pages("bands", Body(bullets: (1...2).map { point in Bullet(text: "Point \(point)", subBullets: (1...6).map { "Reason \(point).\($0)" }) }))
        #expect(bands.pictures == [1] && bands.warnings.count == 12 && bands.warnings[11].contains("“Reason 2.6”"), "\(bands)")
        let cards = try pages("cards", Body(panels: (1...4).map { .init(heading: "Card \($0)", detail: "One line") }))
        #expect(cards.pictures == [1, 1], "\(cards)")
    }

    /// Bands show the points below them as well, but not in the place of a
    /// picture that the same words could stand beside. That goes for a layout
    /// that recovery asks for too, here one with text too large for the words.
    @Test(arguments: [0, 1])
    func bandsThatGrowLeaveThePictureItsPlace(variant: Int) throws {
        let source = try Presentation()
        try Self.setPlaceholders([(0, "title", (48, 28, 864, 60)), (1, "obj", (48, 126, 864, 378))], on: "obj", in: source)
        for (layout, size) in [("blank", 18), ("secHead", 36)] {
            try Self.setPlaceholders([(0, "title", (48, 28, 864, 60)), (1, "obj", (48, 126, 400, 160)), (2, "pic", (480, 126, 432, 378))], on: layout, as: "picTx", size: size, in: source)
        }
        source.documentKind = .template
        let template = try PowerPointTemplate(data: source.serializedData(), name: "Beside")
        let deck = try Presentation.fromTemplate(data: template.data)
        var images = ["b": FeaturePipelineFixture.pixels], warnings: [String] = [], variants = ["b": variant]
        let ir = DeckIR(meta: Meta(title: "T"), slides: [IRSlide(id: "b", layout: "bands", title: "Title", body: Body(bullets: (1...2).map { Bullet(text: "Point \($0)", subBullets: ["Reason \($0)"]) }))])
        let prepared = try TemplateRendering.prepare(ir, in: deck, template: template, warnings: &warnings, layoutVariants: &variants, images: &images)
        let shapes = try prepared.slides.flatMap { try TemplateRendering.build($0, in: deck, template: template, image: images[$0.id], warnings: &warnings, variant: variants[$0.id] ?? 0).shapes.all }
        #expect(prepared.slides.count == 1 && shapes.filter { $0.kind == .picture }.count == 1, "\(warnings)")
        let text = shapes.compactMap { $0.textFrame?.text }.joined(separator: "\n")
        #expect(["Point 1", "Reason 1", "Point 2", "Reason 2"].allSatisfy(text.contains), "\(text)")
    }

    /// An address as long as a slide continues in the middle, in a template too.
    @Test(arguments: [false, true])
    func anEndlessSourceDoesNotFailTheDeck(template: Bool) async throws {
        let source = "https://example.com/" + String(repeating: "segment0123456789/", count: 320)
        let body = Body(source: source, milestones: (1...3).map { IRMilestone(label: "Phase \($0)", detail: "Plan") })
        let (result, ir, root) = try await render([IRSlide(id: "s", layout: "timeline", title: "Timeline", body: body)], template: template)
        defer { try? FileManager.default.removeItem(at: root) }
        // The read-back check wants every word whole, and this one is on several slides.
        #expect(try RenderContentCheck.inspect(result.url, expected: ir).issues == ["Slide s: missing or changed text at body.source."])
        let text = try Presentation(contentsOf: result.url).slides.flatMap { $0.shapes.all }.compactMap(\.textFrame)
            .flatMap(\.paragraphs).map(\.plainText).filter { $0.contains("/") }
        #expect(text.count > 1 && text.joined().contains(source), "\(result.warnings)")
    }

    /// Recovery replaces a slide's pages as one group, whatever drew them.
    @Test func aCrowdedTimelineCanBeRebuiltFromItsSavedContent() async throws {
        let slides = [IRSlide(id: "full", layout: "timeline", title: "The migration", body: Self.crowded[0].1),
                      IRSlide(id: "after", layout: "bullets", title: "Next", body: Body(bullets: [Bullet(text: "One more thing")]))]
        let (result, ir, root) = try await render(slides, sections: [IRSection(id: "all", title: "All", slideIds: ["full", "after"])])
        defer { try? FileManager.default.removeItem(at: root) }
        let snapshot = try RenderSnapshot(deck: ir).save(in: root)
        let rebuilt = try await DeckRenderer().retrySlide(snapshotURL: snapshot, sourceURL: result.url, slideID: "full", variant: 0, into: root)
        #expect(rebuilt.slideCount == result.slideCount && result.slideCount > 2)
        #expect(try RenderContentCheck.inspect(rebuilt.url, expected: ir).issues.isEmpty)
        #expect(try Presentation(contentsOf: rebuilt.url).sections[0].slideCount == rebuilt.slideCount)
    }

    /// Another slide can have the name a recovered slide gives its source notes.
    @Test func aRecoveredSlideTakesNoPictureFromAnother() async throws {
        let source = Array(repeating: "Source", count: 420).joined(separator: " ")
        let slides = [IRSlide(id: "t", layout: "bullets", title: "The migration", body: Body(bullets: [Bullet(text: "One thing")], source: source)),
                      IRSlide(id: "t-source-notes", layout: "imageRight", title: "Next", body: Body(bullets: [Bullet(text: "One more thing")]))]
        let images = ["t-source-notes": FeaturePipelineFixture.pixels]
        let (result, ir, root) = try await render(slides, images: images)
        defer { try? FileManager.default.removeItem(at: root) }
        let snapshot = try RenderSnapshot(deck: ir, images: images).save(in: root)
        let rebuilt = try await DeckRenderer().retrySlide(snapshotURL: snapshot, sourceURL: result.url, slideID: "t", variant: 0, into: root)
        let pictures = try Presentation(contentsOf: rebuilt.url).slides.map { slide in slide.shapes.all.filter { $0.kind == .picture }.count }
        #expect(pictures.count > 2 && pictures.dropLast().allSatisfy { $0 == 0 } && pictures.last == 1, "\(pictures)")
    }

    /// The builder shrinks a subtitle for as long as it takes to fit, which can
    /// be far too small to read. The deck shows it as text instead.
    @Test(arguments: [(12, true), (60, false)])
    func aSubtitleIsNotShrunkOutOfSight(words: Int, fits: Bool) async throws {
        let subtitle = Array(repeating: "customers", count: words).joined(separator: " ")
        let (result, ir, root) = try await render([IRSlide(id: "t", layout: "title", title: "The migration", body: Body(subtitle: subtitle))])
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(result.warnings.isEmpty == fits, "\(result.warnings)")
        #expect(try RenderContentCheck.inspect(result.url, expected: ir).issues.isEmpty)
    }

    /// Without the design's font, a text slide reserves one line for a title of
    /// four. The cover keeps its words either way, and the title of the deck has
    /// one line at the foot of the next slide, or none. A cover alone has none.
    @Test(arguments: ["How\nthe\nmigration\nunfolds", "The migration\nin North America", String(repeating: "A title without an end ", count: 12)], [1, 2])
    func aCoverWithABrokenTitleKeepsItsWords(title: String, slides: Int) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let design = root.appendingPathComponent("unknown.md")
        try "# Unknown\n## Typography\n- title: family No Such Face, size 40pt\n- display: family No Such Face, size 60pt".write(to: design, atomically: true, encoding: .utf8)
        let cover = IRSlide(id: "t", layout: "title", title: title, body: Body(subtitle: Array(repeating: Self.sentence, count: 4).joined(separator: " ")))
        let next = IRSlide(id: "n", layout: "bullets", title: "Next", body: Body(bullets: [Bullet(text: "One more thing")]))
        let ir = DeckIR(meta: Meta(title: title), slides: Array([cover, next].prefix(slides)))
        let result = try await DeckRenderer().render(ir, designURL: design, notesEnabled: true, into: root)
        #expect(try RenderContentCheck.inspect(result.url, expected: ir).issues.isEmpty)
        #expect(result.schemaIssues.isEmpty && result.droppedContent.isEmpty)
        let deck = try Presentation(contentsOf: result.url)
        let last = try deck.slides[deck.slides.count - 1]
        let feet = last.shapes.all.filter { (last.effectiveFrame(of: $0)?.y ?? .zero) > deck.bounds.maxY - .inches(0.6) }
            .compactMap { $0.textFrame?.text }.filter { $0 == title.replacingOccurrences(of: "\n", with: " ") }
        #expect(feet.count == (slides == 2 && title.count < 100 ? 1 : 0), "\(feet)")
    }

    /// Content that fits keeps its drawing.
    @Test func ordinarySlidesKeepTheirDesign() async throws {
        let short = "Customers move to the new contract"
        let slides = [
            IRSlide(id: "t", layout: "title", title: "How the migration unfolds",
                    body: Body(subtitle: "How four hundred regional customers moved to one contract in a winter, and what comes next for partners")),
            IRSlide(id: "l", layout: "timeline", title: "Timeline", body: Body(milestones: (1...5).map { IRMilestone(label: "Phase \($0)", detail: short) })),
            IRSlide(id: "q", layout: "quadrant", title: "Quadrant", body: Body(quadrants: (1...4).map { IRQuadrant(heading: "Corner \($0)", detail: short) })),
        ]
        let (result, ir, root) = try await render(slides)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(result.slideCount == 3 && result.warnings.isEmpty)
        #expect(try RenderContentCheck.inspect(result.url, expected: ir).issues.isEmpty)
    }

    /// Designs with generous spacing or very large numbers left some boxes no
    /// room for a single line, so these slides failed whatever they said.
    @Test(arguments: ["terracotta", "monolith", "vermilion", "aurora", "cinder"])
    func generousDesignsCanDrawEveryLayout(design: String) async throws {
        let slides = [
            IRSlide(id: "n", layout: "bigNumber", title: "The year", body: Body(value: "$18.4M", label: "Recurring revenue at year end")),
            IRSlide(id: "q", layout: "quadrant", title: "Where to spend the next quarter",
                    body: Body(quadrants: (1...4).map { IRQuadrant(heading: "Corner \($0)", detail: "Large accounts with falling usage") }, xAxis: "Effort", yAxis: "Impact")),
        ]
        let (result, ir, root) = try await render(slides, design: design)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(result.slideCount == 2 && result.warnings.isEmpty, "\(result.warnings)")
        #expect(try RenderContentCheck.inspect(result.url, expected: ir).issues.isEmpty)
    }

    /// Trying a layout must leave nothing behind in the file.
    @Test func measuringLeavesNoPartsBehind() async throws {
        let slides = (1...2).map { IRSlide(id: "d\($0)", layout: "diagram", title: "Diagram \($0)", body: Body(diagram: IRDiagram(kind: "process", items: ["Plan", "Build", "Ship"]))) }
        let (result, _, root) = try await render(slides, smartArt: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let names = try ZipReader(data: Data(contentsOf: result.url)).entryNames
        #expect(names.filter { $0.hasPrefix("ppt/diagrams/data") }.count == 2, "\(names.filter { $0.contains("diagram") })")
    }
}
