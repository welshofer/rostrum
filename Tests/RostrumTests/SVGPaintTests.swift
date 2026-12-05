import Foundation
import Testing
@testable import Rostrum

@Suite struct SVGPaintTests {
    private func deck(fill: String, style: String = "") throws -> Presentation {
        let deck = try Presentation()
        let part = try deck.slides[0].part
        let shape = try XML.parse(Data("""
        <p:sp><p:nvSpPr><p:cNvPr id="42" name="Paint"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr>
        <p:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="4000000" cy="2000000"/></a:xfrm>
        <a:prstGeom prst="rect"/>\(fill)</p:spPr>\(style)</p:sp>
        """.utf8))
        try #require(Slide.existingSpTree(of: part)).appendElement(shape)
        part.markDirty()
        return deck
    }

    private func gradient(_ color: String, angle: Int = 0, scaled: Bool = false) -> String {
        """
        <a:gradFill><a:gsLst><a:gs pos="12345">\(color)</a:gs>
        <a:gs pos="100000"><a:srgbClr val="FFFFFF"/></a:gs></a:gsLst>
        <a:lin ang="\(angle)" scaled="\(scaled ? 1 : 0)"/></a:gradFill>
        """
    }

    @Test func stopsKeepPrecisionTransformsAndTransparencyWithoutMutatingSource() throws {
        let deck = try deck(fill: gradient("""
        <a:srgbClr val="FF0000"><a:tint val="50000"/><a:shade val="50000"/>
        <a:alpha val="50000"/><a:alphaMod val="50000"/><a:alphaOff val="10000"/></a:srgbClr>
        """))
        // DrawingML tint/shade resolve in linear light, as native Office does.
        let before = try deck.serializedData()
        let svg = try deck.renderSVG(slideAt: 0)
        #expect(svg.contains("offset=\"0.12345\" stop-color=\"rgba(188,137,137,0.35)\""))
        #expect(svg.contains("x1=\"0.0\" y1=\"1000000.0\" x2=\"4000000.0\" y2=\"1000000.0\""))
        #expect(try deck.serializedData() == before)
        #expect(try Presentation(data: before).renderSVG(slideAt: 0) == svg)
    }

    @Test func themePlaceholderRetainsReferenceAndStopTransformsInOrder() throws {
        let deck = try deck(fill: "", style: """
        <p:style><a:fillRef idx="2"><a:srgbClr val="FF0000"><a:shade val="50000"/>
        <a:alpha val="50000"/></a:srgbClr></a:fillRef></p:style>
        """)
        let scheme = try #require(try deck.theme.part.dom().firstChild(named: "a:themeElements")?.firstChild(named: "a:fmtScheme")?.firstChild(named: "a:fillStyleLst"))
        let custom = try XML.parse(Data(gradient("<a:schemeClr val=\"phClr\"><a:tint val=\"50000\"/><a:alphaMod val=\"50000\"/></a:schemeClr>").utf8))
        scheme.children[1] = .element(custom)
        deck.theme.part.markDirty()
        let before = try deck.serializedData()
        let svg = try deck.renderSVG(slideAt: 0)
        #expect(svg.contains("stop-color=\"rgba(225,188,188,0.25)\""))
        #expect(try deck.serializedData() == before)
    }

    @Test func saturationAndSystemFallbackApplyToSolidPaint() throws {
        let deck = try deck(fill: "<a:solidFill><a:sysClr val=\"windowText\" lastClr=\"FF0000\"><a:satMod val=\"0\"/><a:alpha val=\"25000\"/></a:sysClr></a:solidFill>")
        #expect(try deck.renderSVG(slideAt: 0).contains("fill=\"rgba(128,128,128,0.25)\""))
    }

    @Test func linearDirectionHonorsClockwiseAngleAndAspectScaling() throws {
        for (angle, expected) in [(5_400_000, "x1=\"2000000.0\" y1=\"0.0\" x2=\"2000000.0\" y2=\"2000000.0\""),
                                  (16_200_000, "x1=\"2000000.0\" y1=\"2000000.0\" x2=\"2000000.0\" y2=\"0.0\"")] {
            let deck = try deck(fill: gradient("<a:srgbClr val=\"FF0000\"/>", angle: angle))
            #expect(try deck.renderSVG(slideAt: 0).contains(expected))
        }
        let scaled = try XML.parse(Data("<a:lin ang=\"2700000\" scaled=\"1\"/>".utf8))
        let v = SVGPaint.gradientVector(scaled, frame: (0,0,4000,2000))
        #expect(abs(v.0) < 0.001 && abs(v.1) < 0.001)
        #expect(abs(v.2 - 4000) < 0.001 && abs(v.3 - 2000) < 0.001)
        scaled[attribute: "scaled"] = "0"
        let u = SVGPaint.gradientVector(scaled, frame: (0,0,4000,2000))
        #expect(abs(u.0 - 500) < 0.001 && abs(u.1 + 500) < 0.001)
    }

    @Test func malformedPaintCannotInjectMarkupOrNonfiniteValues() throws {
        let deck = try deck(fill: gradient("<a:srgbClr val=\"00FF00\"><a:tint val=\"9999999999999999999999999\"/><a:alpha val=\"NaN\"/><a:satMod val=\"-1\"/></a:srgbClr>", angle: Int.max))
        let svg = try deck.renderSVG(slideAt: 0)
        #expect(svg.contains("stop-color=\"#00FF00\""))
        #expect(!svg.contains("NaN") && !svg.contains("nan"))
        _ = try XML.parse(Data(svg.utf8))
    }

    @Test func definitionIDsArePerRenderAndIndependentOfPayloadLength() {
        var defs = SVGDefinitions()
        #expect(defs.nextID("g") == "g0")
        defs += String(repeating: "é", count: 1_000_000)
        #expect(defs.nextID("bg") == "bg1")
        #expect(defs.nextID("arrow") == "arrow2")
        var second = SVGDefinitions()
        #expect(second.nextID("g") == "g0")
    }

    @Test func radialGradientDefaultsOmittedFillToRectEdgesToZero() throws {
        // ECMA-376 CT_RelativeRect defaults omitted l/t/r/b edges to 0.
        // PowerPoint omits zero edges on all four corner radial presets.
        let corners: [(String, String, String)] = [
            ("top-left", "<a:path path=\"circle\"><a:fillToRect r=\"100000\" b=\"100000\"/></a:path>",
             " cx=\"0\" cy=\"0\" fx=\"0\" fy=\"0\" r=\"1.4142\""),
            ("top-right", "<a:path path=\"circle\"><a:fillToRect l=\"100000\" b=\"100000\"/></a:path>",
             " cx=\"1\" cy=\"0\" fx=\"1\" fy=\"0\" r=\"1.4142\""),
            ("bottom-left", "<a:path path=\"circle\"><a:fillToRect r=\"100000\" t=\"100000\"/></a:path>",
             " cx=\"0\" cy=\"1\" fx=\"0\" fy=\"1\" r=\"1.4142\""),
            ("bottom-right", "<a:path path=\"circle\"><a:fillToRect l=\"100000\" t=\"100000\"/></a:path>",
             " cx=\"1\" cy=\"1\" fx=\"1\" fy=\"1\" r=\"1.4142\""),
        ]
        for (label, xml, expected) in corners {
            let path = try XML.parse(Data(xml.utf8))
            #expect(SVGPaint.radialGradientAttributes(path) == expected, "\(label)")
            let fill = """
            <a:gradFill><a:gsLst><a:gs pos="0"><a:srgbClr val="FF0000"/></a:gs>
            <a:gs pos="100000"><a:srgbClr val="FFFFFF"/></a:gs></a:gsLst>\(xml)</a:gradFill>
            """
            let svg = try deck(fill: fill).renderSVG(slideAt: 0)
            #expect(svg.contains("<radialGradient id=\"g0\"\(expected)>"), "\(label) SVG missing expected radialGradient")
        }

        // Centered presets (empty fillToRect and explicit 50000 on all edges) keep default centered SVG.
        for centeredXML in [
            "<a:path path=\"circle\"><a:fillToRect/></a:path>",
            "<a:path path=\"circle\"><a:fillToRect l=\"50000\" t=\"50000\" r=\"50000\" b=\"50000\"/></a:path>",
        ] {
            let path = try XML.parse(Data(centeredXML.utf8))
            #expect(SVGPaint.radialGradientAttributes(path) == "")
        }
    }

    @Test func patternDefaultsDashedDiagonalsPercentageParsingBiLevelEndpointsAndDuotoneValidation() throws {
        let presentation = try Presentation()
        let theme = presentation.theme

        // 1. Omitted a:bgClr defaults to #FFFFFF and omitted a:fgClr defaults to #000000 in pattern fills.
        let fgOnly = try XML.parse(Data("""
        <a:pattFill prst="pct20"><a:fgClr><a:srgbClr val="112233"/></a:fgClr></a:pattFill>
        """.utf8))
        #expect(SVGPaint.isRenderablePatternFill(fgOnly))
        let fgOnlySVG = try #require(SVGPaint.patternSVG(id: "p1", element: fgOnly, theme: theme))
        #expect(fgOnlySVG.contains("fill=\"#FFFFFF\""))
        #expect(fgOnlySVG.contains("fill=\"#112233\""))

        let bgOnly = try XML.parse(Data("""
        <a:pattFill prst="pct20"><a:bgClr><a:srgbClr val="EEEEEE"/></a:bgClr></a:pattFill>
        """.utf8))
        #expect(SVGPaint.isRenderablePatternFill(bgOnly))
        let bgOnlySVG = try #require(SVGPaint.patternSVG(id: "p2", element: bgOnly, theme: theme))
        #expect(bgOnlySVG.contains("fill=\"#EEEEEE\""))
        #expect(bgOnlySVG.contains("fill=\"#000000\""))

        // Bare pattFill without either color stays unrenderable (consistent with RenderDiagnostics).
        let barePatt = try XML.parse(Data("<a:pattFill prst=\"cross\"/>".utf8))
        #expect(!SVGPaint.isRenderablePatternFill(barePatt))
        #expect(SVGPaint.patternSVG(id: "pBare", element: barePatt, theme: theme) == nil)

        // 2. dashDnDiag and dashUpDiag emit gapped diagonal segments rather than solid lines joining at (4,4).
        let dashDn = try XML.parse(Data("""
        <a:pattFill prst="dashDnDiag"><a:fgClr><a:srgbClr val="000000"/></a:fgClr><a:bgClr><a:srgbClr val="FFFFFF"/></a:bgClr></a:pattFill>
        """.utf8))
        let dashDnSVG = try #require(SVGPaint.patternSVG(id: "dn", element: dashDn, theme: theme))
        let dashDnDoc = try XML.parse(Data(dashDnSVG.utf8))
        let dnLines = dashDnDoc.children(named: "line")
        #expect(dnLines.count == 2)
        // Must not join end-to-end across (4*u, 4*u) -> (8*u, 8*u).
        #expect(!dashDnSVG.contains("x2=\"50800\" y2=\"50800\"") || !dashDnSVG.contains("x1=\"50800\" y1=\"50800\""))

        let dashUp = try XML.parse(Data("""
        <a:pattFill prst="dashUpDiag"><a:fgClr><a:srgbClr val="000000"/></a:fgClr><a:bgClr><a:srgbClr val="FFFFFF"/></a:bgClr></a:pattFill>
        """.utf8))
        let dashUpSVG = try #require(SVGPaint.patternSVG(id: "up", element: dashUp, theme: theme))
        #expect(!dashUpSVG.contains("x2=\"50800\" y2=\"50800\"") || !dashUpSVG.contains("x1=\"50800\" y1=\"50800\""))

        // 3. %-suffixed percentages work in radialGradientAttributes, alphaModFix, biLevel, and lum.
        let pctPath = try XML.parse(Data("<a:path path=\"circle\"><a:fillToRect r=\"100%\" b=\"100%\"/></a:path>".utf8))
        #expect(SVGPaint.radialGradientAttributes(pctPath) == " cx=\"0\" cy=\"0\" fx=\"0\" fy=\"0\" r=\"1.4142\"")

        let pctBlip = try XML.parse(Data("""
        <a:blip><a:alphaModFix amt="50%"/><a:lum bright="25%" contrast="-50%"/></a:blip>
        """.utf8))
        let pctResult = SVGPaint.blipFilterSVG(id: "fPct", blip: pctBlip, theme: theme)
        #expect(abs((pctResult.opacity ?? 0) - 0.5) < 0.0001)
        let pctDef = try #require(pctResult.filterDef)
        #expect(pctDef.contains("slope=\"0.5000\"") && pctDef.contains("intercept=\"0.5000\""))

        // 4. biLevel 0% / 100% (and numeric 0 / 100000) endpoints map to pure white ("1 1") and pure black ("0 0").
        for raw in ["0%", "0"] {
            let biZero = try XML.parse(Data("<a:blip><a:biLevel thresh=\"\(raw)\"/></a:blip>".utf8))
            let biZeroDef = try #require(SVGPaint.blipFilterSVG(id: "f0", blip: biZero, theme: theme).filterDef)
            #expect(biZeroDef.contains("tableValues=\"1 1\""), "thresh=\(raw)")
        }
        for raw in ["100%", "100000"] {
            let biHundred = try XML.parse(Data("<a:blip><a:biLevel thresh=\"\(raw)\"/></a:blip>".utf8))
            let biHundredDef = try #require(SVGPaint.blipFilterSVG(id: "f100", blip: biHundred, theme: theme).filterDef)
            #expect(biHundredDef.contains("tableValues=\"0 0\""), "thresh=\(raw)")
        }

        // 5. Invalid duotone color children and invalid/unresolvable schemeClr are caught consistently.
        let badDuotone = try XML.parse(Data("""
        <a:blip><a:duotone><a:srgbClr val="ZZZZZZ"/><a:srgbClr val="FFFFFF"/></a:duotone></a:blip>
        """.utf8))
        #expect(SVGPaint.hasUnsupportedBlipEffects(badDuotone))
        #expect(SVGPaint.hasUnsupportedBlipEffects(badDuotone, theme: theme))

        let badScheme = try XML.parse(Data("""
        <a:blip><a:duotone><a:schemeClr val="notAScheme"/><a:srgbClr val="FFFFFF"/></a:duotone></a:blip>
        """.utf8))
        #expect(SVGPaint.hasUnsupportedBlipEffects(badScheme))

        let unresolvedPhClr = try XML.parse(Data("""
        <a:fgClr><a:schemeClr val="phClr"/></a:fgClr>
        """.utf8))
        #expect(!SVGPaint.isRenderableColorContainer(unresolvedPhClr, theme: theme))
        let validAccent = try XML.parse(Data("""
        <a:fgClr><a:schemeClr val="accent1"/></a:fgClr>
        """.utf8))
        #expect(SVGPaint.isRenderableColorContainer(validAccent, theme: theme))
    }
}
