import Foundation
import Testing
@testable import Rostrum

@Suite struct ContentTypesNamespaceCaseTests {
    @Test func parsesNamespacePrefixedContentTypesAndPreservesPristineBytes() throws {
        let prefixed = Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <ct:Types xmlns:ct="http://schemas.openxmlformats.org/package/2006/content-types">
          <ct:Default Extension="RELS" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <ct:Default Extension="xml" ContentType="application/xml"/>
          <ct:Override PartName="/ppt/presentation.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml"/>
          <other:Override xmlns:other="http://example.com/other" PartName="/ppt/ignored.xml" ContentType="application/x-ignored"/>
          <Override PartName="/ppt/unprefixed-ignored.xml" ContentType="application/x-ignored"/>
        </ct:Types>
        """.utf8)

        let parsed = try ContentTypesMap.parse(prefixed)
        #expect(parsed.defaults["rels"] == ContentType.opcRelationships)
        #expect(parsed.defaults["xml"] == "application/xml")
        #expect(parsed.declaredContentType(for: PackURI("/ppt/presentation.xml")) == ContentType.presentationMain)
        #expect(parsed.declaredContentType(for: PackURI("/ppt/ignored.xml")) == "application/xml")
        #expect(parsed.declaredContentType(for: PackURI("/ppt/unprefixed-ignored.xml")) == "application/xml")
        #expect(parsed.serialized() == prefixed)

        // Wrong namespace and malformed leading-colon prefix must throw.
        for bad in [
            "<ct:Types xmlns:ct=\"http://example.com/wrong\"/>",
            "<Types xmlns=\"http://example.com/wrong\"/>",
            "<:Types xmlns:=\"http://schemas.openxmlformats.org/package/2006/content-types\"/>",
        ] {
            #expect(throws: RostrumError.self) {
                _ = try ContentTypesMap.parse(Data(bad.utf8))
            }
        }
    }

    @Test func matchesUpdatesAndRemovesOverridesCaseInsensitivelyPerECMA376() throws {
        let raw = Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <Override PartName="/ppt/slides/Slide1.XML" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slide+xml"/>
        </Types>
        """.utf8)

        var map = try ContentTypesMap.parse(raw)
        #expect(map.declaredContentType(for: PackURI("/ppt/slides/slide1.xml")) == ContentType.slide)
        #expect(try map.contentType(for: PackURI("/PPT/SLIDES/SLIDE1.XML")) == ContentType.slide)

        // No-op re-setting exact authored key/value keeps pristine bytes verbatim.
        map.setOverride(partName: PackURI("/ppt/slides/Slide1.XML"), contentType: ContentType.slide)
        #expect(map.serialized() == raw)

        // Updating with different casing replaces the existing override instead of creating a duplicate.
        map.setOverride(partName: PackURI("/ppt/slides/slide1.xml"), contentType: ContentType.notesSlide)
        #expect(map.overrides.count == 1)
        #expect(map.declaredContentType(for: PackURI("/ppt/slides/Slide1.XML")) == ContentType.notesSlide)
        #expect(map.declaredContentType(for: PackURI("/ppt/slides/slide1.xml")) == ContentType.notesSlide)

        // Removing with different casing deletes the override cleanly.
        map.removeOverride(partName: PackURI("/PPT/SLIDES/SLIDE1.XML"))
        #expect(map.overrides.isEmpty)
        #expect(map.declaredContentType(for: PackURI("/ppt/slides/slide1.xml")) == nil)

        // Parsing duplicate case-colliding Overrides keeps only the last entry cleanly without duplicates.
        let dupRaw = Data("""
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Override PartName="/ppt/slides/Slide1.xml" ContentType="application/x-first"/>
          <Override PartName="/ppt/slides/slide1.xml" ContentType="application/x-second"/>
        </Types>
        """.utf8)
        let dupParsed = try ContentTypesMap.parse(dupRaw)
        #expect(dupParsed.overrides.count == 1)
        #expect(dupParsed.declaredContentType(for: PackURI("/ppt/slides/SLIDE1.XML")) == "application/x-second")
    }
}
