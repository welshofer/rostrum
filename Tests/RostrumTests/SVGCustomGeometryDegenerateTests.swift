import Foundation
import Testing
@testable import Rostrum

@Suite("SVGCustomGeometry degenerate horizontal/vertical paths")
struct SVGCustomGeometryDegenerateTests {
    private func parse(_ xml: String) throws -> XML.Element {
        try XML.parse(Data(xml.utf8))
    }

    @Test func horizontalAndVerticalImplicitPathsResolveCleanly() throws {
        let horizontal = try parse("""
        <a:custGeom xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
          <a:pathLst>
            <a:path>
              <a:moveTo><a:pt x="0" y="0"/></a:moveTo>
              <a:lnTo><a:pt x="1000000" y="0"/></a:lnTo>
            </a:path>
          </a:pathLst>
        </a:custGeom>
        """)
        let hPaths = try #require(SVGCustomGeometry.paths(horizontal, width: 1_000_000, height: 0))
        #expect(hPaths.count == 1)
        #expect(hPaths[0].data == "M0 0 L1000000 0")

        let vertical = try parse("""
        <a:custGeom xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
          <a:pathLst>
            <a:path>
              <a:moveTo><a:pt x="0" y="0"/></a:moveTo>
              <a:lnTo><a:pt x="0" y="1000000"/></a:lnTo>
            </a:path>
          </a:pathLst>
        </a:custGeom>
        """)
        let vPaths = try #require(SVGCustomGeometry.paths(vertical, width: 0, height: 1_000_000))
        #expect(vPaths.count == 1)
        #expect(vPaths[0].data == "M0 0 L0 1000000")

        // Explicit w/h scaling on a degenerate shape box remains valid for line commands.
        let explicitVertical = try parse("""
        <a:custGeom xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
          <a:pathLst>
            <a:path w="100" h="100">
              <a:moveTo><a:pt x="50" y="0"/></a:moveTo>
              <a:lnTo><a:pt x="50" y="100"/></a:lnTo>
            </a:path>
          </a:pathLst>
        </a:custGeom>
        """)
        let evPaths = try #require(SVGCustomGeometry.paths(explicitVertical, width: 0, height: 500))
        #expect(evPaths[0].data == "M0 0 L0 500")

        let partialExplicit = try parse("""
        <a:custGeom xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
          <a:pathLst>
            <a:path w="100">
              <a:moveTo><a:pt x="0" y="0"/></a:moveTo>
              <a:lnTo><a:pt x="100" y="0"/></a:lnTo>
            </a:path>
          </a:pathLst>
        </a:custGeom>
        """)
        let pePaths = try #require(SVGCustomGeometry.paths(partialExplicit, width: 500, height: 0))
        #expect(pePaths[0].data == "M0 0 L500 0")
    }

    @Test func horizontalAndVerticalFreeformPathsRenderWithoutUnsupportedGeometryDiagnostic() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]

        let hPath = FreeformPath(commands: [
            .moveTo(x: .zero, y: .zero),
            .lineTo(x: EMU(1_000_000), y: .zero),
        ])
        _ = try slide.shapes.addFreeform(
            Rect(x: EMU(100_000), y: EMU(200_000), width: EMU(1_000_000), height: .zero),
            path: hPath,
            fill: .none,
            line: Line(color: Color(red: 0x11, green: 0x22, blue: 0x33), width: .points(2))
        )

        let vPath = FreeformPath(commands: [
            .moveTo(x: .zero, y: .zero),
            .lineTo(x: .zero, y: EMU(800_000)),
        ])
        _ = try slide.shapes.addFreeform(
            Rect(x: EMU(400_000), y: EMU(300_000), width: .zero, height: EMU(800_000)),
            path: vPath,
            fill: .none,
            line: Line(color: Color(red: 0x33, green: 0x44, blue: 0x55), width: .points(2))
        )

        let result = try deck.renderSVGReportingProblems(slideAt: 0)
        #expect(!result.problems.fidelityIssues.contains { $0.code == .unsupportedGeometry })
        #expect(result.svg.contains("d=\"M0 0 L1000000 0\""))
        #expect(result.svg.contains("d=\"M0 0 L0 800000\""))
    }

    @Test func malformedExplicitDimensionsAndZeroByZeroImplicitPathsStillFailClosed() throws {
        for attr in ["w=\"0\"", "h=\"0\"", "w=\"-10\"", "h=\"NaN\"", "w=\"inf\"", "w=\"abc\""] {
            let bad = try parse("""
            <a:custGeom xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
              <a:pathLst>
                <a:path \(attr)>
                  <a:moveTo><a:pt x="0" y="0"/></a:moveTo>
                  <a:lnTo><a:pt x="10" y="10"/></a:lnTo>
                </a:path>
              </a:pathLst>
            </a:custGeom>
            """)
            #expect(SVGCustomGeometry.paths(bad, width: 100, height: 100) == nil)
        }

        // Completely degenerate 0x0 implicit path remains rejected.
        let implicitZero = try parse("""
        <a:custGeom xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
          <a:pathLst>
            <a:path>
              <a:moveTo><a:pt x="0" y="0"/></a:moveTo>
              <a:lnTo><a:pt x="0" y="0"/></a:lnTo>
            </a:path>
          </a:pathLst>
        </a:custGeom>
        """)
        #expect(SVGCustomGeometry.paths(implicitZero, width: 0, height: 0) == nil)

        // Overflowing scale factor (width / tiny w = +inf) remains rejected.
        let hugeScale = try parse("""
        <a:custGeom xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
          <a:pathLst>
            <a:path w="1e-320" h="100">
              <a:moveTo><a:pt x="0" y="0"/></a:moveTo>
              <a:lnTo><a:pt x="1" y="1"/></a:lnTo>
            </a:path>
          </a:pathLst>
        </a:custGeom>
        """)
        #expect(SVGCustomGeometry.paths(hugeScale, width: 1e10, height: 100) == nil)

        // Collapsed zero-radius arc remains rejected.
        let collapsedArc = try parse("""
        <a:custGeom xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
          <a:pathLst>
            <a:path w="100" h="100">
              <a:moveTo><a:pt x="50" y="0"/></a:moveTo>
              <a:arcTo wR="50" hR="50" stAng="0" swAng="5400000"/>
            </a:path>
          </a:pathLst>
        </a:custGeom>
        """)
        #expect(SVGCustomGeometry.paths(collapsedArc, width: 0, height: 500) == nil)
    }
}
