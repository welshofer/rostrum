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
        let rels = part.rels.all(ofType: RelType.notesSlide)
        return !rels.isEmpty && !rels.contains(where: \.isExternal)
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

    /// The notes page when the slide already has one; looking never creates it.
    func existingNotesPart() throws -> Part? {
        let rels = part.rels.all(ofType: RelType.notesSlide)
        if rels.contains(where: \.isExternal) {
            throw RostrumError.packageInvalid("notes slide must be internal")
        }
        guard let rel = rels.first else { return nil }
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
        let masterRels = presentation.rels.all(ofType: RelType.notesMaster)
        if masterRels.contains(where: \.isExternal) {
            throw RostrumError.packageInvalid("notes master must be internal")
        }
        if !masterRels.isEmpty {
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
        let rootScope = ModernComments.applyingNamespaces(of: dom, to: [:])
        func pmlLocalName(of child: XML.Element) -> String? {
            let childScope = ModernComments.applyingNamespaces(of: child, to: rootScope)
            let (prefix, local) = ModernComments.splitQualifiedName(child.name)
            return childScope[prefix] == MinimalTemplate.nsP ? local : nil
        }
        let list: XML.Element
        if let existing = dom.childElements.first(where: { pmlLocalName(of: $0) == "notesMasterIdLst" }) {
            list = existing
        } else {
            let successorLocals: Set<String> = [
                "handoutMasterIdLst", "sldIdLst", "sldSz", "notesSz", "smartTags",
                "embeddedFontLst", "custShowLst", "photoAlbum", "custDataLst",
                "kinsoku", "defaultTextStyle", "modifyVerifier", "extLst",
            ]
            let newList = XML.Element(ModernComments.qualified("notesMasterIdLst", like: dom))
            if let insertIdx = dom.children.firstIndex(where: { node in
                if case .element(let child) = node, let local = pmlLocalName(of: child) {
                    return successorLocals.contains(local)
                }
                return false
            }) {
                dom.children.insert(.element(newList), at: insertIdx)
            } else {
                dom.appendElement(newList)
            }
            list = newList
        }
        list.appendElement(XML.Element(ModernComments.qualified("notesMasterId", like: list), attributes: [("r:id", rId)]))
        presentation.markDirty()
        return master
    }

    /// Find the `p:txBody` of the body placeholder (`p:ph type="body"`).
    static func bodyPlaceholderTxBody(in root: XML.Element) -> XML.Element? {
        // In document order: notes stored twice put the current copy first and
        // the one for older versions of PowerPoint after it.
        var stack = [root]
        while let element = stack.popLast() {
            if element.name == "p:sp", isNotesBody(element) {
                return element.firstChild(named: "p:txBody")
            }
            stack.append(contentsOf: element.childElements.reversed())
        }
        return nil
    }

    /// Whether a shape on a notes page is the one that holds the notes.
    static func isNotesBody(_ shape: XML.Element) -> Bool {
        shape.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:nvPr")?
            .firstChild(named: "p:ph")?[attribute: "type"] == "body"
    }

}
