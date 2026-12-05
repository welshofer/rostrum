import Foundation
import Testing
@testable import Rostrum

@Suite("Comment.setPosition attachment preflight and extLst schema order")
struct CommentPositionHardeningTests {

    @Test func setPositionOnDeletedCommentThrowsWithoutMarkingPartDirty() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        let comment = try slide.addComment("Will delete", author: "Alice")
        try comment.delete()
        comment.part.flushIfDirty()
        let beforePos = comment.position

        #expect(throws: RostrumError.self) {
            try comment.setPosition(x: .inches(3), y: .inches(4))
        }
        #expect(comment.position?.x == beforePos?.x)
        #expect(comment.position?.y == beforePos?.y)
    }

    @Test func setPositionInsertsPosBeforeExtLstWhenReplyLstAndTxBodyAbsent() throws {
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
    }
}
