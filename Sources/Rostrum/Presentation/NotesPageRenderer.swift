import Foundation

/// An operation-local rendering view. Source parts, relationships and XML are
/// never modified: namespace canonicalization and inheritance happen on copies.
struct NotesPageRenderContext {
    let notes: Part
    let master: Part?
    let theme: Theme
    let thumbnail: String
    let problems: SlideRenderProblems
    private let ancestors: [String: XML.Element]

    init(presentation: Presentation, slide: Slide, index: Int, pixelWidth: Int) throws {
        let package = presentation.package
        guard let relationship = slide.part.rels.first(ofType: RelType.notesSlide), !relationship.isExternal else {
            throw RostrumError.packageInvalid("slide \(index + 1) has no internal notes page")
        }
        let source = try package.part(at: PackURI.resolve(target: relationship.target, relativeTo: slide.part.uri.baseURI))
        notes = try Self.renderCopy(source)
        guard try notes.dom().name == "p:notes", Slide.existingSpTree(of: notes) != nil else {
            throw RostrumError.packageInvalid("invalid notes-page root or shape tree")
        }
        var issues: [FidelityIssue] = []
        func issue(_ message: String, owner: Part = source, code: FidelityIssueCode = .unresolvedInheritance) {
            issues.append(FidelityIssue(code: code, impact: .approximation,
                location: FidelityLocation(slideIndex: index, partURI: owner.uri.description, path: "/p:notes"), message: message))
        }
        func related(_ part: Part, _ type: String) -> Part? {
            guard let rel = part.rels.first(ofType: type), !rel.isExternal else { return nil }
            return try? package.part(at: PackURI.resolve(target: rel.target, relativeTo: part.uri.baseURI))
        }
        let sourceMaster = related(source, RelType.notesMaster)
        master = sourceMaster.flatMap { source in
            guard let copy = try? Self.renderCopy(source), (try? copy.dom().name) == "p:notesMaster" else { return nil }
            return copy
        }
        if master == nil { issue("The notes master could not be resolved.") }
        if let master, (try? master.dom().firstChild(named: "p:hf")) != nil {
            issue("Notes-master header/footer visibility settings are not applied by this preview.", owner: sourceMaster ?? source)
        }
        if let sourceMaster {
            let registered = try Self.isNotesMasterRegistered(
                sourceMaster, in: presentation.presentationPart, package: package)
            if !registered { issue("The notes relationship selects a master not registered by the presentation; native notes-page placement may differ.") }
        }
        let themeSource = sourceMaster.flatMap { related($0, RelType.theme) }
        if themeSource == nil { issue("The notes theme could not be resolved; slide-theme fallback is approximate.") }
        let themePart = try Self.renderCopy(themeSource ?? slide.resolvedTheme.part)
        let notesRoot = try notes.dom()
        let colorMap = notesRoot.firstChild(named: "p:clrMapOvr")?.firstChild(named: "a:overrideClrMapping")
        theme = Theme(part: themePart, master: master, colorMap: colorMap)
        let hideMasterShapes = ["0", "false"].contains(notesRoot[attribute: "showMasterSp"] ?? "")
        var matches: [String: XML.Element] = [:], ambiguous: Set<String> = []
        for shape in master.flatMap({ Slide.existingSpTree(of: $0) })?.childElements ?? [] {
            if !Self.supportedSpTreeElements.contains(shape.name), !hideMasterShapes {
                issue("Notes-master element \(shape.name) is not rendered.", owner: sourceMaster ?? source, code: .omittedShape)
            }
            guard let type = Self.placeholderType(shape) else { continue }
            if matches[type] != nil { ambiguous.insert(type) }
            matches[type] = shape
        }
        for type in ambiguous.sorted() {
            matches.removeValue(forKey: type)
            issue("Multiple notes-master placeholders have type \(type); ancestry is ambiguous.", owner: sourceMaster ?? source)
        }
        // Inherited resource references belong to the master. Retarget only
        // copies to fresh detached notes relationships before merging properties.
        if let master {
            for key in matches.keys.sorted() { matches[key] = Self.retarget(matches[key]!, from: master, to: notes) }
        }
        ancestors = matches
        var seen: Set<String> = [], imageNeeded = false
        for shape in Slide.existingSpTree(of: notes)?.childElements ?? [] {
            if let type = Self.placeholderType(shape) {
                if !seen.insert(type).inserted { issue("Multiple notes-page placeholders have type \(type); ancestry is ambiguous.") }
                if shape.name != "p:sp" { issue("Notes inheritance on \(shape.name) placeholders is not supported.") }
                if !Self.renderedPlaceholderTypes.contains(type) {
                    issue("Notes placeholder type \(type) needs header/footer or other placeholder semantics not supported by this preview.", code: .omittedShape)
                }
                if type == "sldImg", !Self.suppressesSlideImage(Self.merged(shape.firstChild(named: "p:spPr"), matches[type]?.firstChild(named: "p:spPr"))) {
                    imageNeeded = true
                }
                let local = shape.firstChild(named: "p:spPr")?.firstChild(named: "a:xfrm")
                let inherited = matches[type]?.firstChild(named: "p:spPr")?.firstChild(named: "a:xfrm")
                let effective = Self.merged(local, inherited)
                let offset = effective?.firstChild(named: "a:off"), extent = effective?.firstChild(named: "a:ext")
                if offset?.coordinate("x") == nil || offset?.coordinate("y") == nil
                    || (extent?.coordinate("cx") ?? 0) <= 0 || (extent?.coordinate("cy") ?? 0) <= 0 {
                    issue("Notes placeholder \(type) has no complete local or inherited position and size.")
                }
            }
            if !Self.supportedSpTreeElements.contains(shape.name) {
                issue("Notes-page element \(shape.name) is not rendered.", code: .omittedShape)
            }
        }
        // Image documents isolate CSS font aliases and SVG definition IDs from
        // the outer notes document, even when slide and notes themes differ.
        var thumbnailProblems = SlideRenderProblems()
        if imageNeeded {
            let slideResult = try presentation.renderSVGReportingProblems(slideAt: index, pixelWidth: pixelWidth)
            thumbnail = "data:image/svg+xml;base64," + Data(slideResult.svg.utf8).base64EncodedString()
            thumbnailProblems = slideResult.problems
        } else { thumbnail = "" }
        issues += thumbnailProblems.fidelityIssues
        problems = SlideRenderProblems(layoutUnresolved: thumbnailProblems.layoutUnresolved,
            masterUnresolved: master == nil || thumbnailProblems.masterUnresolved, fidelityIssues: issues)
    }

    private static let supportedSpTreeElements: Set<String> = [
        "p:sp", "p:pic", "p:graphicFrame", "p:nvGrpSpPr", "p:grpSpPr", "p:grpSp", "p:cxnSp",
    ]
    private static let renderedPlaceholderTypes: Set<String> = ["body", "sldImg"]
    private static let mergedPropertyAlternatives: [[String]] = [
        ["a:noFill", "a:solidFill", "a:gradFill", "a:blipFill", "a:pattFill", "a:grpFill"],
        ["a:prstGeom", "a:custGeom"],
        ["a:effectLst", "a:effectDag"],
        ["a:noAutofit", "a:normAutofit", "a:spAutoFit"],
    ]

    /// Check whether `sourceMaster` is listed in `p:notesMasterIdLst/p:notesMasterId@r:id`
    /// using namespace-aware resolution without cloning or canonicalizing `presentation.xml`.
    static func isNotesMasterRegistered(_ sourceMaster: Part, in presentationPart: Part, package: OPCPackage) throws -> Bool {
        let root = try presentationPart.dom()
        let rootScope = applyNamespaces(of: root, to: [:])
        var listElement: XML.Element?
        var listScope: [String: String] = [:]
        for node in root.children {
            guard case .element(let child) = node else { continue }
            let childScope = applyNamespaces(of: child, to: rootScope)
            let (rawPrefix, local) = splitQName(child.name)
            if local == "notesMasterIdLst", rawPrefix.map({ !$0.isEmpty }) ?? true {
                let ns = childScope[rawPrefix.map(String.init) ?? ""]
                if ns == MinimalTemplate.nsP {
                    listElement = child
                    listScope = childScope
                    break
                }
            }
        }
        guard let listElement else { return false }
        for node in listElement.children {
            guard case .element(let entry) = node else { continue }
            let entryScope = applyNamespaces(of: entry, to: listScope)
            let (entryPrefix, entryLocal) = splitQName(entry.name)
            guard entryLocal == "notesMasterId", entryPrefix.map({ !$0.isEmpty }) ?? true,
                  entryScope[entryPrefix.map(String.init) ?? ""] == MinimalTemplate.nsP else { continue }
            // Match the first r:id attribute in the Relationships namespace (unprefixed attributes have no namespace).
            var relID: String?
            for attribute in entry.attributes {
                let (attrPrefix, attrLocal) = splitQName(attribute.name)
                if let attrPrefix, !attrPrefix.isEmpty, attrLocal == "id",
                   entryScope[String(attrPrefix)] == MinimalTemplate.nsR {
                    relID = attribute.value
                    break
                }
            }
            guard let id = relID,
                  let rel = presentationPart.rels.relationship(withId: id),
                  !rel.isExternal, rel.type == RelType.notesMaster else { continue }
            let resolved = PackURI.resolve(target: rel.target, relativeTo: presentationPart.uri.baseURI)
            if (try? package.part(at: resolved)) === sourceMaster {
                return true
            }
        }
        return false
    }

    private static func applyNamespaces(of element: XML.Element, to inherited: [String: String]) -> [String: String] {
        var hasNS = false
        for attribute in element.attributes {
            if attribute.name == "xmlns" || attribute.name.hasPrefix("xmlns:") {
                hasNS = true
                break
            }
        }
        guard hasNS else { return inherited }
        var scope = inherited
        for attribute in element.attributes {
            if attribute.name == "xmlns" { scope[""] = attribute.value }
            else if attribute.name.hasPrefix("xmlns:") { scope[String(attribute.name.dropFirst(6))] = attribute.value }
        }
        return scope
    }

    /// The pinned native notes fixtures established that Office suppresses the
    /// slide image when its effective placeholder has neither fill nor line.
    static func suppressesSlideImage(_ properties: XML.Element?) -> Bool {
        properties?.firstChild(named: "a:noFill") != nil
            && properties?.firstChild(named: "a:ln")?.firstChild(named: "a:noFill") != nil
    }

    static func placeholderType(_ shape: XML.Element) -> String? {
        Placeholders.phElement(of: shape).map { $0[attribute: "type"] ?? "obj" }
    }

    func effectiveShape(_ shape: XML.Element) -> XML.Element {
        guard let type = Self.placeholderType(shape), let ancestor = ancestors[type] else { return shape }
        let copy = shape.deepCopy()
        if let properties = Self.merged(copy.firstChild(named: "p:spPr"), ancestor.firstChild(named: "p:spPr")) {
            copy.removeChildren(named: "p:spPr"); copy.appendElement(properties)
        }
        if copy.firstChild(named: "p:style") == nil, let style = ancestor.firstChild(named: "p:style") { copy.appendElement(style.deepCopy()) }
        if let body = copy.firstChild(named: "p:txBody"),
           let properties = Self.merged(body.firstChild(named: "a:bodyPr"), ancestor.firstChild(named: "p:txBody")?.firstChild(named: "a:bodyPr")) {
            body.removeChildren(named: "a:bodyPr"); body.insertChild(properties, beforeAnyOf: ["a:lstStyle", "a:p"])
        }
        return copy
    }

    func styles(for shape: XML.Element) -> [XML.Element] {
        guard let type = Self.placeholderType(shape) else { return [] }
        return [ancestors[type]?.firstChild(named: "p:txBody")?.firstChild(named: "a:lstStyle"),
                try? master?.dom().firstChild(named: "p:notesStyle")].compactMap { $0 }
    }

    /// Merge property containers at the attribute/child level, keeping explicit
    /// local values (including noFill/noLine and partial transforms).
    private static func merged(_ local: XML.Element?, _ ancestor: XML.Element?) -> XML.Element? {
        guard let ancestor else { return local?.deepCopy() }
        guard let local else { return ancestor.deepCopy() }
        let copy = local.deepCopy()
        for attribute in ancestor.attributes where copy[attribute: attribute.name] == nil { copy[attribute: attribute.name] = attribute.value }
        for inherited in ancestor.childElements {
            if let own = copy.firstChild(named: inherited.name) {
                if ["a:xfrm", "a:off", "a:ext", "a:ln"].contains(inherited.name), let value = merged(own, inherited) {
                    copy.removeChildren(named: inherited.name); copy.appendElement(value)
                }
            } else if !mergedPropertyAlternatives.contains(where: { $0.contains(inherited.name) && $0.contains(where: { copy.firstChild(named: $0) != nil }) }) {
                copy.appendElement(inherited.deepCopy())
            }
        }
        return copy
    }

    private static func retarget(_ root: XML.Element, from master: Part, to notes: Part) -> XML.Element {
        let copy = root.deepCopy()
        var mapped: [String: String] = [:], pending = [copy]
        while let node = pending.popLast() {
            for attribute in node.attributes where ["r:embed", "r:link", "r:id"].contains(attribute.name) {
                if mapped[attribute.value] == nil, let relationship = master.rels.relationship(withId: attribute.value) {
                    let target = relationship.isExternal ? relationship.target
                        : PackURI.resolve(target: relationship.target, relativeTo: master.uri.baseURI).description
                    mapped[attribute.value] = notes.rels.add(type: relationship.type, target: target, isExternal: relationship.isExternal)
                }
                // A broken master reference must stay broken even if notes has
                // an unrelated relationship with the same source identifier.
                node[attribute: attribute.name] = mapped[attribute.value] ?? "rostrum-unresolved-master-" + attribute.value
            }
            for child in node.children {
                if case .element(let element) = child { pending.append(element) }
            }
        }
        return copy
    }

    private static func isAlreadyCanonical(_ root: XML.Element) -> Bool {
        var declared: Set<String> = []
        for attribute in root.attributes {
            if attribute.name == "xmlns" { return false }
            if attribute.name.hasPrefix("xmlns:") {
                let prefix = String(attribute.name.dropFirst(6))
                if prefix == "xml" {
                    if attribute.value != Self.xmlNamespace { return false }
                    continue
                }
                guard Self.canonicalPrefixByURI[attribute.value] == prefix else { return false }
                declared.insert(prefix)
            }
        }
        guard declared.contains("p"), declared.contains("a"), declared.contains("r") else { return false }
        var used: Set<String> = ["p", "a", "r"]
        var stack: [XML.Element] = [root]
        while let element = stack.popLast() {
            let (rawPrefix, local) = splitQName(element.name)
            guard let rawPrefix, !rawPrefix.isEmpty, !local.isEmpty, !local.contains(":") else { return false }
            let prefix = String(rawPrefix)
            guard declared.contains(prefix) else { return false }
            used.insert(prefix)
            let isRoot = element === root
            for attribute in element.attributes {
                if attribute.name == "xmlns" || attribute.name.hasPrefix("xmlns:") {
                    if !isRoot { return false }
                    continue
                }
                let (attrPrefix, attrLocal) = splitQName(attribute.name)
                if let attrPrefix {
                    guard !attrPrefix.isEmpty, !attrLocal.isEmpty, !attrLocal.contains(":") else { return false }
                    if attrPrefix == "xml" { continue }
                    let p = String(attrPrefix)
                    guard declared.contains(p) else { return false }
                    used.insert(p)
                }
            }
            for child in element.children {
                if case .element(let childElement) = child { stack.append(childElement) }
            }
        }
        return declared == used
    }

    private static func renderCopy(_ part: Part) throws -> Part {
        let relationships = Relationships()
        relationships.setItems(part.rels.items)
        let dom = try part.dom()
        let blob: Data
        if isAlreadyCanonical(dom) {
            blob = part.isDirty ? XML.document(dom) : part.blob
        } else {
            blob = XML.document(canonical(dom))
        }
        return Part(uri: part.uri, contentType: part.contentType, blob: blob, rels: relationships)
    }

    private static let xmlNamespace = "http://www.w3.org/XML/1998/namespace"
    private static let canonicalNamespaces: [(prefix: String, uri: String)] = [
        ("p", MinimalTemplate.nsP),
        ("a", MinimalTemplate.nsA),
        ("r", MinimalTemplate.nsR),
        ("asvg", "http://schemas.microsoft.com/office/drawing/2016/SVG/main"),
        ("c", ChartXML.nsC),
        ("a14", "http://schemas.microsoft.com/office/drawing/2010/main"),
        ("p14", SectionExt.ns),
    ]
    private static let canonicalPrefixByURI: [String: String] = Dictionary(
        uniqueKeysWithValues: canonicalNamespaces.map { ($0.uri, $0.prefix) }
    )

    private static func splitQName(_ value: String) -> (prefix: Substring?, local: Substring) {
        guard let colon = value.firstIndex(of: ":") else { return (nil, value[...]) }
        return (value[..<colon], value[value.index(after: colon)...])
    }

    /// Resolve expanded names before mapping to the renderer's conventional
    /// prefixes. Foreign lookalikes never acquire DrawingML/PML semantics.
    static func canonical(_ root: XML.Element, scope inherited: [String: String] = [:]) -> XML.Element {
        var usedPrefixes: Set<String> = ["p", "a", "r"]
        func shallow(_ source: XML.Element, inherited: [String: String]) -> (XML.Element, [String: String]) {
            let scope = applyNamespaces(of: source, to: inherited)
            func name(_ value: String, attribute: Bool = false) -> String {
                let (rawPrefix, local) = Self.splitQName(value)
                if attribute && rawPrefix == nil { return value }
                if attribute, rawPrefix == "xml", !local.isEmpty,
                   scope["xml"] == nil || scope["xml"] == Self.xmlNamespace {
                    return "xml:\(local)"
                }
                if let rawPrefix, rawPrefix.isEmpty {
                    return value.replacingOccurrences(of: ":", with: "_")
                }
                let namespace = scope[rawPrefix.map(String.init) ?? ""]
                if attribute, namespace == Self.xmlNamespace, !local.isEmpty {
                    return "xml:\(local)"
                }
                if let namespace, let prefix = Self.canonicalPrefixByURI[namespace], !local.isEmpty {
                    usedPrefixes.insert(prefix)
                    if let rawPrefix, rawPrefix == prefix[...] { return value }
                    return "\(prefix):\(local)"
                }
                return value.replacingOccurrences(of: ":", with: "_")
            }
            let copy = XML.Element(name(source.name))
            var attrs: [(String, String)] = []
            attrs.reserveCapacity(source.attributes.count)
            for attribute in source.attributes {
                if attribute.name == "xmlns" || attribute.name.hasPrefix("xmlns:") { continue }
                attrs.append((name(attribute.name, attribute: true), attribute.value))
            }
            copy.attributes = attrs
            return (copy, scope)
        }
        let (copy, scope) = shallow(root, inherited: inherited)
        var pending = [(root, copy, scope)]
        while let (source, target, bindings) = pending.popLast() {
            for node in source.children {
                if case .element(let child) = node {
                    let (childCopy, childScope) = shallow(child, inherited: bindings)
                    target.appendElement(childCopy)
                    pending.append((child, childCopy, childScope))
                } else { target.append(node) }
            }
        }
        for (prefix, uri) in Self.canonicalNamespaces where usedPrefixes.contains(prefix) {
            copy[attribute: "xmlns:\(prefix)"] = uri
        }
        return copy
    }
}

public extension Presentation {
    /// Render an existing notes page without creating notes or changing the
    /// package. Uses the file's notes size, master, theme and placeholder types.
    /// Missing notes or invalid page dimensions throw. This bounded preview is
    /// not a universal Office fidelity guarantee; use reporting/strict mode.
    func renderNotesSVG(slideAt index: Int, pixelWidth: Int = 1280, strictRendering: Bool = false) throws -> String {
        try renderNotesSVGReportingProblems(slideAt: index, pixelWidth: pixelWidth, strictRendering: strictRendering).svg
    }

    /// Render notes and report known gaps, including those of the slide image.
    /// Strict mode refuses any reported gap, using the slide renderer's error.
    func renderNotesSVGReportingProblems(slideAt index: Int, pixelWidth: Int = 1280, strictRendering: Bool = false)
        throws -> (svg: String, problems: SlideRenderProblems) {
        guard pixelWidth > 0, pixelWidth <= 100_000 else { throw RostrumError.packageInvalid("notes pixel width must be between 1 and 100000") }
        let slide = try slides[index]
        let size = try NotesPageTemplate.pageSize(in: presentationPart.dom())
        let context = try NotesPageRenderContext(presentation: self, slide: slide, index: index, pixelWidth: pixelWidth)
        let result = try SVGRenderer(slidePart: context.notes, slideSize: (EMU(size.0), EMU(size.1)),
            theme: context.theme, package: package, fonts: fonts, slideNumber: index + 1, notesContext: context).render(pixelWidth: pixelWidth)
        if strictRendering && !result.problems.isEmpty { throw StrictRenderingError(problems: result.problems) }
        return result
    }
}
