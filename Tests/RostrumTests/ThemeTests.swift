import Foundation
import Testing
@testable import Rostrum

@Suite struct ThemeTests {
    @Test func readsDefaultPaletteAndFonts() throws {
        let deck = try Presentation()
        #expect(deck.theme.accent(1) == Color("4472C4"))
        #expect(deck.theme.accent(2) == Color("ED7D31"))
        // dk1/lt1 are sysClr; resolved via lastClr.
        #expect(deck.theme.color(.dk1) == Color("000000"))
        #expect(deck.theme.color(.lt1) == Color("FFFFFF"))
        #expect(deck.theme.majorFont == "Calibri Light")
        #expect(deck.theme.minorFont == "Calibri")
    }

    @Test func outOfRangeAccentsReadNilAndSetAsNoOps() throws {
        // The optional signature promises "may be absent" — a caller walking
        // accents 1…8 of an unknown brand kit must get nils, not an abort.
        // `DeckStyle.accent(_:)` is likewise total (it cycles).
        let deck = try Presentation()
        #expect(deck.theme.accent(0) == nil)
        #expect(deck.theme.accent(7) == nil)
        #expect(deck.theme.accent(-1) == nil)
        deck.theme.setAccent(7, Color("123456"))   // no-op, not a trap
        #expect(deck.theme.accent(1) == Color("4472C4"))
    }

    @Test func brandKitEditRoundTrips() throws {
        let deck = try Presentation()
        deck.theme.setAccent(1, Color("FF6B5B"))
        deck.theme.setAccent(2, Color("18A999"))
        deck.theme.majorFont = "Avenir Next"
        deck.theme.minorFont = "Avenir Next"

        let reopened = try Presentation(data: try deck.serializedData())
        #expect(reopened.theme.accent(1) == Color("FF6B5B"))
        #expect(reopened.theme.accent(2) == Color("18A999"))
        #expect(reopened.theme.majorFont == "Avenir Next")
    }

    @Test func schemeColorRoutesThroughClrMap() throws {
        let deck = try Presentation()
        // The standard clrMap swaps: bg1→lt1 (white), tx1→dk1 (black).
        #expect(deck.theme.resolve(.bg1) == Color("FFFFFF"))
        #expect(deck.theme.resolve(.tx1) == Color("000000"))
        // accents map identity.
        #expect(deck.theme.resolve(.accent1) == deck.theme.accent(1))
        // dk1/lt1 are direct (skip clrMap).
        #expect(deck.theme.resolve(.dk1) == Color("000000"))
        // phClr is unresolvable without style context.
        #expect(deck.theme.resolve(.phClr) == nil)
    }

    @Test func transformsLightenAndDarken() throws {
        let deck = try Presentation()
        deck.theme.setAccent(1, Color("808080"))
        // DrawingML mixes linear-light scRGB, then encodes the result as sRGB.
        #expect(deck.theme.resolve(.accent1, transforms: [.tint(0.5)]) == Color("CDCDCD"))
        #expect(deck.theme.resolve(.accent1, transforms: [.shade(0.5)]) == Color("5C5C5C"))
    }

    @Test func satModScalesSaturation() throws {
        let deck = try Presentation()
        func spread(_ c: Color) -> Int {
            let v = Int(c.hex, radix: 16)!
            let (r, g, b) = ((v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF)
            return max(r, g, b) - min(r, g, b)
        }
        // satMod 0 fully desaturates to gray at the same luminance.
        deck.theme.setAccent(1, Color("C04060"))
        #expect(deck.theme.resolve(.accent1, transforms: [.satMod(0)]) == Color("808080"))
        // satMod > 1 increases saturation (widens the channel spread).
        deck.theme.setAccent(2, Color("A08060"))
        let more = try #require(deck.theme.resolve(.accent2, transforms: [.satMod(1.8)]))
        #expect(spread(more) > spread(Color("A08060")))
        // A gray has no saturation to scale.
        deck.theme.setAccent(3, Color("777777"))
        #expect(deck.theme.resolve(.accent3, transforms: [.satMod(2.0)]) == Color("777777"))
    }

    @Test func themeColorFillTracksTheme() throws {
        let deck = try Presentation()
        deck.theme.setAccent(3, Color("4262FF"))
        let shape = try deck.slides[0].shapes.addShape(
            .rectangle, frame: Rect(x: .zero, y: .zero, width: .inches(2), height: .inches(1)),
            fill: .themeColor(.accent3))
        // The fill references the theme, not a baked RGB.
        let clr = shape.element.firstChild(named: "p:spPr")?
            .firstChild(named: "a:solidFill")?.firstChild(named: "a:schemeClr")
        #expect(clr?[attribute: "val"] == "accent3")

        let reopened = try Presentation(data: try deck.serializedData())
        // Editing the theme recolors it: resolve accent3 → the brand blue.
        #expect(reopened.theme.resolve(.accent3) == Color("4262FF"))
    }

    @Test func nonFiniteAndExtremeColorTransformsDoNotTrap() {
        let hostile: [Double] = [
            .nan, .infinity, -.infinity, .greatestFiniteMagnitude, -.greatestFiniteMagnitude,
        ]
        for value in hostile {
            let transforms: [ColorTransform] = [
                .tint(value), .shade(value), .alpha(value),
                .lumMod(value), .satMod(value), .lumOff(value),
            ]
            for transform in transforms {
                let raw = transform.element[attribute: "val"]
                #expect(raw.flatMap(Int.init) != nil)
            }
        }

        #expect(ColorTransform.tint(.nan).element[attribute: "val"] == "100000")
        #expect(ColorTransform.tint(.infinity).element[attribute: "val"] == "100000")
        #expect(ColorTransform.tint(-.infinity).element[attribute: "val"] == "0")
        #expect(ColorTransform.shade(.nan).element[attribute: "val"] == "100000")
        #expect(ColorTransform.shade(.infinity).element[attribute: "val"] == "100000")
        #expect(ColorTransform.shade(-.infinity).element[attribute: "val"] == "0")
        #expect(ColorTransform.alpha(.nan).element[attribute: "val"] == "100000")
        #expect(ColorTransform.alpha(.infinity).element[attribute: "val"] == "100000")
        #expect(ColorTransform.alpha(-.infinity).element[attribute: "val"] == "0")

        #expect(ColorTransform.lumMod(.nan).element[attribute: "val"] == "100000")
        #expect(ColorTransform.lumMod(.infinity).element[attribute: "val"] == "1000000000")
        #expect(ColorTransform.lumMod(-.infinity).element[attribute: "val"] == "0")
        #expect(ColorTransform.lumMod(1.8).element[attribute: "val"] == "180000")

        #expect(ColorTransform.satMod(.nan).element[attribute: "val"] == "100000")
        #expect(ColorTransform.satMod(.greatestFiniteMagnitude).element[attribute: "val"] == "1000000000")
        #expect(ColorTransform.satMod(-.infinity).element[attribute: "val"] == "0")
        #expect(ColorTransform.satMod(2.0).element[attribute: "val"] == "200000")

        #expect(ColorTransform.lumOff(.nan).element[attribute: "val"] == "0")
        #expect(ColorTransform.lumOff(.infinity).element[attribute: "val"] == "1000000000")
        #expect(ColorTransform.lumOff(-.infinity).element[attribute: "val"] == "-1000000000")
        #expect(ColorTransform.lumOff(-0.2).element[attribute: "val"] == "-20000")
    }
}
