import Foundation
import Testing
@testable import Rostrum

@Suite struct FontEmbeddingTests {
    /// A real system TTF when present (macOS), else nil (skip on Linux/CI).
    private var systemFont: Data? {
        let path = "/System/Library/Fonts/Supplemental/Georgia.ttf"
        return FileManager.default.isExecutableFile(atPath: path) || FileManager.default.fileExists(atPath: path)
            ? try? Data(contentsOf: URL(fileURLWithPath: path)) : nil
    }

    @Test func eotWrapperStructure() {
        let fake = Data((0..<500).map { UInt8($0 & 0xFF) })
        let eot = EOTLite.wrap(fake, typeface: "Test", style: "Regular", weight: 400, italic: false)
        let b = [UInt8](eot)
        func le32(_ o: Int) -> UInt32 { UInt32(b[o]) | UInt32(b[o+1]) << 8 | UInt32(b[o+2]) << 16 | UInt32(b[o+3]) << 24 }
        func le16(_ o: Int) -> UInt16 { UInt16(b[o]) | UInt16(b[o+1]) << 8 }
        #expect(le32(0) == UInt32(eot.count))       // EOTSize = total
        #expect(le32(4) == 500)                       // FontDataSize
        #expect(le32(8) == 0x0002_0001)               // Version
        #expect(le32(12) == 0)                        // Flags: no MTX, no XOR
        #expect(le16(34) == 0x504C)                   // MagicNumber
        // The original font bytes are appended, unmodified, at the tail.
        #expect(Data(b.suffix(500)) == fake)
    }

    @Test func embedFontWiresPartsRelsAndList() throws {
        let font = systemFont ?? TestFont.standard(familyName: "Georgia")
        let deck = try Presentation()
        try deck.embedFont("Georgia", faces: FontFaces(regular: font, bold: font))

        let bytes = try deck.serializedData()
        let zip = try ZipReader(data: bytes)
        #expect(zip.contains("ppt/fonts/font1.fntdata"))
        #expect(zip.contains("ppt/fonts/font2.fntdata"))
        let ct = String(decoding: try zip.data(forEntry: "[Content_Types].xml"), as: UTF8.self)
        #expect(ct.contains("Extension=\"fntdata\"") && ct.contains("application/x-fontdata"))

        let reopened = try Presentation(data: bytes)
        let pres = try reopened.presentationPart.dom()
        #expect(pres[attribute: "embedTrueTypeFonts"] == "1")
        let font1 = pres.firstChild(named: "p:embeddedFontLst")!.firstChild(named: "p:embeddedFont")!
        #expect(font1.firstChild(named: "p:font")?[attribute: "typeface"] == "Georgia")
        // regular and bold reference real font relationships.
        let regId = font1.firstChild(named: "p:regular")![attribute: "r:id"]!
        #expect(reopened.presentationPart.rels.relationship(withId: regId)?.type == RelType.font)
        // embeddedFontLst comes after notesSz in schema order.
        let names = pres.childElements.map(\.name)
        #expect(names.firstIndex(of: "p:notesSz")! < names.firstIndex(of: "p:embeddedFontLst")!)
    }

    @Test func fsTypeParsedFromRealFont() throws {
        guard let font = systemFont else { return }
        // A shippable system font must be parseable and installable-embeddable.
        let fsType = EOTLite.fsType(of: font)
        #expect(fsType != nil)
        #expect((fsType! & EOTLite.fsTypeRestricted) == 0)
    }

    @Test func altTextRoundTrips() throws {
        let deck = try Presentation()
        let box = try deck.slides[0].shapes.addTextBox(
            Rect(x: .zero, y: .zero, width: .inches(3), height: .inches(1)))
        box.altText = "A friendly greeting"
        let reopened = try Presentation(data: try deck.serializedData())
        #expect(try reopened.slides[0].shapes[0].altText == "A friendly greeting")
    }

    @Test func embedFontRejects200ZeroBytesAtomically() throws {
        let deck = try Presentation()
        let before = try deck.serializedData()
        let zeros = Data(repeating: 0, count: 200)
        do {
            try deck.embedFont("ZeroFont", faces: FontFaces(regular: zeros))
            Issue.record("expected 200 zero bytes to throw RostrumError.fontCorrupt")
        } catch let error as RostrumError {
            guard case .fontCorrupt = error else {
                Issue.record("expected .fontCorrupt, got \(error)")
                return
            }
        }
        #expect(try deck.serializedData() == before)

        // Blank/whitespace-only typeface names must also be rejected atomically.
        let sfnt = TestFont.standard(familyName: "Valid")
        for blank in ["", "   \t\n"] {
            #expect(throws: RostrumError.self) {
                try deck.embedFont(blank, faces: FontFaces(regular: sfnt))
            }
            #expect(try deck.serializedData() == before)
        }
    }

    @Test func eotLiteUnwrapValidatesStructureAndVersions() {
        let sfnt = TestFont.standard(familyName: "EOTTest")

        func appendU16(_ out: inout [UInt8], _ v: UInt16) {
            out.append(UInt8(v & 0xFF))
            out.append(UInt8(v >> 8))
        }
        func appendU32(_ out: inout [UInt8], _ v: UInt32) {
            for s in [0, 8, 16, 24] { out.append(UInt8((v >> UInt32(s)) & 0xFF)) }
        }
        func utf16Bytes(_ s: String) -> [UInt8] {
            var out: [UInt8] = []
            for u in s.utf16 { appendU16(&out, u) }
            return out
        }
        func makeEOT(version: UInt32, tail: [UInt8], payload: Data) -> [UInt8] {
            var varSection: [UInt8] = []
            for (idx, name) in ["EOTTest", "Regular", "1.0", "EOTTest Regular"].enumerated() {
                let bytes = utf16Bytes(name)
                appendU16(&varSection, UInt16(bytes.count))
                varSection.append(contentsOf: bytes)
                if idx < 3 { appendU16(&varSection, 0) } // Padding2, Padding3, Padding4
            }
            varSection.append(contentsOf: tail)
            let total = UInt32(82 + varSection.count + payload.count)
            var out: [UInt8] = []
            appendU32(&out, total)                  // EOTSize
            appendU32(&out, UInt32(payload.count))  // FontDataSize
            appendU32(&out, version)                // Version
            appendU32(&out, 0)                      // Flags
            out.append(contentsOf: [UInt8](repeating: 0, count: 10)) // PANOSE
            out.append(0x01)                        // Charset
            out.append(0)                           // Italic
            appendU32(&out, 400)                    // Weight
            appendU16(&out, 0)                      // fsType
            appendU16(&out, 0x504C)                 // MagicNumber
            out.append(contentsOf: [UInt8](repeating: 0, count: 16)) // UnicodeRange
            out.append(contentsOf: [UInt8](repeating: 0, count: 8))  // CodePageRange
            appendU32(&out, 0)                      // CheckSumAdjustment
            out.append(contentsOf: [UInt8](repeating: 0, count: 16)) // Reserved
            appendU16(&out, 0)                      // Padding1
            out.append(contentsOf: varSection)
            out.append(contentsOf: payload)
            return out
        }

        // Valid v1 (0x0001_0000): no Padding5 or RootString.
        let v1 = Data(makeEOT(version: 0x0001_0000, tail: [], payload: sfnt))
        #expect(EOTLite.unwrap(v1) == sfnt)

        // Valid v2.1 (0x0002_0001) including non-zero Data slice startIndex.
        let v21 = EOTLite.wrap(sfnt, typeface: "EOTTest", style: "Regular", weight: 400, italic: false)
        let prefixed = Data([0xAA, 0xBB, 0xCC]) + v21
        #expect(EOTLite.unwrap(prefixed.dropFirst(3)) == sfnt)

        // Valid v2.2 (0x0002_0002) with RootString, Signature, and EUDCFontData.
        var v22Tail: [UInt8] = []
        appendU16(&v22Tail, 0) // Padding5
        let rootBytes = utf16Bytes("https://example.com")
        appendU16(&v22Tail, UInt16(rootBytes.count))
        v22Tail.append(contentsOf: rootBytes)
        appendU32(&v22Tail, 0x1234_5678) // RootStringCheckSum
        appendU32(&v22Tail, 1252)        // EUDCCodePage
        appendU16(&v22Tail, 0)           // Padding6
        appendU16(&v22Tail, 4)           // SignatureSize
        v22Tail.append(contentsOf: [1, 2, 3, 4])
        appendU32(&v22Tail, 0)           // EUDCFlags
        appendU32(&v22Tail, 6)           // EUDCFontSize
        v22Tail.append(contentsOf: [9, 8, 7, 6, 5, 4])
        let v22 = Data(makeEOT(version: 0x0002_0002, tail: v22Tail, payload: sfnt))
        #expect(EOTLite.unwrap(v22) == sfnt)

        // Bogus EOTSize (mismatch with actual length) must return nil.
        var badEOTSize = [UInt8](v21)
        badEOTSize[0] &+= 1
        #expect(EOTLite.unwrap(Data(badEOTSize)) == nil)

        // Trailing garbage appended past EOTSize must return nil.
        #expect(EOTLite.unwrap(v21 + Data([0x00])) == nil)

        // Unknown EOT version must return nil.
        var badVersion = [UInt8](v21)
        badVersion[8] = 0x03; badVersion[9] = 0x00; badVersion[10] = 0x03; badVersion[11] = 0x00
        #expect(EOTLite.unwrap(Data(badVersion)) == nil)

        // Truncated / overlapping FamilyNameSize claiming bytes past FontData must return nil.
        var badNameLen = [UInt8](v21)
        badNameLen[82] = 0xFF
        badNameLen[83] = 0x7F
        #expect(EOTLite.unwrap(Data(badNameLen)) == nil)

        // Overlapping FontDataSize (header + fontDataSize > eotSize) must return nil.
        var overlapping = [UInt8](v21)
        let inflatedFont = UInt32(sfnt.count + 4)
        overlapping[4] = UInt8(inflatedFont & 0xFF)
        overlapping[5] = UInt8((inflatedFont >> 8) & 0xFF)
        overlapping[6] = UInt8((inflatedFont >> 16) & 0xFF)
        overlapping[7] = UInt8((inflatedFont >> 24) & 0xFF)
        #expect(EOTLite.unwrap(Data(overlapping)) == nil)

        // Truncated prefix with large FontDataSize must return nil.
        #expect(EOTLite.unwrap(v21.dropLast(1)) == nil)
    }

    @Test func registerEmbeddedFontsRejectsBlankTypefaceAndNonFontDataContentType() throws {
        let sfnt = TestFont.standard(familyName: "ValidEmbedded")

        // Blank and whitespace-only typeface attributes must be skipped.
        for badTypeface in ["", "   \t\n"] {
            let deck = try Presentation()
            try deck.embedFont("Placeholder", faces: FontFaces(regular: sfnt))
            let dom = try deck.presentationPart.dom()
            let fontDecl = try #require(
                dom.firstChild(named: "p:embeddedFontLst")?
                    .firstChild(named: "p:embeddedFont")?
                    .firstChild(named: "p:font")
            )
            fontDecl[attribute: "typeface"] = badTypeface
            deck.presentationPart.markDirty()

            let reopened = try Presentation(data: try deck.serializedData())
            #expect(reopened.registerEmbeddedFonts().isEmpty)
            #expect(reopened.fonts.isEmpty)
        }

        // Non-fontdata MIME content type (text/plain) must be skipped even with valid EOT bytes.
        do {
            let deck = try Presentation()
            try deck.embedFont("WrongMime", faces: FontFaces(regular: sfnt))
            let fontURI = PackURI("/ppt/fonts/font1.fntdata")
            deck.package.contentTypes.setOverride(partName: fontURI, contentType: "text/plain")
            let reopened = try Presentation(data: try deck.serializedData())
            #expect(reopened.registerEmbeddedFonts().isEmpty)
            #expect(reopened.fonts.isEmpty)
        }

        // Case-insensitive application/x-fontdata with MIME parameters must still be accepted.
        do {
            let deck = try Presentation()
            try deck.embedFont("ParamMime", faces: FontFaces(regular: sfnt))
            let fontURI = PackURI("/ppt/fonts/font1.fntdata")
            deck.package.contentTypes.setOverride(
                partName: fontURI,
                contentType: "APPLICATION/X-FONTDATA; charset=binary"
            )
            let reopened = try Presentation(data: try deck.serializedData())
            #expect(reopened.registerEmbeddedFonts() == ["ParamMime"])
            #expect(reopened.fonts.metrics(for: "ParamMime") != nil)
        }
    }

    @Test func embedFontSkipsCaseCollidingExistingAndUntypedFontParts() throws {
        let seed = try Presentation()
        let existingUpperBytes = Data("existing typed uppercase".utf8)
        seed.package.addPart(
            uri: PackURI("/ppt/fonts/Font1.fntdata"),
            contentType: "application/x-fontdata",
            blob: existingUpperBytes
        )
        let reader = try ZipReader(data: try seed.serializedData())
        var zip = ZipWriter()
        for name in reader.entryNames {
            zip.addFile(name: name, data: try reader.data(forEntry: name))
        }
        let untypedUpperBytes = Data("untyped uppercase entry".utf8)
        zip.addFile(name: "ppt/fonts/FONT2.FNTDATA", data: untypedUpperBytes)

        let deck = try Presentation(data: zip.finalize())
        let sfnt = TestFont.standard(familyName: "CaseSafe")
        try deck.embedFont("CaseSafe", faces: FontFaces(regular: sfnt))

        let outBytes = try deck.serializedData()
        let outZip = try ZipReader(data: outBytes)
        #expect(try outZip.data(forEntry: "ppt/fonts/Font1.fntdata") == existingUpperBytes)
        #expect(try outZip.data(forEntry: "ppt/fonts/FONT2.FNTDATA") == untypedUpperBytes)
        #expect(outZip.contains("ppt/fonts/font3.fntdata"))
        #expect(!outZip.contains("ppt/fonts/font1.fntdata"))
        #expect(!outZip.contains("ppt/fonts/font2.fntdata"))

        let reopened = try Presentation(data: outBytes)
        #expect(reopened.registerEmbeddedFonts() == ["CaseSafe"])
        #expect(try reopened.validate().isEmpty)
    }
}
