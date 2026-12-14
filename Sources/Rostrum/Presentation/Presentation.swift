import Foundation

/// The three shapes a PresentationML document comes in.
///
/// They differ in exactly one byte range — the content type of the main part,
/// `/ppt/presentation.xml` — and in nothing else. PowerPoint reads that, not
/// the file extension, to decide whether double-clicking the file opens it or
/// spawns a new deck from it.
public enum DocumentKind: Hashable, Sendable {
    /// `.pptx` — an ordinary deck.
    case presentation
    /// `.potx` — a template. Opening one in PowerPoint creates a new untitled
    /// presentation from it rather than editing it in place.
    case template
    /// `.ppsx` — a slide show, which opens straight into presenting.
    case slideShow

    /// The content type this kind writes on `/ppt/presentation.xml`.
    public var mainContentType: String {
        switch self {
        case .presentation: ContentType.presentationMain
        case .template: ContentType.presentationTemplateMain
        case .slideShow: ContentType.slideShowMain
        }
    }

    /// The kind a main-part content type denotes, or nil if it denotes no
    /// PresentationML document at all — which is how `Presentation(data:)`
    /// tells a deck from a package that merely happens to be a zip.
    public init?(mainContentType: String) {
        switch mainContentType {
        case ContentType.presentationMain: self = .presentation
        case ContentType.presentationTemplateMain: self = .template
        case ContentType.slideShowMain: self = .slideShow
        default: return nil
        }
    }
}

/// A PresentationML document — Rostrum's counterpart to python-pptx's
/// `Presentation`.
public final class Presentation {
    /// The underlying OPC package. Public on purpose: power users get the
    /// escape hatch python-pptx only half-exposes.
    public let package: OPCPackage

    let presentationPart: Part

    /// The `Design` most recently applied via `applyDesign` this session, if any.
    /// In-memory ONLY — never serialized — so `style` can read the type/spacing/
    /// radius tokens that `applyDesign` doesn't persist into the theme DOM.
    public internal(set) var appliedDesign: Design?

    /// Fonts registered for text measurement — the slide builders and the SVG
    /// renderer consult these to measure instead of estimate. Explicit
    /// registration only (see `FontLibrary`); an empty library reproduces the
    /// pre-metrics behavior byte-for-byte.
    public let fonts = FontLibrary()

    /// The slide collection: iterate, index, `add()`, `remove(at:)`,
    /// `move(from:to:)`, `duplicate(at:)`.
    public var slides: Slides {
        Slides(package: package, presentationPart: presentationPart)
    }

    /// A new presentation from Rostrum's built-in minimal template
    /// (one blank 16:9 slide).
    public init() throws {
        package = try MinimalTemplate.makePackage()
        presentationPart = try package.mainDocumentPart()
    }

    /// Open a presentation from `.pptx` bytes — or a `.potx` template or
    /// `.ppsx` show, which open as themselves. Their masters, layouts, theme
    /// and fonts are usable exactly as a presentation's are; what differs is
    /// only what the document *is*, and saving preserves it.
    ///
    /// To build an ordinary deck from a template, say so — one line, and the
    /// conversion is yours rather than the library's:
    ///
    ///     let deck = try Presentation(data: templateBytes)
    ///     deck.documentKind = .presentation
    ///
    /// Earlier versions performed that conversion silently on open, which meant
    /// a template could not survive a round trip: opening and saving it with no
    /// edits returned a presentation. See `documentKind`.
    ///
    /// - Parameters:
    ///   - validation: `.strict` (the default) verifies every entry's stream,
    ///     size, and CRC-32 up front in a 64 KiB sliding window without
    ///     materializing uncompressed buffers for untouched DEFLATE parts;
    ///     `.onAccess` skips `Inflate` and `CRC32` altogether on untouched
    ///     parts, validating them when first read so untouched entries pass
    ///     through open → edit → save without touching the codec.
    ///   - limits: ceilings applied to the archive before anything is
    ///     decompressed — see `ZipReader.Limits`. Defaults to `.default`
    ///     (4 GiB of declared uncompressed bytes), far past any real deck while
    ///     keeping untrusted input bounded out of the box; pass `.unlimited`
    ///     for files you already trust.
    public init(
        data: Data,
        validation: OPCArchive.Validation = .strict,
        limits: ZipReader.Limits = .default
    ) throws {
        package = try OPCPackage.read(data: data, validation: validation, limits: limits)
        let main = try package.mainDocumentPart()
        guard DocumentKind(mainContentType: main.contentType) != nil else {
            throw RostrumError.notAPresentation(
                "main document part is \(main.contentType)")
        }
        presentationPart = main
    }

    public convenience init(
        contentsOf url: URL,
        validation: OPCArchive.Validation = .strict,
        limits: ZipReader.Limits = .default
    ) throws {
        try self.init(
            data: Data(contentsOf: url, options: .mappedIfSafe),
            validation: validation,
            limits: limits
        )
    }

    /// Warnings recorded while opening the file: carried zip entries
    /// (directory placeholders, orphan `.rels` streams) that could not be
    /// decoded and will not survive a resave. Empty for files that read
    /// cleanly — check this when a byte-perfect round trip matters.
    public var readWarnings: [String] { package.readWarnings }

    // MARK: - Document kind

    /// What this document *is* — presentation, template or slide show.
    ///
    /// PowerPoint decides this from the main part's content type, not from the
    /// file extension, and it is the whole difference between the three
    /// formats: a `.potx` is a `.pptx` whose `/ppt/presentation.xml` is typed
    /// as a template. Everything else — masters, layouts, slides, theme — is
    /// identical, which is why a template is fully usable through this API
    /// without converting it.
    ///
    /// Reading is free. Writing retypes the main part and its content-type
    /// override, and writing the value it already has does nothing at all —
    /// which is what lets an untouched package re-emit its original
    /// `[Content_Types].xml` bytes rather than a rebuilt, reordered one.
    ///
    ///     let deck = try Presentation(data: templateBytes)   // .template
    ///     deck.documentKind = .presentation                  // now a .pptx
    ///
    /// Save the result under the matching extension. A file named `.pptx` whose
    /// main part still says `template` opens in PowerPoint as a template —
    /// it spawns a new untitled deck instead of the file you double-clicked.
    public var documentKind: DocumentKind {
        get { DocumentKind(mainContentType: presentationPart.contentType) ?? .presentation }
        set {
            let contentType = newValue.mainContentType
            // No-op when unchanged: touching the map at all would cost the
            // package its pristine content-types bytes.
            guard presentationPart.contentType != contentType else { return }
            presentationPart.contentType = contentType
            package.contentTypes.setOverride(
                partName: presentationPart.uri, contentType: contentType)
        }
    }

    // MARK: - Properties

    /// Number of slides, from `p:sldIdLst`.
    public var slideCount: Int {
        slides.count
    }

    /// Slide dimensions from `p:sldSz`.
    public var slideSize: (width: EMU, height: EMU) {
        get {
            guard let dom = try? presentationPart.dom(),
                  let sldSz = dom.firstChild(named: "p:sldSz"),
                  let cx = sldSz[attribute: "cx"].flatMap({ Int($0) }),
                  let cy = sldSz[attribute: "cy"].flatMap({ Int($0) }) else {
                return (MinimalTemplate.defaultSlideWidth, MinimalTemplate.defaultSlideHeight)
            }
            return (EMU(cx), EMU(cy))
        }
        set {
            guard let dom = try? presentationPart.dom() else { return }
            let sldSz: XML.Element
            if let existing = dom.firstChild(named: "p:sldSz") {
                sldSz = existing
            } else {
                // p:sldSz is optional in a valid file; create it at its
                // schema-mandated position (immediately before p:notesSz).
                sldSz = XML.Element("p:sldSz")
                if let notesIndex = dom.children.firstIndex(where: {
                    if case .element(let e) = $0 { return e.name == "p:notesSz" }
                    return false
                }) {
                    dom.children.insert(.element(sldSz), at: notesIndex)
                } else {
                    dom.appendElement(sldSz)
                }
            }
            sldSz[attribute: "cx"] = String(newValue.width.rawValue)
            sldSz[attribute: "cy"] = String(newValue.height.rawValue)
            presentationPart.markDirty()
        }
    }

    // MARK: - Saving

    private static let nonTextBodyContainers: Set<String> = [
        "p:nvSpPr", "p:nvPicPr", "p:nvCxnSpPr", "p:nvGraphicFramePr", "p:nvGrpSpPr",
        "p:spPr", "p:grpSpPr", "p:blipFill", "p:style", "p:xfrm", "p:bg",
        "p:clrMapOvr", "p:transition", "p:timing", "p:sldIdLst", "p:sldMasterIdLst",
        "p:sldLayoutIdLst", "p:sldSz", "p:notesSz", "p:defaultTextStyle", "p:txStyles",
        "a:tcPr", "a:tblPr", "a:tblGrid", "a:spPr", "a:xfrm", "a:ln",
        "a:solidFill", "a:gradFill", "a:blipFill", "a:effectLst",
        "a:clrScheme", "a:fontScheme", "a:fmtScheme",
        "dsp:nvSpPr", "dsp:spPr", "dsp:style",
        "c:spPr", "c:cat", "c:val", "c:xVal", "c:yVal", "c:bubbleSize",
        "c:numCache", "c:strCache",
    ]

    /// Restore the required `a:bodyPr` + empty `a:p` on any mutated XML part
    /// whose text body had all paragraphs cleared via `TextFrame.clear()`.
    private func repairDirtyEmptyTextBodies() {
        for part in package.parts.values where part.isDirty {
            let mediaType = part.contentType.prefix(while: { $0 != ";" })
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            guard mediaType.contains("/"), !mediaType.hasPrefix("image/"),
                  mediaType == "application/xml" || mediaType == "text/xml" || mediaType.hasSuffix("+xml"),
                  let root = try? part.dom() else { continue }
            var stack: [XML.Element] = [root]
            while let element = stack.popLast() {
                if element.name == "p:txBody" || element.name == "a:txBody" || element.name == "dsp:txBody" {
                    TextFrame(txBody: element, part: part).ensureNonEmpty()
                    continue
                }
                for node in element.children {
                    if case .element(let child) = node,
                       !Self.nonTextBodyContainers.contains(child.name) {
                        stack.append(child)
                    }
                }
            }
        }
    }

    /// The complete .pptx file bytes. Untouched parts re-emit their original
    /// bytes; only mutated parts are re-serialized.
    public func serializedData() throws -> Data {
        repairDirtyEmptyTextBodies()
        return try package.serialize()
    }

    /// Write the file, atomically.
    ///
    /// `Data.write(to:)` on its own truncates the destination and then streams
    /// into it, so an interruption — a crash, a full disk, an iOS suspension —
    /// leaves a half-written `.pptx` that PowerPoint refuses to open. When the
    /// path already held a deck, that deck is gone too: the truncation happens
    /// before the first byte of the new one arrives.
    ///
    /// Atomically means a temporary file in the same directory, renamed over
    /// the destination once it is complete, so a reader sees either the old
    /// file or the new one and never something in between.
    public func save(to url: URL) throws {
        repairDirtyEmptyTextBodies()
        try package.writeAtomically(to: url)
    }

    // MARK: - Package hygiene

    /// Package parts unreachable from the root relationship graph, sorted by URI.
    public var orphanPartURIs: [PackURI] {
        package.orphanPartURIs
    }

    /// Opt-in removal of parts unreachable from the root relationship graph,
    /// plus carried orphan `.rels` streams and untyped entries.
    @discardableResult
    public func prune() -> [PackURI] {
        package.prune()
    }
}
