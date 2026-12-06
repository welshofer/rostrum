import Foundation
import Testing
@testable import LecternCore

@Suite struct SlidePreviewGeometryTests {
    @Test(arguments: [(16.0, 9.0), (4.0, 3.0), (9.0, 16.0)])
    func dimensionsSurviveSVGAndPlaceholder(_ dimensions: (Double, Double)) {
        let (width, height) = dimensions
        let geometry = SlidePreviewGeometry(svg: "<svg viewBox='0 0 \(width) \(height)'><rect/></svg>")
        #expect(geometry.aspectRatio == width / height)
        let size = geometry.fitted(toWidth: 640)
        #expect(abs(size.height - 640 * height / width) < 0.001)
        let failed = SlidePreviewRecord(number: 2, title: "", svg: nil, geometry: geometry)
        #expect(abs(SlidePreviewGeometry(svg: failed.displaySVG).aspectRatio - geometry.aspectRatio) < 0.001)
    }

    @Test func malformedDimensionsUseSafeFallback() {
        for svg in ["", "<svg viewBox='0 0 0 3'/>", "<svg viewBox='0 0 nan 4'/>", "<svg viewBox='0 bad 0 4 3'/>", "<svg width='-1' height='2'/>", "<not-svg width='4' height='3'/>"] {
            #expect(SlidePreviewGeometry(svg: svg) == .widescreen)
        }
        #expect(SlidePreviewGeometry(svg: "<svg width='640px' height='480px'/>").aspectRatio == 4.0 / 3)
        #expect(SlidePreviewGeometry(svg: "<svg viewBox='1,2,4,3'/>").aspectRatio == 4.0 / 3)
    }

    @Test func allocationIsBoundedWithoutChangingAspectRatio() {
        let size = SlidePreviewGeometry(width: 1, height: 100).fitted(toWidth: 10000)
        #expect(size.height == 4096)
        #expect(size.width <= 4096)
        #expect(size.aspectRatio == 0.01)
    }

    @Test func prefixedSVGCSSUnitsLongPreambleAndExtremeAspectRatio() {
        // 1. Prefixed <svg:svg> and CSS length units (in, pt, cm, mm, pc, px).
        let inches = SlidePreviewGeometry(svg: "<svg:svg xmlns:svg='http://www.w3.org/2000/svg' width='10in' height='7.5in'/>")
        #expect(abs(inches.width - 960) < 0.001)
        #expect(abs(inches.height - 720) < 0.001)

        let points = SlidePreviewGeometry(svg: "<svg width='72pt' height='36pt'/>")
        #expect(abs(points.width - 96) < 0.001 && abs(points.height - 48) < 0.001)

        let cm = SlidePreviewGeometry(svg: "<svg width='2.54cm' height='5.08cm'/>")
        #expect(abs(cm.width - 96) < 0.001 && abs(cm.height - 192) < 0.001)

        let mm = SlidePreviewGeometry(svg: "<svg width='25.4mm' height='12.7mm'/>")
        #expect(abs(mm.width - 96) < 0.001 && abs(mm.height - 48) < 0.001)

        let pc = SlidePreviewGeometry(svg: "<svg width='6pc' height='3pc'/>")
        #expect(abs(pc.width - 96) < 0.001 && abs(pc.height - 48) < 0.001)

        // Percentages and invalid units still fall back to widescreen.
        #expect(SlidePreviewGeometry(svg: "<svg width='100%' height='100%'/>") == .widescreen)
        #expect(SlidePreviewGeometry(svg: "<:svg width='10in' height='7.5in'/>") == .widescreen)

        // 2. Preamble comment > 4096 bytes before <svg> is still parsed cleanly.
        let preamble = "<!-- " + String(repeating: "a", count: 5_000) + " -->"
        let delayed = SlidePreviewGeometry(svg: "\(preamble)<svg viewBox='0 0 400 300'/>")
        #expect(abs(delayed.aspectRatio - (4.0 / 3.0)) < 0.001)

        // 3. Extreme aspect ratios always clamp both fitted width and height >= 1.
        let ultraWide = SlidePreviewGeometry(width: 10_000, height: 1).fitted(toWidth: 640)
        #expect(ultraWide.width >= 1 && ultraWide.height >= 1)
        #expect(ultraWide.width <= 4096 && ultraWide.height <= 4096)

        let ultraTall = SlidePreviewGeometry(width: 1, height: 10_000).fitted(toWidth: 640, maximumDimension: 4096)
        #expect(ultraTall.width >= 1 && ultraTall.height >= 1)
        #expect(ultraTall.width <= 4096 && ultraTall.height <= 4096)
    }
}
