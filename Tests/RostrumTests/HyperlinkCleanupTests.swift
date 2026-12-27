import Foundation
import Testing
@testable import Rostrum

@Suite struct HyperlinkCleanupTests {
    private let frame = Rect(x: .inches(1), y: .inches(1), width: .inches(4), height: .inches(1))

    private func savedLinks(_ deck: Presentation) throws -> [String] {
        let saved = try ZipReader(data: deck.serializedData())
        let name = String(try deck.slides[0].part.uri.value.dropFirst()).replacingOccurrences(of: "slides/", with: "slides/_rels/") + ".rels"
        return try XML.parse(saved.data(forEntry: name)).childElements
            .filter { $0[attribute: "Type"] == RelType.hyperlink }.compactMap { $0[attribute: "Target"] }
    }

    /// The address is in the relationships, so it outlived the link and stayed
    /// readable in a file somebody thought they had cleaned.
    @Test func aRemovedOrReplacedAddressLeavesTheFile() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        let shape = try slide.shapes.addShape(.rectangle, frame: frame, fill: .solid(.black))
        let run = try #require(try slide.shapes.addTextBox(frame).textFrame).addParagraph().addRun("Read more")
        shape.setHyperlink("https://example.com/shape-old")
        run.setHyperlink("https://example.com/run-old")
        shape.setHyperlink("https://example.com/shape-new")
        run.setHyperlink("https://example.com/run-new")
        #expect(try savedLinks(deck).sorted() == ["https://example.com/run-new", "https://example.com/shape-new"])
        #expect(shape.hyperlink == "https://example.com/shape-new" && run.hyperlink == "https://example.com/run-new")
        shape.setActionLink(.nextSlide)
        run.setSlideLink(to: slide)
        #expect(try savedLinks(deck).isEmpty)
        #expect(shape.hyperlink == SlideAction.nextSlide.rawValue && run.hyperlink == "slide1.xml")
        shape.setHyperlink(nil)
        run.setHyperlink(nil)
        #expect(shape.hyperlink == nil && run.hyperlink == nil && run.text == "Read more")
        #expect(try deck.validate().isEmpty)
    }

    /// Other producers point several links at one relationship, and need not
    /// call the relationships namespace `r`.
    @Test(arguments: ["r", "rel"])
    func aSharedAddressStaysUntilItsLastUserLetsGo(prefix: String) throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        let shapes = try (0..<2).map { _ in try slide.shapes.addShape(.rectangle, frame: frame, fill: .solid(.black)) }
        shapes[0].setHyperlink("https://example.com/shared")
        let id = try #require(slide.part.rels.first(ofType: RelType.hyperlink)?.rId)
        shapes[1].element.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:cNvPr")?.appendElement(
            XML.Element("a:hlinkClick", attributes: [
                ("xmlns:\(prefix)", "http://schemas.openxmlformats.org/officeDocument/2006/relationships"), ("\(prefix):id", id),
            ]))
        shapes[0].setHyperlink(nil)
        #expect(try savedLinks(deck) == ["https://example.com/shared"])
        shapes[1].setHyperlink(nil)
        #expect(try savedLinks(deck).isEmpty)
    }

    /// Relationships that no element mentions still belong to the slide: its
    /// layout, its notes, and a notes page's way back to its slide.
    @Test func onlyAddressesAreEverRemoved() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        try slide.setNotes("Back to the slide")
        let notes = try #require(try slide.existingNotesPart())
        let back = try #require(notes.rels.first(ofType: RelType.slide)).rId
        let run = try #require(try slide.notesTextFrame().paragraphs.first?.runs.first)
        run.setSlideLink(to: slide)
        run.r.firstChild(named: "a:rPr")?.firstChild(named: "a:hlinkClick")?[attribute: "r:id"] = back
        run.setHyperlink(nil)
        #expect(notes.rels.relationship(withId: back)?.type == RelType.slide)

        let shape = try slide.shapes.addShape(.rectangle, frame: frame, fill: .solid(.black))
        shape.setHyperlink("https://example.com/old")
        let layout = try #require(slide.part.rels.first(ofType: RelType.slideLayout)).rId
        shape.element.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:cNvPr")?.firstChild(named: "a:hlinkClick")?[attribute: "v:id"] = layout
        shape.setHyperlink(nil)
        #expect(slide.part.rels.relationship(withId: layout)?.type == RelType.slideLayout && slide.layout != nil)
        #expect(try savedLinks(deck).isEmpty)

        // A damaged file can use one id twice.
        shape.setHyperlink("https://example.com/twice")
        let id = try #require(slide.part.rels.first(ofType: RelType.hyperlink)).rId
        slide.part.rels.add(rId: id, type: RelType.image, target: "../media/image1.png")
        shape.setHyperlink(nil)
        #expect(slide.part.rels.items.filter { $0.rId == id }.map(\.type) == [RelType.hyperlink, RelType.image])
    }

    /// Not even the spacing of a slide another program wrote.
    @Test func clearingALinkThatWasNeverThereChangesNothing() throws {
        let deck = try Presentation()
        let box = try deck.slides[0].shapes.addTextBox(frame)
        try #require(box.textFrame).addParagraph().addRun("Plain")
        let part = try deck.slides[0].part
        part.replaceBlob(Data(try part.dom().serialized().replacingOccurrences(of: "<p:cSld>", with: "\n  <p:cSld >").utf8))
        let before = try deck.serializedData()
        let shape = try #require(try deck.slides[0].shapes.all.last)
        shape.setHyperlink(nil)
        try #require(shape.textFrame?.paragraphs.last?.runs.first).setHyperlink(nil)
        #expect(try deck.serializedData() == before)
    }
}
