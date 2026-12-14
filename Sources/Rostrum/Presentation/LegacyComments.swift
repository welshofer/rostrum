import Foundation

/// Office 2007–2019 comment parts. Numeric comment indices are unique across
/// the document for each author; legacy comments have no modern thread state.
enum LegacyComments {
    static let commentsRelType = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/comments"
    static let authorsRelType = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/commentAuthors"
    static let contentType = "application/vnd.openxmlformats-officedocument.presentationml.comments+xml"
    static let authorsContentType = "application/vnd.openxmlformats-officedocument.presentationml.commentAuthors+xml"

    static func elements(_ root: XML.Element, named name: String) -> [XML.Element] {
        var result: [XML.Element] = []
        ModernComments.visit(in: root) { element, ns, local in
            if ns == MinimalTemplate.nsP, local == name { result.append(element) }
        }
        return result
    }

    static func mediaType(of contentType: String) -> String {
        contentType.prefix(while: { $0 != ";" })
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    static func isPresentationElement(_ element: XML.Element, named localName: String) -> Bool {
        let scope = ModernComments.applyingNamespaces(of: element, to: [:])
        let (prefix, local) = ModernComments.splitQualifiedName(element.name)
        return scope[prefix] == MinimalTemplate.nsP && local == localName
    }

    static func authorPart(in package: OPCPackage) throws -> Part {
        let presentation = try package.mainDocumentPart()
        let rels = presentation.rels.all(ofType: authorsRelType)
        if rels.contains(where: \.isExternal) {
            throw RostrumError.packageInvalid("legacy comment authors must be internal")
        }
        guard let rel = rels.first else {
            throw RostrumError.packageInvalid("presentation has no legacy comment authors relationship")
        }
        return try package.part(at: PackURI.resolve(target: rel.target, relativeTo: presentation.uri.baseURI))
    }

    static func idKey(_ raw: String?) -> String? {
        guard let raw, let value = Int(raw), OOXMLBounds.drawingElementID.contains(value) else { return nil }
        return String(value)
    }

    static func nextIndex(authorID: String, in package: OPCPackage, record: XML.Element) throws -> Int {
        var maximum = record.boundedInt("lastIdx", in: OOXMLBounds.drawingElementID) ?? 0
        var candidateParts: [Part] = []
        var seenURIs: Set<PackURI> = []
        for part in package.parts.values {
            if mediaType(of: part.contentType) == contentType, seenURIs.insert(part.uri).inserted {
                candidateParts.append(part)
            }
            for rel in part.rels.all(ofType: commentsRelType) where !rel.isExternal {
                let targetURI = PackURI.resolve(target: rel.target, relativeTo: part.uri.baseURI)
                if let linked = try? package.part(at: targetURI), seenURIs.insert(linked.uri).inserted {
                    candidateParts.append(linked)
                }
            }
        }
        for part in candidateParts {
            guard let dom = try? part.dom() else { continue }
            for cm in elements(dom, named: "cm") where idKey(cm[attribute: "authorId"]) == idKey(authorID) {
                maximum = max(maximum, cm.boundedInt("idx", in: OOXMLBounds.drawingElementID) ?? 0)
            }
        }
        guard maximum < OOXMLBounds.drawingElementID.upperBound else {
            throw RostrumError.packageInvalid("legacy comment indices exhausted for author \(authorID)")
        }
        return maximum + 1
    }
    static func containsChildElement(_ element: XML.Element, in parent: XML.Element) -> Bool {
        for child in parent.children {
            if case .element(let candidate) = child, candidate === element {
                return true
            }
        }
        return false
    }

    static func iso8601UTC(_ date: Date) -> String {
        let interval = date.timeIntervalSince1970
        let totalMillis: Int64
        if interval.isFinite {
            let scaled = (interval * 1000.0).rounded(.towardZero)
            totalMillis = scaled >= Double(Int64.min) && scaled < Double(Int64.max) ? Int64(scaled) : 0
        } else {
            totalMillis = 0
        }
        var secs = totalMillis / 1000
        var millis = Int(totalMillis % 1000)
        if millis < 0 { millis += 1000; secs -= 1 }
        var days = secs / 86_400
        var sod = Int(secs % 86_400)
        if sod < 0 { sod += 86_400; days -= 1 }
        let hour = sod / 3600
        let minute = (sod % 3600) / 60
        let second = sod % 60
        // Civil-from-days algorithm (days since 1970-01-01).
        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let day = Int(doy - (153 * mp + 2) / 5 + 1)
        let month = Int(mp < 10 ? mp + 3 : mp - 9)
        let year = max(0, Int(y + (month <= 2 ? 1 : 0)))
        func pad(_ v: Int, _ digits: Int) -> String {
            let s = String(v)
            return s.count < digits ? String(repeating: "0", count: digits - s.count) + s : s
        }
        return "\(pad(year, 4))-\(pad(month, 2))-\(pad(day, 2))T\(pad(hour, 2)):\(pad(minute, 2)):\(pad(second, 2)).\(pad(millis, 3))Z"
    }
}

public final class LegacyComment {
    let cm: XML.Element
    let part: Part
    let package: OPCPackage

    init(cm: XML.Element, part: Part, package: OPCPackage) {
        self.cm = cm; self.part = part; self.package = package
    }

    public var id: String? { cm[attribute: "idx"] }
    public var authorID: String? { cm[attribute: "authorId"] }
    public var createdTimestamp: String? { cm[attribute: "dt"] }
    public var author: CommentAuthor? {
        guard let id = LegacyComments.idKey(authorID), let authors = try? LegacyComments.authorPart(in: package),
              let root = try? authors.dom(),
              let author = LegacyComments.elements(root, named: "cmAuthor").first(where: { LegacyComments.idKey($0[attribute: "id"]) == id }) else { return nil }
        return CommentAuthor(author)
    }
    public var authorName: String? { author?.name }
    public var text: String {
        guard let root = try? part.dom() else { return "" }
        return ModernComments.directChildren(of: cm, in: root, namespace: MinimalTemplate.nsP, named: "text").first?.textContent ?? ""
    }
    public var anchor: CommentAnchor? {
        guard let slide = try? ModernComments.owner(of: part, in: package), let id = try? slide.slideID() else { return nil }
        return .slide(slideID: id)
    }
    public var position: (x: EMU, y: EMU)? {
        guard let root = try? part.dom(), let position = ModernComments.directChildren(
            of: cm, in: root, namespace: MinimalTemplate.nsP, named: "pos").first,
              let x = position.coordinate("x"), let y = position.coordinate("y") else { return nil }
        return (EMU(x), EMU(y))
    }

    public func setText(_ text: String) throws {
        let root = try part.dom()
        guard LegacyComments.containsChildElement(cm, in: root) else {
            throw RostrumError.packageInvalid("legacy comment has already been deleted")
        }
        let element = ModernComments.directChildren(of: cm, in: root, namespace: MinimalTemplate.nsP, named: "text").first
            ?? XML.Element(ModernComments.qualified("text", like: cm))
        // Keep comments, instructions and extension elements inside p:text;
        // replace only the edited character data.
        var replacement: [XML.Node] = []
        var written = false
        for child in element.children {
            if case .text = child {
                if !written { replacement.append(.text(text)); written = true }
            } else { replacement.append(child) }
        }
        if !written { replacement.insert(.text(text), at: 0) }
        element.children = replacement
        if !LegacyComments.containsChildElement(element, in: cm) {
            if let extLst = ModernComments.directChildren(of: cm, in: root, namespace: MinimalTemplate.nsP, named: "extLst").first,
               let extIdx = cm.children.firstIndex(where: { if case .element(let e) = $0 { return e === extLst }; return false }) {
                cm.children.insert(.element(element), at: extIdx)
            } else {
                cm.appendElement(element)
            }
        }
        part.markDirty()
    }

    public func setPosition(x: EMU, y: EMU) throws {
        guard OOXMLBounds.coordinate.contains(x.rawValue), OOXMLBounds.coordinate.contains(y.rawValue) else {
            throw RostrumError.packageInvalid("legacy comment position out of bounds")
        }
        let root = try part.dom()
        guard LegacyComments.containsChildElement(cm, in: root) else {
            throw RostrumError.packageInvalid("legacy comment has already been deleted")
        }
        let position = ModernComments.directChildren(of: cm, in: root, namespace: MinimalTemplate.nsP, named: "pos").first
            ?? XML.Element(ModernComments.qualified("pos", like: cm))
        position[attribute: "x"] = String(x.rawValue); position[attribute: "y"] = String(y.rawValue)
        if !LegacyComments.containsChildElement(position, in: cm) { cm.children.insert(.element(position), at: 0) }
        part.markDirty()
    }

    public func delete() throws {
        let root = try part.dom()
        guard LegacyComments.containsChildElement(cm, in: root) else {
            throw RostrumError.packageInvalid("legacy comment has already been deleted")
        }
        root.removeChild(cm)
        part.markDirty()
    }
}

extension Slide {
    public var legacyComments: [LegacyComment] {
        let rels = part.rels.all(ofType: LegacyComments.commentsRelType)
        guard !rels.contains(where: \.isExternal), let rel = rels.first,
              let comments = try? package.part(at: PackURI.resolve(target: rel.target, relativeTo: part.uri.baseURI)),
              let root = try? comments.dom() else { return [] }
        return ModernComments.directChildren(of: root, in: root, namespace: MinimalTemplate.nsP, named: "cm")
            .map { LegacyComment(cm: $0, part: comments, package: package) }
    }

    @discardableResult
    public func addLegacyComment(_ text: String, author: String, initials: String? = nil,
                                 at position: (x: EMU, y: EMU) = (.inches(0.5), .inches(0.5))) throws -> LegacyComment {
        guard OOXMLBounds.coordinate.contains(position.x.rawValue), OOXMLBounds.coordinate.contains(position.y.rawValue) else {
            throw RostrumError.packageInvalid("legacy comment position out of bounds")
        }
        _ = try slideID()
        let presentation = try package.mainDocumentPart()
        let existing: Part?
        let commentRels = part.rels.all(ofType: LegacyComments.commentsRelType)
        if commentRels.contains(where: \.isExternal) {
            throw RostrumError.packageInvalid("legacy comments must be internal")
        }
        if let rel = commentRels.first {
            let resolved = try package.part(at: PackURI.resolve(target: rel.target, relativeTo: part.uri.baseURI))
            let existingRoot = try resolved.dom()
            guard LegacyComments.isPresentationElement(existingRoot, named: "cmLst") else {
                throw RostrumError.packageInvalid("legacy comments root is not p:cmLst")
            }
            existing = resolved
        } else { existing = nil }
        let authors: Part
        let authorRels = presentation.rels.all(ofType: LegacyComments.authorsRelType)
        if authorRels.contains(where: \.isExternal) {
            throw RostrumError.packageInvalid("legacy comment authors must be internal")
        }
        if !authorRels.isEmpty {
            authors = try LegacyComments.authorPart(in: package)
        } else {
            var n = 1
            var uri = PackURI("/ppt/commentAuthors.xml")
            while (try? package.part(at: uri)) != nil { uri = PackURI("/ppt/commentAuthors\(n).xml"); n += 1 }
            authors = Part(uri: uri, contentType: LegacyComments.authorsContentType,
                blob: XML.document(XML.Element("p:cmAuthorLst", attributes: [("xmlns:p", MinimalTemplate.nsP)])))
        }
        let root = try authors.dom()
        guard LegacyComments.isPresentationElement(root, named: "cmAuthorLst") else {
            throw RostrumError.packageInvalid("legacy comment authors root is not p:cmAuthorLst")
        }
        let records = LegacyComments.elements(root, named: "cmAuthor")
        let record: XML.Element
        if let matching = records.first(where: { $0[attribute: "name"] == author && (initials == nil || $0[attribute: "initials"] == initials) }) {
            record = matching
        } else {
            var id = 0
            let used = Set(records.compactMap { $0.boundedInt("id", in: OOXMLBounds.drawingElementID) })
            while used.contains(id), id < OOXMLBounds.drawingElementID.upperBound { id += 1 }
            guard !used.contains(id) else { throw RostrumError.packageInvalid("legacy author IDs exhausted") }
            record = XML.Element(ModernComments.qualified("cmAuthor", like: root), attributes: [
                ("id", String(id)), ("name", author), ("initials", initials ?? String(author.split(separator: " ").compactMap(\.first).prefix(3)).uppercased()),
                ("lastIdx", "0"), ("clrIdx", String(id % 8)),
            ])
        }
        let authorID = try requireLegacyID(record)
        let index = try LegacyComments.nextIndex(authorID: authorID, in: package, record: record)
        // All throwing work is complete before installing a new part/author.
        let installedAuthors: Part
        if let current = try? package.part(at: authors.uri) {
            installedAuthors = current
        } else {
            installedAuthors = package.addPart(uri: authors.uri, contentType: authors.contentType, blob: authors.blob)
            // The local staged DOM must be transferred after its edits below.
            presentation.rels.add(type: LegacyComments.authorsRelType, target: presentation.uri.relativeReference(to: authors.uri))
        }
        if !records.contains(where: { $0 === record }) { root.appendElement(record) }
        record[attribute: "lastIdx"] = String(index)
        if installedAuthors === authors {
            authors.markDirty()
        } else {
            authors.markDirty(); authors.flushIfDirty()
            installedAuthors.replaceBlob(authors.blob)
        }
        let comments: Part
        if let existing { comments = existing }
        else {
            var n = 1
            while (try? package.part(at: PackURI("/ppt/comments/comment\(n).xml"))) != nil { n += 1 }
            let uri = PackURI("/ppt/comments/comment\(n).xml")
            comments = package.addPart(uri: uri, contentType: LegacyComments.contentType,
                blob: XML.document(XML.Element("p:cmLst", attributes: [("xmlns:p", MinimalTemplate.nsP)])))
            part.rels.add(type: LegacyComments.commentsRelType, target: part.uri.relativeReference(to: uri))
        }
        let commentRoot = try comments.dom()
        let cm = XML.Element(ModernComments.qualified("cm", like: commentRoot), attributes: [
            ("authorId", authorID), ("dt", LegacyComments.iso8601UTC(Date())), ("idx", String(index)),
        ], children: [
            .element(XML.Element(ModernComments.qualified("pos", like: commentRoot), attributes: [("x", String(position.x.rawValue)), ("y", String(position.y.rawValue))])),
            .element(XML.Element(ModernComments.qualified("text", like: commentRoot), children: [.text(text)])),
        ])
        commentRoot.appendElement(cm); comments.markDirty()
        return LegacyComment(cm: cm, part: comments, package: package)
    }

    private func requireLegacyID(_ record: XML.Element) throws -> String {
        guard let id = record[attribute: "id"], record.boundedInt("id", in: OOXMLBounds.drawingElementID) != nil else {
            throw RostrumError.packageInvalid("legacy author has invalid ID")
        }
        return id
    }
}
