import Foundation
import Testing
@testable import Rostrum
@testable import RostrumLayout

@Suite("TemplateLayoutEngine and TemplateTextContext fidelity and perf")
struct TemplateLayoutFidelityAndPerfTests {
    private func fixture() throws -> Presentation {
        let deck = try Presentation()
        deck.theme.minorFont = "DejaVu Sans"
        deck.theme.majorFont = "DejaVu Sans"
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("RostrumTests/Fixtures/NativeGlyphPlacement/eligibility/fonts")
        for face in ["DejaVuSans", "DejaVuSans-Bold", "DejaVuSans-Oblique"] {
            try deck.fonts.register(contentsOf: directory.appendingPathComponent(face + ".ttf"))
        }
        return deck
    }

    @Test func roleParagraphsWithBuNoneClearInheritedIndentAndLevelZeroMargin() throws {
        let deck = try fixture()
        let layout = try #require(deck.layout(type: "obj"))
        let context = try #require(TemplateTextContext(layout: layout, slot: 1, presentation: deck))
        let body = context.textBody([
            LayoutParagraph("Section Header", level: 0, role: .heading),
            LayoutParagraph("Sub-level Caption", level: 1, role: .caption),
            LayoutParagraph("Ordinary Bullet", level: 0, role: nil),
        ], objectScale: 1.0)
        let paragraphs = body.children(named: "a:p")
        #expect(paragraphs.count == 3)

        let p0Pr = try #require(paragraphs[0].firstChild(named: "a:pPr"))
        #expect(p0Pr.firstChild(named: "a:buNone") != nil)
        #expect(p0Pr[attribute: "indent"] == "0")
        #expect(p0Pr[attribute: "marL"] == "0")

        let p1Pr = try #require(paragraphs[1].firstChild(named: "a:pPr"))
        #expect(p1Pr.firstChild(named: "a:buNone") != nil)
        #expect(p1Pr[attribute: "lvl"] == "1")
        #expect(p1Pr[attribute: "indent"] == "0")
        #expect(p1Pr[attribute: "marL"] == nil)

        let p2Pr = try #require(paragraphs[2].firstChild(named: "a:pPr"))
        #expect(p2Pr.firstChild(named: "a:buNone") == nil)
        #expect(p2Pr[attribute: "indent"] == nil)
        #expect(p2Pr[attribute: "marL"] == nil)
    }

    @Test func templateTextContextRespectsShadowingNonShapePlaceholder() throws {
        let deck = try fixture()
        let layout = try #require(deck.layout(type: "obj"))
        let spTree = try Slide.spTree(of: layout.part)
        // Insert a p:pic placeholder with idx="1" AHEAD of the existing p:sp body placeholder (idx="1").
        let picPh = try XML.parse(Data("""
            <p:pic xmlns:p="\(MinimalTemplate.nsP)" xmlns:a="\(MinimalTemplate.nsA)" xmlns:r="\(MinimalTemplate.nsR)">
              <p:nvPicPr>
                <p:cNvPr id="99" name="Shadowing Picture"/>
                <p:cNvPicPr/>
                <p:nvPr><p:ph type="pic" idx="1"/></p:nvPr>
              </p:nvPicPr>
              <p:blipFill/>
              <p:spPr><a:xfrm><a:off x="914400" y="1828800"/><a:ext cx="9144000" cy="4572000"/></a:xfrm></p:spPr>
            </p:pic>
            """.utf8))
        spTree.children.insert(.element(picPh), at: 2)
        layout.part.markDirty()

        #expect(TemplateTextContext(layout: layout, slot: 1, presentation: deck) == nil)
    }

    @Test func objectStyleIgnoresEmptyLatinTypefaceAttribute() throws {
        let deck = try fixture()
        let layout = try #require(deck.layout(type: "obj"))
        let spTree = try Slide.spTree(of: layout.part)
        let bodySp = try #require(spTree.children(named: "p:sp").first {
            $0.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:nvPr")?.firstChild(named: "p:ph")?[attribute: "idx"] == "1"
        })
        let lstStyle = try #require(bodySp.firstChild(named: "p:txBody")?.firstChild(named: "a:lstStyle"))
        lstStyle.appendElement(XML.Element("a:lvl1pPr", children: [
            .element(XML.Element("a:defRPr", children: [
                .element(XML.Element("a:latin", attributes: [("typeface", "")])),
            ])),
        ]))
        layout.part.markDirty()

        let engine = TemplateLayoutEngine(presentation: deck)
        let style = engine.objectStyle(layout: layout, slot: 1)
        #expect(style.bodyFont == "DejaVu Sans")
        #expect(style.headingFont == "DejaVu Sans")
        #expect(!style.type(.body).font.isEmpty)
    }

    @Test func planLayoutsRanksUsingUsablePlaceholdersNotShadowedNonShapePictureSlots() throws {
        let deck = try fixture()
        let master = try #require(deck.slideMasters.first)
        // Add a custom layout whose ONLY "pic" placeholder is a non-p:sp <p:pic> (not usable),
        // ahead of a clean layout that has a real usable <p:sp><p:ph type="pic"/>.
        func addCustomLayout(name: String, uri: String, layoutID: Int, picElementXML: String) throws -> SlideLayout {
            let xml = """
                <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
                <p:sldLayout xmlns:a="\(MinimalTemplate.nsA)" xmlns:r="\(MinimalTemplate.nsR)" xmlns:p="\(MinimalTemplate.nsP)" type="cust" preserve="1">
                  <p:cSld name="\(name)">
                    <p:spTree>
                      <p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>
                      <p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>
                      <p:sp><p:nvSpPr><p:cNvPr id="2" name="Title"/><p:cNvSpPr><a:spLocks noGrp="1"/></p:cNvSpPr><p:nvPr><p:ph type="title"/></p:nvPr></p:nvSpPr><p:spPr><a:xfrm><a:off x="609600" y="365760"/><a:ext cx="10972800" cy="1143000"/></a:xfrm></p:spPr><p:txBody><a:bodyPr/><a:lstStyle/><a:p/></p:txBody></p:sp>
                      <p:sp><p:nvSpPr><p:cNvPr id="3" name="Body"/><p:cNvSpPr><a:spLocks noGrp="1"/></p:cNvSpPr><p:nvPr><p:ph type="body" idx="1"/></p:nvPr></p:nvSpPr><p:spPr><a:xfrm><a:off x="609600" y="1828800"/><a:ext cx="5000000" cy="4000000"/></a:xfrm></p:spPr><p:txBody><a:bodyPr/><a:lstStyle/><a:p/></p:txBody></p:sp>
                      \(picElementXML)
                    </p:spTree>
                  </p:cSld>
                  <p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr>
                </p:sldLayout>
                """
            let part = deck.package.addPart(uri: PackURI(uri), contentType: ContentType.slideLayout, blob: Data(xml.utf8))
            part.rels.add(type: RelType.slideMaster, target: part.uri.relativeReference(to: master.part.uri))
            let rId = master.part.rels.add(type: RelType.slideLayout, target: master.part.uri.relativeReference(to: part.uri))
            let list = try master.part.dom().getOrAddChild("p:sldLayoutIdLst")
            list.appendElement(XML.Element("p:sldLayoutId", attributes: [("id", String(layoutID)), ("r:id", rId)]))
            master.part.markDirty()
            return SlideLayout(part: part, package: deck.package)
        }

        // First layout has a non-p:sp pic placeholder (not usable by pictureSlot) AND huge fake duplicate body area.
        let fakePicLayout = try addCustomLayout(
            name: "FakePicLayout",
            uri: "/ppt/slideLayouts/slideLayout91.xml",
            layoutID: 2_147_500_091,
            picElementXML: """
                <p:pic><p:nvPicPr><p:cNvPr id="4" name="FakePic"/><p:cNvPicPr/><p:nvPr><p:ph type="pic" idx="2"/></p:nvPr></p:nvPicPr><p:blipFill/><p:spPr><a:xfrm><a:off x="6000000" y="1828800"/><a:ext cx="5000000" cy="4000000"/></a:xfrm></p:spPr></p:pic>
                """
        )
        // Second layout has NO picture slot (same body size) — when picture == false,
        // FakePicLayout should NOT suffer the +100 hasPicture mismatch penalty because its <p:pic> isn't usable!
        let plainLayout = try addCustomLayout(
            name: "PlainLayout",
            uri: "/ppt/slideLayouts/slideLayout92.xml",
            layoutID: 2_147_500_092,
            picElementXML: ""
        )

        let engine = TemplateLayoutEngine(presentation: deck)
        let plan = try engine.planLayouts(
            [fakePicLayout, plainLayout],
            title: "Ranking Check",
            columns: [[LayoutParagraph("Body line")]],
            preferredTypes: ["obj"],
            picture: false
        )
        // With usable-only accounting, FakePicLayout has hasPicture == false (matching picture == false),
        // identical rank and area to PlainLayout, so tie-breaking selects offset 0 (FakePicLayout).
        #expect(plan.layout.part.uri == fakePicLayout.part.uri)
    }

    @Test func malformedCloserFontSizeStopsInheritanceAndFallsBackTo18Pt() throws {
        let deck = try fixture()
        let layout = try #require(deck.layout(type: "obj"))
        let master = try #require(layout.master)
        // Set master bodyStyle lvl1pPr sz="3600" (36pt), and layout body placeholder lvl1pPr sz="bad".
        let masterLvl1 = try #require(master.part.dom().firstChild(named: "p:txStyles")?.firstChild(named: "p:bodyStyle")?.firstChild(named: "a:lvl1pPr"))
        masterLvl1.getOrAddChild("a:defRPr")[attribute: "sz"] = "3600"
        master.part.markDirty()

        let spTree = try Slide.spTree(of: layout.part)
        let bodySp = try #require(spTree.children(named: "p:sp").first {
            $0.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:nvPr")?.firstChild(named: "p:ph")?[attribute: "idx"] == "1"
        })
        let lstStyle = try #require(bodySp.firstChild(named: "p:txBody")?.firstChild(named: "a:lstStyle"))
        lstStyle.appendElement(XML.Element("a:lvl1pPr", children: [
            .element(XML.Element("a:defRPr", attributes: [("sz", "bad")])),
        ]))
        layout.part.markDirty()

        let context = try #require(TemplateTextContext(layout: layout, slot: 1, presentation: deck))
        #expect(context.size(LayoutParagraph("Body", level: 0), objectScale: 1.0) == 18.0)
    }

    @Test func autofitZeroXMLBinarySearchFitsAndComposesValidNormAutofit() throws {
        let deck = try fixture()
        let layout = try #require(deck.layout(type: "obj"))
        let spTree = try Slide.spTree(of: layout.part)
        let bodySp = try #require(spTree.children(named: "p:sp").first {
            $0.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:nvPr")?.firstChild(named: "p:ph")?[attribute: "idx"] == "1"
        })
        let bodyPr = try #require(bodySp.firstChild(named: "p:txBody")?.firstChild(named: "a:bodyPr"))
        bodyPr.removeChildren(named: "a:noAutofit")
        bodyPr.removeChildren(named: "a:spAutoFit")
        bodyPr.removeChildren(named: "a:normAutofit")
        bodyPr.appendElement(XML.Element("a:normAutofit"))
        layout.part.markDirty()

        let engine = TemplateLayoutEngine(presentation: deck)
        let paragraphs = (1...22).map { i in
            LayoutParagraph("Point \(i): detailed prose that fills the content box enough to trigger normAutofit scaling cleanly.")
        }
        let plan = try engine.plan(
            title: "Autofit Binary Search",
            columns: [paragraphs],
            preferredTypes: ["obj"],
            layoutURI: layout.part.uri.value
        )
        let bodyFit = try #require(plan.textFits[1])
        #expect(bodyFit.fontScale < 1.0 && bodyFit.fontScale >= 0.6)
        let slide = try engine.compose(plan, title: "Autofit Binary Search", columns: [paragraphs])
        let norm = try #require(slide.placeholder(idx: 1)?.element.firstChild(named: "p:txBody")?.firstChild(named: "a:bodyPr")?.firstChild(named: "a:normAutofit"))
        #expect(norm[attribute: "fontScale"] != nil)
        #expect(try deck.validate().isEmpty)
    }
}
