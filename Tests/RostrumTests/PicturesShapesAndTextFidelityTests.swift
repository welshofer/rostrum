import Foundation
import Testing
@testable import Rostrum

@Suite struct PicturesShapesAndTextFidelityTests {

    @Test func textTabLstOrderBulletFontTxClearingBoundsAndBooleanTrue() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        let box = try slide.shapes.addTextBox(Rect(x: .inches(1), y: .inches(1), width: .inches(5), height: .inches(2)))
        let tf = try #require(box.textFrame)
        tf.text = "Hello"
        let p = try #require(tf.paragraphs.first)

        // 1. a:tabLst must be inserted BEFORE existing a:defRPr and a:extLst.
        let pPr = XML.Element("a:pPr", children: [
            .element(XML.Element("a:buFontTx")),
            .element(XML.Element("a:defRPr")),
            .element(XML.Element("a:extLst")),
        ])
        p.p.children.insert(.element(pPr), at: 0)
        p.tabStops = [TextTabStop(position: .inches(1), alignment: .left)]
        let childNamesAfterTabs = pPr.childElements.map(\.name)
        let tabIdx = try #require(childNamesAfterTabs.firstIndex(of: "a:tabLst"))
        let defRPrIdx = try #require(childNamesAfterTabs.firstIndex(of: "a:defRPr"))
        let extLstIdx = try #require(childNamesAfterTabs.firstIndex(of: "a:extLst"))
        #expect(tabIdx < defRPrIdx && defRPrIdx < extLstIdx)

        // 2. setBullet must clear a:buFontTx so a:buFontTx and a:buFont never coexist.
        p.setBullet("\u{2022}", font: "Arial")
        #expect(pPr.firstChild(named: "a:buFontTx") == nil)
        #expect(pPr.firstChild(named: "a:buFont") != nil)

        // 3. setIndentation and indentLevel must clamp to ECMA-376 bounds.
        p.setIndentation(left: EMU(-500), hanging: EMU(99_000_000))
        #expect(pPr[attribute: "marL"] == "0")
        #expect(pPr[attribute: "indent"] == "-51206400")
        p.setIndentation(left: EMU(99_000_000), hanging: EMU(Int.min))
        #expect(pPr[attribute: "marL"] == "51206400")
        #expect(pPr[attribute: "indent"] == "51206400")

        p.indentLevel = -3
        #expect(pPr[attribute: "lvl"] == nil)
        p.indentLevel = 15
        #expect(pPr[attribute: "lvl"] == "8")

        // 4. Run.bold and Run.italic must recognize xsd:boolean "true".
        let run = try #require(p.runs.first)
        let rPr = XML.Element("a:rPr", attributes: [("b", "true"), ("i", "true")])
        run.r.children.insert(.element(rPr), at: 0)
        #expect(run.bold == true)
        #expect(run.italic == true)
    }

    @Test func percentageStringParsingAcrossCropGradientAndPictureEffects() throws {
        // 1. PictureCrop.read handles %-suffixed ST_Percentage values.
        let srcRect = try XML.parse(Data("""
        <a:srcRect xmlns:a="\(MinimalTemplate.nsA)" l="25%" t="-10%" r="12.5%" b="0%"/>
        """.utf8))
        let crop = PictureCrop.read(srcRect)
        #expect(abs(crop.left - 0.25) < 1e-9)
        #expect(abs(crop.top - (-0.10)) < 1e-9)
        #expect(abs(crop.right - 0.125) < 1e-9)
        #expect(crop.bottom == 0)

        // 2. Shape.gradientFill parses %-suffixed pos, alpha, and fillToRect edges.
        let deck = try Presentation()
        let slide = try deck.slides[0]
        let shape = try slide.shapes.addShape(.rectangle, frame: Rect(x: .inches(1), y: .inches(1), width: .inches(3), height: .inches(2)), fill: .none)
        let spPr = try #require(shape.element.firstChild(named: "p:spPr"))
        spPr.removeChildren(named: "a:noFill")
        spPr.appendElement(try XML.parse(Data("""
        <a:gradFill xmlns:a="\(MinimalTemplate.nsA)">
          <a:gsLst>
            <a:gs pos="0%"><a:srgbClr val="FF0000"><a:alpha val="50%"/></a:srgbClr></a:gs>
            <a:gs pos="100%"><a:srgbClr val="0000FF"><a:alpha val="25%"/></a:srgbClr></a:gs>
          </a:gsLst>
          <a:path path="circle"><a:fillToRect l="20%" t="40%" r="60%" b="20%"/></a:path>
        </a:gradFill>
        """.utf8)))
        let grad = try #require(shape.gradientFill)
        #expect(grad.isRadial == true)
        #expect(grad.stops.count == 2)
        #expect(abs(grad.stops[0].position - 0.0) < 1e-9)
        #expect(abs(grad.stops[0].alpha - 0.5) < 1e-9)
        #expect(abs(grad.stops[1].position - 1.0) < 1e-9)
        #expect(abs(grad.stops[1].alpha - 0.25) < 1e-9)
        // fx = (0.2 + (1 - 0.6)) / 2 = 0.3; fy = (0.4 + (1 - 0.2)) / 2 = 0.6
        #expect(abs((grad.focalCenterX ?? -1) - 0.3) < 1e-9)
        #expect(abs((grad.focalCenterY ?? -1) - 0.6) < 1e-9)

        // 3. Picture opacity (including omitted amt -> 1.0), biLevelThreshold, and luminanceEffect.
        let pic = try slide.shapes.addPicture(OPCPackage.fallbackTransparentPNG,
            frame: Rect(x: .inches(1), y: .inches(1), width: .inches(2), height: .inches(2)))
        let blip = try #require(pic.element.firstChild(named: "p:blipFill")?.firstChild(named: "a:blip"))
        blip.appendElement(XML.Element("a:alphaModFix"))
        #expect(pic.opacity == 1.0)
        blip.removeChildren(named: "a:alphaModFix")
        blip.appendElement(XML.Element("a:alphaModFix", attributes: [("amt", "62.5%")]))
        #expect(abs((pic.opacity ?? -1) - 0.625) < 1e-9)
        blip.removeChildren(named: "a:alphaModFix")
        blip.appendElement(XML.Element("a:alphaModFix", attributes: [("amt", "150%")]))
        #expect(pic.opacity == nil)

        blip.appendElement(XML.Element("a:biLevel", attributes: [("thresh", "45%")]))
        #expect(abs((pic.biLevelThreshold ?? -1) - 0.45) < 1e-9)

        blip.appendElement(XML.Element("a:lum", attributes: [("bright", "-25%"), ("contrast", "30%")]))
        let lum = try #require(pic.luminanceEffect)
        #expect(abs(lum.brightness - (-0.25)) < 1e-9)
        #expect(abs(lum.contrast - 0.30) < 1e-9)
    }

    @Test func externalRelationshipsNeverResolveAsLocalPartsAndGroupFlipTrueAndSetAdjustmentAndMcGroupProps() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]

        // 1. External relationships on Picture (imagePart + svgPart), ChartFrame, DiagramFrame must return nil part.
        let pic = try slide.shapes.addPicture(OPCPackage.fallbackTransparentPNG,
            frame: Rect(x: .inches(1), y: .inches(1), width: .inches(1), height: .inches(1)))
        let extPicRel = slide.part.rels.add(type: RelType.image, target: "../media/image1.png", isExternal: true)
        let blip = try #require(pic.element.firstChild(named: "p:blipFill")?.firstChild(named: "a:blip"))
        blip[attribute: "r:embed"] = extPicRel
        #expect(pic.imagePart == nil)
        let svgExt = XML.Element("a:ext", attributes: [("uri", "{96DAC541-7B7A-43D3-8B79-37D633B846F1}")], children: [
            .element(XML.Element("asvg:svgBlip", attributes: [
                ("xmlns:asvg", "http://schemas.microsoft.com/office/drawing/2016/SVG/main"),
                ("r:embed", extPicRel),
            ]))
        ])
        blip.getOrAddChild("a:extLst").appendElement(svgExt)
        #expect(pic.svgPart == nil)

        // ChartFrame external rel
        _ = try slide.shapes.addChart(.barClustered,
            data: ChartData(categories: ["A"], series: [.init(name: "S", values: [1])]),
            frame: Rect(x: .inches(1), y: .inches(1), width: .inches(4), height: .inches(3)))
        let chartFrame = try #require(slide.shapes.all.compactMap { $0 as? ChartFrame }.first)
        let extChartRel = slide.part.rels.add(type: RelType.chart, target: "../charts/chart1.xml", isExternal: true)
        chartFrame.graphicData?.firstChild(named: "c:chart")?[attribute: "r:id"] = extChartRel
        #expect(chartFrame.chartPart == nil)

        // DiagramFrame external rel
        let diagShape = try slide.shapes.addSmartArt(items: ["One"],
            frame: Rect(x: .inches(1), y: .inches(1), width: .inches(3), height: .inches(2)))
        let diagFrame = try #require(diagShape as? DiagramFrame)
        let extDiagRel = slide.part.rels.add(type: SmartArt.dataRelType, target: "../diagrams/data1.xml", isExternal: true)
        diagFrame.graphicData?.firstChild(named: "dgm:relIds")?[attribute: "r:dm"] = extDiagRel
        #expect(diagFrame.dataPart == nil)

        // 2. GroupShape.convertToParentSpace must honor flipH="true" and flipV="true".
        let group = try slide.shapes.addGroup(Rect(x: .inches(1), y: .inches(2), width: .inches(4), height: .inches(2)))
        let grpXfrm = try #require(ShapeTransform.element(of: group.element))
        grpXfrm[attribute: "flipH"] = "true"
        grpXfrm[attribute: "flipV"] = "true"
        let childRect = Rect(x: .inches(1), y: .inches(2), width: .inches(1), height: .inches(0.5))
        let mapped = group.convertToParentSpace(childRect)
        // With outer == child == (1, 2, 4, 2), top-left (1, 2, 1, 0.5) mirrors to bottom-right (4, 3.5, 1, 0.5).
        #expect(mapped.x == .inches(4))
        #expect(mapped.y == .inches(3.5))

        // 3. Shape.setAdjustment on a shape without p:spPr OR a non-spPr element kind (p:grpSp) must no-op.
        let barePlaceholder = XML.Element("p:sp", children: [
            .element(XML.Element("p:nvSpPr", children: [
                .element(XML.Element("p:cNvPr", attributes: [("id", "999"), ("name", "Bare")])),
                .element(XML.Element("p:cNvSpPr")),
                .element(XML.Element("p:nvPr")),
            ]))
        ])
        let bareShape = Shape(element: barePlaceholder, part: slide.part, package: deck.package)
        bareShape.setAdjustment("adj", value: 25_000)
        #expect(barePlaceholder.firstChild(named: "p:spPr") == nil)

        let malformedGroup = XML.Element("p:grpSp", children: [
            .element(XML.Element("p:spPr", children: [
                .element(XML.Element("a:prstGeom", attributes: [("prst", "roundRect")]))
            ]))
        ])
        let malformedGroupShape = Shape(element: malformedGroup, part: slide.part, package: deck.package)
        malformedGroupShape.setAdjustment("adj", value: 25_000)
        #expect(malformedGroup.firstChild(named: "p:spPr")?.firstChild(named: "a:prstGeom")?.firstChild(named: "a:avLst") == nil)

        // 4. ShapeTransform.mutableGroupProperties inserts p:grpSpPr BEFORE mc:AlternateContent.
        let mcGroup = XML.Element("p:grpSp", children: [
            .element(XML.Element("p:nvGrpSpPr")),
            .element(XML.Element("mc:AlternateContent")),
        ])
        _ = ShapeTransform.mutableGroupProperties(of: mcGroup)
        let grpChildNames = mcGroup.childElements.map(\.name)
        #expect(grpChildNames == ["p:nvGrpSpPr", "p:grpSpPr", "mc:AlternateContent"])
    }

    @Test func picturesDelegateToGetOrAddMediaPartWithCaseCollisionSafetyAndDedup() throws {
        let deck = try Presentation()
        // Plant an uppercase part /ppt/media/IMAGE1.PNG to test M1.12 case-collision avoidance.
        _ = deck.package.addPart(uri: PackURI("/ppt/media/IMAGE1.PNG"), contentType: ContentType.png, blob: Data([0, 1, 2]))
        let slide = try deck.slides[0]

        let png1 = OPCPackage.fallbackTransparentPNG
        let p1 = try slide.shapes.addPicture(png1, frame: Rect(x: .zero, y: .zero, width: .inches(1), height: .inches(1)))
        let p2 = try slide.shapes.addPicture(png1, frame: Rect(x: .inches(1), y: .zero, width: .inches(1), height: .inches(1)))

        let part1 = try #require(p1.imagePart)
        let part2 = try #require(p2.imagePart)
        #expect(part1 === part2)
        #expect(part1.uri == PackURI("/ppt/media/image2.png"))
        #expect(deck.package.contentTypes.defaults["png"] == ContentType.png)
    }
}
