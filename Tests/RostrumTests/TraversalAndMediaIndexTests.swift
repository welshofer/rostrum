import Foundation
import Testing
@testable import Rostrum

@Suite struct TraversalAndMediaIndexTests {
    @Test func iteratorSeesFreshDOMBetweenOperations() throws {
        let p = try Presentation(); _ = try p.slides.add()
        let iterator = p.slides.makeIterator()
        _ = try p.slides.add()
        #expect(Array(IteratorSequence(iterator)).count == 2)
        #expect(Array(p.slides).count == 3)
        let ids = try p.package.mainDocumentPart().dom().firstChild(named: "p:sldIdLst")!
        ids.removeChild(ids.childElements[0])
        #expect(Array(p.slides).count == 2)
    }

    @Test func bulkReadsPreserveBrokenSlotsAndOnlyCountResolvedBackgrounds() throws {
        let deck = try Presentation()
        for _ in 1..<4 { try deck.slides.add() }
        let slides = Array(deck.slides)
        try slides[0].setBackground(.solid(Color("125588")))
        try slides[3].setBackground(.solid(Color("125588")))
        let ids = try #require(deck.presentationPart.dom().firstChild(named: "p:sldIdLst"))
        ids.children.insert(.text("\n"), at: 0)
        let second = ids.childElements[1]
        let originalID = try #require(second[attribute: "r:id"])
        let iterator = deck.slides.makeIterator()
        second[attribute: "r:id"] = "missing"
        deck.presentationPart.markDirty()
        deck.package.removePart(at: slides[2].part.uri)

        // The old snapshot remembers the second target but observes removal of the third part.
        #expect(IteratorSequence(iterator).map(\.part.uri) == [slides[0], slides[1], slides[3]].map(\.part.uri))
        #expect(deck.slides.map(\.part.uri) == [slides[0], slides[3]].map(\.part.uri))
        #expect(deck.prevailingBackground == Color("125588"))
        let before = try deck.serializedData()
        let outline = deck.outline()
        #expect(outline.slides.map(\.number) == [1, 4])
        #expect(outline.slides.map(\.folderName) == ["slide-01", "slide-04"])
        let expectedWarnings = [1, 2].compactMap { index -> String? in
            do { _ = try deck.slides[index]; return nil }
            catch { return "slide \(index + 1) could not be read: \(error)" }
        }
        #expect(expectedWarnings.count == 2)
        #expect(outline.warnings == expectedWarnings)
        let window = deck.slides.indexedSnapshot(from: 1, limit: 2)
        let errors = window.compactMap { entry -> String? in
            guard case .failure(let error) = entry else { return nil }
            return String(describing: error)
        }
        #expect(window.count == 2)
        #expect(errors.enumerated().map { "slide \($0.offset + 2) could not be read: \($0.element)" } == expectedWarnings)
        #expect(deck.slides.indexedSnapshot(from: .max).isEmpty)
        #expect(deck.slides.indexedSnapshot(limit: 0).isEmpty)
        #expect(try deck.slides.indexedSnapshot(from: -1, limit: 1).map { try $0.get().part.uri } == [slides[0].part.uri])
        #expect(try deck.serializedData() == before)
        second[attribute: "r:id"] = originalID
        #expect(deck.outline().slides.map(\.number) == [1, 2, 4])
        #expect(throws: RostrumError.self) { _ = try window.first?.get() }
        let refreshed = deck.slides.indexedSnapshot(from: 1, limit: 1)
        #expect(try refreshed.first?.get().part.uri == slides[1].part.uri)
    }

    @Test(arguments: ["master", "external", "wrong relationship", "wrong part", "missing ID", "missing relationship"])
    func invalidSlideTargetsCannotBeReadCopiedOrDeleted(kind: String) throws {
        let source = try Presentation()
        let second = try source.slides.add()
        try source.setSections([("Both", 0)])
        let main = source.presentationPart
        let entry = try #require(try main.dom().firstChild(named: "p:sldIdLst")?.childElements.first)
        let master = try #require(main.rels.first(ofType: RelType.slideMaster))
        let slide = try #require(main.rels.first(ofType: RelType.slide))
        switch kind {
        case "master": entry[attribute: "r:id"] = master.rId
        case "missing ID": entry[attribute: "r:id"] = nil
        case "missing relationship": entry[attribute: "r:id"] = "missing"
        case "external":
            entry[attribute: "r:id"] = main.rels.add(type: RelType.slide, target: slide.target, isExternal: true)
        case "wrong relationship":
            entry[attribute: "r:id"] = main.rels.add(type: RelType.image, target: slide.target)
        default:
            entry[attribute: "r:id"] = main.rels.add(type: RelType.slide, target: master.target)
        }
        main.markDirty()
        let bytes = try source.serializedData()
        let deck = try Presentation(data: bytes)
        #expect(deck.slides.count == 2)
        #expect(throws: RostrumError.self) { _ = try deck.slides[0] }
        #expect(deck.slides.map(\.part.uri) == [second.part.uri])
        #expect(try deck.sections[0].slides.map(\.part.uri) == [second.part.uri])
        let outline = deck.outline()
        #expect(outline.slides.map(\.number) == [2])
        #expect(outline.warnings.first?.hasPrefix("slide 1 could not be read:") == true)

        let destination = try Presentation()
        let original = try destination.serializedData()
        #expect(throws: RostrumError.self) { _ = try destination.slides.importAll(from: deck) }
        #expect(try destination.serializedData() == original)
        let copy = try Presentation(data: bytes)
        #expect(throws: RostrumError.self) { _ = try copy.slides.duplicate(at: 0) }
        #expect(try copy.serializedData() == bytes)
        let parts = Set(deck.package.parts.keys)
        let relationships = deck.presentationPart.rels.items
        #expect(throws: RostrumError.self) { try deck.slides.remove(at: 0) }
        #expect(Set(deck.package.parts.keys) == parts)
        #expect(deck.presentationPart.rels.items == relationships)
        #expect(try deck.serializedData() == bytes)
    }

    @Test func slideReferencesKeepPackageLookupAndMediaTypeSemantics() throws {
        let source = try Presentation()
        let slide = try source.slides[0]
        let main = source.presentationPart
        let id = try #require(main.rels.first(ofType: RelType.slide)?.rId)
        main.rels.remove(rId: id)
        main.rels.add(rId: id, type: RelType.slide, target: "SLIDES/slide%31.xml")
        let type = ContentType.slide.uppercased() + "; charset=UTF-8"
        source.package.contentTypes.setOverride(partName: slide.part.uri, contentType: type)
        let deck = try Presentation(data: source.serializedData())
        #expect(try deck.slides[0].part.contentType == type)
        #expect(deck.slides.map(\.part.uri) == [slide.part.uri])
        try deck.slides.remove(at: 0)
        #expect(deck.package.parts[slide.part.uri] == nil)
        #expect(deck.slides.count == 0)
    }

    @Test(arguments: ["shared ID", "duplicate record", "alias target", "extra owner"])
    func removingASharedPresentationTargetRefusesBeforeMutation(kind: String) throws {
        let source = try Presentation()
        try source.slides[0].setNotes("Keep these notes")
        try source.slides.add()
        try source.setSections([("First", 0), ("Second", 1)])
        let main = source.presentationPart
        let entries = try #require(try main.dom().firstChild(named: "p:sldIdLst")).childElements
        let firstID = try #require(entries[0][attribute: "r:id"])
        switch kind {
        case "shared ID": entries[1][attribute: "r:id"] = firstID
        case "duplicate record":
            main.rels.add(rId: firstID, type: "urn:other", target: "unrelated", isExternal: true)
        case "alias target":
            entries[1][attribute: "r:id"] = main.rels.add(type: RelType.slide, target: "SLIDES/slide%31.xml")
        default:
            main.rels.add(type: "urn:other", target: "./slides/slide1.xml")
        }
        main.markDirty()
        let bytes = try source.serializedData()
        let deck = try Presentation(data: bytes)
        let before = deck.slides.map(\.part.uri)
        #expect(before.count == 2)
        #expect(throws: RostrumError.self) { try deck.slides.remove(at: 0) }
        #expect(deck.slides.map(\.part.uri) == before)
        #expect(try deck.slides[0].notesText == "Keep these notes")
        #expect(deck.sections.map(\.slideIndices) == [[0], [1]])
        #expect(!deck.presentationPart.isDirty)
        #expect(try deck.serializedData() == bytes)
    }

    @Test func removingASlideDistinguishesLiteralPartsFromEncodedFallbacks() throws {
        let deck = try Presentation()
        let first = try deck.slides[0].part
        let literal = deck.package.addPart(uri: PackURI("/ppt/slides/slide%31.xml"),
                                           contentType: ContentType.slide, blob: try first.decodedData())
        let rels = deck.presentationPart.rels
        let encoded = rels.add(type: "urn:literal", target: "slides/slide%31.xml")
        let external = rels.add(type: RelType.slide, target: "slides/slide1.xml", isExternal: true)
        try deck.slides.remove(at: 0)
        #expect(deck.package.parts[first.uri] == nil)
        #expect(deck.package.parts[literal.uri] === literal)
        #expect(rels.relationship(withId: encoded) != nil)
        #expect(rels.relationship(withId: external)?.isExternal == true)
    }

    @Test(arguments: ["encoded", "case", "duplicate ID"])
    func removalChecksLiveAliasesAfterAnUnrelatedDeletion(kind: String) throws {
        let deck = try Presentation()
        let first = try deck.slides[0].part
        try deck.slides.add()
        let rels = deck.presentationPart.rels
        var shadow: PackURI?
        if kind == "duplicate ID" {
            let id = try #require(rels.first(ofType: RelType.slide)?.rId)
            rels.add(rId: id, type: "urn:other", target: "other.bin", isExternal: true)
        } else {
            let target = kind == "encoded" ? "slides/slide%31.xml" : "SLIDES/slide1.xml"
            let uri = PackURI("/ppt/" + target)
            deck.package.addPart(uri: uri, contentType: ContentType.slide, blob: try first.decodedData())
            rels.add(type: "urn:other", target: target)
            shadow = uri
        }
        try deck.slides.remove(at: 1)
        // The same relationship now resolves by fallback to the remaining slide.
        if let shadow { deck.package.removePart(at: shadow) }
        let before = try deck.serializedData()
        #expect(throws: RostrumError.self) { try deck.slides.remove(at: 0) }
        #expect(try deck.serializedData() == before)
    }

    @Test func throwingBulkOperationsKeepOriginalIndicesAndStopAtBrokenSlots() throws {
        let deck = try Presentation()
        let first = try deck.slides[0]
        try deck.slides.add()
        let third = try deck.slides.add()
        let list = try #require(deck.presentationPart.dom().firstChild(named: "p:sldIdLst"))
        list.children.insert(.text("\n"), at: 0)
        let second = list.childElements[1]
        let id = try #require(second[attribute: "r:id"])
        second[attribute: "r:id"] = "missing"
        try deck.showSlideNumbers(from: 2)
        try deck.showDate(from: Int.max)
        #expect(first.shapes.count == 0)
        #expect(third.shapes.count == 1)
        #expect(try third.part.dom().textContent.contains("3"))
        #expect(throws: RostrumError.self) { try deck.footer("Footer", from: Int.min) }
        #expect(first.shapes.count == 1)
        #expect(third.shapes.count == 1)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(throws: RostrumError.self) { try deck.exportSVG(to: dir) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["slide-01.svg"])
        second[attribute: "r:id"] = id
        let urls = try deck.exportSVG(to: dir)
        #expect(urls.map(\.lastPathComponent) == ["slide-01.svg", "slide-02.svg", "slide-03.svg"])
        for (index, url) in urls.enumerated() {
            #expect(try String(contentsOf: url, encoding: .utf8) == deck.renderSVG(slideAt: index))
        }
    }

    @Test func mediaIndexInvalidatesOnEveryByteAndMembershipChange() throws {
        let p = OPCPackage()
        let a = Data([1,2,3]), b = Data([4,5,6])
        let high = p.addPart(uri: PackURI("/ppt/media/z.png"), contentType: "image/png", blob: a)
        #expect(p.matchingMedia(for: a) === high)
        let low = p.addPart(uri: PackURI("/ppt/media/a.png"), contentType: "image/png", blob: a)
        #expect(p.matchingMedia(for: a) === low)
        low.replaceBlob(b)
        #expect(p.matchingMedia(for: a) === high)
        #expect(p.matchingMedia(for: b) === low)
        p.removePart(at: high.uri)
        #expect(p.matchingMedia(for: a) == nil)
        let replacement = p.addPart(uri: low.uri, contentType: "image/png", blob: a)
        #expect(p.matchingMedia(for: b) == nil)
        #expect(p.matchingMedia(for: a) === replacement)
    }
    @Test func mediaIndexChecksBytesAfterFingerprintCollision() throws {
        // Deliberately equal CRC32 (the final four bytes compensate the prefix).
        let a = Data([0x70,0x6c,0x75,0x6d,0x6c,0x65,0x73,0x73])
        let b = Data([0x62,0x75,0x63,0x6b,0x65,0x72,0x6f,0x6f])
        #expect(a.count == b.count)
        #expect(CRC32.checksum(a) == CRC32.checksum(b))
        let p = OPCPackage()
        let first = p.addPart(uri: PackURI("/ppt/media/a.png"), contentType: "image/png", blob: a)
        let second = p.addPart(uri: PackURI("/ppt/media/b.png"), contentType: "image/png", blob: b)
        #expect(p.matchingMedia(for: a) === first)
        #expect(p.matchingMedia(for: b) === second)
    }
}
