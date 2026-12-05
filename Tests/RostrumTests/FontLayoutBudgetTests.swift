import Foundation
import Testing
@testable import Rostrum

@Suite struct FontLayoutBudgetTests {
    /// Many coverage glyphs alias one LigatureSet, whose entries alias a single
    /// Ligature. Its byte size is linear while naive expansion is multiplicative.
    private func aliasedLigatures(sets: Int, copies: Int, repeatedRanges: Int = 0) -> [UInt8] {
        let u16 = TestFont.be16
        var bytes = u16(1) + u16(0) + u16(10) + u16(30) + u16(44)
        bytes += u16(1) + Array("latn".utf8) + u16(8)
        bytes += u16(4) + u16(0) + u16(0) + u16(65535) + u16(1) + u16(0)
        bytes += u16(1) + Array("liga".utf8) + u16(8) + u16(0) + u16(1) + u16(0)
        bytes += u16(1) + u16(4) + u16(4) + u16(0) + u16(1) + u16(8)
        let coverage = 6 + 2 * sets
        let coverageSize = repeatedRanges == 0 ? 4 + 2 * sets : 4 + 6 * repeatedRanges
        let set = coverage + coverageSize
        bytes += u16(1) + u16(coverage) + u16(sets)
        for _ in 0..<sets { bytes += u16(set) }
        if repeatedRanges == 0 {
            bytes += u16(1) + u16(sets)
            for glyph in 1...sets { bytes += u16(glyph) }
        } else {
            bytes += u16(2) + u16(repeatedRanges)
            for _ in 0..<repeatedRanges { bytes += u16(1) + u16(sets) + u16(0) }
        }
        bytes += u16(copies)
        for _ in 0..<copies { bytes += u16(2 + 2 * copies) }
        bytes += u16(300) + u16(2) + u16(301)
        return bytes
    }

    @Test func aliasedOffsetsAreRefusedBeforeUnboundedExpansion() {
        let bytes = aliasedLigatures(sets: 256, copies: 256)
        #expect(bytes.count == 1610)
        let parsed = FontLayoutTables(tables: ["GSUB": bytes])
        #expect(parsed.ligatureLookups.isEmpty)
        #expect(parsed.diagnostics.contains("GSUB layout expansion exceeds the parsing budget"))
        #expect(parsed.diagnostics == FontLayoutTables(tables: ["GSUB": bytes]).diagnostics)
    }

    @Test func repeatedCoverageRangesShareTheSameWorkBudget() {
        let bytes = aliasedLigatures(sets: 256, copies: 1, repeatedRanges: 4096)
        let parsed = FontLayoutTables(tables: ["GSUB": bytes])
        #expect(parsed.ligatureLookups.isEmpty)
        #expect(parsed.diagnostics.contains("GSUB layout expansion exceeds the parsing budget"))
    }

    @Test func smallSharedOffsetsRemainSupported() {
        let parsed = FontLayoutTables(tables: ["GSUB": aliasedLigatures(sets: 2, copies: 2)])
        #expect(parsed.diagnostics.isEmpty)
        #expect(parsed.ligatureLookups.flatMap { $0.content.values }.reduce(0) { $0 + $1.count } == 4)
    }

    @Test func registrationWithOverBudgetLayoutUsesDiagnosedFallback() throws {
        let advances = [600] + (0x20...0x7E).map(TestFont.advance(forChar:))
        let font = Data(TestFont.assemble(tables: [
            ("head", TestFont.head(upem: 1000)),
            ("hhea", TestFont.hhea(ascender: 800, descender: -200, lineGap: 0, numberOfHMetrics: 96)),
            ("maxp", TestFont.maxp(numGlyphs: 96)), ("hmtx", TestFont.hmtx(advances: advances)),
            ("cmap", TestFont.cmapFormat4()), ("GSUB", aliasedLigatures(sets: 256, copies: 256)),
        ]))
        let fonts = FontLibrary()
        try fonts.register(font, aliases: ["Bounded"])
        let metrics = try #require(fonts.metrics(for: "Bounded"))
        let shaped = TextShaper(metrics).shape("AB", pointSize: 10)
        #expect(shaped.width == metrics.width(of: "AB", pointSize: 10))
        #expect(shaped.diagnostics.contains(.unsupportedLayoutFeature("GSUB layout expansion exceeds the parsing budget")))
        #expect(!shaped.isSupported)
    }

    @Test func malformedSecondGSUBLookupClearsEarlierLigatureLookups() {
        let u16 = TestFont.be16
        // Header (10) + ScriptList (20) + FeatureList (16) + LookupList (offset 46)
        var bytes: [UInt8] = []
        bytes += u16(1); bytes += u16(0) // majorVersion=1, minorVersion=0
        bytes += u16(10); bytes += u16(30); bytes += u16(46) // ScriptList=10, FeatureList=30, LookupList=46
        // ScriptList at 10 (20 bytes): 1 script "latn" at +8 -> LangSys at +4 with 1 feature (0)
        bytes += u16(1); bytes += Array("latn".utf8); bytes += u16(8)
        bytes += u16(4); bytes += u16(0) // defaultLangSys=+4, langSysCount=0
        bytes += u16(0); bytes += u16(65535); bytes += u16(1); bytes += u16(0) // required=none, featureCount=1, [0]
        // FeatureList at 30 (16 bytes): 1 feature "liga" at +8 referencing lookups [0, 1]
        bytes += u16(1); bytes += Array("liga".utf8); bytes += u16(8)
        bytes += u16(0); bytes += u16(2); bytes += u16(0); bytes += u16(1)
        // LookupList at 46: 2 lookups at +6 (valid Type 4) and +38 (malformed Type 4)
        bytes += u16(2); bytes += u16(6); bytes += u16(38)
        // Lookup 0 at +6 (32 bytes): Type 4, flag 0, 1 subtable at +8
        bytes += u16(4); bytes += u16(0); bytes += u16(1); bytes += u16(8)
        // Subtable 0 (24 bytes): format=1, cov=+8, ligSetCount=1, ligSet=+14
        bytes += u16(1); bytes += u16(8); bytes += u16(1); bytes += u16(14)
        // Coverage at +8 (6 bytes): format=1, count=1, glyph=1
        bytes += u16(1); bytes += u16(1); bytes += u16(1)
        // LigatureSet at +14 (10 bytes): count=1, lig=+4 -> ligGlyph=3, compCount=2, comp=[2]
        bytes += u16(1); bytes += u16(4)
        bytes += u16(3); bytes += u16(2); bytes += u16(2)
        // Lookup 1 at +38: Type 4, flag 0, 1 subtable at +8 with invalid format=99 (throws corrupt, not budget)
        bytes += u16(4); bytes += u16(0); bytes += u16(1); bytes += u16(8)
        bytes += u16(99); bytes += u16(0); bytes += u16(0)

        let parsed = FontLayoutTables(tables: ["GSUB": bytes])
        #expect(parsed.diagnostics.contains("Malformed or unsupported GSUB Latin layout table"))
        #expect(parsed.ligatureLookups.isEmpty)
    }

    private func pairPosFormat1GPOS(firstGlyphs: [Int], pairs: [(second: Int, advance: Int)]) -> [UInt8] {
        let u16 = TestFont.be16
        let s16: (Int) -> [UInt8] = { TestFont.be16(Int(UInt16(bitPattern: Int16($0)))) }
        var bytes: [UInt8] = []
        // Header (10) + ScriptList (20) + FeatureList (14) + LookupList (at 44)
        bytes += u16(1) + u16(0) + u16(10) + u16(30) + u16(44)
        // ScriptList at 10 (20 bytes): "latn"
        bytes += u16(1) + Array("latn".utf8) + u16(8)
        bytes += u16(4) + u16(0)
        bytes += u16(0) + u16(65535) + u16(1) + u16(0)
        // FeatureList at 30 (14 bytes): "kern" -> lookup 0
        bytes += u16(1) + Array("kern".utf8) + u16(8)
        bytes += u16(0) + u16(1) + u16(0)
        // LookupList at 44: 1 lookup at +4 -> Type 2, flag 0, 1 subtable at +8
        bytes += u16(1) + u16(4)
        bytes += u16(2) + u16(0) + u16(1) + u16(8)
        // Subtable (PairPosFormat1): format=1, covOffset, v1=4 (xAdvance), v2=0, pairSetCount
        let covOffset = 10 + 2 * firstGlyphs.count
        let covSize = 4 + 2 * firstGlyphs.count
        let setOffset = covOffset + covSize
        bytes += u16(1) + u16(covOffset) + u16(4) + u16(0) + u16(firstGlyphs.count)
        for _ in firstGlyphs { bytes += u16(setOffset) }
        // Coverage Format 1
        bytes += u16(1) + u16(firstGlyphs.count)
        for g in firstGlyphs { bytes += u16(g) }
        // Shared PairSet: count + (secondGlyph, xAdvance) records
        bytes += u16(pairs.count)
        for p in pairs { bytes += u16(p.second) + s16(p.advance) }
        return bytes
    }

    @Test func pairPosFormat1RequiresSortedSecondGlyphsAndSupportsBinarySearch() throws {
        // Unsorted secondGlyphs must be refused as malformed GPOS.
        let unsorted = pairPosFormat1GPOS(firstGlyphs: [1], pairs: [(20, -40), (10, -50)])
        let parsedUnsorted = FontLayoutTables(tables: ["GPOS": unsorted])
        #expect(parsedUnsorted.diagnostics.contains("Malformed or unsupported GPOS Latin layout table"))
        #expect(parsedUnsorted.pairLookups.isEmpty)

        // Duplicate secondGlyphs must also be refused.
        let duplicate = pairPosFormat1GPOS(firstGlyphs: [1], pairs: [(10, -40), (10, -50)])
        let parsedDup = FontLayoutTables(tables: ["GPOS": duplicate])
        #expect(parsedDup.diagnostics.contains("Malformed or unsupported GPOS Latin layout table"))
        #expect(parsedDup.pairLookups.isEmpty)

        // Large sorted PairSet aliased across two first glyphs resolves hits and misses accurately.
        let count = 4096
        let pairs: [(Int, Int)] = (1...count).map { g in
            let adv = g == 1 ? -10 : (g == 2048 ? -20 : (g == count ? -30 : -5))
            return (g, adv)
        }
        let sorted = pairPosFormat1GPOS(firstGlyphs: [1, 2], pairs: pairs)
        let parsedSorted = FontLayoutTables(tables: ["GPOS": sorted])
        #expect(parsedSorted.diagnostics.isEmpty)
        let table = try #require(parsedSorted.pairLookups.first?.content.first)
        #expect(try table.pair(1, 1)?.first.advance == -10)
        #expect(try table.pair(1, 2048)?.first.advance == -20)
        #expect(try table.pair(2, count)?.first.advance == -30)
        #expect(try table.pair(1, 0) == nil)
        #expect(try table.pair(1, count + 1) == nil)
        #expect(try table.pair(3, 1) == nil)
    }
}
