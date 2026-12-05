import Foundation
import Testing
@testable import Rostrum

@Suite("Comment.setPosition attachment preflight and extLst schema order")
struct CommentPositionHardeningTests {

    @Test func setPositionOnDeletedCommentThrowsWithoutMutatingOrDirtyingPart() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        let comment = try slide.addComment("Will delete", author: "Alice")
        try comment.delete()
        comment.part.flushIfDirty()
        let beforeXML = comment.cm.serialized()

        #expect {
            try comment.setPosition(x: .inches(3), y: .inches(4))
        } throws: { error in
            guard case RostrumError.packageInvalid = error else { return false }
            return true
        }
        #expect(!comment.part.isDirty)
        #expect(comment.cm.serialized() == beforeXML)
    }

    @Test func setPositionInsertsPosBeforeExtLstIncludingNonDefaultPrefix() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        let comment = try slide.addComment("Minimal", author: "Alice")
        comment.cm.removeChildren(named: "p188:pos")
        comment.cm.removeChildren(named: "p188:replyLst")
        comment.cm.removeChildren(named: "p188:txBody")
        comment.cm.appendElement(XML.Element("p188:extLst"))

        try comment.setPosition(x: .inches(2), y: .inches(3))

        let names = comment.cm.childElements.map(\.name)
        let posIdx = try #require(names.firstIndex(of: "p188:pos"))
        let extIdx = try #require(names.firstIndex(of: "p188:extLst"))
        #expect(posIdx < extIdx)
        #expect(comment.position?.x == .inches(2))
        #expect(comment.position?.y == .inches(3))

        // Non-default prefix (modern:cm / modern:extLst) must also insert modern:pos before modern:extLst.
        let cmLst = try comment.part.dom()
        let customCm = XML.Element("modern:cm", attributes: [
            ("xmlns:modern", ModernComments.ns),
            ("id", ModernComments.guid()),
            ("authorId", try #require(comment.authorID)),
            ("created", ModernComments.timestamp()),
        ])
        customCm.appendElement(XML.Element("modern:extLst"))
        cmLst.appendElement(customCm)
        let customComment = Comment(cm: customCm, part: comment.part, package: deck.package)

        try customComment.setPosition(x: .inches(4), y: .inches(5))
        let customNames = customCm.childElements.map(\.name)
        let customPosIdx = try #require(customNames.firstIndex(of: "modern:pos"))
        let customExtIdx = try #require(customNames.firstIndex(of: "modern:extLst"))
        #expect(customPosIdx < customExtIdx)
        #expect(customComment.position?.x == .inches(4))
        #expect(customComment.position?.y == .inches(5))
    }
}
