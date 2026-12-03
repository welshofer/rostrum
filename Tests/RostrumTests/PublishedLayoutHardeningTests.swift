import Foundation
import Testing
@testable import Rostrum

@Suite struct PublishedLayoutHardeningTests {
    @Test func publishLayoutAvoidsGlobalMasterIdCollisionAfterSlideImport() throws {
        let deckA = try Presentation()
        let deckB = try Presentation()
        try deckA.slides.import(from: deckB, at: 0)

        let slide0 = try deckA.slides[0]
        let box = try slide0.shapes.addTextBox(
            Rect(x: .inches(1), y: .inches(1), width: .inches(8), height: .inches(1.5)))
        box.textFrame?.text = "Merged deck slide"

        _ = try deckA.publishLayout(of: slide0, named: "Published After Merge")

        let presDOM = try deckA.presentationPart.dom()
        let masterIDs = (presDOM.firstChild(named: "p:sldMasterIdLst")?.childElements ?? [])
            .compactMap { $0[attribute: "id"] }
        let layoutIDs = try deckA.slideMasters.flatMap { master in
            (try master.part.dom().firstChild(named: "p:sldLayoutIdLst")?.childElements ?? [])
                .compactMap { $0[attribute: "id"] }
        }
        let allIDs = masterIDs + layoutIDs
        #expect(!allIDs.isEmpty)
        #expect(Set(allIDs).count == allIDs.count, "Duplicate master/layout IDs: \(allIDs)")
        #expect(try deckA.validate().isEmpty)
    }

    @Test func publishLayoutIsAtomicWhenMasterPartIsMalformed() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        try slide.setBackground(.solid(Color("F4F6F8")))
        _ = try slide.shapes.addShape(
            .rectangle,
            frame: Rect(x: .inches(0.5), y: .inches(0.5), width: .inches(2), height: .inches(0.2)),
            fill: .solid(Color("112233")))
        let box = try slide.shapes.addTextBox(Rect(x: .inches(1), y: .inches(1), width: .inches(6), height: .inches(1)))
        box.textFrame?.text = "Keep intact"

        let master = try #require(slide.master)
        let partsBefore = Set(deck.package.parts.keys)
        let masterRelsBefore = master.part.rels.items.map { "\($0.rId)|\($0.type)|\($0.target)" }
        let slideRelsBefore = slide.part.rels.items.map { "\($0.rId)|\($0.type)|\($0.target)" }
        let shapeCountBefore = slide.shapes.all.count
        let hadBgBefore = (try slide.cSld().firstChild(named: "p:bg")) != nil

        // Corrupt master XML after caching initial state.
        let malformed = Data("<p:sldMaster><unclosed".utf8)
        deck.package.addPart(uri: master.part.uri, contentType: master.part.contentType, blob: malformed)
        // Preserve existing relationships on the replaced master part so slide.master still resolves.
        for rel in master.part.rels.items {
            _ = deck.package.parts[master.part.uri]?.rels.add(type: rel.type, target: rel.target, isExternal: rel.isExternal)
        }
        let freshMasterRelsBefore = deck.package.parts[master.part.uri]!.rels.items.map { "\($0.rId)|\($0.type)|\($0.target)" }

        #expect(throws: Error.self) {
            _ = try deck.publishLayout(of: slide, named: "Should Fail Atomically")
        }

        #expect(Set(deck.package.parts.keys) == partsBefore)
        #expect(deck.package.parts[master.part.uri]!.rels.items.map { "\($0.rId)|\($0.type)|\($0.target)" } == freshMasterRelsBefore)
        #expect(masterRelsBefore.count == freshMasterRelsBefore.count)
        #expect(slide.part.rels.items.map { "\($0.rId)|\($0.type)|\($0.target)" } == slideRelsBefore)
        #expect(slide.shapes.all.count == shapeCountBefore)
        #expect(((try slide.cSld().firstChild(named: "p:bg")) != nil) == hadBgBefore)
    }

    @Test func publishLayoutPlacesDefRPrBeforeExtLstInLevelProperties() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        let box = try slide.shapes.addTextBox(
            Rect(x: .inches(1), y: .inches(1), width: .inches(6), height: .inches(2)))
        let tf = try #require(box.textFrame)
        tf.clear()
        let p = tf.addParagraph()
        let r = p.addRun("Uniform styled run")
        r.fontSize = 18
        r.bold = true
        let pPr = p.p.getOrAddChild("a:pPr", beforeAnyOf: ["a:r", "a:endParaRPr", "a:extLst"])
        let extLst = XML.Element("a:extLst")
        extLst.appendElement(XML.Element("a:ext", attributes: [("uri", "{11111111-1111-1111-1111-111111111111}")]))
        pPr.appendElement(extLst)

        let layout = try deck.publishLayout(of: slide, named: "WithExtLst")
        let layoutTree = try Slide.spTree(of: layout.part)
        let proto = try #require(layoutTree.children(named: "p:sp").first)
        let lvl1 = try #require(proto.firstChild(named: "p:txBody")?.firstChild(named: "a:lstStyle")?.firstChild(named: "a:lvl1pPr"))
        let names = lvl1.childElements.map(\.name)
        let defIdx = try #require(names.firstIndex(of: "a:defRPr"))
        let extIdx = try #require(names.firstIndex(of: "a:extLst"))
        #expect(defIdx < extIdx, "Expected a:defRPr before a:extLst, got \(names)")
    }
}
