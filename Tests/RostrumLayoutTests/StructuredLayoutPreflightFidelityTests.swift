import Foundation
import Testing
import Rostrum
@testable import RostrumLayout

@Suite("Loop 70 StructuredLayout preflight guards and heading sizing")
struct StructuredLayoutPreflightFidelityTests {
    @Test func preflightRejectsNewlineCycleCaptionAndOverflowingDetailWithoutWastedMeasurements() throws {
        let deck = try Presentation()
        var measureCalls = 0
        let engine = TemplateLayoutEngine(presentation: deck) { req in
            measureCalls += 1
            // Simulate a tall detail block (> 120 pt) so detail alone overflows a compact cell.
            return req.text.contains("OVERFLOW_DETAIL") ? 400 : 20
        }
        let region = Rect(x: .inches(0.5), y: .inches(1.0), width: .inches(10.0), height: .inches(4.5))

        // 1. Cycle caption with embedded newline must be rejected BEFORE calling the measurer.
        measureCalls = 0
        #expect(throws: LayoutError.self) {
            try StructuredLayout.validate(
                kind: .cycle,
                items: [StructuredItem("A"), StructuredItem("B"), StructuredItem("C")],
                in: region,
                style: deck.style,
                engine: engine,
                cycleReturnLabel: "Line 1\nLine 2"
            )
        }
        #expect(measureCalls == 0, "Multiline cycle caption should fail before invoking text measurement")

        // 2. Metrics item whose detail alone exceeds cell height must fail without running the 20-step heading shrink loop.
        measureCalls = 0
        #expect(throws: LayoutError.self) {
            try StructuredLayout.validate(
                kind: .metrics,
                items: [
                    StructuredItem("99%", detail: "OVERFLOW_DETAIL"),
                    StructuredItem("42%", detail: "Short"),
                ],
                in: region,
                style: deck.style,
                engine: engine
            )
        }
        #expect(measureCalls <= 2, "Overflowing detail must abort before running the 20-step heading shrink loop (got \(measureCalls) calls)")
    }

    @Test func portableMetricsHeadingBinarySearchMatchesExactLinearStepDown() throws {
        func verifyParity(
            deck: Presentation,
            style: DeckStyle,
            region: Rect,
            items: [StructuredItem],
            label: String
        ) throws {
            let engine = TemplateLayoutEngine(presentation: deck)
            let slide = try deck.slides.add()
            _ = try StructuredLayout.compose(kind: .metrics, items: items, in: region, on: slide, style: style, engine: engine)

            let scale = engine.objectScale
            let cells = try StructuredLayout.frames(kind: .metrics, count: items.count, in: region, scale: scale)
            let insetEMU = EMU.points(24 * scale)
            let width = (cells[0].width - insetEMU).points
            let available = (cells[0].height - insetEMU).points
            var hs = style.type(.stat)
            var ds = style.type(.body)
            hs.sizePt = 40 * scale; hs.lineHeight = 1.05
            ds.sizePt = 18 * scale; ds.lineHeight = 1.1
            var hh = engine.measuredHeight(items[0].heading, style: hs, width: width)
            let dh = engine.measuredHeight(items[0].detail, style: ds, width: width) + 10 * scale
            let floorSize = 20 * scale
            while hh + dh > available && hs.sizePt > floorSize {
                hs.sizePt = max(floorSize, hs.sizePt - 1)
                hh = engine.measuredHeight(items[0].heading, style: hs, width: width)
            }
            let expectedSz = String(Int((hs.sizePt * 100).rounded()))

            let headingShape = try #require(slide.shapes.all.first { $0.textFrame?.text == items[0].heading })
            let actualSz = headingShape.element.firstChild(named: "p:txBody")?
                .firstChild(named: "a:p")?
                .firstChild(named: "a:r")?
                .firstChild(named: "a:rPr")?[attribute: "sz"]
            #expect(actualSz == expectedSz, "\(label): heading size \(actualSz ?? "nil") must match linear step-down \(expectedSz)")
            #expect(hs.sizePt < 40 * scale, "\(label): test fixture must actually trigger heading shrink")
        }

        let items = [
            StructuredItem("128,450 Active Enterprise Teams Worldwide", detail: "Sustained quarterly growth across all regions"),
            StructuredItem("99.98%", detail: "Global uptime"),
        ]
        let compactRegion = Rect(x: .inches(0.5), y: .inches(1.0), width: .inches(6.2), height: .inches(2.45))

        // 1. Default DeckStyle (.stat trackingPt = -2.0) — exercises binary search with positive space advances.
        let defaultDeck = try Presentation()
        #expect(defaultDeck.style.type(.stat).trackingPt < 0)
        try verifyParity(deck: defaultDeck, style: defaultDeck.style, region: compactRegion, items: items, label: "default-negative-tracking")

        // 2. Non-negative tracking (trackingPt = 0) with fractional objectScale (6.2 in height -> scale ~0.8267).
        let fractionalDeck = try Presentation()
        fractionalDeck.slideSize = (width: .inches(11.0), height: .inches(6.2))
        var zeroTrackingStyle = fractionalDeck.style
        zeroTrackingStyle.type = zeroTrackingStyle.type.overriding(.stat) { $0.trackingPt = 0 }
        let fractionalRegion = Rect(x: .inches(0.5), y: .inches(1.0), width: .inches(5.4), height: .inches(2.2))
        try verifyParity(deck: fractionalDeck, style: zeroTrackingStyle, region: fractionalRegion, items: items, label: "zero-tracking-fractional-scale")

        // 3. Extreme negative tracking (falls back cleanly to linear loop) and non-empty previewAdvance fallback.
        let fallbackDeck = try Presentation()
        var extremeTrackingStyle = fallbackDeck.style
        extremeTrackingStyle.type = extremeTrackingStyle.type.overriding(.stat) { $0.trackingPt = -5.5 }
        try verifyParity(deck: fallbackDeck, style: extremeTrackingStyle, region: compactRegion, items: items, label: "extreme-negative-tracking-fallback")

        let previewDeck = try Presentation()
        previewDeck.fonts.previewAdvance = { _, _, _, _, _ in nil }
        try verifyParity(deck: previewDeck, style: previewDeck.style, region: compactRegion, items: items, label: "preview-advance-fallback")
    }
}
