import Foundation
import Testing
@testable import Rostrum

@Suite struct DocumentPropertiesTests {
    /// A fixed instant, so every assertion is deterministic.
    private let stamp = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func corePropertiesRoundTrip() throws {
        let deck = try Presentation()
        let properties = deck.documentProperties
        properties.title = "Quarterly Review"
        properties.author = "A. Person"
        properties.subject = "Revenue"
        properties.keywords = "q3, revenue, plan"
        properties.comments = "Draft for the board"
        properties.category = "Reports"
        properties.contentStatus = "Draft"
        properties.lastModifiedBy = "B. Reviewer"
        properties.revision = 7
        properties.created = stamp
        properties.modified = stamp

        let reopened = try Presentation(data: try deck.serializedData()).documentProperties
        #expect(reopened.title == "Quarterly Review")
        #expect(reopened.author == "A. Person")
        #expect(reopened.subject == "Revenue")
        #expect(reopened.keywords == "q3, revenue, plan")
        #expect(reopened.comments == "Draft for the board")
        #expect(reopened.category == "Reports")
        #expect(reopened.contentStatus == "Draft")
        #expect(reopened.lastModifiedBy == "B. Reviewer")
        #expect(reopened.revision == 7)
        #expect(reopened.created == stamp)
        #expect(reopened.modified == stamp)
    }

    @Test func corePropertiesKeepSchemaOrder() throws {
        // CT_CoreProperties is an xsd:sequence: writing in a scattered order
        // must still serialize in schema order, or PowerPoint repairs.
        let deck = try Presentation()
        let properties = deck.documentProperties
        properties.category = "Reports"
        properties.title = "Later"
        properties.revision = 2
        properties.subject = "Ordering"

        let root = try #require(try deck.package.parts[PackURI("/docProps/core.xml")]?.dom())
        let names = root.childElements.map(\.name)
        let expected = ["dc:title", "dc:subject", "dc:creator", "cp:keywords",
                        "cp:lastModifiedBy", "cp:revision",
                        "dcterms:created", "dcterms:modified", "cp:category"]
        let present = expected.filter(names.contains)
        #expect(names.filter(present.contains) == present, "core properties out of schema order: \(names)")
        #expect(try deck.validate().isEmpty)
    }

    @Test func clearingAPropertyRemovesTheElement() throws {
        let deck = try Presentation()
        deck.documentProperties.title = "Temporary"
        deck.documentProperties.title = nil
        let reopened = try Presentation(data: try deck.serializedData())
        #expect(reopened.documentProperties.title == nil)
    }

    @Test func extendedPropertiesRoundTrip() throws {
        let deck = try Presentation()
        #expect(deck.documentProperties.application == "Rostrum")
        deck.documentProperties.company = "Example Ltd"
        deck.documentProperties.manager = "C. Manager"

        let reopened = try Presentation(data: try deck.serializedData()).documentProperties
        #expect(reopened.company == "Example Ltd")
        #expect(reopened.manager == "C. Manager")
        #expect(reopened.application == "Rostrum")
    }

    @Test func customPropertiesRoundTripEveryVariant() throws {
        let deck = try Presentation()
        let properties = deck.documentProperties
        #expect(properties.custom.isEmpty)
        properties.setCustomValue(.text("Legal"), for: "Department")
        properties.setCustomValue(.number(42), for: "Answer")
        properties.setCustomValue(.decimal(1.5), for: "Ratio")
        properties.setCustomValue(.boolean(true), for: "Approved")
        properties.setCustomValue(.date(stamp), for: "ReviewedOn")

        let reopened = try Presentation(data: try deck.serializedData()).documentProperties
        #expect(reopened.customValue("Department") == .text("Legal"))
        #expect(reopened.customValue("Answer") == .number(42))
        #expect(reopened.customValue("Ratio") == .decimal(1.5))
        #expect(reopened.customValue("Approved") == .boolean(true))
        #expect(reopened.customValue("ReviewedOn") == .date(stamp))
        #expect(reopened.custom.count == 5)
        #expect(reopened.customValue("Missing") == nil)
    }

    @Test func customPropertyIDsStayContiguousAcrossEdits() throws {
        // pid values must be unique and start at 2; a stale or duplicated one
        // makes PowerPoint offer to repair the file.
        let deck = try Presentation()
        let properties = deck.documentProperties
        properties.setCustomValue(.text("one"), for: "A")
        properties.setCustomValue(.text("two"), for: "B")
        properties.setCustomValue(.text("three"), for: "C")
        properties.setCustomValue(nil, for: "B")
        properties.setCustomValue(.text("four"), for: "D")

        // Both `try`s are load-bearing: the inner one covers the throwing
        // dom() that #require would otherwise wrap in a non-throwing closure.
        let root = try #require(try deck.package.parts[DocumentProperties.customURI]?.dom())
        let pids = root.children(named: "property").compactMap { $0[attribute: "pid"] }
        #expect(pids == ["2", "3", "4"])
        #expect(properties.custom.map(\.name) == ["A", "C", "D"])
        #expect(try deck.validate().isEmpty)
    }

    @Test func customPartIsCreatedOnlyOnWrite() throws {
        let deck = try Presentation()
        // Reading must not create the part…
        _ = deck.documentProperties.custom
        _ = deck.documentProperties.customValue("Nothing")
        deck.documentProperties.setCustomValue(nil, for: "AlsoNothing")
        #expect(deck.package.parts[DocumentProperties.customURI] == nil)

        // …and writing wires up the content type and the package relationship.
        deck.documentProperties.setCustomValue(.text("now"), for: "Something")
        #expect(deck.package.parts[DocumentProperties.customURI] != nil)
        #expect(deck.package.rels.first(ofType: RelType.customProperties) != nil)

        let reopened = try Presentation(data: try deck.serializedData())
        #expect(reopened.documentProperties.customValue("Something") == .text("now"))
    }

    @Test func setterCreatesAMissingDocPropsPart() throws {
        // Both parts are optional in OPC and often absent from decks other
        // tooling wrote; a setter that silently vanished there would be worse
        // than useless.
        let deck = try Presentation()
        deck.package.removePart(at: PackURI("/docProps/app.xml"))
        #expect(deck.package.parts[PackURI("/docProps/app.xml")] == nil)

        deck.documentProperties.company = "Example Ltd"
        #expect(deck.package.parts[PackURI("/docProps/app.xml")] != nil)
        #expect(deck.package.rels.first(ofType: RelType.extendedProperties) != nil)

        let reopened = try Presentation(data: try deck.serializedData())
        #expect(reopened.documentProperties.company == "Example Ltd")
        #expect(try reopened.validate().isEmpty)
    }

    @Test func propertiesAreDeterministicAndReadsArePristine() throws {
        func build() throws -> Data {
            let deck = try Presentation()
            deck.documentProperties.title = "Same every time"
            deck.documentProperties.modified = stamp
            deck.documentProperties.setCustomValue(.number(1), for: "Build")
            return try deck.serializedData()
        }
        #expect(try build() == build())

        // Reading metadata must not dirty the package.
        let original = try build()
        let reopened = try Presentation(data: original)
        let properties = reopened.documentProperties
        _ = (properties.title, properties.author, properties.created, properties.modified,
             properties.company, properties.custom)
        #expect(try reopened.serializedData() == original)
    }

    @Test func resolvesDocPropsThroughPackageRelationshipsWithoutDuplicatingRels() throws {
        // 1. Non-default docProps URIs routed through /_rels/.rels (core, app, custom).
        let deck = try Presentation()
        deck.documentProperties.title = "Original Title"
        deck.documentProperties.company = "Original Co"
        deck.documentProperties.setCustomValue(.text("prod"), for: "Env")
        _ = try deck.serializedData()

        let coreBytes = try #require(deck.package.parts[PackURI("/docProps/core.xml")]?.blob)
        let appBytes = try #require(deck.package.parts[PackURI("/docProps/app.xml")]?.blob)
        let customBytes = try #require(deck.package.parts[PackURI("/docProps/custom.xml")]?.blob)

        // Relocate all three parts to non-default URIs and repoint /_rels/.rels.
        for (old, new, relType, contentType) in [
            ("/docProps/core.xml", "/docProps/meta.xml", RelType.coreProperties, ContentType.opcCoreProperties),
            ("/docProps/app.xml", "/docProps/ext.xml", RelType.extendedProperties, ContentType.officeExtendedProperties),
            ("/docProps/custom.xml", "/docProps/user.xml", RelType.customProperties, ContentType.officeCustomProperties),
        ] {
            let data = old.hasSuffix("core.xml") ? coreBytes : (old.hasSuffix("app.xml") ? appBytes : customBytes)
            deck.package.removePart(at: PackURI(old))
            for rel in deck.package.rels.all(ofType: relType) { deck.package.rels.remove(rId: rel.rId) }
            deck.package.addPart(uri: PackURI(new), contentType: contentType, blob: data)
            deck.package.rels.add(type: relType, target: String(new.dropFirst()))
        }

        let reopened = try Presentation(data: try deck.serializedData())
        let snapshot = try reopened.serializedData()
        #expect(reopened.documentProperties.title == "Original Title")
        #expect(reopened.documentProperties.company == "Original Co")
        #expect(reopened.documentProperties.customValue("Env") == .text("prod"))
        #expect(try reopened.serializedData() == snapshot)

        // Writing updates the non-default parts in place without creating default copies or duplicate rels.
        reopened.documentProperties.title = "Updated Title"
        reopened.documentProperties.company = "Updated Co"
        reopened.documentProperties.setCustomValue(.text("staging"), for: "Env")
        #expect(reopened.package.parts[PackURI("/docProps/core.xml")] == nil)
        #expect(reopened.package.parts[PackURI("/docProps/app.xml")] == nil)
        #expect(reopened.package.parts[PackURI("/docProps/custom.xml")] == nil)
        #expect(reopened.package.rels.all(ofType: RelType.coreProperties).count == 1)
        #expect(reopened.package.rels.all(ofType: RelType.extendedProperties).count == 1)
        #expect(reopened.package.rels.all(ofType: RelType.customProperties).count == 1)

        let roundTripped = try Presentation(data: try reopened.serializedData())
        #expect(roundTripped.documentProperties.title == "Updated Title")
        #expect(roundTripped.documentProperties.company == "Updated Co")
        #expect(roundTripped.documentProperties.customValue("Env") == .text("staging"))
        #expect(try roundTripped.validate().isEmpty)

        // 2. Recreating a removed default part while its rel remains does not duplicate the rel.
        let recreated = try Presentation()
        recreated.package.removePart(at: PackURI("/docProps/app.xml"))
        recreated.documentProperties.company = "Recreated Co"
        #expect(recreated.package.rels.all(ofType: RelType.extendedProperties).count == 1)

        // 3. Stale dangling rel to a missing part is replaced rather than duplicated when creating core.xml.
        let stale = try Presentation()
        stale.package.removePart(at: PackURI("/docProps/core.xml"))
        for rel in stale.package.rels.all(ofType: RelType.coreProperties) { stale.package.rels.remove(rId: rel.rId) }
        stale.package.rels.add(type: RelType.coreProperties, target: "docProps/missing.xml")
        stale.documentProperties.title = "Recovered"
        #expect(stale.package.rels.all(ofType: RelType.coreProperties).count == 1)
        #expect(stale.package.rels.first(ofType: RelType.coreProperties)?.target == "docProps/core.xml")
        #expect(stale.documentProperties.title == "Recovered")
    }

    @Test func handlesCaseCollidingDocPropsMissingNamespacesInt64AndNonFiniteDecimal() throws {
        // 1. Third-party deck with capitalized /docProps/Core.xml (missing xmlns:cp/dc/dcterms/xsi)
        //    and /docProps/Custom.xml (missing xmlns:vt), without package rels.
        let deck = try Presentation()
        deck.package.removePart(at: PackURI("/docProps/core.xml"))
        for rel in deck.package.rels.all(ofType: RelType.coreProperties) { deck.package.rels.remove(rId: rel.rId) }
        deck.package.addPart(
            uri: PackURI("/docProps/Core.xml"),
            contentType: ContentType.opcCoreProperties,
            blob: Data("""
                <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
                <coreProperties xmlns="http://schemas.openxmlformats.org/package/2006/metadata/core-properties"/>
                """.utf8)
        )
        deck.package.addPart(
            uri: PackURI("/docProps/Custom.xml"),
            contentType: ContentType.officeCustomProperties,
            blob: Data("""
                <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
                <Properties xmlns="http://schemas.openxmlformats.org/officeDocument/2006/custom-properties">
                  <property fmtid="{D5CDD505-2E9C-101B-9397-08002B2CF9AE}" pid="2" name="RawNaN"><vt:r8>nan</vt:r8></property>
                  <property fmtid="{D5CDD505-2E9C-101B-9397-08002B2CF9AE}" pid="3" name="RawInf"><vt:r8>inf</vt:r8></property>
                  <property fmtid="{D5CDD505-2E9C-101B-9397-08002B2CF9AE}" pid="4" name="RawNegInf"><vt:r8>-inf</vt:r8></property>
                  <property fmtid="{D5CDD505-2E9C-101B-9397-08002B2CF9AE}" pid="5" name="RawHex"><vt:r8>0x1p4</vt:r8></property>
                </Properties>
                """.utf8)
        )

        // Read-side non-finite and C99 hex vt:r8 values fall back to .text(...) instead of corrupting .decimal.
        #expect(deck.documentProperties.customValue("RawNaN") == .text("nan"))
        #expect(deck.documentProperties.customValue("RawInf") == .text("inf"))
        #expect(deck.documentProperties.customValue("RawNegInf") == .text("-inf"))
        #expect(deck.documentProperties.customValue("RawHex") == .text("0x1p4"))

        deck.documentProperties.title = "Quarterly"
        deck.documentProperties.keywords = "finance"
        deck.documentProperties.created = stamp
        let bigInt = Int(Int32.max) + 42
        let smallInt = Int(Int32.min) - 42
        deck.documentProperties.setCustomValue(.number(bigInt), for: "LargeID")
        deck.documentProperties.setCustomValue(.number(smallInt), for: "SmallID")
        deck.documentProperties.setCustomValue(.number(Int.max), for: "MaxInt")
        deck.documentProperties.setCustomValue(.number(Int.min), for: "MinInt")
        deck.documentProperties.setCustomValue(.decimal(.nan), for: "BadNaN")
        deck.documentProperties.setCustomValue(.decimal(.infinity), for: "BadInf")
        deck.documentProperties.setCustomValue(.decimal(-.infinity), for: "BadNegInf")

        // Must reuse capitalized parts without creating M1.12 case-colliding lowercase duplicates.
        #expect(deck.package.parts[PackURI("/docProps/core.xml")] == nil)
        #expect(deck.package.parts[PackURI("/docProps/Core.xml")] != nil)
        #expect(deck.package.parts[PackURI("/docProps/custom.xml")] == nil)
        #expect(deck.package.parts[PackURI("/docProps/Custom.xml")] != nil)

        // Explicitly verify all required XML namespace bindings were added to the existing roots.
        let coreRoot = try #require(try deck.package.parts[PackURI("/docProps/Core.xml")]?.dom())
        #expect(coreRoot[attribute: "xmlns:cp"] == "http://schemas.openxmlformats.org/package/2006/metadata/core-properties")
        #expect(coreRoot[attribute: "xmlns:dc"] == "http://purl.org/dc/elements/1.1/")
        #expect(coreRoot[attribute: "xmlns:dcterms"] == "http://purl.org/dc/terms/")
        #expect(coreRoot[attribute: "xmlns:xsi"] == "http://www.w3.org/2001/XMLSchema-instance")

        let customRoot = try #require(try deck.package.parts[PackURI("/docProps/Custom.xml")]?.dom())
        #expect(customRoot[attribute: "xmlns:vt"] == "http://schemas.openxmlformats.org/officeDocument/2006/docPropsVTypes")

        // Large 64-bit Ints must serialize as vt:i8 (not overflowing 32-bit vt:i4), and non-finite Doubles must not serialize as vt:r8.
        for key in ["LargeID", "SmallID", "MaxInt", "MinInt"] {
            let prop = customRoot.children(named: "property").first { $0[attribute: "name"] == key }
            #expect(prop?.childElements.first?.name == "vt:i8")
        }
        #expect(customRoot.children(named: "property").first { $0[attribute: "name"] == "BadNaN" } == nil)
        #expect(customRoot.children(named: "property").first { $0[attribute: "name"] == "BadInf" } == nil)
        #expect(customRoot.children(named: "property").first { $0[attribute: "name"] == "BadNegInf" } == nil)

        // Round-trip must re-parse cleanly with all values intact.
        let bytes = try deck.serializedData()
        let reopened = try Presentation(data: bytes)
        #expect(try reopened.validate().isEmpty)
        #expect(reopened.documentProperties.title == "Quarterly")
        #expect(reopened.documentProperties.keywords == "finance")
        #expect(reopened.documentProperties.created == stamp)
        #expect(reopened.documentProperties.customValue("LargeID") == .number(bigInt))
        #expect(reopened.documentProperties.customValue("SmallID") == .number(smallInt))
        #expect(reopened.documentProperties.customValue("MaxInt") == .number(Int.max))
        #expect(reopened.documentProperties.customValue("MinInt") == .number(Int.min))
        #expect(reopened.documentProperties.customValue("BadNaN") == nil)
        #expect(reopened.documentProperties.customValue("BadInf") == nil)
        #expect(reopened.documentProperties.customValue("BadNegInf") == nil)
    }
}
