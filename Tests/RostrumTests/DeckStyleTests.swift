import Foundation
import Testing
@testable import Rostrum

@Suite struct DeckStyleTests {
    @Test func defaultStyleNoDesign() throws {
        let s = try Presentation().style
        #expect(s.background == .white)
        #expect(s.ink == .black)
        #expect(s.isDark == false)
        #expect(s.accents.count == 6)
        #expect(s.type(.title).sizePt == 40 && s.type(.title).bold)
        #expect(s.type(.body).sizePt == 20 && !s.type(.body).bold)
        #expect(s.type(.kicker).uppercase && s.type(.kicker).trackingPt == 2.0)
        #expect(s.spacing.md == EMU.pixels(16))
        #expect(s.spacing.md == EMU(152_400))
        #expect(s.radius.lg == EMU.pixels(12))
        #expect(s.radius("full") == EMU.pixels(9999))
    }

    @Test func pullsTypeAndSpacingTokensFromAppliedDesign() throws {
        let deck = try Presentation()
        deck.applyDesign(Design.parse("""
        ## Typography tokens
        - title: family Georgia, size 96px, weight 700, line 1.1, tracking -3px

        ## Spacing tokens
        - lg: 40px
        """))
        let s = deck.style
        #expect(s.type(.title).font == "Georgia")
        #expect(s.type(.title).sizePt == 72)          // 96px × 72/96
        #expect(s.type(.title).trackingPt == -2.25)   // -3px × 72/96
        #expect(s.spacing.lg == EMU.pixels(40))       // design overlays the default 24px
        #expect(s.spacing.md == EMU.pixels(16))       // untouched default remains
    }

    @Test func displayTokenDoesNotBalloonTitle() throws {
        let deck = try Presentation()
        deck.applyDesign(Design.parse("""
        ## Typography tokens
        - hero-display: family Poppins, size 96px, weight 700
        """))
        let s = deck.style
        // .display absorbs the hero token; .title keeps its default SIZE (so a
        // content-slide title doesn't overflow its cell) but still adopts the
        // brand heading font.
        #expect(s.type(.display).sizePt == 96)    // presentation display floor (token 72pt can only grow it)
        #expect(s.type(.title).sizePt == 40)      // default, NOT the display size
        #expect(s.type(.title).font == "Poppins")
    }

    @Test func perFacetFallbackKeepsDefaults() throws {
        let deck = try Presentation()
        deck.applyDesign(Design.parse("""
        ## Fonts
        - Heading: Georgia
        """))
        // Only the family is known → size/weight/tracking stay at role defaults.
        #expect(deck.style.type(.heading).font == "Georgia")
        #expect(deck.style.type(.heading).sizePt == 26)
        #expect(deck.style.type(.heading).weight == 700)
    }

    @Test func colorsFollowThemeAndDarkIsDerived() throws {
        let deck = try Presentation()
        deck.applyDesign(Design.parse("""
        ## Palette
        - Background: #0B1D33
        - Text: #F7F4EE
        - Accent 1: #18A999
        """))
        let s = deck.style
        #expect(s.background == Color("0B1D33"))
        #expect(s.ink == Color("F7F4EE"))
        #expect(s.accent(1) == Color("18A999"))
        #expect(s.isDark == true)   // derived from resolved bg luminance, not themeMode
    }

    @Test func darkThemeInkTokenStaysReadable() throws {
        // Reproduces the "Blaze" bug: a dark theme whose "ink" token is near-black
        // (meant for light surfaces). Text must NOT land dark-on-dark.
        let deck = try Presentation()
        var design = Design()
        design.themeMode = "dark"
        design.palette = ["ff4100", "ffc700", "292a2c", "000000", "fee3c1"].map { Color($0) }
        design.colors = ["ink": Color("292a2c"), "primary": Color("ff4100")]   // "ink" → dk1 (text)
        deck.applyDesign(design)
        let s = deck.style
        #expect(s.isDark)
        #expect(s.ink.contrastRatio(with: s.background) >= 4.5)   // guarded, not #292a2c on #000000
    }

    @Test func webSizeTokensCannotShrinkSlideText() throws {
        let deck = try Presentation()
        deck.applyDesign(Design.parse("""
        ## Typography tokens
        - body: family Inter, size 13px
        """))
        // 13px → ~10pt on a slide is unreadable; the presentation floor holds.
        // The floor moved from 26 to 20 — low enough to let a design's own
        // smaller type through, high enough to read projected — so what this
        // pins is that a web token cannot drag body text under it, not the
        // number itself.
        #expect(deck.style.type(.body).sizePt >= 20)
        #expect(deck.style.type(.body).sizePt > 13)         // not the token
        #expect(deck.style.type(.body).font == "Inter")     // brand font still adopted
    }

    @Test func darkAccentStatAndKickerStayLegible() throws {
        // Reproduces the "Aurora on black" bug: a dark accent used for the big
        // number/kicker rendered near-invisible. Emphasis color must clear AA.
        let deck = try Presentation()
        var design = Design()
        design.themeMode = "dark"
        design.palette = ["000000", "533afd", "ffffff"].map { Color($0) }
        design.colors = ["accent 1": Color("533afd")]           // dark indigo accent
        deck.applyDesign(design)
        let s = deck.style
        #expect(s.isDark)
        #expect(s.type(.stat).color.contrastRatio(with: s.background) >= 4.5)
        #expect(s.type(.kicker).color.contrastRatio(with: s.background) >= 4.5)
    }


    @Test func autoContrastAndAccentWrap() throws {
        let s = try Presentation().style
        // Text on any accent clears AA, and wrap is cyclic + non-trapping.
        #expect(s.textColor(on: s.accent(1)).contrastRatio(with: s.accent(1)) >= 4.5)
        #expect(s.accent(7) == s.accent(1))
        _ = s.accent(0)   // does not trap
    }

    @Test func overridesAreValueSemantics() throws {
        let deck = try Presentation()
        let big = deck.style.with(.title) { $0.sizePt = 54 }
        #expect(big.type(.title).sizePt == 54)
        #expect(deck.style.type(.title).sizePt == 40)   // original untouched
    }

    @Test func spacingRadiusFallbackAndValue() throws {
        let s = try Presentation().style
        #expect(s.spacing("nope") == s.spacing.md)   // unknown → md
        #expect(s.spacing.value("nope") == nil)      // no fallback here
        #expect(s.radius("full") == EMU.pixels(9999))
    }

    @Test func applyWritesRunInSchemaOrder() throws {
        let deck = try Presentation()
        let box = try deck.slides[0].shapes.addTextBox(
            Rect(x: .zero, y: .zero, width: .inches(4), height: .inches(1)))
        let run = box.textFrame!.addParagraph().addRun("hi")
        _ = run.apply(deck.style.type(.title))
        let rPr = run.r.firstChild(named: "a:rPr")!
        let names = rPr.childElements.map(\.name)
        #expect(names.firstIndex(of: "a:solidFill")! < names.firstIndex(of: "a:latin")!)
        #expect(rPr[attribute: "spc"] != nil)   // title tracking -0.5pt
    }

    @Test func persistenceBoundaryInMemoryOnly() throws {
        let deck = try Presentation()
        deck.applyDesign(Design.parse("""
        ## Typography tokens
        - title: family Georgia, size 96px, weight 700
        """))
        #expect(deck.style.type(.title).sizePt == 72)
        #expect(deck.style.headingFont == "Georgia")

        let reopened = try Presentation(data: try deck.serializedData())
        // Fonts persist (written into the theme DOM); type tokens do NOT (they
        // were never in the file). appliedDesign is not serialized.
        #expect(reopened.appliedDesign == nil)
        #expect(reopened.style.headingFont == "Georgia")
        #expect(reopened.style.type(.title).sizePt == 40)   // reverted to default
    }

    @Test func styledRunsAreDeterministic() throws {
        func build() throws -> Data {
            let deck = try Presentation()
            let box = try deck.slides[0].shapes.addTextBox(
                Rect(x: .zero, y: .zero, width: .inches(6), height: .inches(2)))
            box.textFrame!.addParagraph().addRun("Deterministic").apply(deck.style.type(.title))
            return try deck.serializedData()
        }
        #expect(try build() == build())
    }

    @Test func mutedInkClearsAAOnLightThemes() throws {
        // A naive ink.mixed(bg, 0.45) washes to ~3.9 on a white background; the
        // contrast floor must keep secondary text (subtitles, captions) ≥ 4.5.
        let deck = try Presentation()
        deck.applyDesign(Design.parse("""
        ## Color palette
        - #0373e9
        - #111b21
        - #ffffff
        - #f0f4f9
        """))
        let s = deck.style
        #expect(!s.isDark)
        #expect(s.mutedInk.contrastRatio(with: s.background) >= 4.5)
    }

    @Test func accentsExcludeNearBackgroundSurfaceColors() throws {
        // Near-white surface/hairline tokens must not become accents — they'd
        // render as invisible fills/series; saturated brand colors stay.
        let deck = try Presentation()
        deck.applyDesign(Design.parse("""
        ## Color palette
        - #25d366
        - #0373e9
        - #ffffff
        - #111b21
        - #fcf5eb
        - #d9fdd3
        - #f0f4f9
        """))
        let s = deck.style
        for n in 1...6 {
            #expect(s.accent(n).contrastRatio(with: s.background) >= 1.3)   // visible on bg
        }
        #expect(s.accent(1).hex == "25D366")   // the brand green still leads
    }

    @Test func withRecomputesDerivedSurfaceMutedInkAndTypeScaleWhilePreservingOverrides() throws {
        // 1. Overriding background/ink/headingFont/bodyFont updates surface, mutedInk, and TypeScale roles.
        let base = DeckStyle.standard
            .with(.title) { $0.sizePt = 54 }
            .with(.quote) { $0.font = "CustomQuote"; $0.color = Color("CC3366") }
        let updated = base.with(
            background: Color("111111"),
            ink: Color("FFFFFF"),
            headingFont: "Georgia",
            bodyFont: "Verdana"
        )
        #expect(updated.isDark)
        #expect(updated.surface == Color("111111").lighten(0.08), "surface must recompute for dark background")
        #expect(updated.mutedInk == DeckStyle.legibleMuted(Color("FFFFFF"), on: Color("111111")))
        #expect(updated.mutedInk.contrastRatio(with: Color("111111")) >= 4.5)
        #expect(updated.type(.title).font == "Georgia")
        #expect(updated.type(.title).sizePt == 54, "custom per-role size override must be preserved")
        #expect(updated.type(.title).color == Color("FFFFFF"))
        #expect(updated.type(.body).font == "Verdana")
        #expect(updated.type(.body).color == Color("FFFFFF"))
        #expect(updated.type(.caption).font == "Verdana")
        #expect(updated.type(.caption).color == updated.mutedInk)
        #expect(updated.type(.stat).color.contrastRatio(with: Color("111111")) >= 4.5)
        // Custom per-role font and color overrides must survive .with(...).
        #expect(updated.type(.quote).font == "CustomQuote")
        #expect(updated.type(.quote).color == Color("CC3366"))

        // 2. When headingFont == bodyFont initially, updating only headingFont must not change body roles.
        let sharedFont = base.with(headingFont: "Inter", bodyFont: "Inter")
        let headingOnly = sharedFont.with(headingFont: "Playfair Display")
        #expect(headingOnly.type(.title).font == "Playfair Display")
        #expect(headingOnly.type(.heading).font == "Playfair Display")
        #expect(headingOnly.type(.body).font == "Inter")
        #expect(headingOnly.type(.caption).font == "Inter")
    }
}
