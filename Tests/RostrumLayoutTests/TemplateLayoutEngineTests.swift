import Foundation
import Testing
@testable import Rostrum
@testable import RostrumLayout

@Suite struct TemplateLayoutEngineTests {
    /// Three lines in a face wider than the guess. The two guessed lines, each
    /// measured by itself, wrapped again and counted as four.
    @Test func textInASubstituteFontIsMeasuredAsAWhole() throws {
        let engine = TemplateLayoutEngine(presentation: try Presentation(), measure: { request in
            request.text.split(separator: "\n").reduce(0) { height, line in
                height + (Double(line.count) * request.size * 0.6 / request.width).rounded(.up) * request.size * 1.2
            }
        })
        let text = String(repeating: "Renewals carried the year. ", count: 5)
        let style = TextStyle(font: "Not installed", sizePt: 20, weight: 400, trackingPt: 0, lineHeight: 1, color: .black)
        #expect(engine.measuredHeight(text, style: style, width: 600) <= 3 * engine.measuredHeight("One line", style: style, width: 600))
    }

    /// One line is enough for a face narrower and taller than the guess, but
    /// two are drawn in the preview, and they take 53 points.
    @Test func aHostCannotTakeAwayALineThatIsDrawn() throws {
        let engine = TemplateLayoutEngine(presentation: try Presentation(), measure: { request in
            (Double(request.text.count) * request.size * 0.3 / request.width).rounded(.up) * request.size * 1.5
        })
        let style = TextStyle(font: "Not installed", sizePt: 20, weight: 400, trackingPt: 0, lineHeight: 1, color: .black)
        #expect(engine.measuredHeight("Renewals carried the year once again", style: style, width: 250) >= 53)
    }

    @Test func prefersFullContentAreaOverFirstNarrowVariant() throws {
        let deck = try Presentation()
        let narrow = try #require(deck.layout(type: "obj"))
        let narrowBody = try #require(ShapeCollection(part: narrow.part, package: deck.package).all.first { $0.placeholder?.idx == 1 })
        narrowBody.frame = Rect(x: .points(40), y: .points(180), width: .points(250), height: .points(180))
        let second = try Presentation()
        _ = try second.bulletSlide("Seed", ["Text"])
        try deck.slides.importAll(from: second)
        let plan = try TemplateLayoutEngine(presentation: deck).plan(title: "Evidence", columns: [], preferredTypes: ["obj"], object: "chart")
        #expect(plan.objectFrame!.width.points > 250)
        #expect(plan.layout.part.uri != narrow.part.uri)
    }

    @Test func rejectsInvertedHeadlineHierarchyWhenChoosingCover() throws {
        let deck = try Presentation()
        let layout = try #require(deck.layout(type: "title"))
        let subtitle = try #require(ShapeCollection(part: layout.part, package: deck.package).all.first { $0.placeholder?.type == "subTitle" })
        let tx = try #require(subtitle.element.firstChild(named: "p:txBody"))
        tx.getOrAddChild("a:lstStyle", beforeAnyOf: ["a:p"]).getOrAddChild("a:lvl1pPr")
            .getOrAddChild("a:defRPr")[attribute: "sz"] = "8800"
        let alternative = try Presentation()
        _ = try alternative.bulletSlide("Seed", ["Body"])
        try deck.slides.importAll(from: alternative)
        let engine = TemplateLayoutEngine(presentation: deck, measure: { _ in 10 })
        let plan = try engine.plan(title: "Headline", columns: [[LayoutParagraph("Supporting line")]], preferredTypes: ["title", "obj"])
        #expect(plan.layout.part.uri != layout.part.uri)
    }

    @Test func sectionHeadingRespectsLargerInheritedBodySize() throws {
        let deck = try Presentation()
        let layout = try #require(deck.layout(type: "obj"))
        let body = try #require(ShapeCollection(part: layout.part, package: deck.package).all.first { $0.placeholder?.idx == 1 })
        let tx = try #require(body.element.firstChild(named: "p:txBody"))
        tx.getOrAddChild("a:lstStyle", beforeAnyOf: ["a:p"]).getOrAddChild("a:lvl1pPr")
            .getOrAddChild("a:defRPr")[attribute: "sz"] = "3200"
        let engine = TemplateLayoutEngine(presentation: deck, measure: { _ in 10 })
        let content = [[LayoutParagraph("Section", role: .heading), LayoutParagraph("Supporting point")]]
        let plan = try engine.plan(title: "Headline", columns: content, preferredTypes: ["obj"], layoutURI: layout.part.uri.value)
        let slide = try engine.compose(plan, title: "Headline", columns: content)
        let paragraphs = try #require(slide.placeholder(idx: 1)?.textFrame?.paragraphs)
        #expect((paragraphs[0].runs.first?.fontSize ?? 0) > 32)
        #expect(paragraphs[1].runs.first?.fontSize == nil)
    }

    @Test func choosesRealLayoutAndPreservesInheritance() throws {
        let source = try Presentation()
        source.documentKind = .template
        let deck = try Presentation.fromTemplate(data: source.serializedData())
        let engine = TemplateLayoutEngine(presentation: deck)
        let body = [[LayoutParagraph("A short point")]]
        let plan = try engine.plan(title: "A title", columns: body, preferredTypes: ["obj"])
        let slide = try engine.compose(plan, title: "A title", columns: body)
        #expect(slide.title?.explicitFrame == nil)
        #expect(slide.layout?.part.uri == plan.layout.part.uri)
        #expect(slide.placeholder(idx: plan.textSlots[0].index)?.textFrame?.text == "A short point")
        try deck.validateTemplateBindings()
        #expect(try Presentation(data: deck.serializedData()).documentKind == .presentation)
    }

    @Test func rejectsOverflowInsteadOfOverpaintingTemplate() throws {
        let deck = try Presentation()
        let engine = TemplateLayoutEngine(presentation: deck)
        #expect(throws: LayoutError.self) {
            _ = try engine.plan(title: "Short", columns: [[LayoutParagraph(String(repeating: "Too much text ", count: 2000))]], preferredTypes: ["obj"])
        }
        #expect(deck.slides.count == 1)
    }

    @Test func explicitMasterSelectionSurvivesSaveAndReopen() throws {
        let source = try Presentation()
        let second = try Presentation()
        second.theme.majorFont = "Georgia"
        second.theme.setAccent(1, Color("AA3300"))
        _ = try second.bulletSlide("Starter", ["Content"])
        try source.slides.importAll(from: second)
        source.documentKind = .template
        let deck = try Presentation.fromTemplate(data: source.serializedData())
        let master = try #require(deck.slideMasters.last)
        let engine = TemplateLayoutEngine(presentation: deck)
        let columns = [[LayoutParagraph("Content")]]
        let plan = try engine.plan(title: "Second master", columns: columns, preferredTypes: ["obj"], masterURI: master.part.uri.value)
        _ = try engine.compose(plan, title: "Second master", columns: columns)
        let reopened = try Presentation(data: deck.serializedData())
        #expect(try reopened.slides[0].master?.theme?.majorFont == "Georgia")
        #expect(try reopened.slides[0].master?.theme?.accent(1) == Color("AA3300"))
        #expect(reopened.slideMasters.count == 2)
        try reopened.validateTemplateBindings()
    }
    @Test func customCoverUsesBodyLevelsWithoutRewritingTheLayout() throws {
        let deck = try Presentation()
        let layout = try #require(deck.layout(type: "title"))
        let tree = try #require(layout.part.dom().firstChild(named: "p:cSld")?.firstChild(named: "p:spTree"))
        for shape in tree.children(named: "p:sp") {
            let ph = shape.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:nvPr")?.firstChild(named: "p:ph")
            if ph?[attribute: "type"] == "subTitle" { tree.removeChild(shape); continue }
            guard ph?[attribute: "type"] == "ctrTitle" else { continue }
            ph?[attribute: "type"] = "body"
            ph?[attribute: "idx"] = "16"
            let text = try #require(shape.firstChild(named: "p:txBody"))
            text.removeChildren(named: "a:lstStyle")
            let styles = XML.Element("a:lstStyle")
            text.appendElement(styles)
            for (level, size) in [(1, 6000), (2, 4000)] {
                let p = XML.Element("a:lvl\(level)pPr")
                styles.appendElement(p)
                p.appendElement(XML.Element("a:defRPr", attributes: [("sz", String(size))]))
            }
        }
        let before = try layout.part.dom().serialized()
        let engine = TemplateLayoutEngine(presentation: deck, measure: { _ in 10 })
        let content = [[LayoutParagraph("Subtitle")]]
        let plan = try engine.plan(title: "Title", columns: content, preferredTypes: ["title"])
        #expect(plan.combinesTitleAndBody)
        let slide = try engine.compose(plan, title: "Title", columns: content)
        let paragraphs = try #require(slide.placeholder(idx: 16)?.textFrame?.paragraphs)
        #expect(paragraphs.map { $0.runs.map(\.text).joined() } == ["Title", "Subtitle"])
        #expect(paragraphs.map(\.indentLevel) == [0, 1])
        #expect(slide.placeholder(idx: 16)?.explicitFrame == nil)
        #expect(try layout.part.dom().serialized() == before)
    }

    @Test func subtitleDoesNotStealTheBodyRegion() throws {
        let deck = try Presentation()
        let layout = try #require(deck.layout(type: "obj"))
        let tree = try #require(layout.part.dom().firstChild(named: "p:cSld")?.firstChild(named: "p:spTree"))
        let body = try #require(tree.children(named: "p:sp").first {
            $0.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:nvPr")?.firstChild(named: "p:ph")?[attribute: "idx"] == "1"
        })
        let subtitle = body.deepCopy()
        let ph = try #require(subtitle.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:nvPr")?.firstChild(named: "p:ph"))
        ph[attribute: "type"] = "subTitle"; ph[attribute: "idx"] = "13"
        tree.appendElement(subtitle)
        let engine = TemplateLayoutEngine(presentation: deck, measure: { _ in 10 })
        let plan = try engine.plan(title: "Title", columns: [[LayoutParagraph("Body")]], preferredTypes: ["obj"])
        #expect(plan.layout.part.uri == layout.part.uri)
        #expect(plan.textSlots.map(\.index) == [1])
    }

    private func flowFixture(autofit: Bool = false, clipped: Bool = false) throws -> (Presentation, SlideLayout) {
        let deck = try Presentation()
        let layout = try #require(deck.layout(type: "obj"))
        let shapes = ShapeCollection(part: layout.part, package: deck.package)
        let title = try #require(shapes.all.first { $0.placeholder?.type == "title" })
        title.frame = Rect(x: .points(40), y: .points(30), width: .points(300), height: .points(autofit ? 50 : 30))
        title.textFrame?.setMargins(left: .zero, top: .zero, right: .zero, bottom: .zero)
        let tx = try #require(title.element.firstChild(named: "p:txBody"))
        let body = try #require(tx.firstChild(named: "a:bodyPr"))
        for name in ["a:noAutofit", "a:normAutofit", "a:spAutoFit"] { body.removeChildren(named: name) }
        body.appendElement(XML.Element(autofit ? "a:normAutofit" : "a:noAutofit"))
        if clipped { body[attribute: "vertOverflow"] = "clip" }
        let list = tx.getOrAddChild("a:lstStyle", beforeAnyOf: ["a:p"])
        let defaults = list.getOrAddChild("a:lvl1pPr").getOrAddChild("a:defRPr")
        defaults[attribute: "sz"] = "2400"
        let content = try #require(shapes.all.first { $0.placeholder?.idx == 1 })
        content.frame = Rect(x: .points(40), y: .points(180), width: .points(640), height: .points(280))
        return (deck, layout)
    }

    @Test func wrappedTitleFlowsIntoSafeSpaceAndPreservesTemplate() throws {
        let (deck, layout) = try flowFixture()
        let before = try layout.part.dom().serialized()
        let engine = TemplateLayoutEngine(presentation: deck, measure: { $0.text == "Body" ? 20 : 72 })
        let title = "Human-caused warming is clear; future harm is not fixed"
        let columns = [[LayoutParagraph("Body")]]
        let plan = try engine.plan(title: title, columns: columns, preferredTypes: ["obj"])
        #expect(plan.layout.part.uri == layout.part.uri)
        let slide = try engine.compose(plan, title: title, columns: columns)
        let height = try #require(plan.textFits[0]).frame.height
        #expect(height >= .points(72) && height <= .points(150))
        #expect(slide.title?.frame.height == height)
        #expect(slide.title?.textFrame?.text == title)
        #expect(try layout.part.dom().serialized() == before)
        let reopened = try Presentation(data: deck.serializedData())
        let saved = try reopened.slides[reopened.slides.count - 1]
        #expect(saved.title?.frame.height == height)
        let savedTitle = try #require(saved.title)
        let body = try #require(savedTitle.element.firstChild(named: "p:txBody"))
        let geometry = RichTextLayout(textBody: body, width: savedTitle.frame.width.points, height: height.points,
            fonts: reopened.fonts, theme: saved.master?.theme,
            inheritedStyles: RichTextLayout.inheritedStyles(for: savedTitle.element, owner: saved.part, package: reopened.package))
        #expect(geometry.fits)
        #expect(saved.title?.textFrame?.paragraphs.first?.runs.first?.fontSize == nil)
        #expect(try reopened.validate().isEmpty)
    }

    @Test func nativeAutoFitShrinksWithoutFlatteningInheritedFonts() throws {
        let (deck, layout) = try flowFixture(autofit: true)
        let engine = TemplateLayoutEngine(presentation: deck, measure: { $0.text == "Body" ? 10 : $0.size * 2.5 })
        let columns = [[LayoutParagraph("Body")]]
        let plan = try engine.plan(title: "Wrapped title", columns: columns, preferredTypes: ["obj"], layoutURI: layout.part.uri.value)
        let fit = try #require(plan.textFits[0])
        #expect(fit.fontScale < 1 && fit.fontScale >= 0.75)
        let slide = try engine.compose(plan, title: "Wrapped title", columns: columns)
        #expect(slide.title?.explicitFrame == nil)
        let scale = slide.title?.element.firstChild(named: "p:txBody")?.firstChild(named: "a:bodyPr")?.firstChild(named: "a:normAutofit")?[attribute: "fontScale"]
        #expect(scale != nil)
        #expect(slide.title?.textFrame?.paragraphs.first?.runs.first?.fontSize == nil)
        #expect(plan.layout.part.uri == layout.part.uri)
        #expect(try Presentation(data: deck.serializedData()).validate().isEmpty)
    }

    @Test func narrowTitleCanUseFullWidthContentSpanWithoutEditingLayout() throws {
        let (deck, layout) = try flowFixture()
        let content = try #require(ShapeCollection(part: layout.part, package: deck.package).all.first { $0.placeholder?.idx == 1 })
        content.frame = Rect(x: .points(40), y: .points(70), width: .points(640), height: .points(280))
        let before = try layout.part.dom().serialized()
        let engine = TemplateLayoutEngine(presentation: deck, measure: {
            $0.text == "Body" ? 20 : ($0.width < 500 ? 72 : 24)
        })
        let columns = [[LayoutParagraph("Body")]]
        let plan = try engine.plan(title: "A long title", columns: columns, preferredTypes: ["obj"])
        #expect(plan.layout.part.uri == layout.part.uri)
        let slide = try engine.compose(plan, title: "A long title", columns: columns)
        #expect(slide.title?.frame.width == .points(640))
        #expect(slide.title!.frame.maxY < content.frame.y)
        #expect(try layout.part.dom().serialized() == before)
    }

    @Test func textFlowCannotCrossContentOrExplicitClipping() throws {
        let (deck, layout) = try flowFixture()
        let slot = try #require(layout.placeholders.first { $0.isTitle })
        let blocked = TemplateLayoutEngine(presentation: deck, measure: { _ in 200 })
        #expect(!blocked.fits([LayoutParagraph("Too tall")], in: try #require(slot.frame), layout: layout, slot: slot.index))
        let (clippedDeck, clippedLayout) = try flowFixture(clipped: true)
        let clipped = TemplateLayoutEngine(presentation: clippedDeck, measure: { _ in 72 })
        #expect(!clipped.fits([LayoutParagraph("Clipped")], in: try #require(slot.frame), layout: clippedLayout, slot: slot.index))
    }

    @Test func structuredLayoutRejectsInvalidScaleZeroRegionAndCrampedCells() throws {
        let cramped = Rect(x: .points(40), y: .points(100), width: .points(300), height: .points(50))
        for kind in [StructuredKind.bands, .pyramid, .cycle] {
            #expect(throws: LayoutError.self) {
                _ = try StructuredLayout.frames(kind: kind, count: 6, in: cramped, scale: 1)
            }
        }

        let normal = Rect(x: .points(40), y: .points(100), width: .points(640), height: .points(360))
        for badScale in [Double.nan, .infinity, -.infinity, 0.0, -1.0] {
            for kind in [StructuredKind.bands, .pyramid, .cycle, .process] {
                #expect(throws: LayoutError.self) {
                    _ = try StructuredLayout.frames(kind: kind, count: 3, in: normal, scale: badScale)
                }
            }
        }

        let zeroRegion = Rect(x: .points(40), y: .points(100), width: .zero, height: .points(360))
        #expect(throws: LayoutError.self) {
            _ = try StructuredLayout.frames(kind: .bands, count: 3, in: zeroRegion, scale: 1)
        }

        // Standard slide regions continue returning positive, readable frames.
        for kind in [StructuredKind.bands, .pyramid, .cycle, .quadrant, .process, .timeline] {
            let frames = try StructuredLayout.frames(kind: kind, count: 4, in: normal, scale: 1)
            #expect(frames.count == 4)
            #expect(frames.allSatisfy { $0.width > .zero && $0.height > .zero })
        }
    }

}

@Suite struct CompositionSelectionTests {
    @Test func measurementCacheIsBoundedToAnEngineAndDoesNotChangeChoice() throws {
        let deck = try Presentation()
        var calls = 0
        let engine = TemplateLayoutEngine(presentation: deck, measure: { _ in calls += 1; return 20 })
        let columns = [[LayoutParagraph("An evidence statement")]]
        let first = try engine.plan(title: "A title", columns: columns, preferredTypes: ["obj"])
        let initial = calls
        let second = try engine.plan(title: "A title", columns: columns, preferredTypes: ["obj"])
        #expect(first.layout.part.uri == second.layout.part.uri)
        #expect(calls == initial)
        #expect(engine.measurementCacheHits > 0)
        #expect(!second.score.reasons.isEmpty)
    }
    @Test func structuredFramesAreBoundedAndKeepAllItems() throws {
        let region = Rect(x: .points(40), y: .points(100), width: .points(640), height: .points(300))
        for kind in [StructuredKind.metrics, .timeline, .quadrant, .pyramid, .cycle, .bands] {
            let frames = try StructuredLayout.frames(kind: kind, count: 4, in: region)
            #expect(frames.count == 4)
            #expect(frames.allSatisfy { $0.x >= region.x && $0.y >= region.y && $0.maxX <= region.maxX && $0.maxY <= region.maxY })
        }
    }

    @Test func structuredLayoutFramesStayWithinEMUBoundsAndCycleComposeMatchesValidate() throws {
        // 1. Prime/odd EMU dimensions must never overflow region.maxX or region.maxY by +1 EMU.
        let trickyRegions = [
            Rect(x: EMU(508_001), y: EMU(1_270_001), width: EMU(9_144_002), height: EMU(5_334_002)),
            Rect(x: EMU(127_003), y: EMU(254_003), width: EMU(6_858_001), height: EMU(4_572_001)),
        ]
        for region in trickyRegions {
            for kind in [StructuredKind.metrics, .process, .cycle, .pyramid, .timeline, .quadrant, .bands] {
                for count in [1, 3, 4, 5, 6, 7, 9] {
                    for scale in [0.75, 1.0] {
                        guard let frames = try? StructuredLayout.frames(kind: kind, count: count, in: region, scale: scale) else {
                            continue
                        }
                        #expect(frames.count == count)
                        for frame in frames {
                            #expect(frame.x >= region.x && frame.y >= region.y,
                                    "underflow for \(kind) count=\(count) scale=\(scale): \(frame) outside \(region)")
                            #expect(frame.maxX <= region.maxX && frame.maxY <= region.maxY,
                                    "overflow for \(kind) count=\(count) scale=\(scale): \(frame.maxX.rawValue) > \(region.maxX.rawValue) or \(frame.maxY.rawValue) > \(region.maxY.rawValue)")
                        }
                    }
                }
            }
        }

        // 2. Extreme valid Int.max dimensions and Int.min height must never trap with arithmetic overflow/underflow.
        let extremeMaxRegion = Rect(x: .zero, y: .zero, width: EMU(Int.max), height: EMU(Int.max))
        for kind in [StructuredKind.metrics, .process, .cycle, .pyramid, .timeline, .quadrant, .bands] {
            for count in [1, 2, 4] {
                let frames = try StructuredLayout.frames(kind: kind, count: count, in: extremeMaxRegion, scale: 1)
                #expect(frames.count == count)
                for frame in frames {
                    #expect(frame.x >= extremeMaxRegion.x && frame.y >= extremeMaxRegion.y)
                    #expect(frame.maxX <= extremeMaxRegion.maxX && frame.maxY <= extremeMaxRegion.maxY)
                }
            }
        }
        #expect(throws: LayoutError.self) {
            _ = try StructuredLayout.frames(kind: .cycle, count: 4, in: trickyRegions[0], scale: .greatestFiniteMagnitude)
        }

        // 3. A tight .cycle that passes validate() MUST succeed in compose() and stay within region.
        let deck = try Presentation()
        let slide = try deck.slides[0]
        let engine = TemplateLayoutEngine(presentation: deck, measure: { _ in 20 })
        let items = [
            StructuredItem("Discover"),
            StructuredItem("Design"),
            StructuredItem("Build"),
            StructuredItem("Measure"),
        ]
        // Int.min height in preflight/compose must throw cleanly without underflow or mutating the slide.
        let underflowRegion = Rect(x: .zero, y: .zero, width: .points(640), height: EMU(Int.min))
        let shapesBeforeThrow = slide.shapes.all.count
        #expect(throws: LayoutError.self) {
            try StructuredLayout.validate(kind: .cycle, items: items, in: underflowRegion, style: deck.style, engine: engine)
        }
        #expect(throws: LayoutError.self) {
            try StructuredLayout.compose(kind: .cycle, items: items, in: underflowRegion, on: slide, style: deck.style, engine: engine)
        }
        #expect(slide.shapes.all.count == shapesBeforeThrow)

        // Height 160pt -> available 132pt -> 2 rows of 58pt (>= 48pt minimum, 20pt heading fits in 34pt).
        // Pre-fix compose() expands rowHeight to 64pt -> 144pt + 28pt loopSpace = 172pt > 160pt and throws.
        let tightCycleRegion = Rect(x: .points(40), y: .points(100), width: .points(640), height: .points(160))
        try StructuredLayout.validate(kind: .cycle, items: items, in: tightCycleRegion, style: deck.style, engine: engine)
        let boundary = try StructuredLayout.compose(
            kind: .cycle, items: items, in: tightCycleRegion, on: slide, style: deck.style, engine: engine
        )
        #expect(boundary.explicitFrame == tightCycleRegion)
        for shape in slide.shapes.all {
            if let frame = shape.explicitFrame {
                #expect(frame.x >= tightCycleRegion.x && frame.y >= tightCycleRegion.y)
                #expect(frame.maxX <= tightCycleRegion.maxX && frame.maxY <= tightCycleRegion.maxY)
            }
        }

        // 4. Roomy .cycle (compact != availableRegion) vertically centers cleanly and keeps all shapes within region.
        let roomySlide = try deck.slides.add(clonedFrom: deck.layouts[0])
        let roomyRegion = Rect(x: .points(40), y: .points(80), width: .points(640), height: .points(360))
        try StructuredLayout.validate(kind: .cycle, items: items, in: roomyRegion, style: deck.style, engine: engine)
        _ = try StructuredLayout.compose(kind: .cycle, items: items, in: roomyRegion, on: roomySlide, style: deck.style, engine: engine)
        for shape in roomySlide.shapes.all {
            if let frame = shape.explicitFrame, frame.width > .zero, frame.height > .zero {
                #expect(frame.x >= roomyRegion.x && frame.y >= roomyRegion.y)
                #expect(frame.maxX <= roomyRegion.maxX && frame.maxY <= roomyRegion.maxY)
            }
        }
    }
}
