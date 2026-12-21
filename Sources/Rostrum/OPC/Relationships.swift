import Foundation

/// One arc in the package's relationship graph.
public struct Relationship: Sendable, Equatable {
    public let rId: String
    /// Relationship type URI (see `RelType`).
    public let type: String
    /// Target as written in the XML — relative to the source part's base URI,
    /// or an absolute URL for external targets.
    public let target: String
    public let isExternal: Bool
}

/// The relationships of one source (the package root or a part) — the contents
/// of a `.rels` part.
///
/// Reference semantics on purpose: a part and the package hold onto the same
/// live collection while the object model mutates it.
public final class Relationships {
    public private(set) var items: [Relationship]
    /// First-occurrence index of each `rId` in `items` for O(1) lookup.
    private var indexById: [String: Int] = [:]
    /// Monotonic probe hint for `add(type:target:isExternal:)`, reset on
    /// removals or wholesale replacements so exact post-removal numbering holds.
    private var nextAutoId: Int = 1
    private var distinctTargets: DistinctTargets?

    /// Distinct case-folded, unescaped ASCII paths cannot resolve to the same
    /// part, even when the package changes. Cache paths, never resolved parts.
    private final class DistinctTargets {
        let base: String
        private var paths: Set<String> = []

        init(base: String) { self.base = base }

        func insert(_ target: String) -> Bool {
            let path = PackURI.resolve(target: target, relativeTo: base).value
            guard path.utf8.allSatisfy({ $0 < 128 && $0 != 0x25 }) else { return false }
            return paths.insert(OPCPackage.asciiLowercased(path)).inserted
        }

        func remove(_ target: String) {
            let path = PackURI.resolve(target: target, relativeTo: base).value
            paths.remove(OPCPackage.asciiLowercased(path))
        }
    }

    /// The bytes this collection was parsed from, and the items they encoded.
    /// An untouched `.rels` part re-emits verbatim — the same pristine-blob
    /// guarantee `Part` gives content parts, since relationship parts are
    /// parts too and a foreign package writes them with its own attribute
    /// order, spacing and declaration.
    ///
    /// Comparing items rather than latching a dirty flag means a change that
    /// is later undone (add a relationship, remove it again) still re-emits
    /// the original bytes.
    private var pristine: Data?
    private var pristineItems: [Relationship]?
    /// Original compressed archive payload when opened from a file; valid only
    /// while `items` still matches `pristineItems`.
    var initialPayload: ZipWriter.Payload?

    static let namespace = "http://schemas.openxmlformats.org/package/2006/relationships"

    public init() {
        items = []
    }

    private func rebuildIndex() {
        indexById.removeAll(keepingCapacity: true)
        indexById.reserveCapacity(items.count)
        for (index, item) in items.enumerated() where indexById[item.rId] == nil {
            indexById[item.rId] = index
        }
    }

    /// Take on a parsed collection wholesale — its items **and** the bytes
    /// they came from. The package reader uses this; `setItems` deliberately
    /// does not, because its caller (slide duplication) copies items onto a
    /// different part, whose `.rels` must be written fresh.
    func adopt(_ parsed: Relationships) {
        items = parsed.items
        indexById = parsed.indexById
        distinctTargets = nil
        nextAutoId = 1
        pristine = parsed.pristine
        pristineItems = parsed.pristineItems
        initialPayload = parsed.initialPayload
    }

    public var isEmpty: Bool { items.isEmpty }

    /// Should `serialize()` write a `.rels` entry for this collection?
    ///
    /// The one definition of that question. It was spelled out at four sites —
    /// two deciding what to write and two deciding which carried entries would
    /// collide with it — and those four had to agree exactly or a carried entry
    /// gets wrongly kept (two members, one name) or wrongly dropped (silent
    /// loss). Four copies of a rule is how every previous defect in this area
    /// started; one definition cannot drift.
    var isWritten: Bool { !isEmpty || arrivedAsFile }

    /// Did this collection come from a `.rels` part that was in the file?
    ///
    /// Distinct from `!isEmpty`: a `<Relationships/>` with no children is legal
    /// OPC and several producers emit it. Writing is gated on this rather than
    /// on emptiness, so an arrived-empty stream is re-emitted while a freshly
    /// created part with no relationships still gets no `.rels` entry.
    var arrivedAsFile: Bool { pristine != nil }

    public func relationship(withId rId: String) -> Relationship? {
        indexById[rId].map { items[$0] }
    }

    /// Check before removing both a relationship and its resolved part.
    /// This covers this source only, not incoming links from other parts.
    func requireExclusiveTarget(_ part: Part, via rId: String, relativeTo base: String,
                                in package: OPCPackage) throws {
        guard let selected = indexById[rId] else {
            throw RostrumError.packageInvalid("missing relationship \(rId)")
        }
        if distinctTargets?.base == base { return }
        if indexById.count == items.count {
            let targets = DistinctTargets(base: base)
            if items.allSatisfy({ $0.isExternal || targets.insert($0.target) }) {
                distinctTargets = targets
                return
            }
        }

        for (index, rel) in items.enumerated() where index != selected {
            if rel.rId == rId {
                throw RostrumError.packageInvalid("duplicate relationship \(rId)")
            }
            guard !rel.isExternal else { continue }
            let uri = PackURI.resolve(target: rel.target, relativeTo: base)
            if (try? package.part(at: uri)) === part {
                throw RostrumError.packageInvalid("another relationship targets \(part.uri)")
            }
        }
    }

    /// First matching relationship of `type`.
    ///
    /// OPC part relationships (`officeDocument`, `slideLayout`, `slideMaster`,
    /// `theme`, `notesSlide`, `package`, `font`, etc.) address internal package
    /// parts, so `TargetMode="External"` entries are ignored unless
    /// `type == RelType.hyperlink` or `includeExternal == true`.
    public func first(ofType type: String, includeExternal: Bool? = nil) -> Relationship? {
        if includeExternal ?? (type == RelType.hyperlink) {
            return items.first { $0.type == type }
        }
        return items.first { $0.type == type && !$0.isExternal }
    }

    public func all(ofType type: String) -> [Relationship] {
        items.filter { $0.type == type }
    }

    /// Add a relationship with the next free `rId N`, returning its rId.
    @discardableResult
    public func add(type: String, target: String, isExternal: Bool = false) -> String {
        if !isExternal, let targets = distinctTargets, !targets.insert(target) {
            distinctTargets = nil
        }
        var n = max(items.count + 1, nextAutoId)
        while indexById["rId\(n)"] != nil { n += 1 }
        let rId = "rId\(n)"
        nextAutoId = n + 1
        let index = items.count
        items.append(Relationship(rId: rId, type: type, target: target, isExternal: isExternal))
        indexById[rId] = index
        return rId
    }

    /// Append a relationship with an explicit rId. Used by deck merge to
    /// preserve a copied part's rId tokens so its XML body never changes.
    func add(rId: String, type: String, target: String, isExternal: Bool = false) {
        distinctTargets = nil
        let index = items.count
        items.append(Relationship(rId: rId, type: type, target: target, isExternal: isExternal))
        if indexById[rId] == nil {
            indexById[rId] = index
        }
    }

    public func remove(rId: String) {
        guard let first = indexById[rId] else { return }
        if !items[first].isExternal { distinctTargets?.remove(items[first].target) }
        if first == items.count - 1 {
            items.removeLast()
            indexById.removeValue(forKey: rId)
        } else {
            items.removeAll { $0.rId == rId }
            rebuildIndex()
        }
        nextAutoId = 1
    }

    /// Replace the collection's contents wholesale, preserving rIds exactly.
    /// Used by the package reader: rIds parsed from a file MUST survive
    /// untouched, because part XML references them by value (`r:id="rId5"`).
    func setItems(_ items: [Relationship]) {
        distinctTargets = nil
        self.items = items
        rebuildIndex()
        nextAutoId = 1
    }

    private static func splitQName(_ name: String) -> (prefix: Substring?, local: Substring) {
        guard let colon = name.firstIndex(of: ":") else {
            return (nil, name[...])
        }
        return (name[..<colon], name[name.index(after: colon)...])
    }

    private static func isInRelationshipsNamespace(
        _ element: XML.Element, prefix: Substring?, root: XML.Element
    ) -> Bool {
        if let prefix {
            let attr = "xmlns:\(prefix)"
            if let bound = element[attribute: attr] ?? root[attribute: attr] {
                return bound == Self.namespace
            }
            return false
        }
        if let localNS = element[attribute: "xmlns"] {
            return localNS == Self.namespace
        }
        if let rootNS = root[attribute: "xmlns"] {
            return rootNS == Self.namespace
        }
        return splitQName(root.name).prefix == nil
    }

    public static func parse(_ data: Data) throws -> Relationships {
        let root = try XML.parse(data)
        let rootQName = splitQName(root.name)
        guard rootQName.local == "Relationships",
              isInRelationshipsNamespace(root, prefix: rootQName.prefix, root: root) else {
            throw RostrumError.packageInvalid(".rels root is <\(root.name)>, expected <Relationships>")
        }
        let rels = Relationships()
        for child in root.childElements {
            let childQName = splitQName(child.name)
            guard childQName.local == "Relationship",
                  isInRelationshipsNamespace(child, prefix: childQName.prefix, root: root) else {
                continue
            }
            guard let rId = child[attribute: "Id"],
                  let type = child[attribute: "Type"],
                  let target = child[attribute: "Target"] else {
                throw RostrumError.packageInvalid("<Relationship> missing Id, Type or Target")
            }
            let external = child[attribute: "TargetMode"] == "External"
            let index = rels.items.count
            rels.items.append(Relationship(rId: rId, type: type, target: target, isExternal: external))
            if rels.indexById[rId] == nil {
                rels.indexById[rId] = index
            }
        }
        rels.pristine = data
        rels.pristineItems = rels.items
        return rels
    }

    /// The original bytes when the relationships still match what was parsed;
    /// otherwise serialized in insertion order (stable, and matches how
    /// Office writes them).
    public func serialized() -> Data {
        if let pristine, let pristineItems, items == pristineItems { return pristine }
        return rebuilt()
    }

    var pristinePayload: ZipWriter.Payload? {
        guard pristine != nil, let pristineItems, items == pristineItems else { return nil }
        return initialPayload
    }

    private func rebuilt() -> Data {
        let root = XML.Element("Relationships", attributes: [("xmlns", Self.namespace)])
        for rel in items {
            var attrs = [("Id", rel.rId), ("Type", rel.type), ("Target", rel.target)]
            if rel.isExternal { attrs.append(("TargetMode", "External")) }
            root.appendElement(XML.Element("Relationship", attributes: attrs))
        }
        return XML.document(root)
    }
}
