import Foundation
import Testing
@testable import Rostrum

@Suite("SVGRenderer visual fidelity and connector diagnostics")
struct SVGRendererVisualFidelityTests {
    private static let minimalPNG = Data(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
    )!

    private func addBlankSlide(to deck: Presentation) throws -> (slide: Slide, index: Int) {
        let slide = try deck.slides.add(clonedFrom: deck.layouts[0])
        return (slide, deck.slides.count - 1)
    }

    private func appendShapeTreeElement(_ xml: String, to slide: Slide) throws {
        let dom = try slide.part.dom()
        let spTree = try #require(dom.firstChild(named: "p:cSld")?.firstChild(named: "p:spTree"))
        let wrapped = "<root xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\" xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\">\(xml)</root>"
        let parsed = try XML.parse(Data(wrapped.utf8))
        for child in parsed.childElements {
            spTree.appendElement(child)
        }
        slide.part.markDirty()
    }

    @Test func connectorUnsupportedArrowheadProblemIsPreserved() throws {
        let deck = try Presentation()
        let (slide, idx) = try addBlankSlide(to: deck)
        try appendShapeTreeElement("""
        <p:cxnSp>
          <p:nvCxnSpPr>
            <p:cNvPr id="50" name="Connector 1"/>
            <p:cNvCxnSpPr/>
            <p:nvPr/>
          </p:nvCxnSpPr>
          <p:spPr>
            <a:xfrm><a:off x="100000" y="100000"/><a:ext cx="500000" cy="0"/></a:xfrm>
            <a:prstGeom prst="line"><a:avLst/></a:prstGeom>
            <a:ln w="25400">
              <a:solidFill><a:srgbClr val="112233"/></a:solidFill>
              <a:tailEnd type="futureArrow"/>
            </a:ln>
          </p:spPr>
        </p:cxnSp>
        """, to: slide)

        let result = try deck.renderSVGReportingProblems(slideAt: idx)
        #expect(result.problems.unsupportedContent.contains("Preview omitted an unsupported line arrowhead."))
    }

    @Test func connectorLnRefZeroSuppressesStrokeAndFallbackColor() throws {
        let deck = try Presentation()
        let (slide, idx1) = try addBlankSlide(to: deck)
        // Connector with lnRef idx="0" and no direct a:ln must not emit any stroke.
        try appendShapeTreeElement("""
        <p:cxnSp>
          <p:nvCxnSpPr>
            <p:cNvPr id="51" name="Suppressed Connector"/>
            <p:cNvCxnSpPr/>
            <p:nvPr/>
          </p:nvCxnSpPr>
          <p:spPr>
            <a:xfrm><a:off x="100000" y="200000"/><a:ext cx="600000" cy="0"/></a:xfrm>
            <a:prstGeom prst="line"><a:avLst/></a:prstGeom>
          </p:spPr>
          <p:style>
            <a:lnRef idx="0"><a:srgbClr val="FF0000"/></a:lnRef>
            <a:fillRef idx="0"><a:scrgbClr r="0" g="0" b="0"/></a:fillRef>
            <a:effectRef idx="0"><a:scrgbClr r="0" g="0" b="0"/></a:effectRef>
            <a:fontRef idx="minor"><a:schemeClr val="tx1"/></a:fontRef>
          </p:style>
        </p:cxnSp>
        """, to: slide)
        let suppressed = try deck.renderSVG(slideAt: idx1)
        #expect(!suppressed.contains("<line "))
        #expect(!suppressed.contains("#FF0000"))

        // Direct a:ln without fill alongside lnRef idx="0" must not inherit lnRef's color.
        let (slide2, idx2) = try addBlankSlide(to: deck)
        try appendShapeTreeElement("""
        <p:cxnSp>
          <p:nvCxnSpPr>
            <p:cNvPr id="52" name="Direct Line With Zero LnRef"/>
            <p:cNvCxnSpPr/>
            <p:nvPr/>
          </p:nvCxnSpPr>
          <p:spPr>
            <a:xfrm><a:off x="100000" y="300000"/><a:ext cx="600000" cy="0"/></a:xfrm>
            <a:prstGeom prst="line"><a:avLst/></a:prstGeom>
            <a:ln w="25400"/>
          </p:spPr>
          <p:style>
            <a:lnRef idx="0"><a:srgbClr val="FF0000"/></a:lnRef>
          </p:style>
        </p:cxnSp>
        """, to: slide2)
        let directLine = try deck.renderSVG(slideAt: idx2)
        #expect(directLine.contains("<line "))
        #expect(!directLine.contains("#FF0000"))
        #expect(directLine.contains("stroke=\"#000000\""))

        // Minimal connector with neither p:style nor a:ln still draws default stroke.
        let (slide3, idx3) = try addBlankSlide(to: deck)
        try appendShapeTreeElement("""
        <p:cxnSp>
          <p:nvCxnSpPr>
            <p:cNvPr id="53" name="Minimal Connector"/>
            <p:cNvCxnSpPr/>
            <p:nvPr/>
          </p:nvCxnSpPr>
          <p:spPr>
            <a:xfrm><a:off x="100000" y="400000"/><a:ext cx="600000" cy="0"/></a:xfrm>
            <a:prstGeom prst="line"><a:avLst/></a:prstGeom>
          </p:spPr>
        </p:cxnSp>
        """, to: slide3)
        let minimal = try deck.renderSVG(slideAt: idx3)
        #expect(minimal.contains("<line "))
    }

    @Test func connectorCompoundStrokeRecordsUnsupportedBorderDiagnostic() throws {
        let deck = try Presentation()
        let (slide, idx1) = try addBlankSlide(to: deck)
        try appendShapeTreeElement("""
        <p:cxnSp>
          <p:nvCxnSpPr>
            <p:cNvPr id="54" name="Compound Connector"/>
            <p:cNvCxnSpPr/>
            <p:nvPr/>
          </p:nvCxnSpPr>
          <p:spPr>
            <a:xfrm><a:off x="100000" y="200000"/><a:ext cx="600000" cy="0"/></a:xfrm>
            <a:prstGeom prst="line"><a:avLst/></a:prstGeom>
            <a:ln w="38100" cmpd="dbl"><a:solidFill><a:srgbClr val="112233"/></a:solidFill></a:ln>
          </p:spPr>
        </p:cxnSp>
        """, to: slide)

        let result = try deck.renderSVGReportingProblems(slideAt: idx1)
        #expect(result.problems.fidelityIssues.contains {
            $0.code == .unsupportedBorder && $0.impact == .approximation
        })

        // Single stroke must not emit unsupportedBorder.
        let (singleSlide, idx2) = try addBlankSlide(to: deck)
        try appendShapeTreeElement("""
        <p:cxnSp>
          <p:nvCxnSpPr>
            <p:cNvPr id="55" name="Single Connector"/>
            <p:cNvCxnSpPr/>
            <p:nvPr/>
          </p:nvCxnSpPr>
          <p:spPr>
            <a:xfrm><a:off x="100000" y="200000"/><a:ext cx="600000" cy="0"/></a:xfrm>
            <a:prstGeom prst="line"><a:avLst/></a:prstGeom>
            <a:ln w="38100" cmpd="sng"><a:solidFill><a:srgbClr val="112233"/></a:solidFill></a:ln>
          </p:spPr>
        </p:cxnSp>
        """, to: singleSlide)
        let singleResult = try deck.renderSVGReportingProblems(slideAt: idx2)
        #expect(!singleResult.problems.fidelityIssues.contains { $0.code == .unsupportedBorder })
    }

    @Test func customGeometryAndGeneratedPresetPaintInLocalCoordinates() throws {
        let deck = try Presentation()
        let (slide, idx1) = try addBlankSlide(to: deck)

        let freeform = FreeformPath(
            commands: [
                .moveTo(x: EMU(0), y: EMU(0)),
                .lineTo(x: EMU(1000), y: EMU(0)),
                .lineTo(x: EMU(1000), y: EMU(500)),
                .close,
            ],
            coordinateSize: (width: EMU(1000), height: EMU(500))
        )

        _ = try slide.shapes.addFreeform(
            Rect(x: EMU(2_000_000), y: EMU(1_500_000), width: EMU(1_000_000), height: EMU(500_000)),
            path: freeform,
            fill: .gradient(GradientFill(
                stops: [
                    GradientStop(position: 0, color: Color(red: 0xFF, green: 0, blue: 0)),
                    GradientStop(position: 1, color: Color(red: 0, green: 0, blue: 0xFF)),
                ],
                angleDegrees: 0
            ))
        )

        _ = try slide.shapes.addFreeform(
            Rect(x: EMU(4_000_000), y: EMU(2_000_000), width: EMU(800_000), height: EMU(400_000)),
            path: freeform,
            fill: .image(Self.minimalPNG, .stretch)
        )

        let svg = try deck.renderSVG(slideAt: idx1)
        // Custom geometry renders inside <g transform="translate(2000000 1500000)">,
        // so its linear gradient must be in local (0..1000000, 0..500000) coordinates.
        #expect(svg.contains("translate(2000000 1500000)"))
        #expect(svg.contains("x1=\"0.0\" y1=\"250000.0\" x2=\"1000000.0\" y2=\"250000.0\""))
        #expect(!svg.contains("x1=\"2000000.0\""))

        // Image fill pattern on translated custom geometry must also start at local (0, 0).
        #expect(svg.contains("translate(4000000 2000000)"))
        #expect(svg.contains("patternUnits=\"userSpaceOnUse\" x=\"0\" y=\"0\" width=\"800000\" height=\"400000\""))
        #expect(!svg.contains("patternUnits=\"userSpaceOnUse\" x=\"4000000\""))

        // Generated preset shape (cloud) also translates locally via SVGCustomGeometry.render.
        let (slide2, idx2) = try addBlankSlide(to: deck)
        try appendShapeTreeElement("""
        <p:sp>
          <p:nvSpPr><p:cNvPr id="60" name="Cloud"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr>
          <p:spPr>
            <a:xfrm><a:off x="3000000" y="1000000"/><a:ext cx="800000" cy="400000"/></a:xfrm>
            <a:prstGeom prst="cloud"><a:avLst/></a:prstGeom>
            <a:gradFill>
              <a:gsLst>
                <a:gs pos="0"><a:srgbClr val="00AA00"/></a:gs>
                <a:gs pos="100000"><a:srgbClr val="0000AA"/></a:gs>
              </a:gsLst>
              <a:lin ang="0" scaled="0"/>
            </a:gradFill>
          </p:spPr>
          <p:txBody><a:bodyPr/><a:lstStyle/><a:p><a:r><a:t>Hi</a:t></a:r></a:p></p:txBody>
        </p:sp>
        """, to: slide2)
        let svg2 = try deck.renderSVG(slideAt: idx2)
        #expect(svg2.contains("translate(3000000 1000000)"))
        #expect(svg2.contains("x1=\"0.0\" y1=\"200000.0\" x2=\"800000.0\" y2=\"200000.0\""))
        #expect(!svg2.contains("x1=\"3000000.0\""))
        #expect(svg2.contains(">Hi</"))
    }

    @Test func tableGradientUsesUserSpaceOnUseMatchingGradientVector() throws {
        let deck = try Presentation()
        let (slide, idx) = try addBlankSlide(to: deck)
        let table = try slide.shapes.addTable(
            rows: 1,
            columns: 1,
            frame: Rect(x: EMU(500_000), y: EMU(400_000), width: EMU(4_000_000), height: EMU(1_000_000))
        )
        let cellPr = try table.cell(0, 0).tcPr
        let grad = try XML.parse(Data("""
        <a:gradFill xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
          <a:gsLst>
            <a:gs pos="0"><a:srgbClr val="FF0000"/></a:gs>
            <a:gs pos="100000"><a:srgbClr val="0000FF"/></a:gs>
          </a:gsLst>
          <a:lin ang="2700000" scaled="0"/>
        </a:gradFill>
        """.utf8))
        cellPr.appendElement(grad)
        slide.part.markDirty()

        let svg = try deck.renderSVG(slideAt: idx)
        let expected = SVGPaint.gradientVector(grad.firstChild(named: "a:lin"), frame: (500_000, 400_000, 4_000_000, 1_000_000))
        #expect(svg.contains("gradientUnits=\"userSpaceOnUse\" x1=\"\(expected.0)\" y1=\"\(expected.1)\" x2=\"\(expected.2)\" y2=\"\(expected.3)\""))
    }

    @Test func arrowheadMarkersEmitPreserveAspectRatioNone() throws {
        let deck = try Presentation()
        let (slide, idx) = try addBlankSlide(to: deck)
        try appendShapeTreeElement("""
        <p:cxnSp>
          <p:nvCxnSpPr>
            <p:cNvPr id="70" name="Asymmetric Arrow"/>
            <p:cNvCxnSpPr/>
            <p:nvPr/>
          </p:nvCxnSpPr>
          <p:spPr>
            <a:xfrm><a:off x="100000" y="100000"/><a:ext cx="600000" cy="0"/></a:xfrm>
            <a:prstGeom prst="line"><a:avLst/></a:prstGeom>
            <a:ln w="25400">
              <a:solidFill><a:srgbClr val="224466"/></a:solidFill>
              <a:tailEnd type="triangle" w="sm" len="lg"/>
            </a:ln>
          </p:spPr>
        </p:cxnSp>
        """, to: slide)

        let svg = try deck.renderSVG(slideAt: idx)
        #expect(svg.contains("viewBox=\"0 0 10 10\" preserveAspectRatio=\"none\""))
        #expect(svg.contains("markerWidth=\"5\" markerHeight=\"2\""))
    }
}
