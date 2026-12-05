import Foundation
import Rostrum
import Testing
@testable import LecternCore
#if canImport(CoreGraphics)
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#endif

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

    /// Minimal valid 1x1 dark PNG (67 bytes).
    private static let tinyPNG = Data([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53, 0xDE,
        0x00, 0x00, 0x00, 0x0C, 0x49, 0x44, 0x41, 0x54,
        0x08, 0xD7, 0x63, 0x60, 0x60, 0x60, 0x00, 0x00,
        0x00, 0x04, 0x00, 0x01, 0x27, 0x34, 0x27, 0x0A,
        0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44,
        0xAE, 0x42, 0x60, 0x82,
    ])

    @Test func fullBleedSlidesPreserveResolvedInkAcrossContentAndFurniture() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-fullbleed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Light deck with a dark brand accent (#0F2D52) and non-black ink (#223344).
        let lightDesign = dir.appendingPathComponent("light-design.md")
        try """
        # Light Editorial
        **Theme:** light

        ## Color palette
        - Background: #FFFFFF
        - Ink: #223344
        - Accent: #0F2D52
        """.write(to: lightDesign, atomically: true, encoding: .utf8)

        let lightDeck = DeckIR(
            meta: Meta(title: "Light Full-Bleed"),
            slides: [
                IRSlide(id: "s1", layout: "title", title: "Opening"),
                IRSlide(id: "s2", layout: "bigNumber", title: "Reach", body: Body(value: "42%", label: "growth"),
                        image: ImageBrief(prompt: "misty hills")),
                IRSlide(id: "s3", layout: "quote", body: Body(quote: "Clarity wins.", attribution: "Author"),
                        image: ImageBrief(prompt: "calm sea")),
                IRSlide(id: "s4", layout: "statement", body: Body(claim: "Focus matters."),
                        image: ImageBrief(prompt: "paper grain")),
                IRSlide(id: "s5", layout: "closing", title: "Thank you", body: Body(callToAction: "Next steps"),
                        image: ImageBrief(prompt: "twilight horizon")),
                IRSlide(id: "s6", layout: "quote", body: Body(quote: "Fallback keeps ink.", attribution: "Tester"),
                        image: ImageBrief(prompt: "broken bytes")),
            ]
        )
        let lightResult = try await DeckRenderer().render(
            lightDeck,
            designURL: lightDesign,
            notesEnabled: false,
            into: dir,
            images: [
                "s2": Self.tinyPNG,
                "s3": Self.tinyPNG,
                "s4": Self.tinyPNG,
                "s5": Self.tinyPNG,
                "s6": Data("not-an-image".utf8),
            ]
        )
        let openedLight = try Presentation(contentsOf: lightResult.url)
        #expect(openedLight.slides.count == 6)

        func resolveFillColor(_ fillParent: XML.Element?, theme: Theme?) -> Color? {
            guard let solid = fillParent?.firstChild(named: "a:solidFill") else { return nil }
            if let hex = solid.firstChild(named: "a:srgbClr")?[attribute: "val"] {
                return Color(validating: hex)
            }
            if let scheme = solid.firstChild(named: "a:schemeClr")?[attribute: "val"] {
                let mapped: String
                switch scheme {
                case "tx1": mapped = "dk1"
                case "bg1": mapped = "lt1"
                case "tx2": mapped = "dk2"
                case "bg2": mapped = "lt2"
                default: mapped = scheme
                }
                if let slot = ThemeSlot(rawValue: mapped) {
                    return theme?.color(slot)
                }
            }
            return nil
        }

        func effectiveTextColors(on slide: Slide) throws -> [Color] {
            let theme = slide.master?.theme
            let spNodes = try slide.part.dom()
                .firstChild(named: "p:cSld")?
                .firstChild(named: "p:spTree")?
                .children(named: "p:sp") ?? []
            var colors: [Color] = []
            for sp in spNodes {
                guard let txBody = sp.firstChild(named: "p:txBody") else { continue }
                let phIdx = sp.firstChild(named: "p:nvSpPr")?
                    .firstChild(named: "p:nvPr")?
                    .firstChild(named: "p:ph")?[attribute: "idx"]
                    .flatMap(Int.init)
                let phColor: Color? = phIdx.flatMap { idx -> Color? in
                    guard let layout = slide.layout else { return nil }
                    let defRPr = layout.textDefaults(for: idx).paragraph.firstChild(named: "a:defRPr")
                    return resolveFillColor(defRPr, theme: theme)
                }
                for p in txBody.children(named: "a:p") {
                    for item in p.childElements where item.name == "a:r" || item.name == "a:fld" {
                        if let direct = resolveFillColor(item.firstChild(named: "a:rPr"), theme: theme) {
                            colors.append(direct)
                        } else if let inherited = phColor {
                            colors.append(inherited)
                        }
                    }
                }
            }
            return colors
        }

        // Light-background full-bleed slides (bigNumber, quote, statement) use pure black (.black) ink.
        for idx in [1, 2, 3] {
            let colors = try effectiveTextColors(on: try openedLight.slides[idx])
            #expect(!colors.isEmpty)
            #expect(colors.allSatisfy { $0 == .black }, "Slide \(idx + 1) expected pure black ink, got \(colors)")
        }
        // Light-deck closing slide paints a dark brand accent -> dark scrim + pure white (.white) ink.
        let closingColors = try effectiveTextColors(on: try openedLight.slides[4])
        #expect(!closingColors.isEmpty)
        #expect(closingColors.allSatisfy { $0 == .white }, "Closing slide expected pure white ink on dark accent scrim, got \(closingColors)")

        // Failed background image must record dropped content and NOT overwrite any slide text to pure black.
        #expect(!lightResult.droppedContent.isEmpty)
        let failedSlideColors = try effectiveTextColors(on: try openedLight.slides[5])
        #expect(!failedSlideColors.isEmpty)
        #expect(failedSlideColors.allSatisfy { $0 != .black }, "Failed background image clobbered text to pure black: \(failedSlideColors)")

        // Dark deck with off-white ink (#D0D7E2): full-bleed slides must keep pure white (.white), not be clobbered back to #D0D7E2.
        let darkDesign = dir.appendingPathComponent("dark-design.md")
        try """
        # Dark Studio
        **Theme:** dark

        ## Color palette
        - Background: #141820
        - Ink: #D0D7E2
        - Accent: #4C8BF5
        """.write(to: darkDesign, atomically: true, encoding: .utf8)

        let darkDeck = DeckIR(
            meta: Meta(title: "Dark Full-Bleed"),
            slides: [
                IRSlide(id: "d1", layout: "title", title: "Dark Opener"),
                IRSlide(id: "d2", layout: "bigNumber", title: "Scale", body: Body(value: "10x", label: "faster"),
                        image: ImageBrief(prompt: "night sky")),
                IRSlide(id: "d3", layout: "statement", body: Body(claim: "Built to last."),
                        image: ImageBrief(prompt: "dark stone")),
            ]
        )
        let darkResult = try await DeckRenderer().render(
            darkDeck,
            designURL: darkDesign,
            notesEnabled: false,
            into: dir,
            images: ["d2": Self.tinyPNG, "d3": Self.tinyPNG]
        )
        let openedDark = try Presentation(contentsOf: darkResult.url)
        for idx in [1, 2] {
            let colors = try effectiveTextColors(on: try openedDark.slides[idx])
            #expect(!colors.isEmpty)
            #expect(colors.allSatisfy { $0 == .white }, "Dark full-bleed slide \(idx + 1) expected pure white ink, got \(colors)")
        }
    }

    #if canImport(CoreGraphics)
    @Test func scrimmedHonorsAdaptiveFloorInsteadOfHardClampingAtSixtyPercent() throws {
        // Solid calm dark-blue frame (~rgb 60, 60, 60 -> luminance ~0.045, already > 4.5:1 vs white).
        // Adaptive scrimAlpha returns scrimFloor (0.28), yielding ~43/255 channel brightness,
        // whereas the old hardcoded max(0.6, ...) crushed it down to ~24/255.
        let w = 64, h = 36
        let ctx = try #require(CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(CGColor(red: 60.0 / 255.0, green: 60.0 / 255.0, blue: 60.0 / 255.0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let img = try #require(ctx.makeImage())
        let pngData = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(
            pngData as CFMutableData, UTType.png.identifier as CFString, 1, nil
        ))
        CGImageDestinationAddImage(dest, img, nil)
        try #require(CGImageDestinationFinalize(dest))

        let scrimmedData = DeckRenderer.scrimmed(pngData as Data, dark: true, textLuminance: 1.0)
        let outSrc = try #require(CGImageSourceCreateWithData(scrimmedData as CFData, nil))
        let outImg = try #require(CGImageSourceCreateImageAtIndex(outSrc, 0, nil))
        var px = [UInt8](repeating: 0, count: 4)
        let sampleCtx = try #require(px.withUnsafeMutableBytes { raw in
            CGContext(data: raw.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                      space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        })
        sampleCtx.draw(outImg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        // Expected ~60 * (1 - 0.28) = 43.2; old 0.60 clamp gave ~24.
        #expect(px[0] >= 36 && px[0] <= 50, "Expected adaptive 0.28 scrim brightness ~43, got \(px[0])")
    }
    #endif
}
