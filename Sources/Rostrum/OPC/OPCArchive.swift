import Foundation

/// Read-only, bounded access to a package before materializing its editable
/// object graph. Existing Presentation initializers remain fully eager.
/// Returned XML trees are independent inspection copies; edits to them are not
/// saved. Call `presentation()` to obtain the complete editable document.
public final class OPCArchive {
    public enum Validation: Sendable {
        /// Validate every payload at open, retaining at most the cache budget.
        case strict
        /// Validate CRC/decoded size when a payload is first requested. Archive
        /// structure and aggregate declared-byte limits are still checked at open.
        case onAccess
    }
    public struct CacheStatistics: Sendable, Equatable {
        public let retainedBytes: Int
        public let hits: Int
        public let misses: Int
    }
    private final class CacheNode {
        let key: String
        let value: Data
        weak var prev: CacheNode?
        var next: CacheNode?
        init(key: String, value: Data) { self.key = key; self.value = value }
    }
    private static let maxCachedEntries = 4096
    private let source: Data
    private let reader: ZipReader
    private let limits: ZipReader.Limits
    private let maximumEntryBytes: Int
    private let cacheBudget: Int
    private var cache: [String: CacheNode] = [:]
    private var head: CacheNode?
    private var tail: CacheNode?
    private var retained = 0
    private var hits = 0
    private var misses = 0
    public let contentTypes: ContentTypesMap
    public let relationships: Relationships
    public let partURIs: [PackURI]

    deinit {
        unlinkAllNodes()
    }

    public init(data: Data, validation: Validation = .strict,
                limits: ZipReader.Limits = .default,
                maximumEntryBytes: Int = 256 * 1024 * 1024,
                cacheBytes: Int = 16 * 1024 * 1024) throws {
        self.source = data
        self.limits = limits
        self.maximumEntryBytes = max(0, maximumEntryBytes)
        self.cacheBudget = max(0, cacheBytes)
        reader = try ZipReader(data: data, limits: limits)
        // Enforce per-entry working-set ceilings before decompression, including
        // the two metadata streams required to identify the package.
        for entry in reader.allEntries where entry.uncompressedSize > self.maximumEntryBytes || entry.compressedSize > self.maximumEntryBytes {
            throw RostrumError.packageInvalid("entry \(entry.name) exceeds the lazy archive per-entry budget")
        }
        contentTypes = try ContentTypesMap.parse(reader.data(forEntry: PackURI.contentTypes.memberName))
        relationships = reader.contains(PackURI.packageRels.memberName)
            ? try Relationships.parse(reader.data(forEntry: PackURI.packageRels.memberName)) : Relationships()
        for name in reader.entryNames where !name.hasSuffix("/") && !name.hasSuffix(".rels") {
            guard !PackURI.hasEmptySegment(name) else {
                throw RostrumError.packageInvalid("part name \(name) has an empty segment")
            }
            guard !PackURI.hasDotSegment(name) else {
                throw RostrumError.packageInvalid("part name \(name) contains a dot segment")
            }
        }
        partURIs = reader.entryNames.filter {
            !$0.hasSuffix("/") && !$0.hasSuffix(".rels") && $0 != PackURI.contentTypes.memberName
        }.map { PackURI("/" + $0) }.sorted { $0.value < $1.value }
        if validation == .strict {
            for name in reader.entryNames { _ = try reader.verifiedRawPayload(forEntry: name) }
        }
    }

    public convenience init(contentsOf url: URL, validation: Validation = .strict,
                            limits: ZipReader.Limits = .default,
                            maximumEntryBytes: Int = 256 * 1024 * 1024,
                            cacheBytes: Int = 16 * 1024 * 1024) throws {
        try self.init(data: Data(contentsOf: url, options: .mappedIfSafe), validation: validation,
                      limits: limits, maximumEntryBytes: maximumEntryBytes, cacheBytes: cacheBytes)
    }

    public var cacheStatistics: CacheStatistics { .init(retainedBytes: retained, hits: hits, misses: misses) }
    public func clearCache() {
        unlinkAllNodes()
        cache.removeAll()
        retained = 0
    }

    public func data(forPart uri: PackURI) throws -> Data {
        if reader.contains(uri.memberName) { return try read(uri.memberName) }
        if let decoded = uri.percentDecoded, reader.contains(decoded.memberName) { return try read(decoded.memberName) }
        return try read(uri.memberName)
    }
    public func xml(forPart uri: PackURI) throws -> XML.Element { try XML.parse(data(forPart: uri)) }

    /// Materialize an independent editable presentation. Defaults to `.strict`
    /// to preserve eager validation and error timing; pass `.onAccess` to skip
    /// inflating untouched parts until read.
    public func presentation(validation: Validation = .strict) throws -> Presentation {
        try Presentation(data: source, validation: validation, limits: limits)
    }

    public var mainPartURI: PackURI? {
        guard let rel = relationships.first(ofType: RelType.officeDocument, includeExternal: false),
              !rel.isExternal else { return nil }
        let resolved = PackURI.resolve(target: rel.target, relativeTo: "/")
        if reader.contains(resolved.memberName) { return resolved }
        if let decoded = resolved.percentDecoded, reader.contains(decoded.memberName) { return decoded }
        return resolved
    }

    private func unlinkAllNodes() {
        var current = head
        head = nil
        tail = nil
        while let node = current {
            current = node.next
            node.prev = nil
            node.next = nil
        }
    }

    private func remove(_ node: CacheNode) {
        let prev = node.prev
        let next = node.next
        if let prev { prev.next = next } else { head = next }
        if let next { next.prev = prev } else { tail = prev }
        node.prev = nil
        node.next = nil
    }

    private func appendToTail(_ node: CacheNode) {
        node.prev = tail
        node.next = nil
        if let tail { tail.next = node } else { head = node }
        tail = node
    }

    private func moveToTail(_ node: CacheNode) {
        guard node !== tail else { return }
        remove(node)
        appendToTail(node)
    }

    private func read(_ name: String) throws -> Data {
        if let node = cache[name] {
            hits += 1
            moveToTail(node)
            return node.value
        }
        misses += 1
        let value = try reader.data(forEntry: name)
        if cacheBudget > 0, value.count <= cacheBudget {
            while retained + value.count > cacheBudget || cache.count >= Self.maxCachedEntries,
                  let oldest = head {
                remove(oldest)
                if let removed = cache.removeValue(forKey: oldest.key) {
                    retained -= removed.value.count
                }
            }
            let node = CacheNode(key: name, value: value)
            cache[name] = node
            appendToTail(node)
            retained += value.count
        }
        return value
    }
}
