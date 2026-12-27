import Foundation

// Filling in templates, and renaming something across a whole deck.
//
// A phrase that looks like one piece of text on a slide is often several
// `a:r` runs in the file: PowerPoint starts a new run for a spelling check, a
// language change or an edit in the middle of a word. Replacing text one run
// at a time therefore misses a placeholder such as {{client}} for no reason
// anyone can see on the slide, so matching here works on the paragraph.

public extension Paragraph {
    /// Replace every occurrence of each key with its value, including phrases
    /// that are split across several runs.
    ///
    ///     paragraph.replaceText(["{{client}}": "Northwind", "{{year}}": "2027"])
    ///
    /// The new text takes the formatting of the run its match starts in, and
    /// everything around it keeps its own. Matching is exact, including case.
    /// Where two keys start at the same place the longer one wins, and inserted
    /// text is not searched again, so the result does not depend on the order
    /// of the keys. A line break in a value becomes a line break on the slide.
    ///
    /// A match never crosses a line break or a live field, and a field's own
    /// text (a slide number, a date) is left alone. Longer text can outgrow its
    /// box; nothing here changes a font size or a frame.
    ///
    /// - Returns: how many replacements were made.
    @discardableResult
    func replaceText(_ replacements: [String: String]) -> Int { replace(TextReplacements(replacements)) }

    fileprivate func replace(_ replacements: TextReplacements) -> Int {
        guard !replacements.keys.isEmpty else { return 0 }
        var count = 0
        var stretch: [XML.Element] = []
        for child in p.childElements {
            if child.name == "a:r" { stretch.append(child); continue }
            count += replace(replacements, in: stretch)
            stretch = []
        }
        count += replace(replacements, in: stretch)
        if count > 0 { part.markDirty() }
        return count
    }

    /// `runs` are neighbours with nothing between them that ends a phrase.
    private func replace(_ replacements: TextReplacements, in runs: [XML.Element]) -> Int {
        let texts = runs.map { $0.firstChild(named: "a:t")?.textContent ?? "" }
        let joined = texts.joined()

        // Offsets are UTF-16, because runs can meet in the middle of a
        // character: joining them may leave no String.Index at the seam.
        var matches: [(lower: Int, upper: Int, lines: [String])] = []
        var cursor = joined.startIndex
        while cursor < joined.endIndex {
            var next: (range: Range<String.Index>, key: String)?
            for key in replacements.keys {
                guard let range = joined.range(of: key, range: cursor..<joined.endIndex) else { continue }
                if let best = next?.range, best.lowerBound < range.lowerBound
                    || (best.lowerBound == range.lowerBound && best.upperBound >= range.upperBound) { continue }
                next = (range, key)
            }
            guard let next else { break }
            matches.append((next.range.lowerBound.utf16Offset(in: joined),
                            next.range.upperBound.utf16Offset(in: joined), replacements.lines[next.key] ?? [""]))
            cursor = next.range.upperBound
        }
        guard !matches.isEmpty else { return 0 }

        let units = Array(joined.utf16)
        var start = 0
        for (run, text) in zip(runs, texts) {
            let lower = start, upper = start + text.utf16.count
            start = upper
            let touching = matches.filter { $0.lower < upper && $0.upper > lower }
            guard !touching.isEmpty else { continue }
            var lines = [""], position = lower, receivesText = false
            for match in touching {
                if match.lower >= lower {
                    lines[lines.count - 1] += String(decoding: units[position..<match.lower], as: UTF16.self) + match.lines[0]
                    lines += match.lines.dropFirst()
                    receivesText = true
                }
                position = min(match.upper, upper)
            }
            lines[lines.count - 1] += String(decoding: units[position..<upper], as: UTF16.self)
            if lines == [""], !receivesText {
                // Its text was the tail of a phrase that now lives in an earlier run.
                p.children.removeAll { if case .element(let element) = $0 { return element === run }; return false }
            } else {
                setLines(lines, of: run)
            }
        }
        return matches.count
    }

    /// PowerPoint reads a line feed inside `a:t` as the end of the paragraph,
    /// so new lines become `a:br` and further runs with the same formatting.
    private func setLines(_ lines: [String], of run: XML.Element) {
        run.getOrAddChild("a:t").children = [.text(lines[0])]
        guard lines.count > 1, let index = p.children.firstIndex(where: {
            if case .element(let element) = $0 { return element === run }
            return false
        }) else { return }
        // A prefix the run declares itself, for a link in its properties say,
        // has to be declared again wherever those properties are copied to.
        let declarations = run.attributes.filter { $0.name == "xmlns" || $0.name.hasPrefix("xmlns:") }
        func copy(_ name: String) -> XML.Element {
            XML.Element(name, attributes: declarations,
                        children: run.firstChild(named: "a:rPr").map { [.element($0.deepCopy())] } ?? [])
        }
        var added: [XML.Node] = []
        for line in lines.dropFirst() {
            let next = copy("a:r")
            next.appendElement(XML.Element("a:t", children: [.text(line)]))
            added += [.element(copy("a:br")), .element(next)]
        }
        p.children.insert(contentsOf: added, at: index + 1)
    }
}

public extension TextFrame {
    /// Replace text in every paragraph. See `Paragraph.replaceText(_:)`.
    ///
    /// - Returns: how many replacements were made.
    @discardableResult
    func replaceText(_ replacements: [String: String]) -> Int {
        let replacements = TextReplacements(replacements)
        return paragraphs.reduce(0) { $0 + $1.replace(replacements) }
    }
}

public extension Slide {
    /// Replace text in this slide's shapes, groups and table cells, and in its
    /// speaker notes. See `Paragraph.replaceText(_:)` for how matching works.
    ///
    /// Text on the slide's layout, in charts and in SmartArt is not searched.
    /// Where a shape is stored a second time for older versions of PowerPoint,
    /// both copies change and count as one.
    ///
    /// - Returns: how many replacements were made.
    @discardableResult
    func replaceText(_ replacements: [String: String], includingNotes: Bool = true) throws -> Int {
        SearchedPage.replace(replacements, in: try searchedPages(includingNotes: includingNotes))
    }

    fileprivate func searchedPages(includingNotes: Bool) throws -> [SearchedPage] {
        let notes = includingNotes ? try existingNotesPart() : nil
        return try [SearchedPage(part)] + (notes.map { [try SearchedPage($0, isNotes: true)] } ?? [])
    }
}

public extension Presentation {
    /// Replace text on every slide: fill in a template's placeholders, or
    /// rename something across a deck.
    ///
    ///     let deck = try Presentation.fromTemplate(data: template)
    ///     …
    ///     try deck.replaceText(["{{client}}": "Northwind", "{{quarter}}": "Q3"])
    ///
    /// Shapes, groups, table cells and speaker notes are searched; see
    /// `Paragraph.replaceText(_:)` for how matching works. Charts and SmartArt
    /// are not: change those through their own data.
    ///
    /// Every slide is read before any text changes, so if one cannot be read
    /// this throws and leaves the deck as it was.
    ///
    /// - Parameters:
    ///   - includingNotes: also search speaker notes.
    ///   - includingLayouts: also search slide layouts and masters, where
    ///     templates keep footers and other text repeated on every slide.
    /// - Returns: how many replacements were made.
    @discardableResult
    func replaceText(_ replacements: [String: String], includingNotes: Bool = true,
                     includingLayouts: Bool = false) throws -> Int {
        // A slide list spelled another way would look like a deck without slides.
        _ = try slides.editableSlideList()
        var pages: [SearchedPage] = []
        for index in 0..<slides.count {
            pages += try slides[index].searchedPages(includingNotes: includingNotes)
        }
        if includingLayouts {
            pages += try slideMasters.flatMap { [$0.part] + $0.layouts.map(\.part) }.map { try SearchedPage($0) }
        }
        return SearchedPage.replace(replacements, in: pages)
    }
}

/// What to look for, prepared once for a whole deck.
private struct TextReplacements {
    let keys: [String]
    let lines: [String: [String]]

    init(_ replacements: [String: String]) {
        // Some files keep a line feed inside a run. A phrase still ends there,
        // so a key with a line break in it can never match.
        let usable = replacements.filter { !$0.key.isEmpty && !$0.key.contains(where: \.isNewline) }
        keys = Array(usable.keys)
        lines = usable.mapValues {
            $0.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        }
    }
}

/// A slide, layout, master or notes page to look for text on.
private struct SearchedPage {
    let part: Part
    let root: XML.Element
    let isNotes: Bool

    /// Throws when the part cannot be parsed, unlike asking it for its shapes.
    init(_ part: Part, isNotes: Bool = false) throws {
        self.part = part
        self.isNotes = isNotes
        root = try part.dom()
    }

    static func replace(_ replacements: [String: String], in pages: [SearchedPage]) -> Int {
        let replacements = TextReplacements(replacements)
        // Two masters can share a layout, and two slides a notes page. A second
        // pass over the same text would search what the first one inserted.
        var seen = Set<ObjectIdentifier>()
        return pages.filter { seen.insert(ObjectIdentifier($0.part)).inserted }
            .reduce(0) { $0 + $1.replace(replacements, in: $1.root, namespaces: [:]) }
    }

    /// Everything on the way from a page to the text someone typed on it.
    /// Nothing else is opened: data an extension keeps can look like text too.
    private static let containers: Set<String> = [
        "p:sld", "p:sldLayout", "p:sldMaster", "p:notes", "p:cSld", "p:spTree", "p:grpSp", "p:sp",
        "p:graphicFrame", "a:graphic", "a:graphicData", "a:tbl", "a:tr", "a:tc"]
    private static let compatibility = "http://schemas.openxmlformats.org/markup-compatibility/2006"

    private func replace(_ replacements: TextReplacements, in element: XML.Element,
                         namespaces inherited: [String: String]) -> Int {
        let namespaces = ModernComments.applyingNamespaces(of: element, to: inherited)
        func inside() -> [Int] {
            element.childElements.map { replace(replacements, in: $0, namespaces: namespaces) }
        }
        let (prefix, name) = ModernComments.splitQualifiedName(element.name)
        if namespaces[prefix] == Self.compatibility {
            // The same content again for each version of PowerPoint.
            return name == "AlternateContent" ? inside().max() ?? 0 : inside().reduce(0, +)
        }
        switch element.name {
        case "p:txBody", "a:txBody":
            return TextFrame(txBody: element, part: part).paragraphs.reduce(0) { $0 + $1.replace(replacements) }
        case "p:sp" where isNotes && !Slide.isNotesBody(element), "p:graphicFrame" where isNotes:
            // A header, or a table that is only on the printed page.
            return 0
        default:
            return Self.containers.contains(element.name) ? inside().reduce(0, +) : 0
        }
    }
}
