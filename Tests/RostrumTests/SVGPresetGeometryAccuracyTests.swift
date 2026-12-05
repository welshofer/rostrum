import Foundation
import Testing
@testable import Rostrum

@Suite("SVGPresetGeometry leftUpArrow, pieWedge, and 360-degree arc accuracy")
struct SVGPresetGeometryAccuracyTests {
    private func parsePolygonPoints(_ svg: String) throws -> [(Double, Double)] {
        let marker = "points=\""
        let start = try #require(svg.range(of: marker)).upperBound
        let end = try #require(svg[start...].firstIndex(of: "\""))
        return svg[start..<end].split(separator: " ").compactMap { pair in
            let parts = pair.split(separator: ",")
            guard parts.count == 2, let x = Double(parts[0]), let y = Double(parts[1]) else { return nil }
            return (x, y)
        }
    }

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

    @Test func leftUpArrowPointsLeftAndUpWithAdjustments() throws {
        // frame: x=100, y=200, w=1000, h=800 -> ss = 800, default headLen=200, headHalf=200, shaftHalf=100
        let svg = SVGPresetGeometry.render("leftUpArrow", adjustments: nil, frame: (100, 200, 1000, 800), fill: "#112233", stroke: "")
        let pts = try parsePolygonPoints(svg)
        #expect(pts.count == 12)
        // Left arrow tip at left edge (x = 100) in lower half (y = 200 + 800 - 200 = 800).
        #expect(pts.contains { abs($0.0 - 100) < 1e-6 && abs($0.1 - 800) < 1e-6 })
        // Up arrow tip at top edge (y = 200) on right side (x = 100 + 1000 - 200 = 900).
        #expect(pts.contains { abs($0.0 - 900) < 1e-6 && abs($0.1 - 200) < 1e-6 })
        // Right wing of up arrow at right edge (x = 1100) in upper half (y = 200 + 200 = 400).
        #expect(pts.contains { abs($0.0 - 1100) < 1e-6 && abs($0.1 - 400) < 1e-6 })
        // Must NOT point right at (1100, 800).
        #expect(!pts.contains { abs($0.0 - 1100) < 1e-6 && abs($0.1 - 800) < 1e-6 })
        // Every vertex stays inside the bounding box.
        #expect(pts.allSatisfy { $0.0 >= 100 - 1e-6 && $0.0 <= 1100 + 1e-6 && $0.1 >= 200 - 1e-6 && $0.1 <= 1000 + 1e-6 })

        // Custom adjustments modify geometry while staying inside bounds.
        let customAdj = makeAdjustments([("adj1", "val 10000"), ("adj2", "val 20000"), ("adj3", "val 30000")])
        let customSVG = SVGPresetGeometry.render("leftUpArrow", adjustments: customAdj, frame: (100, 200, 1000, 800), fill: "#112233", stroke: "")
        let customPts = try parsePolygonPoints(customSVG)
        #expect(customSVG != svg)
        #expect(customPts.allSatisfy { $0.0 >= 100 - 1e-6 && $0.0 <= 1100 + 1e-6 && $0.1 >= 200 - 1e-6 && $0.1 <= 1000 + 1e-6 })
    }

    @Test func pieWedgeFillsFullBoundingBoxQuarterEllipse() throws {
        let svg = SVGPresetGeometry.render("pieWedge", adjustments: nil, frame: (100, 200, 400, 300), fill: "#224466", stroke: "")
        let d = try parsePathD(svg)
        // Full-box quarter ellipse centered at (500, 500) with radii (400, 300): (100, 500) -> (500, 200) -> (500, 500) Z.
        #expect(d == "M100 500 A400 300 0 0 1 500 200 L500 500 Z")
        #expect(!d.contains("A200 150"))

        // Zero dimension falls back to rect.
        let zeroSVG = SVGPresetGeometry.render("pieWedge", adjustments: nil, frame: (100, 200, 0, 300), fill: "#224466", stroke: "")
        #expect(zeroSVG.hasPrefix("<rect "))
    }

    @Test func fullCirclePieChordAndBlockArcEmitMultiSegmentNonDegenerateArcs() throws {
        let fullZero = makeAdjustments([("adj1", "val 0"), ("adj2", "val 0")])
        let fullNinety = makeAdjustments([("adj1", "val 5400000"), ("adj2", "val 5400000")])

        for adj in [fullZero, fullNinety] {
            // 1. 360-degree chord: 4 clockwise 90-degree arcs around full ellipse.
            let chordD = try parsePathD(SVGPresetGeometry.render("chord", adjustments: adj, frame: (0, 0, 200, 100), fill: "#AA0000", stroke: ""))
            let chordArcs = chordD.components(separatedBy: " A").dropFirst()
            #expect(chordArcs.count == 4)
            #expect(chordArcs.allSatisfy { $0.contains("100 50 0 0 1 ") })

            // 2. 360-degree pie: center -> start -> 4 clockwise 90-degree arcs -> Z.
            let pieD = try parsePathD(SVGPresetGeometry.render("pie", adjustments: adj, frame: (0, 0, 200, 100), fill: "#00AA00", stroke: ""))
            let pieArcs = pieD.components(separatedBy: " A").dropFirst()
            #expect(pieD.hasPrefix("M100 50 L"))
            #expect(pieArcs.count == 4)
            #expect(pieArcs.allSatisfy { $0.contains("100 50 0 0 1 ") })

            // 3. 360-degree blockArc: 4 outer clockwise arcs + 4 inner counter-clockwise arcs.
            let blockD = try parsePathD(SVGPresetGeometry.render("blockArc", adjustments: adj, frame: (0, 0, 200, 100), fill: "#0000AA", stroke: ""))
            let blockArcs = blockD.components(separatedBy: " A").dropFirst()
            #expect(blockArcs.count == 8)
            #expect(blockArcs.prefix(4).allSatisfy { $0.contains("100 50 0 0 1 ") })
            #expect(blockArcs.suffix(4).allSatisfy { $0.contains("50 25 0 0 0 ") })
        }

        // Verify partial sweeps keep expected endpoints (default pie: 0..270 deg -> 3 quadrant arcs ending at (100, 0)).
        let defaultPieD = try parsePathD(SVGPresetGeometry.render("pie", adjustments: nil, frame: (0, 0, 200, 100), fill: "#00AA00", stroke: ""))
        #expect(defaultPieD.components(separatedBy: " A").dropFirst().count == 3)
        #expect(defaultPieD.hasSuffix("100 0 Z"))

        // Default blockArc: 180..0 deg -> 2 outer + 2 inner arcs.
        let defaultBlockD = try parsePathD(SVGPresetGeometry.render("blockArc", adjustments: nil, frame: (0, 0, 200, 100), fill: "#0000AA", stroke: ""))
        #expect(defaultBlockD.components(separatedBy: " A").dropFirst().count == 4)
    }
}
