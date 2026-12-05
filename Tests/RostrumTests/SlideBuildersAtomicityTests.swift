import Foundation
import Testing
@testable import Rostrum

@Suite("SlideBuilders comparisonSlide and chartSlide atomic preflight")
struct SlideBuildersAtomicityTests {

    @Test func comparisonSlideOverflowingHeadingFailsAtomicallyWithoutOrphanSlide() throws {
        let deck = try Presentation()
        let beforeSlides = deck.slides.count
        let beforeParts = deck.package.parts.count
        let beforeRels = deck.presentationPart.rels.items.count
        let hugeHeading = String(repeating: "Excessively Long Heading Text ", count: 35)

        #expect {
            _ = try deck.comparisonSlide("Compare", leftHeader: hugeHeading, left: ["One"], rightHeader: "Right", right: ["Two"])
        } throws: { error in
            guard case RostrumError.packageInvalid = error else { return false }
            return true
        }
        #expect(deck.slides.count == beforeSlides)
        #expect(deck.package.parts.count == beforeParts)
        #expect(deck.presentationPart.rels.items.count == beforeRels)

        #expect {
            _ = try deck.comparisonSlide("Compare", leftHeader: "Left", left: ["One"], rightHeader: hugeHeading, right: ["Two"])
        } throws: { error in
            guard case RostrumError.packageInvalid = error else { return false }
            return true
        }
        #expect(deck.slides.count == beforeSlides)
        #expect(deck.package.parts.count == beforeParts)
        #expect(deck.presentationPart.rels.items.count == beforeRels)

        let valid = try deck.comparisonSlide("Compare", leftHeader: "Left", left: ["One"], rightHeader: "Right", right: ["Two"])
        #expect(deck.slides.count == beforeSlides + 1)
        #expect(valid.shapes.all.count >= 4)
    }

    @Test func chartSlideInvalidDataOrAxesFailsAtomicallyWithoutOrphanSlide() throws {
        let deck = try Presentation()
        let beforeSlides = deck.slides.count
        let beforeParts = deck.package.parts.count
        let beforeRels = deck.presentationPart.rels.items.count

        // Non-finite values
        #expect(throws: RostrumError.self) {
            _ = try deck.chartSlide("Bad Data", .barClustered, ChartData(categories: ["A"], name: "S", values: [.nan]))
        }
        #expect(deck.slides.count == beforeSlides)
        #expect(deck.package.parts.count == beforeParts)
        #expect(deck.presentationPart.rels.items.count == beforeRels)

        // Non-finite axis option
        #expect(throws: RostrumError.self) {
            _ = try deck.chartSlide(
                "Bad Axis",
                .barClustered,
                ChartData(categories: ["A"], name: "S", values: [1]),
                options: ChartOptions(valueAxis: AxisOptions(min: .infinity))
            )
        }
        #expect(deck.slides.count == beforeSlides)
        #expect(deck.package.parts.count == beforeParts)
        #expect(deck.presentationPart.rels.items.count == beforeRels)

        // Non-finite axis upper bound
        #expect(throws: RostrumError.self) {
            _ = try deck.chartSlide(
                "Bad Axis Max",
                .barClustered,
                ChartData(categories: ["A"], name: "S", values: [1]),
                options: ChartOptions(valueAxis: AxisOptions(max: -.infinity))
            )
        }
        #expect(deck.slides.count == beforeSlides)
        #expect(deck.package.parts.count == beforeParts)
        #expect(deck.presentationPart.rels.items.count == beforeRels)

        // Non-finite caption sizePt defaulted into options.text must fail atomically.
        let badCaptionStyle = deck.style.with(.caption) { $0.sizePt = -.infinity }
        #expect(throws: RostrumError.self) {
            _ = try deck.chartSlide(
                "Bad Caption Style",
                .barClustered,
                ChartData(categories: ["A"], name: "S", values: [1]),
                style: badCaptionStyle
            )
        }
        #expect(deck.slides.count == beforeSlides)
        #expect(deck.package.parts.count == beforeParts)
        #expect(deck.presentationPart.rels.items.count == beforeRels)

        // Explicit non-finite ChartTextStyle sizePt must fail atomically.
        #expect(throws: RostrumError.self) {
            _ = try deck.chartSlide(
                "Bad Text Size",
                .barClustered,
                ChartData(categories: ["A"], name: "S", values: [1]),
                options: ChartOptions(text: ChartTextStyle(sizePt: .nan))
            )
        }
        #expect(deck.slides.count == beforeSlides)
        #expect(deck.package.parts.count == beforeParts)
        #expect(deck.presentationPart.rels.items.count == beforeRels)

        // Valid chartSlide succeeds cleanly
        let valid = try deck.chartSlide("Revenue", .barClustered, ChartData(categories: ["Q1"], name: "Rev", values: [42]))
        #expect(deck.slides.count == beforeSlides + 1)
        #expect(valid.charts.count == 1)
    }
}
