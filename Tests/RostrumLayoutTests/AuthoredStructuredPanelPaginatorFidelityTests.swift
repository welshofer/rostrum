import Foundation
import Testing
@testable import Rostrum
@testable import RostrumLayout

@Suite("Authored, Structured, Panel, and MeasuredPaginator fidelity and perf")
struct AuthoredStructuredPanelPaginatorFidelityTests {
    private func fixture() throws -> Presentation {
        let deck = try Presentation()
        deck.theme.minorFont = "DejaVu Sans"
        deck.theme.majorFont = "DejaVu Sans"
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("RostrumTests/Fixtures/NativeGlyphPlacement/eligibility/fonts")
        for face in ["DejaVuSans", "DejaVuSans-Bold", "DejaVuSans-Oblique"] {
            try deck.fonts.register(contentsOf: directory.appendingPathComponent(face + ".ttf"))
        }
        return deck
    }

    @Test func authoredLayoutEnginePassesItalicToHostMeasurer() throws {
        let deck = try fixture()
        let slide = try deck.slides[0]
        let box = try slide.shapes.addTextBox(Rect(x: .inches(1), y: .inches(1), width: .inches(6), height: .inches(2)))
        let tf = try #require(box.textFrame)
        tf.clear()
        let p = tf.addParagraph()
        let r = p.addRun("Italicized body text")
        r.fontName = "DejaVu Sans"
        r.fontSize = 20
        r.italic = true

        var requests: [TextMeasureRequest] = []
        let engine = AuthoredLayoutEngine(presentation: deck) { req in
            requests.append(req)
            return 24.0
        }
        _ = try engine.fitText(in: slide)
        #expect(!requests.isEmpty)
        #expect(requests.allSatisfy { $0.italic })
    }

    @Test func authoredLayoutEngineExcludesBulletMarkerFromReadabilityFloor() throws {
        let deck = try fixture()
        let slide = try deck.slides[0]
        // Create a tight box holding 22pt bulleted paragraphs that fit once shrunk to ~18pt,
        // with a tiny 50% bullet marker (11pt < 17pt). Pre-fix used the 11pt bullet as `minimum`,
        // clamping `minimumRatio = 1.0` and failing to fit.
        let box = try slide.shapes.addTextBox(Rect(x: .inches(1), y: .inches(1), width: .inches(4.5), height: .inches(1.95)))
        let tf = try #require(box.textFrame)
        tf.clear()
        for idx in 1...3 {
            let p = tf.addParagraph()
            p.setBullet()
            let pPr = p.p.getOrAddChild("a:pPr", beforeAnyOf: ["a:r", "a:endParaRPr", "a:extLst"])
            pPr.insertChild(XML.Element("a:buSzPct", attributes: [("val", "50000")]), beforeAnyOf: ["a:buChar", "a:buAutoNum", "a:buBlip", "a:tabLst", "a:defRPr", "a:extLst"])
            let r = p.addRun("Bullet item \(idx) with enough prose to wrap cleanly when shrunk")
            r.fontName = "DejaVu Sans"
            r.fontSize = 22
        }

        let report = try AuthoredLayoutEngine(presentation: deck).fitText(in: slide)
        #expect(report.fitted.count == 1)
        let norm = try #require(box.element.firstChild(named: "p:txBody")?.firstChild(named: "a:bodyPr")?.firstChild(named: "a:normAutofit"))
        let scale = try #require(norm[attribute: "fontScale"].flatMap(Int.init))
        #expect(scale < 100_000 && scale >= 77_000)
    }

    @Test func authoredLayoutEngineLazyBucketCacheHandlesRepeatedAndUniqueShapes() throws {
        let deck = try fixture()
        let slide = try deck.slides[0]
        for x in [1.0, 5.5] {
            let box = try slide.shapes.addTextBox(Rect(x: .inches(x), y: .inches(1), width: .inches(3.5), height: .inches(1.95)))
            let tf = try #require(box.textFrame)
            tf.clear()
            for idx in 1...3 {
                let p = tf.addParagraph()
                let r = p.addRun("Repeated card line \(idx) that needs slight shrink")
                r.fontName = "DejaVu Sans"
                r.fontSize = 20
            }
        }
        let report = try AuthoredLayoutEngine(presentation: deck).fitText(in: slide)
        #expect(report.fitted.count == 2)
        let scales = slide.shapes.all.compactMap {
            $0.element.firstChild(named: "p:txBody")?.firstChild(named: "a:bodyPr")?.firstChild(named: "a:normAutofit")?[attribute: "fontScale"]
        }
        #expect(scales.count == 2 && scales[0] == scales[1])
        #expect(try deck.validate().isEmpty)
    }

    @Test func authoredLayoutEngineHandlesNegativeTrackingAndMalformedStoredScale() throws {
        // 1. Negative tracking (`spc="-150"`): at 18.3pt, 95000 (17.385 -> 17pt) and
        //    minimumScale 92897 (17.00015 -> 17pt) quantize to the same 17pt face, while
        //    continuous negative tracking becomes less negative at 92897 (strictly wider!).
        //    Set width strictly between w(95000) and w(92897) so 100000 and 92897 wrap to
        //    2 lines and overflow height while 95000 fits on 1 line.
        let deck1 = try fixture()
        let slide1 = try deck1.slides[0]
        let probeBox = try slide1.shapes.addTextBox(Rect(x: .inches(1), y: .inches(1), width: .inches(10), height: .inches(2)))
        let probeTF = try #require(probeBox.textFrame)
        probeTF.clear()
        let probeP = probeTF.addParagraph()
        let probeR = probeP.addRun("Negative tracking widens at minimum scale cleanly")
        probeR.fontName = "DejaVu Sans"
        probeR.fontSize = 18.3
        probeR.r.getOrAddChild("a:rPr")[attribute: "spc"] = "-150"
        let txBody = try #require(probeBox.element.firstChild(named: "p:txBody"))
        let layout95 = RichTextLayout(textBody: txBody, width: 720, height: 144, fonts: deck1.fonts, theme: deck1.theme, fontScale: 95.0)
        let layoutMin = RichTextLayout(textBody: txBody, width: 720, height: 144, fonts: deck1.fonts, theme: deck1.theme, fontScale: 92.897)
        let w95 = try #require(layout95.lines.first?.visibleWidth)
        let wMin = try #require(layoutMin.lines.first?.visibleWidth)
        #expect(wMin > w95 + 0.2, "Expected smaller scale to be wider under negative tracking")
        let targetWidth = (w95 + wMin) / 2.0 + 14.4
        let targetHeight = layout95.contentHeight + 7.2 + 2.0
        probeBox.frame = Rect(x: .inches(1), y: .inches(1), width: .points(targetWidth), height: .points(targetHeight))

        let report1 = try AuthoredLayoutEngine(presentation: deck1).fitText(in: slide1)
        #expect(report1.fitted.count == 1)
        let norm1 = try #require(probeBox.element.firstChild(named: "p:txBody")?.firstChild(named: "a:bodyPr")?.firstChild(named: "a:normAutofit"))
        #expect(norm1[attribute: "fontScale"] == "95000")

        // 2. Fractional stored fontScale ("80000.5"): original ran at 80.0005% while Int parsing
        //    yields currentScale == 100_000. Skipping scales[0] would fail to test 100_000 when
        //    minimumScale == 100_000 (e.g. a 16pt caption that fits at 100_000 under a host measurer).
        let deck2 = try fixture()
        let slide2 = try deck2.slides[0]
        let capBox = try slide2.shapes.addTextBox(Rect(x: .inches(1), y: .inches(1), width: .inches(4.0), height: .inches(1.0)))
        let tf2 = try #require(capBox.textFrame)
        tf2.clear()
        let p2 = tf2.addParagraph()
        let r2 = p2.addRun("Caption text")
        r2.fontName = "DejaVu Sans"
        r2.fontSize = 16
        let bodyPr2 = capBox.element.firstChild(named: "p:txBody")!.getOrAddChild("a:bodyPr", beforeAnyOf: ["a:lstStyle", "a:p"])
        bodyPr2.appendElement(XML.Element("a:normAutofit", attributes: [("fontScale", "80000.5")]))
        var seenFullScale = false
        let engine2 = AuthoredLayoutEngine(presentation: deck2) { req in
            if abs(req.size - 16.0) < 0.01 {
                seenFullScale = true
                return 20.0
            }
            return 200.0
        }
        let report2 = try engine2.fitText(in: slide2)
        #expect(report2.fitted.count == 1)
        #expect(seenFullScale)

        // 3. Mixed-size paragraph (20pt prefix + 60pt "BIG1 BIG2"): fits at 97500 (20pt on line 1,
        //    both 59pt tokens together on line 2), overflows at minimumScale 85000 (pulls BIG1 onto
        //    line 1 so both lines take 51pt line height). Linear fallback must accept 97500.
        let deck3 = try fixture()
        let slide3 = try deck3.slides[0]
        let mixedBox = try slide3.shapes.addTextBox(Rect(x: .inches(1), y: .inches(1), width: .points(319.4), height: .points(112.2)))
        let tf3 = try #require(mixedBox.textFrame)
        tf3.clear()
        let p3 = tf3.addParagraph()
        let r3a = p3.addRun("Prefix text filling ")
        r3a.fontName = "DejaVu Sans"
        r3a.fontSize = 20
        let r3b = p3.addRun("BIG1 BIG2")
        r3b.fontName = "DejaVu Sans"
        r3b.fontSize = 60
        let tx3 = try #require(mixedBox.element.firstChild(named: "p:txBody"))
        let probe975 = RichTextLayout(textBody: tx3, width: 319.4, height: 112.2, fonts: deck3.fonts, theme: deck3.theme, fontScale: 97.5)
        let probe850 = RichTextLayout(textBody: tx3, width: 319.4, height: 112.2, fonts: deck3.fonts, theme: deck3.theme, fontScale: 85.0)
        // Confirm the geometry produces the exact non-monotonic inversion (97500 fits, 85000 overflows).
        #expect(probe975.fits)
        #expect(!probe850.fits)
        let report3 = try AuthoredLayoutEngine(presentation: deck3).fitText(in: slide3)
        #expect(report3.fitted.count == 1)
        let norm3 = try #require(mixedBox.element.firstChild(named: "p:txBody")?.firstChild(named: "a:bodyPr")?.firstChild(named: "a:normAutofit"))
        #expect(norm3[attribute: "fontScale"] == "97500")
    }

    @Test func structuredLayoutClampsHeadingShrinkAtScaledFloor() throws {
        let deck = try fixture()
        // 720pt height => objectScale = 720 / 540 = 4/3 => floor = 20 * 4/3 = 26.6667pt, start = 24 * 4/3 = 32pt.
        // Stepping by -1 without clamping undershoots from 27pt to 26pt (< 26.6667pt).
        deck.slideSize = (width: .points(1280), height: .points(720))
        let engine = TemplateLayoutEngine(presentation: deck)
        let slide = try deck.slides[0]
        let region = Rect(x: .points(60), y: .points(120), width: .points(1160), height: .points(130))
        // Heading that wraps at 32pt..27pt and fits at 26.67pt inside the tight cell.
        let items = [
            StructuredItem("Strategic Architecture Overview Plan"),
            StructuredItem("Execution Delivery Roadmap"),
            StructuredItem("Operational Readiness Review"),
        ]
        _ = try StructuredLayout.compose(kind: .process, items: items, in: region, on: slide, style: deck.style, engine: engine)
        let floor = 20.0 * engine.objectScale
        let headingSizes = slide.shapes.all.compactMap { shape -> Double? in
            guard let text = shape.textFrame?.text, items.contains(where: { $0.heading == text }) else { return nil }
            return shape.textFrame?.paragraphs.first?.runs.first?.fontSize
        }
        #expect(headingSizes.count == 3)
        for sz in headingSizes {
            #expect(sz >= floor - 0.02, "Heading size \(sz)pt undershot scaled floor \(floor)pt")
        }
    }

    @Test func panelLayoutGuardsHugeScaleChecksDetailWidthAndCentersDetailLessNumberedSteps() throws {
        let deck = try fixture()
        let engine = TemplateLayoutEngine(presentation: deck)
        let slide = try deck.slides[0]

        // Huge scale must throw cleanly instead of trapping in EMU.points.
        #expect(throws: LayoutError.self) {
            _ = try PanelLayout.frames(kind: .cards, count: 2, in: deck.bounds, scale: 1e15)
        }

        // Narrow side-by-side numberedSteps where inner text region is too cramped must throw LayoutError.
        let tinyRegion = Rect(x: .points(20), y: .points(20), width: .points(97), height: .points(200))
        #expect(throws: LayoutError.self) {
            try PanelLayout.validate(
                kind: .numberedSteps,
                items: [StructuredItem("A", detail: "Detail"), StructuredItem("B", detail: "Detail")],
                in: tinyRegion,
                style: deck.style,
                engine: engine
            )
        }

        // Detail-less numberedSteps headings must be vertically centered alongside their number badge.
        let region = Rect(x: .points(60), y: .points(120), width: .points(800), height: .points(300))
        _ = try PanelLayout.compose(
            kind: .numberedSteps,
            items: [StructuredItem("Step One"), StructuredItem("Step Two")],
            in: region,
            on: slide,
            style: deck.style,
            engine: engine
        )
        let badges = slide.shapes.all.filter { $0.textFrame?.text == "1" || $0.textFrame?.text == "2" }
        let headings = slide.shapes.all.filter { $0.textFrame?.text == "Step One" || $0.textFrame?.text == "Step Two" }
        #expect(badges.count == 2 && headings.count == 2)
        for (badge, heading) in zip(badges, headings) {
            let badgeMidY = badge.frame.y.points + badge.frame.height.points / 2.0
            let headingMidY = heading.frame.y.points + heading.frame.height.points / 2.0
            #expect(abs(badgeMidY - headingMidY) <= 1.0, "Expected detail-less heading midY \(headingMidY) near badge midY \(badgeMidY)")
        }
    }

    @Test func measuredPaginatorPageZeroGallopingAndZeroCopyTextProduceExactPartitions() throws {
        var probedSizes: [Int] = []
        let items = Array(0..<200)
        let pages = try MeasuredPaginator.pages(items) { prefix in
            probedSizes.append(prefix.count)
            return prefix.count <= 7
        }
        #expect(pages.flatMap { $0 } == items)
        #expect(pages.allSatisfy { $0.count <= 7 })
        #expect(pages.count == 29)
        // Page-0 galloping must start small (1, 2, 4, 8) instead of probing 100 on probe #2.
        #expect(probedSizes.count >= 2 && probedSizes[1] <= 4)

        // Zero-copy text() preserves exact substrings including repeated whitespace and empty strings.
        let sample = "Alpha   beta\tgamma delta epsilon zeta eta theta"
        let chunks = try MeasuredPaginator.text(sample) { $0.count <= 14 }
        #expect(chunks.joined() == sample)
        #expect(chunks.allSatisfy { $0.count <= 14 })
        #expect(try MeasuredPaginator.text("") { _ in true } == [""])
        #expect(try MeasuredPaginator.text("") { _ in false } == [])
    }
}
