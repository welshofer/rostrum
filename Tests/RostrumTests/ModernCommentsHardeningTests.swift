import Foundation
import Testing
@testable import Rostrum

@Suite("Modern comments URI allocation, external-rel rejection, attachment preflight, and schema order")
struct ModernCommentsHardeningTests {

    @Test func addReplyOnDeletedCommentThrowsWithoutMutatingAuthors() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        let comment = try slide.addComment("Original", author: "Alice")
        let authorsPart = try deck.presentationPart.related(by: ModernComments.authorsRelType, in: deck.package)
        let authorsBefore = AnnotationAuthorImport.authorElements(try authorsPart.dom()).count
        #expect(authorsBefore == 1)

        try comment.delete()

        #expect(throws: RostrumError.self) {
            _ = try comment.addReply("Ghost reply", author: "Bob")
        }
        let authorsAfter = AnnotationAuthorImport.authorElements(try authorsPart.dom()).count
        #expect(authorsAfter == 1)
    }

    @Test func addReplyInsertsReplyLstBeforeExtLstWhenTxBodyAbsent() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        let comment = try slide.addComment("Thread", author: "Alice")
        comment.cm.removeChildren(named: "p188:txBody")
        comment.cm.appendElement(XML.Element("p188:extLst"))

        _ = try comment.addReply("Nested reply", author: "Bob")
        let names = comment.cm.childElements.map(\.name)
        let replyIdx = try #require(names.firstIndex(of: "p188:replyLst"))
        let extIdx = try #require(names.firstIndex(of: "p188:extLst"))
        #expect(replyIdx < extIdx)
    }

    @Test func addCommentAvoidsCaseCollidingAuthorsAndCommentsURIs() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        _ = deck.package.addPart(
            uri: PackURI("/ppt/Authors.xml"),
            contentType: "application/xml",
            blob: Data("<custom/>".utf8)
        )
        _ = deck.package.addPart(
            uri: PackURI("/ppt/comments/ModernComment_1.xml"),
            contentType: "application/xml",
            blob: Data("<custom/>".utf8)
        )

        let added = try slide.addComment("Collision-safe", author: "Alice")
        #expect(added.text == "Collision-safe")
        #expect(deck.package.parts[PackURI("/ppt/authors2.xml")] != nil)
        #expect(deck.package.parts[PackURI("/ppt/comments/modernComment_2.xml")] != nil)
        let bytes = try deck.serializedData()
        #expect(!bytes.isEmpty)
    }

    @Test func ensureAuthorComputesRelativeTargetForNonPptPresentationPart() throws {
        let deck = try Presentation()
        let oldPres = deck.presentationPart
        oldPres.flushIfDirty()
        let newURI = PackURI("/custom/presentation.xml")
        let newPres = deck.package.addPart(
            uri: newURI,
            contentType: oldPres.contentType,
            blob: try oldPres.decodedData()
        )
        newPres.rels.setItems(oldPres.rels.items)
        deck.package.removePart(at: oldPres.uri)
        if let rootRel = deck.package.rels.first(ofType: RelType.officeDocument) {
            deck.package.rels.remove(rId: rootRel.rId)
        }
        deck.package.rels.add(type: RelType.officeDocument, target: "custom/presentation.xml")

        _ = try Slide.ensureAuthor(named: "Alice", initials: "AL", in: deck.package)

        let authorsRel = try #require(newPres.rels.first(ofType: ModernComments.authorsRelType))
        #expect(authorsRel.target == "../ppt/authors.xml")
        let resolved = try newPres.related(by: ModernComments.authorsRelType, in: deck.package)
        #expect(resolved.uri == PackURI("/ppt/authors.xml"))
    }

    @Test func externalModernCommentsRelationshipIsRejected() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        _ = try slide.addComment("Internal comment", author: "Alice")
        let rel = try #require(slide.part.rels.first(ofType: ModernComments.commentsRelType))
        slide.part.rels.remove(rId: rel.rId)
        slide.part.rels.add(
            rId: rel.rId,
            type: ModernComments.commentsRelType,
            target: rel.target,
            isExternal: true
        )

        #expect(slide.comments.isEmpty)
        #expect(throws: RostrumError.self) {
            _ = try slide.addComment("Must reject external", author: "Bob")
        }
    }
}
