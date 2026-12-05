import Foundation
import Testing
@testable import Rostrum

@Suite("Sections single-pass iteration and namespace lookup performance")
struct SectionsIteratorPerfTests {

    @Test func sectionsIteratorPreservesOrderSubscriptValidationAndSectionlessBehavior() throws {
        let emptyDeck = try Presentation()
        #expect(emptyDeck.sections.count == 0)
        #expect(Array(emptyDeck.sections).isEmpty)
        #expect(throws: RostrumError.self) {
            _ = try emptyDeck.sections[0]
        }

        let deck = try Presentation()
        for _ in 1..<120 { _ = try deck.slides.add() }
        let boundaries = (0..<60).map { (name: "Section \($0)", startSlide: $0 * 2) }
        try deck.sections.set(boundaries)

        let iterated = Array(deck.sections)
        #expect(iterated.count == 60)
        #expect(deck.sections.count == 60)
        for i in 0..<60 {
            #expect(iterated[i].name == "Section \(i)")
            #expect(try deck.sections[i].name == "Section \(i)")
        }
        #expect(throws: RostrumError.self) {
            _ = try deck.sections[60]
        }
        #expect(throws: RostrumError.self) {
            _ = try deck.sections[-1]
        }
    }

    @Test func sectionsIteratorRunsInLinearTimeOnLargeSectionedDeck() throws {
        let deck = try Presentation()
        for _ in 1..<240 { _ = try deck.slides.add() }
        let boundaries = (0..<120).map { (name: "Part \($0)", startSlide: $0 * 2) }
        try deck.sections.set(boundaries)

        let clock = ContinuousClock()
        var namesCount = 0
        let elapsed = clock.measure {
            for _ in 0..<5 {
                let all = Array(deck.sections)
                namesCount += all.count
            }
        }
        #expect(namesCount == 600)
        // Before fix, 5 * 120 * 4 = 2400 full presentation DOM namespace scans
        // take multiple seconds; single-pass snapshot completes in <50ms.
        #expect(elapsed < .milliseconds(500), "Iterating 120 sections 5x took \(elapsed)")
    }
}
