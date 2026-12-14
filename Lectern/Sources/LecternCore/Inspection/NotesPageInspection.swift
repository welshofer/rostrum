import Foundation
import Rostrum

/// An independently loaded, immutable notes preview. Large decks pay for a
/// notes render only when the reader opens that page.
public struct NotesPageInspection: Sendable {
    public let fileURL: URL
    /// One-based slide position, matching the inspector and exported filenames.
    public let slideNumber: Int
    public let svg: String
    public let diagnostics: SlidePreviewDiagnostics
}

extension DeckInspector {
    /// Synchronous, CPU-bound work: call off the main actor. The source is
    /// reopened with the same decompression limit as normal inspection and is
    /// never saved or edited. Cancellation is checked around the render.
    public static func inspectNotesPage(
        deckAt url: URL, slideNumber: Int,
        limits: ZipReader.Limits = .init(totalUncompressedBytes: DeckInspector.defaultReadLimit)
    ) throws -> NotesPageInspection {
        try Task.checkCancellation()
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard !data.isEmpty else { throw DeckInspectionError.emptyFile }
        let deck: Presentation
        do {
            deck = try Presentation(data: data, validation: .onAccess, limits: limits)
        } catch {
            throw DeckInspectionError.cannotOpen(String(describing: error))
        }
        guard slideNumber > 0, slideNumber <= deck.slides.count else {
            throw DeckInspectionError.cannotOpen("Slide \(slideNumber) does not exist.")
        }
        try Task.checkCancellation()
        let slide = try deck.slides.slide(at: slideNumber - 1)
        _ = deck.registerEmbeddedFonts()
        let families = try notesFontFamilies(for: slide, in: deck)
        _ = InstalledFonts.register(in: deck, families: families + ["Arial"] + DeckPreviews.symbolFallbackFamilies)
        deck.fonts.previewFallbackFamily = "Arial"
        deck.fonts.previewSymbolFallbackFamilies = DeckPreviews.symbolFallbackFamilies
        try Task.checkCancellation()
        let result = try deck.renderNotesSVGReportingProblems(slideAt: slideNumber - 1, pixelWidth: 960)
        try Task.checkCancellation()
        return NotesPageInspection(fileURL: url, slideNumber: slideNumber, svg: result.svg,
            diagnostics: SlidePreviewDiagnostics(slideNumber: slideNumber, problems: result.problems))
    }

    static func notesFontFamilies(for slide: Slide, in deck: Presentation) throws -> [String] {
        let explicit = DeckDetailExtractor.declaredFonts(in: try slide.part.dom())
        let notesPart = slide.part.rels
            .first(ofType: RelType.notesSlide, includeExternal: false)
            .flatMap { try? deck.package.part(at: PackURI.resolve(target: $0.target, relativeTo: slide.part.uri.baseURI)) }
        return try InspectionFonts.families(in: deck, explicit: explicit, notes: .slide(notesPart))
    }
}
