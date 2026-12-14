import Foundation

/// A minimal, deterministic zip archive writer.
///
/// DEFLATEs each entry when that comes out smaller and stores it otherwise —
/// see `addFile(name:data:compress:)`. STORED entries are legal in .pptx
/// packages too (Office opens them fine), so compression here is a size
/// optimization, not a correctness requirement.
///
/// Implementation notes for the implementer:
/// - Layout: [local file header + data] per entry, then the central directory,
///   then the end-of-central-directory (EOCD) record. All integers little-endian.
/// - Local file header signature 0x04034b50; central dir header 0x02014b50;
///   EOCD 0x06054b50. "version needed to extract" = 20, "version made by" = 20.
/// - General-purpose bit flag: set bit 11 (0x0800, UTF-8 names); never set bit 3
///   (no data descriptors — sizes are known up front).
/// - Determinism is a feature: identical input bytes must produce identical
///   archives. All entries carry the fixed DOS date/time below (the zip epoch),
///   no extra fields, no comments.
/// - Entry names are stored as provided (forward slashes, no leading slash).
/// - Zip64, for the ENTRY COUNT only: past 65535 entries a zip64 EOCD record
///   and locator are emitted and the classic EOCD carries the 0xFFFF sentinel.
///   Emitted only when needed, so smaller archives stay byte-identical.
///   Zip64 SIZES and OFFSETS are NOT implemented — an entry past 0xFFFF_FFFF,
///   or an archive whose central directory starts past it, is still *reported*:
///   `addFile` records the violation and `finalize()` throws
///   `RostrumError.packageInvalid`. Not a precondition, because the parts being
///   written can come from a file somebody else wrote and saving what you just
///   opened must not abort the host. The count is the ceiling a .pptx can
///   plausibly reach and the one this project can prove in CI; the size fields
///   need four gigabytes to exercise, so they stay reported rather than guessed.
public struct ZipWriter {
    /// Fixed DOS date/time stamped on every entry: 1980-01-01 00:00:00 (the DOS epoch).
    /// DOS format: date = ((year-1980)<<9 | month<<5 | day), time = (hour<<11 | minute<<5 | second/2).
    public static let dosEpochDate: UInt16 = 0x0021
    public static let dosEpochTime: UInt16 = 0x0000

    /// One recorded entry, with everything precomputed at `addFile` time.
    private struct Entry {
        let nameBytes: Data
        /// The bytes written into the archive: the original for STORED, or the
        /// DEFLATE stream for method 8.
        let payload: Data
        let method: UInt16
        /// Uncompressed size (payload size equals this only for STORED).
        let uncompressedSize: UInt32
        let crc: UInt32
        let localHeaderOffset: UInt32
    }

    private var entries: [Entry] = []

    /// Byte offset where the next local file header will land
    /// (i.e. total size of all [local header + data] blocks written so far).
    private var nextOffset: UInt64 = 0

    private static let localHeaderSignature: UInt32 = 0x0403_4B50
    private static let centralHeaderSignature: UInt32 = 0x0201_4B50
    private static let eocdSignature: UInt32 = 0x0605_4B50
    private static let zip64EOCDSignature: UInt32 = 0x0606_4B50
    private static let zip64LocatorSignature: UInt32 = 0x0706_4B50
    private static let versionNeeded: UInt16 = 20
    private static let versionMadeBy: UInt16 = 20
    /// Bit 11: UTF-8 file names. Bit 3 (data descriptors) is never set.
    private static let generalPurposeFlag: UInt16 = 0x0800
    /// Compression method 0: STORED. Method 8: DEFLATE.
    private static let methodStored: UInt16 = 0
    private static let methodDeflate: UInt16 = 8

    public init() {}

    /// Append one entry. `name` must use forward slashes and no leading slash
    /// (e.g. "ppt/slides/slide1.xml"). Order of calls is the order in the
    /// archive. When `compress` is true (the default) the entry is DEFLATEd if
    /// that yields a smaller payload, otherwise stored; pass false to skip the
    /// attempt for already-compressed data (PNG/JPEG/nested zips).
    public mutating func addFile(name: String, data: Data, compress: Bool = true) {
        let nameBytes = Data(name.utf8)
        // Record and skip rather than trap. These are the 32-bit fields a
        // non-Zip64 archive has, and every one can be exceeded by a deck that
        // arrived as a file — saving what you just opened must not abort the
        // host. `finalize()` reports it. Returning early also matters because
        // the UInt32 conversions below are themselves trapping.
        if let overflow = Self.entryOverflow(
            nameByteCount: nameBytes.count,
            uncompressedSize: UInt64(data.count),
            compressedSize: 0,
            localHeaderOffset: nextOffset
        ) {
            return note("entry \(name): \(overflow)")
        }

        addFile(name: name, nameBytes: nameBytes, payload: Self.prepare(data: data, compress: compress))
    }

    struct Payload {
        let data: Data
        let method: UInt16
        let size: UInt32
        let crc: UInt32
    }

    static func prepare(data: Data, compress: Bool) -> Payload {
        var method = Self.methodStored
        var payload = data
        if compress, !data.isEmpty {
            let deflated = Deflate.deflate(data)
            if deflated.count < data.count { method = Self.methodDeflate; payload = deflated }
        }
        return Payload(data: payload, method: method, size: UInt32(data.count), crc: CRC32.checksum(data))
    }

    mutating func addFile(name: String, payload: Payload) {
        addFile(name: name, nameBytes: Data(name.utf8), payload: payload)
    }

    private mutating func addFile(name: String, nameBytes: Data, payload: Payload) {
        if let overflow = Self.entryOverflow(
            nameByteCount: nameBytes.count,
            uncompressedSize: UInt64(payload.size),
            compressedSize: UInt64(payload.data.count),
            localHeaderOffset: nextOffset
        ) {
            return note("entry \(name): \(overflow)")
        }
        let entry = Entry(
            nameBytes: nameBytes,
            payload: payload.data,
            method: payload.method,
            uncompressedSize: payload.size,
            crc: payload.crc,
            localHeaderOffset: UInt32(nextOffset)
        )
        entries.append(entry)

        // 30-byte fixed local header + name + payload.
        nextOffset += 30 + UInt64(nameBytes.count) + UInt64(payload.data.count)
    }

    /// The first limit an entry exceeded, if any. `finalize()` throws on it.
    private var violation: String?

    private mutating func note(_ message: String) {
        if violation == nil { violation = message }
    }

    /// Per-entry 16-bit name and 32-bit size/offset ceilings. Strict `< 0xFFFF_FFFF`
    /// because `0xFFFF_FFFF` is the Zip64 sentinel (APPNOTE 4.4.1.4).
    static func entryOverflow(
        nameByteCount: Int,
        uncompressedSize: UInt64,
        compressedSize: UInt64,
        localHeaderOffset: UInt64
    ) -> String? {
        if nameByteCount > 0xFFFF {
            return "an entry name is \(nameByteCount) bytes, over the 65535 name field"
        }
        if uncompressedSize >= 0xFFFF_FFFF {
            return "uncompressed size \(uncompressedSize) is at or over the 4294967295 size field"
        }
        if compressedSize >= 0xFFFF_FFFF {
            return "compressed size \(compressedSize) is at or over the 4294967295 size field"
        }
        if localHeaderOffset >= 0xFFFF_FFFF {
            return "local header offset \(localHeaderOffset) is at or over the 4294967295 offset field"
        }
        return nil
    }

    /// The two ceilings no per-entry check can see, because both are properties
    /// of the finished archive rather than of any one entry. Kept as a pure
    /// function of the numbers so the boundary arithmetic is testable without
    /// allocating four gigabytes.
    ///
    /// `addFile` rejects an entry that would *start* past the 32-bit offset
    /// field, but the last entry accepted can still carry the archive past it:
    /// two 2.5 GB entries both pass that check and end at 5 GB. The central
    /// directory has its own 32-bit size field, reachable with many long names.
    static func archiveOverflow(entriesEnd: UInt64, centralDirectorySize: UInt64) -> String? {
        // `>=`, not `>`: 0xFFFFFFFF is not merely the largest value these
        // fields hold, it is the zip64 SENTINEL for them (APPNOTE 4.4.1.4).
        // Writing it literally, with no zip64 record behind it, hands every
        // conformant reader a pointer to a record that was never emitted. The
        // count is different — 0xFFFF there IS a legal literal, which is why
        // the boundary is inclusive here and exclusive for entries.
        if entriesEnd >= 0xFFFF_FFFF {
            return "the archive's entries end at \(entriesEnd) bytes, at or over "
                + "the 4294967295 central-directory offset field"
        }
        if centralDirectorySize >= 0xFFFF_FFFF {
            return "the central directory is \(centralDirectorySize) bytes, at or over "
                + "the 4294967295 size field"
        }
        return nil
    }

    /// Produce the complete archive bytes (entries + central directory + EOCD).
    ///
    /// - Throws: `RostrumError.packageInvalid` when an entry, or the finished
    ///   archive, reached one of the fixed-width fields zip64 is NOT implemented
    ///   for: the 16-bit entry-NAME length, and the 32-bit entry size,
    ///   local-header offset and central-directory size. The entry COUNT is not
    ///   among them — past 65535 entries a zip64 EOCD record is emitted and the
    ///   archive is written. This is the difference between reporting an
    ///   unimplemented case and aborting the process.
    public func finalize() throws -> Data {
        let layout = try validatedLayout()
        var result = Data()
        if let exactCapacity = Int(exactly: layout.totalSize) {
            result.reserveCapacity(exactCapacity)
        }
        try bytes(centralDirectoryOffset: layout.centralDirectoryOffset,
                  centralDirectorySize: layout.centralDirectorySize) { result.append($0) }
        return result
    }

    /// Write bounded header chunks and existing payloads directly to a sink.
    /// Small headers and payloads are coalesced into a 64 KiB scratch buffer
    /// while larger payloads stream directly without copying.
    /// The caller owns the handle and decides how to publish the completed file.
    public func write(to handle: FileHandle) throws {
        let layout = try validatedLayout()
        let bufferLimit = 64 * 1024
        var buffer = Data()
        let initialCapacity = min(bufferLimit, Int(exactly: layout.totalSize) ?? bufferLimit)
        buffer.reserveCapacity(initialCapacity)
        func flush() throws {
            guard !buffer.isEmpty else { return }
            try handle.write(contentsOf: buffer)
            buffer.removeAll(keepingCapacity: true)
        }
        try bytes(centralDirectoryOffset: layout.centralDirectoryOffset,
                  centralDirectorySize: layout.centralDirectorySize) { chunk in
            guard !chunk.isEmpty else { return }
            if chunk.count >= bufferLimit {
                try flush()
                try handle.write(contentsOf: chunk)
            } else {
                if buffer.count + chunk.count > bufferLimit {
                    try flush()
                }
                buffer.append(chunk)
            }
        }
        try flush()
    }

    private func validatedLayout() throws -> (centralDirectoryOffset: UInt32, centralDirectorySize: UInt32, totalSize: UInt64) {
        if let violation {
            throw RostrumError.packageInvalid("cannot write this archive: \(violation)")
        }
        // 46-byte fixed central header + name, per entry.
        let centralDirectorySize = entries.reduce(UInt64(0)) { $0 + 46 + UInt64($1.nameBytes.count) }
        if let overflow = Self.archiveOverflow(
            entriesEnd: nextOffset, centralDirectorySize: centralDirectorySize) {
            throw RostrumError.packageInvalid("cannot write this archive: \(overflow)")
        }
        let zip64Bytes: UInt64 = entries.count > 0xFFFF ? 76 : 0
        let totalSize = nextOffset + centralDirectorySize + zip64Bytes + 22
        return (UInt32(nextOffset), UInt32(centralDirectorySize), totalSize)
    }

    private func bytes(centralDirectoryOffset: UInt32, centralDirectorySize: UInt32,
                       write: (Data) throws -> Void) throws {
        var headerBytes: [UInt8] = []
        headerBytes.reserveCapacity(128)
        @inline(__always) func u16(_ p: UnsafeMutableRawPointer, _ o: Int, _ v: UInt16) { p.storeBytes(of: v.littleEndian, toByteOffset: o, as: UInt16.self) }
        @inline(__always) func u32(_ p: UnsafeMutableRawPointer, _ o: Int, _ v: UInt32) { p.storeBytes(of: v.littleEndian, toByteOffset: o, as: UInt32.self) }
        @inline(__always) func u64(_ p: UnsafeMutableRawPointer, _ o: Int, _ v: UInt64) { p.storeBytes(of: v.littleEndian, toByteOffset: o, as: UInt64.self) }

        // Local file headers + data, in insertion order.
        var fixedLocal = [UInt8](repeating: 0, count: 30)
        for entry in entries {
            fixedLocal.withUnsafeMutableBytes { buf in
                let p = buf.baseAddress!
                u32(p, 0, Self.localHeaderSignature); u16(p, 4, Self.versionNeeded); u16(p, 6, Self.generalPurposeFlag)
                u16(p, 8, entry.method); u16(p, 10, Self.dosEpochTime); u16(p, 12, Self.dosEpochDate)
                u32(p, 14, entry.crc); u32(p, 18, UInt32(entry.payload.count)); u32(p, 22, entry.uncompressedSize)
                u16(p, 26, UInt16(entry.nameBytes.count)); u16(p, 28, 0)
            }
            headerBytes.removeAll(keepingCapacity: true)
            headerBytes.append(contentsOf: fixedLocal)
            headerBytes.append(contentsOf: entry.nameBytes)
            try write(Data(headerBytes))
            try write(entry.payload)
        }

        // Central directory. Its offset is where the local blocks ended, which
        // `finalize()` bounded and passed in.
        var fixedCentral = [UInt8](repeating: 0, count: 46)
        for entry in entries {
            fixedCentral.withUnsafeMutableBytes { buf in
                let p = buf.baseAddress!
                u32(p, 0, Self.centralHeaderSignature); u16(p, 4, Self.versionMadeBy); u16(p, 6, Self.versionNeeded)
                u16(p, 8, Self.generalPurposeFlag); u16(p, 10, entry.method); u16(p, 12, Self.dosEpochTime)
                u16(p, 14, Self.dosEpochDate); u32(p, 16, entry.crc); u32(p, 20, UInt32(entry.payload.count))
                u32(p, 24, entry.uncompressedSize); u16(p, 28, UInt16(entry.nameBytes.count))
                u16(p, 30, 0); u16(p, 32, 0); u16(p, 34, 0); u16(p, 36, 0); u32(p, 38, 0)
                u32(p, 42, entry.localHeaderOffset)
            }
            headerBytes.removeAll(keepingCapacity: true)
            headerBytes.append(contentsOf: fixedCentral)
            headerBytes.append(contentsOf: entry.nameBytes)
            try write(Data(headerBytes))
        }

        // Zip64, but ONLY for the entry count, and only when it is needed.
        //
        // The 16-bit EOCD count is the one 32-bit-era ceiling an ordinary .pptx
        // can plausibly reach — 65536 tiny parts is a few megabytes — and it is
        // the one this project can actually prove, in CI and against
        // `/usr/bin/unzip`. The 64-bit SIZE and OFFSET fields are a different
        // feature: they need the per-entry extra field, and nothing here can
        // exercise them without writing four gigabytes, so those limits are
        // still reported by `finalize()` rather than supported. Claiming
        // "zip64" for half of it would be the overstatement this codebase keeps
        // having to walk back.
        //
        // Emitted only when the count needs it, so every archive that fit
        // before is byte-identical to what it was — the corpus gate and the
        // determinism gate both depend on that.
        let needsZip64 = entries.count > 0xFFFF
        var tail = [UInt8](repeating: 0, count: needsZip64 ? 98 : 22)
        tail.withUnsafeMutableBytes { buf in
            let p = buf.baseAddress!
            var off = 0
            if needsZip64 {
                let zip64EOCDOffset = UInt64(centralDirectoryOffset) + UInt64(centralDirectorySize)
                u32(p, 0, Self.zip64EOCDSignature); u64(p, 4, 44); u16(p, 12, 45); u16(p, 14, 45)
                u32(p, 16, 0); u32(p, 20, 0); u64(p, 24, UInt64(entries.count)); u64(p, 32, UInt64(entries.count))
                u64(p, 40, UInt64(centralDirectorySize)); u64(p, 48, UInt64(centralDirectoryOffset))
                u32(p, 56, Self.zip64LocatorSignature); u32(p, 60, 0); u64(p, 64, zip64EOCDOffset); u32(p, 72, 1)
                off = 76
            }
            let countField: UInt16 = needsZip64 ? 0xFFFF : UInt16(entries.count)
            u32(p, off, Self.eocdSignature); u16(p, off + 4, 0); u16(p, off + 6, 0)
            u16(p, off + 8, countField); u16(p, off + 10, countField)
            u32(p, off + 12, centralDirectorySize); u32(p, off + 16, centralDirectoryOffset); u16(p, off + 20, 0)
        }
        try write(Data(tail))
    }
}
