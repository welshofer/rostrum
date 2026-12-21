import Foundation

/// The slide collection: a live view over `p:sldIdLst`, the presentation
/// part's relationships, and the slide parts themselves.
///
/// Includes the three operations python-pptx never shipped: `remove(at:)`,
/// `move(from:to:)`, and `duplicate(at:)`.
public final class Slides: Sequence {
    let package: OPCPackage
    let presentationPart: Part

    init(package: OPCPackage, presentationPart: Part) {
        self.package = package
        self.presentationPart = presentationPart
    }

    private func existingSldIdLst() throws -> XML.Element? {
        try presentationPart.dom().firstChild(named: "p:sldIdLst")
    }

    /// Writers address the literal p:sldIdLst. Never mistake an unsupported
    /// spelling for an empty deck or write through a rebound prefix.
    func editableSlideList(inserting: Bool = false) throws -> XML.Element? {
        let root = try presentationPart.dom()
        let rootScope = ModernComments.applyingNamespaces(of: root, to: [:])
        var list: XML.Element?
        var targetScope = rootScope
        for case let .element(child) in root.children where child.name.hasSuffix("sldIdLst") {
            let (prefix, local) = ModernComments.splitQualifiedName(child.name)
            guard local == "sldIdLst" else { continue }
            let scope = ModernComments.applyingNamespaces(of: child, to: rootScope)
            let native = scope[prefix] == MinimalTemplate.nsP
            guard native || child.name == "p:sldIdLst" else { continue }
            guard native, child.name == "p:sldIdLst", list == nil else {
                throw RostrumError.packageInvalid("cannot edit an aliased or ambiguous slide list")
            }
            list = child
            targetScope = scope
        }
        if inserting, targetScope["p"] != MinimalTemplate.nsP || targetScope["r"] != MinimalTemplate.nsR {
            throw RostrumError.packageInvalid("cannot insert a slide without the p and r namespace bindings")
        }
        return list
    }

    private func sldIdLst() throws -> XML.Element {
        try presentationPart.dom().getOrAddChild(
            "p:sldIdLst", beforeAnyOf: ["p:sldSz", "p:notesSz"])
    }

    // MARK: - Reading

    public var count: Int {
        guard let list = try? existingSldIdLst() else { return 0 }
        var total = 0
        for node in list.children {
            if case .element = node { total += 1 }
        }
        return total
    }

    /// The slide at `index`. Throws on out-of-range and on malformed decks
    /// (a `sldId` whose relationship or part cannot be resolved) — opening
    /// untrusted files must never abort the host process.
    public subscript(index: Int) -> Slide {
        get throws {
            try slide(at: index)
        }
    }

    public func slide(at index: Int) throws -> Slide {
        let list = try existingSldIdLst()
        var total = 0
        if let list {
            for case let .element(entry) in list.children {
                if total == index {
                    return try resolve(entry, at: index)
                }
                total += 1
            }
        }
        throw RostrumError.packageInvalid("slide index \(index) out of range 0..<\(total)")
    }

    func resolve(_ entry: XML.Element, at index: Int) throws -> Slide {
        try resolve(slideURI(for: entry, base: presentationPart.uri.baseURI), at: index)
    }

    private func slideURI(for entry: XML.Element, base: String) -> PackURI? {
        guard let rId = entry[attribute: "r:id"],
              let rel = presentationPart.rels.relationship(withId: rId),
              rel.type == RelType.slide, !rel.isExternal else { return nil }
        return PackURI.resolve(target: rel.target, relativeTo: base)
    }

    private func resolve(_ uri: PackURI?, at index: Int) throws -> Slide {
        guard let uri else {
            throw RostrumError.packageInvalid("sldId at index \(index) has no resolvable internal slide relationship")
        }
        let part = try package.part(at: uri)
        guard part.contentType == ContentType.slide || LegacyComments.mediaType(of: part.contentType) == ContentType.slide else {
            throw RostrumError.packageInvalid("sldId at index \(index) targets a non-slide part: \(part.uri)")
        }
        return Slide(part: part, package: package)
    }

    /// Capture slide order once, retaining a result for every requested slot.
    /// Unlike iteration over `Slides`, failures do not renumber later slides.
    ///
    /// `firstSlide` is zero-based and clamped to zero. A nonpositive `limit`
    /// or a start past the last slide returns an empty collection. Offsets in
    /// the returned collection start at zero; errors use the original indices.
    /// The snapshot stores target identities, not copies of slide parts. Parts
    /// are resolved on access, so take a new snapshot after structural edits.
    public func indexedSnapshot(from firstSlide: Int = 0, limit: Int = .max) -> some RandomAccessCollection<Result<Slide, Error>> {
        let start = Swift.max(0, firstSlide)
        var uris: [PackURI?] = []
        if limit > 0, let list = try? existingSldIdLst(), start < list.children.count {
            let base = presentationPart.uri.baseURI
            uris.reserveCapacity(Swift.min(list.children.count - start, limit))
            var skip = start
            for case let .element(entry) in list.children {
                if skip > 0 { skip -= 1; continue }
                uris.append(slideURI(for: entry, base: base))
                if uris.count == limit { break }
            }
        }
        return uris.indices.lazy.map { index in
            Result { try self.resolve(uris[index], at: start + index) }
        }
    }

    /// Iterates an operation-local snapshot of the resolvable slide identities.
    /// Invalid relationships and parts are skipped — `for`-`in` cannot throw, and a malformed deck
    /// must never abort the host process. Use `slide(at:)` to surface the
    /// underlying error for a specific index.
    public func makeIterator() -> AnyIterator<Slide> {
        AnyIterator(indexedSnapshot().lazy.compactMap { try? $0.get() }.makeIterator())
    }

    // MARK: - Mutation

    /// Append a new blank slide (using the deck's first layout) and return it.
    @discardableResult
    public func add() throws -> Slide {
        try add(boundToLayoutPart: try firstLayoutPart())
    }

    func add(boundToLayoutPart layout: Part) throws -> Slide {
        let existingList = try editableSlideList(inserting: true)
        let slideID = try nextSlideID(in: existingList)
        let sectionManager = Sections(package: package, presentationPart: presentationPart)
        let sections = sectionManager.hasPotentialSectionExtension()
            ? try {
                var order: [Int] = []
                if let existingList {
                    order.reserveCapacity(existingList.children.count + 1)
                    for node in existingList.children {
                        if case .element(let child) = node,
                           let id = child[attribute: "id"].flatMap(Int.init) {
                            order.append(id)
                        }
                    }
                }
                order.append(slideID)
                return try sectionManager.maintainSectionMembership(order: order, insertedIDs: [slideID])
            }()
            : nil
        let (uri, slideNumber) = nextSlideURI()
        let list = try existingList ?? sldIdLst()
        let part = package.addPart(
            uri: uri, contentType: ContentType.slide,
            blob: Data(MinimalTemplate.slideXML.utf8))
        package.nextSlideNumberHint = slideNumber + 1
        part.rels.add(type: RelType.slideLayout, target: uri.relativeReference(to: layout.uri))

        let rId = presentationPart.rels.add(
            type: RelType.slide,
            target: presentationPart.uri.relativeReference(to: uri))

        let entry = XML.Element("p:sldId", attributes: [
            ("id", String(slideID)), ("r:id", rId),
        ])
        list.appendElement(entry)
        sections?.commit()
        presentationPart.markDirty()
        return Slide(part: part, package: package)
    }

    /// Remove the slide at `index`: drops its `sldId` entry, its relationship,
    /// and its part. Refuses unresolved, non-slide or shared presentation targets.
    public func remove(at index: Int) throws {
        guard let list = try editableSlideList() else {
            throw RostrumError.packageInvalid("slide index \(index) out of range 0..<0")
        }
        var total = 0
        var target: (Int, XML.Element)?
        for (position, node) in list.children.enumerated() {
            if case .element(let element) = node {
                if total == index { target = (position, element); break }
                total += 1
            }
        }
        guard let (position, entry) = target else {
            throw RostrumError.packageInvalid("slide index \(index) out of range 0..<\(total)")
        }
        guard let rId = entry[attribute: "r:id"] else {
            throw RostrumError.packageInvalid("sldId at index \(index) has no r:id")
        }
        let slidePart = try resolve(entry, at: index).part
        for (offset, node) in list.children.enumerated() where offset != position {
            if case .element(let slot) = node, slot[attribute: "r:id"] == rId {
                throw RostrumError.packageInvalid("multiple slide entries use relationship \(rId)")
            }
        }
        try presentationPart.rels.requireExclusiveTarget(slidePart, via: rId,
                                                         relativeTo: presentationPart.uri.baseURI, in: package)
        let sectionManager = Sections(package: package, presentationPart: presentationPart)
        let sections = sectionManager.hasPotentialSectionExtension()
            ? try {
                var remainingIDs: [Int] = []
                remainingIDs.reserveCapacity(list.children.count - 1)
                var offset = 0
                for node in list.children {
                    if case .element(let element) = node {
                        if offset != index, let id = element[attribute: "id"].flatMap(Int.init) {
                            remainingIDs.append(id)
                        }
                        offset += 1
                    }
                }
                return try sectionManager.maintainSectionMembership(order: remainingIDs)
            }()
            : nil
        try removeSlidePart(slidePart, relationshipID: rId)
        list.children.remove(at: position)
        sections?.commit()
        presentationPart.markDirty()
    }

    /// Template extraction removes the presentation relationships in one batch.
    func removeSlidePart(_ slidePart: Part, relationshipID: String?) throws {
        let annotations = try annotationRemovalPlan(for: slidePart)
        if let relationshipID { presentationPart.rels.remove(rId: relationshipID) }
        package.removePart(at: slidePart.uri)
        for annotationURI in annotations.removed { package.removePart(at: annotationURI) }
        for (part, relationships) in annotations.retained {
            part.rels.setItems(relationships)
        }
    }

    /// Move the slide at `from` to position `to` (positions after removal,
    /// Array.move semantics).
    public func move(from: Int, to: Int) throws {
        guard let list = try editableSlideList() else {
            throw RostrumError.packageInvalid("move(\(from)→\(to)) out of range 0..<0")
        }
        var entries = list.childElements
        guard entries.indices.contains(from), entries.indices.contains(to) else {
            throw RostrumError.packageInvalid("move(\(from)→\(to)) out of range 0..<\(entries.count)")
        }
        let entry = entries.remove(at: from)
        entries.insert(entry, at: to)
        let sectionManager = Sections(package: package, presentationPart: presentationPart)
        let sections = sectionManager.hasPotentialSectionExtension()
            ? try {
                let order = entries.compactMap { $0[attribute: "id"].flatMap(Int.init) }
                return try sectionManager.maintainSectionMembership(
                    order: order, insertedAt: to,
                    moving: entry[attribute: "id"].flatMap(Int.init))
            }()
            : nil
        list.replaceChildElements(with: entries)
        sections?.commit()
        presentationPart.markDirty()
    }

    /// Duplicate the slide at `index`, inserting the copy immediately after
    /// the original. Copies slide-owned notes, comments, charts, extended
    /// charts, embedded chart workbooks, and SmartArt independently; layout,
    /// notes master, authors and media remain shared.
    @discardableResult
    public func duplicate(at index: Int) throws -> Slide {
        guard let list = try editableSlideList(inserting: true) else {
            throw RostrumError.packageInvalid("slide index \(index) out of range 0..<0")
        }
        let source = try slide(at: index)
        source.part.flushIfDirty()

        let (uri, slideNumber) = nextSlideURI()
        let slideID = try nextSlideID(in: list)
        var entries = list.childElements
        // Resolve and stage every annotation and slide-owned object before
        // changing the package. A missing or malformed part must not leave a
        // half-inserted duplicate.
        let annotations = try copySlideAnnotations(from: source.part, to: uri, slideID: slideID)
        guard entries.indices.contains(index) else {
            throw RostrumError.packageInvalid("slide index \(index) out of range 0..<\(entries.count)")
        }
        let sectionManager = Sections(package: package, presentationPart: presentationPart)
        let sections = sectionManager.hasPotentialSectionExtension()
            ? try {
                let order = entries[...index].compactMap { $0[attribute: "id"].flatMap(Int.init) }
                    + [slideID]
                    + entries[(index + 1)...].compactMap { $0[attribute: "id"].flatMap(Int.init) }
                return try sectionManager.maintainSectionMembership(
                    order: order, insertedAt: index + 1,
                    insertedIDs: [slideID], duplicateOf: try source.slideID())
            }()
            : nil

        let stagedCopy = try source.part.cloned(uri: uri)
        stagedCopy.rels.setItems(annotations.relationships)

        let copy = package.installStagedPart(stagedCopy)
        package.nextSlideNumberHint = slideNumber + 1
        for stagedPart in annotations.parts {
            let installed = package.installStagedPart(stagedPart)
            if installed.uri.ext == "xlsx" {
                if installed.contentType == ContentType.xlsx, package.contentTypes.defaults["xlsx"] == nil {
                    package.contentTypes.setDefault(extension: "xlsx", contentType: ContentType.xlsx)
                }
                if package.contentTypes.defaults["xlsx"] == installed.contentType {
                    package.contentTypes.removeOverride(partName: installed.uri)
                }
            }
        }
        annotations.legacyAuthors?.commit()
        let rId = presentationPart.rels.add(
            type: RelType.slide,
            target: presentationPart.uri.relativeReference(to: uri))
        let entry = XML.Element("p:sldId", attributes: [
            ("id", String(slideID)), ("r:id", rId),
        ])
        entries.insert(entry, at: index + 1)
        list.replaceChildElements(with: entries)
        sections?.commit()
        presentationPart.markDirty()
        return Slide(part: copy, package: package)
    }

    // MARK: - Allocation

    private func nextSlideURI() -> (uri: PackURI, number: Int) {
        var n = Swift.max(1, package.nextSlideNumberHint)
        while true {
            let uri = PackURI("/ppt/slides/slide\(n).xml")
            if !package.hasEntryCaseInsensitive(uri) {
                return (uri, n)
            }
            n += 1
        }
    }

    /// sldId values live in 256..<2147483648.
    func nextSlideID(in list: XML.Element?) throws -> Int {
        // Bounded: an id of Int.max parses fine and then overflows the +1.
        var highest = 255
        if let list {
            for node in list.children {
                guard case .element(let child) = node,
                      let id = child.boundedInt("id", in: OOXMLBounds.slideID) else { continue }
                if id > highest { highest = id }
            }
        }
        guard highest < OOXMLBounds.slideID.upperBound else {
            throw RostrumError.packageInvalid(
                "slide ids reach the format's maximum; there is no id left to assign")
        }
        return highest + 1
    }

    private func firstLayoutPart() throws -> Part {
        let master = try firstPresentationMaster(presentationPart, in: package)
        guard let entry = try master.dom().firstChild(named: "p:sldLayoutIdLst")?.firstChild(named: "p:sldLayoutId"),
              let id = entry[attribute: "r:id"], let relationship = master.rels.relationship(withId: id),
              relationship.type == RelType.slideLayout, !relationship.isExternal else {
            throw RostrumError.packageInvalid("slide master has no resolvable first layout")
        }
        return try package.part(at: PackURI.resolve(target: relationship.target, relativeTo: master.uri.baseURI))
    }
}
