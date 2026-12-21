import Foundation

/// A template slot, identified by its placeholder index rather than its name
/// (names are localized and are not unique across masters).
public struct TemplatePlaceholder {
    public let index: Int
    public let type: String
    public let name: String
    public let frame: Rect?
    public var isTitle: Bool { type == "title" || type == "ctrTitle" }
    public var isFurniture: Bool { ["dt", "ftr", "sldNum", "hdr"].contains(type) }
}

public extension SlideLayout {
    /// Fixed layout/master artwork used to bound new text flow. Placeholder
    /// geometry is available separately so callers can distinguish content slots.
    var artworkFrames: [Rect] {
        ([part] + [master?.part].compactMap { $0 }).flatMap { source in
            ShapeCollection(part: source, package: package).all.compactMap {
                $0.placeholder == nil ? $0.explicitFrame : nil
            }
        }
    }

    var placeholders: [TemplatePlaceholder] {
        var masterFramesByType: [String: Rect]?
        func inheritedFrame(for type: String) -> Rect? {
            if masterFramesByType == nil {
                var built: [String: Rect] = [:]
                var seenTypes = Set<String>()
                if let masterPart = master?.part {
                    for shape in ShapeCollection(part: masterPart, package: package).all {
                        guard let phType = shape.placeholder?.type,
                              seenTypes.insert(phType).inserted else { continue }
                        if let frame = shape.explicitFrame {
                            built[phType] = frame
                        }
                    }
                }
                masterFramesByType = built
            }
            return masterFramesByType?[Slide.masterTypeReduction[type] ?? "body"]
        }
        return ShapeCollection(part: part, package: package).all.compactMap { shape in
            guard let ph = shape.placeholder else { return nil }
            let frame = shape.explicitFrame ?? inheritedFrame(for: ph.type)
            return TemplatePlaceholder(index: ph.idx, type: ph.type, name: shape.name, frame: frame)
        }
    }

    /// Effective paragraph/body defaults, merged property by property. The
    /// returned XML is detached; inspecting or editing it cannot alter a template.
    func textDefaults(for index: Int, level: Int = 0) -> (paragraph: XML.Element, body: XML.Element) {
        let levelName = "a:lvl\(min(8, max(0, level)) + 1)pPr"
        let shape = ShapeCollection(part: part, package: package).all.first { $0.placeholder?.idx == index }
        let type = shape?.placeholder?.type ?? "body"
        let reduced = Slide.masterTypeReduction[type] ?? "body"
        let masterShape = master.flatMap { master in
            ShapeCollection(part: master.part, package: package).all.first { $0.placeholder?.type == reduced }
        }
        let bucket = reduced == "title" ? "p:titleStyle" : (reduced == "body" ? "p:bodyStyle" : "p:otherStyle")
        let paragraph = XML.Element("a:pPr")
        let body = XML.Element("a:bodyPr")
        func merge(_ source: XML.Element?, into target: XML.Element) {
            guard let source else { return }
            for attribute in source.attributes { target[attribute: attribute.name] = attribute.value }
            for child in source.childElements {
                if child.name == "a:defRPr", let old = target.firstChild(named: child.name) {
                    merge(child, into: old)
                } else {
                    // Autofit and bullet alternatives are mutually exclusive.
                    if ["a:noAutofit", "a:normAutofit", "a:spAutoFit"].contains(child.name) {
                        for n in ["a:noAutofit", "a:normAutofit", "a:spAutoFit"] { target.removeChildren(named: n) }
                    }
                    if ["a:buNone", "a:buChar", "a:buAutoNum", "a:buBlip"].contains(child.name) {
                        for n in ["a:buNone", "a:buChar", "a:buAutoNum", "a:buBlip"] { target.removeChildren(named: n) }
                    }
                    target.removeChildren(named: child.name)
                    target.appendElement(child.deepCopy())
                }
            }
        }
        merge((try? package.mainDocumentPart().dom())?.firstChild(named: "p:defaultTextStyle")?.firstChild(named: levelName), into: paragraph)
        let masterStyle = (try? master?.part.dom())?.firstChild(named: "p:txStyles")?.firstChild(named: bucket)
        merge((masterStyle ?? (bucket == "p:titleStyle" ? RichTextLayout.implicitTitleStyle() : nil))?.firstChild(named: levelName), into: paragraph)
        for element in [masterShape?.element, shape?.element] {
            let tx = element?.firstChild(named: "p:txBody")
            merge(tx?.firstChild(named: "a:bodyPr"), into: body)
            merge(tx?.firstChild(named: "a:lstStyle")?.firstChild(named: "a:defPPr"), into: paragraph)
            merge(tx?.firstChild(named: "a:lstStyle")?.firstChild(named: levelName), into: paragraph)
        }
        return (paragraph, body)
    }
}

public extension Presentation {
    /// Start a new deck from a POTX. All masters, layouts, themes and their
    /// assets remain in the package. Starter slides and their exclusively-owned
    /// parts are removed; opening/saving a template normally remains lossless.
    static func fromTemplate(data: Data, limits: ZipReader.Limits = .default) throws -> Presentation {
        let deck = try Presentation(data: data, limits: limits)
        guard deck.documentKind == .template else {
            throw RostrumError.packageInvalid("Choose a PowerPoint .potx template.")
        }
        guard !deck.slideMasters.isEmpty, !deck.allLayouts.isEmpty else {
            throw RostrumError.packageInvalid("The template has no usable masters or layouts.")
        }
        let slides = deck.slides
        let list = try slides.editableSlideList()
        var starters: [Part] = []
        var originalSlides: Set<PackURI> = []
        var starterIDs: Set<String> = []
        for case let .element(entry) in list?.children ?? [] {
            let part = try slides.resolve(entry, at: starters.count).part
            guard let id = entry[attribute: "r:id"], starterIDs.insert(id).inserted,
                  originalSlides.insert(part.uri).inserted else {
                throw RostrumError.packageInvalid("Template has repeated starter slide references.")
            }
            starters.append(part)
        }
        let relationships = deck.presentationPart.rels
        let retained = relationships.items.filter { !starterIDs.contains($0.rId) }
        guard relationships.items.count - retained.count == starterIDs.count else {
            throw RostrumError.packageInvalid("Template has ambiguous starter slide relationship IDs.")
        }
        var originalSlidesLower = Set<String>()
        for uri in originalSlides {
            originalSlidesLower.insert(OPCPackage.asciiLowercased(uri.value))
            if let decoded = uri.percentDecoded {
                originalSlidesLower.insert(OPCPackage.asciiLowercased(decoded.value))
            }
        }
        func targetsOriginalSlide(_ uri: PackURI) -> Bool {
            if originalSlides.contains(uri)
                || originalSlidesLower.contains(OPCPackage.asciiLowercased(uri.value)) {
                return true
            }
            if let decoded = uri.percentDecoded,
               originalSlides.contains(decoded)
                || originalSlidesLower.contains(OPCPackage.asciiLowercased(decoded.value)) {
                return true
            }
            return false
        }
        var sourceClosure = Set<PackURI>(), sourcePending = Array(originalSlides)
        while let uri = sourcePending.popLast() {
            guard let part = try? deck.package.part(at: uri),
                  sourceClosure.insert(part.uri).inserted else { continue }
            sourcePending += part.rels.items.filter { !$0.isExternal }.map {
                PackURI.resolve(target: $0.target, relativeTo: part.uri.baseURI)
            }
        }
        let independentRoots = Set(deck.package.parts.keys).subtracting(sourceClosure)
        if let list, !starters.isEmpty {
            // Shared notes can point back to a surviving owner during cleanup.
            for part in starters.reversed() {
                try slides.removeSlidePart(part, relationshipID: nil)
            }
            relationships.setItems(retained)
            list.children.removeAll { node in
                if case .element = node { return true }
                return false
            }
        }
        try deck.removeStarterNavigation()
        deck.documentKind = .presentation
        deck.presentationPart.markDirty()

        // Retain every part reachable from the package root, including parts
        // Rostrum doesn't model. Never follow external relationships.
        var seen = Set<PackURI>()
        var pending = deck.package.rels.items.filter { !$0.isExternal }.map {
            PackURI.resolve(target: $0.target, relativeTo: "/")
        }
        pending += independentRoots.filter { deck.package.parts[$0] != nil }
        while let uri = pending.popLast() {
            guard let part = try? deck.package.part(at: uri) else {
                throw RostrumError.packageInvalid("Template relationship targets missing part \(uri).")
            }
            guard seen.insert(part.uri).inserted else { continue }
            for rel in part.rels.items where !rel.isExternal {
                let target = PackURI.resolve(target: rel.target, relativeTo: part.uri.baseURI)
                if targetsOriginalSlide(target) {
                    throw RostrumError.packageInvalid("Template artwork links to a starter slide; remove that link before using this template for a new deck.")
                }
                pending.append(target)
            }
        }
        for uri in Array(deck.package.parts.keys) where !seen.contains(uri) { deck.package.removePart(at: uri) }
        return deck
    }

    private func removeStarterNavigation() throws {
        let root = try presentationPart.dom()
        func children(_ parent: XML.Element, _ name: String, namespace: String = MinimalTemplate.nsP) -> [XML.Element] {
            ModernComments.directChildren(of: parent, in: root, namespace: namespace, named: name)
        }
        func emptyWrapper(_ element: XML.Element, ignoring attribute: String? = nil) -> Bool {
            element.attributes.allSatisfy { $0.name == attribute || $0.name == "xmlns" || $0.name.hasPrefix("xmlns:") }
                && element.children.allSatisfy { node in
                    guard case .text(let text) = node else { return false }
                    return text.allSatisfy(\.isWhitespace)
                }
        }
        for shows in children(root, "custShowLst") { root.removeChild(shows) }
        for container in children(root, "extLst") {
            let count = container.children.count
            for ext in children(container, "ext") where ext[attribute: "uri"] == SectionExt.uri {
                let lists = children(ext, "sectionLst", namespace: SectionExt.ns)
                guard !lists.isEmpty else { continue }
                for list in lists { ext.removeChild(list) }
                if emptyWrapper(ext, ignoring: "uri") { container.removeChild(ext) }
            }
            if container.children.count != count, emptyWrapper(container) { root.removeChild(container) }
        }

        // The play range lives in a separate part, not beside the custom shows.
        for rel in presentationPart.rels.items where rel.type == RelType.presProps && !rel.isExternal {
            let uri = PackURI.resolve(target: rel.target, relativeTo: presentationPart.uri.baseURI)
            let part = try package.part(at: uri)
            guard LegacyComments.mediaType(of: part.contentType) == ContentType.presProps.lowercased() else { continue }
            let properties = try part.dom()
            guard LegacyComments.isPresentationElement(properties, named: "presentationPr") else { continue }
            let shows = ModernComments.directChildren(of: properties, in: properties,
                                                       namespace: MinimalTemplate.nsP, named: "showPr")
            for show in shows {
                let choices = ["sldAll", "sldRg", "custShow"].flatMap {
                    ModernComments.directChildren(of: show, in: properties, namespace: MinimalTemplate.nsP, named: $0)
                }
                guard choices.count <= 1 else {
                    throw RostrumError.packageInvalid("Template has conflicting slide-show selections.")
                }
                guard let choice = choices.first else { continue }
                switch ModernComments.splitQualifiedName(choice.name).localName {
                case "custShow": choice[attribute: "id"] = nil
                case "sldRg":
                    choice[attribute: "st"] = nil
                    choice[attribute: "end"] = nil
                default: continue
                }
                choice.name = ModernComments.qualified("sldAll", like: choice)
                part.markDirty()
            }
        }
    }

    /// Verify that every slide carries its complete layout/master/theme chain.
    /// Missing dependencies are an export failure, not a preview warning.
    func validateTemplateBindings() throws {
        var validLayoutsByMaster: [PackURI: Set<PackURI>] = [:]
        for master in slideMasters where master.theme != nil {
            validLayoutsByMaster[master.part.uri, default: []].formUnion(master.layouts.map(\.part.uri))
        }
        for slide in slides {
            guard let layout = slide.layout,
                  let master = layout.master,
                  validLayoutsByMaster[master.part.uri]?.contains(layout.part.uri) == true else {
                throw RostrumError.packageInvalid("Slide \(slide.part.uri) has an incomplete layout/master/theme chain.")
            }
        }
    }
}

public extension Slide {
    /// Fill a template text slot without flattening its inherited typography.
    /// The caller supplies paragraph levels; bullet and font choices remain in
    /// the layout/master. No geometry or formatting overrides are written.
    /// Line endings within a supplied paragraph become native soft breaks;
    /// the plain-text view normalizes CR and CRLF to LF.
    func fillPlaceholder(index: Int, paragraphs: [(text: String, level: Int)]) throws {
        guard let shape = placeholder(idx: index), let text = shape.textFrame else {
            throw RostrumError.packageInvalid("No text placeholder at index \(index).")
        }
        text.clear()
        for item in paragraphs {
            let p = text.addParagraph()
            p.indentLevel = min(8, max(0, item.level))
            p.p.children += Paragraph.textChildren(item.text)
        }
        if paragraphs.isEmpty { _ = text.addParagraph() }
    }

    /// Replace a template's content placeholder with a native chart, table or
    /// picture. Retains its placeholder index so PowerPoint recognizes the
    /// layout association (including Reset/reapply layout).
    func replacePlaceholder(index: Int, with replacement: Shape) throws {
        guard replacement.part === part, let old = placeholder(idx: index),
              let ph = old.element.childElements.first?.firstChild(named: "p:nvPr")?.firstChild(named: "p:ph"),
              let nv = replacement.element.childElements.first?.firstChild(named: "p:nvPr") else {
            throw RostrumError.packageInvalid("Cannot replace placeholder \(index).")
        }
        if replacement.element === old.element { return }
        nv.removeChildren(named: "p:ph")
        nv.insertChild(ph.deepCopy())
        try spTree().removeChild(old.element)
        part.markDirty()
    }
}

public extension Slide {
    /// Replace the selected slide's visual contents using a slide built in this
    /// same package. Keep the destination URI/slide ID, notes and incoming links;
    /// callers may then remove the temporary source slide from the collection.
    func replaceVisualContents(with source: Slide) throws {
        guard package === source.package, part !== source.part,
              part.uri.baseURI == source.part.uri.baseURI else {
            throw RostrumError.packageInvalid("Replacement must be a different slide in the same package directory.")
        }
        func namespaceDeclarations(of element: XML.Element) -> [String: String] {
            var decls: [String: String] = [:]
            for attribute in element.attributes where attribute.name == "xmlns" || attribute.name.hasPrefix("xmlns:") {
                decls[attribute.name] = attribute.value
            }
            return decls
        }
        func overlay(_ base: [String: String], with element: XML.Element?) -> [String: String] {
            var merged = base
            if let element {
                for (name, value) in namespaceDeclarations(of: element) {
                    merged[name] = value
                }
            }
            return merged
        }
        func preserveNamespaceScope(on target: XML.Element, from originalScope: [String: String], in destinationScope: [String: String]) {
            for (name, value) in originalScope.sorted(by: { $0.key < $1.key })
                where target[attribute: name] == nil && destinationScope[name] != value {
                target[attribute: name] = value
            }
            if destinationScope["xmlns"] != nil && originalScope["xmlns"] == nil && target[attribute: "xmlns"] == nil {
                target[attribute: "xmlns"] = ""
            }
        }
        let oldRoot = try part.dom()
        let oldRootNS = namespaceDeclarations(of: oldRoot)
        let oldExtensions = oldRoot.firstChild(named: "p:extLst")?.deepCopy()
        var extensionIDs = Set<String>()
        func collectIDs(_ node: XML.Element) {
            for attribute in node.attributes where attribute.name.hasPrefix("r:") { extensionIDs.insert(attribute.value) }
            for child in node.childElements { collectIDs(child) }
        }
        if let oldExtensions { collectIDs(oldExtensions) }
        let preserved = part.rels.items.filter {
            $0.type == RelType.notesSlide || $0.type == ModernComments.commentsRelType
                || $0.type == LegacyComments.commentsRelType
                || extensionIDs.contains($0.rId)
        }
        let root = try source.part.dom().deepCopy()
        let sourceRootNS = namespaceDeclarations(of: root)
        for attribute in oldRoot.attributes where attribute.name.hasPrefix("xmlns:") && root[attribute: attribute.name] == nil {
            root[attribute: attribute.name] = attribute.value
        }
        let mergedRootNS = namespaceDeclarations(of: root)
        func isCommentExtension(_ child: XML.Element) -> Bool {
            child[attribute: "uri"] == ModernComments.commentRelExtURI
                || child.childElements.contains(where: {
                    $0.name == "commentRel" || $0.name.hasSuffix(":commentRel")
                })
        }
        let sourceExtLst = root.firstChild(named: "p:extLst")
        let sourceNonCommentExts = sourceExtLst?.childElements.filter { !isCommentExtension($0) } ?? []

        part.rels.setItems(source.part.rels.items.filter {
            $0.type != RelType.notesSlide
                && $0.type != ModernComments.commentsRelType
                && $0.type != LegacyComments.commentsRelType
        })
        var remapped: [String: String] = [:]
        for rel in preserved {
            remapped[rel.rId] = part.rels.add(type: rel.type, target: rel.target, isExternal: rel.isExternal)
        }
        func remap(_ node: XML.Element) {
            for attribute in node.attributes where attribute.name.hasPrefix("r:") {
                if let id = remapped[attribute.value] { node[attribute: attribute.name] = id }
            }
            for child in node.childElements { remap(child) }
        }
        if let oldExtensions {
            // Remap only destination extensions BEFORE merging source visual
            // extensions so source r:ids remain bound to source's relationships.
            remap(oldExtensions)
            // Preserve destination root namespace bindings that differ on root.
            preserveNamespaceScope(on: oldExtensions, from: oldRootNS, in: mergedRootNS)
            let sourceScope = overlay(sourceRootNS, with: sourceExtLst)
            let destScope = overlay(mergedRootNS, with: oldExtensions)
            let existingURIs = Set(oldExtensions.childElements.compactMap { $0[attribute: "uri"] })
            for ext in sourceNonCommentExts {
                if let uri = ext[attribute: "uri"], existingURIs.contains(uri) { continue }
                preserveNamespaceScope(on: ext, from: sourceScope, in: destScope)
                oldExtensions.appendElement(ext)
            }
            root.removeChildren(named: "p:extLst")
            if !oldExtensions.childElements.isEmpty {
                root.appendElement(oldExtensions)
            }
        } else if let sourceExtLst {
            sourceExtLst.children.removeAll { node in
                guard case .element(let child) = node else { return false }
                return isCommentExtension(child)
            }
            if sourceExtLst.childElements.isEmpty {
                root.removeChild(sourceExtLst)
            }
        }
        part.replaceBlob(XML.document(root))
    }
}
