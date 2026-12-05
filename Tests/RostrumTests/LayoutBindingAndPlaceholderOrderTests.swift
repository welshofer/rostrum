import Foundation
import Testing
@testable import Rostrum

@Suite("Layout binding atomicity and placeholder schema order")
struct LayoutBindingAndPlaceholderOrderTests {

    @Test func foreignAndDetachedLayoutsAreRejectedWithoutMutation() throws {
        let deckA = try Presentation()
        let deckB = try Presentation()
        let foreignLayout = try #require(deckB.layout(type: "obj"))

        let beforeSlides = deckA.slides.count
        let beforeParts = deckA.package.parts.count
        let beforeRels = deckA.presentationPart.rels.items.count

        #expect(throws: RostrumError.self) {
            _ = try deckA.slides.add(clonedFrom: foreignLayout)
        }
        #expect(throws: RostrumError.self) {
            _ = try deckA.slides.addBound(to: foreignLayout)
        }
        #expect(deckA.slides.count == beforeSlides)
        #expect(deckA.package.parts.count == beforeParts)
        #expect(deckA.presentationPart.rels.items.count == beforeRels)

        let detachedLayout = try #require(deckA.layout(type: "obj"))
        deckA.package.removePart(at: detachedLayout.part.uri)
        let afterRemoveParts = deckA.package.parts.count

        #expect(throws: RostrumError.self) {
            _ = try deckA.slides.add(clonedFrom: detachedLayout)
        }
        #expect(throws: RostrumError.self) {
            _ = try deckA.slides.addBound(to: detachedLayout)
        }
        #expect(deckA.slides.count == beforeSlides)
        #expect(deckA.package.parts.count == afterRemoveParts)
        #expect(deckA.presentationPart.rels.items.count == beforeRels)
    }

    @Test func malformedLayoutXMLFailsAtomicallyWithoutAddingOrphanSlide() throws {
        let deck = try Presentation()
        let layout = try #require(deck.layout(type: "obj"))
        layout.part.replaceBlob(Data("<p:sldLayout><unclosed>".utf8))

        let beforeSlides = deck.slides.count
        let beforeParts = deck.package.parts.count
        let beforeRels = deck.presentationPart.rels.items.count

        #expect(throws: (any Error).self) {
            _ = try deck.slides.add(clonedFrom: layout)
        }
        #expect(deck.slides.count == beforeSlides)
        #expect(deck.package.parts.count == beforeParts)
        #expect(deck.presentationPart.rels.items.count == beforeRels)
    }

    @Test func addClonedFromDoesNotMutateLayoutMissingShapeTree() throws {
        let deck = try Presentation()
        let layout = try #require(deck.layout(type: "blank"))
        let minimalXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <p:sldLayout xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" type="blank"/>
        """
        layout.part.replaceBlob(Data(minimalXML.utf8))
        let originalBytes = try layout.part.decodedData()

        let slide = try deck.slides.add(clonedFrom: layout)
        #expect(slide.layout?.part.uri == layout.part.uri)
        #expect(slide.placeholders.isEmpty)
        #expect(try layout.part.decodedData() == originalBytes)
        #expect(try layout.part.dom().firstChild(named: "p:cSld") == nil)
    }

    @Test func markAsPlaceholderInsertsBeforeMediaAndExtLst() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        let shape = try slide.shapes.addTextBox(
            Rect(x: .inches(1), y: .inches(1), width: .inches(4), height: .inches(1))
        )
        let nvPr = try #require(shape.element.childElements.first?.firstChild(named: "p:nvPr"))
        nvPr.appendElement(XML.Element("a:videoFile", attributes: [("r:link", "rId99")]))
        nvPr.appendElement(XML.Element("p:custDataLst"))
        nvPr.appendElement(XML.Element("p:extLst"))

        shape.markAsPlaceholder(type: "title", idx: 0)
        #expect(nvPr.childElements.map(\.name) == ["p:ph", "a:videoFile", "p:custDataLst", "p:extLst"])
        #expect(shape.placeholder?.type == "title")
        #expect(shape.placeholder?.idx == 0)

        // Re-marking replaces the existing p:ph without duplicating or losing schema order.
        shape.markAsPlaceholder(type: "body", idx: 2)
        #expect(nvPr.childElements.map(\.name) == ["p:ph", "a:videoFile", "p:custDataLst", "p:extLst"])
        #expect(shape.placeholder?.type == "body")
        #expect(shape.placeholder?.idx == 2)
    }
}
