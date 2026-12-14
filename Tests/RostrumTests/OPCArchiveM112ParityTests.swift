import Foundation
import Testing
@testable import Rostrum

@Suite("OPCArchive ECMA-376 Part 2 M1.12 case-collision and case-insensitive parity")
struct OPCArchiveM112ParityTests {
    private func makeMixedCaseDeckArchive() throws -> Data {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        try slide.shapes.addTextBox(Rect(x: .inches(1), y: .inches(1), width: .inches(4), height: .inches(1)))
            .textFrame?.text = "M1.12 Parity Check"
        let baseData = try deck.serializedData()
        let reader = try ZipReader(data: baseData)

        var writer = ZipWriter()
        for name in reader.entryNames {
            var bytes = try reader.data(forEntry: name)
            let rewrittenName: String
            if name == "[Content_Types].xml" {
                rewrittenName = "[CONTENT_TYPES].XML"
            } else if name == "_rels/.rels" {
                rewrittenName = "_rels/.RELS"
                let text = try #require(String(data: bytes, encoding: .utf8))
                let mixedTarget = text.replacingOccurrences(of: "ppt/presentation.xml", with: "PPT/Presentation.xml")
                bytes = Data(mixedTarget.utf8)
            } else if name.hasSuffix(".rels") {
                rewrittenName = String(name.dropLast(5)) + ".RELS"
            } else {
                rewrittenName = name
            }
            writer.addFile(name: rewrittenName, data: bytes)
        }
        return try writer.finalize()
    }

    @Test func archiveResolvesCaseInsensitiveMetadataPartsAndCanonicalMainPartURI() throws {
        let data = try makeMixedCaseDeckArchive()
        let archive = try OPCArchive(data: data, validation: .strict)

        // [CONTENT_TYPES].XML and uppercase .RELS streams must not leak into partURIs.
        #expect(!archive.partURIs.contains { $0.value.lowercased() == "/[content_types].xml" })
        #expect(!archive.partURIs.contains { $0.value.lowercased().hasSuffix(".rels") })
        #expect(archive.partURIs.contains(PackURI("/ppt/presentation.xml")))
        #expect(archive.partURIs.contains(PackURI("/ppt/slides/slide1.xml")))

        // Target="PPT/Presentation.xml" resolves to canonical /ppt/presentation.xml.
        #expect(archive.mainPartURI == PackURI("/ppt/presentation.xml"))
        let presXML = try archive.xml(forPart: try #require(archive.mainPartURI))
        #expect(presXML.name == "p:presentation")

        // Mixed-case lookup shares one canonical LRU cache entry.
        archive.clearCache()
        let canonicalBytes = try archive.data(forPart: PackURI("/ppt/slides/slide1.xml"))
        let statsAfterFirst = archive.cacheStatistics
        let mixedCaseBytes = try archive.data(forPart: PackURI("/PPT/Slides/SLIDE1.XML"))
        let statsAfterSecond = archive.cacheStatistics
        #expect(mixedCaseBytes == canonicalBytes)
        #expect(statsAfterSecond.hits == statsAfterFirst.hits + 1)
        #expect(statsAfterSecond.misses == statsAfterFirst.misses)
        #expect(statsAfterSecond.retainedBytes == statsAfterFirst.retainedBytes)

        // Parity with OPCPackage / Presentation materialization.
        let pres = try archive.presentation()
        #expect(pres.slideCount == 1)
    }

    @Test func archiveRejectsCaseCollidingEntriesPerM112() throws {
        let baseData = try Presentation().serializedData()
        let reader = try ZipReader(data: baseData)

        // 1. Case-colliding content part.
        var partCollision = ZipWriter()
        for name in reader.entryNames {
            partCollision.addFile(name: name, data: try reader.data(forEntry: name))
        }
        partCollision.addFile(name: "ppt/slides/SLIDE1.XML", data: Data("<p:sld/>".utf8))
        let partCollisionBytes = try partCollision.finalize()

        #expect(throws: RostrumError.self) {
            _ = try OPCArchive(data: partCollisionBytes, validation: .onAccess)
        }
        #expect(throws: RostrumError.self) {
            _ = try OPCArchive(data: partCollisionBytes, validation: .strict)
        }

        // 2. Case-colliding .rels stream.
        var relsCollision = ZipWriter()
        for name in reader.entryNames {
            relsCollision.addFile(name: name, data: try reader.data(forEntry: name))
        }
        relsCollision.addFile(name: "_rels/.RELS", data: Data("<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"/>".utf8))
        let relsCollisionBytes = try relsCollision.finalize()

        #expect(throws: RostrumError.self) {
            _ = try OPCArchive(data: relsCollisionBytes, validation: .onAccess)
        }
    }

    @Test func missingContentTypesThrowsPackageInvalidNotZipCorrupt() throws {
        var writer = ZipWriter()
        writer.addFile(name: "ppt/slides/slide1.xml", data: Data("<p:sld/>".utf8))
        let bytes = try writer.finalize()

        do {
            _ = try OPCArchive(data: bytes, validation: .onAccess)
            Issue.record("expected packageInvalid error for missing [Content_Types].xml")
        } catch let error as RostrumError {
            if case .packageInvalid = error {
                // Expected.
            } else {
                Issue.record("expected packageInvalid, got \(error)")
            }
        }
    }
}
