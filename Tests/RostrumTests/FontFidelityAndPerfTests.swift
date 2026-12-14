import Foundation
import Testing
@testable import Rostrum

@Suite("Font OpenType fidelity and hot-path parity")
struct FontFidelityAndPerfTests {
    /// Format-4 cmap mapping PUA 0xF020...0xF07E → glyphs 1...95 under given (platform, encoding).
    private static func puaCmapFormat4(platform: Int, encoding: Int) -> [UInt8] {
        var sub = TestFont.be16(4) + TestFont.be16(32) + TestFont.be16(0)
        sub += TestFont.be16(4) + TestFont.be16(4) + TestFont.be16(1) + TestFont.be16(0)
        sub += TestFont.be16(0xF07E) + TestFont.be16(0xFFFF)
        sub += TestFont.be16(0)
        sub += TestFont.be16(0xF020) + TestFont.be16(0xFFFF)
        sub += TestFont.be16((1 - 0xF020) & 0xFFFF) + TestFont.be16(1)
        sub += TestFont.be16(0) + TestFont.be16(0)
        return TestFont.be16(0) + TestFont.be16(1) + TestFont.be16(platform) + TestFont.be16(encoding)
            + TestFont.be32(12) + sub
    }

    private static func os2(version: Int, fsSelection: Int) -> [UInt8] {
        var t = [UInt8](repeating: 0, count: 78)
        t.replaceSubrange(0..<2, with: TestFont.be16(version))
        t.replaceSubrange(62..<64, with: TestFont.be16(fsSelection))
        t.replaceSubrange(68..<70, with: TestFont.be16(750))
        t.replaceSubrange(70..<72, with: TestFont.be16((-250) & 0xFFFF))
        t.replaceSubrange(72..<74, with: TestFont.be16(100))
        return t
    }

    /// Minimal GPOS table under script `scriptTag` with one PairPos Format 2 lookup
    /// (`v1 = 4, v2 = 0`) that kerns `(leftGlyph, rightGlyph)` by `xAdvance`.
    private static func pairPosFormat2GPOS(
        scriptTag: String, leftGlyph: Int, rightGlyph: Int, xAdvance: Int
    ) -> [UInt8] {
        let u = TestFont.be16
        // Header (10): major=1, minor=0, ScriptList=10, FeatureList=30, LookupList=44
        var gpos = u(1) + u(0) + u(10) + u(30) + u(44)
        // ScriptList at 10 (20 bytes): 1 script -> offset 8 -> DefaultLangSys at +4 -> feature 0
        gpos += u(1) + Array(scriptTag.utf8) + u(8)
        gpos += u(4) + u(0) + u(0) + u(0xFFFF) + u(1) + u(0)
        // FeatureList at 30 (14 bytes): 1 feature "kern" -> lookup 0
        gpos += u(1) + Array("kern".utf8) + u(8)
        gpos += u(0) + u(1) + u(0)
        // LookupList at 44: 1 lookup at +4
        gpos += u(1) + u(4)
        // Lookup 0 at 48 (8 bytes header): type=2 (PairPos), flags=0, subtableCount=1, subtable at +8
        gpos += u(2) + u(0) + u(1) + u(8)
        // PairPos Format 2 at 56:
        // header=16 + class1Count(2) * class2Count(2) * 2B = 24 bytes -> coverage at +24, classDef1 at +30, classDef2 at +38
        gpos += u(2) // format 2
        gpos += u(24) // coverage offset
        gpos += u(4) // valueFormat1 = XAdvance
        gpos += u(0) // valueFormat2 = 0
        gpos += u(30) // classDef1 offset
        gpos += u(38) // classDef2 offset
        gpos += u(2) // class1Count = 2
        gpos += u(2) // class2Count = 2
        // Class1[0]: [0, 0]; Class1[1]: [0, xAdvance]
        gpos += u(0) + u(0)
        gpos += u(0) + u(xAdvance & 0xFFFF)
        // Coverage at +24 (6 bytes): format=1, count=1, glyph=leftGlyph
        gpos += u(1) + u(1) + u(leftGlyph)
        // ClassDef1 at +30 (8 bytes): format=1, start=leftGlyph, count=1, class=1
        gpos += u(1) + u(leftGlyph) + u(1) + u(1)
        // ClassDef2 at +38 (8 bytes): format=1, start=rightGlyph, count=1, class=1
        gpos += u(1) + u(rightGlyph) + u(1) + u(1)
        return gpos
    }

    @Test func windowsSymbolCmapResolvesLegacyBytesViaPUAFallbackWithoutAffectingUnicodeCmaps() throws {
        // Wingdings/Symbol (3, 0) font mapping 0xF020...0xF07E -> glyphs 1...95.
        let symbolFont = try FontMetrics(data: TestFont.standard(cmap: Self.puaCmapFormat4(platform: 3, encoding: 0)))
        let expectedBulletGlyph = 0x6C - 0x20 + 1 // 'l' (0x6C) -> Wingdings round bullet
        #expect(symbolFont.glyphID(for: Unicode.Scalar(0xF06C)!) == expectedBulletGlyph)
        #expect(symbolFont.glyphID(for: Unicode.Scalar(0x6C)!) == expectedBulletGlyph)
        #expect(symbolFont.advance(of: Unicode.Scalar(0x6C)!) == symbolFont.advance(of: Unicode.Scalar(0xF06C)!))
        #expect(symbolFont.glyphID(for: Unicode.Scalar(0x20)!) == 1)
        #expect(symbolFont.glyphID(for: Unicode.Scalar(0x0100)!) == 0)

        // Standard Unicode (3, 1) font with only PUA mappings must NOT remap ASCII 'l' (0x6C).
        let unicodeFont = try FontMetrics(data: TestFont.standard(cmap: Self.puaCmapFormat4(platform: 3, encoding: 1)))
        #expect(unicodeFont.glyphID(for: Unicode.Scalar(0xF06C)!) == expectedBulletGlyph)
        #expect(unicodeFont.glyphID(for: Unicode.Scalar(0x6C)!) == 0)
    }

    @Test func os2VersionGatesUseTypoMetricsAndObliqueFlags() throws {
        // OS/2 v3: bits 0x80 (USE_TYPO_METRICS) and 0x200 (OBLIQUE) are reserved and must be ignored.
        let v3Reserved = try FontMetrics(data: TestFont.standard(os2: Self.os2(version: 3, fsSelection: 0x0280)))
        #expect(v3Reserved.isItalic == false)
        #expect(v3Reserved.typoMetrics?.useTypo == false)
        #expect(v3Reserved.lineHeight(pointSize: 1000) == 1000) // hhea 800 - (-200) + 0

        // OS/2 v3 with classic ITALIC bit (0x001) remains italic.
        let v3Italic = try FontMetrics(data: TestFont.standard(os2: Self.os2(version: 3, fsSelection: 0x0001)))
        #expect(v3Italic.isItalic == true)
        #expect(v3Italic.typoMetrics?.useTypo == false)

        // OS/2 v4: bits 0x80 and 0x200 are active.
        let v4Active = try FontMetrics(data: TestFont.standard(os2: Self.os2(version: 4, fsSelection: 0x0280)))
        #expect(v4Active.isItalic == true)
        #expect(v4Active.typoMetrics?.useTypo == true)
        #expect(v4Active.lineHeight(pointSize: 1000) == 1100) // typo 750 - (-250) + 100
    }

    @Test func arabicGPOSFallsBackToDFLTAndSkipsBoundaryGlyphs() throws {
        // Arabic GPOS under DFLT only must resolve pair lookups via DFLT fallback.
        let dfltGPOS = Self.pairPosFormat2GPOS(scriptTag: "DFLT", leftGlyph: 1, rightGlyph: 2, xAdvance: -120)
        let parsed = FontLayoutTables(tables: ["GPOS": dfltGPOS])
        #expect(parsed.arabicPairs.count == 1)
        let firstLookup = try #require(parsed.arabicPairs.first)
        let firstTable = try #require(firstLookup.content.first)
        let pair = try firstTable.pair(1, 2)
        #expect(pair?.first.advance == -120)
        #expect(pair?.second.advance == 0)

        // PairPos Format 2 with valueFormat2 = 4 (second-glyph XAdvance) kerning (0, 1) by -250:
        // a newline boundary glyph (id == 0, boundary == true) must NOT kern onto the following Arabic glyph.
        let baScalar = 0x0628 // ARABIC LETTER BEH -> glyph 1
        var sub = TestFont.be16(4) + TestFont.be16(32) + TestFont.be16(0)
        sub += TestFont.be16(4) + TestFont.be16(4) + TestFont.be16(1) + TestFont.be16(0)
        sub += TestFont.be16(baScalar) + TestFont.be16(0xFFFF)
        sub += TestFont.be16(0)
        sub += TestFont.be16(baScalar) + TestFont.be16(0xFFFF)
        sub += TestFont.be16((1 - baScalar) & 0xFFFF) + TestFont.be16(1)
        sub += TestFont.be16(0) + TestFont.be16(0)
        let arabCmap = TestFont.be16(0) + TestFont.be16(1) + TestFont.be16(3) + TestFont.be16(1) + TestFont.be32(12) + sub
        let u = TestFont.be16
        var boundaryGPOS = u(1) + u(0) + u(10) + u(30) + u(44)
        boundaryGPOS += u(1) + Array("arab".utf8) + u(8) + u(4) + u(0) + u(0) + u(0xFFFF) + u(1) + u(0)
        boundaryGPOS += u(1) + Array("kern".utf8) + u(8) + u(0) + u(1) + u(0)
        boundaryGPOS += u(1) + u(4)
        boundaryGPOS += u(2) + u(0) + u(1) + u(8)
        // PairPos Format 2: valueFormat1 = 0, valueFormat2 = 4 (second XAdvance)
        boundaryGPOS += u(2) + u(24) + u(0) + u(4) + u(30) + u(38) + u(2) + u(2)
        boundaryGPOS += u(0) + u(0) + u(0) + u((-250) & 0xFFFF)
        boundaryGPOS += u(1) + u(1) + u(0) // coverage: glyph 0
        boundaryGPOS += u(1) + u(0) + u(1) + u(1) // classDef1: glyph 0 -> class 1
        boundaryGPOS += u(1) + u(1) + u(1) + u(1) // classDef2: glyph 1 -> class 1
        var tables: [(tag: String, data: [UInt8])] = [
            ("head", TestFont.head(upem: 1000)),
            ("hhea", TestFont.hhea(ascender: 800, descender: -200, lineGap: 0, numberOfHMetrics: 2)),
            ("maxp", TestFont.maxp(numGlyphs: 2)),
            ("hmtx", TestFont.hmtx(advances: [600, 500])),
            ("cmap", arabCmap),
            ("GPOS", boundaryGPOS),
        ]
        tables.sort { $0.tag < $1.tag }
        let font = try FontMetrics(data: Data(TestFont.assemble(tables: tables)))
        // U+0628 + LF (boundary glyph id 0) + U+0628
        let run = TextShaper(font).shape("\u{0628}\n\u{0628}", pointSize: 1000, kerning: true)
        #expect(run.glyphs.count == 2)
        // Neither BEH glyph should have been kerned by -250 from the synthetic LF boundary glyph.
        #expect(run.glyphs.allSatisfy { $0.advance == 500 })
    }

    @Test func textMeasurerHeightAutofitAndNonZeroSliceFontMetricsPreserveExactParity() throws {
        let raw = TestFont.standard()
        // Non-zero startIndex Data slice exercises zero-copy SFNTReader slice normalization.
        let padded = Data([0xDE, 0xAD, 0xBE, 0xEF]) + raw
        let slice = padded[4..<padded.count]
        let metrics = try FontMetrics(data: slice)
        let measurer = TextMeasurer(metrics)

        let samples = [
            "",
            "   ",
            "Hello world",
            "Alpha\n\nBeta   Gamma  Delta",
            "Supercalifragilisticexpialidocious short WWWWWWWWWWWWW",
            "a b c d e f g h i j k l m n o p q r s t u v w x y z",
        ]
        for text in samples {
            for width in [12.0, 40.0, 100.0, 300.0] {
                let expected = Double(measurer.wrap(text, pointSize: 18, width: width).count)
                    * metrics.lineHeight(pointSize: 18) * 1.2
                let actual = measurer.height(of: text, pointSize: 18, width: width, lineSpacing: 1.2)
                #expect(actual == expected)
            }
        }

        // FontFaceKey ASCII fast path and non-ASCII fallback parity.
        #expect(FontFaceKey(family: "Calibri") == FontFaceKey(family: "CALIBRI"))
        #expect(FontFaceKey(family: "Helvetica Neue", bold: true) == FontFaceKey(family: "helvetica neue", bold: true))
        #expect(FontFaceKey(family: "Éclair") == FontFaceKey(family: "éclair"))

        let lib = FontLibrary()
        try lib.register(raw, aliases: ["Calibri"])
        let key = FontFaceKey(family: "CALIBRI", bold: true, italic: false)
        let resolvedFace = try #require(lib.previewFace(for: key))
        #expect(lib.metrics(for: resolvedFace)?.unitsPerEm == metrics.unitsPerEm)
        #expect(lib.previewMetrics(for: key)?.unitsPerEm == metrics.unitsPerEm)
    }
}
