import Foundation
import Testing
@testable import Rostrum

@Suite("Published layout prototype relationship sanitization")
struct PublishedLayoutRelSanitizationTests {

    private static let minimalPNG = Data([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53,
        0xDE, 0x00, 0x00, 0x00, 0x0C, 0x49, 0x44, 0x41,
        0x54, 0x08, 0xD7, 0x63, 0xF8, 0xCF, 0xC0, 0x00,
        0x00, 0x03, 0x01, 0x01, 0x00, 0x18, 0xDD, 0x8D,
        0xB0, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E,
        0x44, 0xAE, 0x42, 0x60, 0x82,
    ])

    private static func hasRelAttribute(_ element: XML.Element) -> Bool {
        element.attributes.contains { $0.name.hasPrefix("r:") }
            || element.childElements.contains(where: hasRelAttribute)
    }

    @Test func publishLayoutStripsSlideScopedLinksBlipFillsAndPictureBulletsFromPrototypes() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]

        // Add an image part owned via slide.part.rels.
        let imgURI = PackURI("/ppt/media/image1.png")
        _ = deck.package.addPart(uri: imgURI, contentType: ContentType.png, blob: Self.minimalPNG)
        deck.package.contentTypes.setDefault(extension: "png", contentType: ContentType.png)
        let imgRel = slide.part.rels.add(
            type: RelType.image,
            target: slide.part.uri.relativeReference(to: imgURI)
        )
        let clickRel = slide.part.rels.add(
            type: RelType.hyperlink,
            target: "https://example.com/click",
            isExternal: true
        )
        let hoverRel = slide.part.rels.add(
            type: RelType.hyperlink,
            target: "https://example.com/hover",
            isExternal: true
        )

        // Shape 1: text box with shape-level click & hover links, spPr blipFill, and a:buBlip picture bullet.
        let box = try slide.shapes.addTextBox(
            Rect(x: .inches(1), y: .inches(1), width: .inches(5), height: .inches(2))
        )
        box.textFrame?.text = "Linked textured item"
        let cNvPr = try #require(box.element.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:cNvPr"))
        cNvPr.appendElement(XML.Element("a:hlinkClick", attributes: [("r:id", clickRel)]))
        cNvPr.appendElement(XML.Element("a:hlinkHover", attributes: [("r:id", hoverRel)]))

        let spPr = try #require(box.element.firstChild(named: "p:spPr"))
        let blipFill = XML.Element("a:blipFill", children: [
            .element(XML.Element("a:blip", attributes: [("r:embed", imgRel)])),
            .element(XML.Element("a:stretch", children: [.element(XML.Element("a:fillRect"))])),
        ])
        spPr.removeChildren(named: "a:noFill")
        spPr.insertChild(blipFill)

        let p = try #require(box.element.firstChild(named: "p:txBody")?.firstChild(named: "a:p"))
        let pPr = p.getOrAddChild("a:pPr", beforeAnyOf: ["a:r", "a:br", "a:fld", "a:endParaRPr"])
        pPr.appendElement(XML.Element("a:buBlip", children: [
            .element(XML.Element("a:blip", attributes: [("r:embed", imgRel)])),
        ]))

        // Shape 2: text box with run-level a:blipFill (picture text fill).
        let runBox = try slide.shapes.addTextBox(
            Rect(x: .inches(1), y: .inches(3.5), width: .inches(5), height: .inches(1.2))
        )
        runBox.textFrame?.text = "Image-filled text"
        let run = try #require(runBox.element.firstChild(named: "p:txBody")?.firstChild(named: "a:p")?.firstChild(named: "a:r"))
        let rPr = run.getOrAddChild("a:rPr", beforeAnyOf: ["a:t"])
        rPr.appendElement(blipFill.deepCopy())
        slide.part.markDirty()

        let layout = try deck.publishLayout(of: slide, named: "Sanitized")

        // Layout must carry zero dangling r:* references and pass package validation cleanly.
        let layoutDOM = try layout.part.dom()
        #expect(!Self.hasRelAttribute(layoutDOM))
        let errors = try deck.validate()
        #expect(errors.isEmpty, "Unexpected validation errors: \(errors)")

        // Source slide shapes must preserve their slide-scoped hyperlinks, fills, and picture bullets.
        #expect(cNvPr.firstChild(named: "a:hlinkClick")?[attribute: "r:id"] == clickRel)
        #expect(cNvPr.firstChild(named: "a:hlinkHover")?[attribute: "r:id"] == hoverRel)
        #expect(spPr.firstChild(named: "a:blipFill") != nil)
        #expect(pPr.firstChild(named: "a:buBlip") != nil)
        #expect(rPr.firstChild(named: "a:blipFill") != nil)
    }
}
