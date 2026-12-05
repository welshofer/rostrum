import Foundation
import Rostrum
import Testing
@testable import LecternCore

@Suite("Template/deck ZIP decompression ceilings and full-bleed ink/scrim fidelity")
struct TemplateLimitsAndFullBleedTests {

    /// Builds a tiny valid ZIP archive with one extra entry whose central-directory
    /// uncompressed size is patched to `declaredBytes`, allowing instant testing of
    /// `ZipReader.Limits` ceilings without allocating gigabytes in RAM.
    private static func archiveWithDeclaredSize(baseZip: Data, declaredUncompressedBytes: UInt32) throws -> Data {
        let reader = try ZipReader(data: baseZip)
        var writer = ZipWriter()
        for entry in reader.allEntries {
            writer.addFile(name: entry.name, data: try reader.data(forEntry: entry.name))
        }
        writer.addFile(name: "docProps/padding.bin", data: Data([0x00]))
        var bytes = try writer.finalize()

        // Locate EOCD (last 22 bytes since ZipWriter writes no archive comment).
        let eocdOffset = bytes.count - 22
        let cdSize = Int(readUInt32LE(bytes, at: eocdOffset + 12))
        let cdOffset = Int(readUInt32LE(bytes, at: eocdOffset + 16))
        var cursor = cdOffset
        var patched = false
        while cursor + 46 <= cdOffset + cdSize {
            let nameLen = Int(readUInt16LE(bytes, at: cursor + 28))
            let extraLen = Int(readUInt16LE(bytes, at: cursor + 30))
            let commentLen = Int(readUInt16LE(bytes, at: cursor + 32))
            let nameData = bytes.subdata(in: (cursor + 46)..<(cursor + 46 + nameLen))
            if String(data: nameData, encoding: .utf8) == "docProps/padding.bin" {
                writeUInt32LE(declaredUncompressedBytes, into: &bytes, at: cursor + 24)
                patched = true
                break
            }
            cursor += 46 + nameLen + extraLen + commentLen
        }
        try #require(patched)
        return bytes
    }

    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func writeUInt32LE(_ value: UInt32, into data: inout Data, at offset: Int) {
        data[offset] = UInt8(value & 0xFF)
        data[offset + 1] = UInt8((value >> 8) & 0xFF)
        data[offset + 2] = UInt8((value >> 16) & 0xFF)
        data[offset + 3] = UInt8((value >> 24) & 0xFF)
    }

    @Test func powerPointTemplateEnforces512MiBZipDecompressionCeiling() throws {
        let source = try Presentation()
        source.documentKind = .template
        let potx = try source.serializedData()
        let over512MiB = try Self.archiveWithDeclaredSize(baseZip: potx, declaredUncompressedBytes: 600 * 1024 * 1024)

        #expect {
            _ = try PowerPointTemplate(data: over512MiB, name: "Oversized.potx")
        } throws: { error in
            guard case RostrumError.readBudgetExceeded = error else { return false }
            return true
        }
    }

    @Test func renderContentCheckEnforces1GiBZipDecompressionCeiling() throws {
        let deck = try Presentation()
        _ = try deck.titleSlide("Hello")
        let pptx = try deck.serializedData()
        let over1GiB = try Self.archiveWithDeclaredSize(baseZip: pptx, declaredUncompressedBytes: 1_200 * 1024 * 1024)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-limits-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("oversized.pptx")
        try over1GiB.write(to: file)

        let ir = DeckIR(meta: Meta(title: "Hello"), slides: [IRSlide(id: "s1", layout: "title", title: "Hello")])
        #expect {
            _ = try RenderContentCheck.inspect(file, expected: ir, notesEnabled: false)
        } throws: { error in
            guard case RostrumError.readBudgetExceeded = error else { return false }
            return true
        }
    }

    @Test func powerPointTemplateEnforcesMaximumFileBytesAndExplicitLimits() throws {
        let source = try Presentation()
        source.documentKind = .template
        let potx = try source.serializedData()

        #expect {
            _ = try PowerPointTemplate(data: potx, name: "TooBig.potx", limits: PowerPointTemplate.readLimits, maximumFileBytes: 128)
        } throws: { error in
            guard case DeckTemplateError.tooLarge = error else { return false }
            return true
        }

        #expect {
            _ = try PowerPointTemplate(data: potx, name: "TightLimit.potx", limits: ZipReader.Limits(totalUncompressedBytes: 64))
        } throws: { error in
            guard case RostrumError.readBudgetExceeded = error else { return false }
            return true
        }

        let valid = try PowerPointTemplate(data: potx, name: "Valid.potx")
        #expect(!valid.masters.isEmpty)
    }
}
