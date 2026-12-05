import Foundation

/// A format-valid import cannot retain the source's inherited notes appearance
/// under the destination's single notes master. The destination is unchanged.
public enum NotesImportError: Error, Equatable, CustomStringConvertible {
    case incompatibleAppearance(String)

    public var description: String {
        switch self {
        case .incompatibleAppearance(let reason): return "unsupported notes appearance reconciliation: \(reason)"
        }
    }
}

/// Speaker notes. Notes live in a `notesSlide` part per slide, all bound to a
/// single `notesMaster`; Rostrum creates both lazily on first use.
extension Slide {
    /// True if this slide already has an internal notes part.
    public var hasNotes: Bool {
        part.rels.first(ofType: RelType.notesSlide, includeExternal: false) != nil
    }

    /// The slide's speaker-notes text ("" when none).
    public var notesText: String {
        guard hasNotes, let frame = try? notesTextFrame() else { return "" }
        return frame.text
    }

    /// Convenience: replace the speaker notes with plain text.
    public func setNotes(_ text: String) throws {
        try notesTextFrame().text = text
    }

    /// The speaker notes as separate paragraphs (empty when none).
    public var notesParagraphs: [String] {
        guard hasNotes, let frame = try? notesTextFrame() else { return [] }
        return frame.paragraphs.map(\.plainText)
    }

    /// Replace the speaker notes with one paragraph per string. An empty array
    /// leaves a single empty paragraph (a text body needs >= 1 a:p).
    public func setNotes(_ paragraphs: [String]) throws {
        let frame = try notesTextFrame()
        frame.clear()
        if paragraphs.isEmpty {
            frame.addParagraph()
        } else {
            for text in paragraphs { frame.addParagraph().addRun(text) }
        }
    }

    /// Append a paragraph to the speaker notes (creating them if needed).
    public func appendNote(_ text: String) throws {
        try notesTextFrame().addParagraph().addRun(text)
    }

    /// The notes body text frame, creating the notes slide (and the deck's
    /// notes master, first time) on demand.
    public func notesTextFrame() throws -> TextFrame {
        let notesPart = try existingNotesPart() ?? createNotesPart()
        guard let body = Self.bodyPlaceholderTxBody(in: try notesPart.dom()) else {
            throw RostrumError.packageInvalid("notes slide \(notesPart.uri) has no body placeholder")
        }
        return TextFrame(txBody: body, part: notesPart)
    }

    private func existingNotesPart() throws -> Part? {
        guard let rel = part.rels.first(ofType: RelType.notesSlide, includeExternal: true) else { return nil }
        guard !rel.isExternal else {
            throw RostrumError.packageInvalid("notes slide must be internal")
        }
        return try package.part(at: PackURI.resolve(target: rel.target, relativeTo: part.uri.baseURI))
    }

    private func createNotesPart() throws -> Part {
        let size = try NotesPageTemplate.pageSize(in: package.mainDocumentPart().dom())
        let master = try ensureNotesMaster()
        let content = try NotesPageTemplate.slide(master: master.dom(), size: size)

        var n = 1
        while (try? package.part(at: PackURI("/ppt/notesSlides/notesSlide\(n).xml"))) != nil { n += 1 }
        let uri = PackURI("/ppt/notesSlides/notesSlide\(n).xml")

        let notes = package.addPart(
            uri: uri, contentType: ContentType.notesSlide,
            blob: content)
        notes.rels.add(type: RelType.notesMaster, target: uri.relativeReference(to: master.uri))
        notes.rels.add(type: RelType.slide, target: uri.relativeReference(to: part.uri))
        part.rels.add(type: RelType.notesSlide, target: part.uri.relativeReference(to: uri))
        return notes
    }

    /// The deck-wide notes master: find it or create it and wire it into
    /// `p:notesMasterIdLst` (schema position: after sldMasterIdLst, before
    /// sldIdLst).
    private func ensureNotesMaster() throws -> Part {
        let presentation = try package.mainDocumentPart()
        if let relationship = presentation.rels.first(ofType: RelType.notesMaster, includeExternal: true) {
            guard !relationship.isExternal else { throw RostrumError.packageInvalid("notes master must be internal") }
            return try presentation.related(by: RelType.notesMaster, in: package)
        }
        var n = 1
        while (try? package.part(at: PackURI("/ppt/notesMasters/notesMaster\(n).xml"))) != nil { n += 1 }
        let uri = PackURI("/ppt/notesMasters/notesMaster\(n).xml")

        let size = try NotesPageTemplate.pageSize(in: presentation.dom())
        let master = package.addPart(
            uri: uri, contentType: ContentType.notesMaster,
            blob: NotesPageTemplate.master(size: size))
        // Office invariant: every master owns a DISTINCT theme part — sharing
        // the slide master's theme1 trips PowerPoint's repair dialog.
        var themeN = 1
        while (try? package.part(at: PackURI("/ppt/theme/theme\(themeN).xml"))) != nil { themeN += 1 }
        let notesTheme = package.addPart(
            uri: PackURI("/ppt/theme/theme\(themeN).xml"),
            contentType: ContentType.theme,
            blob: Data(MinimalTemplate.themeXML.utf8))
        master.rels.add(type: RelType.theme, target: master.uri.relativeReference(to: notesTheme.uri))

        let rId = presentation.rels.add(
            type: RelType.notesMaster,
            target: presentation.uri.relativeReference(to: uri))
        let dom = try presentation.dom()
        let successorLocals: Set<String> = [
            "handoutMasterIdLst", "sldIdLst", "sldSz", "notesSz", "smartTags",
            "embeddedFontLst", "custShowLst", "photoAlbum", "custDataLst",
            "kinsoku", "defaultTextStyle", "modifyVerifier", "extLst",
        ]
        var successors = [
            "p:handoutMasterIdLst", "p:sldIdLst", "p:sldSz", "p:notesSz",
            "p:smartTags", "p:embeddedFontLst", "p:custShowLst", "p:photoAlbum",
            "p:custDataLst", "p:kinsoku", "p:defaultTextStyle", "p:modifyVerifier",
            "p:extLst",
        ]
        for child in dom.childElements {
            let local = String(child.name.split(separator: ":", maxSplits: 1).last ?? "")
            if successorLocals.contains(local), !successors.contains(child.name) {
                successors.append(child.name)
            }
        }
        let list = dom.getOrAddChild("p:notesMasterIdLst", beforeAnyOf: successors)
        list.appendElement(XML.Element("p:notesMasterId", attributes: [("r:id", rId)]))
        presentation.markDirty()
        return master
    }

    /// Find the `p:txBody` of the body placeholder (`p:ph type="body"`).
    static func bodyPlaceholderTxBody(in root: XML.Element) -> XML.Element? {
        var stack = [root]
        while let element = stack.popLast() {
            if element.name == "p:sp",
               let ph = element.firstChild(named: "p:nvSpPr")?
                   .firstChild(named: "p:nvPr")?.firstChild(named: "p:ph"),
               ph[attribute: "type"] == "body" {
                return element.firstChild(named: "p:txBody")
            }
            stack.append(contentsOf: element.childElements)
        }
        return nil
    }

}
