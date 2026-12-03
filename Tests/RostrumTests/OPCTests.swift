import Foundation
import Testing
@testable import Rostrum

@Suite struct PackURITests {
    @Test func componentsDerive() {
        let uri = PackURI("/ppt/slides/slide1.xml")
        #expect(uri.filename == "slide1.xml")
        #expect(uri.ext == "xml")
        #expect(uri.baseURI == "/ppt/slides")
        #expect(uri.memberName == "ppt/slides/slide1.xml")
        #expect(uri.relsURI.value == "/ppt/slides/_rels/slide1.xml.rels")
    }

    @Test func rootLevelPart() {
        let uri = PackURI("/[Content_Types].xml")
        #expect(uri.baseURI == "/")
        // Package-level rels live at /_rels/.rels; a root part's rels URI still
        // follows the standard pattern.
        #expect(PackURI("/docProps/core.xml").relsURI.value == "/docProps/_rels/core.xml.rels")
    }

    @Test func resolveRelativeTargets() {
        #expect(PackURI.resolve(target: "slideMasters/slideMaster1.xml", relativeTo: "/ppt").value
            == "/ppt/slideMasters/slideMaster1.xml")
        #expect(PackURI.resolve(target: "../slideLayouts/slideLayout1.xml", relativeTo: "/ppt/slideMasters").value
            == "/ppt/slideLayouts/slideLayout1.xml")
        #expect(PackURI.resolve(target: "./theme/theme1.xml", relativeTo: "/ppt").value
            == "/ppt/theme/theme1.xml")
        #expect(PackURI.resolve(target: "/ppt/presentation.xml", relativeTo: "/ignored").value
            == "/ppt/presentation.xml")
        #expect(PackURI.resolve(target: "ppt/presentation.xml", relativeTo: "/").value
            == "/ppt/presentation.xml")
    }

    @Test func relativeReference() {
        let master = PackURI("/ppt/slideMasters/slideMaster1.xml")
        #expect(master.relativeReference(to: PackURI("/ppt/slideLayouts/slideLayout1.xml"))
            == "../slideLayouts/slideLayout1.xml")
        let presentation = PackURI("/ppt/presentation.xml")
        #expect(presentation.relativeReference(to: PackURI("/ppt/slides/slide1.xml"))
            == "slides/slide1.xml")
    }
}

@Suite struct ContentTypesTests {
    @Test func overrideBeatsDefault() throws {
        var map = ContentTypesMap()
        map.setOverride(partName: PackURI("/ppt/presentation.xml"), contentType: ContentType.presentationMain)
        #expect(try map.contentType(for: PackURI("/ppt/presentation.xml")) == ContentType.presentationMain)
        // Falls back to the xml Default for a part with no Override.
        #expect(try map.contentType(for: PackURI("/other/thing.xml")) == "application/xml")
    }

    @Test func unknownExtensionThrows() {
        let map = ContentTypesMap()
        #expect(throws: RostrumError.self) {
            try map.contentType(for: PackURI("/media/image1.png"))
        }
    }

    @Test func parseSerializeRoundTrip() throws {
        var map = ContentTypesMap()
        map.setDefault(extension: "png", contentType: ContentType.png)
        map.setOverride(partName: PackURI("/ppt/presentation.xml"), contentType: ContentType.presentationMain)
        map.setOverride(partName: PackURI("/ppt/slides/slide1.xml"), contentType: ContentType.slide)

        let reparsed = try ContentTypesMap.parse(map.serialized())
        #expect(reparsed.defaults == map.defaults)
        #expect(reparsed.overrides == map.overrides)
        // Deterministic output.
        #expect(map.serialized() == map.serialized())
    }

    @Test func parseDoesNotFabricateUndeclaredXmlOrRelsDefaults() throws {
        let raw = Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Override PartName="/ppt/presentation.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml"/>
        </Types>
        """.utf8)

        var parsed = try ContentTypesMap.parse(raw)
        #expect(parsed.defaults.isEmpty)
        #expect(parsed.declaredContentType(for: PackURI("/ppt/stray.xml")) == nil)
        #expect(parsed.declaredContentType(for: PackURI("/ppt/_rels/presentation.xml.rels")) == nil)
        #expect(throws: RostrumError.self) {
            try parsed.contentType(for: PackURI("/ppt/stray.xml"))
        }
        // Untouched parsed map still re-emits pristine bytes verbatim.
        #expect(parsed.serialized() == raw)

        // Explicitly adding the xml Default must dirty pristine state and emit only xml (not fabricated rels).
        parsed.setDefault(extension: "xml", contentType: "application/xml")
        let rebuilt = parsed.serialized()
        #expect(rebuilt != raw)
        let rebuiltText = String(decoding: rebuilt, as: UTF8.self)
        #expect(rebuiltText.contains(#"<Default Extension="xml" ContentType="application/xml"/>"#))
        #expect(!rebuiltText.contains(#"Extension="rels""#))

        // End-to-end OPCPackage.read must carry an undeclared .xml entry in untypedEntries, not fabricate a Part.
        var zip = ZipWriter()
        zip.addFile(name: "[Content_Types].xml", data: raw)
        zip.addFile(name: "ppt/presentation.xml", data: Data("<p:presentation xmlns:p=\"x\"/>".utf8))
        zip.addFile(name: "ppt/stray.xml", data: Data("<stray/>".utf8))
        let package = try OPCPackage.read(data: try zip.finalize())
        #expect(package.parts[PackURI("/ppt/presentation.xml")] != nil)
        #expect(package.parts[PackURI("/ppt/stray.xml")] == nil)
        #expect(package.untypedEntries.contains { $0.name == "ppt/stray.xml" })
        #expect(package.readWarnings.contains { $0.contains("ppt/stray.xml") })

        // New packages constructed via ContentTypesMap() still seed rels and xml defaults.
        let fresh = ContentTypesMap()
        #expect(fresh.defaults["rels"] == ContentType.opcRelationships)
        #expect(fresh.defaults["xml"] == "application/xml")
    }
}

@Suite struct RelationshipsTests {
    @Test func addAssignsSequentialRIds() {
        let rels = Relationships()
        #expect(rels.add(type: RelType.slideMaster, target: "slideMasters/slideMaster1.xml") == "rId1")
        #expect(rels.add(type: RelType.slide, target: "slides/slide1.xml") == "rId2")
        rels.remove(rId: "rId1")
        // Next id never collides with a live one.
        let next = rels.add(type: RelType.theme, target: "theme/theme1.xml")
        #expect(rels.relationship(withId: next) != nil)
        #expect(Set(rels.items.map(\.rId)).count == rels.items.count)
    }

    @Test func parseSerializeRoundTrip() throws {
        let rels = Relationships()
        rels.add(type: RelType.slide, target: "slides/slide1.xml")
        rels.add(type: RelType.hyperlink, target: "https://example.com/", isExternal: true)

        let reparsed = try Relationships.parse(rels.serialized())
        #expect(reparsed.items == rels.items)
        #expect(reparsed.first(ofType: RelType.hyperlink)?.isExternal == true)
    }
}

@Suite struct OPCPackageTests {
    @Test func serializeReadRoundTrip() throws {
        let package = OPCPackage()
        let part = package.addPart(
            uri: PackURI("/ppt/presentation.xml"),
            contentType: ContentType.presentationMain,
            blob: Data("<p:presentation xmlns:p=\"x\"/>".utf8))
        part.rels.add(type: RelType.slide, target: "slides/slide1.xml")
        package.addPart(
            uri: PackURI("/ppt/slides/slide1.xml"),
            contentType: ContentType.slide,
            blob: Data("<p:sld xmlns:p=\"x\"/>".utf8))
        package.rels.add(type: RelType.officeDocument, target: "ppt/presentation.xml")

        let reread = try OPCPackage.read(data: package.serialize())
        #expect(Set(reread.parts.keys) == Set(package.parts.keys))
        let main = try reread.mainDocumentPart()
        #expect(main.uri.value == "/ppt/presentation.xml")
        #expect(main.contentType == ContentType.presentationMain)
        #expect(main.rels.first(ofType: RelType.slide)?.target == "slides/slide1.xml")
        #expect(main.blob == part.blob)
    }

    @Test func missingContentTypesRejected() throws {
        var zip = ZipWriter()
        zip.addFile(name: "ppt/presentation.xml", data: Data("<x/>".utf8))
        #expect(throws: RostrumError.self) {
            try OPCPackage.read(data: try zip.finalize())
        }
    }

    @Test func relatedPartTraversal() throws {
        let package = try MinimalTemplate.makePackage()
        let presentation = try package.mainDocumentPart()
        let master = try presentation.related(by: RelType.slideMaster, in: package)
        #expect(master.uri.value == "/ppt/slideMasters/slideMaster1.xml")
        let theme = try master.related(by: RelType.theme, in: package)
        #expect(theme.uri.value == "/ppt/theme/theme1.xml")
    }

    /// A part that gets edited is rebuilt from its DOM, so anything the DOM
    /// cannot hold is gone at that moment. Comments and processing
    /// instructions are the plainest case of XML Rostrum does not model, and
    /// the round-trip promise is about exactly that XML.
    @Test func editingAPartKeepsTheMarkupItDoesNotModel() throws {
        let original = Data("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>\r
            <?mso-application progid="PowerPoint.Show"?><!-- produced elsewhere -->\
            <p:sld xmlns:p="x"><!-- keep me --><p:cSld/></p:sld>
            """.utf8)
        let part = Part(uri: PackURI("/ppt/slides/slide1.xml"),
                        contentType: ContentType.slide, blob: original)
        // Untouched, the original bytes stand.
        part.flushIfDirty()
        #expect(part.blob == original)

        try part.dom().appendElement(XML.Element("p:extLst"))
        part.markDirty()
        part.flushIfDirty()
        #expect(part.blob != original)
        let rebuilt = String(decoding: part.blob, as: UTF8.self)
        #expect(rebuilt.contains(#"<?mso-application progid="PowerPoint.Show"?>"#))
        #expect(rebuilt.contains("<!-- produced elsewhere -->"))
        #expect(rebuilt.contains("<!-- keep me -->"))
        #expect(rebuilt.hasSuffix("<!-- keep me --><p:cSld/><p:extLst/></p:sld>"))
        // Still well-formed, and stable on a second pass.
        let reread = try XML.parseDocument(part.blob)
        #expect(XML.document(reread) == part.blob)
    }

    @Test func partLookupTriesVerbatimThenFallsBackToPercentDecoded() throws {
        let package = OPCPackage()
        let rawImage = package.addPart(
            uri: PackURI("/ppt/media/my image.png"),
            contentType: ContentType.png,
            blob: Data([0x89, 0x50, 0x4E, 0x47])
        )
        let encodedTarget = PackURI.resolve(target: "../media/my%20image.png", relativeTo: "/ppt/slides")
        #expect(encodedTarget.value == "/ppt/media/my%20image.png")
        #expect(try package.part(at: encodedTarget) === rawImage)

        // When both verbatim and decoded parts exist, verbatim always wins.
        let verbatimSlide = package.addPart(
            uri: PackURI("/ppt/slides/slide%31.xml"),
            contentType: ContentType.slide,
            blob: Data("<p:sld xmlns:p=\"x\" id=\"verbatim\"/>".utf8)
        )
        let decodedSlide = package.addPart(
            uri: PackURI("/ppt/slides/slide1.xml"),
            contentType: ContentType.slide,
            blob: Data("<p:sld xmlns:p=\"x\" id=\"decoded\"/>".utf8)
        )
        #expect(try package.part(at: PackURI("/ppt/slides/slide%31.xml")) === verbatimSlide)
        #expect(try package.part(at: PackURI("/ppt/slides/slide1.xml")) === decodedSlide)

        // Path-traversal or slash-injecting escapes never fall back.
        #expect(PackURI("/ppt/slides/%2E%2E/presentation.xml").percentDecoded == nil)
        #expect(PackURI("/ppt/slides/a%2Fb.xml").percentDecoded == nil)
    }

    @Test func untouchedPartsPreserveOriginalCompressionMethodOnSave() throws {
        let repeatedJPEG = Data(repeating: 0x42, count: 512)
        let deflated = Deflate.deflate(repeatedJPEG)
        #expect(deflated.count < repeatedJPEG.count)

        var contentTypes = ContentTypesMap()
        contentTypes.setDefault(extension: "jpeg", contentType: ContentType.jpeg)
        contentTypes.setOverride(partName: PackURI("/ppt/presentation.xml"), contentType: ContentType.presentationMain)

        let rels = Relationships()
        rels.add(type: RelType.officeDocument, target: "ppt/presentation.xml")

        var writer = ZipWriter()
        writer.addFile(name: PackURI.contentTypes.memberName, data: contentTypes.serialized())
        writer.addFile(name: PackURI.packageRels.memberName, data: rels.serialized())
        writer.addFile(name: "ppt/presentation.xml", data: Data("<p:presentation xmlns:p=\"x\"/>".utf8))
        writer.addFile(
            name: "ppt/media/foreign.jpeg",
            payload: ZipWriter.Payload(
                data: deflated,
                method: 8,
                size: UInt32(repeatedJPEG.count),
                crc: CRC32.checksum(repeatedJPEG)
            )
        )

        let package = try OPCPackage.read(data: try writer.finalize())
        let resaved = try ZipReader(data: try package.serialize())
        let untouchedEntry = try #require(resaved.allEntries.first { $0.name == "ppt/media/foreign.jpeg" })
        #expect(untouchedEntry.method == 8)
        #expect(try resaved.data(forEntry: "ppt/media/foreign.jpeg") == repeatedJPEG)

        // Mutating the blob re-applies Rostrum's storedExtensions policy (STORED for JPEG).
        let part = try package.part(at: PackURI("/ppt/media/foreign.jpeg"))
        part.replaceBlob(Data(repeating: 0x24, count: 512))
        let afterReplace = try ZipReader(data: try package.serialize())
        let replacedEntry = try #require(afterReplace.allEntries.first { $0.name == "ppt/media/foreign.jpeg" })
        #expect(replacedEntry.method == 0)
    }

    @Test func orphanAuditAndPruneRemovesUnreachablePartsWhileKeepingReachableGraph() throws {
        let deck = try Presentation()
        #expect(deck.orphanPartURIs.isEmpty)

        let orphanURI = PackURI("/ppt/media/dangling.png")
        _ = deck.package.addPart(uri: orphanURI, contentType: ContentType.png, blob: Data([1, 2, 3, 4]))
        #expect(deck.orphanPartURIs == [orphanURI])

        // Without prune(), saving preserves unreferenced parts for round-trip safety.
        let unpruned = try Presentation(data: deck.serializedData())
        #expect(unpruned.orphanPartURIs == [orphanURI])

        // Opt-in prune() removes unreachable parts and returns their sorted URIs.
        let removed = deck.prune()
        #expect(removed == [orphanURI])
        #expect(deck.orphanPartURIs.isEmpty)
        let pruned = try Presentation(data: deck.serializedData())
        #expect((try? pruned.package.part(at: orphanURI)) == nil)
    }
}

