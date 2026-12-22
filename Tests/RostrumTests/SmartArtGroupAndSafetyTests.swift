import Foundation
import Testing
@testable import Rostrum

@Suite("SmartArt group placement, non-negative extents, recursive reading, and external-rel safety")
struct SmartArtGroupAndSafetyTests {
    @Test(arguments: [false, true])
    func invalidAuthoringIsAtomicAndTheLastSupportedLevelSurvives(includeDrawing: Bool) throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        let frame = Rect(x: .zero, y: .zero, width: .inches(6), height: .inches(4))
        var root = SmartArt.Node("Leaf")
        for index in 1..<64 { root = SmartArt.Node("Level \(index)", children: [root]) }
        let before = try deck.serializedData()
        #expect(throws: RostrumError.self) {
            try slide.shapes.addSmartArt(items: [], frame: frame, includeDrawing: includeDrawing)
        }
        #expect(throws: RostrumError.self) {
            try slide.shapes.addSmartArt(nodes: [], frame: frame, includeDrawing: includeDrawing)
        }
        #expect(throws: RostrumError.self) {
            try slide.shapes.addSmartArt(nodes: [.init("First"), .init("Too deep", children: [root])],
                                         frame: frame, includeDrawing: includeDrawing)
        }
        #expect(try deck.serializedData() == before)
        try slide.shapes.addSmartArt(nodes: [root], frame: frame, includeDrawing: includeDrawing)
        let reopened = try Presentation(data: deck.serializedData())
        #expect(try reopened.slides[0].smartArtTrees == [[root]])
    }

    @Test func addSmartArtHonorsGroupContainerExtLstOrderAndClampsNegativeExtents() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        let spTree = try slide.spTree()
        spTree.appendElement(XML.Element("p:extLst"))

        // Top-level diagram first (document order check).
        _ = try slide.shapes.addSmartArt(
            items: ["Top"],
            frame: Rect(x: .inches(0.5), y: .inches(0.5), width: .inches(2), height: .inches(1))
        )

        // Grouped linear diagram with negative extents + trailing p:extLst on group.
        let outer = try slide.shapes.addGroup(
            Rect(x: .inches(1), y: .inches(2), width: .inches(6), height: .inches(4))
        )
        outer.element.appendElement(XML.Element("p:extLst"))
        let groupedItems = try outer.contents.addSmartArt(
            items: ["Step 1", "Step 2"],
            frame: Rect(x: .inches(1), y: .inches(2), width: EMU(-300_000), height: EMU(-100_000))
        )
        let outerChildren = outer.element.childElements
        let groupedIdx = try #require(outerChildren.firstIndex { $0 === groupedItems.element })
        let outerExtIdx = try #require(outerChildren.firstIndex { $0.name == "p:extLst" })
        #expect(groupedIdx < outerExtIdx)
        #expect(!spTree.childElements.contains { $0 === groupedItems.element })
        let groupedExt = try #require(groupedItems.element.firstChild(named: "p:xfrm")?.firstChild(named: "a:ext"))
        #expect(groupedExt[attribute: "cx"] == "0")
        #expect(groupedExt[attribute: "cy"] == "0")

        // Nested group hierarchical diagram.
        let inner = try outer.contents.addGroup(
            Rect(x: .inches(2), y: .inches(3), width: .inches(4), height: .inches(2))
        )
        inner.element.appendElement(XML.Element("p:extLst"))
        let groupedTree = try inner.contents.addSmartArt(
            nodes: [SmartArt.Node("CEO", children: [SmartArt.Node("CTO")])],
            frame: Rect(x: .inches(2), y: .inches(3), width: EMU(-50_000), height: .inches(2))
        )
        let innerChildren = inner.element.childElements
        let innerIdx = try #require(innerChildren.firstIndex { $0 === groupedTree.element })
        let innerExtIdx = try #require(innerChildren.firstIndex { $0.name == "p:extLst" })
        #expect(innerIdx < innerExtIdx)
        let innerExt = try #require(groupedTree.element.firstChild(named: "p:xfrm")?.firstChild(named: "a:ext"))
        #expect(innerExt[attribute: "cx"] == "0")

        // smartArtTexts and smartArtTrees must discover top-level + grouped + nested diagrams in document order.
        #expect(slide.smartArtTexts == [["Top"], ["Step 1", "Step 2"], ["CEO", "CTO"]])
        let trees = slide.smartArtTrees
        #expect(trees.count == 3)
        #expect(trees[0] == [SmartArt.Node("Top")])
        #expect(trees[1] == [SmartArt.Node("Step 1"), SmartArt.Node("Step 2")])
        #expect(trees[2] == [SmartArt.Node("CEO", children: [SmartArt.Node("CTO")])])
    }

    @Test func smartArtReadersDoNotMutateEmptySlideAndSkipExternalRelationships() throws {
        // 1. Reading smartArtTexts/smartArtTrees on a slide missing p:spTree must not mutate the DOM.
        let emptyDeck = try Presentation()
        let emptySlide = try emptyDeck.slides[0]
        let cSld = try emptySlide.cSld()
        cSld.removeChildren(named: "p:spTree")
        let domBefore = try XML.document(emptySlide.part.dom())
        #expect(emptySlide.smartArtTexts.isEmpty)
        #expect(emptySlide.smartArtTrees.isEmpty)
        #expect(cSld.firstChild(named: "p:spTree") == nil)
        #expect(try XML.document(emptySlide.part.dom()) == domBefore)

        // 2. External r:dm relationship targeting a relative path matching an internal diagram part must be skipped.
        let deck = try Presentation()
        let slide = try deck.slides[0]
        _ = try slide.shapes.addSmartArt(
            items: ["InternalOnly"],
            frame: Rect(x: .inches(1), y: .inches(1), width: .inches(3), height: .inches(2))
        )
        let extRelId = slide.part.rels.add(
            type: SmartArt.dataRelType,
            target: "../diagrams/data1.xml",
            isExternal: true
        )
        let spTree = try slide.spTree()
        let forgedFrame = try XML.parse(Data("""
        <p:graphicFrame xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"
                        xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"
                        xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"
                        xmlns:dgm="http://schemas.openxmlformats.org/drawingml/2006/diagram">
          <p:nvGraphicFramePr>
            <p:cNvPr id="900" name="External Forged SmartArt"/>
            <p:cNvGraphicFramePr/>
            <p:nvPr/>
          </p:nvGraphicFramePr>
          <p:xfrm><a:off x="0" y="0"/><a:ext cx="100000" cy="100000"/></p:xfrm>
          <a:graphic>
            <a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/diagram">
              <dgm:relIds r:dm="\(extRelId)" r:lo="rId1" r:qs="rId1" r:cs="rId1"/>
            </a:graphicData>
          </a:graphic>
        </p:graphicFrame>
        """.utf8))
        spTree.appendElement(forgedFrame)

        // Only the legitimate internal diagram should be read; the external-rel forged frame is skipped.
        #expect(slide.smartArtTexts == [["InternalOnly"]])
        #expect(slide.smartArtTrees == [[SmartArt.Node("InternalOnly")]])
    }
}
