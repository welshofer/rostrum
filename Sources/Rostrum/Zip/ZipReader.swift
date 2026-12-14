import Foundation

/// A minimal zip archive reader sufficient for every real-world .pptx file.
///
/// Implementation notes for the implementer:
/// - Locate the EOCD record by scanning backwards from the end of the file for
///   signature 0x06054b50 (the trailing comment can be up to 65535 bytes; scan
///   at most that far). Truncated/absent EOCD → `RostrumError.zipCorrupt`.
/// - Parse the central directory for the authoritative entry list. Central
///   directory sizes/CRCs are authoritative even when the writer used streaming
///   mode (general-purpose bit 3) and the local header holds zeros.
/// - To read an entry's bytes, seek to its local header and use the *local
///   header's own* name/extra lengths to find the data start (they can differ
///   from the central directory's).
/// - Supported methods: 0 (STORED) and 8 (DEFLATE, via `Inflate`). Anything else
///   → `RostrumError.zipUnsupported`. Encrypted entries (bit 0) → unsupported.
/// - Zip64: entry count, sizes, offsets, and disk numbers are supported via the
///   Zip64 EOCD record (0x06064b50), Zip64 EOCD locator (0x07064b50), and
///   per-entry Zip64 Extended Information extra field (0x0001, APPNOTE 4.5.3).
///   A 0xFFFF count in the classic EOCD sends us to the zip64 EOCD record only
///   when a locator precedes the EOCD — 0xFFFF alone is a legal literal
///   (APPNOTE 4.4.1.4).
/// - Verify the CRC-32 of every decoded entry against the central directory and
///   throw `zipCorrupt` on mismatch.
/// - Duplicate entry names: last one wins (matches other tooling).
public struct ZipReader {

    /// Ceilings a caller can put on an archive somebody else wrote.
    ///
    /// Every entry is already bounded by its own declared uncompressed size:
    /// `Inflate` refuses the write that would pass it, and `data(forEntry:)`
    /// rejects a stream that decoded to anything else. What no per-entry bound
    /// can see is the *sum*. A few kilobytes of archive can declare thousands of
    /// entries that each expand to gigabytes, and opening a package decodes
    /// every one — amplification across entries rather than within one.
    ///
    /// Because the per-entry bound holds, one decode of each resolvable name —
    /// a single pass over `entryNames`/`allEntries`, which is what opening a
    /// package does — produces exactly the sum of their declared sizes, and the
    /// central directory states all of them before a byte is inflated. So the
    /// ceiling is checked up front rather than accumulated as entries decode:
    /// an over-budget archive costs no decompression at all, and the verdict
    /// cannot depend on which entries a caller reads, or in what order.
    ///
    /// Read what this bounds precisely, because three plausible readings are wrong:
    ///
    /// - It bounds bytes **produced**, not **work done**. Decoding costs
    ///   `compressedSize` per name — copied, copied again, then scanned —
    ///   and an entry can declare it produces nothing while costing megabytes.
    ///   Work is bounded instead by a structural check in `init`: the entries'
    ///   compressed sizes must sum to no more than the archive, which no
    ///   well-formed archive violates and which holds under `.unlimited` too.
    /// - Neither bound covers a caller who fetches the **same name twice**.
    ///   Both are per resolvable name, once. `centralDirectoryRecords` will
    ///   hand back one record per shadow, so looping *that* and fetching by
    ///   name decodes the survivor once per shadow; loop `allEntries` instead.
    /// - It bounds **decoded output**, not **peak memory**, and the gap is not
    ///   small. DEFLATE expands by at most 1032:1 against this decoder (one bit
    ///   per symbol, 258 bytes per match), so an archive passing the structural
    ///   check can still decode to ~1032x its own size. While `OPCPackage.read`
    ///   verifies clean DEFLATE parts through a fixed sliding window without
    ///   materializing them at open, callers that materialize every part's
    ///   `blob` or `dom()` still retain the sum of those decoded parts. Within
    ///   a single materialized entry the decoder briefly holds its output
    ///   buffer and the `Data` copy of the result.
    ///
    /// And it bounds *declared* size, which is the conservative direction: an
    /// archive that declares far more than it would really produce is refused.
    /// That is what a budget means; the alternative is doing the work to find out.
    ///
    /// The default is `.default` — a 4 GiB budget far past any real deck, so
    /// untrusted input is bounded out of the box. Pass `.unlimited` explicitly
    /// for archives you already trust, or a tighter budget for hostile ones.
    public struct Limits: Sendable, Equatable {
        /// Maximum total uncompressed bytes the archive may declare across the
        /// entries a name resolves to. `nil` means no ceiling. Never negative:
        /// a negative ceiling is clamped to zero on the way in, so the number
        /// enforced is always the number a rejection reports.
        ///
        /// Zero admits only an archive that declares nothing, which is exactly
        /// what it can produce.
        public var totalUncompressedBytes: Int? {
            didSet { totalUncompressedBytes = totalUncompressedBytes.map { Swift.max(0, $0) } }
        }

        public init(totalUncompressedBytes: Int? = nil) {
            // A budget computed as `available - alreadyUsed` can go negative;
            // clamping here keeps the comparison and the error message from
            // disagreeing about which number is in force.
            self.totalUncompressedBytes = totalUncompressedBytes.map { Swift.max(0, $0) }
        }

        /// No ceiling. Opt in for archives you generated yourself or already
        /// trust; everything else should keep a budget.
        public static let unlimited = Limits()

        /// The default budget: 4 GiB of declared uncompressed bytes. Far past
        /// any real deck — a media-heavy hundred-slide presentation is a few
        /// hundred MB unpacked — while a crafted archive can no longer ask a
        /// default-configured reader for unbounded output. Pass `.unlimited`
        /// explicitly to restore the old behaviour.
        public static let `default` = Limits(totalUncompressedBytes: 4 << 30)
    }
    public struct Entry: Sendable {
        public let name: String
        /// 0 = stored, 8 = deflate.
        public let method: UInt16
        public let compressedSize: Int
        public let uncompressedSize: Int
        public let crc32: UInt32
        /// Offset of the entry's *local file header* from the start of the archive.
        public let localHeaderOffset: Int
    }

    private static let eocdSignature: UInt32 = 0x0605_4B50
    private static let centralSignature: UInt32 = 0x0201_4B50
    private static let localSignature: UInt32 = 0x0403_4B50

    private let archive: Data
    private let entries: [Entry]
    /// General-purpose bit flags per entry, parallel to `entries`.
    private let entryFlags: [UInt16]
    /// Entry index by name; for duplicate names the last one wins.
    private let indexByName: [String: Int]
    /// Indices of the entries a name resolves to, ascending. Every entry that
    /// is not in here is shadowed by a later one with the same name and can
    /// never be decoded, so it costs nothing and is charged nothing.
    private let reachable: [Int]

    /// Total uncompressed bytes declared across the entries a name resolves to
    /// — the same set as `entryNames` and `allEntries`, not every
    /// central-directory record. This is the ceiling on what decoding the whole
    /// archive can produce, since each entry is bounded by its own declared
    /// size and a shadowed record can never be fetched.
    ///
    /// `UInt64` rather than `Int` because the value is derived from a file
    /// somebody else wrote and can legally reach ~2.8e14 — narrowing it would
    /// be a trapping conversion on exactly the input this guard exists for.
    public let declaredUncompressedSize: UInt64

    /// Parses the EOCD + central directory eagerly; entry data is decoded lazily.
    ///
    /// - Throws: `RostrumError.readBudgetExceeded` when the archive declares
    ///   more uncompressed bytes than `limits` allows; `RostrumError.zipCorrupt`
    ///   for a malformed archive — no end-of-central-directory record, a
    ///   truncated or mis-signed central directory, a missing or truncated
    ///   Zip64 record or `0x0001` extra field, or entries claiming more
    ///   compressed bytes in total than the archive contains; and
    ///   `RostrumError.zipUnsupported` for multi-disk archives.
    ///   Zip64 entry counts, sizes, and offsets read normally.
    ///   All of them fire before anything is inflated.
    public init(data: Data, limits: Limits = .default) throws {
        let bytes = data.startIndex == 0 ? data : Data(data)
        let size = bytes.count
        guard size >= 22 else {
            throw RostrumError.zipCorrupt("file too small to contain an end-of-central-directory record (\(size) bytes)")
        }

        // Scan backwards for the EOCD signature; the trailing comment can push
        // it up to 65535 bytes from the end. Validate each candidate so that a
        // spurious signature inside the comment is not mistaken for the record.
        var eocd = -1
        /// Where the zip64 EOCD record starts, or -1 if this is not a zip64
        /// archive. Decided ONCE, by the scan that validated it, and used by
        /// the count read below. The first cut decided it twice — the scan
        /// checked a signature at `cdEnd`, and the count read separately probed
        /// 20 bytes before the EOCD and then trusted the offset the locator
        /// claimed. Two determinations that can disagree: a legal
        /// 65535-entry archive whose directory bytes happen to look like a
        /// locator took the zip64 path and was rejected, and a hostile locator
        /// could aim the count read anywhere in the file.
        var zip64EOCD = -1
        var resolvedCDOffset = 0
        var resolvedCDEnd = 0
        let lowestCandidate = max(0, size - 22 - 65535)
        var candidate = size - 22
        scan: while candidate >= lowestCandidate {
            if Self.u32(bytes, candidate) == Self.eocdSignature {
                let commentLength = Self.u16(bytes, candidate + 20)
                if candidate + 22 + commentLength == size {
                    let cdSize = Self.u32(bytes, candidate + 12)
                    let cdOffset = Self.u32(bytes, candidate + 16)
                    if cdSize == 0xFFFF_FFFF || cdOffset == 0xFFFF_FFFF {
                        if let z64 = Self.resolveZip64SentinelEOCD(
                            bytes: bytes, candidate: candidate, rawCDSize: cdSize, rawCDOffset: cdOffset
                        ) {
                            eocd = candidate
                            zip64EOCD = z64.record
                            resolvedCDOffset = z64.cdOffset
                            resolvedCDEnd = z64.record
                            break scan
                        }
                        candidate -= 1
                        continue
                    }
                    // The central directory must end where the EOCD begins —
                    // or, in a zip64 archive, exactly 76 bytes earlier, with
                    // the zip64 EOCD record (56) and its locator (20) filling
                    // the gap. Requiring adjacency outright rejected every
                    // zip64 archive, including the ones `ZipWriter` now emits.
                    //
                    // The gap is pinned to that exact size AND both signatures,
                    // not merely allowed to be non-zero: this test is what
                    // stops a stray signature inside a comment from being taken
                    // for the real record.
                    let cdEnd = Int(cdOffset) + Int(cdSize)
                    let adjacent = cdEnd == candidate
                    var record = -1
                    // The gap must be filled exactly by the zip64 EOCD record
                    // followed by its 20-byte locator. The record's LENGTH comes
                    // from its own size field (12 + value) rather than the
                    // 56-byte minimum, so a record carrying an extensible data
                    // sector — legal, and larger — is read rather than refused.
                    if cdEnd >= 0, candidate - cdEnd >= 76, cdEnd + 56 <= size,
                       Self.u32(bytes, cdEnd) == 0x0606_4B50,
                       Self.u32(bytes, candidate - 20) == 0x0706_4B50 {
                        let declared = Self.u64(bytes, cdEnd + 4)
                        let room = UInt64(candidate - 20 - cdEnd - 12)
                        if declared >= 44, declared <= room,
                           cdEnd + 12 + Int(declared) == candidate - 20 {
                            record = cdEnd
                        }
                    }
                    if adjacent || record >= 0 {
                        eocd = candidate
                        zip64EOCD = record
                        resolvedCDOffset = Int(cdOffset)
                        resolvedCDEnd = record >= 0 ? record : candidate
                        break scan
                    }
                }
            }
            candidate -= 1
        }
        guard eocd >= 0 else {
            throw RostrumError.zipCorrupt("end-of-central-directory record not found")
        }
        let cdEnd = resolvedCDEnd

        let diskNumber = Self.u16(bytes, eocd + 4)
        let cdStartDisk = Self.u16(bytes, eocd + 6)
        let entriesOnDisk = Self.u16(bytes, eocd + 8)
        let totalEntries = Self.u16(bytes, eocd + 10)
        let cdOffset = resolvedCDOffset
        if zip64EOCD >= 0 {
            guard (diskNumber == 0 || diskNumber == 0xFFFF),
                  (cdStartDisk == 0 || cdStartDisk == 0xFFFF),
                  (totalEntries == 0xFFFF || entriesOnDisk == 0xFFFF || entriesOnDisk == totalEntries) else {
                throw RostrumError.zipUnsupported("multi-disk archive")
            }
        } else {
            guard diskNumber == 0, cdStartDisk == 0, entriesOnDisk == totalEntries else {
                throw RostrumError.zipUnsupported("multi-disk archive")
            }
        }

        // A 0xFFFF count means the real count lives in the zip64 EOCD record —
        // but ONLY when the scan above actually validated one. 0xFFFF on its
        // own is a legal literal (APPNOTE 4.4.1.4), and an archive with exactly
        // 65535 entries carries it with no zip64 structures at all.
        var realTotalEntries = Int(totalEntries)
        let maxDirectoryEntries = max(0, cdEnd - cdOffset) / 46
        if zip64EOCD >= 0 {
            let zip64DiskNumber = Self.u32(bytes, zip64EOCD + 16)
            let zip64CDStartDisk = Self.u32(bytes, zip64EOCD + 20)
            let locator = eocd - 20
            let locatorDisk = Self.u32(bytes, locator + 4)
            let locatorTotalDisks = Self.u32(bytes, locator + 16)
            guard zip64DiskNumber == 0, zip64CDStartDisk == 0,
                  locatorDisk == 0, locatorTotalDisks == 1 else {
                throw RostrumError.zipUnsupported("multi-disk archive")
            }
            // Note: the locator's claimed offset (`locator + 8`) is deliberately
            // not followed or required when classic CD fields are non-sentinel —
            // the scan already anchored `zip64EOCD` structurally to `cdEnd`
            // (see `FuzzTests.aForgedZip64RecordCannotDictateTheEntryCount`).
            let zip64CDSize = Self.u64(bytes, zip64EOCD + 40)
            let zip64CDOffset = Self.u64(bytes, zip64EOCD + 48)
            guard zip64CDSize == UInt64(max(0, cdEnd - cdOffset)),
                  zip64CDOffset == UInt64(cdOffset) else {
                throw RostrumError.zipCorrupt("zip64 central directory geometry disagrees with EOCD")
            }
        }
        if (totalEntries == 0xFFFF || entriesOnDisk == 0xFFFF), zip64EOCD >= 0 {
            // The record's position came from the scan, which proved its
            // signature and that it ends exactly where the locator begins. What
            // is still file-derived is the count, and `Int(someUInt64)` is a
            // trapping conversion — bound it before narrowing.
            let onDisk = Self.u64(bytes, zip64EOCD + 24)
            let count = Self.u64(bytes, zip64EOCD + 32)
            // The classic EOCD's own consistency check, which had no twin
            // here. Its own message, not the classic one's: a zip64 record
            // whose two counts disagree is not usefully described as
            // "multi-disk", and a caller reading the error should be pointed at
            // the record that actually contradicted itself.
            guard onDisk == count else {
                throw RostrumError.zipUnsupported(
                    "zip64 record disagrees with itself: \(onDisk) entries on this disk "
                        + "but \(count) in total")
            }
            guard (entriesOnDisk == 0xFFFF || onDisk == UInt64(entriesOnDisk)),
                  (totalEntries == 0xFFFF || count == UInt64(totalEntries)) else {
                throw RostrumError.zipCorrupt("zip64 entry count disagrees with EOCD")
            }
            // The count bounds an allocation and a loop, and it came from the
            // file. One central-directory record is at least 46 bytes, so a
            // count that cannot fit between the directory's start and the EOCD
            // is a lie; refuse before reserving anything. `max(0, ...)` because
            // cdOffset is file-derived too and can exceed eocd, where the
            // subtraction goes negative and the conversion would trap.
            guard count <= UInt64(maxDirectoryEntries) else {
                throw RostrumError.zipCorrupt(
                    "zip64 record claims \(count) entries, more than the central directory holds")
            }
            realTotalEntries = Int(count)
        } else if realTotalEntries > maxDirectoryEntries {
            throw RostrumError.zipCorrupt(
                "end-of-central-directory claims \(realTotalEntries) entries, more than the central directory holds")
        } else if zip64EOCD >= 0 {
            let onDisk = Self.u64(bytes, zip64EOCD + 24)
            let count = Self.u64(bytes, zip64EOCD + 32)
            guard onDisk == count else {
                throw RostrumError.zipUnsupported(
                    "zip64 record disagrees with itself: \(onDisk) entries on this disk "
                        + "but \(count) in total")
            }
            guard count == UInt64(realTotalEntries) else {
                throw RostrumError.zipCorrupt("zip64 entry count disagrees with EOCD")
            }
        }

        var entries: [Entry] = []
        var entryFlags: [UInt16] = []
        var indexByName: [String: Int] = [:]
        /// The raw byte ranges each decoded name came from, so a collision between
        /// two DIFFERENT byte sequences can be told from an honest duplicate without
        /// allocating a `[UInt8]` copy per entry.
        var rawNameRanges: [(start: Int, count: Int)] = []
        var hasDuplicates = false
        entries.reserveCapacity(realTotalEntries)
        entryFlags.reserveCapacity(realTotalEntries)
        indexByName.reserveCapacity(realTotalEntries)
        rawNameRanges.reserveCapacity(realTotalEntries)

        var offset = cdOffset
        for _ in 0..<realTotalEntries {
            guard offset + 46 <= cdEnd else {
                throw RostrumError.zipCorrupt("truncated central directory")
            }
            guard Self.u32(bytes, offset) == Self.centralSignature else {
                throw RostrumError.zipCorrupt("bad central directory header signature at offset \(offset)")
            }
            let flags = UInt16(Self.u16(bytes, offset + 8))
            let method = UInt16(Self.u16(bytes, offset + 10))
            let crc = Self.u32(bytes, offset + 16)
            let rawCompressedSize = Self.u32(bytes, offset + 20)
            let rawUncompressedSize = Self.u32(bytes, offset + 24)
            let nameLength = Self.u16(bytes, offset + 28)
            let extraLength = Self.u16(bytes, offset + 30)
            let commentLength = Self.u16(bytes, offset + 32)
            let rawDiskStart = Self.u16(bytes, offset + 34)
            let rawLocalHeaderOffset = Self.u32(bytes, offset + 42)

            let entryEnd = offset + 46 + nameLength + extraLength + commentLength
            guard entryEnd <= cdEnd else {
                throw RostrumError.zipCorrupt("truncated central directory entry")
            }

            let resolved = try Self.resolveEntryGeometry(
                bytes: bytes,
                extraStart: offset + 46 + nameLength,
                extraLength: extraLength,
                rawCompressedSize: rawCompressedSize,
                rawUncompressedSize: rawUncompressedSize,
                rawLocalHeaderOffset: rawLocalHeaderOffset,
                rawDiskStart: rawDiskStart
            )

            let nameStart = offset + 46
            let name = Self.decodeName(in: bytes, start: nameStart, count: nameLength, flags: flags)
            // Member names are BYTES; `indexByName` keys them by Swift String,
            // and Swift compares strings by canonical equivalence. Two records
            // whose names differ as bytes can therefore be `==` as Strings —
            // via Unicode normalisation (NFC vs NFD), or because `decodeName`
            // maps both UTF-8 and CP437 onto one String namespace. Last-wins
            // would silently drop one part and serve the other's bytes under
            // its name, with no error at any layer.
            //
            // Genuine duplicates — the same bytes twice — stay last-wins, which
            // is what other tooling does and what this type documents.
            if let previous = indexByName[name] {
                let prevRange = rawNameRanges[previous]
                if prevRange.count != nameLength
                    || bytes[prevRange.start..<(prevRange.start + prevRange.count)]
                        != bytes[nameStart..<(nameStart + nameLength)] {
                    throw RostrumError.zipCorrupt(
                        "entries \(previous) and \(entries.count) have different names that decode "
                            + "to the same text (\"\(name)\"), so one would silently replace the other")
                }
                hasDuplicates = true
            }
            let entry = Entry(
                name: name,
                method: method,
                compressedSize: resolved.compressedSize,
                uncompressedSize: resolved.uncompressedSize,
                crc32: crc,
                localHeaderOffset: resolved.localHeaderOffset
            )
            indexByName[name] = entries.count
            entries.append(entry)
            entryFlags.append(flags)
            rawNameRanges.append((nameStart, nameLength))
            offset = entryEnd
        }

        let reachable = hasDuplicates ? indexByName.values.sorted() : Array(0..<entries.count)

        // The budget bounds bytes PRODUCED. It does not bound the work of
        // producing them, which is O(compressedSize) per name: the payload
        // slice is copied out of the archive, the decoder copies it again, and
        // the DEFLATE scan walks all of it. Nothing in the central directory
        // forces two records to describe DIFFERENT payload regions —
        // `localHeaderOffset` is per record and never compared against another
        // — so N records with N DISTINCT names can all point at one large
        // payload. Every one of them resolves, so every one is decoded, and
        // each can declare it produces nothing (a run of empty stored blocks
        // decodes to zero bytes with CRC 0), so the budget is charged nothing.
        //
        // A well-formed archive cannot do that: its payloads are disjoint and
        // inside the file, so their compressed sizes sum to less than the file
        // itself. That makes this a structural check on the archive rather than
        // caller policy — it holds under `.unlimited` too, and it bounds a full
        // read's work at O(archive size), which is what the budget was wrongly
        // assumed to give.
        var compressed: UInt64 = 0
        for idx in reachable {
            let (nextCompressed, compOverflow) = compressed.addingReportingOverflow(UInt64(entries[idx].compressedSize))
            if compOverflow || nextCompressed > UInt64(size) {
                throw RostrumError.zipCorrupt(
                    "entries claim \(compOverflow ? UInt64.max : nextCompressed) compressed bytes in a \(size)-byte archive, so "
                        + "their payloads cannot all be distinct")
            }
            compressed = nextCompressed
        }

        // Sum over the entries a name RESOLVES to, not over every record.
        // Duplicate names are last-wins, so a shadowed record can never be
        // decoded: charging for it would reject archives that cost nothing,
        // and — more to the point — the sum has to describe the same set the
        // caller will iterate, or the budget bounds the wrong thing.
        //
        // Zip64 entries can declare 64-bit uncompressed sizes, so accumulate in
        // UInt64 with overflow checking; an overflowing total is structurally
        // unrepresentable and throws `zipCorrupt` rather than retryable
        // `readBudgetExceeded`.
        var declared: UInt64 = 0
        for idx in reachable {
            let (nextDeclared, declOverflow) = declared.addingReportingOverflow(UInt64(entries[idx].uncompressedSize))
            if declOverflow {
                throw RostrumError.zipCorrupt("declared uncompressed total overflows UInt64")
            }
            declared = nextDeclared
        }
        if let ceiling = limits.totalUncompressedBytes {
            // `Limits.init` clamps a negative ceiling to zero, so the number
            // compared is the number reported.
            if declared > UInt64(ceiling) {
                throw RostrumError.readBudgetExceeded(declared: declared, limit: ceiling)
            }
        }
        self.declaredUncompressedSize = declared
        self.reachable = reachable

        self.archive = bytes
        self.entries = entries
        self.entryFlags = entryFlags
        self.indexByName = indexByName
    }

    /// The names a caller can actually resolve, in central-directory order —
    /// one per distinct name.
    ///
    /// Duplicate names are last-wins (see the type documentation), so a name
    /// repeated N times still resolves to exactly one entry. Listing it N times
    /// would invite a caller looping over these names to decode that same entry
    /// N times: the shadowed records need no local header and no payload, only
    /// their 46-byte central-directory record, so a few megabytes of archive
    /// could buy tens of thousands of full decompressions. That is unbounded
    /// work behind a bounded `Limits` budget, which accounts per entry.
    public var entryNames: [String] {
        reachable.map { entries[$0].name }
    }

    /// The entries a name resolves to, in central-directory order — exposes
    /// each entry's compression `method`, sizes, and CRC for callers inspecting
    /// an archive. One per distinct name, matching `entryNames` position for
    /// position, and its `uncompressedSize`s sum to `declaredUncompressedSize`.
    ///
    /// Shadowed records are excluded for the same reason `entryNames` excludes
    /// them: a caller looping over these and fetching by name would otherwise
    /// decode one entry once per record that shares its name. Use
    /// `centralDirectoryRecords` to see the raw list.
    public var allEntries: [Entry] {
        reachable.map { entries[$0] }
    }

    /// Every central-directory record, in file order, including ones shadowed
    /// by a later record with the same name.
    ///
    /// For inspecting an archive's structure, not for reading it: a shadowed
    /// record cannot be fetched — `data(forEntry:)` resolves by name, and the
    /// last record with a name wins — so fetching one by name returns a
    /// different record's bytes. `allEntries` is what a reader wants.
    public var centralDirectoryRecords: [Entry] {
        entries
    }

    public func contains(_ name: String) -> Bool {
        indexByName[name] != nil
    }

    /// Decode and CRC-verify one entry.
    public func data(forEntry name: String) throws -> Data {
        try entryPayload(forEntry: name).decoded
    }

    /// Extract an entry's raw compressed payload slice after validating its
    /// local header and non-encrypted flag, without running `Inflate` or `CRC32`.
    func rawEntryPayload(forEntry name: String) throws -> (raw: Data, entry: Entry) {
        guard let index = indexByName[name] else {
            throw RostrumError.partMissing(name)
        }
        let entry = entries[index]
        let flags = entryFlags[index]

        if flags & 0x0001 != 0 {
            throw RostrumError.zipUnsupported("encrypted entry \"\(name)\"")
        }

        // Seek to the local header; its own name/extra lengths (which can differ
        // from the central directory's) locate the start of the entry data.
        let local = entry.localHeaderOffset
        guard local >= 0, local <= archive.count - 30 else {
            throw RostrumError.zipCorrupt("local file header out of range for \"\(name)\"")
        }
        guard Self.u32(archive, local) == Self.localSignature else {
            throw RostrumError.zipCorrupt("bad local file header signature for \"\(name)\"")
        }
        let nameLength = Self.u16(archive, local + 26)
        let extraLength = Self.u16(archive, local + 28)
        let (dataStart, startOverflow) = local.addingReportingOverflow(30 + nameLength + extraLength)
        guard !startOverflow, dataStart >= 0,
              entry.compressedSize >= 0,
              dataStart <= archive.count - entry.compressedSize else {
            throw RostrumError.zipCorrupt("entry data out of range for \"\(name)\"")
        }
        let raw = archive[dataStart..<dataStart + entry.compressedSize]
        return (raw: raw, entry: entry)
    }

    /// Validate an entry's stream, uncompressed length, and CRC-32 without
    /// allocating or retaining an uncompressed buffer for DEFLATE entries.
    func verifiedRawPayload(forEntry name: String) throws -> (raw: Data, entry: Entry) {
        let (raw, entry) = try rawEntryPayload(forEntry: name)
        switch entry.method {
        case 0:
            guard entry.compressedSize == entry.uncompressedSize else {
                throw RostrumError.zipCorrupt(
                    "stored entry \"\(name)\" has mismatched sizes (\(entry.compressedSize) vs \(entry.uncompressedSize))")
            }
            guard CRC32.checksum(raw) == entry.crc32 else {
                throw RostrumError.zipCorrupt("CRC-32 mismatch for entry \"\(name)\"")
            }
        case 8:
            let verified: (size: Int, crc32: UInt32)
            do {
                verified = try Inflate.verify(raw, expectedOutputSize: entry.uncompressedSize)
            } catch let error as RostrumError {
                if case .deflateCorrupt(let message) = error {
                    throw RostrumError.zipCorrupt("entry \"\(name)\": corrupt DEFLATE stream: \(message)")
                }
                throw error
            }
            guard verified.size == entry.uncompressedSize else {
                throw RostrumError.zipCorrupt(
                    "entry \"\(name)\" decoded to \(verified.size) bytes, expected \(entry.uncompressedSize)")
            }
            guard verified.crc32 == entry.crc32 else {
                throw RostrumError.zipCorrupt("CRC-32 mismatch for entry \"\(name)\"")
            }
        default:
            throw RostrumError.zipUnsupported("compression method \(entry.method) for \"\(name)\"")
        }
        return (raw: raw, entry: entry)
    }

    /// Decode and CRC-verify a previously extracted `(raw, entry)` pair.
    static func decodePayload(raw: Data, entry: Entry) throws -> Data {
        let name = entry.name
        let decoded: Data
        switch entry.method {
        case 0:
            guard entry.compressedSize == entry.uncompressedSize else {
                throw RostrumError.zipCorrupt(
                    "stored entry \"\(name)\" has mismatched sizes (\(entry.compressedSize) vs \(entry.uncompressedSize))")
            }
            decoded = raw.startIndex == 0 ? raw : Data(raw)
        case 8:
            do {
                decoded = try Inflate.inflate(raw, expectedOutputSize: entry.uncompressedSize)
            } catch let error as RostrumError {
                if case .deflateCorrupt(let message) = error {
                    throw RostrumError.zipCorrupt("entry \"\(name)\": corrupt DEFLATE stream: \(message)")
                }
                throw error
            }
        default:
            throw RostrumError.zipUnsupported("compression method \(entry.method) for \"\(name)\"")
        }

        guard decoded.count == entry.uncompressedSize else {
            throw RostrumError.zipCorrupt(
                "entry \"\(name)\" decoded to \(decoded.count) bytes, expected \(entry.uncompressedSize)")
        }
        let actualCRC = entry.method == 0 ? CRC32.checksum(raw) : CRC32.checksum(decoded)
        guard actualCRC == entry.crc32 else {
            throw RostrumError.zipCorrupt("CRC-32 mismatch for entry \"\(name)\"")
        }
        return decoded
    }

    /// Decode and CRC-verify one entry, returning both the uncompressed bytes
    /// and the raw archive payload metadata.
    func entryPayload(forEntry name: String) throws -> (decoded: Data, raw: Data, entry: Entry) {
        let (raw, entry) = try rawEntryPayload(forEntry: name)
        let decoded = try Self.decodePayload(raw: raw, entry: entry)
        return (decoded: decoded, raw: raw, entry: entry)
    }

    // MARK: - Zip64 resolution helpers

    private static func resolveZip64SentinelEOCD(
        bytes: Data, candidate: Int, rawCDSize: UInt32, rawCDOffset: UInt32
    ) -> (record: Int, cdOffset: Int)? {
        guard candidate >= 20, Self.u32(bytes, candidate - 20) == 0x0706_4B50 else { return nil }
        let locatorOffset = Self.u64(bytes, candidate - 20 + 8)
        let maxRecordStart = candidate - 20 - 56
        guard maxRecordStart >= 0, locatorOffset <= UInt64(maxRecordStart) else { return nil }
        let z64 = Int(locatorOffset)
        guard Self.u32(bytes, z64) == 0x0606_4B50 else { return nil }
        let declared = Self.u64(bytes, z64 + 4)
        let room = UInt64(candidate - 20 - z64 - 12)
        guard declared >= 44, declared <= room, z64 + 12 + Int(declared) == candidate - 20 else { return nil }
        let z64CDSize = Self.u64(bytes, z64 + 40)
        let z64CDOffset = Self.u64(bytes, z64 + 48)
        let (z64End, overflow) = z64CDOffset.addingReportingOverflow(z64CDSize)
        guard !overflow, z64End == UInt64(z64) else { return nil }
        guard rawCDSize == 0xFFFF_FFFF || z64CDSize == UInt64(rawCDSize),
              rawCDOffset == 0xFFFF_FFFF || z64CDOffset == UInt64(rawCDOffset) else { return nil }
        return (record: z64, cdOffset: Int(z64CDOffset))
    }

    private static func resolveEntryGeometry(
        bytes: Data, extraStart: Int, extraLength: Int,
        rawCompressedSize: UInt32, rawUncompressedSize: UInt32,
        rawLocalHeaderOffset: UInt32, rawDiskStart: Int
    ) throws -> (compressedSize: Int, uncompressedSize: Int, localHeaderOffset: Int) {
        var comp64 = UInt64(rawCompressedSize)
        var uncomp64 = UInt64(rawUncompressedSize)
        var localOff64 = UInt64(rawLocalHeaderOffset)
        var diskStart32 = UInt32(rawDiskStart)
        if rawUncompressedSize == 0xFFFF_FFFF || rawCompressedSize == 0xFFFF_FFFF
            || rawLocalHeaderOffset == 0xFFFF_FFFF || rawDiskStart == 0xFFFF {
            let extraEnd = extraStart + extraLength
            var found = false
            var ep = extraStart
            while ep + 4 <= extraEnd {
                let headerID = Self.u16(bytes, ep)
                let dataSize = Self.u16(bytes, ep + 2)
                ep += 4
                guard ep + dataSize <= extraEnd else {
                    if headerID == 0x0001 {
                        throw RostrumError.zipCorrupt("truncated zip64 extra field in central directory")
                    }
                    break
                }
                if headerID == 0x0001 {
                    var fp = ep
                    let fieldEnd = ep + dataSize
                    if rawUncompressedSize == 0xFFFF_FFFF {
                        guard fp + 8 <= fieldEnd else { throw RostrumError.zipCorrupt("truncated zip64 extra field") }
                        uncomp64 = Self.u64(bytes, fp); fp += 8
                    }
                    if rawCompressedSize == 0xFFFF_FFFF {
                        guard fp + 8 <= fieldEnd else { throw RostrumError.zipCorrupt("truncated zip64 extra field") }
                        comp64 = Self.u64(bytes, fp); fp += 8
                    }
                    if rawLocalHeaderOffset == 0xFFFF_FFFF {
                        guard fp + 8 <= fieldEnd else { throw RostrumError.zipCorrupt("truncated zip64 extra field") }
                        localOff64 = Self.u64(bytes, fp); fp += 8
                    }
                    if rawDiskStart == 0xFFFF {
                        guard fp + 4 <= fieldEnd else { throw RostrumError.zipCorrupt("truncated zip64 extra field") }
                        diskStart32 = Self.u32(bytes, fp); fp += 4
                    }
                    found = true
                    break
                }
                ep += dataSize
            }
            guard found else {
                throw RostrumError.zipCorrupt("zip64 sentinel in central directory entry missing 0x0001 extra field")
            }
        }
        guard diskStart32 == 0 else { throw RostrumError.zipUnsupported("multi-disk archive") }
        guard let uncompressedSize = Int(exactly: uncomp64),
              let compressedSize = Int(exactly: comp64),
              let localHeaderOffset = Int(exactly: localOff64) else {
            throw RostrumError.zipCorrupt("zip64 entry field exceeds platform Int range")
        }
        return (compressedSize, uncompressedSize, localHeaderOffset)
    }

    // MARK: - Entry-name decoding

    /// Decode an entry name per APPNOTE Appendix D: bit 11 of the
    /// general-purpose flags means UTF-8; otherwise the name is nominally IBM
    /// CP437. Many modern tools write UTF-8 bytes without setting bit 11, so
    /// for the flag-clear case we accept valid UTF-8 first (ASCII is identical
    /// in both encodings) and fall back to the CP437 table only for byte
    /// sequences that are not valid UTF-8.
    private static func decodeName(in data: Data, start: Int, count: Int, flags: UInt16) -> String {
        guard count > 0 else { return "" }
        return data.withUnsafeBytes { raw in
            let base = raw.baseAddress!.assumingMemoryBound(to: UInt8.self) + start
            let buffer = UnsafeBufferPointer(start: base, count: count)
            if flags & 0x0800 != 0 { return String(decoding: buffer, as: UTF8.self) }
            var asciiOnly = true
            for i in 0..<count where base[i] >= 0x80 { asciiOnly = false; break }
            if asciiOnly { return String(decoding: buffer, as: UTF8.self) }
            if let utf8 = String(bytes: buffer, encoding: .utf8) { return utf8 }
            var scalars = String.UnicodeScalarView()
            scalars.reserveCapacity(count)
            for i in 0..<count {
                let byte = base[i]
                scalars.append(byte < 0x80 ? Unicode.Scalar(byte) : Self.cp437HighHalf[Int(byte) - 0x80])
            }
            return String(scalars)
        }
    }

    /// CP437 code points 0x80–0xFF.
    private static let cp437HighHalf: [Unicode.Scalar] = Array(
        "ÇüéâäàåçêëèïîìÄÅÉæÆôöòûùÿÖÜ¢£¥₧ƒáíóúñÑªº¿⌐¬½¼¡«»░▒▓│┤╡╢╖╕╣║╗╝╜╛┐└┴┬├─┼╞╟╚╔╩╦╠═╬╧╨╤╥╙╘╒╓╫╪┘┌█▄▌▐▀αßΓπΣσµτΦΘΩδ∞φε∩≡±≥≤⌠⌡÷≈°∙·√ⁿ²■\u{00A0}".unicodeScalars)

    // MARK: - Little-endian readers

    private static func u16(_ bytes: Data, _ offset: Int) -> Int {
        Int(bytes[offset]) | Int(bytes[offset + 1]) << 8
    }

    private static func u64(_ bytes: Data, _ offset: Int) -> UInt64 {
        var value: UInt64 = 0
        for i in 0..<8 { value |= UInt64(bytes[offset + i]) << UInt64(8 * i) }
        return value
    }

    private static func u32(_ bytes: Data, _ offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | UInt32(bytes[offset + 1]) << 8
            | UInt32(bytes[offset + 2]) << 16
            | UInt32(bytes[offset + 3]) << 24
    }
}
