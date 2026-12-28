import Foundation
import Rostrum
import RostrumLayout
#if canImport(CoreGraphics)
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#endif
#if canImport(CoreText)
import CoreText
#endif

public struct DeckResult: Sendable, Equatable {
    public var recoveryURL: URL? = nil
    public let url: URL
    public let slideCount: Int
    /// `var`, not `let`: the app appends run-level notes — "images were
    /// skipped, the key failed its check" — that the pipeline below this
    /// struct cannot know about.
    public var warnings: [String]
    /// Schema-rule violations Rostrum's lint found in the deck we just wrote —
    /// a missing required attribute somewhere in the XML. Distinct from
    /// `warnings`, which are about the model's plan: these are ours, and an
    /// empty list is the normal case.
    public let schemaIssues: [String]
    /// Unavailable regular/bold/italic/bold-italic faces of the requested style
    /// families. Text using these faces falls back to estimated measurements.
    /// Availability is a fact about this machine, not a defect in the deck.
    public let unmeasuredFonts: [String]
    /// Preview approximations, separate from problems in the exported deck.
    public var previewWarnings: [String] = []
    /// One self-contained SVG per slide, rendered by Rostrum from the deck it
    /// just wrote, with a placeholder occupying each failed slide slot. Preview
    /// failure is never fatal: the `.pptx` on disk is the deliverable.
    ///
    /// `String` rather than a view or an image so it crosses the actor
    /// boundary as a value; `Presentation` is not `Sendable` and must not
    /// leave.
    public var previews: [String] { previewRecords.map(\.displaySVG) }
    /// Prepared on the rendering actor and reused by the UI without rehashing SVGs.
    public let previewRecords: [SlidePreviewRecord]
    /// Slide titles, index-aligned with `previews`, so the contact sheet can
    /// tell VoiceOver what a tile SAYS — "Slide 3 of 12: Why now" — rather
    /// than only where it sits. A slide with no title contributes "".
    public var previewTitles: [String] { previewRecords.map(\.title) }
    /// Original deck positions, aligned with `previews` even if a slide failed.
    public var previewSlideNumbers: [Int] { previewRecords.map(\.number) }
    /// Known limitations and failures in the SVG previews. Kept apart from
    /// model warnings, XML validation, font measurement and dropped content.
    public let previewDiagnostics: [SlidePreviewDiagnostics]
    /// The same grouped preview findings the inspector shows for this deck.
    public var previewFindingGroups: [PreviewFindingGroup] {
        PreviewFindingGroup.collect(records: previewRecords, diagnostics: previewDiagnostics)
    }
    /// Content the model asked for that did not make it onto the slide — the
    /// 5th metric and the 6th process step past a builder's capacity, or an
    /// image that was generated and then failed to place. A third bucket
    /// rather than a `warnings` entry: `warnings` are about the model's plan,
    /// `schemaIssues` are about our XML, and this is about what the deck was
    /// supposed to contain and doesn't.
    public let droppedContent: [String]
    /// Tokens the provider reported for every text request in the run,
    /// including repair and polish. Zero for a deck rebuilt on this device.
    public var usage = Usage()
    /// Images the run asked for, whether or not they arrived. The provider
    /// bills them apart from the tokens above.
    public var imageRequests = 0
    /// What the run cost, in words. Written when the deck is made, so changing
    /// the model in Settings afterwards does not reprice it.
    public var costNote: String?
}

public enum RenderError: Error {
    case renderFailed(underlying: String)
}

/// Turns a validated `DeckIR` into a native `.pptx` via Rostrum's builders. An
/// actor per invariant I2: the (non-`Sendable`) Rostrum presentation is created,
/// mutated, and saved entirely inside here — only a `DeckResult` (URLs + value
/// types) leaves.
public actor DeckRenderer {
    static let deckReadLimits = ZipReader.Limits(totalUncompressedBytes: DeckInspector.defaultReadLimit)

    public init() {}

    /// Recompose only the requested slide in a copy of the existing package.
    /// Its URI remains stable, so navigation, sections and notes keep working.
    public func retrySlide(snapshotURL: URL, sourceURL: URL?, slideID: String,
                           variant: Int, into directory: URL) throws -> DeckResult {
        try Task.checkCancellation()
        var saved = try RenderSnapshot.load(snapshotURL)
        guard var input = saved.deck.slides.first(where: { $0.id == slideID }) else {
            throw RenderError.renderFailed(underlying: "This slide is not in the saved content.")
        }
        let designSource = saved.design.map(DesignSource.markdown)
        let template = try saved.template()
        if template == nil, variant > 0, input.kind == .bullets, let bullets = input.body?.bullets, bullets.count > 1 {
            let lines = bullets.map { ([$0.text] + ($0.subBullets ?? [])).joined(separator: "\n") }
            let split = (lines.count + 1) / 2
            input.layout = "twoColumn"
            input.body?.left = Column(heading: "", bullets: Array(lines.prefix(split)))
            input.body?.right = Column(heading: "", bullets: Array(lines.dropFirst(split)))
            input.body?.bullets = nil
        }
        if let position = saved.deck.slides.firstIndex(where: { $0.id == slideID }) { saved.deck.slides[position] = input }
        guard let sourceURL else {
            var result = try render(saved.deck, design: designSource, notesEnabled: saved.notesEnabled,
                into: directory, warnings: [], images: saved.images, useSmartArt: saved.useSmartArt, template: template,
                layoutVariants: [slideID: variant])
            result.recoveryURL = snapshotURL
            return result
        }
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: temporary) }
        let presentation = try Presentation(data: Data(contentsOf: sourceURL, options: .mappedIfSafe), limits: Self.deckReadLimits)
        let missingFonts = Self.registerInstalledFonts(for: presentation)
        guard let index = (0..<presentation.slides.count).first(where: { (try? presentation.slides[$0].part.dom().firstChild(named: "p:cSld")?[attribute: "name"]) == "Lectern:" + slideID }) else {
            throw RenderError.renderFailed(underlying: "This deck no longer contains the saved slide. The original was left unchanged.")
        }
        try Task.checkCancellation()
        let original = try presentation.slides[index]
        var warnings: [String] = [], dropped: [String] = []
        var one = saved.deck; one.slides = [input]; one.sections = nil
        // Preserve running furniture when recovering an authored non-opener.
        let needsOpener = template == nil && index > 0
        if needsOpener { one.slides.insert(IRSlide(id: "recovery-opener", layout: "title", title: ""), at: 0) }
        let result = try render(one, design: designSource, notesEnabled: saved.notesEnabled,
            into: temporary, warnings: [], images: saved.images.filter { $0.key == slideID }, useSmartArt: saved.useSmartArt,
            template: template, layoutVariants: [slideID: variant], renderPreviews: false, isPartOfDeck: saved.deck.slides.count > 1)
        let rendered = try Presentation(data: Data(contentsOf: result.url, options: .mappedIfSafe), limits: Self.deckReadLimits)
        if needsOpener { try rendered.slides.remove(at: 0) }
        try Self.replaceAuthoredPages(in: presentation, startingAt: index, with: rendered,
            input: input, savedIDs: Set(saved.deck.slides.map(\.id)))
        dropped = result.droppedContent
        warnings = result.warnings
        try original.part.dom().firstChild(named: "p:cSld")?[attribute: "name"] = "Lectern:" + slideID
        original.part.markDirty()
        try presentation.validateTemplateBindings()
        let issues = try presentation.validate().map(\.description)
        try Task.checkCancellation()
        let url = try Self.save(presentation, title: saved.deck.meta.title + " revised", in: directory)
        let previews = DeckPreviews.savedDeck(at: url, failureContext: presentation)
        return DeckResult(recoveryURL: snapshotURL, url: url, slideCount: presentation.slides.count,
            warnings: warnings, schemaIssues: issues, unmeasuredFonts: missingFonts.missing, previewWarnings: previews.warnings,
            previewRecords: previews.records, previewDiagnostics: previews.diagnostics, droppedContent: dropped)
    }

    // MARK: - Document metadata

    /// Fill in `docProps` from the IR, so the deck arrives with an identity.
    /// PowerPoint's info pane, Finder's Get Info, Spotlight, SharePoint and
    /// every "recent documents" list read these; a deck with none of them
    /// shows up as an untitled file that nothing wrote.
    ///
    /// Timestamps are deliberately not stamped. Rostrum never sets them for
    /// you (see `DocumentProperties`) precisely so that building the same IR
    /// twice yields the same bytes, and Lectern has no reason to give that up.
    /// Turn the agenda's rows into "go to slide" jumps at the section each one
    /// names. The deck already declares its sections; this is what makes them
    /// navigable in presenter mode instead of decorative.
    ///
    /// - Parameters:
    ///   - agenda: the slide as the model wrote it, before it was paginated.
    ///   - deck: the paginated deck that `built` was made from.
    private static func linkAgenda(_ agenda: IRSlide?, in deck: DeckIR, _ built: [String: Slide]) {
        guard let sections = deck.sections, !sections.isEmpty, let agenda, let items = agenda.body?.items else { return }
        // Agenda rows are written in section order, so row i names section i.
        // A section whose slides all failed to build simply goes unlinked.
        let targets = sections.map { section in section.slideIds.compactMap { built[$0] }.first }
        // Compared without spaces: a line break in a row is not part of its runs.
        func key(_ text: String?) -> String { (text ?? "").filter { !$0.isWhitespace } }
        let pages = deck.slides.drop { $0.id != agenda.id }
            .prefix { $0.id == agenda.id || ($0.kind == .agenda && $0.id.hasPrefix(agenda.id + "-continued-")) }
        // What the pages list, in order: lines that moved there from around the
        // title, then the rows. Each can continue on the next page.
        var texts: [(section: Int?, rest: String)] = []
        let hasMoved = pages.flatMap { $0.body?.items ?? [] }.map(key).joined() != items.map(key).joined()
        for (line, kept) in [(agenda.body?.kicker, pages.first?.body?.kicker), (agenda.body?.lead, pages.first?.body?.lead)] where hasMoved && key(kept).isEmpty {
            texts.append((nil, key(line)))
        }
        texts = (texts + items.enumerated().map { ($0.offset, key($0.element)) }).filter { !$0.rest.isEmpty }
        for page in pages {
            let pieces = (page.body?.items ?? []).map(key).filter { !$0.isEmpty }
            let paragraphs = (built[page.id]?.shapes.filter { !["title", "ctrTitle"].contains($0.placeholder?.type) } ?? [])
                .compactMap(\.textFrame).flatMap(\.paragraphs).filter { !key($0.plainText).isEmpty }
            // Beside the title, only the kicker and the lead come before the rows.
            let header = [page.body?.kicker, page.body?.lead].filter { !key($0).isEmpty }.count
            let rows = Array(paragraphs.dropFirst(header).prefix(pieces.count))
            guard rows.map({ key($0.plainText) }) == pieces else { return }
            for (row, piece) in zip(rows, pieces) {
                guard let text = texts.first, text.rest.hasPrefix(piece) else { return }
                if let section = text.section, section < targets.count, let target = targets[section] {
                    for run in row.runs { run.setSlideLink(to: target) }
                }
                texts[0].rest.removeFirst(piece.count)
                if texts[0].rest.isEmpty { texts.removeFirst() }
            }
        }
    }

    /// Slide numbers and a running footer — what every real deck has and no
    /// generated one ever remembers. Best effort: furniture is not worth
    /// failing a deck that is otherwise finished.
    /// Every point already carries its number, so the scale beside it is
    /// redundant furniture — and the default gridlines are the heaviest thing
    /// on the slide.
    private static let labelledAxis = AxisOptions(hidden: true, gridlines: false)

    private static func addFurniture(_ deck: DeckIR, to presentation: Presentation, hasFooter: Bool, fitter: AuthoredLayoutEngine) {
        // From slide 2: the opener already carries the deck title, so a footer
        // repeating it and a "1" beneath it are noise on the one slide with
        // the most deliberate composition.
        _ = try? presentation.showSlideNumbers(from: 1)
        // On one line, however many the title has on the cover. One that is too
        // long for that is tried on a slide of its own, and left out.
        let footer = deck.meta.title.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
        let count = presentation.slides.count
        guard hasFooter, count > 1, !footer.isEmpty, let trial = try? presentation.slides.add() else { return }
        let fits = (try? presentation.footer(footer, from: count)) != nil && (try? fitter.fitText(in: trial)) != nil
        try? presentation.slides.remove(at: count)
        if fits { _ = try? presentation.footer(footer, from: 1) }
    }

    private static func stampProperties(of deck: DeckIR, on presentation: Presentation) {
        // A live view onto docProps, not a value to write back — every setter
        // goes straight to the part.
        let properties = presentation.documentProperties
        properties.title = deck.meta.title
        // The subtitle is the deck's one-line pitch; `subject` is where every
        // document inspector looks for exactly that.
        if let subtitle = deck.meta.subtitle, !subtitle.isEmpty {
            properties.subject = subtitle
        }
        if let audience = deck.meta.audience, !audience.isEmpty {
            properties.category = audience
        }
        properties.application = "Lectern (Rostrum)"
    }

    // MARK: - Text measurement

    private static func registerInstalledFonts(for presentation: Presentation) -> InstalledFonts.RegistrationReport {
        _ = PipelineTrace.measure("generation.embeddedFonts") { presentation.registerEmbeddedFonts() }
        let discovery = PipelineTrace.begin("generation.fontDiscovery")
        let style = presentation.style
        var wanted: Set<String> = [style.headingFont, style.bodyFont]
        for role in TypeRole.allCases { wanted.insert(style.type(role).font) }
        for master in presentation.slideMasters {
            if let font = master.theme?.majorFont { wanted.insert(font) }
            if let font = master.theme?.minorFont { wanted.insert(font) }
            for layout in master.layouts {
                for slot in layout.placeholders {
                    if let font = layout.textDefaults(for: slot.index).paragraph.firstChild(named: "a:defRPr")?.firstChild(named: "a:latin")?[attribute: "typeface"], !font.hasPrefix("+") { wanted.insert(font) }
                }
            }
        }

        discovery?.end()
        return PipelineTrace.measure("generation.installedFonts") {
            InstalledFonts.registerForGeneration(in: presentation, families: wanted.sorted())
        }
    }

    // Internal compatibility helpers used by existing platform resolver tests.
    #if canImport(CoreText)
    static func installedFontFile(named name: String) -> URL? {
        InstalledFonts.Session().firstFile(named: name, system: true)
    }
    static func officeFontFile(named name: String) -> URL? {
        InstalledFonts.Session().firstFile(named: name, system: false)
    }
    static func familyCandidates(for name: String) -> [String] {
        InstalledFonts.familyCandidates(for: name)
    }
    static func faceIndex(named name: String, in data: Data) -> Int? {
        for index in 0..<64 {
            guard let metrics = try? FontMetrics(data: data, fontIndex: index) else { return nil }
            if metrics.familyNames.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { return index }
        }
        return nil
    }
    #endif

    public func render(_ deck: DeckIR, designURL: URL?, notesEnabled: Bool,
                       template: DeckTemplate, into directory: URL,
                       warnings: [String] = [], images: [String: Data] = [:], useSmartArt: Bool = false) throws -> DeckResult {
        try render(deck, designURL: designURL, notesEnabled: notesEnabled, into: directory,
                   warnings: warnings + template.warnings, images: images, useSmartArt: useSmartArt,
                   template: template.nativeTemplate())
    }

    /// Render into `directory`, using the template snapshot when supplied;
    /// otherwise apply `designURL`. Validation warnings pass through to the result.
    public func render(_ deck: DeckIR, designURL: URL?, notesEnabled: Bool,
                       into directory: URL, warnings: [String] = [],
                       images: [String: Data] = [:], useSmartArt: Bool = false,
                       template: PowerPointTemplate? = nil, layoutVariants: [String: Int] = [:]) throws -> DeckResult {
        try render(deck, design: designURL.map(DesignSource.file), notesEnabled: notesEnabled, into: directory,
                   warnings: warnings, images: images, useSmartArt: useSmartArt, template: template, layoutVariants: layoutVariants)
    }

    enum DesignSource: Sendable {
        case file(URL)
        case markdown(String)
    }

    func render(_ deck: DeckIR, design: DesignSource?, notesEnabled: Bool,
                into directory: URL, warnings: [String], images: [String: Data], useSmartArt: Bool,
                template: PowerPointTemplate?, layoutVariants: [String: Int] = [:],
                renderPreviews: Bool = true, isPartOfDeck: Bool = false) throws -> DeckResult {
        do {
            // Rendering is now the slowest phase — font registration, package
            // deflate, the schema lint, N SVG renders — so Cancel has to reach
            // it. Without these the user is returned to Compose and then, a few
            // seconds later, thrown into a Result screen for the deck they just
            // cancelled, with the file already written.
            try Task.checkCancellation()
            let preparation = PipelineTrace.begin("generation.prepare")
            defer { preparation?.end(outcome: "interrupted") }
            let presentation = try template.map { try Presentation.fromTemplate(data: $0.data, limits: PowerPointTemplate.readLimits) } ?? Presentation()
            if template == nil {
                switch design {
                case .file(let url): _ = try presentation.applyDesign(contentsOf: url)
                case .markdown(let text): presentation.applyDesign(Design.parse(text))
                case nil: break
                }
                try presentation.compileThemeMaster()
                while presentation.slides.count > 0 { try presentation.slides.remove(at: 0) }
            }
            // After applyDesign: the style is what decides which typefaces the
            // builders will be measuring with.
            preparation?.end()
            let registration = Self.registerInstalledFonts(for: presentation)

            let layout = PipelineTrace.begin("generation.layout")
            defer { layout?.end(outcome: "interrupted") }
            var dropped: [String] = []
            var layoutWarnings: [String] = []
            let measurer = TemplateRendering.measurer
            let templateEngine = TemplateLayoutEngine(presentation: presentation, measure: measurer)
            let authoredEngine = AuthoredLayoutEngine(presentation: presentation, measure: measurer)
            let agenda = deck.slides.first { $0.kind == .agenda }
            // A deck of one drawing has no footer, also when it needs two slides.
            let isDrawing = deck.slides.first.map { $0.kind == .chart || PanelPagination.blocks($0) != nil && PanelRendering.content($0) == nil } == true
            let hasFooter = deck.slides.count > 1 || isPartOfDeck || !isDrawing
            var images = images, layoutVariants = layoutVariants
            var deck = try PipelineTrace.measure("layout.templatePreparation") {
                try template.map { try TemplateRendering.prepare(deck, in: presentation, template: $0, warnings: &layoutWarnings, engine: templateEngine, layoutVariants: &layoutVariants, images: &images) } ?? deck
            }
            let tables = try PipelineTrace.measure("layout.tables") {
                try TableRendering.prepare(deck, engine: templateEngine,
                    masterURI: template?.selectedMasterID, templateBacked: template != nil)
            }
            deck = tables.deck
            layoutWarnings += tables.warnings
            if template == nil {
                let prepared = try PipelineTrace.measure("layout.authoredPagination") {
                    try Self.paginate(deck, images: images, in: presentation, useSmartArt: useSmartArt, fitter: authoredEngine)
                }
                deck = prepared.deck; images = prepared.images; layoutWarnings += prepared.warnings
                dropped += prepared.omitted
            }
            layout?.end()
            let composition = PipelineTrace.begin("generation.compose")
            defer { composition?.end(outcome: "interrupted") }
            var tablePages: [String: Slide] = [:]
            var builtSlides: [String: Slide] = [:]
            var fullBleedInk: [PackURI: Color] = [:]
            var headlines: [PackURI: Shape] = [:]
            for slide in deck.slides {
                try Task.checkCancellation()
                // Decided before the builder runs: reserving the panel changes
                // how wide the text is laid out, so it cannot be discovered
                // afterwards when the picture is placed.
                var imageSide: SideImage?
                if case .sidePanel(let side) = slide.kind.imagePlacement, images[slide.id] != nil {
                    imageSide = side
                }
                let sideImage = imageSide != nil
                let built: Slide
                if let group = tables.groups[slide.id] {
                    let pages = try templateEngine.composeTablePages(group.plan)
                    for (id, page) in zip(group.ids, pages) { tablePages[id] = page }
                }
                if let page = tablePages.removeValue(forKey: slide.id) {
                    built = page
                } else if let notes = tables.notes[slide.id] {
                    built = try templateEngine.compose(notes.plan, title: slide.title ?? "", columns: notes.columns)
                } else if let template {
                    built = try TemplateRendering.build(slide, in: presentation, template: template,
                                                        image: images[slide.id], warnings: &layoutWarnings,
                                                        engine: templateEngine, authoredEngine: authoredEngine,
                                                        variant: layoutVariants[slide.id] ?? 0)
                } else {
                    built = try Self.build(slide, in: presentation, useSmartArt: useSmartArt,
                                      hasSideImage: sideImage, dropped: &dropped)
                }
                let content = try built.part.dom().firstChild(named: "p:cSld")
                content?[attribute: "name"] = "Lectern:" + slide.id
                built.part.markDirty()
                builtSlides[slide.id] = built
                // Before the source is added, which does not name a slide.
                if template == nil { headlines[built.part.uri] = Self.headline(of: built, for: slide) }
                // Provenance is additive and position-independent, so every
                // layout can carry it without threading it through a builder.
                if template == nil, slide.kind != .table, let source = slide.body?.source, !source.isEmpty {
                    try Self.addAuthoredSource(source, input: slide, to: built, in: presentation,
                        hasImage: sideImage, fitter: authoredEngine)
                }
                if template == nil, let data = images[slide.id] {
                    switch slide.kind.imagePlacement {
                    case .fullBleed:
                        // Edge-to-edge background behind the text, dimmed only
                        // as much as this image needs to keep the ink legible.
                        let dark = Self.paintsADarkBackground(slide.kind, presentation.style)
                        // At working strength the field reads as the scrim
                        // colour, so the ink Rostrum picks against that colour
                        // is the ink the scrim has to serve.
                        let ink: Color = dark ? .white : .black
                        let scrimmed = Self.scrimmed(data, dark: dark,
                                                     textLuminance: ink.relativeLuminance)
                        // No alt text: a background fill is not a shape, and a
                        // decorative backdrop is what assistive tech should
                        // skip anyway.
                        do {
                            try built.setBackground(.image(scrimmed, .stretch))
                            for shape in built.shapes.all {
                                shape.textFrame?.setColor(ink)
                            }
                            fullBleedInk[built.part.uri] = ink
                        } catch {
                            Self.noteLostImage(on: slide, into: &dropped)
                        }
                    case .sidePanel(let side):
                        // A framed panel on the right (title/content sit left).
                        if let picture = try? built.shapes.addPicture(
                            data, frame: TemplateRendering.containedImageFrame(data, in: presentation.sideImagePanel(side, belowHeaderOf: built))) {
                            // The brief that generated this image *is* its
                            // description — exactly what a screen reader needs,
                            // and the app has been holding it all along.
                            // Without it PowerPoint's accessibility checker
                            // flags every generated deck.
                            picture.altText = slide.image?.prompt
                        } else {
                            Self.noteLostImage(on: slide, into: &dropped)
                        }
                    case .none:
                        break
                    }
                }
                if notesEnabled, let notes = slide.notes, !notes.isEmpty {
                    try built.setNotes(notes)
                }
            }
            applySections(deck, to: presentation)
            Self.linkAgenda(agenda, in: deck, builtSlides)
            Self.stampProperties(of: deck, on: presentation)
            if template == nil {
                Self.addFurniture(deck, to: presentation, hasFooter: hasFooter, fitter: authoredEngine)
                // Full-bleed furniture uses the same foreground as the content.
                for slide in presentation.slides {
                    if let ink = fullBleedInk[slide.part.uri] {
                        for shape in slide.shapes.all {
                            shape.textFrame?.setColor(ink)
                        }
                    }
                }
                for warning in try Self.finishAuthoredSlides(presentation, deck: deck, headlines: headlines, engine: authoredEngine)
                    where !layoutWarnings.contains(warning) { layoutWarnings.append(warning) }
            }
            composition?.end()
            try PipelineTrace.measure("generation.validateBindings") { try presentation.validateTemplateBindings() }

            // Rostrum's schema lint, run on what we are about to write rather
            // than on a deck someone opens later. It reads the DOM and mutates
            // nothing, so it costs a pass and can only tell us something we
            // would otherwise ship. Failures here are ours, not the model's.
            let schemaIssues = ((try? PipelineTrace.measure("generation.validate") { try presentation.validate() }) ?? []).map(\.description)

            // Last chance before anything lands on disk: a cancel up to here
            // leaves no file behind at all.
            try Task.checkCancellation()
            let url = try PipelineTrace.measure("generation.save") {
                try Self.save(presentation, title: deck.meta.title, in: directory)
            }
            // Previews are the tail cost and pure convenience; the deck is
            // already saved, so a cancel here skips them rather than undoing it.
            let previews = renderPreviews ? DeckPreviews.savedDeck(at: url, failureContext: presentation) : DeckPreviews()
            return DeckResult(url: url, slideCount: presentation.slides.count,
                              warnings: warnings + layoutWarnings, schemaIssues: schemaIssues,
                              unmeasuredFonts: registration.missing, previewWarnings: previews.warnings,
                              previewRecords: previews.records, previewDiagnostics: previews.diagnostics,
                              droppedContent: dropped)
        } catch is CancellationError {
            // Must precede the generic catch. Wrapped, this becomes
            // RenderError.renderFailed("CancellationError()") and the user is
            // shown a failure screen for something they asked to stop.
            throw CancellationError()
        } catch let error as RenderError {
            throw error
        } catch {
            throw RenderError.renderFailed(underlying: "\(error)")
        }
    }

    /// One warning per shape an authored pass left unverified. The slide and
    /// its layout are still accepted; the skip is never silent. Probes and the
    /// final pass share this wording so a repeated finding appears once.
    static func unfittedWarnings(_ report: AuthoredFitReport, on input: IRSlide) -> [String] {
        let label = input.title.flatMap { $0.isEmpty ? nil : $0 } ?? input.id
        return report.skipped.map { skipped in
            let shape = skipped.shapeID.map { "shape \($0)" } ?? "a shape without an id"
            return "\(label): \(shape) was left unfitted because it \(skipped.reason)"
        }
    }

    /// The final authored pass: fit and publish every slide's layout, index-
    /// aligned with `deck.slides`, returning a warning per skipped shape.
    /// `headlines` are the texts that name slides drawn without a title.
    static func finishAuthoredSlides(_ presentation: Presentation, deck: DeckIR, headlines: [PackURI: Shape] = [:],
                                     engine: AuthoredLayoutEngine) throws -> [String] {
        var warnings: [String] = []
        // The build loop emits exactly one slide per IR entry; a caller that
        // hands in a paginated deck and an unpaginated IR (or vice versa) gets
        // a named error rather than an index trap.
        guard presentation.slides.count == deck.slides.count else {
            throw LecternError.renderFailed(message:
                "authored finish: \(presentation.slides.count) slides but \(deck.slides.count) IR entries")
        }
        for (index, slide) in presentation.slides.enumerated() {
            let input = deck.slides[index]
            let report = try AuthoredFurniture.finish(slide, layoutName: "Lectern — \(input.layout) \(index + 1)",
                                                      title: headlines[slide.part.uri], engine: engine)
            warnings += unfittedWarnings(report, on: input)
        }
        return warnings
    }

    /// The text that names a slide drawn without a title placeholder: what its
    /// section, quote, statement, number or closing says. Without one PowerPoint's
    /// outline, its slide navigator and a screen reader call the slide untitled.
    private static func headline(of slide: Slide, for input: IRSlide) -> Shape? {
        func isBlank(_ text: String?) -> Bool { text?.allSatisfy(\.isWhitespace) ?? true }
        let texts = slide.shapes.all.filter { !isBlank($0.textFrame?.text) }
        switch input.kind {
        case .sectionHeader, .closing, .quote, .bigNumber: return texts.first
        case .statement: return isBlank(input.body?.kicker) ? texts.first : texts.dropFirst().first
        default: return nil
        }
    }

    private static func paginate(_ deck: DeckIR, images: [String: Data],
                                 in presentation: Presentation, useSmartArt: Bool,
                                 fitter: AuthoredLayoutEngine) throws -> AuthoredPagination.Result {
        var preparedDeck = deck
        var sourceWarnings: [String] = []
        var sourceIDs: [String: String] = [:]
        // Probe skips, keyed by candidate; only shipped candidates report.
        var probeSkips: [(id: String, message: String)] = []
        var usedIDs = Set(deck.slides.map(\.id))
        preparedDeck.slides = []
        for var input in deck.slides {
            try Task.checkCancellation()
            if input.kind != .table, let source = input.body?.source, !source.isEmpty {
                let probe = try presentation.slides.add()
                var sourceFits = true
                do {
                    _ = try presentation.addSource(source, to: probe)
                    let report = try fitter.fitText(in: probe)
                    probeSkips += unfittedWarnings(report, on: input).map { (input.id, $0) }
                } catch is LayoutError { sourceFits = false }
                catch { try presentation.slides.remove(at: presentation.slides.count - 1); throw error }
                try presentation.slides.remove(at: presentation.slides.count - 1)
                if !sourceFits {
                    let count = presentation.slides.count
                    let parts = Set(presentation.package.parts.keys)
                    func discardProbe() throws {
                        while presentation.slides.count > count { try presentation.slides.remove(at: count) }
                        // Removing a slide deliberately retains shared assets.
                        // A discarded chart/diagram probe owns its newly created
                        // parts, so drop those too without touching existing ones.
                        for uri in Set(presentation.package.parts.keys).subtracting(parts) {
                            presentation.package.removePart(at: uri)
                        }
                    }
                    var discarded: [String] = []
                    do {
                        let probe = try Self.build(input, in: presentation, useSmartArt: useSmartArt,
                            hasSideImage: images[input.id] != nil, dropped: &discarded)
                        try addAuthoredSource(source, input: input, to: probe, in: presentation,
                            hasImage: images[input.id] != nil, fitter: fitter)
                        sourceFits = true
                    } catch is LayoutError { sourceFits = false }
                    catch {
                        try discardProbe()
                        throw error
                    }
                    try discardProbe()
                }
                if !sourceFits {
                    var id = input.id + "-source-notes"
                    while usedIDs.contains(id) { id += "-next" }
                    usedIDs.insert(id); sourceIDs[input.id] = id
                    input.body?.source = "Source notes follow."
                    preparedDeck.slides.append(input)
                    preparedDeck.slides.append(IRSlide(id: id, sectionId: input.sectionId, layout: "bullets", title: "Source notes",
                        body: Body(bullets: [Bullet(text: source)]), notes: input.notes))
                    sourceWarnings.append("\(input.title ?? input.id): extended source notes follow the slide at a readable size.")
                    continue
                }
            }
            preparedDeck.slides.append(input)
        }
        preparedDeck.sections = deck.sections?.map { section in
            var section = section
            section.slideIds = section.slideIds.flatMap { id in [id] + (sourceIDs[id].map { [$0] } ?? []) }
            return section
        }
        var lastFailure = ""
        do {
            // A render's fonts/styles are fixed before entering this synchronous
            // search. Retain only bounded value decisions, never probe slides.
            let probes = AuthoredProbeCache()
            func probe(_ candidate: IRSlide, _ hasImage: Bool, usage: Bool) throws -> Double? {
                let outcome = try probes.evaluate(candidate, hasImage: hasImage, needsUsage: usage) {
                    let label = candidate.title ?? candidate.id
                    guard Self.drawsEverything(candidate, useSmartArt: useSmartArt) else {
                        return .rejected("\(label): more items than its design holds")
                    }
                    let count = presentation.slides.count
                    let parts = Set(presentation.package.parts.keys)
                    func discardProbe() throws {
                        while presentation.slides.count > count { try presentation.slides.remove(at: count) }
                        // Chart and SmartArt parts outlive the slide they were made for.
                        for uri in Set(presentation.package.parts.keys).subtracting(parts) {
                            presentation.package.removePart(at: uri)
                        }
                    }
                    var discarded: [String] = []
                    do {
                        let probe = try Self.build(candidate, in: presentation, useSmartArt: useSmartArt,
                                              hasSideImage: hasImage, dropped: &discarded)
                        // The builder shrinks a long subtitle for as long as it takes.
                        // A deck keeps it readable from the back of the room.
                        let size = presentation.style.type(.subhead).sizePt
                        guard try candidate.kind != .title || subtitleScale(on: probe) * size >= min(size, 17) - 0.01 else {
                            throw LayoutError.cannotFit("The subtitle does not fit at a readable size.")
                        }
                        if let source = candidate.body?.source, !source.isEmpty {
                            try addAuthoredSource(source, input: candidate, to: probe, in: presentation,
                                hasImage: hasImage, fitter: fitter)
                        }
                        // Unsupported vertical/multi-column shapes do not
                        // reject the layout, but they are reported below.
                        let report = try fitter.fitText(in: probe)
                        // Text is measured; a chart squeezed to a strip is not.
                        guard !probe.shapes.all.contains(where: { [.chart, .diagram].contains($0.kind) && $0.frame.height < .points(144) }) else {
                            throw LayoutError.cannotFit("The lines around the title leave no room for the graphic.")
                        }
                        probeSkips += unfittedWarnings(report, on: candidate).map { (candidate.id, $0) }
                        let fraction = try usage ? AuthoredPageUsage.fraction(on: probe, input: candidate, in: presentation) : nil
                        try discardProbe()
                        return .fits(usage: fraction)
                    } catch {
                        try discardProbe()
                        if error is LayoutError { return .rejected("\(label): \(error)") }
                        throw error
                    }
                }
                switch outcome {
                case .fits(let fraction): return fraction ?? 0
                case .rejected(let message): lastFailure = message; return nil
                }
            }
            var result = try AuthoredPagination.prepare(preparedDeck, images: images,
                usage: { try probe($0, $1, usage: true) }, fits: { try probe($0, $1, usage: false) != nil })
            result.warnings += sourceWarnings
            let shipped = Set(result.deck.slides.map(\.id))
            for skip in probeSkips where shipped.contains(skip.id) && !result.warnings.contains(skip.message) {
                result.warnings.append(skip.message)
            }
            return result
        } catch let error as LayoutError {
            throw LayoutError.cannotFit(lastFailure.isEmpty ? "\(error)" : lastFailure)
        }
    }

    private static func addAuthoredSource(_ source: String, input: IRSlide, to slide: Slide,
                                         in presentation: Presentation, hasImage: Bool,
                                         fitter: AuthoredLayoutEngine) throws {
        var reserved: [Rect] = []
        if hasImage, case .sidePanel(let side) = input.kind.imagePlacement {
            reserved.append(presentation.sideImagePanel(side, belowHeaderOf: slide))
        }
        try AuthoredSourcePlacement.add(source, to: slide, in: presentation, fitter: fitter, reserved: reserved)
    }

    // MARK: - Builder capacity

    /// Record content a builder is about to discard.
    ///
    /// Rostrum's diagram builders truncate past a fixed ceiling and publish
    /// those ceilings as `SlideCapacity` precisely so a caller can decide
    /// rather than be surprised — its own doc says "items beyond the cap are
    /// dropped; these constants exist so that is a decision you make". Lectern
    /// read none of them, so a model returning six metrics shipped four and
    /// said nothing.
    ///
    /// Reported rather than worked around, deliberately. Splitting the
    /// overflow onto a second slide is only safe for order-independent
    /// layouts: `processSlide` renumbers its badges from 1 on every call and
    /// `pyramidSlide` computes its taper across the level count, so half a
    /// process or half a pyramid would render something the deck does not
    /// mean. Making the loss visible is honest and cannot itself lie.
    ///
    /// Referencing the constants rather than the literals also means a future
    /// Rostrum retune cannot silently desync Lectern.
    /// An image was generated, paid for, and then failed to land on the slide.
    ///
    /// Both placements used to swallow this with `try?`, so a deck could arrive
    /// with none of its images after several round trips to an image model, and
    /// say nothing at all.
    /// A slide that could not be built as asked and was rendered as something
    /// simpler. Degrading is usually the right call — the alternative is a
    /// deck PowerPoint offers to repair — but doing it without saying so
    /// produces a title-only slide that looks like a clean render.
    private static func noteDegraded(_ slide: IRSlide, to fallback: String,
                                     because reason: String, into dropped: inout [String]) {
        let name = slide.title ?? ""
        let label = name.isEmpty ? "slide \(slide.id)" : "\"\(name)\""
        dropped.append("\(label): rendered as \(fallback) because \(reason)")
    }

    /// Lines a layout has nowhere to put. Quoted, so they can still be used. One
    /// that the model wrote twice and the slide shows once is not missing.
    static func noteNoRoom(on slide: IRSlide, kicker: String? = nil, summary: String? = nil, into dropped: inout [String]) {
        let name = slide.title ?? "", body = slide.body
        let label = name.isEmpty ? "slide \(slide.id)" : "\"\(name)\""
        // What the slide says elsewhere.
        var shown: [String?] = [kicker == nil ? body?.kicker : nil, summary == nil ? body?.lead : nil, body?.source]
        switch slide.kind {
        case .title: shown += [name, body?.subtitle]
        case .quote: shown += [body?.quote ?? name, body?.attribution]
        case .bigNumber: shown += [name, body?.value, body?.label]
        case .closing: shown += [name.isEmpty ? "Thank you" : name, body?.callToAction, body?.contact]
        case .sectionHeader: shown.append(name)
        case .agenda: shown += [name.isEmpty ? "Agenda" : name] + (body?.items ?? [])
        case .twoColumn, .comparison: shown += [name] + [body?.left, body?.right].flatMap { [$0?.heading ?? ""] + ($0?.bullets ?? []) }
        case .diagram: shown += [name] + (body?.diagram?.items ?? [])
        case .quadrant: shown += [name, body?.xAxis, body?.yAxis] + (body?.quadrants ?? []).flatMap { [$0.heading, $0.detail] }
        default: shown += [name] + (PanelPagination.blocks(slide) ?? []).flatMap { [$0.heading, $0.text] }
        }
        for (noun, text) in [("kicker", kicker), ("summary", summary)] {
            guard let text, !shown.contains(text) else { continue }
            dropped.append("\(label): no room for its \(noun), “\(text)”")
            shown.append(text)
        }
    }

    private static func noteLostImage(on slide: IRSlide, into dropped: inout [String]) {
        let name = slide.title ?? ""
        let label = name.isEmpty ? "slide \(slide.id)" : "\"\(name)\""
        dropped.append("\(label): the generated image could not be placed")
    }

    private static func noteOverflow(_ count: Int, cap: Int, noun: String,
                                     on slide: IRSlide, into dropped: inout [String]) {
        guard count > cap else { return }
        let name = slide.title ?? ""
        let label = name.isEmpty ? "slide \(slide.id)" : "\"\(name)\""
        let lost = (PanelPagination.blocks(slide) ?? []).dropFirst(cap).flatMap { [$0.heading ?? "", $0.text] }.filter { !$0.isEmpty }
        dropped.append("\(label): \(count - cap) of \(count) \(noun) did not fit (\(cap) maximum): " + lost.map { "“\($0)”" }.joined(separator: ", "))
    }

    /// How far the title slide's builder shrank the subtitle, 1 for not at all.
    private static func subtitleScale(on slide: Slide) throws -> Double {
        let shapes = try slide.part.dom().firstChild(named: "p:cSld")?.firstChild(named: "p:spTree")?.children(named: "p:sp") ?? []
        let subtitle = shapes.first {
            $0.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:nvPr")?.firstChild(named: "p:ph")?[attribute: "type"] == "subTitle"
        }
        let scale = subtitle?.firstChild(named: "p:txBody")?.firstChild(named: "a:bodyPr")?
            .firstChild(named: "a:normAutofit")?[attribute: "fontScale"].flatMap(Double.init)
        return (scale ?? 100_000) / 100_000
    }

    /// Whether the slide's drawing has a place for every item on it. The
    /// builders leave out the ones past their capacity.
    private static func drawsEverything(_ slide: IRSlide, useSmartArt: Bool) -> Bool {
        let body = slide.body
        switch slide.kind {
        case .metrics: return (body?.stats?.count ?? 0) <= SlideCapacity.metrics
        case .timeline: return (body?.milestones?.count ?? 0) <= SlideCapacity.timeline
        case .quadrant: return [0, SlideCapacity.quadrant].contains(body?.quadrants?.count ?? 0)
        case .bands:
            let declared = body?.items ?? []
            return (declared.isEmpty ? flatten(body?.bullets ?? []) : declared).count
                <= (useSmartArt ? SlideCapacity.smartArt : SlideCapacity.bands)
        case .diagram:
            let count = body?.diagram?.items.count ?? 0
            if body?.diagram?.kind.lowercased() == "pyramid" { return count <= SlideCapacity.pyramid }
            return count <= (useSmartArt ? SlideCapacity.smartArt : SlideCapacity.process)
        default: return true
        }
    }

    // MARK: - IR layout → Rostrum builder

    private static func build(_ slide: IRSlide, in deck: Presentation, useSmartArt: Bool,
                       hasSideImage: Bool, dropped: inout [String]) throws -> Slide {
        let title = slide.title ?? ""
        let body = slide.body
        // The model may write these for any slide, and is asked to for most.
        let kicker = body?.kicker.flatMap(Self.written), lead = body?.lead.flatMap(Self.written)
        func bulletSlide() throws -> Slide {
            try deck.bulletSlide(title, flatten(body?.bullets ?? []), kicker: kicker, lead: lead)
        }
        /// The builders' word for lines that leave no room below them.
        func fitting(_ draw: () throws -> Slide) throws -> Slide {
            do { return try draw() } catch RostrumError.packageInvalid(let reason) { throw LayoutError.cannotFit(reason) }
        }
        switch slide.kind {
        case .title:
            let subtitle = body?.subtitle.flatMap(Self.written)
            if subtitle != nil { Self.noteNoRoom(on: slide, summary: lead, into: &dropped) }
            return try deck.titleSlide(title, subtitle: subtitle ?? lead, kicker: kicker)
        case .sectionHeader:
            if kicker != nil { Self.noteNoRoom(on: slide, summary: lead, into: &dropped) }
            return try deck.sectionSlide(title, subtitle: kicker ?? lead)
        case .agenda:
            return try deck.bulletSlide(title.isEmpty ? "Agenda" : title, body?.items ?? [],
                                        kicker: kicker, lead: lead, reservingSideImage: hasSideImage)
        case .bullets:
            return try deck.bulletSlide(title, flatten(body?.bullets ?? []), kicker: kicker, lead: lead,
                                        reservingSideImage: hasSideImage)
        case .imageLeft, .imageRight:
            // Bullets that have asked for a picture beside them. Without one
            // the slide simply takes the full width, so a deck generated with
            // no image key still reads correctly.
            let side: SideImage = slide.kind == .imageLeft ? .left : .right
            return try deck.bulletSlide(title, flatten(body?.bullets ?? []), kicker: kicker, lead: lead,
                                        reservingSideImage: hasSideImage, imageSide: side)
        case .twoColumn, .comparison:
            let left = body?.left ?? Column(heading: "", bullets: [])
            let right = body?.right ?? Column(heading: "", bullets: [])
            return try fitting {
                try deck.comparisonSlide(title, leftHeader: left.heading, left: left.bullets,
                                         rightHeader: right.heading, right: right.bullets, kicker: kicker, lead: lead)
            }
        case .quote:
            Self.noteNoRoom(on: slide, kicker: kicker, summary: lead, into: &dropped)
            return try deck.quoteSlide(body?.quote ?? title, attribution: body?.attribution)
        case .bigNumber:
            Self.noteNoRoom(on: slide, kicker: title.isEmpty ? nil : kicker, summary: lead, into: &dropped)
            return try deck.calloutSlide(stat: body?.value ?? "", caption: body?.label ?? "",
                                         kicker: title.isEmpty ? kicker : title)
        case .closing:
            Self.noteNoRoom(on: slide, kicker: kicker, summary: lead, into: &dropped)
            return try deck.closingSlide(title.isEmpty ? "Thank you" : title,
                                         callToAction: body?.callToAction, contact: body?.contact)
        case .chart:
            // Only build a chart when the data is well-formed (matching series
            // lengths) — otherwise fall back to bullets rather than crash.
            if let c = body?.chart, !c.categories.isEmpty, !c.series.isEmpty, c.series.count <= 255,
               c.series.allSatisfy({ $0.values.count == c.categories.count }) {
                let kind: ChartKind = {
                    switch c.kind.lowercased() {
                    case "line": return .line
                    case "area": return .area
                    case "pie": return .pie
                    case "doughnut": return .doughnut
                    case "radar": return .radar
                    case "stackedbar": return .barStacked
                    case "percentstackedbar": return .barPercentStacked
                    default: return .barClustered
                    }
                }()
                let data = ChartData(categories: c.categories,
                                     series: c.series.map { ChartData.Series(name: $0.name, values: $0.values) })
                // Make the chart carry its own values (positions kept valid per
                // kind so PowerPoint never repairs): bars/lines show values, pies
                // show a percentage with a legend.
                var options: ChartOptions
                switch kind {
                case .pie, .doughnut:
                    // Slices are categories, not series: the legend names
                    // them, so it is always warranted.
                    options = ChartOptions(legend: .right, dataLabels: DataLabelOptions(showPercent: true))
                case .radar, .radarFilled, .area:
                    // Labels on a filled or looped plot obscure the shape that
                    // is the whole reason for choosing it, so these keep their
                    // axis and gridlines and drop the labels instead.
                    options = ChartOptions(legend: .bottom)
                case .barStacked, .barPercentStacked:
                    // A stacked segment can only label inside itself; "outEnd"
                    // is what makes PowerPoint offer to repair the chart.
                    options = ChartOptions(legend: .bottom,
                                           dataLabels: DataLabelOptions(showValue: true, position: "ctr"),
                                           valueAxis: Self.labelledAxis)
                case .line:
                    // Left to Rostrum, which already gives a multi-series line
                    // chart a legend of its own accord (ChartXML) and none to a
                    // single-series one. Passing a position here would override
                    // that choice rather than fill a gap.
                    options = ChartOptions(dataLabels: DataLabelOptions(showValue: true, position: "t"),
                                           valueAxis: Self.labelledAxis)
                default:
                    // Bars get no legend from either side, so several series
                    // arrived as indistinguishable groups of columns. One
                    // series still gets none: the title already says what the
                    // bars are, and a legend repeating it only costs plot area.
                    options = ChartOptions(legend: c.series.count > 1 ? .bottom : nil,
                                           dataLabels: DataLabelOptions(showValue: true, position: "outEnd"),
                                           valueAxis: Self.labelledAxis)
                }
                options.text = ChartTextStyle(font: deck.style.bodyFont, color: deck.style.ink, sizePt: 16)
                return Self.describing(.chart, as: GraphicDescription.chart(kind, c),
                                       on: try deck.chartSlide(title, kind, data, kicker: kicker, lead: lead, options: options))
            }
            // Falling back is right — a series whose length disagrees with the
            // categories makes a chart PowerPoint has to repair. Doing it in
            // silence is not: a chart slide carries no bullets, so this lands
            // as a title and nothing else, looking like a clean render.
            let reason = (body?.chart?.series.count ?? 0) > 255
                ? "the chart exceeded the 255-series limit"
                : "the chart data was malformed (every series must have one value per category)"
            Self.noteDegraded(slide, to: "bullets", because: reason, into: &dropped)
            return try bulletSlide()
        case .metrics:
            if let stats = body?.stats, !stats.isEmpty {
                Self.noteOverflow(stats.count, cap: SlideCapacity.metrics,
                                  noun: "metrics", on: slide, into: &dropped)
                return try deck.metricsSlide(title, metrics: stats.map { (value: $0.value, label: $0.label) },
                                             kicker: kicker, lead: lead)
            }
            Self.noteDegraded(slide, to: "bullets", because: "it carried no stats", into: &dropped)
            return try bulletSlide()
        case .bands:
            // `??` fires on nil, not on empty, and the validator accepts a
            // bands slide whose `items` is `[]` so long as `bullets` isn't —
            // which is what a model emits when it fills one field and leaves
            // the other as an empty array. Coalescing on nil alone dropped the
            // bullets and shipped a title-only slide.
            let declared = body?.items ?? []
            let items = declared.isEmpty ? flatten(body?.bullets ?? []) : declared
            guard !items.isEmpty else { return try bulletSlide() }
            Self.noteOverflow(items.count,
                              cap: useSmartArt ? SlideCapacity.smartArt : SlideCapacity.bands,
                              noun: "bands", on: slide, into: &dropped)
            // Native Basic Block List SmartArt when opted in; styled shapes otherwise.
            return useSmartArt
                ? try Self.smartArt(.blockList, title, items, kicker: kicker, lead: lead, in: deck)
                : try deck.bandsSlide(title, bands: items, kicker: kicker, lead: lead)
        case .diagram:
            if let d = body?.diagram, !d.items.isEmpty {
                switch d.kind.lowercased() {
                // pyramid is always drawn (native pyra isn't PowerPoint-faithful).
                case "pyramid":
                    // Always drawn, never SmartArt, so its cap is unconditional.
                    Self.noteOverflow(d.items.count, cap: SlideCapacity.pyramid,
                                      noun: "pyramid levels", on: slide, into: &dropped)
                    return try deck.pyramidSlide(title, levels: d.items, kicker: kicker, lead: lead)
                case "cycle":
                    Self.noteOverflow(d.items.count,
                                      cap: useSmartArt ? SlideCapacity.smartArt : SlideCapacity.process,
                                      noun: "cycle steps", on: slide, into: &dropped)
                    return useSmartArt
                        ? try Self.smartArt(.cycle, title, d.items, kicker: kicker, lead: lead, in: deck)
                        : try fitting { try deck.processSlide(title, steps: d.items, kicker: kicker, lead: lead) }
                default:
                    Self.noteOverflow(d.items.count,
                                      cap: useSmartArt ? SlideCapacity.smartArt : SlideCapacity.process,
                                      noun: "process steps", on: slide, into: &dropped)
                    return useSmartArt
                        ? try Self.smartArt(.process, title, d.items, kicker: kicker, lead: lead, in: deck)
                        : try fitting { try deck.processSlide(title, steps: d.items, kicker: kicker, lead: lead) }
                }
            }
            return try bulletSlide()
        case .cards, .threeColumn, .numberedSteps:
            return try PanelRendering.build(slide, in: deck)
        case .timeline:
            if let milestones = body?.milestones, !milestones.isEmpty {
                Self.noteOverflow(milestones.count, cap: SlideCapacity.timeline,
                                  noun: "milestones", on: slide, into: &dropped)
                return try deck.timelineSlide(
                    title, milestones: milestones.map { (label: $0.label, detail: $0.detail) },
                    kicker: kicker, lead: lead)
            }
            return try bulletSlide()
        case .quadrant:
            if let quadrants = body?.quadrants, quadrants.count == SlideCapacity.quadrant {
                return try deck.quadrantSlide(
                    title, quadrants: quadrants.map { (heading: $0.heading, detail: $0.detail) },
                    xAxis: body?.xAxis, yAxis: body?.yAxis, kicker: kicker, lead: lead)
            }
            return try bulletSlide()
        case .statement:
            return try deck.statementSlide(body?.claim ?? title,
                                           detail: lead ?? body?.subtitle,
                                           kicker: kicker)
        case .callout:
            return try deck.calloutBandSlide(title, band: body?.band ?? "",
                                             bullets: flatten(body?.bullets ?? []),
                                             kicker: kicker, lead: lead)
        case .table:
            if let table = body?.table, !table.headers.isEmpty, !table.rows.isEmpty {
                return try deck.tableSlide(title, rows: table.grid)
            }
            return try bulletSlide()
        case .unknown:
            // Validation downgrades unknown → bullets, so this is unreachable for
            // a validated deck; render an empty bulleted slide defensively.
            return try deck.bulletSlide(title, [])
        }
    }

    private static func smartArt(_ layout: SmartArt.Layout, _ title: String, _ items: [String],
                                 kicker: String?, lead: String?, in deck: Presentation) throws -> Slide {
        describing(.diagram, as: GraphicDescription.smartArt(layout, items),
                   on: try deck.smartArtSlide(title, kind: layout, items: items, kicker: kicker, lead: lead))
    }

    /// Nil for text a model left blank, which would still take up a line.
    static func written(_ text: String) -> String? {
        text.allSatisfy(\.isWhitespace) ? nil : text
    }

    private static func describing(_ kind: ShapeKind, as text: String, on slide: Slide) -> Slide {
        slide.shapes.all.first { $0.kind == kind }?.altText = text
        return slide
    }

    /// Flatten a bullet tree to strings, sub-bullets prefixed with an en dash.
    private static func flatten(_ bullets: [Bullet]) -> [String] {
        bullets.flatMap { [$0.text] + ($0.subBullets ?? []).map { "– \($0)" } }
    }

    /// Right-hand image panel: ~40% width, vertically centered, with a margin —
    /// mirrors the reference hero cards and clears left-aligned title/bullets.
    /// Where a side image goes — asked of Rostrum rather than computed here.
    ///
    /// This used to be slide fractions (x at 55.5% of the width), which is how
    /// the panel came to sit on top of `sectionSlide`'s subtitle: the builder
    /// reserved six columns of the twelve-column grid and this reserved from a
    /// fraction that did not line up with any column boundary. Both sides now
    /// read the same grid, so they cannot disagree.
    private static func imageFrame(in presentation: Presentation) -> Rect {
        presentation.sideImagePanel()
    }

    /// Darken (dark theme) or lighten (light theme) an image ~70% so the slide's
    /// ink stays legible over a full-bleed background. 55% left busy artwork
    /// fighting the stat caption on bigNumber slides; 70% keeps the image as
    /// texture while every text role clears it. No-op without CoreGraphics.
    /// Whether *this slide's own* background is dark — which is what decides
    /// which way its scrim has to go.
    ///
    /// `style.isDark` describes the **deck** background (`bg.relativeLuminance
    /// < 0.5`, DeckStyle), and that is the right signal for `title`,
    /// `bigNumber` and `quote`: all three paint `.solid(s.background)`. It is
    /// the wrong signal for `closing`, which paints `.solid(s.accent(1))` and
    /// then picks its ink with `textColor(on: accent(1))`.
    ///
    /// On a light deck with a dark brand accent — the ordinary case — the
    /// closing slide gets light text, while `isDark == false` scrims the image
    /// white at 70%. Light text on a white wash is invisible, and it is the
    /// last slide anyone sees.
    static func paintsADarkBackground(_ kind: SlideLayoutKind, _ style: DeckStyle) -> Bool {
        switch kind {
        case .closing: style.accent(1).relativeLuminance < 0.5
        default: style.isDark
        }
    }

    /// The source has already been through a lossy encode and is about to be
    /// dimmed and printed behind text, so the quality that matters is "no
    /// visible blocking", not archival.
    private static let scrimJPEGQuality = 0.82

    /// The least dimming this *particular* image needs.
    ///
    /// A flat 70% wash was insurance against the worst imaginable photograph,
    /// and every photograph paid for it: a calm, well-exposed background lost
    /// 70% of its life for contrast it already had. That is why backgrounds
    /// read as washed out. So measure the image instead and apply the smallest
    /// scrim that still clears WCAG AA for the text landing on it — a good
    /// image keeps most of itself, and only a blown-out one pays full price.
    ///
    /// Monotonic in alpha (more scrim always moves the field further from the
    /// text), so each sample is solved by bisection.
    static func scrimAlpha(luminances: [Double], scrimIsBlack: Bool, textLuminance: Double) -> Double {
        guard !luminances.isEmpty else { return scrimCeiling }
        let target = 4.5
        func ratio(_ background: Double) -> Double {
            let hi = Swift.max(background, textLuminance), lo = Swift.min(background, textLuminance)
            return (hi + 0.05) / (lo + 0.05)
        }
        // Compositing happens in sRGB, but the sample is already a luminance;
        // scrim luminance is 0 (black) or 1 (white), and mixing toward either
        // is monotonic in the same direction, so mixing luminances preserves
        // the ordering bisection relies on.
        let scrim = scrimIsBlack ? 0.0 : 1.0
        func needed(for sample: Double) -> Double {
            if ratio(sample) >= target { return 0 }
            var lo = 0.0, hi = 1.0
            for _ in 0..<14 {
                let mid = (lo + hi) / 2
                if ratio(sample * (1 - mid) + scrim * mid) >= target { hi = mid } else { lo = mid }
            }
            return hi
        }
        // The 99th percentile, not the maximum: one specular highlight should
        // not darken the whole frame, but a genuinely bright region should. At
        // this grid size 1% is about six cells — the size of a highlight — so
        // a blown-out spot is still discounted while a merely bright frame is
        // served properly. A looser percentile shortchanges calm images, which
        // are exactly the ones the art direction now asks for.
        let sorted = luminances.map(needed).sorted()
        let index = Swift.min(sorted.count - 1, Int(Double(sorted.count - 1) * 0.99))
        return Swift.min(scrimCeiling, Swift.max(scrimFloor, sorted[index]))
    }

    /// Some separation is always wanted, even over a perfect image — a photo
    /// running at full strength behind a headline looks like an accident.
    private static let scrimFloor = 0.28
    /// Past this the image is gone anyway, and we would rather show a hostile
    /// one faintly than pretend it is a flat colour.
    private static let scrimCeiling = 0.78

    /// Downsamples to a coarse grid and returns each cell's WCAG relative
    /// luminance. Averaging into cells is deliberate: text sits over an *area*,
    /// so what matters is how bright a region reads, not any one pixel.
    ///
    /// Declared inside the `canImport` guard, not just implemented inside one:
    /// `CGImage` in the signature is compiled on every platform regardless of
    /// what the body is conditioned on, which is why a `#if` around the body
    /// alone still failed to build on Linux. The sole caller is in `scrimmed`,
    /// already within this same guard.
    #if canImport(CoreGraphics)
    private static func sampledLuminances(of img: CGImage) -> [Double] {
        let w = 32, h = 18
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let drew = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drew else { return [] }
        func linear(_ c: UInt8) -> Double {
            let s = Double(c) / 255
            return s <= 0.03928 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        return (0..<(w * h)).map { i in
            0.2126 * linear(pixels[i * 4]) + 0.7152 * linear(pixels[i * 4 + 1])
                + 0.0722 * linear(pixels[i * 4 + 2])
        }
    }
    #endif

    static func scrimmed(_ data: Data, dark: Bool, textLuminance: Double) -> Data {
        #if canImport(CoreGraphics)
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil),
              img.width > 0, img.height > 0,
              let ctx = CGContext(data: nil, width: img.width, height: img.height,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return data }
        let rect = CGRect(x: 0, y: 0, width: img.width, height: img.height)
        ctx.draw(img, in: rect)
        let alpha = scrimAlpha(luminances: sampledLuminances(of: img),
                               scrimIsBlack: dark,
                               textLuminance: textLuminance)
        ctx.setFillColor(dark ? CGColor(red: 0, green: 0, blue: 0, alpha: alpha)
                              : CGColor(red: 1, green: 1, blue: 1, alpha: alpha))
        ctx.fill(rect)
        guard let out = ctx.makeImage() else { return data }
        let buffer = NSMutableData()
        // JPEG, not PNG. A scrimmed backdrop is an opaque photograph — the
        // scrim fill covers the frame, so there is no alpha to preserve — and
        // encoding one losslessly is what turned a 2.7 MB source into a 5.3 MB
        // part. A 13-image deck came out at 49 MB.
        guard let dest = CGImageDestinationCreateWithData(buffer as CFMutableData,
                                                          UTType.jpeg.identifier as CFString, 1, nil) else { return data }
        CGImageDestinationAddImage(dest, out, [kCGImageDestinationLossyCompressionQuality: scrimJPEGQuality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return data }
        // Readability is required even when the corrected image is larger.
        return buffer as Data
        #else
        return data
        #endif
    }

    // MARK: - Sections

    private func applySections(_ deck: DeckIR, to presentation: Presentation) {
        guard let sections = deck.sections, !sections.isEmpty else { return }
        // `uniquingKeysWith` rather than `uniqueKeysWithValues`: the latter
        // traps on a duplicate id, and a trap here would abort the app over a
        // model that repeated one.
        let indexOfSlideId = Dictionary(
            deck.slides.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })

        var boundaries: [(name: String, startSlide: Int)] = []
        for section in sections {
            guard let first = section.slideIds.compactMap({ indexOfSlideId[$0] }).min() else { continue }
            boundaries.append((section.title ?? "Section", first))
        }
        boundaries.sort { $0.startSlide < $1.startSlide }

        // Rostrum's Sections.set now THROWS on every malformed boundary list
        // (it used to trap on some of them), so `try?` below catches anything
        // that slips through. The repairs stay regardless: two sections whose
        // slide sets share a first slide — a model listing one slide under two
        // headings — should still produce sections, not a silently sectionless
        // deck. Keep the first of each run.
        var distinct: [(name: String, startSlide: Int)] = []
        for boundary in boundaries where distinct.last?.startSlide != boundary.startSlide {
            distinct.append(boundary)
        }
        guard let first = distinct.first else { return }

        // Same reasoning for the first section: a model that leaves the title
        // slide out of every section is ordinary output, not an error, so
        // cover the gap rather than losing every section it asked for.
        if first.startSlide != 0 {
            let opening = deck.slides.first?.title
            distinct.insert((name: opening?.isEmpty == false ? opening! : "Opening", startSlide: 0),
                            at: 0)
        }

        try? presentation.setSections(distinct)
    }

    // MARK: - Output path

    /// Save under the deck's title, numbered when a deck already has that name.
    private static func save(_ presentation: Presentation, title: String, in directory: URL) throws -> URL {
        let deck = try DeckStorage.prepareDeck(named: DeckLibrary.fileName(forTitle: title), in: directory) {
            try presentation.save(to: $0)
        }
        defer { deck.discard() }
        // Compressing a large deck takes a while, and a stopped one must not
        // turn up in the library.
        try Task.checkCancellation()
        return try deck.commit()
    }
}

public extension DeckResult {
    static func savedCopy(of result: DeckResult, at url: URL) -> DeckResult {
        DeckResult(recoveryURL: result.recoveryURL, url: url, slideCount: result.slideCount,
            warnings: result.warnings, schemaIssues: result.schemaIssues, unmeasuredFonts: result.unmeasuredFonts, previewWarnings: result.previewWarnings,
            previewRecords: result.previewRecords, previewDiagnostics: result.previewDiagnostics, droppedContent: result.droppedContent,
            usage: result.usage, imageRequests: result.imageRequests, costNote: result.costNote)
    }
}
