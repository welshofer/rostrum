import Foundation
import Testing
import Rostrum
@testable import RostrumLayout

@Suite struct PanelLayoutTests {
    @Test(arguments: PanelKind.allCases)
    func measuredEditablePanelsAndAtomicRefusal(_ kind: PanelKind) throws {
        let deck = try Presentation()
        let fonts = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("RostrumTests/Fixtures/NativeGlyphPlacement/eligibility/fonts")
        for name in ["DejaVuSans", "DejaVuSans-Bold"] {
            try deck.fonts.register(contentsOf: fonts.appendingPathComponent(name + ".ttf"))
        }
        var style = deck.style
        style.type = style.type.overriding(.heading) { $0.font = "DejaVu Sans" }
            .overriding(.body) { $0.font = "DejaVu Sans" }
        let slide = try deck.slides.add()
        let engine = TemplateLayoutEngine(presentation: deck)
        let region = Rect(x: .points(40), y: .points(100), width: .points(640), height: .points(360))
        let items = (1...3).map { StructuredItem("Heading \($0)", detail: "Exact supporting words \($0).") }
        let frames = try PanelLayout.frames(kind: kind, count: 3, in: region, scale: engine.objectScale)
        #expect(frames.count == 3)
        for frame in frames { #expect(frame.x >= region.x && frame.y >= region.y && frame.maxX <= region.maxX && frame.maxY <= region.maxY) }
        _ = try PanelLayout.compose(kind: kind, items: items, in: region, on: slide, style: style, engine: engine)
        for shape in slide.shapes.all {
            if shape.textFrame?.text.isEmpty == false, let body = shape.element.firstChild(named: "p:txBody"), let frame = slide.effectiveFrame(of: shape) {
                let layout = RichTextLayout(textBody: body, width: frame.width.points, height: frame.height.points,
                    fonts: deck.fonts, theme: deck.theme)
                #expect(layout.fits, "\(shape.textFrame?.text ?? "") must fit its saved frame")
            }
        }
        let data = try deck.serializedData()
        let saved = try Presentation(data: data)
        for item in items { #expect(saved.outline().markdown().contains(item.heading) && saved.outline().markdown().contains(item.detail)) }
        let before = try deck.serializedData()
        let tooLong = [StructuredItem("Too much", detail: String(repeating: "Original words ", count: 500))] + Array(items.dropFirst())
        #expect(throws: LayoutError.self) { try PanelLayout.compose(kind: kind, items: tooLong, in: region, on: slide, style: style, engine: engine) }
        #expect(try deck.serializedData() == before)
        #expect(throws: LayoutError.self) { try PanelLayout.frames(kind: kind, count: 1, in: region) }
    }

    @Test func oddEMURegionFramesStayWithinRegionBounds() throws {
        // Odd-EMU region at origin matching the exact acceptance boundary.
        let compactOdd = Rect(x: .zero, y: .zero, width: EMU(6_000_001), height: EMU(3_000_001))
        let compactCases: [(PanelKind, [Int])] = [
            (.cards, [2, 3, 4]),
            (.threeColumn, [3]),
            (.numberedSteps, [2, 3]),
        ]
        for (kind, counts) in compactCases {
            for count in counts {
                let frames = try PanelLayout.frames(kind: kind, count: count, in: compactOdd, scale: 1)
                #expect(frames.count == count)
                for frame in frames {
                    #expect(frame.width == frames[0].width && frame.height == frames[0].height)
                    #expect(frame.x >= compactOdd.x && frame.y >= compactOdd.y)
                    #expect(frame.maxX <= compactOdd.maxX)
                    #expect(frame.maxY <= compactOdd.maxY)
                }
            }
        }

        // Offset odd-EMU region across all kinds, counts, and scales (including genuinely fractional EMU gaps).
        let offsetOdd = Rect(x: EMU(123_457), y: EMU(76_543), width: EMU(6_000_001), height: EMU(4_000_001))
        for scale in [15.0 / 16.0, 0.8755, 1.0, 1.25] {
            let expectedGap = EMU.points(18 * scale)
            for kind in PanelKind.allCases {
                let columns = kind == .threeColumn ? 3 : (kind == .numberedSteps ? 1 : 2)
                let counts = kind == .threeColumn ? [3] : [2, 3, 4]
                for count in counts {
                    let frames = try PanelLayout.frames(kind: kind, count: count, in: offsetOdd, scale: scale)
                    #expect(frames.count == count)
                    for (index, frame) in frames.enumerated() {
                        #expect(frame.width == frames[0].width && frame.height == frames[0].height)
                        #expect(frame.width > .zero && frame.height > .zero)
                        #expect(frame.x >= offsetOdd.x && frame.y >= offsetOdd.y)
                        #expect(frame.maxX <= offsetOdd.maxX)
                        #expect(frame.maxY <= offsetOdd.maxY)
                        if index % columns > 0 {
                            #expect(frame.x - frames[index - 1].maxX == expectedGap)
                        }
                        if index >= columns {
                            #expect(frame.y - frames[index - columns].maxY == expectedGap)
                        }
                    }
                }
            }
        }

        // Single-column and single-row EMU(Int.max) dimensions must not overflow cellSize + gapEMU.
        let maxWide = Rect(x: .zero, y: .zero, width: EMU(Int.max), height: EMU(3_000_001))
        let maxSteps = try PanelLayout.frames(kind: .numberedSteps, count: 2, in: maxWide, scale: 1)
        #expect(maxSteps.count == 2)
        #expect(maxSteps.allSatisfy { $0.width == EMU(Int.max) && $0.maxX == maxWide.maxX && $0.maxY <= maxWide.maxY })

        let maxTall = Rect(x: .zero, y: .zero, width: EMU(6_000_001), height: EMU(Int.max))
        let maxThreeCol = try PanelLayout.frames(kind: .threeColumn, count: 3, in: maxTall, scale: 1)
        #expect(maxThreeCol.count == 3)
        #expect(maxThreeCol.allSatisfy { $0.height == EMU(Int.max) && $0.maxY == maxTall.maxY && $0.maxX <= maxTall.maxX })
        let maxTwoCards = try PanelLayout.frames(kind: .cards, count: 2, in: maxTall, scale: 1)
        #expect(maxTwoCards.count == 2)
        #expect(maxTwoCards.allSatisfy { $0.height == EMU(Int.max) && $0.maxY == maxTall.maxY && $0.maxX <= maxTall.maxX })

        // Evenly divisible region keeps exact uniform sizes, uniform 18pt gaps, and flush outer edges.
        let exact = Rect(x: .points(40), y: .points(100), width: .points(618), height: .points(318))
        let cards = try PanelLayout.frames(kind: .cards, count: 4, in: exact, scale: 1)
        #expect(cards[0] == Rect(x: .points(40), y: .points(100), width: .points(300), height: .points(150)))
        #expect(cards[1] == Rect(x: .points(358), y: .points(100), width: .points(300), height: .points(150)))
        #expect(cards[2] == Rect(x: .points(40), y: .points(268), width: .points(300), height: .points(150)))
        #expect(cards[3] == Rect(x: .points(358), y: .points(268), width: .points(300), height: .points(150)))
        #expect(cards[1].maxX == exact.maxX)
        #expect(cards[3].maxY == exact.maxY)
    }
}
