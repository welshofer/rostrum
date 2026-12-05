import Foundation
import Testing
@testable import Rostrum

@Suite("Template authoring placeholder and visual-replacement hardening")
struct TemplateAuthoringHardeningTests {

    @Test func replacePlaceholderSelfReplacementIsNoOpAndSchemaOrdered() throws {
        let deck = try Presentation()
        let layout = try #require(deck.layout(type: "obj"))
        let slide = try deck.slides.add(clonedFrom: layout)
        let bodySlot = try #require(slide.placeholder(idx: 1))
        let countBefore = slide.shapes.all.count

        // Replacing a placeholder with itself must not delete the placeholder.
        try slide.replacePlaceholder(index: 1, with: bodySlot)
        #expect(slide.shapes.all.count == countBefore)
        #expect(slide.placeholder(idx: 1)?.element === bodySlot.element)

        // Replacing with a shape carrying media/extensions must place p:ph first in p:nvPr.
        let replacement = try slide.shapes.addTextBox(
            Rect(x: .inches(1), y: .inches(2), width: .inches(5), height: .inches(2))
        )
        let nvPr = try #require(replacement.element.childElements.first?.firstChild(named: "p:nvPr"))
        nvPr.appendElement(XML.Element("a:videoFile", attributes: [("r:link", "rId77")]))
        nvPr.appendElement(XML.Element("p:custDataLst"))
        nvPr.appendElement(XML.Element("p:extLst"))

        try slide.replacePlaceholder(index: 1, with: replacement)
        #expect(nvPr.childElements.map(\.name) == ["p:ph", "a:videoFile", "p:custDataLst", "p:extLst"])
        #expect(slide.placeholder(idx: 1)?.element === replacement.element)
    }

    @Test func replaceVisualContentsExcludesSourceLegacyCommentsAndStripsSourceCommentRel() throws {
        let deck = try Presentation()
        let dest = try deck.slides[0]
        let source = try deck.slides.add()

        try dest.addLegacyComment("Dest legacy comment", author: "Alice")
        let destLegacyRel = try #require(dest.part.rels.first(ofType: LegacyComments.commentsRelType))
        #expect(try dest.part.dom().firstChild(named: "p:extLst") == nil)

        try source.addLegacyComment("Source legacy comment", author: "Bob")
        try source.addComment("Source modern comment", author: "Bob")
        #expect(try source.part.dom().firstChild(named: "p:extLst") != nil)

        try dest.replaceVisualContents(with: source)

        let destLegacyRels = dest.part.rels.items.filter { $0.type == LegacyComments.commentsRelType }
        #expect(destLegacyRels.count == 1)
        #expect(destLegacyRels.first?.target == destLegacyRel.target)
        #expect(dest.legacyComments.map(\.text) == ["Dest legacy comment"])

        let destModernRels = dest.part.rels.items.filter { $0.type == ModernComments.commentsRelType }
        #expect(destModernRels.isEmpty)
        #expect(try dest.part.dom().firstChild(named: "p:extLst") == nil)
    }

    @Test func replaceVisualContentsKeepsSourceNonCommentExtensionWithoutCorruptingRId() throws {
        let deck = try Presentation()
        let dest = try deck.slides[0]
        let source = try deck.slides.add()

        // Dest has notes (occupying rId2) and no p:extLst.
        try dest.setNotes("Keep these notes")
        let destNotesRel = try #require(dest.part.rels.first(ofType: RelType.notesSlide))

        // Source has a custom extension referencing a source rel with the SAME rId as dest's notes,
        // plus a modern comment (p188:commentRel) that must be stripped.
        let customRelType = "http://example.com/relationships/customVisualExt"
        let customTarget = "https://example.com/visual-ext"
        source.part.rels.add(rId: destNotesRel.rId, type: customRelType, target: customTarget, isExternal: true)
        try source.addComment("Transient source comment", author: "Bob")
        let sourceExtLst = try #require(source.part.dom().firstChild(named: "p:extLst"))
        let customExt = XML.Element("p:ext", attributes: [("uri", "{11111111-2222-3333-4444-555555555555}")])
        customExt.appendElement(XML.Element("x:customRef", attributes: [("xmlns:x", "http://example.com/x"), ("r:id", destNotesRel.rId)]))
        sourceExtLst.appendElement(customExt)
        source.part.markDirty()

        try dest.replaceVisualContents(with: source)

        // Destination notes survive.
        #expect(dest.notesText == "Keep these notes")
        // Source modern comment extension was stripped, while non-comment source extension survived
        // with its r:id still pointing to the custom target (not corrupted to dest's notes slide).
        let destExtLst = try #require(dest.part.dom().firstChild(named: "p:extLst"))
        let exts = destExtLst.children(named: "p:ext")
        #expect(exts.count == 1)
        #expect(exts[0][attribute: "uri"] == "{11111111-2222-3333-4444-555555555555}")
        let refId = try #require(exts[0].firstChild(named: "x:customRef")?[attribute: "r:id"])
        let resolvedRel = try #require(dest.part.rels.relationship(withId: refId))
        #expect(resolvedRel.type == customRelType)
        #expect(resolvedRel.target == customTarget)
    }

    @Test func replaceVisualContentsStillPreservesDestinationModernCommentsAndNotes() throws {
        let deck = try Presentation()
        let dest = try deck.slides[0]
        let source = try deck.slides.add()

        try dest.setNotes("Original notes")
        try dest.addComment("Keep dest modern comment", author: "Alice")
        try source.shapes.addTextBox(Rect(x: .inches(1), y: .inches(1), width: .inches(4), height: .inches(1))).textFrame?.text = "New Visual"

        try dest.replaceVisualContents(with: source)

        #expect(dest.notesText == "Original notes")
        #expect(dest.comments.map(\.text) == ["Keep dest modern comment"])
        #expect(try deck.validate().isEmpty)
    }
}
