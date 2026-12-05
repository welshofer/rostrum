import Foundation
import Rostrum
import Testing
@testable import LecternCore

@Suite("AuthoredRecovery section/ID safety and DeckNormalizer hardening")
struct AuthoredRecoveryAndNormalizerTests {

    @Test func replaceAuthoredPagesDoesNotOrphanNewContinuationsWhenEndIDMissingFromSection() throws {
        let deck = try Presentation()
        while deck.slides.count > 0 { try deck.slides.remove(at: 0) }
        let s0 = try deck.titleSlide("Opener")
        let s1 = try deck.bulletSlide("Topic", ["Point A"])
        let s2 = try deck.bulletSlide("Topic (cont.)", ["Point B"])
        try s0.part.dom().firstChild(named: "p:cSld")?[attribute: "name"] = "Lectern:s0"
        try s1.part.dom().firstChild(named: "p:cSld")?[attribute: "name"] = "Lectern:topic"
        try s2.part.dom().firstChild(named: "p:cSld")?[attribute: "name"] = "Lectern:topic-continued-2"
        s0.part.markDirty(); s1.part.markDirty(); s2.part.markDirty()
        // Valid 2-section deck where the continuation group starts in Part A (s1)
        // and its existing continuation s2 sits in Part B.
        try deck.setSections([(name: "Part A", startSlide: 0), (name: "Part B", startSlide: 2)])

        let main = try deck.package.mainDocumentPart()
        let dom = try main.dom()
        let allIDs = dom.firstChild(named: "p:sldIdLst")?.children(named: "p:sldId").compactMap { $0[attribute: "id"] } ?? []
        try #require(allIDs.count == 3)
        let s2ID = allIDs[2]

        // Replacement expands the 2-page group to 3 pages (1 newly added continuation).
        let rendered = try Presentation()
        while rendered.slides.count > 0 { try rendered.slides.remove(at: 0) }
        let r1 = try rendered.bulletSlide("Topic", ["Updated 1"])
        let r2 = try rendered.bulletSlide("Topic (cont.)", ["Updated 2"])
        let r3 = try rendered.bulletSlide("Topic (cont.)", ["Updated 3"])
        try r1.part.dom().firstChild(named: "p:cSld")?[attribute: "name"] = "Lectern:topic"
        try r2.part.dom().firstChild(named: "p:cSld")?[attribute: "name"] = "Lectern:topic-continued-2"
        try r3.part.dom().firstChild(named: "p:cSld")?[attribute: "name"] = "Lectern:topic-continued-3"
        r1.part.markDirty(); r2.part.markDirty(); r3.part.markDirty()

        let input = IRSlide(id: "topic", layout: "bullets", title: "Topic")
        try DeckRenderer.replaceAuthoredPages(
            in: deck, startingAt: 1, with: rendered, input: input, savedIDs: ["s0", "topic"]
        )

        #expect(deck.slides.count == 4)
        let afterSlideIDs = dom.firstChild(named: "p:sldIdLst")?.children(named: "p:sldId").compactMap { $0[attribute: "id"] } ?? []
        let addedID = try #require(afterSlideIDs.first { !allIDs.contains($0) })
        let sections = Array(deck.sections)
        #expect(sections.count == 2)
        #expect(sections[0].name == "Part A")
        #expect(sections[0].slideIndices == [0, 1])
        #expect(sections[1].name == "Part B")
        #expect(sections[1].slideIndices == [2, 3])
        let sectionListB = try #require(
            dom.firstChild(named: "p:extLst")?.children(named: "p:ext")
                .compactMap { $0.firstChild(named: "p14:sectionLst")?.children(named: "p14:section").last?.firstChild(named: "p14:sldIdLst") }
                .first
        )
        #expect(sectionListB.childElements.compactMap { $0[attribute: "id"] } == [s2ID, addedID])
    }

    @Test func replaceAuthoredPagesHandlesMalformedSlideIDListMissingIDAttributeWithoutTrapping() throws {
        let deck = try Presentation()
        while deck.slides.count > 0 { try deck.slides.remove(at: 0) }
        let s0 = try deck.titleSlide("Opener")
        let s1 = try deck.bulletSlide("Topic", ["Point A"])
        try s0.part.dom().firstChild(named: "p:cSld")?[attribute: "name"] = "Lectern:s0"
        try s1.part.dom().firstChild(named: "p:cSld")?[attribute: "name"] = "Lectern:topic"
        s0.part.markDirty(); s1.part.markDirty()

        // Strip `id` attribute from slide 0's <p:sldId> (malformed p:sldIdLst).
        // Previously `compactMap` shrank `idsBefore` to 1 element, trapping on `idsBefore[1]`.
        let main = try deck.package.mainDocumentPart()
        let dom = try main.dom()
        let firstSlideEntry = try #require(dom.firstChild(named: "p:sldIdLst")?.children(named: "p:sldId").first)
        firstSlideEntry[attribute: "id"] = nil
        main.markDirty()

        let rendered = try Presentation()
        while rendered.slides.count > 0 { try rendered.slides.remove(at: 0) }
        let r1 = try rendered.bulletSlide("Topic", ["Updated 1"])
        let r2 = try rendered.bulletSlide("Topic (cont.)", ["Updated 2"])
        try r1.part.dom().firstChild(named: "p:cSld")?[attribute: "name"] = "Lectern:topic"
        try r2.part.dom().firstChild(named: "p:cSld")?[attribute: "name"] = "Lectern:topic-continued-2"
        r1.part.markDirty(); r2.part.markDirty()

        let input = IRSlide(id: "topic", layout: "bullets", title: "Topic")
        try DeckRenderer.replaceAuthoredPages(
            in: deck, startingAt: 1, with: rendered, input: input, savedIDs: ["s0", "topic"]
        )
        #expect(deck.slides.count == 3)
    }
}
