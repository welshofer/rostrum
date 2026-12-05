import Foundation
import Testing
import Rostrum
@testable import LecternCore

/// The deeper half of an inspection — properties, masters, sections, charts,
/// comments and the untrusted-file read budget.
///
/// `DeckInspectorTests` covers the counts and the text; this covers what the
/// deck is made of.
@Suite struct DeckInspectionDetailTests {
    private func deckData() throws -> Data {
        let deck = try Presentation()
        deck.documentProperties.title = "Quarterly Review"
        deck.documentProperties.author = "Finance"
        deck.documentProperties.company = "Northwind"
        try deck.titleSlide("Q3 Review", subtitle: "Northwind")
        let content = try deck.bulletSlide("Highlights", ["ARR up", "NPS up"])
        try content.setNotes("Say this out loud.")
        try content.addComment("Check the NPS source.", author: "Ada")
        try deck.chartSlide(
            "Revenue",
            .line,
            ChartData(
                categories: ["Q1", "Q2"],
                series: [.init(name: "ARR", values: [12, 18])]))
        try deck.setSections([("Opening", 0), ("Results", 2)])
        return try deck.serializedData()
    }

    /// Inspection reads from disk, so every case needs a real file.
    private func withDeckFile<T>(_ data: Data,
                                 named name: String = "quarterly-review.pptx",
                                 _ body: (URL) throws -> T) throws -> T {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        return try body(url)
    }

    @Test func opensAndDescribesARealPresentation() throws {
        let data = try deckData()
        let inspection = try withDeckFile(data) {
            try DeckInspector.inspect(deckAt: $0, renderPreviews: false)
        }

        #expect(inspection.fileName == "quarterly-review.pptx")
        #expect(inspection.byteCount == data.count)
        #expect(inspection.documentKind == "Presentation (.pptx)")
        #expect(inspection.properties.title == "Quarterly Review")
        #expect(inspection.properties.author == "Finance")
        #expect(inspection.properties.company == "Northwind")
        #expect(!inspection.properties.isEmpty)
        #expect(inspection.slideCount == 4)
        #expect(inspection.slides.count == 4)
        #expect(inspection.slides[2].notes.joined().contains("Say this out loud"))
        #expect(inspection.slides[2].comments.first?.author == "Ada")
        #expect(inspection.slides[2].shapeCount > 0)
        #expect(!inspection.slides[2].layoutName.isEmpty)
        #expect(inspection.charts.count == 1)
        #expect(inspection.charts[0].plotTypes == ["lineChart"])
        #expect(inspection.charts[0].series.first?.values == [12, 18])
        #expect(inspection.charts[0].categories == ["Q1", "Q2"])
        #expect(inspection.sections.map(\.name) == ["Opening", "Results"])
        #expect(inspection.sections.first?.slideCount == 2)
        #expect(inspection.masters.count == 1)
        #expect(!inspection.masters[0].layoutNames.isEmpty)
        #expect(!inspection.hasFindings)
    }

    @Test func rendersPreviewsWhenAsked() throws {
        let inspection = try withDeckFile(try deckData()) {
            try DeckInspector.inspect(deckAt: $0)
        }

        #expect(inspection.previews.count == inspection.slideCount)
        #expect(inspection.previews.allSatisfy { $0.contains("<svg") })
        #expect(inspection.previews.contains { $0.contains("Q3 Review") })
    }

    @Test func skippingPreviewsCostsNothingElse() throws {
        let inspection = try withDeckFile(try deckData()) {
            try DeckInspector.inspect(deckAt: $0, renderPreviews: false)
        }

        #expect(inspection.previews.isEmpty)
        #expect(inspection.slides.count == 4)
    }

    @Test func reportsTheFontsADeckLeansOn() throws {
        let inspection = try withDeckFile(try deckData()) {
            try DeckInspector.inspect(deckAt: $0, renderPreviews: false)
        }

        #expect(!inspection.themeFonts.isEmpty)
    }

    @Test func rejectsEmptyAndNonPowerPointData() throws {
        try withDeckFile(Data(), named: "empty.pptx") { url in
            #expect(throws: DeckInspectionError.self) {
                _ = try DeckInspector.inspect(deckAt: url)
            }
        }
        try withDeckFile(Data("not a zip".utf8), named: "not-a-deck.pptx") { url in
            #expect(throws: DeckInspectionError.self) {
                _ = try DeckInspector.inspect(deckAt: url)
            }
        }
    }

    /// Inspection is the one path that opens a file from outside the app's
    /// container, so it must not inherit Rostrum's unlimited default.
    @Test func enforcesTheUntrustedFileReadBudget() throws {
        try withDeckFile(try deckData()) { url in
            #expect(throws: DeckInspectionError.self) {
                _ = try DeckInspector.inspect(deckAt: url,
                                              renderPreviews: false,
                                              limits: .init(totalUncompressedBytes: 0))
            }
        }
    }

    @Test func oneBrokenSlideDoesNotHideTheRestOfTheDeck() throws {
        let deck = try Presentation()
        try deck.titleSlide("Still readable")
        let main = try deck.package.mainDocumentPart()
        let broken = try #require(main.rels.all(ofType: RelType.slide).last)
        main.rels.remove(rId: broken.rId)

        let inspection = try withDeckFile(try deck.serializedData(), named: "damaged.pptx") {
            try DeckInspector.inspect(deckAt: $0, renderPreviews: false)
        }

        #expect(inspection.slideCount == 2)
        #expect(inspection.hasFindings)
        #expect(inspection.outlineWarnings.contains { $0.contains("slide 2 cannot be resolved") })
    }

    @Test func reportsTemplateAndSlideShowKinds() throws {
        for kind in [DocumentKind.template, .slideShow] {
            let deck = try Presentation()
            deck.documentKind = kind
            let inspection = try withDeckFile(try deck.serializedData(), named: "document.pptx") {
                try DeckInspector.inspect(deckAt: $0, renderPreviews: false)
            }

            #expect(inspection.documentKind.contains(kind == .template ? ".potx" : ".ppsx"))
        }
    }

    @Test func flattensDeepNestedGroupTreesIterativelyInPreOrder() throws {
        func makeShapeElement(id: Int, name: String) -> XML.Element {
            XML.Element("p:sp", children: [
                .element(XML.Element("p:nvSpPr", children: [
                    .element(XML.Element("p:cNvPr", attributes: [("id", String(id)), ("name", name)])),
                    .element(XML.Element("p:cNvSpPr")),
                    .element(XML.Element("p:nvPr")),
                ])),
                .element(XML.Element("p:spPr")),
            ])
        }

        func makeGroupElement(id: Int, name: String) -> XML.Element {
            XML.Element("p:grpSp", children: [
                .element(XML.Element("p:nvGrpSpPr", children: [
                    .element(XML.Element("p:cNvPr", attributes: [("id", String(id)), ("name", name)])),
                    .element(XML.Element("p:cNvGrpSpPr")),
                    .element(XML.Element("p:nvPr")),
                ])),
                .element(XML.Element("p:grpSpPr")),
            ])
        }

        func spTree(of slide: Slide) throws -> XML.Element {
            try #require(try slide.part.dom().firstChild(named: "p:cSld")?.firstChild(named: "p:spTree"))
        }

        // 1. Verify exact pre-order on a branching group tree: G1 -> [S1, G2 -> [S2], S3], S4.
        let orderDeck = try Presentation()
        let orderSlide = try orderDeck.slides[0]
        let orderSpTree = try spTree(of: orderSlide)
        let g1 = makeGroupElement(id: 100, name: "G1")
        let s1 = makeShapeElement(id: 101, name: "S1")
        let g2 = makeGroupElement(id: 102, name: "G2")
        let s2 = makeShapeElement(id: 103, name: "S2")
        let s3 = makeShapeElement(id: 104, name: "S3")
        let s4 = makeShapeElement(id: 105, name: "S4")
        g2.appendElement(s2)
        g1.appendElement(s1)
        g1.appendElement(g2)
        g1.appendElement(s3)
        orderSpTree.appendElement(g1)
        orderSpTree.appendElement(s4)
        let flattenedOrder = DeckDetailExtractor.flatten(orderSlide.shapes.all).compactMap(\.name)
        #expect(flattenedOrder.suffix(6) == ["G1", "S1", "G2", "S2", "S3", "S4"])

        // 2. Round-trip 60 nested <p:grpSp> elements through DeckInspector.inspect
        // (kept below Rostrum's separate recursive Slide.charts/SlideOutline.flattened
        // stack ceiling on 512 KB macOS worker threads while exercising full inspect).
        let deck = try Presentation()
        let slide = try deck.slides[0]
        let slideSpTree = try spTree(of: slide)
        let inspectDepth = 60
        var cursor = slideSpTree
        for level in 0..<inspectDepth {
            let group = makeGroupElement(id: 1000 + level, name: "g-\(level)")
            cursor.appendElement(group)
            cursor = group
        }
        cursor.appendElement(makeShapeElement(id: 2000, name: "deep-leaf"))
        slide.part.markDirty()

        let inspection = try withDeckFile(try deck.serializedData(), named: "deep-groups.pptx") { url in
            try DeckInspector.inspect(deckAt: url, renderPreviews: false)
        }
        #expect(inspection.slides.count == 1)
        #expect(inspection.slides[0].shapeCounts["Group"] == inspectDepth)
        #expect((inspection.slides[0].shapeCounts["Text / shape"] ?? 0) >= 1)

        // 3. Direct deep flatten (3,000 nested groups) must complete iteratively in pre-order.
        let deepDeck = try Presentation()
        let deepSlide = try deepDeck.slides[0]
        let deepSpTree = try spTree(of: deepSlide)
        let deepRoot = makeGroupElement(id: 10_000, name: "d-0")
        var deepCursor = deepRoot
        let deepDepth = 3_000
        for level in 1..<deepDepth {
            let next = makeGroupElement(id: 10_000 + level, name: "d-\(level)")
            deepCursor.appendElement(next)
            deepCursor = next
        }
        deepCursor.appendElement(makeShapeElement(id: 20_000, name: "d-leaf"))
        deepSpTree.appendElement(deepRoot)
        let flattenedDeep = DeckDetailExtractor.flatten(deepSlide.shapes.all)
        let deepNames = flattenedDeep.compactMap(\.name)
        #expect(deepNames.suffix(deepDepth + 1).first == "d-0")
        #expect(deepNames.last == "d-leaf")
        #expect(deepNames.filter { $0.hasPrefix("d-") }.count == deepDepth + 1)
    }

    @Test func countsLayoutsAcrossAllSlideMasters() throws {
        let base = try Presentation()
        let other = try Presentation()
        other.theme.majorFont = "Courier New"
        _ = try base.slides.importAll(from: other)

        #expect(base.slideMasters.count == 2)
        #expect(base.allLayouts.count > base.layouts.count)

        let inspection = try withDeckFile(try base.serializedData(), named: "multi-master.pptx") {
            try DeckInspector.inspect(deckAt: $0, renderPreviews: false)
        }
        let summedMasterLayouts = inspection.masters.reduce(0) { $0 + $1.layoutNames.count }
        #expect(inspection.masterCount == 2)
        #expect(inspection.masters.count == 2)
        #expect(inspection.layoutCount == base.allLayouts.count)
        #expect(inspection.layoutCount == summedMasterLayouts)
    }
}
