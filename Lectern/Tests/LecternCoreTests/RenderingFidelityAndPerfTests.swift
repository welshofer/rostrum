import Foundation
import Testing
import Rostrum
import RostrumLayout
@testable import LecternCore

@Suite("LecternCore Rendering fidelity, UB, and perf")
struct RenderingFidelityAndPerfTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-render-loop67-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func deckTemplateAcceptsMixedCaseM112RelationshipTargetsAndPrunesMixedCaseSourcePayloads() throws {
        let deck = try Presentation()
        deck.documentKind = .template
        let slide = try deck.slides[0]
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScLbtAAAAABJRU5ErkJggg=="))
        // Add a private slide-only payload and a master-shared payload, referenced with mixed-case URIs.
        let privateURI = PackURI("/ppt/media/sourceonly.png")
        _ = deck.package.addPart(uri: privateURI, contentType: "image/png", blob: png)
        slide.part.rels.add(type: RelType.image, target: "../media/SourceOnly.PNG")

        let sharedURI = PackURI("/ppt/media/sharedlogo.png")
        _ = deck.package.addPart(uri: sharedURI, contentType: "image/png", blob: png)
        slide.part.rels.add(type: RelType.image, target: "../media/SharedLogo.PNG")
        let master = try #require(deck.slideMasters.first)
        master.part.rels.add(type: RelType.image, target: "../media/SharedLogo.PNG")

        // Mutate the master -> theme relationship target to mixed case (ECMA-376 Part 2 M1.12 legal).
        let themeRel = try #require(master.part.rels.first(ofType: RelType.theme))
        master.part.rels.remove(rId: themeRel.rId)
        master.part.rels.add(type: RelType.theme, target: "../theme/Theme1.xml")

        let template = try DeckTemplate(data: deck.serializedData(), name: "MixedCase.potx")
        let prepared = try template.makePresentation()
        #expect((try? prepared.package.part(at: privateURI)) == nil, "Mixed-case source-only payload should be pruned")
        #expect((try? prepared.package.part(at: sharedURI)) != nil, "Mixed-case master-shared payload should be retained")
    }

    @Test func templateTextColumnsDoesNotDuplicateAgendaBulletsOrBulletItems() async throws {
        let source = try Presentation()
        source.documentKind = .template
        let template = try PowerPointTemplate(data: source.serializedData(), name: "Corporate")
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let ir = DeckIR(meta: Meta(title: "No duplication"), slides: [
            IRSlide(id: "ag", layout: "agenda", title: "Agenda",
                    body: Body(items: ["Overview", "Roadmap"], bullets: [Bullet(text: "STALE_BULLET_SHOULD_NOT_APPEAR")])),
            IRSlide(id: "bl", layout: "bullets", title: "Key points",
                    body: Body(items: ["STALE_ITEM_SHOULD_NOT_APPEAR"], bullets: [Bullet(text: "KEEP_THIS_BULLET")]))
        ])
        let result = try await DeckRenderer().render(ir, designURL: nil, notesEnabled: false, into: dir, template: template)
        let output = try Presentation(contentsOf: result.url)
        let agendaText = try output.slides[0].shapes.all.compactMap { $0.textFrame?.text }.joined(separator: "\n")
        #expect(agendaText.contains("Overview") && agendaText.contains("Roadmap"))
        #expect(!agendaText.contains("STALE_BULLET_SHOULD_NOT_APPEAR"))

        let bulletsText = try output.slides[1].shapes.all.compactMap { $0.textFrame?.text }.joined(separator: "\n")
        #expect(bulletsText.contains("KEEP_THIS_BULLET"))
        #expect(!bulletsText.contains("STALE_ITEM_SHOULD_NOT_APPEAR"))
    }

    @Test func templateChartsEmitPowerPointSafeOptionsAcrossAllKinds() async throws {
        let source = try Presentation()
        source.documentKind = .template
        let template = try PowerPointTemplate(data: source.serializedData(), name: "Corporate")
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let kinds = ["BAR", "stackedBar", "percentStackedBar", "line", "pie", "doughnut", "area", "radar"]
        let slides = kinds.enumerated().map { idx, kind in
            IRSlide(id: "c\(idx)", layout: "chart", title: "Chart \(kind)",
                    body: Body(chart: IRChart(kind: kind, categories: ["Q1", "Q2", "Q3"],
                                              series: [IRSeries(name: "Alpha", values: [10, 20, 30]),
                                                       IRSeries(name: "Beta", values: [15, 25, 35])])))
        }
        let result = try await DeckRenderer().render(DeckIR(meta: Meta(title: "Template charts"), slides: slides),
                                                     designURL: nil, notesEnabled: false, into: dir, template: template)
        #expect(result.schemaIssues.isEmpty)
        let output = try Presentation(contentsOf: result.url)
        #expect(try output.validate().isEmpty)

        func chartXML(slideIndex: Int) throws -> String {
            let slide = try output.slides[slideIndex]
            let rel = try #require(slide.part.rels.first(ofType: RelType.chart))
            let uri = PackURI.resolve(target: rel.target, relativeTo: slide.part.uri.baseURI)
            return String(decoding: try output.package.part(at: uri).blob, as: UTF8.self)
        }

        // Uppercase "BAR" matches case-insensitively and uses PowerPoint-safe "outEnd".
        let barXML = try chartXML(slideIndex: 0)
        #expect(barXML.contains("val=\"outEnd\""))
        // Stacked / percentStacked bar must use "ctr", never "outEnd".
        for idx in [1, 2] {
            let xml = try chartXML(slideIndex: idx)
            #expect(xml.contains("val=\"ctr\""))
            #expect(!xml.contains("val=\"outEnd\""))
        }
        // Line chart labels use "t".
        let lineXML = try chartXML(slideIndex: 3)
        #expect(lineXML.contains("val=\"t\""))
        // Pie & doughnut show percentages and have no value axis.
        for idx in [4, 5] {
            let xml = try chartXML(slideIndex: idx)
            #expect(xml.contains("c:showPercent val=\"1\""))
            #expect(!xml.contains("c:valAx"))
        }
        // Area & radar omit data labels so filled/looped plots stay readable.
        for idx in [6, 7] {
            let xml = try chartXML(slideIndex: idx)
            #expect(!xml.contains("c:dLbls"))
        }
    }

    @Test func retrySlideSkipsDiscardedIntermediatePreviewsAndAppliesMarkdownDesign() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let deck = DeckIR(meta: Meta(title: "Retry perf"), slides: [
            IRSlide(id: "s1", layout: "title", title: "Opener"),
            IRSlide(id: "s2", layout: "bullets", title: "Points",
                    body: Body(bullets: [Bullet(text: "First point"), Bullet(text: "Second point")]))
        ])
        let renderer = DeckRenderer()
        let initial = try await renderer.render(deck, designURL: nil, notesEnabled: false, into: dir)
        let snapshot = try RenderSnapshot(deck: deck, design: "# Custom\n\n## Color palette\n- #123456\n- #FFFFFF").save(in: dir)

        let trace = PipelineTrace()
        let revised = try await PipelineTrace.$current.withValue(trace) {
            try await renderer.retrySlide(snapshotURL: snapshot, sourceURL: initial.url, slideID: "s2", variant: 1, into: dir)
        }
        #expect(revised.slideCount == 2)
        #expect(revised.previewRecords.count == 2)
        let reopens = trace.report.samples.filter { $0.stage == "preview.reopen" }
        #expect(reopens.count == 1, "retrySlide should preview only the final saved deck, not the discarded temp render (saw \(reopens.count))")
        let svgRenders = trace.report.samples.filter { $0.stage == "preview.svg" }
        #expect(svgRenders.count == 2, "retrySlide should render 2 final SVGs instead of 3+ (saw \(svgRenders.count))")
    }
}
