import Foundation
import Testing
import Rostrum
@testable import LecternCore

@Suite("LecternCore DeckIR, DeckCardIndex, DeckExporter, StyleCatalog, and DeckGenerator fidelity and perf")
struct IRCatalogExportAndIndexFidelityPerfTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-loop69-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func validatorClearsSupersededFieldsOnSalvageAndThinRepeatsWhileKeepingMalformedChartsValid() throws {
        var slides: [IRSlide] = [
            IRSlide(id: "s0", layout: "title", title: "Opener"),
            IRSlide(id: "q-bands", layout: "quadrant", title: "3 cells",
                    body: Body(quadrants: [
                        IRQuadrant(heading: "A", detail: "1"),
                        IRQuadrant(heading: "B", detail: "2"),
                        IRQuadrant(heading: "C", detail: "3"),
                    ], xAxis: "X", yAxis: "Y")),
            IRSlide(id: "q-bullets", layout: "quadrant", title: "1 cell fallback",
                    body: Body(bullets: [Bullet(text: "Quadrant fallback")],
                               quadrants: [IRQuadrant(heading: "Only", detail: "1")],
                               xAxis: "QX", yAxis: "QY")),
            IRSlide(id: "t-salvage", layout: "timeline", title: "Empty timeline",
                    body: Body(bullets: [Bullet(text: "Fallback")], milestones: [])),
            IRSlide(id: "tbl-salvage", layout: "table", title: "Header-only table",
                    body: Body(bullets: [Bullet(text: "Table fallback")],
                               table: IRTable(headers: ["Col"], rows: []))),
            // Malformed chart (mismatched series length) MUST still pass validation for DeckRenderer graceful degradation.
            IRSlide(id: "bad-chart", layout: "chart", title: "Malformed chart",
                    body: Body(chart: IRChart(kind: "bar", categories: ["A", "B"],
                                              series: [IRSeries(name: "S", values: [1])]))),
        ]
        // Add enough repeated diagrams, bands, quadrants, and timelines so thinRepeats downgrades each kind.
        let fullQuad = [
            IRQuadrant(heading: "Q1", detail: "D1"),
            IRQuadrant(heading: "Q2", detail: "D2"),
            IRQuadrant(heading: "Q3", detail: "D3"),
            IRQuadrant(heading: "Q4", detail: "D4"),
        ]
        for idx in 1...10 {
            slides.append(IRSlide(id: "d-\(idx)", layout: "diagram", title: "Diag \(idx)",
                                  body: Body(diagram: IRDiagram(kind: "process", items: ["Step 1", "Step 2"]))))
            slides.append(IRSlide(id: "q-\(idx)", layout: "quadrant", title: "Quad \(idx)",
                                  body: Body(quadrants: fullQuad, xAxis: "Effort", yAxis: "Impact")))
            slides.append(IRSlide(id: "m-\(idx)", layout: "timeline", title: "Time \(idx)",
                                  body: Body(milestones: [IRMilestone(label: "Q1", detail: "Kickoff")])))
        }
        for idx in 1...16 {
            slides.append(IRSlide(id: "b-\(idx)", layout: "bands", title: "Band \(idx)",
                                  body: Body(items: ["Item A", "Item B"])))
        }

        let result = try DeckValidator().validate(DeckIR(meta: Meta(title: "Salvage"), slides: slides))

        let qBands = try #require(result.deck.slides.first { $0.id == "q-bands" })
        #expect(qBands.layout == "bands")
        #expect(qBands.body?.quadrants == nil && qBands.body?.xAxis == nil && qBands.body?.yAxis == nil)

        let qBullets = try #require(result.deck.slides.first { $0.id == "q-bullets" })
        #expect(qBullets.layout == "bullets")
        #expect(qBullets.body?.quadrants == nil && qBullets.body?.xAxis == nil && qBullets.body?.yAxis == nil)

        let tl = try #require(result.deck.slides.first { $0.id == "t-salvage" })
        #expect(tl.layout == "bullets" && tl.body?.milestones == nil)

        let tbl = try #require(result.deck.slides.first { $0.id == "tbl-salvage" })
        #expect(tbl.layout == "bullets" && tbl.body?.table == nil)

        for prefix in ["d-", "b-", "q-", "m-"] {
            let thinned = result.deck.slides.filter {
                $0.id.hasPrefix(prefix) && $0.id != "q-bands" && $0.id != "q-bullets" && $0.layout == "bullets"
            }
            #expect(!thinned.isEmpty, "Expected thinRepeats to downgrade excess \(prefix) slides")
            for slide in thinned {
                #expect(slide.body?.diagram == nil)
                #expect(slide.body?.items == nil)
                #expect(slide.body?.quadrants == nil && slide.body?.xAxis == nil && slide.body?.yAxis == nil)
                #expect(slide.body?.milestones == nil)
                let bullets = try #require(slide.body?.bullets)
                #expect(!bullets.isEmpty)
            }
        }
    }

    @Test func normalizerBandsToDiagramPreservesSubBulletsAndClearsBullets() throws {
        var slides = [IRSlide(id: "s0", layout: "title", title: "Opener")]
        for i in 0..<6 {
            slides.append(IRSlide(
                id: "b\(i)", layout: "bands", title: "Band \(i)",
                body: Body(
                    items: [],
                    bullets: [
                        Bullet(text: "Phase 1", subBullets: ["Audit", "   ", "\n", "Design"]),
                        Bullet(text: "Phase 2", subBullets: ["Ship"]),
                        Bullet(text: "", subBullets: ["Only Sub"]),
                    ]
                )
            ))
        }
        let out = DeckNormalizer().normalize(DeckIR(meta: Meta(title: "Bands"), slides: slides))
        let converted = out.deck.slides.filter { $0.kind == .diagram }
        #expect(!converted.isEmpty)
        for slide in converted {
            let items = try #require(slide.body?.diagram?.items)
            #expect(items == ["Phase 1 — Audit — Design", "Phase 2 — Ship", "Only Sub"])
            #expect(slide.body?.items == nil, "Converted diagram should clear superseded body.items")
            #expect(slide.body?.bullets == nil, "Converted diagram should clear superseded body.bullets")
        }
        // Re-validating the normalized deck must succeed cleanly.
        _ = try DeckValidator().validate(out.deck)
    }

    @Test func deckCardIndexResolvesMixedCaseM112PresentationAndRelsEntries() throws {
        // 1. Mixed-case _RELS/.RELS + ppt/Presentation.XML via rels.
        let deck = try Presentation()
        _ = try deck.slides.add()
        let baseData = try deck.serializedData()
        let reader = try ZipReader(data: baseData)
        var writer = ZipWriter()
        for name in reader.entryNames {
            let entryData = try reader.data(forEntry: name)
            let rewritten: String
            if name == "_rels/.rels" {
                rewritten = "_RELS/.RELS"
            } else if name == "ppt/presentation.xml" {
                rewritten = "ppt/Presentation.XML"
            } else {
                rewritten = name
            }
            writer.addFile(name: rewritten, data: entryData)
        }
        let mixedZipData = try writer.finalize()
        let mixedZip = try ZipReader(data: mixedZipData)
        #expect(DeckCardIndex.presentationPartName(in: mixedZip) == "ppt/Presentation.XML")

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("mixed-case.pptx")
        try mixedZipData.write(to: file)
        let card = DeckCardIndex.build(from: file)
        #expect(card?.slideCount == 2)

        // 2. Missing _rels/.rels -> fallback to mixed-case PPT/PRESENTATION.XML.
        var noRelsWriter = ZipWriter()
        noRelsWriter.addFile(name: "PPT/PRESENTATION.XML", data: Data("<p:presentation/>".utf8))
        let noRelsZip = try ZipReader(data: try noRelsWriter.finalize())
        #expect(DeckCardIndex.presentationPartName(in: noRelsZip) == "PPT/PRESENTATION.XML")

        // 3. Missing _rels/.rels and non-standard parent -> suffix scan on mixed-case custom/Presentation.XML.
        var suffixWriter = ZipWriter()
        suffixWriter.addFile(name: "custom/Presentation.XML", data: Data("<p:presentation/>".utf8))
        let suffixZip = try ZipReader(data: try suffixWriter.finalize())
        #expect(DeckCardIndex.presentationPartName(in: suffixZip) == "custom/Presentation.XML")

        // 4. Mixed-case percent-decoded target in _RELS/.RELS -> PPT/My Deck.XML.
        let relsXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="\(RelType.officeDocument)" Target="ppt/My%20Deck.xml"/>
        </Relationships>
        """
        var decodedWriter = ZipWriter()
        decodedWriter.addFile(name: "_RELS/.RELS", data: Data(relsXML.utf8))
        decodedWriter.addFile(name: "PPT/My Deck.XML", data: Data("<p:presentation/>".utf8))
        let decodedZip = try ZipReader(data: try decodedWriter.finalize())
        #expect(DeckCardIndex.presentationPartName(in: decodedZip) == "PPT/My Deck.XML")
    }

    @Test func deckExporterFormatsEmptySectionsEscapesInlineMarkdownAndRespectsCancellation() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let deck = try Presentation()
        let slide = try deck.slides[0]
        try slide.addComment(
            "Check *bold* `code` [link] | pipe <tag>\r\nLine 2\\end\rLine 3\nLine 4",
            author: "Ada_O*Connor"
        )
        try deck.setSections([("Main", 0)])
        let main = try deck.package.mainDocumentPart()
        let dom = try main.dom()
        var stack = [dom]
        while let el = stack.popLast() {
            if el.name == "p14:sectionLst" {
                let empty = XML.Element("p14:section", attributes: [
                    ("name", "Empty #Section"),
                    ("id", "{11111111-2222-3333-4444-555555555555}")
                ], children: [.element(XML.Element("p14:sldIdLst"))])
                el.appendElement(empty)
                break
            }
            stack.append(contentsOf: el.childElements)
        }
        main.markDirty()

        let url = dir.appendingPathComponent("empty-section.pptx")
        try deck.save(to: url)
        let outDir = dir.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let outcome = try DeckExporter.export(deckAt: url, into: outDir)
        let md = try String(contentsOf: outcome.markdownFile, encoding: .utf8)
        #expect(md.contains("- Main — slides 1"))
        #expect(md.contains("- Empty \\#Section"))
        #expect(!md.contains("Empty \\#Section — slides "), "Empty section must not emit dangling '— slides '")
        #expect(md.contains("Ada\\_O\\*Connor"))
        #expect(md.contains("> Check \\*bold\\* \\`code\\` \\[link\\] \\| pipe \\<tag\\>"))
        #expect(md.contains("> Line 2\\\\end"))
        #expect(md.contains("> Line 3"))
        #expect(md.contains("> Line 4"))

        // Pre-cancelled task must throw CancellationError.
        let cancelledDir = dir.appendingPathComponent("cancelled-out", isDirectory: true)
        try FileManager.default.createDirectory(at: cancelledDir, withIntermediateDirectories: true)
        let cancelledTask = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try DeckExporter.export(deckAt: url, into: cancelledDir)
        }
        await #expect(throws: CancellationError.self) {
            _ = try await cancelledTask.value
        }
    }

    @Test func styleCatalogResolvesRootThumbnailsSkipsBrokenSymlinksAndPreservesFirstMatchParsing() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fm = FileManager.default

        // README.md must be skipped.
        try "# Catalog readme\n".write(to: dir.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)

        // 1. Flat style with extension priority (jpg > jpeg > png > webp), CRLF line endings,
        //    duplicate frontmatter keys, and >6 swatches capped/deduplicated at 6.
        let priorityMD = [
            "---",
            "name: \"First Name\"",
            "name: \"Final Name\"",
            "tags: [alpha, beta]",
            "tags: [\"one\", 'two']",
            "---",
            "# Ignored Heading",
            "**Vibe:** Editorial",
            "**Category:** Finance",
            "**Theme:** Dark",
            "Families: 'CursorGothic', sans-serif. Weights: 400",
            "## Color palette",
            "- #112233 #112233 #445566 #778899 #AABBCC #DDEEFF #001122 #334455",
            "## Next section",
            "- #999999",
        ].joined(separator: "\r\n")
        try priorityMD.write(to: dir.appendingPathComponent("priority.md"), atomically: true, encoding: .utf8)
        try Data([0xFF]).write(to: dir.appendingPathComponent("priority.webp"))
        try Data([0xFF]).write(to: dir.appendingPathComponent("priority.png"))
        try Data([0xFF]).write(to: dir.appendingPathComponent("priority.jpeg"))
        try Data([0xFF]).write(to: dir.appendingPathComponent("priority.jpg"))

        // 2. Broken symlink for .jpg and directory named .jpeg must fall through to .png.
        //    Blank first Families:/Vibe:/Category:/Theme: must NOT fall through into later prose!
        let blankFirstMD = """
        # Blank First Fields
        **Vibe:**
        **Category:**   ` `
        **Theme:** ** **
        Families:

        This prose mentions two distinct families: Georgia, serif.
        Later prose mentions **Vibe:** Editorial **Category:** Tech **Theme:** Light
        """
        try blankFirstMD.write(to: dir.appendingPathComponent("broken.md"), atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(
            at: dir.appendingPathComponent("broken.jpg"),
            withDestinationURL: dir.appendingPathComponent("does-not-exist.jpg")
        )
        try fm.createDirectory(at: dir.appendingPathComponent("broken.jpeg"), withIntermediateDirectories: true)
        try Data([0x89]).write(to: dir.appendingPathComponent("broken.png"))

        // 3. Unclosed --- frontmatter must fall back to scanning from line 0.
        let unclosedMD = "---\nname: Unclosed\n# Real Heading\n**Theme:** Light\n"
        try unclosedMD.write(to: dir.appendingPathComponent("unclosed.md"), atomically: true, encoding: .utf8)

        let styles = try StyleCatalog().load(from: dir)
        #expect(styles.map(\.slug) == ["broken", "priority", "unclosed"])

        let priority = try #require(styles.first { $0.slug == "priority" })
        #expect(priority.name == "Final Name")
        #expect(priority.tags == ["one", "two"])
        #expect(priority.vibe == "Editorial")
        #expect(priority.category == "Finance")
        #expect(priority.theme == .dark)
        #expect(priority.displayFont == "CursorGothic")
        #expect(priority.swatches == ["#112233", "#445566", "#778899", "#aabbcc", "#ddeeff", "#001122"])
        #expect(priority.thumbnailURL?.lastPathComponent == "priority.jpg")

        let broken = try #require(styles.first { $0.slug == "broken" })
        #expect(broken.name == "Blank First Fields")
        #expect(broken.vibe == nil, "Empty first **Vibe:** must not fall through to later prose")
        #expect(broken.category == nil, "Empty first **Category:** must not fall through to later prose")
        #expect(broken.theme == .unknown, "Empty first **Theme:** must not fall through to later prose")
        #expect(broken.displayFont == nil, "Empty first Families: must not fall through to prose mentioning families:")
        #expect(broken.thumbnailURL?.lastPathComponent == "broken.png")

        let unclosed = try #require(styles.first { $0.slug == "unclosed" })
        #expect(unclosed.name == "Real Heading")
        #expect(unclosed.theme == .light)
    }

    @Test func deckGeneratorIllustrateChecksTemplatePicturePlaceholdersWithOnAccessValidation() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let outNoPic = dir.appendingPathComponent("out-no-pic", isDirectory: true)
        let outWithPic = dir.appendingPathComponent("out-with-pic", isDirectory: true)
        let diagDir = dir.appendingPathComponent("diag", isDirectory: true)
        try FileManager.default.createDirectory(at: outNoPic, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outWithPic, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: diagDir, withIntermediateDirectories: true)

        let deck = DeckIR(meta: Meta(title: "Template Images"), slides: [
            IRSlide(id: "t0", layout: "title", title: "Cover"),
            IRSlide(id: "s1", layout: "bullets", title: "Highlights",
                    body: Body(bullets: [Bullet(text: "Fact one")]),
                    image: ImageBrief(prompt: "architectural glass bridge")),
            IRSlide(id: "c0", layout: "closing", title: "Summary", body: Body(callToAction: "Act")),
        ])
        let json = String(decoding: try JSONEncoder().encode(deck), as: UTF8.self)
        let request = DeckRequest(prompt: "bridge", slideCount: 3, notes: false)

        // 1. Template without any "pic" placeholder -> skips image provider with explicit warning.
        let noPicSource = try Presentation()
        noPicSource.documentKind = .template
        #expect(!noPicSource.allLayouts.contains { $0.placeholders.contains { $0.type == "pic" } })
        let noPicTemplate = try PowerPointTemplate(data: noPicSource.serializedData(), name: "NoPic.potx")
        let noPicImages = RecordingImageProvider()
        let noPicGen = DeckGenerator(provider: FixtureProvider(validJSON: json), imageProvider: noPicImages, quality: false)
        let noPicResult = try await noPicGen.generate(
            request, designURL: nil, into: outNoPic, diagnostics: diagDir, template: noPicTemplate
        ) { _ in }
        #expect(noPicImages.calls.isEmpty)
        #expect(noPicResult.warnings.contains("Images were not generated: the selected template has no picture placeholders."))

        // 2. Template with a "pic" placeholder on its selected master -> invokes image provider under .onAccess.
        let picSource = try Presentation()
        picSource.documentKind = .template
        let layout = try #require(picSource.allLayouts.first { $0.placeholders.contains { $0.type == "body" } } ?? picSource.allLayouts.first)
        let layoutDOM = try layout.part.dom()
        let spTree = try #require(layoutDOM.firstChild(named: "p:cSld")?.firstChild(named: "p:spTree"))
        let picPlaceholder = XML.Element("p:sp", children: [
            .element(XML.Element("p:nvSpPr", children: [
                .element(XML.Element("p:cNvPr", attributes: [("id", "99"), ("name", "Picture Placeholder 99")])),
                .element(XML.Element("p:cNvSpPr")),
                .element(XML.Element("p:nvPr", children: [
                    .element(XML.Element("p:ph", attributes: [("type", "pic"), ("idx", "10")])),
                ])),
            ])),
            .element(XML.Element("p:spPr", children: [
                .element(XML.Element("a:xfrm", children: [
                    .element(XML.Element("a:off", attributes: [("x", "4572000"), ("y", "1371600")])),
                    .element(XML.Element("a:ext", attributes: [("cx", "4114800"), ("cy", "4572000")])),
                ])),
                .element(XML.Element("a:prstGeom", attributes: [("prst", "rect")], children: [
                    .element(XML.Element("a:avLst")),
                ])),
            ])),
        ])
        spTree.appendElement(picPlaceholder)
        layout.part.markDirty()
        let picTemplate = try PowerPointTemplate(data: picSource.serializedData(), name: "WithPic.potx")
        let picImages = RecordingImageProvider()
        let picGen = DeckGenerator(provider: FixtureProvider(validJSON: json), imageProvider: picImages, quality: false)
        let picResult = try await picGen.generate(
            request, designURL: nil, into: outWithPic, diagnostics: diagDir, template: picTemplate
        ) { _ in }
        #expect(picImages.calls == ["architectural glass bridge"])
        #expect(!picResult.warnings.contains("Images were not generated: the selected template has no picture placeholders."))
    }
}

private final class RecordingImageProvider: ImageProvider, @unchecked Sendable {
    let id: ImageProviderID = .openAI
    private let lock = NSLock()
    private var prompts: [String] = []

    var calls: [String] { lock.lock(); defer { lock.unlock() }; return prompts }

    private func record(_ prompt: String) {
        lock.lock()
        defer { lock.unlock() }
        prompts.append(prompt)
    }

    func image(prompt: String, style: String?, aspect: ImageAspect, role: ImageRole) async throws -> Data {
        record(prompt)
        func be32(_ v: Int) -> [UInt8] {
            [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)]
        }
        var b: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        b += be32(13); b += Array("IHDR".utf8); b += be32(8); b += be32(8)
        b += [8, 6, 0, 0, 0]; b += be32(0)
        b += be32(0); b += Array("IEND".utf8); b += be32(0)
        return Data(b)
    }
}
