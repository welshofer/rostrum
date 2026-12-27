import Foundation
import Rostrum

/// Fill in a template whose placeholders are split into several runs, the way
/// PowerPoint leaves them after a spelling check or an edit mid-word.
enum TextReplacementRecipe {
    static let catalog = LibraryLabRecipe(.textReplacement, title: "Fill in a template",
        summary: "Replace placeholders in split text, a table, a group, speaker notes and a layout footer, keeping their formatting.",
        operations: ["Presentation.replaceText", "Paragraph.replaceText"],
        limitations: ["Matching is exact, including case, and stays within one line of a paragraph. Live fields, charts and SmartArt are not searched.",
                      "Longer text can outgrow its box: replacing text never changes a font size or a frame."],
        inputs: [.text, .accent, .alternative], alternativeLabel: "Leave the layout footer as it is")

    static func make(_ options: LibraryLabOptions) throws -> LibraryLabDraft {
        let deck = try LibraryLabSupport.deck(title: "Fill in a template")
        let slide = try deck.slides[0]
        guard let heading = try slide.shapes.addTextBox(LibraryLabSupport.frame(0.6, 0.5, 12, 1.5)).textFrame,
              let layout = slide.layout else { throw RostrumError.packageInvalid("Recipe slide is incomplete") }
        let title = heading.addParagraph()
        for (text, marked) in [("Proposal for ", false), ("{{cli", true), ("ent", true), ("}}", true)] {
            let run = title.addRun(text)
            run.fontSize = 32
            if marked { run.bold = true; run.color = Color(options.accentHex) }
        }
        heading.addParagraph().addRun("Prepared {{date}}")
        let table = try slide.shapes.addTable(rows: 3, columns: 2, frame: LibraryLabSupport.frame(0.6, 2.4, 7, 2.4))
        for (row, words) in [["Step", "With"], ["Kickoff", "{{client}}"], ["Review", "{{date}}"]].enumerated() {
            for (column, word) in words.enumerated() { try table.cell(row, column).text = word }
        }
        let group = try slide.shapes.addGroup(LibraryLabSupport.frame(8.2, 2.4, 4.4, 2.4), name: "Partners")
        for (index, name) in ["{{client}}", "Rostrum"].enumerated() {
            let box = try group.contents.addTextBox(LibraryLabSupport.frame(8.4, 2.6 + Double(index) * 1.1, 4, 0.9))
            box.textFrame?.text = name
        }
        try slide.setNotes("Confirm {{date}} with {{client}}.")
        let footer = try LibraryLabSupport.layoutText("Prepared for {{client}}", on: layout, in: deck,
                                                      frame: LibraryLabSupport.frame(0.6, 6.6, 12, 0.5))
        let before = try deck.serializedData()

        let values = ["{{client}}": options.text, "{{date}}": "3 March 2027"]
        let count = try deck.replaceText(values, includingLayouts: !options.alternative)
        let after = try deck.serializedData()

        let untouched = try Presentation(data: before)
        let absent = try untouched.replaceText(["{{nobody}}": "x"], includingLayouts: true)
        let old = try ZipReader(data: before), new = try ZipReader(data: after)
        let changed = try Set(old.entryNames).union(new.entryNames).filter {
            try old.data(forEntry: $0) != new.data(forEntry: $0)
        }
        let edited = Set(([slide.part, options.alternative ? nil : layout.part].compactMap { $0?.uri.value }
            + ["/ppt/notesSlides/notesSlide1.xml"]).map { String($0.dropFirst()) })
        return LibraryLabDraft(deck: deck, before: before, checks: [
            .init("Every placeholder replaced once", count == (options.alternative ? 7 : 8),
                  "\(count) replacements across the heading, table, group, notes and layout footer."),
            .init("Split phrase keeps its formatting",
                  title.runs.map(\.text) == ["Proposal for ", options.text] && title.runs[1].bold && title.runs[1].fontSize == 32,
                  "Three bold runs that spelled one placeholder become one bold run."),
            .init("Only edited parts changed", changed.isSubset(of: edited),
                  "Every other part of the package keeps its exact bytes: \(changed.sorted().joined(separator: ", ")) changed."),
            .init("Absent text changes nothing", try absent == 0 && untouched.serializedData() == before,
                  "Searching for words that are not there leaves the file byte for byte the same."),
        ]) { saved in
            let reopened = try saved.slides[0]
            let shapes = reopened.shapes.all
            let heading = shapes.compactMap(\.textFrame).first?.paragraphs.map(\.plainText).filter { !$0.isEmpty }
            let table = shapes.compactMap { ($0 as? TableFrame)?.table }.first
            let partners = shapes.compactMap { ($0 as? GroupShape)?.contents.all.compactMap(\.textFrame?.text) }.first
            return [
                .init("Saved words reopened", try heading == ["Proposal for \(options.text)", "Prepared 3 March 2027"]
                      && table?.cell(1, 1).text == options.text && table?.cell(2, 1).text == "3 March 2027"
                      && partners == [options.text, "Rostrum"],
                      "The heading, the table and the group read as filled in, word for word."),
                .init("Saved notes reopened", reopened.notesText == "Confirm 3 March 2027 with \(options.text).",
                      "Speaker notes are filled in with the slide."),
                .init("Layout footer as chosen",
                      LibraryLabSupport.words(in: try reopened.layout?.part.dom()).contains(
                          options.alternative ? footer : footer.replacingOccurrences(of: "{{client}}", with: options.text)),
                      options.alternative ? "Layouts are only searched when asked." : "The footer repeats on every slide that uses this layout."),
            ]
        }
    }
}

private extension LibraryLabSupport {
    /// A line of text on the layout itself, where a template keeps its footer.
    static func layoutText(_ text: String, on layout: SlideLayout, in deck: Presentation, frame: Rect) throws -> String {
        let scratch = try deck.slides.add(layout: layout)
        let box = try scratch.shapes.addTextBox(frame)
        box.textFrame?.text = text
        guard let tree = try scratch.part.dom().firstChild(named: "p:cSld")?.firstChild(named: "p:spTree"),
              let shape = tree.childElements.last,
              let target = try layout.part.dom().firstChild(named: "p:cSld")?.firstChild(named: "p:spTree") else {
            throw RostrumError.packageInvalid("Recipe layout is incomplete")
        }
        tree.children.removeLast()
        shape.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:cNvPr")?[attribute: "id"] = "900"
        target.appendElement(shape)
        layout.part.markDirty()
        try deck.slides.remove(at: deck.slides.count - 1)
        return text
    }

    static func words(in element: XML.Element?) -> String {
        guard let element else { return "" }
        if element.name == "a:t" { return element.textContent }
        return element.childElements.map { words(in: $0) }.joined(separator: "\n")
    }
}
