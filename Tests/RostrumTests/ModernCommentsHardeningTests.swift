import Foundation
import Testing
@testable import Rostrum

@Suite("Modern comments URI allocation, external-rel rejection, attachment preflight, and schema order")
struct ModernCommentsHardeningTests {

    @Test func addReplyOnDeletedCommentThrowsWithoutMutatingAuthorsOrPart() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        let comment = try slide.addComment("Original", author: "Alice")
        let authorsPart = try deck.presentationPart.related(by: ModernComments.authorsRelType, in: deck.package)
        let authorsBefore = AnnotationAuthorImport.authorElements(try authorsPart.dom()).count
        #expect(authorsBefore == 1)

        try comment.delete()
        comment.part.flushIfDirty()
        authorsPart.flushIfDirty()
        let detachedXMLBefore = comment.cm.serialized()

        #expect {
            _ = try comment.addReply("Ghost reply", author: "Bob")
        } throws: { error in
            guard case RostrumError.packageInvalid = error else { return false }
            return true
        }
        #expect(!comment.part.isDirty)
        #expect(!authorsPart.isDirty)
        #expect(comment.cm.serialized() == detachedXMLBefore)
        let authorsAfter = AnnotationAuthorImport.authorElements(try authorsPart.dom()).count
        #expect(authorsAfter == 1)
    }

    @Test func addReplyInsertsReplyLstBeforeExtLstIncludingNonDefaultPrefix() throws {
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

        // Non-default namespace prefix (modern:cm / modern:extLst) must also preserve order.
        let commentsPart = comment.part
        let cmLst = try commentsPart.dom()
        let customCm = XML.Element("modern:cm", attributes: [
            ("xmlns:modern", ModernComments.ns),
            ("xmlns:a", MinimalTemplate.nsA),
            ("id", ModernComments.guid()),
            ("authorId", try #require(comment.authorID)),
            ("created", ModernComments.timestamp()),
        ])
        customCm.appendElement(XML.Element("modern:extLst"))
        cmLst.appendElement(customCm)
        let customComment = Comment(cm: customCm, part: commentsPart, package: deck.package)

        _ = try customComment.addReply("Prefixed reply", author: "Alice")
        let customNames = customCm.childElements.map(\.name)
        let customReplyIdx = try #require(customNames.firstIndex(of: "modern:replyLst"))
        let customExtIdx = try #require(customNames.firstIndex(of: "modern:extLst"))
        #expect(customReplyIdx < customExtIdx)
    }

    @Test func addCommentAvoidsCaseCollidingAuthorsAndCommentsURIsAndRoundTrips() throws {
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
        let reopened = try Presentation(data: bytes)
        #expect(try reopened.slides[0].comments.map(\.text) == ["Collision-safe"])
        #expect(try reopened.slides[0].comments.first?.authorName == "Alice")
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

    @Test func externalAuthorsAndCommentsRelationshipsAreRejected() throws {
        // Case 1: external authorsRelType on presentation.xml must throw without creating /ppt/authors.xml.
        let externalAuthorsDeck = try Presentation()
        externalAuthorsDeck.presentationPart.rels.add(
            type: ModernComments.authorsRelType,
            target: "https://example.com/authors.xml",
            isExternal: true
        )
        let relsBefore = externalAuthorsDeck.presentationPart.rels.items.count
        #expect {
            _ = try externalAuthorsDeck.slides[0].addComment("Must reject external authors", author: "Alice")
        } throws: { error in
            guard case RostrumError.packageInvalid = error else { return false }
            return true
        }
        #expect(externalAuthorsDeck.package.parts[PackURI("/ppt/authors.xml")] == nil)
        #expect(externalAuthorsDeck.presentationPart.rels.items.count == relsBefore)

        // Case 2: external commentsRelType on slide must be ignored on read and rejected on addComment.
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
        #expect {
            _ = try slide.addComment("Must reject external comments", author: "Bob")
        } throws: { error in
            guard case RostrumError.packageInvalid = error else { return false }
            return true
        }
    }

    @Test func slideIDSkipsExternalSlideRelsAndMatchesPartURICaseInsensitively() throws {
        let deck = try Presentation()
        let oldSlide = try deck.slides[0]
        oldSlide.part.flushIfDirty()
        let mixedURI = PackURI("/ppt/slides/Slide1.xml")
        let mixedPart = deck.package.addPart(
            uri: mixedURI,
            contentType: oldSlide.part.contentType,
            blob: try oldSlide.part.decodedData()
        )
        mixedPart.rels.setItems(oldSlide.part.rels.items)
        deck.package.removePart(at: oldSlide.part.uri)

        // Prepend a spoofed external slide relationship matching the target path before the real entry.
        let sldIdLst = try #require(try deck.presentationPart.dom().firstChild(named: "p:sldIdLst"))
        let realEntry = try #require(sldIdLst.children(named: "p:sldId").first)
        let realID = try #require(realEntry[attribute: "id"].flatMap(Int.init))
        let extRId = deck.presentationPart.rels.add(
            type: RelType.slide,
            target: "slides/slide1.xml",
            isExternal: true
        )
        sldIdLst.children.insert(
            .element(XML.Element("p:sldId", attributes: [("id", "999"), ("r:id", extRId)])),
            at: 0
        )

        let slide = Slide(part: mixedPart, package: deck.package)
        #expect(try slide.slideID() == realID)
    }
}
