import Foundation
import Testing
import Rostrum
@testable import LecternCore

@Suite struct InstalledFontsTests {
    private var dejavu: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Tests/RostrumTests/Fixtures/Typography/DejaVuSans.ttf")
    }

    private func replacingNames(_ original: Data, values: [Int: String]) throws -> Data {
        func u16(_ p: Int) -> Int { Int(original[p]) << 8 | Int(original[p + 1]) }
        func u32(_ p: Int) -> Int { u16(p) << 16 | u16(p + 2) }
        func put(_ value: Int, _ bytes: Int, _ p: Int, _ data: inout Data) {
            for n in 0..<bytes { data[p + n] = UInt8((value >> ((bytes - n - 1) * 8)) & 255) }
        }
        let record = try #require((0..<u16(4)).map { 12 + $0 * 16 }.first {
            String(data: original[$0..<$0 + 4], encoding: .ascii) == "name"
        })
        let offset = u32(record + 8), count = u16(offset + 2), storage = offset + u16(offset + 4)
        var table = Data(repeating: 0, count: 6 + count * 12)
        put(count, 2, 2, &table); put(table.count, 2, 4, &table)
        let header = table.count
        for n in 0..<count {
            let from = offset + 6 + n * 12, to = 6 + n * 12
            table.replaceSubrange(to..<to + 12, with: original[from..<from + 12])
            let bytes: Data
            if let replacement = values[u16(from + 6)] {
                bytes = try #require(replacement.data(using: u16(from) == 1 ? .macOSRoman : .utf16BigEndian))
            } else { bytes = original[storage + u16(from + 10)..<storage + u16(from + 10) + u16(from + 8)] }
            put(bytes.count, 2, to + 8, &table); put(table.count - header, 2, to + 10, &table)
            table.append(bytes)
        }
        var result = original
        put(result.count, 4, record + 8, &result); put(table.count, 4, record + 12, &result)
        result.append(table)
        return result
    }

    /// Owned test derivatives alter only style metadata, not glyphs. These
    /// exercise registration selection, not the visual accuracy of bold faces.
    private func variants<T>(_ body: ([FontFaceKey: URL], Data) throws -> T) throws -> T {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = try Data(contentsOf: dejavu)
        func u16(_ data: Data, _ p: Int) -> Int { Int(data[p]) << 8 | Int(data[p + 1]) }
        func u32(_ data: Data, _ p: Int) -> Int { u16(data, p) << 16 | u16(data, p + 2) }
        let offset = try #require((0..<u16(original, 4)).map { 12 + 16 * $0 }.first {
            String(data: original[$0..<$0 + 4], encoding: .ascii) == "OS/2"
        }).advanced(by: 8)
        let selection = u32(original, offset) + 62
        var files: [FontFaceKey: URL] = [:]
        for style in InstalledFonts.styles {
            var data = original
            var flags = u16(data, selection) & ~0x261
            flags |= style.bold ? 0x20 : 0
            flags |= style.italic ? 1 : 0
            if !style.bold && !style.italic { flags |= 0x40 }
            data[selection] = UInt8(flags >> 8); data[selection + 1] = UInt8(flags & 255)
            let styleName = style.bold ? (style.italic ? "Bold Italic" : "Bold") : (style.italic ? "Italic" : "Regular")
            data = try replacingNames(data, values: [2: styleName, 17: styleName])
            let face = FontFaceKey(family: "DejaVu Sans", bold: style.bold, italic: style.italic)
            let url = directory.appendingPathComponent("\(style.bold)-\(style.italic).ttf")
            try data.write(to: url); files[face] = url
        }
        return try body(files, original)
    }

    @Test func validatesEachActualFaceAndLeavesPresentationBytesUnchanged() throws {
        try variants { files, _ in
            let deck = try Presentation(), before = try deck.serializedData()
            let session = InstalledFonts.Session(candidates: { face in files[face].map { [.init(url: $0)] } ?? [] })
            let result = session.register(in: deck, families: ["DejaVu Sans", "DEJAVU SANS"])
            #expect(result.missing.isEmpty && result.approximations.isEmpty)
            for style in InstalledFonts.styles {
                let metrics = try #require(deck.fonts.metrics(for: "DejaVu Sans", bold: style.bold, italic: style.italic))
                #expect(metrics.isBold == style.bold && metrics.isItalic == style.italic)
            }
            #expect(try deck.serializedData() == before)
        }
    }

    @Test func wrongFamilyAndWrongStyleNeverBecomeAliasesOrSyntheticFaces() throws {
        let deck = try Presentation()
        let session = InstalledFonts.Session(candidates: { _ in [.init(url: dejavu)] })
        let report = session.register(in: deck, families: ["A Font That Does Not Exist", "DejaVu Sans"])
        #expect(report.missing.count == 7)
        #expect(deck.fonts.metrics(for: "A Font That Does Not Exist") == nil)
        #expect(deck.fonts.metrics(for: "DejaVu Sans", bold: false, italic: false) != nil)
        #expect(deck.fonts.metrics(for: "DejaVu Sans", bold: true, italic: false) == nil)
        #expect(deck.fonts.metrics(for: "DejaVu Sans", bold: false, italic: true) == nil)
        #expect(report.approximations.isEmpty)
    }

    @Test func registeredEmbeddedFaceWinsAndMissingStylesCanStillBeAdded() throws {
        try variants { files, original in
            let deck = try Presentation()
            var embedded = original; embedded.append(contentsOf: [0x12, 0x34])
            try deck.fonts.register(embedded)
            let regular = FontFaceKey(family: "DejaVu Sans")
            let session = InstalledFonts.Session(candidates: { face in files[face].map { [.init(url: $0)] } ?? [] })
            #expect(session.register(in: deck, families: ["DejaVu Sans"]).missing.isEmpty)
            #expect(deck.fonts.data(for: regular) == embedded)
            #expect(deck.fonts.metrics(for: "DejaVu Sans", bold: true, italic: true) != nil)
        }
    }

    @Test func foundryAliasesRequireGenerationOptInAndCannotOverwriteEmbeddedNames() throws {
        let exact = try Presentation(), generated = try Presentation()
        let resolver = { (_: FontFaceKey) in [InstalledFonts.Candidate(url: dejavu)] }
        #expect(InstalledFonts.Session(candidates: resolver).register(in: exact, families: ["DejaVu Sans LT"]).missing.count == 4)
        #expect(exact.fonts.isEmpty)
        let report = InstalledFonts.Session(candidates: resolver).register(in: generated,
            families: ["DejaVu Sans", "DejaVu Sans LT"], allowFoundryAliases: true)
        #expect(generated.fonts.metrics(for: "DejaVu Sans LT", bold: false, italic: false) != nil)
        #expect(report.approximations.count == 1 && report.approximations[0].contains("Font substitution:"))
        #expect(report.missing.count == 6)

        let embedded = try Presentation(), bytes = try Data(contentsOf: dejavu)
        try embedded.fonts.register(bytes)
        let protected = InstalledFonts.Session(candidates: resolver).register(in: embedded,
            families: ["DejaVu Sans LT"], allowFoundryAliases: true)
        #expect(protected.missing.count == 4)
        #expect(embedded.fonts.metrics(for: "DejaVu Sans LT") == nil)
        #expect(embedded.fonts.data(for: FontFaceKey(family: "DejaVu Sans")) == bytes)
    }

    @Test func fileAndParseBudgetsRefuseWithoutMutatingRegistry() throws {
        for limits in [InstalledFonts.Session.Limits(files: 0), .init(bytes: 64), .init(bytesPerFile: 64), .init(faces: 0), .init(lookups: 0)] {
            let deck = try Presentation()
            let session = InstalledFonts.Session(candidates: { _ in [.init(url: dejavu)] }, limits: limits)
            #expect(session.register(in: deck, families: ["DejaVu Sans"]).missing.count == 4)
            #expect(deck.fonts.isEmpty)
        }
    }

    @Test func collectionSelectionUsesTheResolvedPostScriptFaceNotTheFirstRegularFace() throws {
        let original = try Data(contentsOf: dejavu)
        func u16(_ data: Data, _ p: Int) -> Int { Int(data[p]) << 8 | Int(data[p + 1]) }
        func u32(_ data: Data, _ p: Int) -> Int { u16(data, p) << 16 | u16(data, p + 2) }
        func put32(_ value: Int, at p: Int, in data: inout Data) {
            for n in 0..<4 { data[p + n] = UInt8((value >> ((3 - n) * 8)) & 255) }
        }
        func table(_ tag: String, _ data: Data) throws -> Int {
            let record = try #require((0..<u16(data, 4)).map { 12 + $0 * 16 }.first {
                String(data: data[$0..<$0 + 4], encoding: .ascii) == tag
            })
            return u32(data, record + 8)
        }
        var wrong = original
        let head = try table("head", wrong)
        wrong[head + 18] = 4; wrong[head + 19] = 0 // 1024 UPEM identifies the wrong face.
        let name = try table("name", wrong), storage = u16(wrong, name + 4)
        for n in 0..<u16(wrong, name + 2) {
            let p = name + 6 + n * 12
            guard u16(wrong, p + 6) == 6, u16(wrong, p + 8) > 1 else { continue }
            let start = name + storage + u16(wrong, p + 10)
            wrong[start + (u16(wrong, p) == 1 ? 0 : 1)] = 88 // X replaces the first letter.
        }
        var collection = Data([0x74, 0x74, 0x63, 0x66, 0, 1, 0, 0, 0, 0, 0, 2] + Array(repeating: 0, count: 8))
        for (index, source) in [wrong, original].enumerated() {
            while collection.count % 4 != 0 { collection.append(0) }
            let base = collection.count
            put32(base, at: 12 + index * 4, in: &collection)
            var font = source
            for n in 0..<u16(font, 4) {
                let p = 12 + n * 16 + 8
                put32(u32(font, p) + base, at: p, in: &font)
            }
            collection.append(font)
        }
        #expect(!InstalledFonts.postScriptNames(in: collection, fontIndex: 0).contains("DejaVuSans"))
        #expect(InstalledFonts.postScriptNames(in: collection, fontIndex: 1).contains("DejaVuSans"))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ttc")
        try collection.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let deck = try Presentation()
        let report = InstalledFonts.Session(candidates: { _ in [.init(url: url, postScriptName: "DejaVuSans")] })
            .register(in: deck, families: ["DejaVu Sans"])
        #expect(report.missing.count == 3)
        #expect(deck.fonts.metrics(for: "DejaVu Sans", bold: false, italic: false)?.unitsPerEm == 2048)
        let refused = try Presentation()
        #expect(InstalledFonts.Session(candidates: { _ in [.init(url: url, postScriptName: "AbsentFace")] })
            .register(in: refused, families: ["DejaVu Sans"]).missing.count == 4)
        #expect(refused.fonts.isEmpty)
        for data in [Data(), Data([0x74, 0x74, 0x63, 0x66]), collection.prefix(30)] {
            #expect(InstalledFonts.postScriptNames(in: data, fontIndex: 1).isEmpty)
        }
    }

    @Test func officeFallbackRejectsBlackFaceEvenWithMatchingFamilyAndBoldFlag() throws {
        try variants { files, _ in
            let bold = try #require(files[FontFaceKey(family: "DejaVu Sans", bold: true)])
            let black = bold.deletingLastPathComponent().appendingPathComponent("00-Black.ttf")
            try replacingNames(Data(contentsOf: bold), values: [2: "Black", 17: "Black"]).write(to: black)
            let deck = try Presentation()
            let report = InstalledFonts.Session(candidates: { _ in [.init(url: black), .init(url: bold)] })
                .register(in: deck, families: ["DejaVu Sans"])
            #expect(report.missing.count == 3)
            #expect(deck.fonts.data(for: FontFaceKey(family: "DejaVu Sans", bold: true)) == (try Data(contentsOf: bold)))
            let refused = try Presentation()
            #expect(InstalledFonts.Session(candidates: { _ in [.init(url: black, postScriptName: "DejaVuSans")] })
                .register(in: refused, families: ["DejaVu Sans"]).missing.count == 4)
        }
    }

    @Test func splitLegacyFamilyCannotPolluteTypographicRegularAlias() throws {
        let original = try Data(contentsOf: dejavu)
        let light = try replacingNames(original, values: [1: "DejaVu Sans Light", 2: "Regular", 16: "DejaVu Sans", 17: "Light"])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ttf")
        try light.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let deck = try Presentation()
        let report = InstalledFonts.Session(candidates: { _ in [.init(url: url, postScriptName: "DejaVuSans")] })
            .register(in: deck, families: ["DejaVu Sans Light", "DejaVu Sans"])
        #expect(report.missing.count == 8)
        #expect(deck.fonts.isEmpty)
    }

    @Test func postScriptMetadataRejectsOversizeAndInvalidNames() throws {
        let bytes = try Data(contentsOf: dejavu)
        for name in [String(repeating: "A", count: 128), "Bad Name", "Bad/Name", "", "Éclair"] {
            let changed = try replacingNames(bytes, values: [6: name])
            #expect(InstalledFonts.postScriptNames(in: changed, fontIndex: 0).isEmpty)
        }
        let maximum = String(repeating: "A", count: 127)
        #expect(InstalledFonts.postScriptNames(in: try replacingNames(bytes, values: [6: maximum]), fontIndex: 0) == [maximum])
    }

    @Test func freshRegistrationSessionsRereadReplacedAndPreviouslyMissingFiles() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ttf")
        defer { try? FileManager.default.removeItem(at: url) }
        func session() -> InstalledFonts.Session {
            InstalledFonts.Session(candidates: { _ in [.init(url: url)] }, officeDirectories: [])
        }
        let missing = try Presentation()
        #expect(session().register(in: missing, families: ["DejaVu Sans"]).missing.count == 4)
        let original = try Data(contentsOf: dejavu)
        try original.write(to: url)
        let first = try Presentation()
        #expect(session().register(in: first, families: ["DejaVu Sans"]).missing.count == 3)
        let changed = try replacingNames(original, values: [1: "Changed Family", 16: "Changed Family"])
        try changed.write(to: url)
        let second = try Presentation()
        #expect(session().register(in: second, families: ["Changed Family", "DejaVu Sans"]).missing.count == 7)
        #expect(second.fonts.metrics(for: "DejaVu Sans") == nil)
        #expect(second.fonts.data(for: .init(family: "Changed Family")) == changed)
        #expect(first.fonts.data(for: .init(family: "DejaVu Sans")) == original)
        #expect(missing.fonts.isEmpty)
    }

    #if canImport(CoreText)
    @Test func localArialAndOfficeCalibriResolveAllRealStylesWhenAvailable() throws {
        for (family, directory, names) in [
            ("Arial", "/System/Library/Fonts/Supplemental", ["Arial.ttf", "Arial Bold.ttf", "Arial Italic.ttf", "Arial Bold Italic.ttf"]),
            ("Calibri", "/Applications/Microsoft PowerPoint.app/Contents/Resources/DFonts", ["Calibri.ttf", "Calibrib.ttf", "Calibrii.ttf", "Calibriz.ttf"]),
            ("Aptos", "/Applications/Microsoft PowerPoint.app/Contents/Resources/DFonts", ["Aptos.ttf", "Aptos-Bold.ttf", "Aptos-Italic.ttf", "Aptos-Bold-Italic.ttf"])
        ] {
            let urls = names.map { URL(fileURLWithPath: directory).appendingPathComponent($0) }
            guard urls.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else { continue }
            let deck = try Presentation()
            #expect(InstalledFonts.register(in: deck, families: [family]).isEmpty)
            for (style, url) in zip(InstalledFonts.styles, urls) {
                let face = FontFaceKey(family: family, bold: style.bold, italic: style.italic)
                let metrics = try #require(deck.fonts.metrics(for: face))
                #expect(metrics.isBold == style.bold && metrics.isItalic == style.italic)
                #expect(deck.fonts.data(for: face) == (try Data(contentsOf: url)))
            }
        }
    }
    #endif

    private func appendingNameRecords(
        _ original: Data,
        extra: [(platform: Int, encoding: Int, language: Int, nameID: Int, bytes: Data)]
    ) throws -> Data {
        func u16(_ p: Int) -> Int { Int(original[p]) << 8 | Int(original[p + 1]) }
        func u32(_ p: Int) -> Int { u16(p) << 16 | u16(p + 2) }
        func put(_ value: Int, _ bytes: Int, _ p: Int, _ data: inout Data) {
            for n in 0..<bytes { data[p + n] = UInt8((value >> ((bytes - n - 1) * 8)) & 255) }
        }
        let record = try #require((0..<u16(4)).map { 12 + $0 * 16 }.first {
            String(data: original[$0..<$0 + 4], encoding: .ascii) == "name"
        })
        let offset = u32(record + 8), existing = u16(offset + 2), storage = offset + u16(offset + 4)
        let total = existing + extra.count
        var table = Data(repeating: 0, count: 6 + total * 12)
        put(total, 2, 2, &table); put(table.count, 2, 4, &table)
        let header = table.count
        for n in 0..<existing {
            let from = offset + 6 + n * 12, to = 6 + n * 12
            table.replaceSubrange(to..<to + 12, with: original[from..<from + 12])
            let bytes = original[storage + u16(from + 10)..<storage + u16(from + 10) + u16(from + 8)]
            put(bytes.count, 2, to + 8, &table); put(table.count - header, 2, to + 10, &table)
            table.append(bytes)
        }
        for (i, item) in extra.enumerated() {
            let to = 6 + (existing + i) * 12
            put(item.platform, 2, to, &table)
            put(item.encoding, 2, to + 2, &table)
            put(item.language, 2, to + 4, &table)
            put(item.nameID, 2, to + 6, &table)
            put(item.bytes.count, 2, to + 8, &table)
            put(table.count - header, 2, to + 10, &table)
            table.append(item.bytes)
        }
        var result = original
        put(result.count, 4, record + 8, &result); put(table.count, 4, record + 12, &result)
        result.append(table)
        return result
    }

    @Test func multilingualNamesNonRomanMacOfficeBudgetAndCorruptTTCFaceAreHandledSafely() throws {
        let original = try Data(contentsOf: dejavu)

        // 1. Multilingual font with >32 unique localized names retains up to 32 names instead of returning [].
        let extraPostScript: [(Int, Int, Int, Int, Data)] = (0..<40).map { i in
            let utf16 = Data("LocalePS\(i)".utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] })
            return (3, 1, 0x0409 + i, 6, utf16)
        }
        let extraStyles: [(Int, Int, Int, Int, Data)] = (0..<40).flatMap { i -> [(Int, Int, Int, Int, Data)] in
            let utf16 = Data("LocalizedStyle\(i)".utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] })
            return [(3, 1, 0x0409 + i, 2, utf16), (3, 1, 0x0409 + i, 17, utf16)]
        }
        let multilingual = try appendingNameRecords(original, extra: extraPostScript + extraStyles)
        let psNames = InstalledFonts.postScriptNames(in: multilingual, fontIndex: 0)
        #expect(psNames.count == 32)
        #expect(psNames.contains("DejaVuSans"))

        let multiURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ttf")
        try multilingual.write(to: multiURL)
        defer { try? FileManager.default.removeItem(at: multiURL) }
        let multiDeck = try Presentation()
        let multiReport = InstalledFonts.Session(candidates: { _ in [.init(url: multiURL)] }, officeDirectories: [])
            .register(in: multiDeck, families: ["DejaVu Sans"])
        #expect(multiReport.missing.count == 3)
        #expect(multiDeck.fonts.metrics(for: "DejaVu Sans", bold: false, italic: false) != nil)

        // >32 invalid PostScript records before a valid ASCII PostScript name must not starve the valid name.
        let invalidLeadingPS: [(Int, Int, Int, Int, Data)] = (0..<35).map { i in
            let utf16 = Data("Invalid PS \(i)".utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] })
            return (3, 1, 0x0409 + i, 6, utf16)
        }
        let validTrailingPS = Data("TrailingValidPS".utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] })
        let strippedPS = try replacingNames(original, values: [6: "Invalid Base PS"])
        let withInvalidPrefix = try appendingNameRecords(
            strippedPS,
            extra: invalidLeadingPS + [(3, 1, 0x0809, 6, validTrailingPS)]
        )
        #expect(InstalledFonts.postScriptNames(in: withInvalidPrefix, fontIndex: 0) == ["TrailingValidPS"])

        // 2. Non-Roman platform=1 (encodingID != 0, e.g. Japanese Shift-JIS encoding 1) records are skipped,
        //    while valid Mac Roman (platform=1, encodingID=0) records continue to decode.
        let withMacRecords = try appendingNameRecords(original, extra: [
            (1, 1, 11, 6, Data("ShiftJISFakePS".utf8)),
            (1, 0, 0, 6, Data("MacRomanValidPS".utf8)),
        ])
        let filteredPS = InstalledFonts.postScriptNames(in: withMacRecords, fontIndex: 0)
        #expect(filteredPS.contains("DejaVuSans"))
        #expect(filteredPS.contains("MacRomanValidPS"))
        #expect(!filteredPS.contains("ShiftJISFakePS"))

        // 3. Unrelated rank-2 files in an Office directory must not burn session file limits or starve real matches,
        //    and hyphenated multi-word Office filenames (e.g. Aptos-Display.ttf) match cleanly without host font reliance.
        let officeDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: officeDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: officeDir) }
        let unrelated = try replacingNames(original, values: [1: "Unrelated Family", 16: "Unrelated Family"])
        for i in 0..<10 {
            try unrelated.write(to: officeDir.appendingPathComponent(String(format: "%02d-unrelated.ttf", i)))
        }
        let targetFamily = "Loop36 Office Display"
        let targetData = try replacingNames(original, values: [1: targetFamily, 16: targetFamily])
        try targetData.write(to: officeDir.appendingPathComponent("Loop36-Office-Display.ttf"))
        let officeDeck = try Presentation()
        let officeSession = InstalledFonts.Session(
            officeDirectories: [officeDir],
            limits: InstalledFonts.Session.Limits(files: 1)
        )
        let officeReport = officeSession.register(in: officeDeck, families: ["AAA Missing Family", targetFamily])
        #expect(officeDeck.fonts.data(for: FontFaceKey(family: targetFamily)) == targetData)
        #expect(officeReport.missing.count == 7)

        // 4. A corrupt/unreadable face 0 in a .ttc collection does not abort parsing valid face 1,
        //    and faceCount bounds truncated/zero/oversized TTC headers strictly.
        #expect(InstalledFonts.faceCount(in: Data()) == 0)
        #expect(InstalledFonts.faceCount(in: Data([0x74, 0x74, 0x63, 0x66])) == 0)
        #expect(InstalledFonts.faceCount(in: Data([0x74, 0x74, 0x63, 0x66, 0, 1, 0, 0, 0xFF, 0xFF, 0xFF, 0xFF])) == 0)
        #expect(InstalledFonts.faceCount(in: Data([0x74, 0x74, 0x63, 0x66, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])) == 0)
        #expect(InstalledFonts.faceCount(in: Data([0x74, 0x74, 0x63, 0x66, 0, 1, 0, 0, 0, 0, 0, 99] + Array(repeating: 0, count: 400))) == 64)
        #expect(InstalledFonts.faceCount(in: Data([0x74, 0x74, 0x63, 0x66, 0, 1, 0, 0, 0, 0, 0, 10] + Array(repeating: 0, count: 8))) == 2)
        func u16(_ data: Data, _ p: Int) -> Int { Int(data[p]) << 8 | Int(data[p + 1]) }
        func u32(_ data: Data, _ p: Int) -> Int { u16(data, p) << 16 | u16(data, p + 2) }
        func put32(_ value: Int, at p: Int, in data: inout Data) {
            for n in 0..<4 { data[p + n] = UInt8((value >> ((3 - n) * 8)) & 255) }
        }
        var collection = Data([0x74, 0x74, 0x63, 0x66, 0, 1, 0, 0, 0, 0, 0, 2] + Array(repeating: 0, count: 8))
        let corruptFace = Data(repeating: 0xFF, count: 32)
        let corruptBase = collection.count
        put32(corruptBase, at: 12, in: &collection)
        collection.append(corruptFace)
        while collection.count % 4 != 0 { collection.append(0) }
        let validBase = collection.count
        put32(validBase, at: 16, in: &collection)
        var validFace = original
        for n in 0..<u16(validFace, 4) {
            let p = 12 + n * 16 + 8
            put32(u32(validFace, p) + validBase, at: p, in: &validFace)
        }
        collection.append(validFace)
        let ttcURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ttc")
        try collection.write(to: ttcURL)
        defer { try? FileManager.default.removeItem(at: ttcURL) }
        let ttcDeck = try Presentation()
        let ttcReport = InstalledFonts.Session(candidates: { _ in [.init(url: ttcURL)] }, officeDirectories: [])
            .register(in: ttcDeck, families: ["DejaVu Sans"])
        #expect(ttcDeck.fonts.metrics(for: "DejaVu Sans", bold: false, italic: false) != nil)
        #expect(ttcReport.missing.count == 3)

        // Non-zero-based Data slice on a .ttc collection also parses face 1 without trapping.
        let prefixedTTC = Data([0x01, 0x02, 0x03, 0x04, 0x05]) + collection
        let ttcSlice = prefixedTTC.dropFirst(5)
        #expect(ttcSlice.startIndex == 5)
        #expect(InstalledFonts.postScriptNames(in: ttcSlice, fontIndex: 1).contains("DejaVuSans"))
    }

    @Test func postScriptNamesAcceptsNonZeroBasedDataSlice() throws {
        let original = try Data(contentsOf: dejavu)
        let prefixed = Data([0xDE, 0xAD, 0xBE, 0xEF]) + original
        let slice = prefixed.dropFirst(4)
        #expect(slice.startIndex == 4)
        #expect(InstalledFonts.postScriptNames(in: slice, fontIndex: 0).contains("DejaVuSans"))
    }
}
