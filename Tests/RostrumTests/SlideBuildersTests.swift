import Foundation
import Testing
@testable import Rostrum

@Suite struct SlideBuildersTests {
    /// Every builder must produce a slide the builder itself laid out: its own
    /// shapes, positioned explicitly, and exactly ONE slideLayout relationship
    /// (the top blankCanvas risk).
    ///
    /// This used to assert `placeholders.isEmpty`, which conflated two things:
    /// "no layout placeholder shapes were cloned in" — still true and still
    /// checked — with "no shape carries a `p:ph` binding". The second is what
    /// left every generated deck with no titles at all: no outline view, no
    /// slide navigator, nothing for a screen reader. The builders now label the
    /// title they draw. What must stay true is that the geometry is still
    /// theirs, so every placeholder they mark carries an explicit `a:xfrm`, and
    /// that nothing empty was inherited.
    @Test func everyBuilderIsFreeShapeWithOneLayoutRel() throws {
        let builders: [(String, (Presentation) throws -> Slide)] = [
            ("title", { try $0.titleSlide("T", subtitle: "S", kicker: "K") }),
            ("section", { try $0.sectionSlide("Sec", subtitle: "sub", number: 1) }),
            ("bullet", { try $0.bulletSlide("B", ["a", "b", "c"], kicker: "K") }),
            ("twoColumn", { try $0.twoColumnSlide("Two", left: ["l1"], right: ["r1"]) }),
            ("comparison", { try $0.comparisonSlide("C", leftHeader: "L", left: ["a"], rightHeader: "R", right: ["b"]) }),
            ("chart", { try $0.chartSlide("Ch", .barClustered, ChartData(categories: ["A", "B"], name: "S", values: [1, 2])) }),
            ("callout", { try $0.calloutSlide(stat: "47", caption: "NPS") }),
            ("quote", { try $0.quoteSlide("Q", attribution: "me") }),
            ("table", { try $0.tableSlide("T", rows: [["A", "B"], ["1", "2"]]) }),
            ("timeline", { try $0.timelineSlide("T", milestones: [("Q1", "one"), ("Q2", "two")]) }),
            ("quadrant", { try $0.quadrantSlide("Q", quadrants: [("a", "1"), ("b", "2"),
                                                                 ("c", "3"), ("d", "4")]) }),
        ]
        for (name, make) in builders {
            let deck = try Presentation()
            let slide = try make(deck)
            #expect(!slide.shapes.all.isEmpty, "\(name) produced no shapes")
            for shape in slide.placeholders {
                // Marked, not inherited: the builder positioned it.
                #expect(shape.element.firstChild(named: "p:spPr")?
                    .firstChild(named: "a:xfrm") != nil,
                        "\(name) has a placeholder with no explicit frame")
                #expect(shape.textFrame?.text.isEmpty == false,
                        "\(name) left an empty placeholder, which shows as a prompt")
            }
            #expect(slide.placeholders.filter { $0.placeholder?.type == "title" }.count <= 1,
                    "\(name) has more than one title")
            #expect(slide.part.rels.items.filter { $0.type == RelType.slideLayout }.count == 1,
                    "\(name) has != 1 layout rel")
        }
    }

    /// The number has the space above the title's band to itself, however large
    /// the design sets it, and the title and the subtitle are as without one.
    @Test(arguments: [(18.0, 1.4), (72, 0.5), (88, 1), (240, 1.2), (960, 1)])
    func aSectionNumberStandsAboveItsTitle(display: Double, lineHeight: Double) throws {
        let deck = try Presentation()
        let style = deck.style.with(.display) { $0.sizePt = display; $0.lineHeight = lineHeight }
        func section(_ number: Int?) throws -> [Shape] { try deck.sectionSlide("The Quarter", subtitle: "What changed", number: number, style: style).shapes.all }
        let shapes = try section(7), plain = try section(nil)
        #expect(shapes.map { $0.textFrame?.text } == ["07", "The Quarter", "What changed"])
        for (numbered, unnumbered) in zip(shapes.dropFirst(), plain) {
            #expect(numbered.frame == unnumbered.frame)
            #expect(numbered.element.firstChild(named: "p:txBody")?.serialized() == unnumbered.element.firstChild(named: "p:txBody")?.serialized())
        }
        let layout = RichTextLayout(textBody: try #require(shapes[0].element.firstChild(named: "p:txBody")), width: shapes[0].frame.width.points,
                                    height: shapes[0].frame.height.points, fonts: deck.fonts, theme: deck.theme)
        let line = try #require(layout.lines.first)
        #expect(layout.fits && line.baseline <= shapes[0].frame.height.points && (line.spans.first?.run.fontSize ?? 0) >= min(display, 80))
        #expect(shapes[0].frame.minY.points >= 0 && shapes[0].frame.maxY.points <= shapes[1].frame.minY.points - 6)
    }

    /// An accent too pale for its canvas is deepened, not replaced. Badges,
    /// levels and numbers used to turn plain black in most designs.
    @Test(arguments: [("FFFFFF", "1A1A1A"), ("101418", "F5F5F5"), ("F9F6EE", "44382D")])
    func diagramsAndNumbersKeepTheirAccents(background: String, ink: String) throws {
        let deck = try Presentation()
        let style = deck.style.with(background: Color(background), ink: Color(ink),
                                    accents: ["ED7D31", "A9C77D", "1550B0", "FFC000"].map { Color($0) })
        let words = ["Plan", "Build", "Ship", "Learn"]
        func fills(_ slide: Slide, _ geometry: String) -> [Color] {
            slide.shapes.all.compactMap { shape in
                guard let properties = shape.element.firstChild(named: "p:spPr"),
                      properties.firstChild(named: "a:prstGeom")?[attribute: "prst"] == geometry else { return nil }
                return properties.firstChild(named: "a:solidFill")?.firstChild(named: "a:srgbClr")?[attribute: "val"].map { Color($0) }
            }
        }
        func type(_ slide: Slide, _ texts: [String]) -> [Color] {
            slide.shapes.all.compactMap { shape in shape.textFrame?.paragraphs.first?.runs.first.flatMap { texts.contains($0.text) ? $0.color : nil } }
        }
        let milestones = try deck.timelineSlide("Title", milestones: words.map { ($0, "Done") }, style: style)
        for (name, colors, minimum) in try [
            ("process", fills(deck.processSlide("Title", steps: words, style: style), "ellipse"), 3.0),
            ("pyramid", fills(deck.pyramidSlide("Title", levels: words, style: style), "trapezoid"), 3.0),
            ("metrics", type(deck.metricsSlide("Title", metrics: words.map { ($0, "Label") }, style: style), words), 4.5),
            ("timeline markers", fills(milestones, "ellipse"), 4.5), ("timeline labels", type(milestones, words), 4.5),
        ] {
            #expect(colors.count == 4, "\(name): \(colors)")
            #expect(Set(colors).count == 4 && Set(colors).isDisjoint(with: [style.ink, .black, .white]), "\(name): \(colors)")
            for color in colors { #expect(color.contrastRatio(with: style.background) >= minimum, "\(name): \(color)") }
        }
    }

    /// Every content layout can carry a line above its title and a sentence
    /// below it. The content starts under both and stays on the slide.
    @Test func contentBuildersMakeRoomForAKickerAndALead() throws {
        let deck = try Presentation()
        let lead = "One sentence that says what this slide shows, before anyone reads the detail on it."
        let data = ChartData(categories: ["A", "B"], name: "S", values: [1, 2])
        let words = ["Plan", "Build", "Ship"]
        let builders: [(String, (String?, String?) throws -> Slide)] = [
            ("bullet", { try deck.bulletSlide("Title", words, kicker: $0, lead: $1) }),
            ("twoColumn", { try deck.twoColumnSlide("Title", left: words, right: words, kicker: $0, lead: $1) }),
            ("comparison", { try deck.comparisonSlide("Title", leftHeader: "L", left: words, rightHeader: "R", right: words, kicker: $0, lead: $1) }),
            ("process", { try deck.processSlide("Title", steps: words, kicker: $0, lead: $1) }),
            ("pyramid", { try deck.pyramidSlide("Title", levels: words, kicker: $0, lead: $1) }),
            ("smartArt", { try deck.smartArtSlide("Title", kind: .process, items: words, kicker: $0, lead: $1) }),
            ("bands", { try deck.bandsSlide("Title", bands: words, kicker: $0, lead: $1) }),
            ("metrics", { try deck.metricsSlide("Title", metrics: words.map { ("1", $0) }, kicker: $0, lead: $1) }),
            ("chart", { try deck.chartSlide("Title", .barClustered, data, kicker: $0, lead: $1) }),
            ("timeline", { try deck.timelineSlide("Title", milestones: words.map { ($0, "Done") }, kicker: $0, lead: $1) }),
            ("quadrant", { try deck.quadrantSlide("Title", quadrants: (words + ["Learn"]).map { ($0, "Done") }, xAxis: "X", yAxis: "Y", kicker: $0, lead: $1) }),
            ("calloutBand", { try deck.calloutBandSlide("Title", band: "A = B", bullets: words, kicker: $0, lead: $1) }),
        ]
        for (name, build) in builders {
            let slide = try build("Context", lead)
            let shapes = slide.shapes.all
            func frame(_ text: String) throws -> Rect {
                let found = shapes.filter { $0.textFrame?.text.lowercased() == text.lowercased() }
                #expect(found.count == 1, "\(name): \(text)")
                return try #require(found.first).frame
            }
            let kickerFrame = try frame("Context"), titleFrame = try frame("Title"), leadFrame = try frame(lead)
            #expect(kickerFrame.y < titleFrame.y && titleFrame.maxY <= leadFrame.y, "\(name): order")
            let content = shapes.map(\.frame).filter { $0.y > leadFrame.y }
            #expect(!content.isEmpty, "\(name): content")
            for rect in content {
                #expect(rect.y >= leadFrame.maxY && rect.maxY <= deck.bounds.maxY && rect.height > .zero, "\(name): \(rect)")
            }
            #expect(try build(nil, "").part.dom().serialized() == build(nil, nil).part.dom().serialized(), "\(name): an empty lead takes no room")
        }
        #expect(try deck.validate().isEmpty)
    }

    /// On a small slide the badges make way for the words below them.
    @Test func stepsKeepTheirCaptionsUnderALead() throws {
        let deck = try Presentation()
        deck.slideSize = (.inches(10), .inches(5.625))
        let lead = Array(repeating: "One sentence that says what this process shows.", count: 6).joined(separator: " ")
        let slide = try deck.processSlide("Title", steps: ["Plan", "Build"], lead: lead)
        let caption = try #require(slide.shapes.all.first { $0.textFrame?.text == "Plan" }).frame
        #expect(caption.height >= .points(24) && caption.maxY <= deck.bounds.maxY, "\(caption)")
        // Where even that is too much, there is no slide with empty boxes.
        #expect(throws: RostrumError.self) { try deck.processSlide("Title", steps: ["Plan", "Build"], lead: lead + " " + lead) }
        #expect(deck.slides.count == 2)
        let badges = try [nil, ""].map { try deck.processSlide("Title in several words", steps: ["Plan", "Build"], kicker: "Q1", lead: $0).shapes.all.map(\.frame) }
        #expect(badges[0] == badges[1], "an empty lead is none")
        #expect(try deck.validate().isEmpty)
    }

    /// Spacing and number sizes come from the design, and some are generous. A
    /// box with less than one line in it cannot hold any words at all.
    @Test(arguments: [(18.0, 6.0, 130.0), (45, 18, 130), (22.5, 11, 378)])
    func generousDesignsLeaveRoomForWords(large: Double, small: Double, number: Double) throws {
        let deck = try Presentation()
        let spec = "## Spacing tokens\n- sm: \(small)pt\n- lg: \(large)pt\n## Typography tokens\n- stat: family Arial, size \(number)pt, line 1.15"
        let style = DeckStyle(theme: deck.theme, design: Design.parse(spec))
        #expect(style.spacing.lg == .points(large) && style.type(.stat).sizePt == number)
        let quadrant = try deck.quadrantSlide("Where to spend the next quarter", quadrants: (1...4).map { ("Corner \($0)", "Detail \($0)") },
                                              xAxis: "Effort", yAxis: "Impact", style: style)
        for shape in quadrant.shapes.all {
            guard let text = shape.textFrame?.text else { continue }
            // One line at the smallest size Lectern accepts, with its insets.
            if text.hasPrefix("Corner") || text.hasPrefix("Detail") { #expect(shape.frame.height >= .points(17 * 1.2 + 7.2), "\(text)") }
        }
        let callout = try deck.calloutSlide(stat: "$18.4M", caption: "Recurring revenue at year end", style: style)
        let tile = try #require(callout.shapes.all.first { $0.textFrame?.text.contains("$18.4M") == true })
        let sizes = try #require(tile.textFrame).paragraphs.compactMap { $0.runs.first?.fontSize }
        let needed = sizes[0] * 1.15 * 1.2 + style.spacing.sm.points + sizes[1] * style.type(.caption).lineHeight * 1.2 + 7.2
        #expect(needed <= tile.frame.height.points + 0.5 && sizes[0] > 60, "\(sizes) in \(tile.frame.height.points)")
    }

    /// PowerPoint reads a line feed inside a run as the end of the paragraph.
    @Test func aLineBreakInsideABulletIsASoftBreak() throws {
        let slide = try Presentation().bulletSlide("Title", ["Q1\nPilot with twelve customers", "Q2"])
        let list = try #require(slide.shapes.all.last)
        let paragraphs = try #require(list.element.firstChild(named: "p:txBody")).children(named: "a:p")
        #expect(paragraphs.count == 2 && list.textFrame?.text == "Q1\nPilot with twelve customers\nQ2")
        #expect(paragraphs[0].childElements.map(\.name) == ["a:pPr", "a:r", "a:br", "a:r"])
        let properties = paragraphs[0].childElements.dropFirst().map { $0.firstChild(named: "a:rPr")?.serialized() }
        #expect(Set(properties).count == 1 && properties[0] != nil, "the break is as tall as its text")
        #expect(paragraphs[1].childElements.map(\.name) == ["a:pPr", "a:r"])
    }

    /// A subtitle uses the free row below it before it is set smaller.
    @Test func aSubtitleTakesTheRowBelowBeforeItShrinks() throws {
        let deck = try Presentation()
        func subtitle(_ text: String) throws -> (height: Double, scale: String?) {
            let shape = try #require(deck.titleSlide("Title", subtitle: text).shapes.all.first { $0.textFrame?.text == text })
            let fit = shape.element.firstChild(named: "p:txBody")?.firstChild(named: "a:bodyPr")?.firstChild(named: "a:normAutofit")
            return (shape.frame.height.points, fit?[attribute: "fontScale"])
        }
        let short = try subtitle("Operating review"), broken = try subtitle("Q1\nOperating review")
        #expect(short.scale == nil && broken.scale == nil && broken.height > short.height)
    }

    /// A long number is set as large as it fits, not collapsed to its caption,
    /// and one that cannot be a big number at all keeps the design's size.
    @Test func longNumbersAreSetAsLargeAsTheyFit() throws {
        let deck = try Presentation()
        func size(_ stat: String, _ caption: String) throws -> Double {
            let slide = try deck.calloutSlide(stat: stat, caption: caption)
            return try #require(slide.shapes.all.compactMap(\.textFrame).first { $0.text.contains(stat) }?.paragraphs.first?.runs.first?.fontSize)
        }
        #expect(try size("47", "Net promoter score") > 110)
        let long = try size("$12,345,678,901.23", "Recurring revenue at the end of the year across every region")
        #expect((70...100).contains(long), "\(long)")
        #expect(try size("47", String(repeating: "A caption that runs on for far too long. ", count: 40)) == 112)
    }

    @Test func buildsOneOfEachValidatesAndReopens() throws {
        func build() throws -> Data {
            let deck = try Presentation()
            try deck.titleSlide("Q3 Business Review", subtitle: "Northwind", kicker: "FY26")
            try deck.sectionSlide("The Quarter", number: 1)
            try deck.bulletSlide("Highlights", ["ARR $18.4M", "Retention 91%"])
            try deck.twoColumnSlide("Growth", left: ["New logos"], right: ["Expansion"])
            try deck.comparisonSlide("Plan vs Actual", leftHeader: "Ahead", left: ["ARR"], rightHeader: "Behind", right: ["EMEA"])
            try deck.chartSlide("ARR", .line, ChartData(categories: ["Q1", "Q2", "Q3"], name: "ARR", values: [16, 17, 18]))
            try deck.calloutSlide(stat: "47", caption: "NPS, up from 31", kicker: "Sentiment")
            try deck.quoteSlide("Best quarter yet.", attribution: "The board")
            #expect(deck.slides.count == 9)          // 1 initial + 8 built
            #expect(try deck.validate().isEmpty)
            return try deck.serializedData()
        }
        let a = try build(), b = try build()
        #expect(a == b)                               // byte-deterministic
        _ = try Presentation(data: a)                 // reopens
    }

    @Test func bulletSlideReadsBack() throws {
        let deck = try Presentation()
        let slide = try deck.bulletSlide("Highlights", ["Alpha", "Beta", "Gamma"])
        let reopened = try Presentation(data: try deck.serializedData())
        let back = try reopened.slides[reopened.slides.count - 1]
        let text = back.shapes.compactMap { $0.textFrame?.text }.joined(separator: " ")
        #expect(text.contains("Alpha") && text.contains("Gamma"))
        // The bullet list carries real bullet chars.
        let hasBullet = try back.part.dom().firstChild(named: "p:cSld")!
            .firstChild(named: "p:spTree")!.children(named: "p:sp")
            .contains { $0.firstChild(named: "p:txBody")?.children(named: "a:p")
                .contains { $0.firstChild(named: "a:pPr")?.firstChild(named: "a:buChar") != nil } ?? false }
        #expect(hasBullet)
        // The title is a real title now; the bullets remain the builder's own
        // shape rather than an inherited body placeholder.
        #expect(slide.title?.textFrame?.text == "Highlights")
        #expect(slide.placeholders.allSatisfy { $0.textFrame?.text.isEmpty == false })
    }

    @Test func titleSlideUsesDisplayScaleAndLegibleColor() throws {
        let deck = try Presentation()
        try deck.titleSlide("Hello", subtitle: "World")
        let s = deck.style
        let reopened = try Presentation(data: try deck.serializedData())
        let slide = try reopened.slides[reopened.slides.count - 1]
        let dom = try slide.part.dom()
        let runs = allRuns(dom)
        // Some run is at the display size, and its color is legible on the bg.
        let sz = String(Int(s.type(.display).sizePt * 100))
        #expect(runs.contains { $0.firstChild(named: "a:rPr")?[attribute: "sz"] == sz })
        let titleColor = runs.first { $0.firstChild(named: "a:rPr")?[attribute: "sz"] == sz }
            .flatMap { $0.firstChild(named: "a:rPr")?.firstChild(named: "a:solidFill")?
                .firstChild(named: "a:srgbClr")?[attribute: "val"] }
        #expect(titleColor != nil)
        #expect(Color(titleColor!).contrastRatio(with: s.background) >= 4.5)
    }

    @Test func sectionSlideAutoContrastsOnLightAccent() throws {
        let deck = try Presentation()
        deck.applyDesign(Design.parse("## Palette\n- Accent 1: #FFD02F"))   // light accent
        try deck.sectionSlide("Looking Ahead")
        let reopened = try Presentation(data: try deck.serializedData())
        let slide = try reopened.slides[reopened.slides.count - 1]
        let dom = try slide.part.dom()
        let bg = dom.firstChild(named: "p:cSld")!.firstChild(named: "p:bg")!
            .firstChild(named: "p:bgPr")!.firstChild(named: "a:solidFill")!
            .firstChild(named: "a:srgbClr")![attribute: "val"]!
        #expect(bg == "FFD02F")
        // Title text must clear AA against the yellow section field.
        let titleColor = allRuns(dom).first?.firstChild(named: "a:rPr")?
            .firstChild(named: "a:solidFill")?.firstChild(named: "a:srgbClr")?[attribute: "val"]
        #expect(titleColor != nil)
        #expect(Color(titleColor!).contrastRatio(with: Color("FFD02F")) >= 4.5)
    }

    @Test func potxPlusDesignComesOutOnBrand() throws {
        // Synthesize a .potx, open it, apply a brand, and build a slide.
        let base = try Presentation()
        base.package.contentTypes.setOverride(
            partName: PackURI("/ppt/presentation.xml"), contentType: ContentType.presentationTemplateMain)
        let deck = try Presentation(data: try base.serializedData())
        deck.applyDesign(Design.parse("""
        ## Fonts
        - Heading: Georgia
        ## Palette
        - Background: #0B1D33
        - Text: #F7F4EE
        """))
        try deck.bulletSlide("On brand", ["one", "two"])
        let reopened = try Presentation(data: try deck.serializedData())
        let slide = try reopened.slides[reopened.slides.count - 1]
        let dom = try slide.part.dom()
        let bg = dom.firstChild(named: "p:cSld")!.firstChild(named: "p:bg")!
            .firstChild(named: "p:bgPr")!.firstChild(named: "a:solidFill")!
            .firstChild(named: "a:srgbClr")![attribute: "val"]!
        #expect(bg == "0B1D33")   // theme background flows through deck.style
        #expect(allRuns(dom).contains {
            $0.firstChild(named: "a:rPr")?.firstChild(named: "a:latin")?[attribute: "typeface"] == "Georgia"
        })
    }

    @Test func chartSlideEmbedsChartAndWorkbook() throws {
        let deck = try Presentation()
        try deck.chartSlide("ARR", .line, ChartData(categories: ["Q1", "Q2"], name: "ARR", values: [16, 18]))
        let reopened = try Presentation(data: try deck.serializedData())
        let charts = reopened.package.parts.keys.filter { $0.value.hasPrefix("/ppt/charts/") }
        let books = reopened.package.parts.keys.filter { $0.value.hasPrefix("/ppt/embeddings/") }
        #expect(charts.count == 1 && books.count == 1)
    }

    @Test func returnedSlideIsTweakable() throws {
        let deck = try Presentation()
        let slide = try deck.bulletSlide("T", ["a"])
        let before = slide.shapes.count
        try slide.shapes.addTextBox(Rect(x: .inches(1), y: .inches(6), width: .inches(3), height: .inches(1)))
        #expect(slide.shapes.count == before + 1)
    }

    private func allRuns(_ dom: XML.Element) -> [XML.Element] {
        (dom.firstChild(named: "p:cSld")?.firstChild(named: "p:spTree")?.children(named: "p:sp") ?? [])
            .flatMap { $0.firstChild(named: "p:txBody")?.children(named: "a:p") ?? [] }
            .flatMap { $0.children(named: "a:r") }
    }

    // MARK: - Tables

    @Test func tableSlideBuildsARectangularGridWithProportionalColumns() throws {
        let deck = try Presentation()
        let slide = try deck.tableSlide("Plans", rows: [
            ["Plan", "Notes"],
            ["Starter", "a much longer cell than the first column ever holds"],
            ["Team"],                                    // ragged on purpose
        ])
        let tbl = try #require(slide.part.dom().firstChild(named: "p:cSld")?
            .firstChild(named: "p:spTree")?.children(named: "p:graphicFrame").first?
            .firstChild(named: "a:graphic")?.firstChild(named: "a:graphicData")?
            .firstChild(named: "a:tbl"))
        let rows = tbl.children(named: "a:tr")
        #expect(rows.count == 3)
        // A short row is padded, so every row has a cell per grid column.
        #expect(rows.allSatisfy { $0.children(named: "a:tc").count == 2 })
        let widths = tbl.firstChild(named: "a:tblGrid")?.children(named: "a:gridCol")
            .compactMap { $0[attribute: "w"].flatMap(Int.init) } ?? []
        #expect(widths.count == 2)
        #expect(widths[1] > widths[0])          // the wordier column gets more room
        #expect(try deck.validate().isEmpty)
    }

    @Test func tableSlideColumnsSpanTheContentRectExactly() throws {
        let deck = try Presentation()
        let slide = try deck.tableSlide("W", rows: [["a", "bb", "ccc"], ["1", "2", "3"]])
        let frame = try #require(slide.part.dom().firstChild(named: "p:cSld")?
            .firstChild(named: "p:spTree")?.children(named: "p:graphicFrame").first)
        let total = frame.firstChild(named: "p:xfrm")?.firstChild(named: "a:ext")?[attribute: "cx"]
            .flatMap(Int.init) ?? 0
        let widths = frame.firstChild(named: "a:graphic")?.firstChild(named: "a:graphicData")?
            .firstChild(named: "a:tbl")?.firstChild(named: "a:tblGrid")?.children(named: "a:gridCol")
            .compactMap { $0[attribute: "w"].flatMap(Int.init) } ?? []
        #expect(widths.reduce(0, +) == total)   // no rounding gap at the right edge
    }

    // MARK: - Internal links

    @Test func slideLinkPointsAtAnotherSlideInTheSameDeck() throws {
        let deck = try Presentation()
        let agenda = try deck.bulletSlide("Agenda", ["Results"])
        let target = try deck.sectionSlide("Results")
        let run = try #require(agenda.shapes.compactMap(\.textFrame)
            .flatMap(\.paragraphs).flatMap(\.runs).first { $0.text == "Results" })
        run.setSlideLink(to: target)

        let rel = try #require(agenda.part.rels.items.first { $0.type == RelType.slide })
        #expect(!rel.isExternal)                                  // internal, not a URL
        #expect(rel.target.contains(target.part.uri.filename))
        #expect(run.hyperlink?.contains("slide") == true)
        // The jump action is what makes PowerPoint navigate rather than browse.
        let hlink = try #require(agenda.part.dom()
            .firstChild(named: "p:cSld")?.firstChild(named: "p:spTree")?
            .children(named: "p:sp").compactMap { $0.firstChild(named: "p:txBody") }
            .flatMap { $0.children(named: "a:p") }
            .flatMap { $0.children(named: "a:r") }
            .compactMap { $0.firstChild(named: "a:rPr")?.firstChild(named: "a:hlinkClick") }
            .first)
        #expect(hlink[attribute: "action"] == "ppaction://hlinksldjump")
        #expect(try deck.validate().isEmpty)
    }

    @Test func explicitAgendaLinkAppearanceSurvivesSaveAndPreview() throws {
        let deck = try Presentation()
        let agenda = try deck.bulletSlide("Agenda", ["Results"])
        let target = try deck.sectionSlide("Results")
        let run = try #require(agenda.shapes.compactMap(\.textFrame)
            .flatMap(\.paragraphs).flatMap(\.runs).first { $0.text == "Results" })
        run.color = Color("17324D")
        run.underline = false
        run.setSlideLink(to: target)
        let bytes = try deck.serializedData()
        let reopened = try Presentation(data: bytes)
        let restored = try #require(reopened.slides[1].shapes.compactMap(\.textFrame)
            .flatMap(\.paragraphs).flatMap(\.runs).first { $0.text == "Results" })
        #expect(restored.color?.hex == "17324D")
        #expect(!restored.underline)
        #expect(restored.hyperlink?.contains("slide") == true)
        #expect(Color("17324D").contrastRatio(with: .white) >= 4.5)
        let svg = try reopened.renderSVG(slideAt: 1)
        #expect(svg.contains("#17324D"))
        #expect(!svg.contains("underline"))
        #expect(try reopened.serializedData() == bytes)
    }

    @Test func numericTableColumnsAlignRightAndTextColumnsDoNot() throws {
        let deck = try Presentation()
        let slide = try deck.tableSlide("Plans", rows: [
            ["Plan", "Seats", "Price", "Support"],
            ["Starter", "5", "$29", "Community"],
            ["Team", "1,200", "$1,499", "Email"],
        ])
        let tbl = try #require(slide.part.dom().firstChild(named: "p:cSld")?
            .firstChild(named: "p:spTree")?.children(named: "p:graphicFrame").first?
            .firstChild(named: "a:graphic")?.firstChild(named: "a:graphicData")?
            .firstChild(named: "a:tbl"))
        func alignments(ofColumn column: Int) -> [String?] {
            tbl.children(named: "a:tr").map { row in
                row.children(named: "a:tc")[column].firstChild(named: "a:txBody")?
                    .children(named: "a:p").first?.firstChild(named: "a:pPr")?[attribute: "algn"]
            }
        }
        // Figures only read as a column when their digits line up — header
        // included, or it floats away from what it labels.
        #expect(alignments(ofColumn: 1).allSatisfy { $0 == "r" })
        #expect(alignments(ofColumn: 2).allSatisfy { $0 == "r" })
        // Words stay left, and a column mixing words in is not numeric.
        #expect(alignments(ofColumn: 0).allSatisfy { $0 != "r" })
        #expect(alignments(ofColumn: 3).allSatisfy { $0 != "r" })
    }

    @Test func aColumnMixingWordsWithFiguresStaysLeftAligned() throws {
        let deck = try Presentation()
        let slide = try deck.tableSlide("Plans", rows: [
            ["Plan", "Seats"],
            ["Starter", "5"],
            ["Enterprise", "Unlimited"],       // one word makes the column non-numeric
        ])
        let tbl = try #require(slide.part.dom().firstChild(named: "p:cSld")?
            .firstChild(named: "p:spTree")?.children(named: "p:graphicFrame").first?
            .firstChild(named: "a:graphic")?.firstChild(named: "a:graphicData")?
            .firstChild(named: "a:tbl"))
        let aligned = tbl.children(named: "a:tr").map { row in
            row.children(named: "a:tc")[1].firstChild(named: "a:txBody")?
                .children(named: "a:p").first?.firstChild(named: "a:pPr")?[attribute: "algn"]
        }
        #expect(aligned.allSatisfy { $0 != "r" })
    }

    // MARK: - Timeline and quadrant

    /// Preset geometries used on a slide, in document order.
    private func geometries(_ slide: Slide) throws -> [String] {
        (try slide.part.dom().firstChild(named: "p:cSld")?
            .firstChild(named: "p:spTree")?.children(named: "p:sp") ?? [])
            .compactMap { $0.firstChild(named: "p:spPr")?.firstChild(named: "a:prstGeom")?[attribute: "prst"] }
    }

    private func text(_ slide: Slide) throws -> String {
        allRuns(try slide.part.dom()).compactMap { $0.firstChild(named: "a:t")?.textContent }
            .joined(separator: " ")
    }

    @Test func timelineDrawsAMarkerPerMilestoneOnOneRule() throws {
        let deck = try Presentation()
        let slide = try deck.timelineSlide("Roadmap", milestones: [
            ("Q1", "Zip core"), ("Q2", "Charts"), ("Q3", "Corpus"),
        ])
        #expect(try geometries(slide).filter { $0 == "ellipse" }.count == 3)
        #expect(try geometries(slide).contains("rect"))          // the rule they sit on
        let words = try text(slide)
        for word in ["Q1", "Q2", "Q3", "Zip core", "Charts", "Corpus"] {
            #expect(words.contains(word))
        }
        #expect(try deck.validate().isEmpty)
    }

    @Test func timelineDropsMilestonesPastItsCapacity() throws {
        let deck = try Presentation()
        let many = (1...9).map { (label: "M\($0)", detail: "d\($0)") }
        let slide = try deck.timelineSlide("Too many", milestones: many)
        #expect(try geometries(slide).filter { $0 == "ellipse" }.count == SlideCapacity.timeline)
    }

    @Test func quadrantNeedsExactlyFour() throws {
        let deck = try Presentation()
        // Three is a different diagram, so the builder declines to guess: the
        // slide keeps its title and draws no cells at all.
        let short = try deck.quadrantSlide("Priorities", quadrants: [
            ("Alpha", "1"), ("Beta", "2"), ("Gamma", "3"),
        ])
        let words = try text(short)
        #expect(words.contains("Priorities"))
        #expect(!words.contains("Alpha") && !words.contains("Beta") && !words.contains("Gamma"))
    }

    @Test func quadrantKeepsAxisCaptionsClearOfTheCards() throws {
        let deck = try Presentation()
        let slide = try deck.quadrantSlide("Q", quadrants: [
            ("Ship now", "high value"), ("Plan", "high effort"),
            ("Fill-in", "low value"), ("Avoid", "low effort"),
        ], xAxis: "Effort", yAxis: "Value")
        let words = try text(slide)
        for word in ["Ship now", "Plan", "Fill-in", "Avoid", "Effort", "Value"] {
            #expect(words.contains(word))
        }
        // The y caption used to print straight over the top row of cards: every
        // card has to start below it, and the x caption below every card.
        let boxes = slide.shapes.all.map(\.frame).filter { $0.height.rawValue > 0 }
        let cards = boxes.filter { $0.height.rawValue >= EMU.inches(0.8).rawValue }
        #expect(cards.count >= 4)
        let cardTop = cards.map(\.y.rawValue).min() ?? 0
        let cardBottom = cards.map(\.maxY.rawValue).max() ?? 0
        let captions = boxes.filter { $0.height.rawValue < EMU.inches(0.5).rawValue }
        #expect(captions.contains { $0.maxY.rawValue <= cardTop }, "no caption above the cards")
        #expect(captions.contains { $0.y.rawValue >= cardBottom }, "no caption below the cards")
        #expect(try deck.validate().isEmpty)
    }
    // MARK: - Overprint

    /// Nothing a builder draws may sit on top of its own title.
    ///
    /// `comparisonSlide` reached one row above the content row to buy its cards
    /// headroom, which was safe while `placeHeader` left a spare row and
    /// stopped being safe when that arithmetic tightened — the row above
    /// content became the title's own, and a 40pt headline had its descenders
    /// covered by 0.29in of card. The compensation and the thing it compensated
    /// for lived in different functions, so nothing caught it. This is the
    /// invariant that would have.
    /// Every builder, every pair of shapes it draws: text may not be printed
    /// over other text.
    ///
    /// The title-only version of this caught `comparisonSlide`. This is the
    /// same idea without the special case — the complaint that keeps coming
    /// back is "overprint", and it does not care which shape was on top.
    ///
    /// Filled shapes a text box deliberately sits on — a card, a band, a
    /// coloured tile — are excluded by only comparing shapes that *carry text*.
    @Test func noBuilderPrintsTextOverText() throws {
        let title = "The demand side is already straining"
        for (name, make) in titledBuilders {
            let deck = try Presentation()
            let slide = try make(deck, title)
            let texts = slide.shapes.all.filter { !($0.textFrame?.text ?? "").isEmpty }
            for i in texts.indices {
                for j in texts.indices where j > i {
                    let a = texts[i].frame, b = texts[j].frame
                    let overlapX = Swift.min(a.maxX.rawValue, b.maxX.rawValue)
                        - Swift.max(a.x.rawValue, b.x.rawValue)
                    let overlapY = Swift.min(a.maxY.rawValue, b.maxY.rawValue)
                        - Swift.max(a.y.rawValue, b.y.rawValue)
                    guard overlapX > 0, overlapY > 0 else { continue }
                    let smaller = Swift.min(a.width.rawValue * a.height.rawValue,
                                            b.width.rawValue * b.height.rawValue)
                    let fraction = Double(overlapX * overlapY) / Double(Swift.max(1, smaller))
                    let one = (texts[i].textFrame?.text ?? "").prefix(20)
                    let two = (texts[j].textFrame?.text ?? "").prefix(20)
                    #expect(fraction < 0.05,
                            "\(name): \"\(one)\" and \"\(two)\" overlap by \(Int(fraction * 100))%")
                }
            }
        }
    }

    /// The builders that draw a title, shared by the overprint checks.
    private var titledBuilders: [(String, (Presentation, String) throws -> Slide)] { [
        ("bullet", { try $0.bulletSlide($1, ["one", "two", "three"]) }),
        ("bulletLead", { try $0.bulletSlide($1, ["one", "two"], kicker: "Section",
                                            lead: "A single sector with N >= 2 symmetric firms, "
                                                + "each owned by an equity holder.") }),
        ("twoColumn", { try $0.twoColumnSlide($1, left: ["l"], right: ["r"]) }),
        ("comparison", { try $0.comparisonSlide($1, leftHeader: "Q1 2026 GDP growth",
                                                left: ["a"], rightHeader: "Household finances",
                                                right: ["b"]) }),
        ("chart", { try $0.chartSlide($1, .barClustered,
                                      ChartData(categories: ["A", "B"], name: "s", values: [1, 2])) }),
        ("metrics", { try $0.metricsSlide($1, metrics: [("2,000", "papers sampled"),
                                                        ("292", "test cases curated")]) }),
        ("bands", { try $0.bandsSlide($1, bands: ["one", "two", "three"]) }),
        ("process", { try $0.processSlide($1, steps: ["Sample — pull 2,000 papers from recent "
                                                      + "NeurIPS proceedings",
                                                      "Filter — keep only papers with a diagram",
                                                      "Restrict — require landscape aspect ratio",
                                                      "Categorize — tag each figure by type",
                                                      "Curate — annotators verify quality"]) }),
        ("pyramid", { try $0.pyramidSlide($1, levels: ["base", "middle", "peak"]) }),
        ("table", { try $0.tableSlide($1, rows: [["A", "B"], ["1", "2"]]) }),
        ("timeline", { try $0.timelineSlide($1, milestones: [("Q1", "one"), ("Q2", "two")]) }),
        ("quadrant", { try $0.quadrantSlide($1, quadrants: [("a", "1"), ("b", "2"),
                                                            ("c", "3"), ("d", "4")]) }),
        ("callout", { try $0.calloutBandSlide($1, band: "a(NE) = min[(s - l/N) / k, 1]",
                                              bullets: ["The equilibrium rate is dominant",
                                                        "Every firm over-automates"]) }),
    ] }

    @Test func noBuilderPrintsOverItsOwnTitle() throws {
        let title = "The demand side is already straining"
        let builders: [(String, (Presentation) throws -> Slide)] = [
            ("bullet", { try $0.bulletSlide(title, ["one", "two", "three"]) }),
            ("twoColumn", { try $0.twoColumnSlide(title, left: ["l"], right: ["r"]) }),
            ("comparison", { try $0.comparisonSlide(title, leftHeader: "Q1 2026 GDP growth",
                                                    left: ["a"], rightHeader: "Household finances",
                                                    right: ["b"]) }),
            ("chart", { try $0.chartSlide(title, .barClustered,
                                          ChartData(categories: ["A", "B"], name: "s", values: [1, 2])) }),
            ("metrics", { try $0.metricsSlide(title, metrics: [("2,000", "papers"), ("292", "cases")]) }),
            ("bands", { try $0.bandsSlide(title, bands: ["one", "two", "three"]) }),
            ("process", { try $0.processSlide(title, steps: ["one", "two", "three"]) }),
            ("pyramid", { try $0.pyramidSlide(title, levels: ["base", "middle", "peak"]) }),
            ("table", { try $0.tableSlide(title, rows: [["A", "B"], ["1", "2"]]) }),
            ("callout", { try $0.calloutBandSlide(title, band: "x = y / z", bullets: ["one"]) }),
            ("timeline", { try $0.timelineSlide(title, milestones: [("Q1", "one"), ("Q2", "two")]) }),
            ("quadrant", { try $0.quadrantSlide(title, quadrants: [("a", "1"), ("b", "2"),
                                                                   ("c", "3"), ("d", "4")]) }),
        ]
        for (name, make) in builders {
            let deck = try Presentation()
            let slide = try make(deck)
            guard let titleShape = slide.shapes.all.first(where: {
                ($0.textFrame?.text ?? "").contains("demand side")
            }) else {
                Issue.record(Comment(rawValue: "\(name) drew no title")); continue
            }
            let band = titleShape.frame
            for other in slide.shapes.all where other.frame != band {
                let f = other.frame
                let overlapY = Swift.min(f.maxY.rawValue, band.maxY.rawValue)
                    - Swift.max(f.y.rawValue, band.y.rawValue)
                let overlapX = Swift.min(f.maxX.rawValue, band.maxX.rawValue)
                    - Swift.max(f.x.rawValue, band.x.rawValue)
                let inches = Double(Swift.max(0, overlapY)) / 914_400
                #expect(overlapY <= 0 || overlapX <= 0,
                        "\(name): a shape overlaps the title by \(inches)in vertically")
            }
        }
    }
    /// Text may not run past the box it was given.
    ///
    /// The overprint people actually see is usually this, not two frames
    /// intersecting: a caption in a narrow column wraps to five lines, runs
    /// out of the bottom of its own tile, and lands on whatever is beneath.
    /// The frames never touch, so a box-overlap check finds nothing.
    ///
    /// Estimated at 0.52em average advance and 1.25 line height — the same
    /// arithmetic the builders fit against — with a generous tolerance, so
    /// this fails on genuine overflow rather than on a rounding disagreement.
    @Test func textFitsInsideTheBoxItWasGiven() throws {
        let title = "The demand side is already straining"
        for (name, make) in titledBuilders {
            let deck = try Presentation()
            let slide = try make(deck, title)
            for shape in slide.shapes.all {
                guard let frame = shape.textFrame else { continue }
                let text = frame.text
                guard !text.isEmpty else { continue }
                let widthPt = Double(shape.frame.width.rawValue) / Double(EMU.perPoint)
                let heightPt = Double(shape.frame.height.rawValue) / Double(EMU.perPoint)
                guard widthPt > 1, heightPt > 1 else { continue }

                var needed = 0.0
                for paragraph in frame.paragraphs {
                    let size = paragraph.runs.compactMap(\.fontSize).max() ?? 18
                    let body = paragraph.runs.map(\.text).joined()
                    guard !body.isEmpty else { needed += size * 1.25; continue }
                    let perLine = Swift.max(1.0, widthPt / (0.52 * size))
                    let lines = (Double(body.count) / perLine).rounded(.up)
                    needed += lines * size * 1.25
                }
                // 1.6x: autofit shrinks text the estimate does not know about,
                // so only a clear overflow should fail.
                #expect(needed <= heightPt * 1.6,
                        "\(name): \"\(text.prefix(28))\" needs ~\(Int(needed))pt in a \(Int(heightPt))pt box")
            }
        }
    }

    // MARK: - Statement and callout

    @Test func statementSlideIsAClaimAloneOnTheSlide() throws {
        let deck = try Presentation()
        let slide = try deck.statementSlide(
            "The trap, in one sentence",
            detail: "Each firm captures the full cost saving but bears a fraction of the loss.")
        let words = try text(slide)
        #expect(words.contains("The trap, in one sentence"))
        #expect(words.contains("captures the full cost saving"))
        // An accent bar across the very top edge — full slide width, outside
        // the margin, which is what marks the slide before it is read.
        let bar = try #require(slide.shapes.all.first { $0.frame.width == deck.bounds.width })
        #expect(bar.frame.y == deck.bounds.minY)
        #expect(try deck.validate().isEmpty)
    }

    @Test func calloutBandPlatesItsLineAndKeepsBulletsBelow() throws {
        let deck = try Presentation()
        let slide = try deck.calloutBandSlide("Proposition 1", band: "a = min[(s - l/N) / k, 1]",
                                              bullets: ["dominant strategy", "over-automates"])
        let words = try text(slide)
        #expect(words.contains("min[(s - l/N)"))
        #expect(words.contains("dominant strategy"))
        // The band is plated on the deck's ink, so its text takes the
        // contrasting colour rather than the body ink it would vanish into.
        let banded = try #require(slide.shapes.all.first {
            ($0.textFrame?.text ?? "").contains("min[")
        })
        let bullets = try #require(slide.shapes.all.first {
            ($0.textFrame?.text ?? "").contains("dominant")
        })
        #expect(banded.frame.maxY.rawValue <= bullets.frame.y.rawValue,
                "the bullets are not below the band")
        #expect(try deck.validate().isEmpty)
    }
    /// A declared row height is a minimum, not a height: PowerPoint grows a row
    /// to fit its text. Six policy rows at 26pt grew past the frame and ran off
    /// the bottom of the slide — and the shape-overlap invariants missed it,
    /// because a table is a graphic frame rather than a `p:sp`.
    @Test func aTableFitsItsTypeToTheRowsItHas() throws {
        let deck = try Presentation()
        let slide = try deck.tableSlide("Six policy fixes were tested", rows: [
            ["Instrument", "Changes automation threshold?", "Fixes the externality?"],
            ["Upskilling / retraining", "Yes", "Partially"],
            ["Universal Basic Income", "No", "No"],
            ["Capital income tax", "No", "No"],
            ["Automation tax", "Yes", "Yes"],
            ["Sectoral bargaining", "Partially", "Partially"],
            ["Working-time reduction", "Yes", "No"],
        ])
        let frame = try #require(slide.part.dom().firstChild(named: "p:cSld")?
            .firstChild(named: "p:spTree")?.children(named: "p:graphicFrame").first)
        let box = try #require(frame.firstChild(named: "p:xfrm"))
        let top = box.firstChild(named: "a:off")?[attribute: "y"].flatMap(Int.init) ?? 0
        let height = box.firstChild(named: "a:ext")?[attribute: "cy"].flatMap(Int.init) ?? 0
        let tbl = try #require(frame.firstChild(named: "a:graphic")?
            .firstChild(named: "a:graphicData")?.firstChild(named: "a:tbl"))
        let widths = tbl.firstChild(named: "a:tblGrid")?.children(named: "a:gridCol")
            .compactMap { $0[attribute: "w"].flatMap(Int.init) } ?? []
        let size = Double(tbl.children(named: "a:tr")
            .flatMap { $0.children(named: "a:tc") }
            .compactMap { $0.firstChild(named: "a:txBody")?.children(named: "a:p").first?
                .firstChild(named: "a:r")?.firstChild(named: "a:rPr")?[attribute: "sz"]
                .flatMap(Int.init) }
            .max() ?? 1800) / 100

        // Every cell has to sit on one line at the size chosen, or the row it
        // is in grows and the table walks off the slide.
        for row in tbl.children(named: "a:tr") {
            for (column, cell) in row.children(named: "a:tc").enumerated() where column < widths.count {
                let text = cell.firstChild(named: "a:txBody").map {
                    $0.children(named: "a:p").flatMap { $0.children(named: "a:r") }
                        .compactMap { $0.firstChild(named: "a:t")?.textContent }.joined()
                } ?? ""
                guard !text.isEmpty else { continue }
                let widthPt = Double(widths[column]) / Double(EMU.perPoint)
                let perLine = Swift.max(1.0, widthPt / (0.52 * size))
                #expect(Double(text.count) <= perLine * 1.15,
                        "\"\(text)\" wraps in its column at \(size)pt — the row will grow")
            }
        }
        // And the frame itself stays on the slide.
        #expect(top + height <= deck.slideSize.height.rawValue)
        #expect(try deck.validate().isEmpty)
    }

    @Test func aTableDropsRowsPastItsCapacity() throws {
        let deck = try Presentation()
        let many = [["H1", "H2"]] + (1...20).map { ["row \($0)", "value \($0)"] }
        let slide = try deck.tableSlide("Long", rows: many)
        let tbl = try #require(slide.part.dom().firstChild(named: "p:cSld")?
            .firstChild(named: "p:spTree")?.children(named: "p:graphicFrame").first?
            .firstChild(named: "a:graphic")?.firstChild(named: "a:graphicData")?
            .firstChild(named: "a:tbl"))
        #expect(tbl.children(named: "a:tr").count == SlideCapacity.tableRows)
    }

    @Test func tableSlidePreservesFittedFontSizeAndContrastOnNumericColumns() throws {
        let deck = try Presentation()
        let denseRows: [[String]] = [
            ["Strategic Operating Workstream, Multi-Year Delivery Milestones & Regional Scope", "FY25 Actual", "FY26 Target"],
            ["Enterprise Core Cloud Migration and Stateful Workload Replatforming across North America and EMEA", "$14,250,000", "$19,800,000"],
            ["Automated Compliance Controls, Continuous Audit Logging & Real-Time Fraud Prevention Platform", "$8,400,000", "$12,150,000"],
            ["Self-Serve Partner Onboarding, Contract Lifecycle Automation and Global Marketplace Settlement", "$5,120,000", "$9,600,000"],
            ["Regional Edge Caching, Zero-Downtime Failover Mesh and Multi-Region Disaster Recovery", "$6,750,000", "$7,900,000"],
            ["Unified Customer Telemetry Pipeline, Cohort Attribution and Predictive Retention Scoring", "$3,980,000", "$6,450,000"],
            ["Legacy Data Warehouse Decommissioning, Regulatory Archive Verification & Cold Storage Tiering", "($1,850,000)", "($4,200,000)"],
        ]
        let slide = try deck.tableSlide("Capital Allocation by Workstream", rows: denseRows)
        let tables = slide.shapes.all.compactMap { ($0 as? TableFrame)?.table }
        let table = try #require(tables.first)
        #expect(table.rowCount == 7)
        #expect(table.columnCount == 3)

        let textHeaderRun = try #require(try table.cell(0, 0).textFrame.paragraphs.first?.runs.first)
        let numHeaderRun1 = try #require(try table.cell(0, 1).textFrame.paragraphs.first?.runs.first)
        let numHeaderRun2 = try #require(try table.cell(0, 2).textFrame.paragraphs.first?.runs.first)
        let fittedHeaderSize = try #require(textHeaderRun.fontSize)

        #expect(fittedHeaderSize < deck.style.type(.body).sizePt)
        #expect(numHeaderRun1.fontSize == fittedHeaderSize)
        #expect(numHeaderRun2.fontSize == fittedHeaderSize)
        #expect(numHeaderRun1.color == textHeaderRun.color)
        #expect(try table.cell(0, 1).textFrame.paragraphs.first?.alignment == .right)
        #expect(try table.cell(0, 2).textFrame.paragraphs.first?.alignment == .right)

        for row in 1..<table.rowCount {
            let textRun = try #require(try table.cell(row, 0).textFrame.paragraphs.first?.runs.first)
            let numRun1 = try #require(try table.cell(row, 1).textFrame.paragraphs.first?.runs.first)
            let numRun2 = try #require(try table.cell(row, 2).textFrame.paragraphs.first?.runs.first)
            let fittedBodySize = try #require(textRun.fontSize)
            #expect(fittedBodySize < deck.style.type(.body).sizePt)
            #expect(numRun1.fontSize == fittedBodySize)
            #expect(numRun2.fontSize == fittedBodySize)
            #expect(numRun1.color == textRun.color)
            #expect(numRun2.color == textRun.color)
            #expect(try table.cell(row, 1).textFrame.paragraphs.first?.alignment == .right)
            #expect(try table.cell(row, 2).textFrame.paragraphs.first?.alignment == .right)
        }

        // Small tables that already fit at full body size remain unshrunk.
        let smallDeck = try Presentation()
        let smallSlide = try smallDeck.tableSlide("Compact", rows: [["Metric", "Value"], ["NPS", "64"]])
        let smallTables = smallSlide.shapes.all.compactMap { ($0 as? TableFrame)?.table }
        let smallTable = try #require(smallTables.first)
        let expectedFullSize = smallDeck.style.type(.body).sizePt
        #expect(try smallTable.cell(1, 0).textFrame.paragraphs.first?.runs.first?.fontSize == expectedFullSize)
        #expect(try smallTable.cell(1, 1).textFrame.paragraphs.first?.runs.first?.fontSize == expectedFullSize)
        #expect(try smallTable.cell(0, 1).textFrame.paragraphs.first?.runs.first?.fontSize == smallTable.cell(0, 0).textFrame.paragraphs.first?.runs.first?.fontSize)

        func styleWithXS(_ xs: EMU) -> DeckStyle {
            var copy = smallDeck.style
            copy.spacing = TokenScale([
                "xs": xs,
                "sm": copy.spacing.sm,
                "md": copy.spacing.md,
                "lg": copy.spacing.lg,
                "xl": copy.spacing.xl,
                "xxl": copy.spacing.xxl,
            ])
            return copy
        }
        func fontSize(on slide: Slide, row: Int, col: Int) throws -> Double {
            let tables = slide.shapes.all.compactMap { ($0 as? TableFrame)?.table }
            let tbl = try #require(tables.first)
            let size = try tbl.cell(row, col).textFrame.paragraphs.first?.runs.first?.fontSize
            return try #require(size)
        }

        // Vertical padding boundary: identical 7-row short table fits at 20pt when xs = .zero
        // and steps down when vertical cell padding (2 * 18pt) reduces rowBudgetPt.
        let shortSevenRows = [["Item", "Count"]] + (1...6).map { ["Row \($0)", "\($0)"] }
        let zeroPadStyle = styleWithXS(.zero)
        let tallPadStyle = styleWithXS(.points(18))

        let zeroVertSlide = try smallDeck.tableSlide("Vertical Zero", rows: shortSevenRows, style: zeroPadStyle)
        let tallVertSlide = try smallDeck.tableSlide("Vertical Tall", rows: shortSevenRows, style: tallPadStyle)
        let zeroVertSize = try fontSize(on: zeroVertSlide, row: 1, col: 1)
        let tallVertSize = try fontSize(on: tallVertSlide, row: 1, col: 1)
        #expect(zeroVertSize == expectedFullSize)
        #expect(tallVertSize < zeroVertSize)

        // Horizontal padding boundary: at xs = 8pt, 1 line at 20pt still fits vertically (short control stays 20pt),
        // while a 79-char cell wraps from 1 line (at xs = .zero) to 2 lines once 2 * 8pt is deducted from column width.
        let horizPadStyle = styleWithXS(.points(8))
        let horizControlSlide = try smallDeck.tableSlide("Horizontal Control", rows: shortSevenRows, style: horizPadStyle)
        let horizControlSize = try fontSize(on: horizControlSlide, row: 1, col: 1)
        #expect(horizControlSize == expectedFullSize)

        let borderlineLine = String(repeating: "x", count: 79)
        let horizRows = [["Summary"]] + (1...6).map { _ in [borderlineLine] }
        let zeroHorizSlide = try smallDeck.tableSlide("Horizontal Zero", rows: horizRows, style: zeroPadStyle)
        let paddedHorizSlide = try smallDeck.tableSlide("Horizontal Padded", rows: horizRows, style: horizPadStyle)
        let zeroHorizSize = try fontSize(on: zeroHorizSlide, row: 1, col: 0)
        let paddedHorizSize = try fontSize(on: paddedHorizSlide, row: 1, col: 0)
        #expect(zeroHorizSize == expectedFullSize)
        #expect(paddedHorizSize < zeroHorizSize)
    }
}
