import Foundation
import Rostrum

/// One slide, reduced to what an inspector view shows.
///
/// Deliberately plain types. Rostrum's `DeckOutline` is the real extraction
/// model, but LecternCore is the app's entire API surface — the app target
/// links this and nothing below it — so what crosses that line is `String` and
/// `Int`, not a type from a module the app does not import.
public struct SlideDigest: Sendable, Identifiable {
    /// 1-based, and the same number the export uses for `slide-NN`.
    public var id: Int { number }
    public let number: Int
    public let title: String?
    public let subtitle: String?
    /// Body text, one entry per paragraph, already indented to its outline
    /// level so the view can print it without knowing about levels.
    public let bullets: [String]
    public let tableCount: Int
    public let tables: [TableInspection]
    public let chartTitles: [String]
    /// Filenames the export would write into this slide's folder.
    public let assetNames: [String]
    public let notes: [String]
    /// A notes page can contain artwork even when its body text is empty.
    public let hasNotesPage: Bool

    /// Which layout and master this slide is built on — the first thing worth
    /// knowing about a slide somebody else formatted.
    public let layoutName: String
    public let masterName: String
    /// How many of each kind of shape the slide carries, keyed by a name a
    /// person can read rather than by `ShapeKind`.
    public let shapeCounts: [String: Int]
    public let comments: [CommentInspection]
    public let mediaCount: Int

    public var hasAttachments: Bool { !assetNames.isEmpty || !chartTitles.isEmpty }
    public var shapeCount: Int { shapeCounts.values.reduce(0, +) }
}

/// What a deck turns out to be made of.
///
/// The read-side counterpart to `DeckResult`: where that describes a deck
/// Lectern just wrote, this describes one it just opened.
///
/// Every field is a value. `Presentation` is not `Sendable` and must not leave
/// the actor that opened it, so the deck is taken apart where it is opened and
/// only this comes back.
public struct DeckInspection: Sendable {
    public let fileURL: URL
    public let fileName: String
    public let byteCount: Int

    public let slideCount: Int
    public let layoutCount: Int
    public let masterCount: Int
    public let mediaCount: Int
    public let chartCount: Int
    public let embedCount: Int
    public let notesCount: Int
    public let partCount: Int
    /// e.g. `13.33in × 7.50in`.
    public let slideSize: String
    /// Whether the file is a deck, a template or a slide show.
    public let documentKind: String
    /// The sections the deck is divided into, with the slides in each; empty
    /// when the deck has none.
    public let sections: [SectionInspection]

    /// What the file says about itself — author, company, when it was made.
    public let properties: DeckPropertyInspection
    /// The two fonts the theme names.
    public let themeFonts: [String]
    /// Fonts individual runs ask for by name, over the theme's head.
    public let explicitFonts: [String]
    /// Fonts the file actually carries inside it.
    public let embeddedFonts: [String]
    /// Every master with the layouts it owns and the fonts it names.
    public let masters: [MasterInspection]
    /// Every chart in the deck, with what it plots and whether Lectern could
    /// write new numbers into it.
    public let charts: [ChartInspection]

    /// Rostrum's schema lint on a deck it did not write. Empty is the normal
    /// case, and an entry is a fact about the file rather than about Lectern.
    public let schemaIssues: [String]
    /// Parts the package carried that the reader could not place.
    public let readWarnings: [String]
    /// Slides the extraction could not read at all.
    public let outlineWarnings: [String]

    public let slides: [SlideDigest]

    /// One record per original slide; a failed render remains an explicit slot.
    /// Empty only when preview generation was skipped.
    public let previewRecords: [SlidePreviewRecord]
    public var previewSlideNumbers: [Int] { previewRecords.map(\.number) }
    public var previewDiagnostics: [SlidePreviewDiagnostics] = []
    public var previews: [String] { previewRecords.map(\.displaySVG) }
    public var previewTitles: [String] { previewRecords.map(\.title) }

    public var previewWarnings: [String] {
        previewRecords.flatMap { record in record.warnings.map { "Slide \(record.number): \($0)" } }
    }

    public var previewFindingGroups: [PreviewFindingGroup] {
        PreviewFindingGroup.collect(records: previewRecords, diagnostics: previewDiagnostics)
    }

    public var hasFindings: Bool {
        !schemaIssues.isEmpty || !readWarnings.isEmpty || !outlineWarnings.isEmpty || !previewWarnings.isEmpty
    }

    /// A size a person can read, computed the same way every time.
    public var formattedSize: String {
        if byteCount < 1024 { return "\(byteCount) B" }
        let units = ["KB", "MB", "GB"]
        var value = Double(byteCount) / 1024
        var unit = 0
        while value >= 1024, unit < units.count - 1 {
            value /= 1024
            unit += 1
        }
        return String(format: "%.1f", value) + " " + units[unit]
    }
}

/// Open a deck and take it apart, reporting progress as it goes.
///
/// Opening a large deck, walking every shape for its text and rendering a
/// picture of every slide are all real work — on a sixty-slide deck with
/// photographic media that is seconds, not milliseconds. So this says what it
/// is doing rather than leaving a window frozen with no explanation, and it
/// checks for cancellation between slides.
public enum DeckInspector {
    /// Same conservative ceiling `pptx-tool` uses: far above a real deck, far
    /// below what a zip bomb wants. Inspection is the one path that opens a
    /// file chosen from outside the app's own container, so inheriting
    /// Rostrum's `.unlimited` library default would make this an unbounded
    /// decompression entry point.
    public static let defaultReadLimit = 1 << 30

    public enum Event: Sendable, Equatable {
        case opening
        case validating
        case extracting
        /// Previews are the slow part and the only step with a real
        /// denominator, so it is the one that can drive a determinate bar.
        case rendering(done: Int, total: Int)
        case finished
    }

    /// Inspect the deck at `url`.
    ///
    /// Call this off the main actor — it is synchronous, CPU-bound, and opens
    /// a `Presentation`, which must not cross an actor boundary.
    ///
    /// - Parameter renderPreviews: pass `false` to skip the slowest step when
    ///   only the numbers and the text are wanted.
    public static func inspect(deckAt url: URL,
                               renderPreviews: Bool = true,
                               limits: ZipReader.Limits =
                                   .init(totalUncompressedBytes: DeckInspector.defaultReadLimit),
                               onEvent: (Event) -> Void = { _ in }) throws -> DeckInspection {
        try Task.checkCancellation()
        onEvent(.opening)
        let data = try PipelineTrace.measure("inspect.read") {
            try Data(contentsOf: url, options: .mappedIfSafe)
        }
        guard !data.isEmpty else { throw DeckInspectionError.emptyFile }
        let deck: Presentation
        do {
            deck = try PipelineTrace.measure("inspect.open") { try Presentation(data: data, limits: limits) }
        } catch {
            throw DeckInspectionError.cannotOpen(String(describing: error))
        }
        let embeddedFonts = PipelineTrace.measure("preview.embeddedFonts") { deck.registerEmbeddedFonts().sorted() }

        try Task.checkCancellation()
        onEvent(.validating)
        // A deck somebody else wrote is exactly the one whose lint might throw;
        // that is a finding, not a failure of the inspection.
        let issues = (try? PipelineTrace.measure("inspect.validate") { try deck.validate() }) ?? []

        onEvent(.extracting)
        let extraction = PipelineTrace.begin("inspect.extract")
        defer { extraction?.end(outcome: "interrupted") }
        let detail = try DeckDetailExtractor.walkEnforcingTableBudget(deck)
        let outline = deck.outline()
        let digests = outline.slides.map { slide in
            digest(of: slide, detail: detail.slideDetails[slide.number - 1])
        }

        extraction?.end()
        var previews = DeckPreviews()
        if renderPreviews {
            previews = try DeckPreviews.render(from: deck, explicitFonts: detail.explicitFonts) { done, total in
                onEvent(.rendering(done: done, total: total))
            }
        }

        try Task.checkCancellation()
        var masterCount = 0
        var mediaCount = 0
        var chartCount = 0
        var embedCount = 0
        var notesCount = 0
        for part in deck.package.parts.values {
            switch part.contentType {
            case ContentType.slideMaster:
                masterCount += 1
            case ContentType.chart, ContentType.extendedChart:
                chartCount += 1
            case ContentType.notesSlide:
                notesCount += 1
            default:
                let lower = part.uri.value.lowercased()
                if lower.hasPrefix("/ppt/media/") { mediaCount += 1 }
                else if lower.hasPrefix("/ppt/embeddings/") { embedCount += 1 }
            }
        }
        onEvent(.finished)
        return DeckInspection(
            fileURL: url,
            fileName: url.lastPathComponent,
            byteCount: data.count,
            slideCount: deck.slides.count,
            layoutCount: deck.allLayouts.count,
            masterCount: masterCount,
            mediaCount: mediaCount,
            chartCount: chartCount,
            embedCount: embedCount,
            notesCount: notesCount,
            partCount: deck.package.parts.count,
            slideSize: String(format: "%.2fin × %.2fin",
                              deck.slideSize.width.inches, deck.slideSize.height.inches),
            documentKind: DeckDetailExtractor.name(of: deck.documentKind),
            sections: deck.sections.membershipSnapshot().map {
                SectionInspection(id: $0.id, name: $0.name, slideIndices: $0.slideIndices)
            },
            properties: DeckDetailExtractor.properties(of: deck),
            themeFonts: DeckDetailExtractor.themeFonts(of: deck),
            explicitFonts: detail.explicitFonts.sorted(),
            embeddedFonts: embeddedFonts,
            masters: DeckDetailExtractor.masters(of: deck),
            charts: detail.charts,
            schemaIssues: issues.map { "\($0)" },
            readWarnings: deck.package.readWarnings,
            outlineWarnings: outline.warnings + detail.issues,
            slides: digests,
            previewRecords: previews.records, previewDiagnostics: previews.diagnostics)
    }

    private static func digest(of slide: SlideOutline,
                               detail: DeckDetailExtractor.SlideDetail?) -> SlideDigest {
        let bullets = slide.body.flatMap { block in
            block.paragraphs.map { paragraph in
                String(repeating: "    ", count: min(paragraph.level, 6))
                    + paragraph.text.replacingOccurrences(of: "\n", with: " ")
            }
        }
        return SlideDigest(number: slide.number,
                           title: slide.title,
                           subtitle: slide.subtitle,
                           bullets: bullets,
                           tableCount: detail?.tables.count ?? slide.tables.count,
                           tables: detail?.tables ?? slide.tables.enumerated().map { TableInspection(index: $0.offset, rows: $0.element.rows) },
                           chartTitles: slide.charts.map { $0.title ?? "Untitled chart" },
                           assetNames: slide.assets.map(\.filename),
                           notes: slide.notes,
                           hasNotesPage: detail?.hasNotesPage ?? !slide.notes.isEmpty,
                           layoutName: detail?.layoutName ?? "Unknown layout",
                           masterName: detail?.masterName ?? "",
                           shapeCounts: detail?.shapeCounts ?? [:],
                           comments: detail?.comments ?? [],
                           mediaCount: detail?.mediaCount ?? 0)
    }
}
