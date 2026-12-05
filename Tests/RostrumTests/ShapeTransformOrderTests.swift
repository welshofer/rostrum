import Foundation
import Testing
@testable import Rostrum

@Suite("ShapeTransform ECMA-376 child ordering")
struct ShapeTransformOrderTests {
    private func childNames(_ element: XML.Element) -> [String] {
        element.childElements.map(\.name)
    }

    @Test func mutableElementInsertsTransformsBeforeAllSchemaFollowers() throws {
        // 1. p:sp with p:spPr containing only a:solidFill and a:effectDag -> a:xfrm must precede a:solidFill.
        let sp = try XML.parse(Data("""
        <p:sp xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
          <p:nvSpPr><p:cNvPr id="1" name="S"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr>
          <p:spPr><a:solidFill><a:srgbClr val="112233"/></a:solidFill><a:effectDag/></p:spPr>
        </p:sp>
        """.utf8))
        let spXfrm = try #require(ShapeTransform.mutableElement(of: sp))
        let spPr = try #require(sp.firstChild(named: "p:spPr"))
        #expect(spPr.childElements.first === spXfrm)
        #expect(childNames(spPr) == ["a:xfrm", "a:solidFill", "a:effectDag"])

        // 2. p:sp missing p:spPr but carrying p:extLst -> p:spPr must precede p:extLst.
        let spWithExt = try XML.parse(Data("""
        <p:sp xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">
          <p:nvSpPr><p:cNvPr id="2" name="S2"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr>
          <p:extLst/>
        </p:sp>
        """.utf8))
        _ = try #require(ShapeTransform.mutableElement(of: spWithExt))
        #expect(childNames(spWithExt) == ["p:nvSpPr", "p:spPr", "p:extLst"])

        // 3. p:grpSp with p:grpSpPr containing a:solidFill and a:scene3d -> a:xfrm must precede a:solidFill.
        let grp = try XML.parse(Data("""
        <p:grpSp xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
          <p:nvGrpSpPr><p:cNvPr id="3" name="G"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>
          <p:grpSpPr><a:solidFill><a:srgbClr val="AABBCC"/></a:solidFill><a:scene3d/></p:grpSpPr>
        </p:grpSp>
        """.utf8))
        let grpXfrm = try #require(ShapeTransform.mutableElement(of: grp))
        let grpPr = try #require(grp.firstChild(named: "p:grpSpPr"))
        #expect(grpPr.childElements.first === grpXfrm)
        #expect(childNames(grpPr) == ["a:xfrm", "a:solidFill", "a:scene3d"])

        // 4. p:grpSp missing p:grpSpPr but carrying p:contentPart -> p:grpSpPr must precede p:contentPart.
        let grpContent = try XML.parse(Data("""
        <p:grpSp xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">
          <p:nvGrpSpPr><p:cNvPr id="4" name="G2"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>
          <p:contentPart/>
        </p:grpSp>
        """.utf8))
        _ = try #require(ShapeTransform.mutableElement(of: grpContent))
        #expect(childNames(grpContent) == ["p:nvGrpSpPr", "p:grpSpPr", "p:contentPart"])

        // 5. p:graphicFrame missing p:xfrm and a:graphic but carrying p:extLst -> p:xfrm must precede p:extLst.
        let gf = try XML.parse(Data("""
        <p:graphicFrame xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">
          <p:nvGraphicFramePr><p:cNvPr id="5" name="GF"/><p:cNvGraphicFramePr/><p:nvPr/></p:nvGraphicFramePr>
          <p:extLst/>
        </p:graphicFrame>
        """.utf8))
        _ = try #require(ShapeTransform.mutableElement(of: gf))
        #expect(childNames(gf) == ["p:nvGraphicFramePr", "p:xfrm", "p:extLst"])

        // 6. mutableShapeProperties inserts p:spPr before p:extLst on p:pic.
        let pic = try XML.parse(Data("""
        <p:pic xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">
          <p:nvPicPr><p:cNvPr id="6" name="P"/><p:cNvPicPr/><p:nvPr/></p:nvPicPr>
          <p:blipFill/>
          <p:extLst/>
        </p:pic>
        """.utf8))
        _ = try #require(ShapeTransform.mutableShapeProperties(of: pic))
        #expect(childNames(pic) == ["p:nvPicPr", "p:blipFill", "p:spPr", "p:extLst"])
    }
}
