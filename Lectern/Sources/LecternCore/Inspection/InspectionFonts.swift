import Foundation
import Rostrum

enum InspectionFonts {
    enum NotesScope {
        case none
        case slide(Part?)
        case all
    }

    /// Slide declarations alone miss fonts inherited from layouts, masters and
    /// theme overrides. Read these once per inspection; registration is bounded
    /// and leaves already registered embedded faces in place.
    static func families(in deck: Presentation, explicit: Set<String>? = nil, includeNotes: Bool = false) throws -> [String] {
        try families(in: deck, explicit: explicit, notes: includeNotes ? .all : .none)
    }

    static func families(in deck: Presentation, explicit: Set<String>? = nil, notes: NotesScope) throws -> [String] {
        var families = explicit ?? []
        var types: Set<String> = [
            ContentType.slideLayout,
            ContentType.slideMaster,
            ContentType.theme,
            ContentType.chart,
            ContentType.extendedChart,
            ContentType.presentationMain,
            ContentType.presentationTemplateMain,
            ContentType.slideShowMain,
            ContentType.tableStyles,
            "application/vnd.openxmlformats-officedocument.themeOverride+xml",
            "application/vnd.ms-office.drawingml.diagramDrawing+xml",
        ]
        // Inspection has already walked the slides. Other saved-deck callers
        // discover the same declarations without extracting the entire outline.
        if explicit == nil {
            try Task.checkCancellation()
            for entry in deck.slides.indexedSnapshot() {
                try Task.checkCancellation()
                guard let slide = try? entry.get(), let root = try? slide.part.dom() else { continue }
                families.formUnion(DeckDetailExtractor.declaredFonts(in: root))
            }
        }
        switch notes {
        case .none:
            break
        case .all:
            types.formUnion([ContentType.notesSlide, ContentType.notesMaster])
        case .slide(let notesPart):
            if let notesPart {
                types.insert(ContentType.notesMaster)
                try Task.checkCancellation()
                if let root = try? notesPart.dom() {
                    families.formUnion(DeckDetailExtractor.declaredFonts(in: root))
                }
            }
        }
        for part in deck.package.parts.values.sorted(by: { $0.uri.value < $1.uri.value }) {
            try Task.checkCancellation()
            guard types.contains(part.contentType), let root = try? part.dom() else { continue }
            families.formUnion(DeckDetailExtractor.declaredFonts(in: root))
        }
        return families.sorted()
    }
}
