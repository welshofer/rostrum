import Foundation
import Testing
@testable import Rostrum

@Suite("RenderDiagnosticCollector embeddedFamily cache")
struct RenderDiagnosticsCacheTests {
    private func realFont() throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Typography/DejaVuSans.ttf"))
    }

    @Test func embeddedFamilyHitsCacheAtEntryAndReplaysIssuesAcrossLocations() throws {
        let bytes = try realFont()
        let libWithFallback = FontLibrary()
        try libWithFallback.register(bytes, aliases: ["Alias One", "Alias Two"])
        libWithFallback.previewFallbackFamily = "DejaVu Sans"
        let emptyLib = FontLibrary()

        let collector = RenderDiagnosticCollector()
        let loc1 = FidelityLocation(slideIndex: 0, partURI: "/ppt/slides/slide1.xml", shapeID: "1", path: "/p:sp[1]")
        let loc2 = FidelityLocation(slideIndex: 0, partURI: "/ppt/slides/slide1.xml", shapeID: "2", path: "/p:sp[2]")
        let loc3 = FidelityLocation(slideIndex: 0, partURI: "/ppt/slides/slide1.xml", shapeID: "3", path: "/p:sp[3]")

        // 1. Direct registered face + alias deduplication
        collector.location = loc1
        let alias1 = FontFaceKey(family: "Alias One")
        let alias2 = FontFaceKey(family: "Alias Two")
        let css1 = collector.embeddedFamily(for: alias1, fonts: libWithFallback)
        let css2 = collector.embeddedFamily(for: alias2, fonts: libWithFallback)
        #expect(css1 == "RostrumEmbeddedFace1")
        #expect(css2 == "RostrumEmbeddedFace1")
        #expect(collector.issues.isEmpty)
        #expect(collector.fontDefinitions.components(separatedBy: "@font-face").count - 1 == 1)

        // 2. Fallback substitution caches resolution & issues before consulting FontLibrary again
        let missingFace = FontFaceKey(family: "Brand Sans")
        collector.location = loc1
        let sub1 = collector.embeddedFamily(for: missingFace, fonts: libWithFallback)
        #expect(sub1 == "RostrumEmbeddedFace1")
        #expect(collector.issues.filter { $0.code == .missingFont && $0.location == loc1 }.count == 1)

        // On cache hit at a new location, cached issues replay without re-running previewFace on the passed FontLibrary.
        collector.location = loc2
        let sub2 = collector.embeddedFamily(for: missingFace, fonts: emptyLib)
        #expect(sub2 == "RostrumEmbeddedFace1")
        #expect(collector.issues.filter { $0.code == .missingFont && $0.location == loc2 }.count == 1)

        // Repeated hits at the same location stay deduplicated.
        for _ in 0..<200 {
            #expect(collector.embeddedFamily(for: missingFace, fonts: emptyLib) == "RostrumEmbeddedFace1")
        }
        #expect(collector.issues.filter { $0.code == .missingFont }.count == 2)

        // 3. Style synthesis caches and replays .viewerFontDependency across locations
        let boldFace = FontFaceKey(family: "Alias One", bold: true)
        collector.location = loc1
        let bold1 = collector.embeddedFamily(for: boldFace, fonts: libWithFallback)
        #expect(bold1 == "RostrumEmbeddedFace1")
        #expect(collector.issues.filter { $0.code == .viewerFontDependency && $0.location == loc1 }.count == 1)

        collector.location = loc2
        let bold2 = collector.embeddedFamily(for: boldFace, fonts: emptyLib)
        #expect(bold2 == "RostrumEmbeddedFace1")
        #expect(collector.issues.filter { $0.code == .viewerFontDependency && $0.location == loc2 }.count == 1)

        // 4. Unavailable face caches nil and replays diagnostic at new locations
        let uncachedCollector = RenderDiagnosticCollector()
        let unavailableFace = FontFaceKey(family: "Ghost Font")
        uncachedCollector.location = loc1
        #expect(uncachedCollector.embeddedFamily(for: unavailableFace, fonts: emptyLib) == nil)
        #expect(uncachedCollector.issues.filter { $0.code == .viewerFontDependency && $0.location == loc1 }.count == 1)
        uncachedCollector.location = loc2
        #expect(uncachedCollector.embeddedFamily(for: unavailableFace, fonts: libWithFallback) == nil)
        #expect(uncachedCollector.issues.filter { $0.code == .viewerFontDependency && $0.location == loc2 }.count == 1)

        // 5. reset() clears the face resolution cache completely
        collector.reset()
        collector.location = loc3
        #expect(collector.embeddedFamily(for: missingFace, fonts: emptyLib) == nil)
        #expect(collector.issues.filter { $0.code == .viewerFontDependency && $0.location == loc3 }.count == 1)
        #expect(collector.issues.filter { $0.code == .missingFont }.isEmpty)
    }
}
