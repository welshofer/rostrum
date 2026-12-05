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

        addFile(name: name, payload: Self.prepare(data: data, compress: compress))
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
        let nameBytes = Data(name.utf8)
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
        var out = Data()

        // Local file headers + data, in insertion order.
        for entry in entries {
            out.appendLE(Self.localHeaderSignature)
            out.appendLE(Self.versionNeeded)
            out.appendLE(Self.generalPurposeFlag)
            out.appendLE(entry.method)
            out.appendLE(Self.dosEpochTime)
            out.appendLE(Self.dosEpochDate)
            out.appendLE(entry.crc)
            out.appendLE(UInt32(entry.payload.count))  // compressed size
            out.appendLE(entry.uncompressedSize)
            out.appendLE(UInt16(entry.nameBytes.count))
            out.appendLE(UInt16(0))  // extra field length
            out.append(entry.nameBytes)
            try write(out)
            out.removeAll(keepingCapacity: true)
            try write(entry.payload)
        }

        // Central directory. Its offset is where the local blocks ended, which
        // `finalize()` bounded and passed in.
        for entry in entries {
            out.appendLE(Self.centralHeaderSignature)
            out.appendLE(Self.versionMadeBy)
            out.appendLE(Self.versionNeeded)
            out.appendLE(Self.generalPurposeFlag)
            out.appendLE(entry.method)
            out.appendLE(Self.dosEpochTime)
            out.appendLE(Self.dosEpochDate)
            out.appendLE(entry.crc)
            out.appendLE(UInt32(entry.payload.count))  // compressed size
            out.appendLE(entry.uncompressedSize)
            out.appendLE(UInt16(entry.nameBytes.count))
            out.appendLE(UInt16(0))  // extra field length
            out.appendLE(UInt16(0))  // file comment length
            out.appendLE(UInt16(0))  // disk number start
            out.appendLE(UInt16(0))  // internal file attributes
            out.appendLE(UInt32(0))  // external file attributes
            out.appendLE(entry.localHeaderOffset)
            out.append(entry.nameBytes)
            try write(out)
            out.removeAll(keepingCapacity: true)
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
        if needsZip64 {
            let zip64EOCDOffset = UInt64(centralDirectoryOffset) + UInt64(centralDirectorySize)
            out.appendLE(Self.zip64EOCDSignature)
            out.appendLE(UInt64(44))                     // size of the rest of this record
            out.appendLE(UInt16(45))                     // version made by
            out.appendLE(UInt16(45))                     // version needed (4.5 = zip64)
            out.appendLE(UInt32(0))                      // this disk
            out.appendLE(UInt32(0))                      // disk with central directory
            out.appendLE(UInt64(entries.count))          // entries on this disk
            out.appendLE(UInt64(entries.count))          // total entries
            out.appendLE(UInt64(centralDirectorySize))
            out.appendLE(UInt64(centralDirectoryOffset))

            out.appendLE(Self.zip64LocatorSignature)
            out.appendLE(UInt32(0))                      // disk with the zip64 EOCD
            out.appendLE(zip64EOCDOffset)
            out.appendLE(UInt32(1))                      // total disks
        }

        // End of central directory record.
        let countField: UInt16 = needsZip64 ? 0xFFFF : UInt16(entries.count)
        out.appendLE(Self.eocdSignature)
        out.appendLE(UInt16(0))  // number of this disk
        out.appendLE(UInt16(0))  // disk where central directory starts
        out.appendLE(countField)  // entries on this disk
        out.appendLE(countField)  // total entries
        out.appendLE(centralDirectorySize)
        out.appendLE(centralDirectoryOffset)
        out.appendLE(UInt16(0))  // comment length

        try write(out)
    }
}

extension Data {
    fileprivate mutating func appendLE(_ value: UInt16) {
        append(UInt8(truncatingIfNeeded: value))
        append(UInt8(truncatingIfNeeded: value >> 8))
    }

    fileprivate mutating func appendLE(_ value: UInt64) {
        for shift in stride(from: 0, through: 56, by: 8) {
            append(UInt8(truncatingIfNeeded: value >> UInt64(shift)))
        }
    }

    fileprivate mutating func appendLE(_ value: UInt32) {
        append(UInt8(truncatingIfNeeded: value))
        append(UInt8(truncatingIfNeeded: value >> 8))
        append(UInt8(truncatingIfNeeded: value >> 16))
        append(UInt8(truncatingIfNeeded: value >> 24))
    }
}
