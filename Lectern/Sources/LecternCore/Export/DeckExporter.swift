import Foundation
import Rostrum

/// Take a deck apart into a folder of readable pieces.
///
/// Lectern's other direction. Everything else here turns a prompt into a
/// `.pptx`; this opens a `.pptx` — one Lectern made or one that arrived by
/// email — and writes out what it says: a Markdown file of every slide's
/// words, and a folder per slide holding its pictures, movies, sounds and the
/// data behind its charts.
///
/// The work is Rostrum's (`DeckExport`). What lives here is the part with a
/// user in front of it: choosing the folder's name, and reporting what came
/// out in terms the UI can show without re-deriving anything.
public enum DeckExporter {
    /// What one export produced.
    public struct Outcome: Sendable {
        public let directory: URL
        public let markdownFile: URL
        public let slideCount: Int
        public let assetsWritten: Int
        public let chartsWritten: Int
        /// Non-empty when the deck only partly came out. The UI shows these
        /// rather than reporting a clean success it cannot vouch for.
        public let warnings: [String]
    }

    private static let deckExtensions: Set<String> = ["pptx", "potx", "ppsx", "pptm", "potm", "ppsm"]

    /// The folder a deck should export into: the deck's own name, minus
    /// `.pptx`.
    ///
    /// A deck called `Q3 Review.pptx` becomes `Q3 Review/`, which is the name
    /// the person already has in their head. Path separators cannot survive
    /// `lastPathComponent`, and trimming dots/whitespace guarantees `.`, `..`,
    /// and dot-only stems fall back to `"Deck"` rather than writing outside the
    /// chosen destination folder.
    public static func folderName(for deck: URL) -> String {
        var raw = deck.deletingPathExtension().lastPathComponent
        // Foundation leaves leading-dot filenames (such as `...pptx`, `.pptx`,
        // or `.hidden.pptx`) untouched in `deletingPathExtension()`. Strip the
        // trailing extension segment before normalizing dots so dot-only and
        // extension-only deck names collapse to `"Deck"` rather than `"pptx"`
        // or hidden folders.
        if raw.hasPrefix(".") {
            let trimmedRaw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let dot = trimmedRaw.lastIndex(of: "."), dot > trimmedRaw.startIndex {
                raw = String(trimmedRaw[..<dot])
            } else if deckExtensions.contains(String(trimmedRaw.dropFirst()).lowercased()) {
                return "Deck"
            }
        }
        var stem = raw
        while true {
            let trimmed = stem
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if trimmed == stem { break }
            stem = trimmed
        }
        if stem.isEmpty || stem == "." || stem == ".." || stem.contains("/") || stem.contains("\\") {
            return "Deck"
        }
        return stem
    }

    /// Open the deck at `deck` and export it into a new folder inside `parent`.
    ///
    /// Re-exporting the same deck to the same place overwrites the files this
    /// wrote and leaves everything else in the folder alone, so running it
    /// twice is a refresh rather than a mess.
    public static func export(deckAt deck: URL, into parent: URL) throws -> Outcome {
        try Task.checkCancellation()
        let presentation = try Presentation(contentsOf: deck,
            limits: .init(totalUncompressedBytes: DeckInspector.defaultReadLimit))
        let name = folderName(for: deck)
        let resolvedParent = parent.standardizedFileURL
        let directory = resolvedParent.appendingPathComponent(name, isDirectory: true).standardizedFileURL
        guard directory.deletingLastPathComponent().path == resolvedParent.path,
              directory.path != resolvedParent.path else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        try Task.checkCancellation()
        let entries = presentation.slides.indexedSnapshot()
        let extractedTables = try extractTables(from: entries)
        let outline = presentation.outline()
        let metadata = try metadataMarkdown(from: presentation, entries: entries, outline: outline, extractedTables: extractedTables)
        // Retain the base export's assets and all other outline fields while
        // reusing the single precomputed outline and writing Markdown once.
        let markdown = outline.markdown(title: name, tableOverrides: metadata.tableOverrides) + metadata.text
        try Task.checkCancellation()
        let summary = try DeckExport.write(presentation,
                                           outline: outline,
                                           to: directory,
                                           named: name,
                                           markdown: markdown)
        return Outcome(directory: summary.directory,
                       markdownFile: summary.markdownFile,
                       slideCount: entries.count,
                       assetsWritten: summary.assetsWritten,
                       chartsWritten: summary.chartsWritten,
                       warnings: summary.warnings + metadata.warnings)
    }

    private static func extractTables(from entries: some Collection<Result<Slide, Error>>) throws -> [Int: TableTextExtractor.Result] {
        var semanticCells = TableTextExtractor.maximumTotalCells
        var lexicalCells = TableTextExtractor.maximumTotalCells
        var extracted: [Int: TableTextExtractor.Result] = [:]
        for (index, entry) in entries.enumerated() {
            try Task.checkCancellation()
            guard let slide = try? entry.get() else { continue }
            for shape in DeckDetailExtractor.flatten(slide.shapes.all) {
                guard let table = (shape as? TableFrame)?.table else { continue }
                let rows = table.rowCount, columns = table.columnCount
                guard columns > 0 else { continue }
                guard rows <= lexicalCells / columns else { throw TableTextExtractor.BudgetError() }
                lexicalCells -= rows * columns
            }
            if let root = try? slide.part.dom() {
                let result = TableTextExtractor.extract(in: root, remainingCells: &semanticCells)
                if result.budgetExceeded { throw TableTextExtractor.BudgetError() }
                extracted[index] = result
            }
        }
        return extracted
    }

    private static func metadataMarkdown(from deck: Presentation,
                                         entries: some Collection<Result<Slide, Error>>,
                                         outline: Rostrum.DeckOutline,
                                         extractedTables: [Int: TableTextExtractor.Result]) throws
        -> (text: String, warnings: [String], tableOverrides: [Int: [OutlineTable]]) {
        var lines: [String] = []
        var warnings: [String] = []
        var tableOverrides: [Int: [OutlineTable]] = [:]
        let ordinaryTableCounts = Dictionary(uniqueKeysWithValues: outline.slides.map { ($0.number, $0.tables.count) })
        let sections = deck.sections.membershipSnapshot()
        if !sections.isEmpty {
            lines += ["", "## Sections", ""]
            for section in sections {
                let indices = section.slideIndices
                if indices.isEmpty {
                    lines.append("- \(inline(section.name))")
                } else {
                    let slides = indices.map { String($0 + 1) }.joined(separator: ", ")
                    lines.append("- \(inline(section.name)) — slides \(slides)")
                }
            }
        }
        for (index, entry) in entries.enumerated() {
            try Task.checkCancellation()
            guard let slide = try? entry.get() else { continue }
            if let extraction = extractedTables[index] {
                warnings += extraction.warnings.map { "slide \(index + 1): " + $0 }
                // Keys use the outline's one-based slide numbers. Empty overrides
                // also remove lexical namespace lookalikes from the artifact.
                tableOverrides[index + 1] = extraction.tables.filter { !$0.rows.isEmpty }
                    .map { OutlineTable(rows: $0.rows) }
                if (ordinaryTableCounts[index + 1] ?? 0) > extraction.tables.count {
                    warnings.append("slide \(index + 1): some table payloads could not be resolved in the DrawingML namespace")
                }
            }
            let comments = DeckDetailExtractor.comments(in: slide)
            guard !comments.isEmpty else { continue }
            lines += ["", "## Slide \(index + 1) comments", ""]
            for comment in comments {
                let status = comment.kind == "legacy" ? "legacy" : (comment.resolved ? "resolved" : "open")
                lines.append("### \(inline(comment.author)) (\(status))")
                lines += quoted(comment.text)
                for reply in comment.replies {
                    lines += ["", "Reply — \(inline(reply.author))"]
                    lines += quoted(reply.text)
                }
                lines.append("")
            }
        }
        return (lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n", warnings, tableOverrides)
    }

    private static func inline(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.utf8.count)
        let scalars = text.unicodeScalars
        var i = scalars.startIndex
        while i < scalars.endIndex {
            let s = scalars[i]
            let next = scalars.index(after: i)
            switch s.value {
            case 13: // '\r' (collapse \r\n as one space)
                result.append(" ")
                if next < scalars.endIndex && scalars[next].value == 10 {
                    i = scalars.index(after: next)
                    continue
                }
            case 10: // '\n'
                result.append(" ")
            case 92, 96, 42, 95, 91, 93, 60, 62, 35, 124:
                // \, `, *, _, [, ], <, >, #, |
                result.append("\\")
                result.unicodeScalars.append(s)
            default:
                result.unicodeScalars.append(s)
            }
            i = next
        }
        return result
    }

    private static func quoted(_ text: String) -> [String] {
        var result: [String] = []
        let scalars = text.unicodeScalars
        var lineStart = scalars.startIndex
        var i = lineStart
        while i < scalars.endIndex {
            let value = scalars[i].value
            if value == 13 || value == 10 {
                result.append("> " + inline(String(scalars[lineStart..<i])))
                let next = scalars.index(after: i)
                if value == 13 && next < scalars.endIndex && scalars[next].value == 10 {
                    i = scalars.index(after: next)
                } else {
                    i = next
                }
                lineStart = i
            } else {
                i = scalars.index(after: i)
            }
        }
        result.append("> " + inline(String(scalars[lineStart..<scalars.endIndex])))
        return result
    }

}
