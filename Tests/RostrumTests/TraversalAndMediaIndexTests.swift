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
        #expect(try deck.serializedData() == before)
        second[attribute: "r:id"] = originalID
        #expect(deck.outline().slides.map(\.number) == [1, 2, 4])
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
