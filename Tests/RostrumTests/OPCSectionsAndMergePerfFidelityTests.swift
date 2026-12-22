import Foundation
import Testing
@testable import Rostrum

@Suite struct OPCSectionsAndMergePerfFidelityTests {
    private let tinyPNG = Data(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScLbtAAAAABJRU5ErkJggg=="
    )!

    @Test func deckMergeAvoidsCaseCollisionsWithExistingPartsAndUntypedEntries() throws {
        // 1. Existing uppercase part in dest.parts must not be collided with case-insensitively.
        let dest = try Presentation()
        dest.package.addPart(
            uri: PackURI("/ppt/slides/Slide2.xml"),
            contentType: ContentType.slide,
            blob: Data("<p:sld xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\"/>".utf8)
        )
        let source = try Presentation()
        let srcSlide = try source.slides[0]
        _ = try srcSlide.shapes.addPicture(tinyPNG, frame: Rect(x: .zero, y: .zero, width: .inches(1), height: .inches(1)))
        dest.package.addPart(
            uri: PackURI("/ppt/media/Image1.PNG"),
            contentType: ContentType.png,
            blob: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00]) // distinct bytes so no media dedup
        )

        _ = try dest.slides.import(from: source, at: 0)
        let lowerPartURIs = dest.package.parts.keys.map { $0.value.lowercased() }
        #expect(Set(lowerPartURIs).count == lowerPartURIs.count, "M1.12 case collision among dest.package.parts")
        #expect(dest.package.parts[PackURI("/ppt/slides/slide2.xml")] == nil)
        #expect(dest.package.parts[PackURI("/ppt/media/image1.png")] == nil)

        // 2. Untyped entries in dest ZIP must also be avoided case-insensitively.
        let baseData = try Presentation().serializedData()
        let reader = try ZipReader(data: baseData)
        var writer = ZipWriter()
        for name in reader.entryNames {
            var bytes = try reader.data(forEntry: name)
            if name == "[Content_Types].xml" {
                let text = String(decoding: bytes, as: UTF8.self)
                    .replacingOccurrences(of: #"<Default Extension="xml" ContentType="application/xml"/>"#, with: "")
                bytes = Data(text.utf8)
            }
            writer.addFile(name: name, data: bytes)
        }
        writer.addFile(name: "ppt/slides/Slide2.xml", data: Data("<untyped/>".utf8))
        writer.addFile(name: "ppt/media/Image1.PNG", data: Data([1, 2, 3, 4]))
        let untypedDest = try Presentation(data: try writer.finalize())
        #expect(untypedDest.package.untypedEntries.count == 2)

        _ = try untypedDest.slides.import(from: source, at: 0)
        #expect(untypedDest.package.parts[PackURI("/ppt/slides/slide2.xml")] == nil)
        #expect(untypedDest.package.parts[PackURI("/ppt/media/image1.png")] == nil)

        let saved = try untypedDest.serializedData()
        let outZip = try ZipReader(data: saved)
        let lowerEntries = outZip.entryNames.map { $0.lowercased() }
        #expect(Set(lowerEntries).count == lowerEntries.count, "M1.12 case collision in merged ZIP entries")
        let roundTrip = try Presentation(data: saved)
        #expect(roundTrip.package.contentTypes.declaredContentType(for: PackURI("/ppt/media/Image1.PNG")) == nil)
        #expect(try roundTrip.package.part(at: PackURI("/ppt/media/image2.png")).contentType == ContentType.png)
    }

    @Test func importedMediaDoesNotAdoptTypeFromFilenameOrUnrelatedEqualBytes() throws {
        let source = try Presentation()
        let image = try source.slides[0].shapes.addPicture(tinyPNG,
            frame: Rect(x: .zero, y: .zero, width: .inches(1), height: .inches(1)))
        let dest = try Presentation()
        let other = PackURI("/ppt/media/opaque.png")
        dest.package.addPart(uri: other, contentType: "application/octet-stream", blob: tinyPNG)
        dest.package.contentTypes.setDefault(extension: "png", contentType: "application/octet-stream")
        dest.package.contentTypes.removeOverride(partName: other)
        try dest.slides.import(from: source, at: 0)
        let reopened = try Presentation(data: dest.serializedData())
        let imported = try #require(reopened.slides[1].shapes.all.compactMap { $0 as? Picture }.first?.imagePart)
        #expect(try reopened.package.part(at: other).contentType == "application/octet-stream")
        #expect(imported.uri != other && imported.contentType == image.imagePart?.contentType)
        #expect(imported.blob == tinyPNG)
    }

    @Test func opcPackageRemovePartPromotesCaseCollidingURIsCorrectly() throws {
        let pkg = OPCPackage()
        let upper = PackURI("/ppt/custom/Item1.xml")
        let lower = PackURI("/ppt/custom/item1.xml")
        let mixed = PackURI("/ppt/custom/ITEM1.xml")

        pkg.addPart(uri: upper, contentType: "application/xml", blob: Data("A".utf8))
        pkg.addPart(uri: lower, contentType: "application/xml", blob: Data("B".utf8))
        pkg.addPart(uri: mixed, contentType: "application/xml", blob: Data("C".utf8))

        // Remove the non-canonical colliding entry first.
        pkg.removePart(at: lower)
        #expect((try pkg.part(at: PackURI("/ppt/custom/iTeM1.xml"))).uri == upper)

        // Remove the canonical entry — remaining mixed entry must be promoted.
        pkg.removePart(at: upper)
        #expect((try pkg.part(at: PackURI("/ppt/custom/item1.xml"))).uri == mixed)
        #expect(pkg.hasPartCaseInsensitive(PackURI("/ppt/custom/item1.xml")))

        // Remove the final entry — lookup must now throw partMissing.
        pkg.removePart(at: mixed)
        #expect(!pkg.hasPartCaseInsensitive(PackURI("/ppt/custom/item1.xml")))
        #expect(throws: RostrumError.self) {
            _ = try pkg.part(at: PackURI("/ppt/custom/item1.xml"))
        }

        // getOrAddMediaPart deduplicates by content and avoids case collisions per extension.
        pkg.addPart(uri: PackURI("/ppt/media/Image1.PNG"), contentType: ContentType.png, blob: Data([1, 2, 3]))
        let added = pkg.getOrAddMediaPart(data: tinyPNG, contentType: ContentType.png, fileExtension: "png")
        #expect(added.uri == PackURI("/ppt/media/image2.png"))
        let deduped = pkg.getOrAddMediaPart(data: tinyPNG, contentType: ContentType.png, fileExtension: "png")
        #expect(deduped.uri == added.uri)
        let svgPart = pkg.getOrAddMediaPart(data: Data("<svg/>".utf8), contentType: ContentType.svg, fileExtension: "svg")
        #expect(svgPart.uri == PackURI("/ppt/media/image1.svg"))
    }

    @Test func sectionsMaintainMembershipAndReadCountsAccuratelyAcrossEdits() throws {
        let deck = try Presentation()
        for _ in 0..<11 { _ = try deck.slides.add() }
        #expect(deck.slides.count == 12)
        try deck.setSections([
            (name: "Intro", startSlide: 0),
            (name: "Body", startSlide: 3),
            (name: "Appendix", startSlide: 9),
        ])

        #expect(deck.sections.map(\.name) == ["Intro", "Body", "Appendix"])
        #expect(deck.sections.map(\.slideCount) == [3, 6, 3])
        #expect(deck.sections.map(\.slideIndices) == [[0, 1, 2], [3, 4, 5, 6, 7, 8], [9, 10, 11]])

        // Append at end, duplicate inside Body, move across sections, remove.
        _ = try deck.slides.add()
        #expect(deck.sections.map(\.slideCount) == [3, 6, 4])
        _ = try deck.slides.duplicate(at: 5)
        #expect(deck.sections.map(\.slideCount) == [3, 7, 4])
        try deck.slides.move(from: 1, to: 11)
        #expect(deck.sections.map(\.slideCount) == [2, 7, 5])
        try deck.slides.remove(at: 0)
        #expect(deck.sections.map(\.slideCount) == [1, 7, 5])
        #expect(deck.sections.flatMap(\.slideIndices) == Array(0..<deck.slides.count))
    }
}
