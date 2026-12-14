import Foundation
import Testing
@testable import Rostrum

@Suite("Drawing and SVG geometry fidelity and paint fast paths")
struct DrawingAndSVGGeometryFidelityTests {
    private func parsePathD(_ svg: String) throws -> String {
        let marker = "d=\""
        let start = try #require(svg.range(of: marker)).upperBound
        let end = try #require(svg[start...].firstIndex(of: "\""))
        return String(svg[start..<end])
    }

    private func makeAdjustments(_ pairs: [(String, String)]) -> XML.Element {
        XML.Element("a:avLst", children: pairs.map {
            .element(XML.Element("a:gd", attributes: [("name", $0.0), ("fmla", $0.1)]))
        })
    }

    @Test func flowChartMagneticTapeEmitsFull315DegreeReelAndEllipseTextFrame() throws {
        // 200x100 frame at (10, 20): rx=100, ry=50, cx=110, cy=70, tail at y=120 from x=210 to x=110,
        // then 315-degree clockwise arc (largeArc=1, sweep=1) to (110 + 100*sqrt(0.5), 70 + 50*sqrt(0.5)),
        // then H210 Z.
        let svg = SVGPresetGeometry.render("flowChartMagneticTape", adjustments: nil, frame: (10, 20, 200, 100), fill: "#336699", stroke: "")
        let d = try parsePathD(svg)
        #expect(d.hasPrefix("M210 120 H110 A100 50 0 1 1 "))
        #expect(d.hasSuffix(" H210 Z"))
        // Must NOT contain the broken double-traced CCW/CW arc pair.
        #expect(!d.contains(" 0 1 0 "))
        #expect(!d.contains(" 0 0 1 "))

        // Inscribed ellipse text rectangle (not the raw outer box).
        let textRect = SVGPresetGeometry.textFrame("flowChartMagneticTape", adjustments: nil, frame: (10, 20, 200, 100))
        let ellipseRect = SVGPresetGeometry.textFrame("ellipse", adjustments: nil, frame: (10, 20, 200, 100))
        #expect(textRect == ellipseRect)

        // Zero dimension falls back to rect safely.
        let zeroSVG = SVGPresetGeometry.render("flowChartMagneticTape", adjustments: nil, frame: (0, 0, 0, 100), fill: "#336699", stroke: "")
        #expect(zeroSVG.hasPrefix("<rect "))
    }

    @Test func donutUsesUniformRingThicknessMatchingTextFrame() throws {
        // 200x100 frame: ss=100, default adj=25_000 -> dr=25, rx=100, ry=50 -> irx=75, iry=25 (NOT irx=50, iry=25!).
        let svg = SVGPresetGeometry.render("donut", adjustments: nil, frame: (0, 0, 200, 100), fill: "#445566", stroke: "")
        let d = try parsePathD(svg)
        #expect(d.contains("A100 50 0 1 0 "))
        #expect(d.contains("A75 25 0 1 0 "))
        #expect(!d.contains("A50 25 0 1 0 "))
        #expect(svg.contains("fill-rule=\"evenodd\""))

        // adj=50_000 collapses iry to 0 -> solid outer ellipse without degenerate inner arc.
        let solid = SVGPresetGeometry.render("donut", adjustments: makeAdjustments([("adj", "val 50000")]),
                                             frame: (0, 0, 200, 100), fill: "#445566", stroke: "")
        let solidD = try parsePathD(solid)
        #expect(solidD.components(separatedBy: " A").dropFirst().count == 2)
    }

    @Test func noSmokingEmitsSingleCompoundEvenOddPathWithECMADefaultsAndNoInventedBlackLine() throws {
        // Unfilled stroked prohibition sign must NOT emit a <line> or invent #000000 stroke!
        let unfilled = SVGPresetGeometry.render("noSmoking", adjustments: nil, frame: (0, 0, 200, 200),
                                                fill: "none", stroke: " stroke=\"#CC0000\" stroke-width=\"2\"")
        #expect(!unfilled.contains("<line"))
        #expect(!unfilled.contains("#000000"))
        #expect(unfilled.contains("fill-rule=\"evenodd\""))

        // Default adj is 18_750 (dr = 37.5 on 200x200 -> ir = 62.5), NOT 25_000 (ir = 50).
        let d = try parsePathD(unfilled)
        #expect(d.contains("A100 100 0 1 0 "))
        #expect(d.contains("A\(SVGNumber.decimal(62.5)) \(SVGNumber.decimal(62.5)) 0 0 1 "))
        #expect(!d.contains("A50 50 "))
        // Outer ellipse (2 arcs) + 2 D-cutout arcs = 4 arcs total, 3 closed subpaths (3 Z).
        #expect(d.components(separatedBy: " A").dropFirst().count == 4)
        #expect(d.components(separatedBy: "Z").count == 4)

        // Thick bar (adj = 40_000 -> dr = 80, ir = 20, dr/2 = 40 >= ir) leaves solid outer ellipse cleanly.
        let solid = SVGPresetGeometry.render("noSmoking", adjustments: makeAdjustments([("adj", "val 40000")]),
                                             frame: (0, 0, 200, 200), fill: "#CC0000", stroke: "")
        let solidD = try parsePathD(solid)
        #expect(solidD.components(separatedBy: " A").dropFirst().count == 2)
    }

    @Test func customGeometryShadowedFailingGuideDoesNotLeakBuiltinAndColorMathMatchesSpec() throws {
        // An authored guide named "w" that fails evaluation (divide by zero) MUST shadow built-in "w"
        // and fail path resolution rather than silently falling back to the built-in width!
        let shadowed = try XML.parse(Data("""
            <a:custGeom xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
              <a:gdLst><a:gd name="w" fmla="*/ 1 1 0"/></a:gdLst>
              <a:pathLst><a:path><a:moveTo><a:pt x="0" y="0"/></a:moveTo><a:lnTo><a:pt x="w" y="h"/></a:lnTo></a:path></a:pathLst>
            </a:custGeom>
            """.utf8))
        #expect(SVGCustomGeometry.resolve(shadowed, width: 100, height: 100) == nil)

        // SVGCustomGeometry.textRect agrees with full resolve() for generated presets (e.g. cloud).
        let cloudDef = try #require(SVGPresetGeometry.definition("cloud", adjustments: nil))
        let fullRect = try #require(SVGCustomGeometry.resolve(cloudDef, width: 400, height: 200)?.textRect)
        let fastRect = try #require(SVGCustomGeometry.textRect(cloudDef, width: 400, height: 200))
        #expect(fastRect.left == fullRect.left && fastRect.top == fullRect.top
            && fastRect.right == fullRect.right && fastRect.bottom == fullRect.bottom)

        // Color hex validation, RGB initializer, channel decoding, DrawingColor.resolve(colorNode:), and GradientStops LUT parity.
        let c = Color(red: 15, green: 171, blue: 205)
        #expect(c.hex == "0FABCD")
        #expect(c.red == 15 && c.green == 171 && c.blue == 205)
        #expect(Color(validating: "#a0b1c2")?.hex == "A0B1C2")
        #expect(Color(validating: "12345") == nil)
        #expect(Color(validating: "GGGGGG") == nil)

        let rawNode = XML.Element("a:srgbClr", attributes: [("val", "12ab34")])
        let resolvedNode = try #require(DrawingColor.resolve(colorNode: rawNode, theme: nil))
        #expect(resolvedNode.color == Color("12AB34") && resolvedNode.alpha == 1.0)

        // Two-stop GradientStops interpolation endpoints and midpoint monotonic behavior.
        let stops = GradientStops.interpolated([
            GradientStops.Stop(position: 0, color: Color("000000"), alpha: 1),
            GradientStops.Stop(position: 1, color: Color("FFFFFF"), alpha: 0.5),
        ])
        #expect(stops.count == 33)
        #expect(stops.first?.color == Color("000000"))
        #expect(stops.last?.color == Color("FFFFFF"))
        // Step 16 (t = 0.5): increasing channel uses 1 - pow(0.5, 1.875) ≈ 0.7274 -> round(255 * 0.7274) = 185.
        #expect(stops[16].color.red == Int((255.0 * (1.0 - pow(0.5, 1.875))).rounded()))
    }
}
