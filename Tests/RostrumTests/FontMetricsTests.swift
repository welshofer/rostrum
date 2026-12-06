import Foundation
import Testing
@testable import Rostrum

/// Builds tiny, valid-enough sfnt fonts in memory so the parser is tested
/// deterministically with no system-font dependency — the same fixture
/// philosophy as the hand-built DEFLATE streams and PNG bytes elsewhere in
/// the suite.
///
/// The standard test font: 1000 units/em, ascender 800, descender −200,
/// glyphs for ASCII 0x20…0x7E. Advances: space 250, 'i' 200, 'W' 900,
/// everything else 500; `.notdef` 600.
enum TestFont {
    static func be16(_ v: Int) -> [UInt8] { [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
    static func be32(_ v: Int) -> [UInt8] {
        [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }

    static func advance(forChar c: Int) -> Int {
        switch c {
        case 0x20: return 250
        case 0x69: return 200  // 'i'
        case 0x57: return 900  // 'W'
        default: return 500
        }
    }

    /// Assemble an sfnt from tables: offset table + directory + 4-aligned
    /// table data. Offsets are absolute from the start of the returned bytes,
    /// so a collection header can be prepended via `prefixSize`.
    static func assemble(tables: [(tag: String, data: [UInt8])], prefixSize: Int = 0) -> [UInt8] {
        var directory: [UInt8] = be32(0x0001_0000) + be16(tables.count) + be16(0) + be16(0) + be16(0)
        var body: [UInt8] = []
        let tableStart = prefixSize + 12 + 16 * tables.count
        for (tag, data) in tables {
            let offset = tableStart + body.count
            directory += Array(tag.utf8) + be32(0) + be32(offset) + be32(data.count)
            body += data
            while body.count % 4 != 0 { body.append(0) }
        }
        return directory + body
    }

    static func head(upem: Int) -> [UInt8] {
        var t = be32(0x0001_0000) + be32(0) + be32(0) + be32(0x5F0F_3CF5)
        t += be16(0) + be16(upem)
        t += [UInt8](repeating: 0, count: 54 - t.count)
        return t
    }

    static func hhea(ascender: Int, descender: Int, lineGap: Int, numberOfHMetrics: Int) -> [UInt8] {
        var t = be32(0x0001_0000)
        t += be16(ascender & 0xFFFF) + be16(descender & 0xFFFF) + be16(lineGap & 0xFFFF)
        t += [UInt8](repeating: 0, count: 34 - t.count)
        t += be16(numberOfHMetrics)
        return t
    }

    static func maxp(numGlyphs: Int) -> [UInt8] {
        be32(0x0000_5000) + be16(numGlyphs)
    }

    static func hmtx(advances: [Int]) -> [UInt8] {
        advances.flatMap { be16($0) + be16(0) }
    }

    /// cmap with one format 4 subtable: 0x20…0x7E → glyphs 1…95 via idDelta.
    static func cmapFormat4() -> [UInt8] {
        var sub = be16(4) + be16(32) + be16(0)             // format, length, language
        sub += be16(4) + be16(4) + be16(1) + be16(0)       // segCountX2, search fields
        sub += be16(0x7E) + be16(0xFFFF)                   // endCode
        sub += be16(0)                                     // reservedPad
        sub += be16(0x20) + be16(0xFFFF)                   // startCode
        sub += be16((1 - 0x20) & 0xFFFF) + be16(1)         // idDelta
        sub += be16(0) + be16(0)                           // idRangeOffset
        return be16(0) + be16(1) + be16(3) + be16(1) + be32(12) + sub
    }

    /// cmap with one format 12 subtable mapping the same range.
    static func cmapFormat12() -> [UInt8] {
        var sub = be16(12) + be16(0) + be32(28) + be32(0) + be32(1)
        sub += be32(0x20) + be32(0x7E) + be32(1)
        return be16(0) + be16(1) + be16(3) + be16(10) + be32(12) + sub
    }

    /// cmap format 4 exercising the idRangeOffset path: 'A'…'C' → glyphs
    /// 5, 6, 7 through the trailing glyph-id array (idDelta 0).
    static func cmapFormat4RangeOffset() -> [UInt8] {
        var sub = be16(4) + be16(38) + be16(0)
        sub += be16(4) + be16(4) + be16(1) + be16(0)
        sub += be16(0x43) + be16(0xFFFF)                   // endCode
        sub += be16(0)
        sub += be16(0x41) + be16(0xFFFF)                   // startCode
        sub += be16(0) + be16(1)                           // idDelta
        // idRangeOffset[0] lives at subtable offset 28; the glyph-id array
        // starts at 32, so the self-relative offset is 4.
        sub += be16(4) + be16(0)                           // idRangeOffset
        sub += be16(5) + be16(6) + be16(7)                 // glyph ids for A, B, C
        return be16(0) + be16(1) + be16(3) + be16(1) + be32(12) + sub
    }

    /// OS/2 with typographic metrics 750 / −250 / 100 and, optionally, the
    /// USE_TYPO_METRICS selection bit.
    static func os2(useTypoMetrics: Bool) -> [UInt8] {
        var t = [UInt8](repeating: 0, count: 78)
        t.replaceSubrange(0..<2, with: be16(4))            // version
        t.replaceSubrange(62..<64, with: be16(useTypoMetrics ? 0x80 : 0x40))
        t.replaceSubrange(68..<70, with: be16(750))
        t.replaceSubrange(70..<72, with: be16((-250) & 0xFFFF))
        t.replaceSubrange(72..<74, with: be16(100))
        return t
    }

    /// A `name` table (format 0) from arbitrary records. Platform 3 records
    /// are encoded UTF-16BE (encoding 1, language 0x409); platform 1 records
    /// are raw UTF-8 bytes (ASCII values match MacRoman; non-ASCII values
    /// deliberately produce the >0x7F bytes the parser must skip). BMP-only
    /// fixture strings.
    static func nameTable(records: [(nameID: Int, platform: Int, value: String)]) -> [UInt8] {
        var storage: [UInt8] = []
        var recs: [UInt8] = []
        for r in records {
            let bytes: [UInt8]
            if r.platform == 1 {
                bytes = Array(r.value.utf8)
            } else {
                var b: [UInt8] = []
                for scalar in r.value.unicodeScalars { b += be16(Int(scalar.value)) }
                bytes = b
            }
            recs += be16(r.platform) + be16(r.platform == 1 ? 0 : 1)
                + be16(r.platform == 1 ? 0 : 0x409) + be16(r.nameID)
                + be16(bytes.count) + be16(storage.count)
            storage += bytes
        }
        return be16(0) + be16(records.count) + be16(6 + 12 * records.count) + recs + storage
    }

    /// A `name` table with a single Windows family-name record (nameID 1).
    static func nameTable(family: String) -> [UInt8] {
        nameTable(records: [(nameID: 1, platform: 3, value: family)])
    }

    /// The standard 96-glyph ASCII test font.
    static func standard(cmap: [UInt8] = cmapFormat4(), os2: [UInt8]? = nil,
                         familyName: String? = nil) -> Data {
        let advances = [600] + (0x20...0x7E).map(advance(forChar:))
        var tables: [(String, [UInt8])] = [
            ("head", head(upem: 1000)),
            ("hhea", hhea(ascender: 800, descender: -200, lineGap: 0, numberOfHMetrics: advances.count)),
            ("maxp", maxp(numGlyphs: advances.count)),
            ("hmtx", hmtx(advances: advances)),
            ("cmap", cmap),
        ]
        if let os2 { tables.append(("OS/2", os2)) }
        if let familyName { tables.append(("name", nameTable(family: familyName))) }
        return Data(assemble(tables: tables))
    }

    /// The standard font wrapped in a single-face TrueType collection.
    static func collection() -> Data {
        let advances = [600] + (0x20...0x7E).map(advance(forChar:))
        let prefix = Array("ttcf".utf8) + be32(0x0001_0000) + be32(1) + be32(16)
        let font = assemble(tables: [
            ("head", head(upem: 1000)),
            ("hhea", hhea(ascender: 800, descender: -200, lineGap: 0, numberOfHMetrics: advances.count)),
            ("maxp", maxp(numGlyphs: advances.count)),
            ("hmtx", hmtx(advances: advances)),
            ("cmap", cmapFormat4()),
        ], prefixSize: prefix.count)
        return Data(prefix + font)
    }
}

@Suite struct FontMetricsTests {
    @Test func parsesTheStandardFont() throws {
        let m = try FontMetrics(data: TestFont.standard())
        #expect(m.unitsPerEm == 1000)
        #expect(m.ascender == 800)
        #expect(m.descender == -200)
        #expect(m.advance(of: "W") == 900)
        #expect(m.advance(of: "i") == 200)
        #expect(m.advance(of: " ") == 250)
        #expect(m.advance(of: "x") == 500)
    }

    @Test func widthSumsAdvances() throws {
        let m = try FontMetrics(data: TestFont.standard())
        #expect(m.width(of: "Wi", pointSize: 10) == 11.0)
        #expect(m.width(of: "a b", pointSize: 10) == 12.5)
        #expect(m.width(of: "", pointSize: 10) == 0)
    }

    @Test func lineMetricsComeFromHheaByDefault() throws {
        let m = try FontMetrics(data: TestFont.standard())
        #expect(m.lineHeight(pointSize: 10) == 10.0)     // (800 + 200 + 0) / 1000 × 10
        #expect(m.ascent(pointSize: 10) == 8.0)
        #expect(m.descent(pointSize: 10) == 2.0)
    }

    @Test func os2TypoMetricsApplyOnlyWhenSelected() throws {
        let selected = try FontMetrics(data: TestFont.standard(os2: TestFont.os2(useTypoMetrics: true)))
        #expect(selected.lineHeight(pointSize: 10) == 11.0)  // (750 + 250 + 100) / 1000 × 10
        // ascent/descent follow the same selection rule as lineHeight, so
        // baseline placement and line advance can never disagree.
        #expect(selected.ascent(pointSize: 10) == 7.5)
        #expect(selected.descent(pointSize: 10) == 2.5)
        let unselected = try FontMetrics(data: TestFont.standard(os2: TestFont.os2(useTypoMetrics: false)))
        #expect(unselected.lineHeight(pointSize: 10) == 10.0)
        #expect(unselected.ascent(pointSize: 10) == 8.0)
    }

    @Test func format12MatchesFormat4() throws {
        let f4 = try FontMetrics(data: TestFont.standard())
        let f12 = try FontMetrics(data: TestFont.standard(cmap: TestFont.cmapFormat12()))
        for text in ["Wide", "i i i", "~"] {
            #expect(f4.width(of: text, pointSize: 12) == f12.width(of: text, pointSize: 12))
        }
    }

    @Test func format4RangeOffsetPathResolvesGlyphIds() throws {
        let advances = [600, 500, 500, 500, 500, 111, 222, 333]
        let font = Data(TestFont.assemble(tables: [
            ("head", TestFont.head(upem: 1000)),
            ("hhea", TestFont.hhea(ascender: 800, descender: -200, lineGap: 0,
                                   numberOfHMetrics: advances.count)),
            ("maxp", TestFont.maxp(numGlyphs: advances.count)),
            ("hmtx", TestFont.hmtx(advances: advances)),
            ("cmap", TestFont.cmapFormat4RangeOffset()),
        ]))
        let m = try FontMetrics(data: font)
        #expect(m.advance(of: "A") == 111)
        #expect(m.advance(of: "B") == 222)
        #expect(m.advance(of: "C") == 333)
        #expect(m.advance(of: "D") == 600)  // unmapped → .notdef
    }

    @Test func unmappedCharactersMeasureAsNotdef() throws {
        let m = try FontMetrics(data: TestFont.standard())
        #expect(m.advance(of: "é") == 600)
        #expect(m.advance(of: Unicode.Scalar(0x1F600)!) == 600)
    }

    @Test func collectionsParseByIndex() throws {
        let m = try FontMetrics(data: TestFont.collection(), fontIndex: 0)
        #expect(m.unitsPerEm == 1000)
        #expect(m.advance(of: "W") == 900)
        #expect(throws: RostrumError.self) {
            try FontMetrics(data: TestFont.collection(), fontIndex: 3)
        }
    }

    @Test func malformedFontsThrowInsteadOfTrapping() {
        #expect(throws: RostrumError.self) { try FontMetrics(data: Data()) }
        #expect(throws: RostrumError.self) { try FontMetrics(data: Data([0xDE, 0xAD, 0xBE, 0xEF])) }
        // Truncations at every prefix of a valid font must throw, never crash.
        let good = TestFont.standard()
        for cut in stride(from: 0, to: good.count, by: 7) {
            #expect(throws: RostrumError.self) { try FontMetrics(data: good.prefix(cut)) }
        }
    }

    @Test func nameTableCapsProcessedRecordsAndDistinctFamilyNames() throws {
        // Point many platform-3 nameID-1 records at distinct overlapping slices
        // of a compact UTF-16BE storage buffer (each slice offset fits UInt16).
        let recordCount = 2000
        let units = 300
        var storage: [UInt8] = []
        storage.reserveCapacity(units * 2)
        for u in 0..<units {
            storage += TestFont.be16(0x0041 + (u % 26) + (u / 26) * 32)
        }
        var recs: [UInt8] = []
        recs.reserveCapacity(recordCount * 12)
        for i in 0..<recordCount {
            let startUnit = i % 150
            let lenUnits = 1 + ((i / 150) % 140)
            recs += TestFont.be16(3) + TestFont.be16(1) + TestFont.be16(0x409)
                + TestFont.be16(1) + TestFont.be16(lenUnits * 2) + TestFont.be16(startUnit * 2)
        }
        let nameTable = TestFont.be16(0) + TestFont.be16(recordCount)
            + TestFont.be16(6 + 12 * recordCount) + recs + storage
        let advances = [600] + (0x20...0x7E).map { _ in 500 }
        let sfnt = Data(TestFont.assemble(tables: [
            ("head", TestFont.head(upem: 1000)),
            ("hhea", TestFont.hhea(ascender: 800, descender: -200, lineGap: 0, numberOfHMetrics: advances.count)),
            ("maxp", TestFont.maxp(numGlyphs: advances.count)),
            ("hmtx", TestFont.hmtx(advances: advances)),
            ("cmap", TestFont.cmapFormat4()),
            ("name", nameTable),
        ]))

        let metrics = try FontMetrics(data: sfnt)
        #expect(metrics.familyNames.count <= 16)
        #expect(!metrics.familyNames.isEmpty)

        // Full 65,535-record hostile name table pointing storageOffset into the
        // table body must also parse linearly and obey the family-name ceiling.
        let maxCount = 65_535
        var hostileRecs: [UInt8] = []
        hostileRecs.reserveCapacity(maxCount * 12)
        for i in 0..<maxCount {
            let startOffset = (i % 512) * 2
            let byteLen = (1 + ((i / 512) % 32)) * 2
            hostileRecs += TestFont.be16(3) + TestFont.be16(1) + TestFont.be16(0x409)
                + TestFont.be16(1) + TestFont.be16(byteLen) + TestFont.be16(startOffset)
        }
        let hostileName = TestFont.be16(0) + TestFont.be16(maxCount) + TestFont.be16(6) + hostileRecs
        let hostileSFNT = Data(TestFont.assemble(tables: [
            ("head", TestFont.head(upem: 1000)),
            ("hhea", TestFont.hhea(ascender: 800, descender: -200, lineGap: 0, numberOfHMetrics: advances.count)),
            ("maxp", TestFont.maxp(numGlyphs: advances.count)),
            ("hmtx", TestFont.hmtx(advances: advances)),
            ("cmap", TestFont.cmapFormat4()),
            ("name", hostileName),
        ]))
        let hostileMetrics = try FontMetrics(data: hostileSFNT)
        #expect(hostileMetrics.familyNames.count <= 16)
    }

    @Test func cmapScoresUnicodeAboveSymbolRejectsWindowsCodepagesAndBoundsTableLength() throws {
        let u16 = TestFont.be16, u32 = TestFont.be32
        func format4Subtable(firstGlyph: Int) -> [UInt8] {
            var sub = u16(4) + u16(32) + u16(0)
            sub += u16(4) + u16(4) + u16(1) + u16(0)
            sub += u16(0x5A) + u16(0xFFFF)
            sub += u16(0)
            sub += u16(0x41) + u16(0xFFFF)
            sub += u16((firstGlyph - 0x41) & 0xFFFF) + u16(1)
            sub += u16(0) + u16(0)
            return sub
        }
        func makeCmap(_ entries: [(platform: Int, encoding: Int, subtable: [UInt8])]) -> [UInt8] {
            var header = u16(0) + u16(entries.count)
            var body: [UInt8] = []
            let headerLen = 4 + 8 * entries.count
            for entry in entries {
                header += u16(entry.platform) + u16(entry.encoding) + u32(headerLen + body.count)
                body += entry.subtable
            }
            return header + body
        }

        // 1. Windows (3,2) ShiftJIS before (3,1) Unicode BMP must pick (3,1).
        let shiftJISAndUnicode = makeCmap([
            (3, 2, format4Subtable(firstGlyph: 10)),
            (3, 1, format4Subtable(firstGlyph: 34)),
        ])
        let m1 = try FontMetrics(data: TestFont.standard(cmap: shiftJISAndUnicode))
        #expect(m1.glyphID(for: "A") == 34)

        // 2. Windows (3,0) Symbol before (3,1) Unicode BMP must pick (3,1).
        let symbolAndWinUnicode = makeCmap([
            (3, 0, format4Subtable(firstGlyph: 12)),
            (3, 1, format4Subtable(firstGlyph: 34)),
        ])
        let m2 = try FontMetrics(data: TestFont.standard(cmap: symbolAndWinUnicode))
        #expect(m2.glyphID(for: "A") == 34)

        // 3. Windows (3,0) Symbol before (0,3) Unicode BMP must pick (0,3).
        let symbolAndUniBMP = makeCmap([
            (3, 0, format4Subtable(firstGlyph: 12)),
            (0, 3, format4Subtable(firstGlyph: 34)),
        ])
        let m3 = try FontMetrics(data: TestFont.standard(cmap: symbolAndUniBMP))
        #expect(m3.glyphID(for: "A") == 34)

        // 4. Only Windows (3,2) ShiftJIS codepage must be rejected.
        let shiftJISOnly = makeCmap([(3, 2, format4Subtable(firstGlyph: 10))])
        #expect(throws: RostrumError.self) {
            _ = try FontMetrics(data: TestFont.standard(cmap: shiftJISOnly))
        }

        // 5. Pure Windows (3,0) Symbol font still parses as fallback when no Unicode cmap exists.
        let symbolOnly = makeCmap([(3, 0, format4Subtable(firstGlyph: 12))])
        let m5 = try FontMetrics(data: TestFont.standard(cmap: symbolOnly))
        #expect(m5.glyphID(for: "A") == 12)

        // 6. A cmap subtable whose declared length exceeds cmap.length (even if reader.count is larger) must fail.
        var overflowingSub = format4Subtable(firstGlyph: 34)
        overflowingSub.replaceSubrange(2..<4, with: u16(64)) // claims 64 bytes while cmap only has 44
        let overflowingCmap = makeCmap([(3, 1, overflowingSub)])
        let advances = [600] + (0x20...0x7E).map(TestFont.advance(forChar:))
        let sfnt = Data(TestFont.assemble(tables: [
            ("cmap", overflowingCmap),
            ("head", TestFont.head(upem: 1000)),
            ("hhea", TestFont.hhea(ascender: 800, descender: -200, lineGap: 0, numberOfHMetrics: advances.count)),
            ("hmtx", TestFont.hmtx(advances: advances)),
            ("maxp", TestFont.maxp(numGlyphs: advances.count)),
        ]))
        #expect(throws: RostrumError.self) {
            _ = try FontMetrics(data: sfnt)
        }
    }

    @Test func nameTablePrioritizesEnglishAndBoundsReadsToTableLength() throws {
        func u16(_ v: Int) -> [UInt8] { [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
        func utf16BE(_ s: String) -> [UInt8] {
            s.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
        }
        struct NameRec {
            let platform: Int
            let encoding: Int
            let language: Int
            let nameID: Int
            let bytes: [UInt8]
            let customOffset: Int?
            init(_ platform: Int, _ encoding: Int, _ language: Int, _ nameID: Int, _ bytes: [UInt8], customOffset: Int? = nil) {
                self.platform = platform
                self.encoding = encoding
                self.language = language
                self.nameID = nameID
                self.bytes = bytes
                self.customOffset = customOffset
            }
        }
        func makeNameTable(_ records: [NameRec]) -> [UInt8] {
            let storageOffset = 6 + 12 * records.count
            var out: [UInt8] = u16(0) + u16(records.count) + u16(storageOffset)
            var storage: [UInt8] = []
            for rec in records {
                let off = rec.customOffset ?? storage.count
                out += u16(rec.platform) + u16(rec.encoding) + u16(rec.language) + u16(rec.nameID)
                out += u16(rec.bytes.count) + u16(off)
                if rec.customOffset == nil {
                    storage += rec.bytes
                }
            }
            out += storage
            return out
        }
        func makeSFNT(nameTable: [UInt8], trailingTable: (String, [UInt8])? = nil) -> Data {
            let advances = [600] + (0x20...0x7E).map(TestFont.advance(forChar:))
            var tables: [(String, [UInt8])] = [
                ("cmap", TestFont.cmapFormat4()),
                ("head", TestFont.head(upem: 1000)),
                ("hhea", TestFont.hhea(ascender: 800, descender: -200, lineGap: 0, numberOfHMetrics: advances.count)),
                ("hmtx", TestFont.hmtx(advances: advances)),
                ("maxp", TestFont.maxp(numGlyphs: advances.count)),
                ("name", nameTable),
            ]
            if let trailingTable { tables.append(trailingTable) }
            return Data(TestFont.assemble(tables: tables))
        }

        // 1. German (0x0407) records appear BEFORE English (0x0409), with localized
        //    nameID 17 = "Fett" alongside English nameID 17 = "Bold".
        //    English family name must lead, and English "Bold" must permit nameID 16.
        let localizedFirst = makeNameTable([
            NameRec(3, 1, 0x0407, 1, utf16BE("Beispielschrift")),
            NameRec(3, 1, 0x0407, 16, utf16BE("Beispiel Typo")),
            NameRec(3, 1, 0x0407, 17, utf16BE("Fett")),
            NameRec(3, 1, 0x0409, 1, utf16BE("Example Sans")),
            NameRec(3, 1, 0x0409, 16, utf16BE("Example Typo")),
            NameRec(3, 1, 0x0409, 17, utf16BE("Bold")),
        ])
        let metrics = try FontMetrics(data: makeSFNT(nameTable: localizedFirst))
        #expect(metrics.familyNames.first == "Example Sans")
        #expect(metrics.familyNames.contains("Example Typo"))
        #expect(metrics.familyNames.contains("Beispielschrift"))
        #expect(metrics.familyNames.firstIndex(of: "Example Sans")! < metrics.familyNames.firstIndex(of: "Beispielschrift")!)

        // 2. Non-RIBBI English nameID 17 ("Light") still excludes nameID 16 even if
        //    another language says "Regular".
        let splitLight = makeNameTable([
            NameRec(3, 1, 0x0407, 17, utf16BE("Regular")),
            NameRec(3, 1, 0x0409, 1, utf16BE("Calibri Light")),
            NameRec(3, 1, 0x0409, 16, utf16BE("Calibri")),
            NameRec(3, 1, 0x0409, 17, utf16BE("Light")),
        ])
        let splitMetrics = try FontMetrics(data: makeSFNT(nameTable: splitLight))
        #expect(splitMetrics.familyNames == ["Calibri Light"])

        // 3. A name record whose string offset extends past name.length into a
        //    following SFNT table ("zzzz") must be ignored rather than reading out-of-table.
        let stolenBytes = utf16BE("StolenFromNextTable")
        let goodBytes = utf16BE("CleanFamily")
        // Place the clean record at offset 0 (size goodBytes.count), and point the bad
        // record past the padded end of `name` directly into the next table's bytes.
        let paddedGoodLen = (goodBytes.count + 3) & ~3
        let outOfBoundsName = makeNameTable([
            NameRec(3, 1, 0x0409, 1, goodBytes),
            NameRec(3, 1, 0x0409, 1, stolenBytes, customOffset: paddedGoodLen),
        ])
        let boundedMetrics = try FontMetrics(
            data: makeSFNT(nameTable: outOfBoundsName, trailingTable: ("zzzz", stolenBytes))
        )
        #expect(boundedMetrics.familyNames == ["CleanFamily"])
    }

    @Test func fontLibraryRejectsBlankFamilyNamesAndAliases() throws {
        func u32Bytes(_ v: UInt32) -> [UInt8] {
            [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
        }
        func relocate(_ bytes: [UInt8], delta: Int) throws -> [UInt8] {
            var shifted = bytes
            let reader = SFNTReader(bytes: shifted)
            let n = try reader.u16(4)
            for i in 0..<n {
                let rec = 12 + 16 * i
                let oldOff = try reader.u32(rec + 8)
                let newOff = UInt32(oldOff + delta)
                shifted[rec + 8] = UInt8((newOff >> 24) & 0xFF)
                shifted[rec + 9] = UInt8((newOff >> 16) & 0xFF)
                shifted[rec + 10] = UInt8((newOff >> 8) & 0xFF)
                shifted[rec + 11] = UInt8(newOff & 0xFF)
            }
            return shifted
        }
        func makeTTC(_ face0: [UInt8], _ face1: [UInt8]) throws -> Data {
            let headerSize = 20
            let face0Start = headerSize
            let face1Start = face0Start + face0.count
            let header = Array("ttcf".utf8) + u32Bytes(0x0001_0000) + u32Bytes(2)
                + u32Bytes(UInt32(face0Start)) + u32Bytes(UInt32(face1Start))
            return Data(header + (try relocate(face0, delta: face0Start)) + (try relocate(face1, delta: face1Start)))
        }

        // Named font + whitespace aliases must ignore blank aliases and keep valid ones.
        let lib = FontLibrary()
        let primary = try lib.register(
            TestFont.standard(familyName: "NamedFace"),
            aliases: ["", "   \t\n", "ValidAlias"]
        )
        #expect(primary == "NamedFace")
        #expect(lib.metrics(for: "NamedFace") != nil)
        #expect(lib.metrics(for: "ValidAlias") != nil)
        #expect(lib.metrics(for: "") == nil)
        #expect(lib.metrics(for: "   \t\n") == nil)

        // Nameless font with only blank aliases must throw fontCorrupt without mutating.
        let emptyLib = FontLibrary()
        #expect(throws: RostrumError.self) {
            try emptyLib.register(TestFont.standard(), aliases: ["", "   "])
        }
        #expect(emptyLib.isEmpty)

        // Explicit blank face must throw fontCorrupt even when the font has a name table.
        #expect(throws: RostrumError.self) {
            try emptyLib.register(TestFont.standard(familyName: "Real"), face: FontFaceKey(family: "   "))
        }
        #expect(throws: RostrumError.self) {
            try emptyLib.registerEmbedded(TestFont.standard(familyName: "Real"), face: FontFaceKey(family: "  \t"))
        }
        #expect(emptyLib.isEmpty)

        // registerAllFaces with a nameless second face and only whitespace aliases must fail atomically.
        let ttc = try makeTTC([UInt8](TestFont.standard(familyName: "FaceZero")), [UInt8](TestFont.standard()))
        let ttcLib = FontLibrary()
        #expect(throws: RostrumError.self) {
            try ttcLib.registerAllFaces(ttc, aliases: ["   "])
        }
        #expect(ttcLib.isEmpty)
    }

    @Test func fontLibraryDeduplicatesExtractedAndEncodedCachesAcrossAliases() throws {
        func u32Bytes(_ v: UInt32) -> [UInt8] {
            [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
        }
        func relocate(_ bytes: [UInt8], delta: Int) throws -> [UInt8] {
            var shifted = bytes
            let reader = SFNTReader(bytes: shifted)
            let n = try reader.u16(4)
            for i in 0..<n {
                let rec = 12 + 16 * i
                let oldOff = try reader.u32(rec + 8)
                let newOff = UInt32(oldOff + delta)
                shifted[rec + 8] = UInt8((newOff >> 24) & 0xFF)
                shifted[rec + 9] = UInt8((newOff >> 16) & 0xFF)
                shifted[rec + 10] = UInt8((newOff >> 8) & 0xFF)
                shifted[rec + 11] = UInt8(newOff & 0xFF)
            }
            return shifted
        }
        func makeTTC(_ face0: [UInt8], _ face1: [UInt8]) throws -> Data {
            let headerSize = 20
            let face0Start = headerSize
            let face1Start = face0Start + face0.count
            let header = Array("ttcf".utf8) + u32Bytes(0x0001_0000) + u32Bytes(2)
                + u32Bytes(UInt32(face0Start)) + u32Bytes(UInt32(face1Start))
            return Data(header + (try relocate(face0, delta: face0Start)) + (try relocate(face1, delta: face1Start)))
        }
        let face0 = [UInt8](TestFont.standard(familyName: "SharedPrimary"))
        let face1 = [UInt8](TestFont.standard(familyName: "OtherFace"))
        let ttc = try makeTTC(face0, face1)

        let lib = FontLibrary()
        let aliases = ["SharedAlias1", "SharedAlias2", "SharedAlias3"]
        try lib.register(ttc, aliases: aliases, fontIndex: 0)

        let names = ["SharedPrimary"] + aliases
        let extracted0 = try #require(try lib.embeddableSFNTData(for: FontFaceKey(family: names[0])))
        let encoded0 = try #require(lib.encodedSource(for: FontFaceKey(family: names[0])))

        for name in names.dropFirst() {
            let extracted = try #require(try lib.embeddableSFNTData(for: FontFaceKey(family: name)))
            let encoded = try #require(lib.encodedSource(for: FontFaceKey(family: name)))
            #expect(extracted == extracted0)
            #expect(encoded == encoded0)
        }

        // All aliases of the same registered TTC face must share a single extracted & encoded cache entry.
        #expect(lib.cachedExtractedSourceCountForTesting == 1)
        #expect(lib.cachedEncodedSourceCountForTesting == 1)
        #expect(lib.cachedExtractedBytesForTesting == extracted0.count)
        #expect(lib.cachedEncodedBytesForTesting == encoded0.utf8.count)

        // Re-registering one alias with distinct bytes invalidates the cache cleanly without clobbering sibling aliases.
        let replacement = TestFont.standard(familyName: "ReplacementFont")
        try lib.register(replacement, aliases: ["SharedAlias2"])
        let encodedReplaced = try #require(lib.encodedSource(for: FontFaceKey(family: "SharedAlias2")))
        #expect(encodedReplaced == replacement.base64EncodedString())
        #expect(encodedReplaced != encoded0)
        #expect(lib.encodedSource(for: FontFaceKey(family: "SharedPrimary")) == encoded0)
        #expect(lib.encodedSource(for: FontFaceKey(family: "SharedAlias1")) == encoded0)
        #expect(lib.cachedEncodedSourceCountForTesting == 2)
        #expect(lib.cachedEncodedBytesForTesting == encodedReplaced.utf8.count + encoded0.utf8.count)
    }
}

@Suite struct TextMeasurerTests {
    private func measurer() throws -> TextMeasurer {
        TextMeasurer(try FontMetrics(data: TestFont.standard()))
    }

    @Test func greedyWordWrap() throws {
        let t = try measurer()
        // At 10pt: 'a' is 5pt, space 2.5pt. "aaaa bb" = 20 + 2.5 + 10 = 32.5.
        #expect(t.wrap("aaaa bb", pointSize: 10, width: 25) == ["aaaa", "bb"])
        #expect(t.wrap("aaaa bb", pointSize: 10, width: 33) == ["aaaa bb"])
        #expect(t.wrap("", pointSize: 10, width: 25) == [""])
        #expect(t.wrap("one\n\ntwo", pointSize: 10, width: 100) == ["one", "", "two"])
    }

    @Test func oversizedWordsBreakMidWord() throws {
        let t = try measurer()
        // Ten 'a's = 50pt; a 12pt box holds two per line.
        #expect(t.wrap("aaaaaaaaaa", pointSize: 10, width: 12)
                == ["aa", "aa", "aa", "aa", "aa"])
        // Even a box narrower than one character makes progress.
        #expect(t.wrap("aa", pointSize: 10, width: 1) == ["a", "a"])
    }

    @Test func heightIsLineCountTimesLineHeight() throws {
        let t = try measurer()
        #expect(t.height(of: "aaaa bb", pointSize: 10, width: 25) == 20.0)
        #expect(t.height(of: "aaaa bb", pointSize: 10, width: 25, lineSpacing: 1.5) == 30.0)
    }

    @Test func autofitStopsAtTheFirstFittingStep() throws {
        let t = try measurer()
        let fitsAt100 = t.autofit(paragraphs: [("aaaa", 10)], width: 25, height: 10)
        #expect(fitsAt100 == Autofit(fontScale: 100, lineSpacingReduction: 0, fits: true))

        let oneStep = t.autofit(paragraphs: [("aaaa", 10)], width: 25, height: 9.5)
        #expect(oneStep == Autofit(fontScale: 92.5, lineSpacingReduction: 0, fits: true))
    }

    @Test func autofitReportsTheFloorWhenNothingFits() throws {
        let t = try measurer()
        let wall = String(repeating: "a ", count: 400)
        let floor = t.autofit(paragraphs: [(wall, 18)], width: 20, height: 10)
        #expect(floor.fontScale == 25)
        #expect(floor.lineSpacingReduction == 20)
        #expect(!floor.fits)
    }

    @Test func fitTextWritesComputedNormAutofit() throws {
        let deck = try Presentation()
        let frame = Rect(x: .inches(1), y: .inches(1), width: .inches(2), height: .inches(0.5))
        let box = try deck.slides[0].shapes.addTextBox(frame)
        let text = box.textFrame!
        text.setMargins(left: .zero, top: .zero, right: .zero, bottom: .zero)
        text.text = "A sentence long enough that eighteen point text overflows half an inch"
        text.paragraphs[0].runs[0].fontSize = 18

        let result = box.fitText(using: try FontMetrics(data: TestFont.standard()))!
        #expect(result.fontScale < 100)

        let bodyPr = try #require(text.txBody.firstChild(named: "a:bodyPr"))
        let normAutofit = try #require(bodyPr.firstChild(named: "a:normAutofit"))
        #expect(normAutofit[attribute: "fontScale"]
                == String(Int((result.fontScale * 1000).rounded())))

        // The computed autofit round-trips and the deck stays valid.
        let reopened = try Presentation(data: try deck.serializedData())
        let reopenedBodyPr = try reopened.slides[0].shapes[0].textFrame!.txBody
            .firstChild(named: "a:bodyPr")
        #expect(reopenedBodyPr?.firstChild(named: "a:normAutofit")?[attribute: "fontScale"]
                == normAutofit[attribute: "fontScale"])
        #expect(try deck.validate().isEmpty)
    }

    @Test func fitTextAt100PercentLeavesABareNormAutofit() throws {
        let deck = try Presentation()
        let frame = Rect(x: .inches(1), y: .inches(1), width: .inches(6), height: .inches(2))
        let box = try deck.slides[0].shapes.addTextBox(frame)
        box.textFrame!.text = "Fits"
        let result = box.fitText(using: try FontMetrics(data: TestFont.standard()))!
        #expect(result == Autofit(fontScale: 100, lineSpacingReduction: 0, fits: true))
        let normAutofit = box.textFrame!.txBody.firstChild(named: "a:bodyPr")?
            .firstChild(named: "a:normAutofit")
        #expect(normAutofit != nil)
        #expect(normAutofit?[attribute: "fontScale"] == nil)
        #expect(normAutofit?[attribute: "lnSpcReduction"] == nil)
    }
}

/// A real font from the host, when one exists (CI installs DejaVu on Linux;
/// macOS ships Arial/Helvetica). Pure sanity oracle — the deterministic
/// coverage lives above with the synthetic fonts.
private let realFontURL: URL? = [
    "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
    "/usr/share/fonts/TTF/DejaVuSans.ttf",
    "/System/Library/Fonts/Supplemental/Arial.ttf",
    "/System/Library/Fonts/Helvetica.ttc",
].map { URL(fileURLWithPath: $0) }.first { FileManager.default.fileExists(atPath: $0.path) }

@Suite struct RealFontOracleTests {
    @Test(.enabled(if: realFontURL != nil))
    func realFontsParseAndMeasureSanely() throws {
        let m = try FontMetrics(contentsOf: realFontURL!)
        #expect((16...16384).contains(m.unitsPerEm))
        #expect(m.width(of: "WWW", pointSize: 12) > m.width(of: "iii", pointSize: 12))
        let lineHeight = m.lineHeight(pointSize: 12)
        #expect(lineHeight > 8 && lineHeight < 24)
        let wrapped = TextMeasurer(m).wrap(
            "The quick brown fox jumps over the lazy dog", pointSize: 12, width: 100)
        #expect(wrapped.count >= 2)
    }
}
