import Foundation
import Testing
@testable import Rostrum

@Suite("DeckMerge slide-boundary security and comment ID caching")
struct DeckMergeSecurityAndPerfTests {

    private static func makeLinkedSourceDeck() throws -> Presentation {
        let source = try Presentation()
        let slide0 = try source.slides[0]
        let slide1 = try source.slides.add()

        let secret = try slide1.shapes.addTextBox(
            Rect(x: .inches(1), y: .inches(1), width: .inches(6), height: .inches(1))
        )
        secret.textFrame?.text = "Confidential Roadmap"
        try slide1.setNotes("Private notes")
        try slide1.addComment("Secret comment", author: "Exec")

        let linkBox = try slide0.shapes.addTextBox(
            Rect(x: .inches(1), y: .inches(1), width: .inches(4), height: .inches(1))
        )
        linkBox.textFrame?.text = "Jump to slide 2"
        let rId = slide0.part.rels.add(
            type: RelType.slide,
            target: slide0.part.uri.relativeReference(to: slide1.part.uri)
        )
        let cNvPr = try #require(linkBox.element.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:cNvPr"))
        cNvPr.appendElement(XML.Element("a:hlinkClick", attributes: [
            ("r:id", rId),
            ("action", "ppaction://hlinksldjump"),
        ]))
        slide0.part.markDirty()
        return source
    }

    @Test func singleSlideImportRefusesUnrequestedInternalSlideLinkAtomically() throws {
        let source = try Self.makeLinkedSourceDeck()
        let dest = try Presentation()
        let beforeSlides = dest.slides.count
        let beforeParts = Set(dest.package.parts.keys)
        let beforeRels = dest.presentationPart.rels.items.count

        #expect(throws: RostrumError.self) {
            _ = try dest.slides.import(from: source, at: 0)
        }
        #expect(dest.slides.count == beforeSlides)
        #expect(Set(dest.package.parts.keys) == beforeParts)
        #expect(dest.presentationPart.rels.items.count == beforeRels)
    }

    @Test func batchImportPermitsIntraBatchSlideLinkAndProducesValidPackage() throws {
        let source = try Self.makeLinkedSourceDeck()
        let dest = try Presentation()

        let imported = try dest.slides.importAll(from: source, at: 0..<2)
        #expect(imported.count == 2)
        let linkRel = try #require(imported[0].part.rels.first(ofType: RelType.slide))
        let targetURI = PackURI.resolve(target: linkRel.target, relativeTo: imported[0].part.uri.baseURI)
        #expect(targetURI == imported[1].part.uri)
        #expect(imported[1].notesText == "Private notes")
        #expect(imported[1].comments.map(\.text) == ["Secret comment"])
        #expect(try dest.validate().isEmpty)
    }

    @Test func batchImportOfManyCommentedSlidesProducesUniqueCommentIDs() throws {
        let dest = try Presentation()
        for i in 0..<10 {
            let slide = i == 0 ? try dest.slides[0] : try dest.slides.add()
            let cm = try slide.addComment("Dest comment \(i)", author: "Alice")
            _ = try cm.addReply("Dest reply \(i)", author: "Bob")
        }

        let source = try Presentation()
        for i in 0..<25 {
            let slide = i == 0 ? try source.slides[0] : try source.slides.add()
            let cm = try slide.addComment("Source comment \(i)", author: "Carol")
            _ = try cm.addReply("Source reply \(i)", author: "Dave")
        }

        let imported = try dest.slides.importAll(from: source)
        #expect(imported.count == 25)

        var allIDs: [String] = []
        for slide in dest.slides {
            for cm in slide.comments {
                allIDs.append(try #require(cm.id).uppercased())
                for reply in cm.replies {
                    allIDs.append(try #require(reply.id).uppercased())
                }
            }
        }
        #expect(allIDs.count == 70)
        #expect(Set(allIDs).count == 70)
        #expect(try dest.validate().isEmpty)
    }
}
