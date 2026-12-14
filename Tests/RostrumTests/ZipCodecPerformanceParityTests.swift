import Foundation
import Testing
@testable import Rostrum

@Suite("Zip codec and writer fast-path parity")
struct ZipCodecPerformanceParityTests {
    @Test func inflateCopyMatchOverlapsRLEAndShortMatchesVerifyIdentically() throws {
        // Exercise distance == 1 (RLE), overlapping distances 2, 3, 5, 7, 13, 17,
        // short matches (<= 8), and long periodic runs near boundaries.
        var patterns: [Data] = []
        patterns.append(Data(repeating: 0x41, count: 4_097))
        for period in [2, 3, 5, 7, 13, 17, 31, 64] {
            var bytes = [UInt8]()
            bytes.reserveCapacity(4_096 + period)
            let seed = (0..<period).map { UInt8(($0 * 37 + 19) & 0xFF) }
            for i in 0..<(4_096 + period) {
                bytes.append(seed[i % period])
            }
            patterns.append(Data(bytes))
        }
        // Short matches and boundary tails 0...24 bytes.
        for length in 0...24 {
            let bytes = (0..<length).map { UInt8(($0 * 13 + 7) & 0xFF) }
            patterns.append(Data(bytes))
        }

        for original in patterns {
            let compressed = Deflate.deflate(original)
            let inflated = try Inflate.inflate(compressed)
            #expect(inflated == original)

            let verified = try Inflate.verify(compressed, expectedOutputSize: original.count)
            #expect(verified.size == original.count)
            #expect(verified.crc32 == CRC32.checksum(original))
        }
    }

    @Test func deflateMultiBlockStoredFallbackAndBitWriterGrowthAreDeterministic() throws {
        // Construct > 200 KiB payload combining compressible XML-like regions,
        // periodic runs, and high-entropy pseudorandom blocks (forcing > 65,536
        // LZ77 tokens across multiple dynamic/fixed/stored blocks and multiple
        // BitWriter buffer growths).
        var payload = [UInt8]()
        payload.reserveCapacity(260_000)

        let xmlChunk = Array("<a:p><a:r><a:t>PowerPoint fidelity benchmark row 0123456789</a:t></a:r></a:p>".utf8)
        for _ in 0..<1_400 {
            payload.append(contentsOf: xmlChunk)
        }
        // Deterministic xorshift64 incompressible segment (~90 KiB) triggering stored blocks
        // and repeated BitWriter reallocation.
        var rng: UInt64 = 0x9E37_79B9_7F4A_7C15
        for _ in 0..<90_000 {
            rng ^= rng << 13
            rng ^= rng >> 7
            rng ^= rng << 17
            payload.append(UInt8(truncatingIfNeeded: rng))
        }
        for i in 0..<40_000 {
            payload.append(UInt8((i % 7) + 0x61))
        }

        let input = Data(payload)
        let first = Deflate.deflate(input)
        let second = Deflate.deflate(input)
        #expect(first == second)

        let inflated = try Inflate.inflate(first)
        #expect(inflated == input)
        let verified = try Inflate.verify(first, expectedOutputSize: input.count)
        #expect(verified.size == input.count)
        #expect(verified.crc32 == CRC32.checksum(input))
    }

    @Test func inflateRejectsTruncatedAndCorruptStreamsAfterFastRefill() throws {
        let sample = Data(String(repeating: "Rostrum fast BitStream refill validation ", count: 120).utf8)
        let valid = Deflate.deflate(sample)
        #expect(valid.count > 12)

        // Truncating anywhere inside the final 10 bytes must still fail cleanly in both
        // Inflate.inflate and Inflate.verify (no out-of-bounds read or false success).
        for trim in 1...min(10, valid.count) {
            let truncated = valid.prefix(valid.count - trim)
            do {
                _ = try Inflate.inflate(Data(truncated))
                Issue.record("expected deflateCorrupt for trim=\(trim)")
            } catch let error as RostrumError {
                if case .deflateCorrupt = error { } else { Issue.record("unexpected error \(error)") }
            }
            do {
                _ = try Inflate.verify(Data(truncated))
                Issue.record("expected deflateCorrupt in verify for trim=\(trim)")
            } catch let error as RostrumError {
                if case .deflateCorrupt = error { } else { Issue.record("unexpected error \(error)") }
            }
        }
    }

    @Test func zipWriterFastHeadersAndPreparedEntriesAreDeterministic() throws {
        let entries: [(String, Data, Bool)] = [
            ("empty.txt", Data(), true),
            ("ppt/slides/slide1.xml", Data(String(repeating: "<p:sp/>", count: 500).utf8), true),
            ("ppt/media/héllo-世界.bin", Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]), false),
            ("ppt/notesSlides/notesSlide1.xml", Data(String(repeating: "notes ", count: 300).utf8), true),
        ]

        func buildArchive() throws -> Data {
            var writer = ZipWriter()
            for (name, data, compress) in entries {
                writer.addFile(name: name, data: data, compress: compress)
            }
            return try writer.finalize()
        }

        let a1 = try buildArchive()
        let a2 = try buildArchive()
        #expect(a1 == a2)

        let reader = try ZipReader(data: a1)
        #expect(reader.entryNames == entries.map(\.0))
        for (name, expected, _) in entries {
            #expect(try reader.data(forEntry: name) == expected)
        }
    }
}
