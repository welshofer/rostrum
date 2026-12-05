import Foundation

/// Modern (threaded, PowerPoint 2021+/M365) comments.
///
/// Two Microsoft-extension part types: one package-wide `/ppt/authors.xml`
/// (root `p188:authorLst`) and one comment part per slide (root `p188:cmLst`),
/// namespace 2018/8, relationship types 2018/10 — the version skew is real.
/// Older PowerPoint (2016/2019) silently never shows these; that's the
/// format, not a bug.
public enum ModernComments {
    static let ns = "http://schemas.microsoft.com/office/powerpoint/2018/8/main"
    static let nsPC = "http://schemas.microsoft.com/office/powerpoint/2013/main/command"
    static let nsAC = "http://schemas.microsoft.com/office/drawing/2013/main/command"
    static let authorsRelType = "http://schemas.microsoft.com/office/2018/10/relationships/authors"
    static let commentsRelType = "http://schemas.microsoft.com/office/2018/10/relationships/comments"
    static let authorsContentType = "application/vnd.ms-powerpoint.authors+xml"
    /// PLURAL — the singular variant triggers the repair dialog.
    static let commentsContentType = "application/vnd.ms-powerpoint.comments+xml"
    static let commentRelExtURI = "{6950BFC3-D8DA-4A85-94F7-54DA5524770B}"

    static func guid() -> String {
        "{\(UUID().uuidString)}"
    }

    /// Desktop-PowerPoint style: local time, milliseconds, no zone designator.
    static func timestamp(_ date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS"
        return formatter.string(from: date)
    }
}

/// One comment thread (a `p188:cm`, or a `p188:reply` when `isReply`).
public final class Comment {
    let cm: XML.Element
    let part: Part
    let package: OPCPackage
    public let isReply: Bool

    init(cm: XML.Element, part: Part, package: OPCPackage, isReply: Bool = false) {
        self.cm = cm
        self.part = part
        self.package = package
        self.isReply = isReply
    }

    public var text: String {
        textParagraphs.joined(separator: "\n")
    }

    /// Author display name, resolved through the presentation relationship.
    public var authorName: String? {
        author?.name
    }

    public var replies: [Comment] {
        guard let list = children("replyLst").first else { return [] }
        return children("reply", in: list).map { Comment(cm: $0, part: part, package: package, isReply: true) }
    }

    /// Add a threaded reply (single-level; replies carry no anchor or pos).
    @discardableResult
    public func addReply(_ text: String, author: String, initials: String? = nil) throws -> Comment {
        guard !isReply else { throw RostrumError.packageInvalid("replies to replies are not part of the format") }
        let root = try part.dom()
        guard ModernComments.namespacesInScope(at: cm, in: root) != nil else {
            throw RostrumError.packageInvalid("comment has already been deleted")
        }
        let authorId = try Slide.ensureAuthor(named: author, initials: initials, in: package)
        let reply = XML.Element(ModernComments.qualified("reply", like: cm), attributes: [
            ("id", ModernComments.guid()),
            ("authorId", authorId),
            ("created", ModernComments.timestamp()),
        ])
        let body = Slide.commentTxBody(text)
        body[attribute: "xmlns:p188"] = ModernComments.ns
        body[attribute: "xmlns:a"] = MinimalTemplate.nsA
        reply.appendElement(body)
        // replyLst sits between pos and txBody/extLst (strict sequence).
        let replyLst: XML.Element
        if let existing = children("replyLst").first {
            replyLst = existing
        } else {
            replyLst = XML.Element(ModernComments.qualified("replyLst", like: cm))
            cm.insertChild(replyLst, beforeAnyOf: [
                children("txBody").first?.name,
                children("extLst").first?.name,
            ].compactMap { $0 })
        }
        replyLst.appendElement(reply)
        part.markDirty()
        return Comment(cm: reply, part: part, package: package, isReply: true)
    }

    /// Mark the thread resolved (root comments only).
    @discardableResult
    public func resolve() -> Bool {
        guard !isReply else { return false }
        cm[attribute: "status"] = "resolved"
        part.markDirty()
        return true
    }

    public var isResolved: Bool {
        cm[attribute: "status"] == "resolved"
    }
}

extension Slide {
    /// The slide's modern comment threads.
    public var comments: [Comment] {
        guard let commentsPart = try? existingCommentsPart(),
              let dom = try? commentsPart.dom() else { return [] }
        return ModernComments.directChildren(of: dom, in: dom, namespace: ModernComments.ns, named: "cm")
            .map { Comment(cm: $0, part: commentsPart, package: package) }
    }

    /// Add a slide-anchored comment thread at `position` (EMU from the
    /// slide's top-left).
    @discardableResult
    public func addComment(
        _ text: String, author: String, initials: String? = nil,
        at position: (x: EMU, y: EMU) = (.inches(0.5), .inches(0.5)),
        anchoredTo anchor: CommentAnchor? = nil
    ) throws -> Comment {
        guard OOXMLBounds.coordinate.contains(position.x.rawValue), OOXMLBounds.coordinate.contains(position.y.rawValue) else {
            throw RostrumError.packageInvalid("comment position out of bounds")
        }
        let anchorElement = try ModernComments.anchorElement(anchor ?? .slide(slideID: slideID()), for: self)
        _ = try part.dom()
        let existing = try existingCommentsPart()
        _ = try existing?.dom()
        let authorId = try Slide.ensureAuthor(named: author, initials: initials, in: package)
        let commentsPart = try existing ?? createCommentsPart()

        let cm = XML.Element("p188:cm", attributes: [
            ("xmlns:p188", ModernComments.ns), ("xmlns:a", MinimalTemplate.nsA),
            ("id", ModernComments.guid()),
            ("authorId", authorId),
            ("created", ModernComments.timestamp()),
        ])
        // Strict child order: anchor → pos → (replyLst) → txBody.
        cm.appendElement(anchorElement)
        cm.appendElement(XML.Element("p188:pos", attributes: [
            ("x", String(position.x.rawValue)), ("y", String(position.y.rawValue)),
        ]))
        cm.appendElement(Slide.commentTxBody(text))

        try commentsPart.dom().appendElement(cm)
        commentsPart.markDirty()
        return Comment(cm: cm, part: commentsPart, package: package)
    }

    // MARK: - Plumbing

    static func commentTxBody(_ text: String) -> XML.Element {
        let txBody = XML.Element("p188:txBody")
        txBody.appendElement(XML.Element("a:bodyPr"))
        txBody.appendElement(XML.Element("a:lstStyle"))
        for line in text.components(separatedBy: "\n") {
            let p = XML.Element("a:p")
            let r = XML.Element("a:r")
            r.appendElement(XML.Element("a:rPr", attributes: [("lang", "en-US")]))
            let t = XML.Element("a:t")
            t.children = [.text(line)]
            r.appendElement(t)
            p.appendElement(r)
            txBody.appendElement(p)
        }
        return txBody
    }

    /// Get-or-create the package-wide authors part; returns the author GUID.
    static func ensureAuthor(named name: String, initials: String?, in package: OPCPackage) throws -> String {
        let authorsPart: Part
        let presentation = try package.mainDocumentPart()
        if let rel = presentation.rels.first(ofType: ModernComments.authorsRelType, includeExternal: true) {
            guard !rel.isExternal else {
                throw RostrumError.packageInvalid("modern comment authors relationship must be internal")
            }
            authorsPart = try package.part(at: PackURI.resolve(target: rel.target, relativeTo: presentation.uri.baseURI))
        } else {
            var uri = PackURI("/ppt/authors.xml")
            var n = 2
            while (try? package.part(at: uri)) != nil {
                uri = PackURI("/ppt/authors\(n).xml")
                n += 1
            }
            let root = XML.Element("p188:authorLst", attributes: [
                ("xmlns:a", MinimalTemplate.nsA),
                ("xmlns:r", MinimalTemplate.nsR),
                ("xmlns:p188", ModernComments.ns),
            ])
            authorsPart = package.addPart(
                uri: uri, contentType: ModernComments.authorsContentType,
                blob: XML.document(root))
            // Implicit relationship: rels entry only, nothing in the XML.
            presentation.rels.add(
                type: ModernComments.authorsRelType,
                target: presentation.uri.relativeReference(to: uri))
        }
        let dom = try authorsPart.dom()
        if let existing = AnnotationAuthorImport.authorElements(dom).first(where: { $0[attribute: "name"] == name }),
           let id = existing[attribute: "id"] {
            return id
        }
        let id = ModernComments.guid()
        let derivedInitials = initials ?? String(
            name.split(separator: " ").compactMap(\.first).prefix(3)).uppercased()
        dom.appendElement(XML.Element(ModernComments.qualified("author", like: dom), attributes: [
            ("id", id), ("name", name), ("initials", derivedInitials),
            ("userId", name), ("providerId", "None"),
        ]))
        authorsPart.markDirty()
        return id
    }

    private func existingCommentsPart() throws -> Part? {
        guard let rel = part.rels.items.first(where: { $0.type == ModernComments.commentsRelType })
        else { return nil }
        guard !rel.isExternal else {
            throw RostrumError.packageInvalid("modern comments relationship must be internal")
        }
        return try package.part(at: PackURI.resolve(target: rel.target, relativeTo: part.uri.baseURI))
    }

    private func createCommentsPart() throws -> Part {
        var n = 1
        while (try? package.part(at: PackURI("/ppt/comments/modernComment_\(n).xml"))) != nil { n += 1 }
        let uri = PackURI("/ppt/comments/modernComment_\(n).xml")

        let root = XML.Element("p188:cmLst", attributes: [
            ("xmlns:a", MinimalTemplate.nsA),
            ("xmlns:r", MinimalTemplate.nsR),
            ("xmlns:p188", ModernComments.ns),
        ])
        let commentsPart = package.addPart(
            uri: uri, contentType: ModernComments.commentsContentType,
            blob: XML.document(root))

        let rId = part.rels.add(
            type: ModernComments.commentsRelType,
            target: part.uri.relativeReference(to: uri))

        // The in-content reference: p:extLst as the LAST child of p:sld.
        let dom = try part.dom()
        let extLst = dom.getOrAddChild("p:extLst")
        let ext = XML.Element("p:ext", attributes: [("uri", ModernComments.commentRelExtURI)])
        ext.appendElement(XML.Element("p188:commentRel", attributes: [
            ("xmlns:p188", ModernComments.ns), ("r:id", rId),
        ]))
        extLst.appendElement(ext)
        part.markDirty()
        return commentsPart
    }

    /// This slide's `p:sldId id` in the presentation's slide list.
    func slideID() throws -> Int {
        let presentation = try package.mainDocumentPart()
        guard let list = try presentation.dom().firstChild(named: "p:sldIdLst") else {
            throw RostrumError.packageInvalid("presentation has no sldIdLst")
        }
        for entry in list.childElements {
            guard let rId = entry[attribute: "r:id"],
                  let rel = presentation.rels.relationship(withId: rId),
                  !rel.isExternal else { continue }
            let uri = PackURI.resolve(target: rel.target, relativeTo: presentation.uri.baseURI)
            if (try? package.part(at: uri)) === part, let id = entry[attribute: "id"].flatMap({ Int($0) }) {
                return id
            }
        }
        throw RostrumError.packageInvalid("slide \(part.uri) not found in sldIdLst")
    }
}

extension ModernComments {
    /// Match annotation vocabulary by namespace, allowing foreign producers'
    /// prefixes while leaving unrelated extension XML untouched.
    static func visit(in root: XML.Element,
                      _ body: (XML.Element, String?, String) -> Void) {
        var stack: [(XML.Element, [String: String])] = [(root, [:])]
        while let (element, inherited) = stack.popLast() {
            var namespaces = inherited
            for attribute in element.attributes {
                if attribute.name == "xmlns" { namespaces[""] = attribute.value }
                else if attribute.name.hasPrefix("xmlns:") {
                    namespaces[String(attribute.name.dropFirst(6))] = attribute.value
                }
            }
            let components = element.name.split(separator: ":", maxSplits: 1).map(String.init)
            let prefix = components.count == 2 ? components[0] : ""
            let localName = components.last ?? element.name
            body(element, namespaces[prefix], localName)
            for child in element.childElements.reversed() { stack.append((child, namespaces)) }
        }
    }

    static func retargetCopy(_ part: Part, slideID: Int, avoiding ids: inout Set<String>) throws {
        var ordinal = 0
        visit(in: try part.dom()) { element, namespace, localName in
            if namespace == ns, localName == "cm" || localName == "reply" {
                // Use the existing deterministic GUID allocator; include the
                // destination part so repeated duplicates get independent IDs.
                let id = SectionGUID.make(
                    name: "comment:\(part.uri.value):\(ordinal):\(element[attribute: "id"] ?? "")",
                    index: slideID, avoiding: ids)
                element[attribute: "id"] = id
                ids.insert(id)
                ordinal += 1
            } else if namespace == nsPC, localName == "sldMk" {
                element[attribute: "sldId"] = String(slideID)
            }
        }
        part.markDirty()
    }
}
