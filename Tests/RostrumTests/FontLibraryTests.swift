import Foundation
import Testing
@testable import Rostrum

@Suite struct FontLibraryTests {
    @Test func previewFallbackIsExplicitStyleAwareAndNeverAnExactAlias() throws {
        let library = FontLibrary()
        let missing = FontFaceKey(family: "Missing", bold: true)
        try library.register(TestFont.standard(familyName: "Fallback"))
        try library.register(TestFont.standard(), face: .init(family: "Fallback", bold: true))
        #expect(library.previewFace(for: missing) == nil)
        library.previewFallbackFamily = "Fallback"
        #expect(library.previewFace(for: missing) == .init(family: "Fallback", bold: true))
        #expect(library.metrics(for: missing) == nil)
        #expect(library.data(for: missing) == nil)
        try library.register(TestFont.standard(), aliases: ["Missing"])
        #expect(library.previewFace(for: missing) == .init(family: "Missing"))
        library.previewFallbackFamily = "Not registered"
        #expect(library.previewFace(for: .init(family: "Other")) == nil)
    }
    @Test func registersUnderNameTableFamily() throws {
        let library = FontLibrary()
        let primary = try library.register(TestFont.standard(familyName: "Test Sans"))
        #expect(primary == "Test Sans")
        #expect(library.metrics(for: "test sans") != nil)
        #expect(library.metrics(for: "TEST SANS")?.advance(of: "W") == 900)
        #expect(library.metrics(for: "Helvetica") == nil)
        #expect(!library.isEmpty)
    }

    @Test func namelessFontsNeedAliases() throws {
        let library = FontLibrary()
        #expect(throws: RostrumError.self) {
            try library.register(TestFont.standard())
        }
        let primary = try library.register(TestFont.standard(), aliases: ["Body Face"])
        #expect(primary == "Body Face")
        #expect(library.metrics(for: "body face") != nil)
    }

    @Test func familyNamesParseFromTheNameTable() throws {
        let metrics = try FontMetrics(data: TestFont.standard(familyName: "Test Sans"))
        #expect(metrics.familyNames == ["Test Sans"])
        #expect(try FontMetrics(data: TestFont.standard()).familyNames.isEmpty)
    }

    @Test func familyNamesPreferUnicodeRecordsAndSkipNonASCIIMacRecords() throws {
        let advances = [600] + (0x20...0x7E).map(TestFont.advance(forChar:))
        let font = Data(TestFont.assemble(tables: [
            ("head", TestFont.head(upem: 1000)),
            ("hhea", TestFont.hhea(ascender: 800, descender: -200, lineGap: 0,
                                   numberOfHMetrics: advances.count)),
            ("maxp", TestFont.maxp(numGlyphs: advances.count)),
            ("hmtx", TestFont.hmtx(advances: advances)),
            ("cmap", TestFont.cmapFormat4()),
            ("name", TestFont.nameTable(records: [
                (nameID: 1, platform: 1, value: "Grüßen"),       // non-ASCII Mac: skipped
                (nameID: 1, platform: 1, value: "Test Sans"),     // ASCII Mac: deduped below
                (nameID: 1, platform: 3, value: "Test Sans"),     // Windows family
                (nameID: 16, platform: 3, value: "Test Family"),  // typographic family
                (nameID: 2, platform: 3, value: "Bold"),          // subfamily: ignored
            ])),
        ]))
        let metrics = try FontMetrics(data: font)
        #expect(metrics.familyNames == ["Test Sans", "Test Family"])
    }

    @Test func registerAllFacesRegistersEveryFaceInTTCAtomically() throws {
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

        let face0 = [UInt8](TestFont.standard(familyName: "TTC One"))
        let face1 = [UInt8](TestFont.standard(familyName: "TTC Two"))
        let ttc = try makeTTC(face0, face1)

        let library = FontLibrary()
        let registered = try library.registerAllFaces(ttc)
        #expect(registered == ["TTC One", "TTC Two"])
        #expect(library.metrics(for: "TTC One") != nil)
        #expect(library.metrics(for: "TTC Two") != nil)

        // Standalone single-face font still works identically.
        let single = FontLibrary()
        #expect(try single.registerAllFaces(TestFont.standard(familyName: "Single Face")) == ["Single Face"])
        #expect(single.metrics(for: "Single Face") != nil)

        // Atomicity: a nameless second face fails without registering face 0.
        let badSecond = [UInt8](TestFont.standard())
        let badTTC = try makeTTC(face0, badSecond)
        let atomicLib = FontLibrary()
        #expect(throws: RostrumError.self) {
            _ = try atomicLib.registerAllFaces(badTTC)
        }
        #expect(atomicLib.isEmpty)

        // Corrupt ttcf headers (zero faces or truncated offsets) throw RostrumError.
        let zeroFaces = Data(Array("ttcf".utf8) + u32Bytes(0x0001_0000) + u32Bytes(0))
        #expect(throws: RostrumError.self) {
            _ = try atomicLib.registerAllFaces(zeroFaces)
        }
        let truncated = Data(Array("ttcf".utf8) + u32Bytes(0x0001_0000) + u32Bytes(4) + u32Bytes(20))
        #expect(throws: RostrumError.self) {
            _ = try atomicLib.registerAllFaces(truncated)
        }
    }
}

@Suite struct MeasuredBuildersTests {
    /// The font size of the shape holding `text` on the deck's last slide.
    private func runSize(_ deck: Presentation, text: String, effective: Bool = false) throws -> Double? {
        let slide = try deck.slides[deck.slides.count - 1]
        for shape in slide.shapes.all {
            guard let tf = shape.textFrame, tf.text == text else { continue }
            guard let size = tf.paragraphs.first?.runs.first?.fontSize else { return nil }
            let autofit = tf.txBody.firstChild(named: "a:bodyPr")?.firstChild(named: "a:normAutofit")
            let scale = autofit?[attribute: "fontScale"].flatMap(Double.init) ?? 100_000
            return effective ? size * scale / 100_000 : size
        }
        return nil
    }

    /// Register the standard test font under the deck's own style names, so
    /// every builder role resolves to it.
    private func registerTestFont(in deck: Presentation) throws {
        try deck.fonts.register(TestFont.standard(),
                                aliases: [deck.style.headingFont, deck.style.bodyFont])
        for family in Set([deck.style.headingFont, deck.style.bodyFont]) {
            try deck.fonts.register(TestFont.standard(), face: FontFaceKey(family: family, bold: true))
        }
    }

    @Test func narrowTitleKeepsDisplaySizeWhenMeasured() throws {
        // 46 'i's: past the >44-character heuristic threshold, but at 200/1000
        // units per glyph genuinely narrow — measurement keeps the large size
        // the character count would have thrown away.
        let narrowTitle = String(repeating: "i", count: 46)

        let estimated = try Presentation()
        try estimated.titleSlide(narrowTitle)
        let heuristicSize = try #require(try runSize(estimated, text: narrowTitle))
        #expect(heuristicSize == 60)

        let measured = try Presentation()
        try registerTestFont(in: measured)
        try measured.titleSlide(narrowTitle)
        let measuredSize = try #require(try runSize(measured, text: narrowTitle, effective: true))
        #expect(measuredSize > heuristicSize)
    }

    @Test func wideTitleShrinksWhenMeasured() throws {
        // 28 'W's: at/under every character threshold (so the heuristic keeps
        // the full display size), but at 900/1000 units per glyph genuinely
        // wide — measurement steps down where the character count would not.
        let wideTitle = String(repeating: "W", count: 28)

        let estimated = try Presentation()
        try estimated.titleSlide(wideTitle)
        let heuristicSize = try #require(try runSize(estimated, text: wideTitle))
        #expect(heuristicSize == estimated.style.type(.display).sizePt)

        let measured = try Presentation()
        try registerTestFont(in: measured)
        try measured.titleSlide(wideTitle)
        let measuredSize = try #require(try runSize(measured, text: wideTitle, effective: true))
        #expect(measuredSize < heuristicSize)
    }

    @Test func unregisteredFallbackPathIsDeterministic() throws {
        // Proves the heuristic path is deterministic across separate builds.
        // (Byte-identity with PRE-metrics output cannot be proven by this —
        // that contract is pinned value-by-value in fallbackLaddersArePinned
        // and was established by diff review at the M2 commit.)
        func build() throws -> Data {
            let deck = try Presentation()
            try deck.titleSlide("A title long enough to cross the fitting thresholds easily")
            try deck.quoteSlide(String(repeating: "measure twice, cut once. ", count: 12),
                                attribution: "Everyone")
            return try deck.serializedData()
        }
        #expect(try build() == build())
    }

    @Test func fallbackLaddersArePinned() throws {
        // Pins the character-count ladder an empty library falls back to —
        // the concrete values that keep no-fonts output identical to the
        // pre-metrics builders. If a refactor moves a rung, this fails.
        func titleSize(characters: Int) throws -> Double? {
            let deck = try Presentation()
            let title = String(repeating: "x", count: characters)
            try deck.titleSlide(title)
            return try runSize(deck, text: title)
        }
        let display = try Presentation().style.type(.display).sizePt
        #expect(try titleSize(characters: 20) == display)   // ≤28 chars: full display
        #expect(try titleSize(characters: 40) == 74)        // >28: first rung
        #expect(try titleSize(characters: 46) == 60)        // >44: second rung
    }

    @Test func measuredDecksAreDeterministic() throws {
        func build() throws -> Data {
            let deck = try Presentation()
            try registerTestFont(in: deck)
            try deck.titleSlide(String(repeating: "W", count: 40))
            try deck.processSlide("Steps", steps: ["Perceive the world", "Plan the change", "Act on it"])
            try deck.metricsSlide("Numbers", metrics: [("$300B", "market"), ("42", "answers")])
            return try deck.serializedData()
        }
        #expect(try build() == build())
    }
}

@Suite struct MeasuredSVGTests {
    /// Registering a typeface changes how the renderer breaks lines.
    ///
    /// This used to assert the unregistered path emitted exactly one line,
    /// which described the implementation rather than a promise: that single
    /// line was a *truncation*, and it silently dropped the rest of the
    /// paragraph. Both paths wrap now, so the invariant worth pinning is that
    /// registration actually takes effect — the measured breaks differ from
    /// the estimated ones — and that neither path loses text.
    @Test func registeringATypefaceChangesHowSVGBreaksLines() throws {
        let longText = Array(repeating: "wide words", count: 12).joined(separator: " ")
        func render(registered: Bool) throws -> (svg: String, lines: Int) {
            let deck = try Presentation()
            if registered {
                try deck.fonts.register(TestFont.standard(), aliases: [deck.style.bodyFont])
            }
            let box = try deck.slides[0].shapes.addTextBox(
                Rect(x: .inches(1), y: .inches(1), width: .inches(3), height: .inches(4)))
            let tf = box.textFrame!
            tf.text = longText
            let run = tf.paragraphs[0].runs[0]
            run.fontName = deck.style.bodyFont
            run.fontSize = 18
            let svg = try deck.renderSVG(slideAt: 0)
            #expect(svg == (try deck.renderSVG(slideAt: 0)))   // stays deterministic
            return (svg, svg.components(separatedBy: "<text").count - 1)
        }

        let estimated = try render(registered: false)
        let measured = try render(registered: true)

        // Text far wider than its box wraps either way.
        #expect(estimated.lines > 1)
        #expect(measured.lines > 1)

        // Measuring is not a no-op: real advance widths put the breaks
        // somewhere the character-width estimate did not.
        //
        // Compared on line *content*, not on the whole SVG. The two paths emit
        // different markup either way — different x anchoring, baseline-aware
        // y — so `estimated.svg != measured.svg` is true even if measurement
        // changed nothing about the wrapping, which makes it a tautology
        // dressed as an assertion.
        func firstLine(_ svg: String) -> String {
            guard let open = svg.range(of: "<text"),
                  let gt = svg.range(of: ">", range: open.upperBound..<svg.endIndex),
                  let close = svg.range(of: "</text>", range: gt.upperBound..<svg.endIndex)
            else { return "" }
            return String(svg[gt.upperBound..<close.lowerBound])
        }
        let estimatedFirst = firstLine(estimated.svg)
        let measuredFirst = firstLine(measured.svg)
        #expect(!estimatedFirst.isEmpty)
        #expect(!measuredFirst.isEmpty)
        #expect(estimatedFirst != measuredFirst,
                "both paths broke line 1 at \"\(estimatedFirst)\" — measurement did nothing")

        // And neither path drops a word on the floor, which is what the old
        // single-line behaviour did.
        for word in Set(longText.split(separator: " ")) {
            #expect(estimated.svg.contains(word), "estimated path dropped \"\(word)\"")
            #expect(measured.svg.contains(word), "measured path dropped \"\(word)\"")
        }
    }
}
