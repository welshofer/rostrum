import Foundation
import Rostrum

/// What a deck's card knows that a directory listing does not.
///
/// Just the slide count now: the cover comes from Quick Look, which has
/// already rendered these files for Finder and cached the result, so nothing
/// here needs to open a presentation to draw one.
public struct DeckCard: Sendable, Equatable, Codable {
    public let slideCount: Int

    public init(slideCount: Int) {
        self.slideCount = slideCount
    }
}

/// Reads `DeckCard`s and remembers them.
///
/// Keyed on path, size and modification date together: a deck rewritten in
/// place gets a new key and is re-read, one that has not changed is never
/// opened twice. The on-disk half survives relaunch, which is what makes a
/// library of ninety-megabyte decks browsable at all.
///
/// An actor because the map is shared by every visible card, and the expensive
/// part must not run on the main actor.
public actor DeckCardIndex {
    public static let shared = DeckCardIndex()

    /// The same ceiling the inspector uses. These are the user's own decks, but
    /// this path opens whatever is sitting in the decks folder.
    static let readLimit = 1 << 30

    private struct InFlightEntry {
        let id: UInt64
        let cacheGeneration: UInt64
        let task: Task<Void, Never>
        var pendingCallers: Set<UInt64>
        var callers: [(id: UInt64, continuation: CheckedContinuation<DeckCard?, Never>)]
    }

    private var memory: [String: DeckCard] = [:]
    private var inFlight: [String: InFlightEntry] = [:]
    private var nextTaskID: UInt64 = 0
    private var nextCallerID: UInt64 = 0
    private var cacheGeneration: UInt64 = 0
    private let directory: URL
    private let fileManager: FileManager
    private let buildCard: @Sendable (URL) async -> DeckCard?

    public init(directory: URL? = nil, fileManager: FileManager = .default) {
        self.init(directory: directory, fileManager: fileManager) { url in
            await Task.detached(priority: .utility) { Self.build(from: url) }.value
        }
    }

    init(directory: URL? = nil,
         fileManager: FileManager = .default,
         build: @escaping @Sendable (URL) async -> DeckCard?) {
        self.fileManager = fileManager
        self.buildCard = build
        if let directory {
            self.directory = directory
        } else {
            let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            self.directory = caches.appendingPathComponent("Lectern/DeckCards", isDirectory: true)
        }
    }

    /// The card for `deck` — memory, then disk, then the file itself.
    ///
    /// Concurrent callers for the same deck share one read rather than each
    /// opening their own copy: a grid scrolled quickly asks for the same card
    /// several times before the first answer lands.
    public func card(for deck: DeckFile) async -> DeckCard? {
        let key = Self.key(for: deck)
        if let cached = memory[key] { return cached }
        if Task.isCancelled { return nil }

        let callerID = nextCallerID
        nextCallerID &+= 1

        let entryID: UInt64
        if var existing = inFlight[key] {
            existing.pendingCallers.insert(callerID)
            inFlight[key] = existing
            entryID = existing.id
        } else {
            let taskID = nextTaskID
            nextTaskID &+= 1
            let gen = cacheGeneration
            let directory = self.directory
            let url = deck.url
            let builder = self.buildCard
            // Reading a card means opening the whole package, and a real library
            // holds ninety-megabyte decks. Twelve visible cards opening at once
            // measured 183s and 2GB peak — eleven times *slower* than doing them
            // one after another, because the machine spent the difference swapping.
            // Register the shared task *before* awaiting the parse gate so
            // concurrent callers for the same deck coalesce even while both
            // slots are busy.
            let task = Task<Void, Never> {
                if !Task.isCancelled, let cached = await Task.detached(priority: .utility, operation: {
                    Self.read(key: key, in: directory)
                }).value {
                    self.finish(key: key, id: taskID, cacheGeneration: gen, value: cached)
                    return
                }
                guard await self.acquire() else {
                    self.abandonUnacquired(key: key, id: taskID)
                    return
                }
                let card = Task.isCancelled ? nil : await builder(url)
                self.release()
                if self.finish(key: key, id: taskID, cacheGeneration: gen, value: card), let card {
                    // Keep the tiny cache write in this actor turn so removeAll
                    // cannot invalidate it between the generation check and write.
                    Self.write(card, key: key, in: directory)
                }
            }
            let created = InFlightEntry(
                id: taskID, cacheGeneration: gen, task: task,
                pendingCallers: [callerID], callers: []
            )
            inFlight[key] = created
            entryID = taskID
        }

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                attachCaller(key: key, entryID: entryID, callerID: callerID, continuation: continuation)
            }
        } onCancel: {
            Task { await self.detachCaller(key: key, entryID: entryID, callerID: callerID) }
        }
    }

    private func attachCaller(key: String, entryID: UInt64, callerID: UInt64,
                              continuation: CheckedContinuation<DeckCard?, Never>) {
        guard var entry = inFlight[key], entry.id == entryID else {
            continuation.resume(returning: Task.isCancelled ? nil : memory[key])
            return
        }
        let wasPending = entry.pendingCallers.remove(callerID) != nil
        if !wasPending || Task.isCancelled {
            if entry.pendingCallers.isEmpty && entry.callers.isEmpty {
                inFlight[key] = nil
                entry.task.cancel()
            } else {
                inFlight[key] = entry
            }
            continuation.resume(returning: nil)
            return
        }
        entry.callers.append((id: callerID, continuation: continuation))
        inFlight[key] = entry
    }

    private func detachCaller(key: String, entryID: UInt64, callerID: UInt64) {
        guard var entry = inFlight[key], entry.id == entryID else { return }
        if entry.pendingCallers.remove(callerID) != nil {
            if entry.pendingCallers.isEmpty && entry.callers.isEmpty {
                inFlight[key] = nil
                entry.task.cancel()
            } else {
                inFlight[key] = entry
            }
            return
        }
        if let index = entry.callers.firstIndex(where: { $0.id == callerID }) {
            let caller = entry.callers.remove(at: index)
            if entry.pendingCallers.isEmpty && entry.callers.isEmpty {
                inFlight[key] = nil
                entry.task.cancel()
            } else {
                inFlight[key] = entry
            }
            caller.continuation.resume(returning: nil)
        }
    }

    private func abandonUnacquired(key: String, id: UInt64) {
        guard let entry = inFlight[key], entry.id == id else { return }
        inFlight[key] = nil
        entry.callers.forEach { $0.continuation.resume(returning: nil) }
    }

    @discardableResult
    private func finish(key: String, id: UInt64, cacheGeneration gen: UInt64, value: DeckCard?) -> Bool {
        let entry: InFlightEntry?
        if inFlight[key]?.id == id {
            entry = inFlight.removeValue(forKey: key)
        } else {
            entry = nil
        }
        let valid = self.cacheGeneration == gen && !Task.isCancelled
        if valid, let value {
            memory[key] = value
        }
        entry?.callers.forEach { $0.continuation.resume(returning: valid ? value : nil) }
        return valid
    }

    // MARK: - Parse gate

    /// How many packages may be open at once. Two rather than one so a small
    /// deck is never stuck behind a large one, and never so many that the
    /// resident set is the bottleneck.
    private static let maxConcurrentParses = 2
    private var activeParses = 0
    private var nextWaiterID: UInt64 = 0
    private var pendingWaiters: Set<UInt64> = []
    private var waiting: [(id: UInt64, continuation: CheckedContinuation<Bool, Never>)] = []

    private func acquire() async -> Bool {
        if Task.isCancelled { return false }
        if activeParses < Self.maxConcurrentParses {
            activeParses += 1
            return true
        }
        let waiterID = nextWaiterID
        nextWaiterID &+= 1
        pendingWaiters.insert(waiterID)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                enqueueWaiter(id: waiterID, continuation: continuation)
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: waiterID) }
        }
    }

    private func enqueueWaiter(id: UInt64, continuation: CheckedContinuation<Bool, Never>) {
        let wasPending = pendingWaiters.remove(id) != nil
        if !wasPending || Task.isCancelled {
            continuation.resume(returning: false)
            return
        }
        if activeParses < Self.maxConcurrentParses {
            activeParses += 1
            continuation.resume(returning: true)
            return
        }
        waiting.append((id, continuation))
    }

    private func cancelWaiter(id: UInt64) {
        if pendingWaiters.remove(id) != nil { return }
        if let index = waiting.firstIndex(where: { $0.id == id }) {
            let waiter = waiting.remove(at: index)
            waiter.continuation.resume(returning: false)
        }
    }

    private func release() {
        if waiting.isEmpty {
            activeParses -= 1
        } else {
            // Hand the slot straight to the next waiter rather than releasing
            // and re-taking it, which would let a newcomer jump the queue.
            waiting.removeFirst().continuation.resume(returning: true)
        }
    }

    /// Forget everything. Cards are derived data; dropping them costs a re-read
    /// and nothing else.
    public func removeAll() {
        cacheGeneration &+= 1
        memory.removeAll()
        let activeEntries = Array(inFlight.values)
        inFlight.removeAll()
        for entry in activeEntries {
            entry.task.cancel()
            entry.callers.forEach { $0.continuation.resume(returning: nil) }
        }
        pendingWaiters.removeAll()
        let queued = waiting
        waiting.removeAll()
        queued.forEach { $0.continuation.resume(returning: false) }
        try? fileManager.removeItem(at: directory)
    }

    // MARK: - Extraction

    /// Slide count without opening the presentation.
    ///
    /// A deck is a zip, and the slide list lives in one small part of it. So
    /// this memory-maps the file (no ninety-megabyte copy), inflates
    /// `ppt/presentation.xml` alone, and counts the entries in `p:sldIdLst`.
    /// Opening the whole package to learn one number is what made a grid of
    /// real decks take three minutes.
    static func build(from url: URL) -> DeckCard? {
        // `.mappedIfSafe` so a 96 MB deck costs address space, not resident
        // memory — the zip reader only touches the directory and one entry.
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), !data.isEmpty,
              let zip = try? ZipReader(data: data,
                                       limits: .init(totalUncompressedBytes: readLimit)),
              let partName = Self.presentationPartName(in: zip),
              let part = try? zip.data(forEntry: partName),
              let root = try? XML.parse(part)
        else { return nil }

        let list = root.childElements.first { Self.localName($0.name) == "sldIdLst" }
        let slideCount = list?.childElements.filter { Self.localName($0.name) == "sldId" }.count ?? 0
        return DeckCard(slideCount: slideCount)
    }

    private static let strictOfficeDocumentRelType =
        "http://purl.oclc.org/ooxml/officeDocument/relationships/officeDocument"

    private static func localName(_ name: String) -> Substring {
        if let colon = name.firstIndex(of: ":") {
            return name[name.index(after: colon)...]
        }
        return name[...]
    }

    private static func percentDecodedMemberName(_ memberName: String) -> String? {
        guard memberName.contains("%") else { return nil }
        var decodedSegments: [String] = []
        for segment in memberName.split(separator: "/", omittingEmptySubsequences: false) {
            guard !segment.isEmpty,
                  let decoded = String(segment).removingPercentEncoding,
                  !decoded.isEmpty,
                  decoded != ".",
                  decoded != "..",
                  !decoded.contains("/") else {
                return nil
            }
            decodedSegments.append(decoded)
        }
        let candidate = decodedSegments.joined(separator: "/")
        return candidate == memberName ? nil : candidate
    }

    private static func asciiLowercased(_ value: String) -> String {
        guard value.utf8.contains(where: { $0 >= 65 && $0 <= 90 }) else { return value }
        return String(decoding: value.utf8.map { ($0 >= 65 && $0 <= 90) ? ($0 + 32) : $0 }, as: UTF8.self)
    }

    /// Resolve the presentation part via package `_rels/.rels` first (ECMA-376
    /// Part 2), falling back to `ppt/presentation.xml` or a suffix scan when
    /// package relationships are absent.
    static func presentationPartName(in zip: ZipReader) -> String? {
        var cachedEntryNames: [String]?
        func entryNames() -> [String] {
            if let cachedEntryNames { return cachedEntryNames }
            let names = zip.entryNames
            cachedEntryNames = names
            return names
        }
        func matchingEntry(_ candidate: String) -> String? {
            if zip.contains(candidate) { return candidate }
            let lower = Self.asciiLowercased(candidate)
            return entryNames().first { Self.asciiLowercased($0) == lower }
        }
        if let relsEntry = matchingEntry(PackURI.packageRels.memberName),
           let relsData = try? zip.data(forEntry: relsEntry),
           let rels = try? Relationships.parse(relsData),
           let rel = rels.first(ofType: RelType.officeDocument, includeExternal: false)
               ?? rels.first(ofType: strictOfficeDocumentRelType, includeExternal: false),
           !rel.isExternal {
            let resolved = PackURI.resolve(target: rel.target, relativeTo: "/")
            if let match = matchingEntry(resolved.memberName) { return match }
            if let decoded = Self.percentDecodedMemberName(resolved.memberName),
               let match = matchingEntry(decoded) {
                return match
            }
        }
        if let match = matchingEntry("ppt/presentation.xml") { return match }
        return entryNames().first {
            let lower = Self.asciiLowercased($0)
            return lower.hasSuffix("/presentation.xml") || lower == "presentation.xml"
        }
    }

    /// Rec. 601 luma — enough to decide which way a label should contrast.
    ///
    /// Public because the cover art has to make the same decision about the
    /// same hex the card was built from, and two implementations of "is this
    /// light" would eventually disagree.
    public static func isLight(_ hex: String) -> Bool {
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return true }
        let r = Double((value >> 16) & 0xFF)
        let g = Double((value >> 8) & 0xFF)
        let b = Double(value & 0xFF)
        return (0.299 * r + 0.587 * g + 0.114 * b) / 255 > 0.55
    }

    // MARK: - Disk

    /// Path, size and modification date together. Any of the three changing
    /// means the card is stale.
    static func key(for deck: DeckFile) -> String {
        let seed = "\(deck.url.path)|\(deck.byteCount)|\(deck.modified.timeIntervalSince1970)"
        return String(fnv1a(seed), radix: 16)
    }

    /// FNV-1a: stable across launches, which `Hasher` deliberately is not.
    static func fnv1a(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x1000_0000_01b3
        }
        return hash
    }

    static func read(key: String, in directory: URL) -> DeckCard? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("\(key).json"))
        else { return nil }
        return try? JSONDecoder().decode(DeckCard.self, from: data)
    }

    static func write(_ card: DeckCard, key: String, in directory: URL) {
        guard let data = try? JSONEncoder().encode(card) else { return }
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: directory.appendingPathComponent("\(key).json"), options: .atomic)
    }
}
