import Foundation
import Testing
@testable import Rostrum

@Suite struct DeckStyleContrastTests {
    /// On a mid-gray canvas the old search moved toward white, never got there,
    /// and returned the ink unchecked: a chart drawn in its own background color.
    @Test func plotColorsClearTheirContrastOnEveryBackground() throws {
        let style = try Presentation().style
        for level in stride(from: 0, through: 255, by: 5) {
            let gray = Color(String(repeating: String(format: "%02X", level), count: 3))
            let plot = style.with(background: gray, ink: gray, accents: [gray, Color("C0392B")]).plotColors
            for color in plot { #expect(color.contrastRatio(with: gray) >= 3, "\(color) on \(gray)") }
        }
    }

    @Test func accentIndexNeverTraps() throws {
        let style = try Presentation().style.with(accents: [Color("111111"), Color("222222"), Color("333333")])
        let expected = [style.accents[2], style.accents[0], style.accents[1], style.accents[2], style.accents[0]]
        #expect((0...4).map(style.accent) == expected)
        #expect(style.accent(-1) == style.accents[1] && style.accent(7) == style.accents[0])
        for extreme in [Int.min, .min + 1, .max] { #expect(style.accents.contains(style.accent(extreme))) }
    }
}
