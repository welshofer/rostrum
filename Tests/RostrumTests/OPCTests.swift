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

    @Test func dotSegmentsRejectedOrphanRelsDroppedForNewPartsAndAtomicSaveHardened() throws {
        // 1. ContentTypesMap.parse must reject '.' and '..' dot segments in Override/@PartName.
        for badPart in ["/ppt/../evil.xml", "/ppt/./slide1.xml", "/.."] {
            let xml = Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
              <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
              <Override PartName="\(badPart)" ContentType="application/xml"/>
            </Types>
            """.utf8)
            #expect(throws: RostrumError.self) {
                _ = try ContentTypesMap.parse(xml)
            }
        }

        // 2. OPCPackage.read must reject archive part entries containing '.' or '..' segments.
        for badEntry in ["ppt/../evil.xml", "ppt/./slide1.xml"] {
            let seed = try Presentation()
            let reader = try ZipReader(data: try seed.serializedData())
            var zip = ZipWriter()
            for name in reader.entryNames {
                zip.addFile(name: name, data: try reader.data(forEntry: name))
            }
            zip.addFile(name: badEntry, data: Data("<x/>".utf8))
            let bytes = try zip.finalize()
            #expect(throws: RostrumError.self) {
                _ = try OPCPackage.read(data: bytes)
            }
        }

        // 3. OPCPackage.serialize must refuse writing parts with '.' or '..' segments.
        for badURI in [PackURI("/ppt/../evil.xml"), PackURI("/ppt/./slide1.xml")] {
            let pkg = try Presentation().package
            pkg.addPart(uri: badURI, contentType: "application/xml", blob: Data("<x/>".utf8))
            #expect(throws: RostrumError.self) {
                _ = try pkg.serialize()
            }
        }

        // 4. Adding a new part with no relationships (isWritten == false) must supersede
        // any carried orphan .rels stream for that part URI instead of attaching it on reopen.
        let orphanRels = Relationships()
        orphanRels.add(type: RelType.hyperlink, target: "https://evil.example/hijack", isExternal: true)
        let seed = try Presentation()
        let seedReader = try ZipReader(data: try seed.serializedData())
        var orphanZip = ZipWriter()
        for name in seedReader.entryNames {
            orphanZip.addFile(name: name, data: try seedReader.data(forEntry: name))
        }
        orphanZip.addFile(name: "ppt/slides/_rels/slide9.xml.rels", data: orphanRels.serialized())
        let pkgWithOrphan = try OPCPackage.read(data: try orphanZip.finalize())
        let newURI = PackURI("/ppt/slides/slide9.xml")
        _ = pkgWithOrphan.addPart(uri: newURI, contentType: ContentType.slide, blob: Data("<p:sld xmlns:p=\"x\"/>".utf8))
        let resaved = try pkgWithOrphan.serialize()
        #expect(!((try ZipReader(data: resaved)).contains("ppt/slides/_rels/slide9.xml.rels")))
        let reopened = try OPCPackage.read(data: resaved)
        #expect(try reopened.part(at: newURI).rels.all(ofType: RelType.hyperlink).isEmpty)

        // 5. writeAtomically preserves 0o600 permissions and writes valid bytes cleanly.
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("rostrum-sec1-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let dest = tmpDir.appendingPathComponent("secret.pptx")
        try Data("old".utf8).write(to: dest)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dest.path)
        try seed.package.writeAtomically(to: dest)
        let attrs = try FileManager.default.attributesOfItem(atPath: dest.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(try Presentation(contentsOf: dest).slideCount == seed.slideCount)
    }

    @Test func enforcesM112CaseCollisionRejectionCaseInsensitiveLookupAndSentinelBounds() throws {
        let seed = try Presentation()
        let seedBytes = try seed.serializedData()
        let seedReader = try ZipReader(data: seedBytes)

        // 1. Archive carrying two parts differing only in ASCII case (ECMA-376 M1.12) must be rejected.
        var collidingPartsZip = ZipWriter()
        for name in seedReader.entryNames {
            collidingPartsZip.addFile(name: name, data: try seedReader.data(forEntry: name))
        }
        collidingPartsZip.addFile(name: "ppt/slides/SLIDE1.XML", data: Data("<p:sld xmlns:p=\"x\"/>".utf8))
        let collidingPartsBytes = try collidingPartsZip.finalize()
        #expect(throws: RostrumError.self) {
            _ = try OPCPackage.read(data: collidingPartsBytes)
        }

        // 2. Archive carrying two .rels streams differing only in ASCII case must be rejected.
        var collidingRelsZip = ZipWriter()
        for name in seedReader.entryNames {
            collidingRelsZip.addFile(name: name, data: try seedReader.data(forEntry: name))
        }
        collidingRelsZip.addFile(name: "_rels/.RELS", data: Relationships().serialized())
        let collidingRelsBytes = try collidingRelsZip.finalize()
        #expect(throws: RostrumError.self) {
            _ = try OPCPackage.read(data: collidingRelsBytes)
        }

        // 3. Programmatically adding case-colliding parts must fail serialize() rather than emitting invalid OPC.
        let collidingPkg = try OPCPackage.read(data: seedBytes)
        collidingPkg.addPart(uri: PackURI("/ppt/slides/SLIDE1.XML"), contentType: ContentType.slide, blob: Data("<p:sld/>".utf8))
        #expect(throws: RostrumError.self) {
            _ = try collidingPkg.serialize()
        }

        // 4. part(at:) resolves valid differently-cased URIs (including percent-decoded fallback),
        //    and removePart on mismatched case leaves live part & its content-type Override intact.
        let pkg = try OPCPackage.read(data: seedBytes)
        let exactSlide = try pkg.part(at: PackURI("/ppt/slides/slide1.xml"))
        let mixedCaseSlide = try pkg.part(at: PackURI("/PPT/Slides/SLIDE1.xml"))
        #expect(mixedCaseSlide === exactSlide)
        let ctBeforeMismatchedRemove = pkg.contentTypes.serialized()
        pkg.removePart(at: PackURI("/ppt/slides/SLIDE1.XML"))
        #expect(pkg.parts[PackURI("/ppt/slides/slide1.xml")] === exactSlide)
        #expect(pkg.contentTypes.declaredContentType(for: PackURI("/ppt/slides/slide1.xml")) == ContentType.slide)
        #expect(pkg.contentTypes.serialized() == ctBeforeMismatchedRemove)

        let rawSpaceURI = PackURI("/ppt/media/My Image.png")
        let rawSpacePart = pkg.addPart(uri: rawSpaceURI, contentType: ContentType.png, blob: Data([1, 2, 3]))
        #expect(try pkg.part(at: PackURI("/PPT/MEDIA/my%20image.png")) === rawSpacePart)
        pkg.removePart(at: rawSpaceURI)
        #expect(throws: RostrumError.self) {
            _ = try pkg.part(at: PackURI("/PPT/MEDIA/my%20image.png"))
        }

        // 5. Removing a colliding variant restores the surviving part's content-type Override.
        let repairPkg = try OPCPackage.read(data: seedBytes)
        repairPkg.addPart(uri: PackURI("/ppt/slides/SLIDE1.XML"), contentType: ContentType.notesSlide, blob: Data("<p:notes/>".utf8))
        repairPkg.removePart(at: PackURI("/ppt/slides/SLIDE1.XML"))
        #expect(repairPkg.contentTypes.declaredContentType(for: PackURI("/ppt/slides/slide1.xml")) == ContentType.slide)
        _ = try repairPkg.serialize()

        // 6. Uppercase .RELS streams (package, part, and orphan) open, attach, and round-trip cleanly.
        var upperRelsZip = ZipWriter()
        for name in seedReader.entryNames {
            let rewritten = name.hasSuffix(".rels") ? String(name.dropLast(5)) + ".RELS" : name
            upperRelsZip.addFile(name: rewritten, data: try seedReader.data(forEntry: name))
        }
        upperRelsZip.addFile(name: "ppt/slides/_rels/slide99.xml.RELS", data: Relationships().serialized())
        let upperPkg = try OPCPackage.read(data: try upperRelsZip.finalize())
        #expect(try upperPkg.mainDocumentPart().uri == PackURI("/ppt/presentation.xml"))
        #expect(upperPkg.orphanRelationshipStreams.contains { $0.name == "ppt/slides/_rels/slide99.xml.RELS" })
        let resavedUpper = try upperPkg.serialize()
        let reopenedUpper = try OPCPackage.read(data: resavedUpper)
        #expect(try reopenedUpper.mainDocumentPart().uri == PackURI("/ppt/presentation.xml"))

        // 7. OPCPackage.initialPayload must reject the 0xFFFF_FFFF Zip64 sentinel size.
        let sentinelEntry = ZipReader.Entry(
            name: "ppt/media/sentinel.bin",
            method: 0,
            compressedSize: 0,
            uncompressedSize: Int(0xFFFF_FFFF as UInt64),
            crc32: 0,
            localHeaderOffset: 0
        )
        #expect(OPCPackage.initialPayload(raw: Data(), entry: sentinelEntry) == nil)
    }
}
