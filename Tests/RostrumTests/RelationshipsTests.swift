import Foundation
import Testing
@testable import Rostrum

@Suite struct RelationshipsIndexingAndNamespaceTests {
    @Test(arguments: ["append", "explicit", "replace", "adopt"])
    func newReferencesAfterTailRemovalPreventDeletingTheRemainingPart(change: String) throws {
        let deck = try Presentation()
        try deck.slides.add()
        try deck.slides.remove(at: 1)
        let rels = deck.presentationPart.rels
        let other = Relationship(rId: "alias", type: RelType.slide, target: "SLIDES/slide1.xml", isExternal: false)
        switch change {
        case "append": rels.add(type: other.type, target: other.target)
        case "explicit": rels.add(rId: other.rId, type: other.type, target: other.target)
        case "replace": rels.setItems(rels.items + [other])
        default:
            let replacement = Relationships()
            replacement.setItems(rels.items + [other])
            rels.adopt(replacement)
        }
        let before = try deck.serializedData()
        #expect(throws: RostrumError.self) { try deck.slides.remove(at: 0) }
        #expect(try deck.serializedData() == before)
    }

    @Test func parsesNamespacePrefixedRelationshipsAndPreservesPristineBytes() throws {
        let prefixed = Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <pr:Relationships xmlns:pr="http://schemas.openxmlformats.org/package/2006/relationships">
          <pr:Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="ppt/presentation.xml"/>
          <pr:Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" Target="https://example.com" TargetMode="External"/>
          <other:Relationship xmlns:other="http://example.com/other" Id="rId99" Type="ignored" Target="ignored"/>
          <Relationship Id="rId100" Type="ignored" Target="ignored"/>
        </pr:Relationships>
        """.utf8)

        let rels = try Relationships.parse(prefixed)
        #expect(rels.items.count == 2)
        #expect(rels.relationship(withId: "rId1")?.target == "ppt/presentation.xml")
        #expect(rels.relationship(withId: "rId2")?.isExternal == true)
        #expect(rels.relationship(withId: "rId99") == nil)
        #expect(rels.relationship(withId: "rId100") == nil)
        // Untouched foreign prefixed stream must still re-emit verbatim.
        #expect(rels.serialized() == prefixed)

        // Wrong-namespace prefixed or default-namespace roots must be rejected.
        let wrongPrefixed = Data("""
        <pr:Relationships xmlns:pr="http://example.com/not-opc"/>
        """.utf8)
        #expect(throws: RostrumError.self) {
            _ = try Relationships.parse(wrongPrefixed)
        }

        let wrongDefault = Data("""
        <Relationships xmlns="http://example.com/not-opc"/>
        """.utf8)
        #expect(throws: RostrumError.self) {
            _ = try Relationships.parse(wrongDefault)
        }
    }

    @Test func indexedLookupsDuplicatesRemovalsAdoptAndBulkSparseAllocationStayConsistent() throws {
        let rels = Relationships()

        // Sparse high-numbered rIds stress the monotonic nextAutoId hint.
        for i in 5_000..<7_000 {
            rels.add(rId: "rId\(i)", type: RelType.slide, target: "slides/slide\(i).xml")
        }
        #expect(rels.relationship(withId: "rId5000")?.target == "slides/slide5000.xml")
        #expect(rels.relationship(withId: "rId6999")?.target == "slides/slide6999.xml")
        #expect(rels.relationship(withId: "rId4999") == nil)

        // Adding 3,000 more items must never collide with existing rId5000...rId6999.
        var assigned = Set<String>()
        for i in 0..<3_000 {
            let rId = rels.add(type: RelType.slide, target: "slides/new\(i).xml")
            #expect(assigned.insert(rId).inserted)
            #expect(rels.relationship(withId: rId)?.target == "slides/new\(i).xml")
        }
        #expect(rels.items.count == 5_000)

        // Removal resets nextAutoId cleanly so removing the tail rId reuses items.count + 1
        // identically to the original contract, and nonexistent removals are safe no-ops.
        let small = Relationships()
        let a = small.add(type: RelType.slide, target: "s1.xml") // rId1
        let b = small.add(type: RelType.slide, target: "s2.xml") // rId2
        let c = small.add(type: RelType.slide, target: "s3.xml") // rId3
        #expect([a, b, c] == ["rId1", "rId2", "rId3"])
        small.remove(rId: "rId999")
        small.remove(rId: "rId3")
        #expect(small.relationship(withId: "rId3") == nil)
        #expect(small.add(type: RelType.slide, target: "s3b.xml") == "rId3")

        // Duplicate rId semantics: lookup returns first match; remove deletes all occurrences.
        let dupes = Relationships()
        dupes.add(rId: "rId1", type: RelType.slide, target: "first.xml")
        dupes.add(rId: "rId1", type: RelType.slide, target: "second.xml")
        dupes.add(rId: "rId2", type: RelType.slide, target: "third.xml")
        #expect(dupes.relationship(withId: "rId1")?.target == "first.xml")
        dupes.remove(rId: "rId1")
        #expect(dupes.relationship(withId: "rId1") == nil)
        #expect(dupes.relationship(withId: "rId2")?.target == "third.xml")

        // setItems and adopt keep indexById synchronized.
        let target = Relationships()
        target.setItems([
            Relationship(rId: "rId42", type: RelType.theme, target: "theme/theme1.xml", isExternal: false),
        ])
        #expect(target.relationship(withId: "rId42")?.target == "theme/theme1.xml")

        let parsed = try Relationships.parse(Data("""
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId7" Type="t" Target="x.xml"/>
        </Relationships>
        """.utf8))
        target.adopt(parsed)
        #expect(target.relationship(withId: "rId42") == nil)
        #expect(target.relationship(withId: "rId7")?.target == "x.xml")
    }
}
