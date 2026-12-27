import Foundation
import Testing
@testable import Rostrum

@Suite struct TextReplacementTests {
    private let frame = Rect(x: .inches(1), y: .inches(1), width: .inches(8), height: .inches(2))

    private func paragraph(_ slide: Slide, _ runs: [String]) throws -> Paragraph {
        let paragraph = try #require(try slide.shapes.addTextBox(frame).textFrame).addParagraph()
        for run in runs { paragraph.addRun(run) }
        return paragraph
    }

    /// PowerPoint splits what looks like one word whenever it feels like it.
    @Test func aPhraseSplitAcrossRunsKeepsTheFormattingItStartsIn() throws {
        let slide = try Presentation().slides[0]
        let text = try paragraph(slide, ["Dear {", "{cli", "ent}", "}, welcome"])
        text.runs[1].bold = true
        text.runs[2].italic = true
        text.runs[3].fontSize = 12
        #expect(text.replaceText(["{{client}}": "Northwind", "{{absent}}": "never"]) == 1)
        #expect(text.runs.map(\.text) == ["Dear Northwind", ", welcome"])
        #expect(!text.runs[0].bold && text.runs[1].fontSize == 12)

        let whole = try paragraph(slide, ["{{client}}", " and ", "{{client}}"])
        whole.runs[0].bold = true
        #expect(whole.replaceText(["{{client}}": "Northwind"]) == 2)
        #expect(whole.runs.map(\.text) == ["Northwind", " and ", "Northwind"])
        #expect(whole.runs.map(\.bold) == [true, false, false])
    }

    @Test func theLongestKeyWinsAndNewTextIsNotSearchedAgain() throws {
        let slide = try Presentation().slides[0]
        let text = try paragraph(slide, ["Rev", "enue Rev {a}{b}"])
        #expect(text.replaceText(["Rev": "R", "Revenue": "Sales", "{a}": "{b}", "{b}": "done", "": "nothing"]) == 4)
        #expect(text.plainText == "Sales R {b}done")

        // Clearing a phrase keeps its run, so text typed there later looks right.
        let only = try paragraph(slide, ["{{no", "te}}"])
        only.runs[0].bold = true
        #expect(only.replaceText(["{{note}}": ""]) == 1)
        #expect(only.runs.map(\.text) == [""] && only.runs[0].bold)
        #expect(only.replaceText(["{{note}}": ""]) == 0 && only.replaceText([:]) == 0)
    }

    /// Runs can meet in the middle of a character, and offsets must survive that.
    @Test func charactersOutsideTheBasicPlaneKeepTheirPlace() throws {
        let slide = try Presentation().slides[0]
        let text = try paragraph(slide, ["👩‍💻 e", "\u{301} {{na", "me}} 🎉"])
        #expect(text.replaceText(["{{name}}": "Zoë 👋"]) == 1)
        #expect(text.plainText == "👩‍💻 e\u{301} Zoë 👋 🎉")
    }

    @Test func matchesStopAtLineBreaksAndFieldsAndValuesCanAddLines() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        let text = try paragraph(slide, ["{{a", "}} {{b}}"])
        text.runs[1].bold = true
        text.p.insertChild(XML.Element("a:br"), beforeAnyOf: ["a:r"])   // a break in front changes nothing
        #expect(text.replaceText(["{{b}}": "One\nTwo\r\nThree"]) == 1)
        #expect(text.plainText == "\n{{a}} One\nTwo\nThree")
        #expect(text.p.children(named: "a:br").count == 3)
        #expect(text.runs.dropFirst().allSatisfy { $0.bold })
        #expect(!text.runs.contains { $0.text.contains("\n") })

        let broken = try paragraph(slide, ["{{a"])
        broken.p.appendElement(XML.Element("a:br"))
        broken.addRun("}}")
        let field = XML.Element("a:fld", attributes: [("id", "{00000000-0000-0000-0000-000000000001}"), ("type", "slidenum")])
        field.appendElement(XML.Element("a:t", children: [.text("7")]))
        broken.p.appendElement(field)
        #expect(broken.replaceText(["{{a}}": "x", "{{a\n}}": "x", "7": "8", "}}7": "x"]) == 0)
        #expect(broken.plainText == "{{a\n}}7")
    }

    @Test func aWholeDeckIsFilledInAndNothingElseChanges() throws {
        let deck = try Presentation()
        let first = try deck.slides[0]
        try paragraph(first, ["For {{cli", "ent}}"])
        let table = try first.shapes.addTable(rows: 2, columns: 2, frame: frame)
        try table.cell(1, 1).text = "{{client}} total"
        let group = try first.shapes.addGroup(frame)
        let inner = try group.contents.addGroup(frame)
        try #require(try inner.contents.addTextBox(frame).textFrame).text = "Nested {{client}}"
        try first.setNotes("Call {{client}}")
        let untouched = try deck.slides.add()
        try paragraph(untouched, ["Nothing here"])
        let layout = try #require(first.layout)
        try #require(try ShapeCollection(part: layout.part, package: deck.package).addTextBox(frame).textFrame).text = "© {{client}}"

        let before = try Presentation(data: deck.serializedData())
        let original = try before.serializedData()
        #expect(try before.replaceText(["{{nobody}}": "x"], includingLayouts: true) == 0)
        #expect(try before.serializedData() == original)

        #expect(try before.replaceText(["{{client}}": "Northwind"], includingNotes: false) == 3)
        #expect(try before.slides[0].notesText == "Call {{client}}")
        #expect(try before.replaceText(["{{client}}": "Northwind"]) == 1)
        let layoutPart = String(layout.part.uri.value.dropFirst())
        let saved = try before.serializedData()
        let old = try ZipReader(data: original), new = try ZipReader(data: saved)
        #expect(old.entryNames == new.entryNames)
        let changed = try old.entryNames.filter { try old.data(forEntry: $0) != new.data(forEntry: $0) }
        #expect(changed.count == 2 && changed.allSatisfy { $0.contains("lides/") } && !changed.contains(layoutPart))
        #expect(try before.replaceText(["{{client}}": "Northwind"], includingLayouts: true) == 1)

        let reopened = try Presentation(data: before.serializedData())
        let words = reopened.outline().markdown()
        #expect(!words.contains("client") && words.contains("For Northwind") && words.contains("Nested Northwind"))
        #expect(try reopened.slides[0].notesText == "Call Northwind")
        #expect(try reopened.validate().isEmpty)
    }

    @Test(arguments: ["missing", "malformed", "listed under another prefix"])
    func anUnreadableSlideLeavesEverythingAsItWas(problem: String) throws {
        let deck = try Presentation()
        let text = try paragraph(deck.slides[0], ["{{client}}"])
        let layout = try #require(try deck.slides[0].layout).part
        let footer = try #require(try ShapeCollection(part: layout, package: deck.package).addTextBox(frame).textFrame)
        footer.text = "{{client}}"
        let second = try deck.slides.add().part
        switch problem {
        case "missing": deck.package.removePart(at: second.uri)
        case "malformed": second.replaceBlob(Data("<p:sld>{{client}}".utf8))
        default:
            let list = try #require(try deck.presentationPart.dom().firstChild(named: "p:sldIdLst"))
            list.name = "pres:sldIdLst"
            list[attribute: "xmlns:pres"] = MinimalTemplate.nsP
        }
        #expect(throws: (any Error).self) { try deck.replaceText(["{{client}}": "Northwind"], includingLayouts: true) }
        #expect(text.plainText == "{{client}}" && footer.text == "{{client}}")
    }

    /// An extension's own data can look like text on the slide.
    @Test func dataInsideAnExtensionIsLeftAlone() throws {
        let deck = try Presentation()
        let tree = try #require(try deck.slides[0].part.dom().firstChild(named: "p:cSld")?.firstChild(named: "p:spTree"))
        tree.appendElement(try XML.parse(Data("""
            <p:extLst xmlns:p="\(MinimalTemplate.nsP)" xmlns:a="\(MinimalTemplate.nsA)"><p:ext uri="cache"><p:sp><p:txBody>\
            <a:p><a:r><a:t>Acme</a:t></a:r></a:p></p:txBody></p:sp></p:ext></p:extLst>
            """.utf8)))
        #expect(try deck.replaceText(["Acme": "Northwind"]) == 0)
        #expect(tree.serialized().contains("<a:t>Acme</a:t>"))
    }

    /// Some files keep a line feed inside one run, and so does `text = "a\nb"`.
    @Test func aStoredLineFeedEndsAPhraseAndStaysAsItIs() throws {
        let slide = try Presentation().slides[0]
        let text = try paragraph(slide, ["First\nSecond {{a}}"])
        #expect(text.replaceText(["First\nSecond": "Merged", "\n": " "]) == 0)
        #expect(text.replaceText(["First": "1st", "{{a}}": "x\u{2028}y"]) == 2)
        #expect(text.runs.map(\.text) == ["1st\nSecond x", "y"])
        #expect(text.p.children(named: "a:br").count == 1)
    }

    /// A run can declare the namespace its own link uses.
    @Test func linesAddedToALinkKeepItsNamespace() throws {
        let slide = try Presentation().slides[0]
        let text = try paragraph(slide, [])
        let relationships = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        text.p.appendElement(try XML.parse(Data("""
            <a:r xmlns:r="\(relationships)"><a:rPr><a:hlinkClick r:id="rId9"/></a:rPr><a:t>{{a}}</a:t></a:r>
            """.utf8)))
        #expect(text.replaceText(["{{a}}": "One\nTwo"]) == 1)
        let copies = text.p.childElements.filter { ["a:r", "a:br"].contains($0.name) }
        #expect(copies.count == 3)
        for copy in copies {
            #expect(copy[attribute: "xmlns:r"] == relationships)
            #expect(copy.firstChild(named: "a:rPr")?.firstChild(named: "a:hlinkClick")?[attribute: "r:id"] == "rId9")
        }
    }

    /// Newer content is stored again for older versions, as a shape or a
    /// picture, under whatever prefix the producer chose.
    @Test(arguments: ["mc", "mce"])
    func bothCopiesOfACompatibilityShapeChangeAndCountOnce(prefix: String) throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        /// Wrap the shape that says {{client}}, with or without a second copy.
        func wrap(on part: Part, copied: Bool) throws {
            let tree = try #require(try part.dom().firstChild(named: "p:cSld")?.firstChild(named: "p:spTree"))
            let shape = try #require(tree.childElements.last { $0.name == "p:sp" && $0.serialized().contains("{{client}}") })
            let index = try #require(tree.children.firstIndex {
                if case .element(let element) = $0 { return element === shape }
                return false
            })
            let choice = XML.Element("\(prefix):Choice", attributes: [("Requires", "p14")], children: [.element(shape)])
            let fallback = XML.Element("\(prefix):Fallback", children: copied ? [.element(shape.deepCopy())] : [])
            tree.children[index] = .element(XML.Element("\(prefix):AlternateContent",
                attributes: [("xmlns:\(prefix)", "http://schemas.openxmlformats.org/markup-compatibility/2006")],
                children: [.element(choice), .element(fallback)]))
        }
        for copied in [true, false] {
            try #require(try slide.shapes.addTextBox(frame).textFrame).text = "For {{client}}"
            try wrap(on: slide.part, copied: copied)
        }
        try slide.setNotes("Call {{client}}")
        let notes = try #require(try slide.existingNotesPart())
        try wrap(on: notes, copied: true)

        #expect(try deck.replaceText(["{{client}}": "Northwind"]) == 3)
        for (part, copies) in [(slide.part, 3), (notes, 2)] {
            let xml = try part.dom().serialized()
            #expect(xml.components(separatedBy: " Northwind<").count == copies + 1 && !xml.contains("{{client}}"))
        }

        // The notes read back are the current copy, not the one for older versions.
        var older = try #require(try notes.dom().firstChild(named: "p:cSld")?.firstChild(named: "p:spTree"))
        for name in ["\(prefix):AlternateContent", "\(prefix):Fallback", "p:sp", "p:txBody"] {
            older = try #require(older.firstChild(named: name))
        }
        TextFrame(txBody: older, part: notes).text = "Older copy"
        #expect(slide.notesText == "Call Northwind")
    }

    /// A notes page can hold more than the notes: a header, or a table that is
    /// only on the printed page.
    @Test func onlyTheNotesOnANotesPageAreSearched() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        try slide.setNotes("Call {{client}}")
        let page = ShapeCollection(part: try #require(try slide.existingNotesPart()), package: deck.package)
        let table = try page.addTable(rows: 1, columns: 1, frame: frame)
        try table.cell(0, 0).text = "{{client}}"
        let box = try #require(try page.addTextBox(frame).textFrame)
        box.text = "{{client}}"
        #expect(try deck.replaceText(["{{client}}": "Northwind"]) == 1)
        #expect(slide.notesText == "Call Northwind")
        #expect(try table.cell(0, 0).text == "{{client}}" && box.text == "{{client}}")
    }

    /// Slides can share a notes page and masters a layout. The second visit
    /// must not find what the first one wrote.
    @Test func aSharedPartIsSearchedOnce() throws {
        let deck = try Presentation()
        try deck.slides[0].setNotes("Acme plan")
        let link = try #require(try deck.slides[0].part.rels.all(ofType: RelType.notesSlide).first)
        let second = try deck.slides.add().part
        second.rels.add(type: RelType.notesSlide, target: link.target)
        #expect(try deck.replaceText(["Acme": "Acme Ltd"]) == 1)
        #expect(try deck.slides[0].notesText == "Acme Ltd plan")
    }
}
