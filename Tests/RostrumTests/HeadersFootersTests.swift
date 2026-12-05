import Foundation
import Testing
@testable import Rostrum

@Suite struct HeadersFootersTests {
    private func descendants(_ e: XML.Element) -> [XML.Element] {
        [e] + e.childElements.flatMap(descendants)
    }

    @Test func slideNumbersAddALiveFieldToEverySlide() throws {
        let deck = try Presentation()
        try deck.titleSlide("T")
        try deck.bulletSlide("B", ["x"])
        try deck.showSlideNumbers()
        for i in 0..<deck.slides.count {
            let hasField = descendants(try deck.slides[i].part.dom())
                .contains { $0.name == "a:fld" && $0[attribute: "type"] == "slidenum" }
            #expect(hasField, "slide \(i) missing number field")
        }
        #expect(try deck.validate().isEmpty)
        _ = try Presentation(data: try deck.serializedData())
    }

    @Test func footerAndDateAppearAndRoundTrip() throws {
        let deck = try Presentation()
        try deck.bulletSlide("B", ["x"])
        try deck.footer("Confidential — Northwind")
        try deck.showDate()
        let reopened = try Presentation(data: try deck.serializedData())
        let slide0 = try reopened.slides[0]
        let text = slide0.shapes.compactMap { $0.textFrame?.text }.joined(separator: " ")
        #expect(text.contains("Confidential"))
        let hasDate = descendants(try slide0.part.dom())
            .contains { $0.name == "a:fld" && $0[attribute: "type"] == "datetime" }
        #expect(hasDate)
        #expect(try reopened.validate().isEmpty)
    }

    @Test func fieldsAreDeterministic() throws {
        func build() throws -> Data {
            let deck = try Presentation()
            try deck.bulletSlide("B", ["x"])
            try deck.footer("Confidential").showSlideNumbers()
            return try deck.serializedData()
        }
        #expect(try build() == build())
    }
    /// Furniture is added after the builders have painted backgrounds, so it
    /// has to read the slide it lands on. A footer coloured for the deck's
    /// canvas printed dark grey on a red section field and washed out over a
    /// photograph.
    @Test func furnitureTakesItsColourFromTheSlideItLandsOn() throws {
        let deck = try Presentation()
        deck.applyDesign(Design.parse(
            "## Palette\n- Background: #FFFFFF\n- Text: #111111\n- Accent 1: #C8102E"))
        let s = deck.style

        let plain = try deck.slides[0]
        #expect(deck.furnitureColor(on: plain, style: s) == s.mutedInk)

        // A section field: the deck's muted ink was chosen against the canvas,
        // not against this.
        let section = try deck.slides.add()
        try section.setBackground(.solid(s.accent(1)))
        let onField = deck.furnitureColor(on: section, style: s)
        #expect(onField.contrastRatio(with: s.accent(1)) >= 4.5)

        // A photograph is texture, not a tone: quiet reads as washed out here
        // whatever the ratio against the average says.
        let photo = try deck.slides.add()
        try photo.setBackground(.image(Self.tinyPNG(), .stretch))
        #expect(deck.furnitureColor(on: photo, style: s) == s.textColor(on: s.background))
        #expect(deck.furnitureColor(on: photo, style: s) != s.mutedInk)
    }

    private static func tinyPNG() -> Data {
        var b: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        func be32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
        b += be32(13); b += Array("IHDR".utf8); b += be32(8); b += be32(8); b += [8, 6, 0, 0, 0]; b += be32(0)
        b += be32(0); b += Array("IEND".utf8); b += be32(0)
        return Data(b)
    }

    @Test func slideNumbersDisplayIndexFieldGuidsAreUniqueAndBackdropResolvesThemeAndInheritedFills() throws {
        // 1. showSlideNumbers displays 1-based slide index on each slide (including with from: 1).
        let deck = try Presentation()
        try deck.titleSlide("Slide 1")
        try deck.bulletSlide("Slide 2", ["a"])
        try deck.bulletSlide("Slide 3", ["b"])
        try deck.showSlideNumbers(from: 1)
        let texts1 = descendants(try deck.slides[1].part.dom())
            .filter { $0.name == "a:fld" && $0[attribute: "type"] == "slidenum" }
            .map(\.textContent)
        let texts2 = descendants(try deck.slides[2].part.dom())
            .filter { $0.name == "a:fld" && $0[attribute: "type"] == "slidenum" }
            .map(\.textContent)
        #expect(texts1 == ["2"], "slide index 1 must display '2'")
        #expect(texts2 == ["3"], "slide index 2 must display '3'")

        // 2. Repeated field boxes on the same slide must generate strictly unique a:fld@id GUIDs.
        try deck.showSlideNumbers(from: 1)
        let fieldIDs = descendants(try deck.slides[1].part.dom())
            .filter { $0.name == "a:fld" }
            .compactMap { $0[attribute: "id"]?.uppercased() }
        #expect(fieldIDs.count == 2)
        #expect(Set(fieldIDs).count == 2, "repeated a:fld elements must not share duplicate GUIDs")

        // 3. Slide.backdrop resolves a:schemeClr, p:bgRef, and layout-inherited solid/picture backgrounds.
        let themed = try Presentation()
        themed.applyDesign(Design.parse(
            "## Palette\n- Background: #FFFFFF\n- Text: #111111\n- Accent 1: #12263A"))
        let s = themed.style

        // 3a. Slide-level a:schemeClr (dk1 = #111111).
        let schemeSlide = try themed.slides.add()
        let schemeCSld = try #require(schemeSlide.part.dom().firstChild(named: "p:cSld"))
        schemeCSld.insertChild(try XML.parse(Data(
            "<p:bg><p:bgPr><a:solidFill><a:schemeClr val=\"dk1\"/></a:solidFill><a:effectLst/></p:bgPr></p:bg>".utf8
        )), beforeAnyOf: ["p:spTree"])
        schemeSlide.part.markDirty()
        #expect(themed.furnitureColor(on: schemeSlide, style: s).contrastRatio(with: Color("111111")) >= 4.5)

        // 3b. Slide-level p:bgRef referencing accent1 (#12263A).
        let refSlide = try themed.slides.add()
        let refCSld = try #require(refSlide.part.dom().firstChild(named: "p:cSld"))
        refCSld.insertChild(try XML.parse(Data(
            "<p:bg><p:bgRef idx=\"1001\"><a:schemeClr val=\"accent1\"/></p:bgRef></p:bg>".utf8
        )), beforeAnyOf: ["p:spTree"])
        refSlide.part.markDirty()
        #expect(themed.furnitureColor(on: refSlide, style: s).contrastRatio(with: Color("12263A")) >= 4.5)

        // 3c. Inherited layout dark solid background (no slide-level p:bg).
        let inheritedSlide = try themed.slides.add()
        let layoutRel = try #require(inheritedSlide.part.rels.first(ofType: RelType.slideLayout))
        let layoutPart = try themed.package.part(
            at: PackURI.resolve(target: layoutRel.target, relativeTo: inheritedSlide.part.uri.baseURI))
        let layoutCSld = try #require(layoutPart.dom().firstChild(named: "p:cSld"))
        layoutCSld.removeChildren(named: "p:bg")
        layoutCSld.insertChild(try XML.parse(Data(
            "<p:bg><p:bgPr><a:solidFill><a:srgbClr val=\"0D1B2A\"/></a:solidFill><a:effectLst/></p:bgPr></p:bg>".utf8
        )), beforeAnyOf: ["p:spTree"])
        layoutPart.markDirty()
        #expect(themed.furnitureColor(on: inheritedSlide, style: s).contrastRatio(with: Color("0D1B2A")) >= 4.5)
    }
}
