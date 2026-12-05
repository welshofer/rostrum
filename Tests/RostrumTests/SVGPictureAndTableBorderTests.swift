import Foundation
import Testing
@testable import Rostrum

@Suite("SVGRenderer picture effects/crops/placeholders and table dash borders")
struct SVGPictureAndTableBorderTests {
    private static let minimalPNG = Data(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
    )!

    private func embedPictureRel(in slide: Slide, deck: Presentation) -> String {
        let uri = PackURI("/ppt/media/loop14_test_\(UUID().uuidString.prefix(8)).png")
        let part = deck.package.addPart(uri: uri, contentType: "image/png", blob: Self.minimalPNG)
        return slide.part.rels.add(type: RelType.image, target: slide.part.uri.relativeReference(to: part.uri))
    }

    @Test func pictureRendersCustomCropGeneratedPresetLocalPaintBoxThemeLineAndEffects() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        let rId = embedPictureRel(in: slide, deck: deck)
        let spTree = try slide.spTree()

        // 1. Picture with a:custGeom diamond crop, p:style/a:lnRef, and direct a:outerShdw + a:glow.
        let customPic = try XML.parse(Data("""
        <p:pic xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"
               xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"
               xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <p:nvPicPr><p:cNvPr id="50" name="CustomCropPic"/><p:cNvPicPr/><p:nvPr/></p:nvPicPr>
          <p:blipFill><a:blip r:embed="\(rId)"/><a:stretch><a:fillRect/></a:stretch></p:blipFill>
          <p:spPr>
            <a:xfrm><a:off x="2000000" y="1000000"/><a:ext cx="1000000" cy="600000"/></a:xfrm>
            <a:custGeom>
              <a:avLst/><a:gdLst/>
              <a:pathLst>
                <a:path w="100" h="100">
                  <a:moveTo><a:pt x="50" y="0"/></a:moveTo>
                  <a:lnTo><a:pt x="100" y="50"/></a:lnTo>
                  <a:lnTo><a:pt x="50" y="100"/></a:lnTo>
                  <a:lnTo><a:pt x="0" y="50"/></a:lnTo>
                  <a:close/>
                </a:path>
              </a:pathLst>
            </a:custGeom>
            <a:effectLst>
              <a:glow rad="63500"><a:srgbClr val="00B0F0"><a:alpha val="40000"/></a:srgbClr></a:glow>
              <a:outerShdw blurRad="40000" dist="20000" dir="2700000"><a:srgbClr val="000000"><a:alpha val="50000"/></a:srgbClr></a:outerShdw>
            </a:effectLst>
          </p:spPr>
          <p:style>
            <a:lnRef idx="1"><a:srgbClr val="CC3300"/></a:lnRef>
            <a:fillRef idx="0"><a:scrgbClr r="0" g="0" b="0"/></a:fillRef>
            <a:effectRef idx="0"><a:scrgbClr r="0" g="0" b="0"/></a:effectRef>
            <a:fontRef idx="minor"><a:schemeClr val="tx1"/></a:fontRef>
          </p:style>
        </p:pic>
        """.utf8))
        spTree.appendElement(customPic)

        // 2. Picture cropped to a generated preset (cloud) at non-zero (x, y) must use local pattern x="0" y="0".
        let cloudPic = try XML.parse(Data("""
        <p:pic xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"
               xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"
               xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <p:nvPicPr><p:cNvPr id="51" name="CloudPic"/><p:cNvPicPr/><p:nvPr/></p:nvPicPr>
          <p:blipFill><a:blip r:embed="\(rId)"/><a:stretch><a:fillRect/></a:stretch></p:blipFill>
          <p:spPr>
            <a:xfrm><a:off x="4000000" y="1500000"/><a:ext cx="800000" cy="400000"/></a:xfrm>
            <a:prstGeom prst="cloud"><a:avLst/></a:prstGeom>
          </p:spPr>
        </p:pic>
        """.utf8))
        spTree.appendElement(cloudPic)
        slide.part.markDirty()

        let result = try deck.renderSVGReportingProblems(slideAt: 0)
        // Custom geometry diamond path inside translate(2000000 1000000) with local pattern (0, 0).
        #expect(result.svg.contains("translate(2000000 1000000)"))
        #expect(result.svg.contains("M500000 0 L1000000 300000 L500000 600000 L0 300000 Z"))
        #expect(result.svg.contains("patternUnits=\"userSpaceOnUse\" x=\"0\" y=\"0\" width=\"1000000\" height=\"600000\""))
        // Theme p:style/a:lnRef stroke rendered (#CC3300).
        #expect(result.svg.contains("stroke=\"#CC3300\""))
        // Picture effects rendered as SVG filters and downgraded from omission to approximation.
        #expect(result.svg.contains("flood-color=\"#00B0F0\""))
        #expect(result.svg.contains("feGaussianBlur"))
        #expect(result.problems.fidelityIssues.contains { $0.code == .omittedEffect && $0.impact == .approximation })
        #expect(!result.problems.fidelityIssues.contains { $0.code == .omittedEffect && $0.impact == .omission })
        // Cloud-cropped picture uses local pattern (0, 0) rather than global x="4000000".
        #expect(result.svg.contains("translate(4000000 1500000)"))
        #expect(result.svg.contains("patternUnits=\"userSpaceOnUse\" x=\"0\" y=\"0\" width=\"800000\" height=\"400000\""))
        #expect(!result.svg.contains("patternUnits=\"userSpaceOnUse\" x=\"4000000\""))
    }

    @Test func picturePlaceholderInheritsFrameFromLayout() throws {
        let deck = try Presentation()
        let layout = deck.layouts[0]
        let layoutSpTree = try #require(Slide.existingSpTree(of: layout.part))
        let phShape = try XML.parse(Data("""
        <p:sp xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"
              xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
          <p:nvSpPr>
            <p:cNvPr id="77" name="PicPlaceholder"/>
            <p:cNvSpPr/>
            <p:nvPr><p:ph type="pic" idx="42"/></p:nvPr>
          </p:nvSpPr>
          <p:spPr>
            <a:xfrm><a:off x="914400" y="914400"/><a:ext cx="1828800" cy="914400"/></a:xfrm>
            <a:prstGeom prst="rect"><a:avLst/></a:prstGeom>
          </p:spPr>
        </p:sp>
        """.utf8))
        layoutSpTree.appendElement(phShape)
        layout.part.markDirty()

        let slide = try deck.slides.add(clonedFrom: layout)
        let idx = deck.slides.count - 1
        let rId = embedPictureRel(in: slide, deck: deck)
        let slideSpTree = try slide.spTree()
        // Remove cloned sp placeholder and insert a p:pic bound to idx="42" with no explicit a:xfrm.
        slideSpTree.children.removeAll { node in
            if case .element(let el) = node { return Placeholders.phElement(of: el)?[attribute: "idx"] == "42" }
            return false
        }
        let picPh = try XML.parse(Data("""
        <p:pic xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"
               xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"
               xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <p:nvPicPr>
            <p:cNvPr id="78" name="BoundPicture"/>
            <p:cNvPicPr/>
            <p:nvPr><p:ph type="pic" idx="42"/></p:nvPr>
          </p:nvPicPr>
          <p:blipFill><a:blip r:embed="\(rId)"/><a:stretch><a:fillRect/></a:stretch></p:blipFill>
          <p:spPr><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr>
        </p:pic>
        """.utf8))
        slideSpTree.appendElement(picPh)
        slide.part.markDirty()

        let result = try deck.renderSVGReportingProblems(slideAt: idx)
        #expect(result.problems.unsupportedContent.isEmpty)
        #expect(result.svg.contains("x=\"914400\" y=\"914400\" width=\"1828800\" height=\"914400\""))
    }

    @Test func tableBorderRendersLongDashDotAndSysDashDotDotPatterns() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        let table = try slide.shapes.addTable(
            rows: 1,
            columns: 1,
            frame: Rect(x: .inches(1), y: .inches(1), width: .inches(4), height: .inches(2))
        )
        table.clearBuiltInStyle()
        let tcPr = try table.cell(0, 0).tcPr
        let borders = [
            ("a:lnT", "lgDashDot", "101600 38100 12700 38100"),
            ("a:lnB", "lgDashDotDot", "101600 38100 12700 38100 12700 38100"),
            ("a:lnL", "sysDashDotDot", "38100 12700 12700 12700 12700 12700"),
        ]
        for (tag, dash, _) in borders {
            tcPr.appendElement(try XML.parse(Data("""
            <\(tag) xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" w="12700">
              <a:solidFill><a:srgbClr val="112233"/></a:solidFill>
              <a:prstDash val="\(dash)"/>
            </\(tag)>
            """.utf8)))
        }
        slide.part.markDirty()

        let svg = try deck.renderSVG(slideAt: 0)
        for (_, _, expectedDashArray) in borders {
            #expect(svg.contains("stroke-dasharray=\"\(expectedDashArray)\""))
        }
    }
}
