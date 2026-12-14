import Foundation
import Testing
@testable import Rostrum

@Suite("Zip64 0x0001 reader interoperability and fast central-directory scan")
struct Zip64ReaderInteroperabilityTests {
    private func le16(_ v: UInt16) -> [UInt8] {
        [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)]
    }

    private func le32(_ v: UInt32) -> [UInt8] {
        [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
    }

    private func le64(_ v: UInt64) -> [UInt8] {
        (0..<8).map { UInt8((v >> UInt64($0 * 8)) & 0xFF) }
    }

    private struct Zip64Spec {
        var useEOCDSizeSentinel = true
        var useEOCDOffsetSentinel = true
        var useEOCDCountSentinel = true
        var useEOCDDiskSentinel = true
        var useEntryUncompSentinel = true
        var useEntryCompSentinel = true
        var useEntryOffsetSentinel = true
        var useEntryDiskSentinel = true
        var prefixExtraField = true
        var entryDiskNumber: UInt32 = 0
        var omitZip64ExtraField = false
        var truncateZip64ExtraField = false
        var trailingComment: [UInt8] = []
        var eocdEntriesOnDiskOverride: UInt16? = nil
        var eocdTotalEntriesOverride: UInt16? = nil
        var extensibleDataSector: [UInt8] = []
        var entryUncompOverride: [Int: UInt64] = [:]
        var classicDiskStartOverride: UInt16? = nil
        var overlongExtraDataSize = false
    }

    /// Build a spec-compliant Zip64 archive (matching Apache POI / .NET ZipArchive /
    /// `zip -fz` / Python `zipfile(force_zip64=True)` layouts) from `(name, payload)` pairs.
    private func buildZip64Archive(
        _ items: [(name: String, data: Data, deflate: Bool)],
        spec: Zip64Spec = Zip64Spec()
    ) -> Data {
        var out: [UInt8] = []
        struct Recorded {
            let name: [UInt8]
            let method: UInt16
            let crc: UInt32
            let compSize: UInt64
            let uncompSize: UInt64
            let localOffset: UInt64
        }
        var records: [Recorded] = []

        for (index, item) in items.enumerated() {
            let localOffset = UInt64(out.count)
            let nameBytes = Array(item.name.utf8)
            let crc = CRC32.checksum(item.data)
            let payload: Data
            let method: UInt16
            if item.deflate && !item.data.isEmpty {
                let d = Deflate.deflate(item.data)
                payload = d
                method = 8
            } else {
                payload = item.data
                method = 0
            }
            let compSize = UInt64(payload.count)
            let uncompSize = spec.entryUncompOverride[index] ?? UInt64(item.data.count)

            // Local file header with Zip64 extra field when sizes use sentinels.
            var localExtra: [UInt8] = []
            if spec.useEntryUncompSentinel || spec.useEntryCompSentinel {
                localExtra += le16(0x0001) + le16(16) + le64(uncompSize) + le64(compSize)
            }
            out += le32(0x0403_4B50)
            out += le16(45) // version needed 4.5
            out += le16(0x0800) // UTF-8
            out += le16(method)
            out += le16(0) + le16(0x21)
            out += le32(crc)
            out += le32(localExtra.isEmpty ? UInt32(compSize) : 0xFFFF_FFFF)
            out += le32(localExtra.isEmpty ? UInt32(uncompSize) : 0xFFFF_FFFF)
            out += le16(UInt16(nameBytes.count))
            out += le16(UInt16(localExtra.count))
            out += nameBytes
            out += localExtra
            out += [UInt8](payload)

            records.append(Recorded(
                name: nameBytes, method: method, crc: crc,
                compSize: compSize, uncompSize: uncompSize, localOffset: localOffset
            ))
        }

        let cdOffset = UInt64(out.count)
        for rec in records {
            var extra: [UInt8] = []
            if spec.prefixExtraField {
                // Preceding UT extended timestamp extra field (0x5455) before 0x0001.
                extra += le16(0x5455) + le16(5) + [0x03, 0x11, 0x22, 0x33, 0x44]
            }
            if !spec.omitZip64ExtraField {
                var z64Body: [UInt8] = []
                if spec.useEntryUncompSentinel { z64Body += le64(rec.uncompSize) }
                if spec.useEntryCompSentinel { z64Body += le64(rec.compSize) }
                if spec.useEntryOffsetSentinel { z64Body += le64(rec.localOffset) }
                if spec.useEntryDiskSentinel { z64Body += le32(spec.entryDiskNumber) }
                if spec.truncateZip64ExtraField && z64Body.count >= 4 {
                    z64Body.removeLast(4)
                }
                if !z64Body.isEmpty {
                    let claimedLen = spec.overlongExtraDataSize ? UInt16(z64Body.count + 8) : UInt16(z64Body.count)
                    extra += le16(0x0001) + le16(claimedLen) + z64Body
                }
            }

            out += le32(0x0201_4B50)
            out += le16(45) // version made by
            out += le16(45) // version needed
            out += le16(0x0800) // UTF-8
            out += le16(rec.method)
            out += le16(0) + le16(0x21)
            out += le32(rec.crc)
            out += le32(spec.useEntryCompSentinel ? 0xFFFF_FFFF : UInt32(rec.compSize))
            out += le32(spec.useEntryUncompSentinel ? 0xFFFF_FFFF : UInt32(rec.uncompSize))
            out += le16(UInt16(rec.name.count))
            out += le16(UInt16(extra.count))
            out += le16(0) // comment length
            out += le16(spec.classicDiskStartOverride ?? (spec.useEntryDiskSentinel ? 0xFFFF : 0))
            out += le16(0) // internal attrs
            out += le32(0) // external attrs
            out += le32(spec.useEntryOffsetSentinel ? 0xFFFF_FFFF : UInt32(rec.localOffset))
            out += rec.name
            out += extra
        }
        let cdSize = UInt64(out.count) - cdOffset

        let z64EOCDOffset = UInt64(out.count)
        out += le32(0x0606_4B50)
        out += le64(UInt64(44 + spec.extensibleDataSector.count))
        out += le16(45) + le16(45)
        out += le32(0) + le32(0)
        out += le64(UInt64(records.count)) + le64(UInt64(records.count))
        out += le64(cdSize) + le64(cdOffset)
        out += spec.extensibleDataSector

        out += le32(0x0706_4B50)
        out += le32(0)
        out += le64(z64EOCDOffset)
        out += le32(1)

        out += le32(0x0605_4B50)
        out += le16(spec.useEOCDDiskSentinel ? 0xFFFF : 0)
        out += le16(spec.useEOCDDiskSentinel ? 0xFFFF : 0)
        out += le16(spec.eocdEntriesOnDiskOverride ?? (spec.useEOCDCountSentinel ? 0xFFFF : UInt16(records.count)))
        out += le16(spec.eocdTotalEntriesOverride ?? (spec.useEOCDCountSentinel ? 0xFFFF : UInt16(records.count)))
        out += le32(spec.useEOCDSizeSentinel ? 0xFFFF_FFFF : UInt32(cdSize))
        out += le32(spec.useEOCDOffsetSentinel ? 0xFFFF_FFFF : UInt32(cdOffset))
        out += le16(UInt16(spec.trailingComment.count))
        out += spec.trailingComment
        return Data(out)
    }

    @Test func zip64PresentationAndSentinelSubsetsOpenCleanly() throws {
        // Repack a full valid PPTX deck using Zip64 EOCD sentinels and 0x0001 entry extra fields.
        let deck = try Presentation()
        try deck.titleSlide("Zip64 Interop", subtitle: "Apache POI / .NET ZipArchive / zip -fz")
        let standardBytes = try deck.serializedData()
        let stdReader = try ZipReader(data: standardBytes)
        let entries = try stdReader.allEntries.map { entry in
            (name: entry.name, data: try stdReader.data(forEntry: entry.name), deflate: entry.method == 8)
        }

        // Full Zip64 sentinels (EOCD size/offset/count/disk + CD uncomp/comp/offset/disk + prefix extra).
        let zip64PPTX = buildZip64Archive(entries, spec: Zip64Spec())
        let reopened = try Presentation(data: zip64PPTX)
        #expect(reopened.slides.count == deck.slides.count)
        let slideText = try reopened.slides[1].shapes.all.compactMap { $0.textFrame?.text }.joined(separator: "\n")
        #expect(slideText.contains("Zip64 Interop"))
        #expect(try reopened.serializedData() == standardBytes)

        // Partial sentinel combinations (APPNOTE 4.5.3 variable-field ordering) + extensible EOCD sector.
        let variants: [Zip64Spec] = [
            Zip64Spec(useEOCDSizeSentinel: true, useEOCDOffsetSentinel: false, useEOCDCountSentinel: false, useEOCDDiskSentinel: false,
                      useEntryUncompSentinel: true, useEntryCompSentinel: false, useEntryOffsetSentinel: false, useEntryDiskSentinel: false,
                      prefixExtraField: false),
            Zip64Spec(useEOCDSizeSentinel: false, useEOCDOffsetSentinel: true, useEOCDCountSentinel: true, useEOCDDiskSentinel: false,
                      useEntryUncompSentinel: false, useEntryCompSentinel: true, useEntryOffsetSentinel: true, useEntryDiskSentinel: false,
                      prefixExtraField: true),
            Zip64Spec(useEOCDSizeSentinel: false, useEOCDOffsetSentinel: false, useEOCDCountSentinel: false, useEOCDDiskSentinel: false,
                      useEntryUncompSentinel: false, useEntryCompSentinel: false, useEntryOffsetSentinel: true, useEntryDiskSentinel: true,
                      prefixExtraField: true),
            Zip64Spec(extensibleDataSector: Array("EXTENSIBLE12".utf8)),
        ]
        for spec in variants {
            let data = buildZip64Archive([
                (name: "a.txt", data: Data(String(repeating: "Zip64 payload ", count: 200).utf8), deflate: true),
                (name: "b.bin", data: Data([0x00, 0x01, 0xFE, 0xFF]), deflate: false),
            ], spec: spec)
            let reader = try ZipReader(data: data)
            #expect(reader.entryNames == ["a.txt", "b.bin"])
            #expect(try reader.data(forEntry: "a.txt") == Data(String(repeating: "Zip64 payload ", count: 200).utf8))
            #expect(try reader.data(forEntry: "b.bin") == Data([0x00, 0x01, 0xFE, 0xFF]))
        }
    }

    @Test func malformedAndMultiDiskZip64SentinelsAreRejectedCleanly() throws {
        let sample = [(name: "x.txt", data: Data("hello".utf8), deflate: false)]
        let twoSample = [
            (name: "a.txt", data: Data("one".utf8), deflate: false),
            (name: "b.txt", data: Data("two".utf8), deflate: false),
        ]

        // Missing 0x0001 extra field for entry sentinel -> zipCorrupt.
        let missingExtra = buildZip64Archive(sample, spec: Zip64Spec(omitZip64ExtraField: true))
        do {
            _ = try ZipReader(data: missingExtra)
            Issue.record("expected zipCorrupt when 0x0001 extra field is missing")
        } catch let error as RostrumError {
            if case .zipCorrupt = error { } else { Issue.record("expected zipCorrupt, got \(error)") }
        }

        // Truncated 0x0001 extra field -> zipCorrupt.
        let truncatedExtra = buildZip64Archive(sample, spec: Zip64Spec(truncateZip64ExtraField: true))
        do {
            _ = try ZipReader(data: truncatedExtra)
            Issue.record("expected zipCorrupt when 0x0001 extra field is truncated")
        } catch let error as RostrumError {
            if case .zipCorrupt = error { } else { Issue.record("expected zipCorrupt, got \(error)") }
        }

        // 0x0001 extra field whose dataSize exceeds extraLength -> zipCorrupt.
        let overlongExtra = buildZip64Archive(sample, spec: Zip64Spec(overlongExtraDataSize: true))
        do {
            _ = try ZipReader(data: overlongExtra)
            Issue.record("expected zipCorrupt when 0x0001 dataSize exceeds extraLength")
        } catch let error as RostrumError {
            if case .zipCorrupt = error { } else { Issue.record("expected zipCorrupt, got \(error)") }
        }

        // Partial classic/Zip64 EOCD entry-count mismatch in both directions -> zipCorrupt.
        for spec in [
            Zip64Spec(eocdEntriesOnDiskOverride: 1, eocdTotalEntriesOverride: 0xFFFF),
            Zip64Spec(eocdEntriesOnDiskOverride: 0xFFFF, eocdTotalEntriesOverride: 1),
        ] {
            let mismatched = buildZip64Archive(twoSample, spec: spec)
            do {
                _ = try ZipReader(data: mismatched)
                Issue.record("expected zipCorrupt for partial classic/Zip64 EOCD count mismatch")
            } catch let error as RostrumError {
                if case .zipCorrupt = error { } else { Issue.record("expected zipCorrupt, got \(error)") }
            }
        }

        // Non-zero entry diskNumberStart in 0x0001 extra field or classic field -> zipUnsupported.
        for spec in [
            Zip64Spec(entryDiskNumber: 1),
            Zip64Spec(useEntryDiskSentinel: false, classicDiskStartOverride: 2),
        ] {
            let multiDiskEntry = buildZip64Archive(sample, spec: spec)
            do {
                _ = try ZipReader(data: multiDiskEntry)
                Issue.record("expected zipUnsupported for multi-disk entry")
            } catch let error as RostrumError {
                if case .zipUnsupported = error { } else { Issue.record("expected zipUnsupported, got \(error)") }
            }
        }
    }

    @Test func zip64LimitsAndShadowedDuplicatesPreserveContracts() throws {
        let fiveGiB: UInt64 = 5 << 30
        // Representable Zip64 uncompressed size exceeding Limits.default -> readBudgetExceeded.
        let bigSurviving = buildZip64Archive(
            [(name: "big.bin", data: Data("tiny".utf8), deflate: false)],
            spec: Zip64Spec(entryUncompOverride: [0: fiveGiB])
        )
        do {
            _ = try ZipReader(data: bigSurviving)
            Issue.record("expected readBudgetExceeded for 5 GiB Zip64 entry")
        } catch let error as RostrumError {
            if case .readBudgetExceeded(let declared, _) = error {
                #expect(declared == fiveGiB)
            } else {
                Issue.record("expected readBudgetExceeded, got \(error)")
            }
        }

        // Shadowed duplicate carrying 5 GiB followed by a small surviving duplicate opens under tight Limits.
        let shadowed = buildZip64Archive(
            [
                (name: "dup.txt", data: Data("shadowed".utf8), deflate: false),
                (name: "dup.txt", data: Data("winner".utf8), deflate: false),
            ],
            spec: Zip64Spec(entryUncompOverride: [0: fiveGiB])
        )
        let reader = try ZipReader(data: shadowed, limits: .init(totalUncompressedBytes: 64))
        #expect(reader.declaredUncompressedSize == 6)
        #expect(try reader.data(forEntry: "dup.txt") == Data("winner".utf8))

        // Unrepresentable (> Int.max) uncompressed size throws zipCorrupt even under default Limits.
        let overflowEntry = buildZip64Archive(
            [(name: "huge.bin", data: Data("x".utf8), deflate: false)],
            spec: Zip64Spec(entryUncompOverride: [0: UInt64.max])
        )
        do {
            _ = try ZipReader(data: overflowEntry)
            Issue.record("expected zipCorrupt for UInt64.max entry size")
        } catch let error as RostrumError {
            if case .zipCorrupt = error { } else { Issue.record("expected zipCorrupt, got \(error)") }
        }
    }

    @Test func zip64EOCDBadGeometryAndTrailingCommentDoNotCrashOrMask() throws {
        // Fake Zip64 locator + sentinel EOCD inside a trailing comment of a real
        // Zip64 archive must not mask the real EOCD.
        var fakeTail: [UInt8] = []
        fakeTail += le32(0x0706_4B50) + le32(0) + le64(0) + le32(1)
        fakeTail += le32(0x0605_4B50) + le16(0) + le16(0) + le16(0xFFFF) + le16(0xFFFF)
        fakeTail += le32(0xFFFF_FFFF) + le32(0xFFFF_FFFF) + le16(0)

        let payload = Data("zip64 real payload behind fake comment".utf8)
        let archive = buildZip64Archive(
            [(name: "real.txt", data: payload, deflate: true)],
            spec: Zip64Spec(trailingComment: fakeTail)
        )
        let reader = try ZipReader(data: archive)
        #expect(reader.entryNames == ["real.txt"])
        #expect(try reader.data(forEntry: "real.txt") == payload)
    }
}
