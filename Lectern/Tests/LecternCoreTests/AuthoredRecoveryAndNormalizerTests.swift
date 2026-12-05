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

        // Section-bearing malformed p:sldIdLst: stripping slide 0's `id` while a section
        // exists actually exercises `idsBefore[index]` (index 1). Previously `compactMap`
        // shrank `idsBefore` to 1 element and trapped with Index out of range; now it
        // resolves positionally without trapping and lets Rostrum throw a catchable error.
        let sectionedDeck = try Presentation()
        while sectionedDeck.slides.count > 0 { try sectionedDeck.slides.remove(at: 0) }
        let sec0 = try sectionedDeck.titleSlide("Opener")
        let sec1 = try sectionedDeck.bulletSlide("Topic", ["Point A"])
        try sec0.part.dom().firstChild(named: "p:cSld")?[attribute: "name"] = "Lectern:s0"
        try sec1.part.dom().firstChild(named: "p:cSld")?[attribute: "name"] = "Lectern:topic"
        sec0.part.markDirty(); sec1.part.markDirty()
        try sectionedDeck.setSections([(name: "Part A", startSlide: 0)])

        let secMain = try sectionedDeck.package.mainDocumentPart()
        let secDom = try secMain.dom()
        let secFirstEntry = try #require(secDom.firstChild(named: "p:sldIdLst")?.children(named: "p:sldId").first)
        secFirstEntry[attribute: "id"] = nil
        secMain.markDirty()

        #expect(throws: RostrumError.self) {
            try DeckRenderer.replaceAuthoredPages(
                in: sectionedDeck, startingAt: 1, with: rendered, input: input, savedIDs: ["s0", "topic"]
            )
        }
    }

    @Test func normalizerClampsNonPositiveThresholdsAndGuardsChunkSizes() {
        let clamped = DeckNormalizer(maxBullets: 0, maxAgenda: -2, targetBullets: 0)
        #expect(clamped.maxBullets >= 1)
        #expect(clamped.maxAgenda >= 1)
        #expect(clamped.targetBullets >= 1)
        if clamped.targetBullets >= 1 {
            #expect(clamped.chunkSizes(8).reduce(0, +) == 8)
            #expect(clamped.chunkSizes(0) == [])
        }
    }

    @Test func normalizerDoesNotDropSubBulletsImagesOrLeadOnNumericPromotion() {
        let normalizer = DeckNormalizer()

        let withSubBullets = DeckIR(meta: Meta(title: "T"), slides: [
            IRSlide(id: "s1", layout: "title", title: "Opener"),
            IRSlide(id: "s2", layout: "bullets", title: "With Detail", body: Body(bullets: [
                Bullet(text: "40% of sites upgraded", subBullets: ["Across 12 regions"]),
                Bullet(text: "$2.3B annual savings"),
                Bullet(text: "3× faster deploys"),
            ])),
        ])
        let outSub = normalizer.normalize(withSubBullets)
        #expect(outSub.deck.slides[1].kind == .bullets)
        #expect(outSub.deck.slides[1].body?.bullets?.first?.subBullets == ["Across 12 regions"])

        let withImage = DeckIR(meta: Meta(title: "T"), slides: [
            IRSlide(id: "s1", layout: "title", title: "Opener"),
            IRSlide(id: "s2", layout: "bullets", title: "With Image", body: Body(bullets: [
                Bullet(text: "40% of sites upgraded"),
                Bullet(text: "$2.3B annual savings"),
            ]), image: ImageBrief(prompt: "server room")),
        ])
        let outImg = normalizer.normalize(withImage)
        #expect(outImg.deck.slides[1].kind == .bullets)
        #expect(outImg.deck.slides[1].image?.prompt == "server room")

        let withLead = DeckIR(meta: Meta(title: "T"), slides: [
            IRSlide(id: "s1", layout: "title", title: "Opener"),
            IRSlide(id: "s2", layout: "bullets", title: "With Lead", body: Body(
                bullets: [
                    Bullet(text: "40% of sites upgraded"),
                    Bullet(text: "$2.3B annual savings"),
                ],
                lead: "Key framing context that must not disappear."
            )),
        ])
        let outLead = normalizer.normalize(withLead)
        #expect(outLead.deck.slides[1].kind == .bullets)
        #expect(outLead.deck.slides[1].body?.lead == "Key framing context that must not disappear.")
    }

    @Test func normalizerDoesNotMisclassifyNumberedListsAsMetrics() {
        let normalizer = DeckNormalizer()
        #expect(normalizer.leadingStat("1. Gather inputs") == nil)
        #expect(normalizer.leadingStat("2. Analyze trends") == nil)
        #expect(normalizer.leadingStat(".5 margin") == nil)

        let deck = DeckIR(meta: Meta(title: "Steps"), slides: [
            IRSlide(id: "s1", layout: "title", title: "Opener"),
            IRSlide(id: "s2", layout: "bullets", title: "Plan", body: Body(bullets: [
                Bullet(text: "1. Gather inputs"),
                Bullet(text: "2. Analyze trends"),
                Bullet(text: "3. Ship release"),
            ])),
        ])
        let out = normalizer.normalize(deck)
        #expect(!out.report.changed)
        #expect(out.deck.slides[1].kind == .bullets)
    }

    @Test func normalizerAvoidsDuplicateIDsAndUpdatesSectionsWhenSplitting() throws {
        let normalizer = DeckNormalizer()
        let bullets = (1...9).map { Bullet(text: "Bullet point \($0)") }
        let deck = DeckIR(
            meta: Meta(title: "Split Sections"),
            sections: [
                IRSection(id: "sec-1", title: "Main", slideIds: ["s0", "s1", "s1-2"]),
            ],
            slides: [
                IRSlide(id: "s0", sectionId: "sec-1", layout: "title", title: "Opener"),
                IRSlide(id: "s1", sectionId: "sec-1", layout: "bullets", title: "Long List", body: Body(bullets: bullets)),
                IRSlide(id: "s1-2", sectionId: "sec-1", layout: "closing", title: "Existing S1-2"),
            ]
        )
        let out = normalizer.normalize(deck)
        let ids = out.deck.slides.map(\.id)
        #expect(ids.count == 4)
        #expect(Set(ids).count == ids.count, "Split generated colliding slide IDs: \(ids)")
        let sectionSlideIDs = try #require(out.deck.sections?.first?.slideIds)
        #expect(sectionSlideIDs == ids, "Sections did not include split continuation slide IDs in order: \(sectionSlideIDs) vs \(ids)")
        _ = try DeckValidator().validate(out.deck, notesRequired: false)
    }
}
