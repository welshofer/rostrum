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

    @Test func brokenMiddleSlotKeepsCommentAndChartPositionsThroughExport() throws {
        let deck = try Presentation(data: deckData())
        let main = try deck.package.mainDocumentPart()
        let ids = try #require(try main.dom().firstChild(named: "p:sldIdLst"))
        ids.childElements[1][attribute: "r:id"] = "missing"
        main.markDirty()
        let saved = try deck.serializedData()
        try withDeckFile(saved) { url in
            let inspection = try DeckInspector.inspect(deckAt: url)
            #expect(inspection.slides.map(\.number) == [1, 3, 4])
            #expect(inspection.outlineWarnings.contains { $0.contains("slide 2 cannot be resolved") })
            #expect(inspection.previewSlideNumbers == [1, 2, 3, 4])
            #expect(inspection.previewRecords[1].svg == nil)
            #expect(inspection.slides.first { $0.number == 3 }?.comments.first?.author == "Ada")
            #expect(inspection.charts.map(\.slideIndex) == [3])
            let export = try DeckExporter.export(deckAt: url, into: url.deletingLastPathComponent())
            #expect(export.slideCount == 4)
            let text = try String(contentsOf: export.markdownFile, encoding: .utf8)
            #expect(text.contains("## Slide 3 comments"))
            #expect(text.contains("Check the NPS source."))
            #expect(FileManager.default.fileExists(atPath: export.directory.appendingPathComponent("slide-04/chart-1.csv").path))
            #expect(try Data(contentsOf: url) == saved)
        }
    }

    @Test func missingIDDoesNotRenumberLaterSectionsInInspectionOrMarkdown() throws {
        let deck = try Presentation(data: deckData())
        let main = try deck.package.mainDocumentPart()
        let first = try #require(try main.dom().firstChild(named: "p:sldIdLst")?.childElements.first)
        first[attribute: "id"] = nil
        main.markDirty()
        try withDeckFile(try deck.serializedData()) { url in
            let inspection = try DeckInspector.inspect(deckAt: url, renderPreviews: false)
            #expect(inspection.sections.map(\.slideIndices) == [[1], [2, 3]])
            #expect(inspection.sections.map(\.id) == deck.sections.map(\.id))
            #expect(inspection.sections.map(\.name) == ["Opening", "Results"])
            let export = try DeckExporter.export(deckAt: url, into: url.deletingLastPathComponent())
            let text = try String(contentsOf: export.markdownFile, encoding: .utf8)
            #expect(text.contains("Opening — slides 2\n"))
            #expect(text.contains("Results — slides 3, 4\n"))
        }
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

    @Test func raggedClassicAndExtendedChartsRetainTheirPartialData() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        let data = ChartData(categories: ["A", "B", "C"], name: "Net", values: [5, 9, 7])
        let frame = Rect(x: .zero, y: .zero, width: .inches(4), height: .inches(2))
        try slide.shapes.addChart(.line, data: data, frame: frame)
        try slide.shapes.addExtendedChart(.waterfall, data: data, frame: frame)
        let classic = try #require(slide.charts.first)
        let modern = try #require(slide.extendedCharts.first)
        let count = try #require(classic.part.dom().firstChild(named: "c:chart")?.firstChild(named: "c:plotArea")?
            .firstChild(named: "c:lineChart")?.firstChild(named: "c:ser")?.firstChild(named: "c:val")?
            .firstChild(named: "c:numRef")?.firstChild(named: "c:numCache")?.firstChild(named: "c:ptCount"))
        let level = try #require(modern.part.dom().firstChild(named: "cx:chartData")?.firstChild(named: "cx:data")?
            .firstChild(named: "cx:numDim")?.firstChild(named: "cx:lvl"))
        count[attribute: "val"] = "2"
        level[attribute: "ptCount"] = "2"
        classic.part.markDirty()
        modern.part.markDirty()
        let saved = try deck.serializedData()
        let inspected = try withDeckFile(saved) { try DeckInspector.inspect(deckAt: $0, renderPreviews: false) }
        #expect(inspected.charts.map(\.index) == [0, 1])
        for chart in inspected.charts {
            #expect(!chart.canReplaceData)
            #expect(chart.categories == ["A", "B", "C"])
            #expect(chart.series.first?.values == [5, 9])
        }
        let grids = try Presentation(data: saved).outline().slides[0].charts.map(\.grid)
        let expected = [["Category", "Net"], ["A", "5"], ["B", "9"], ["C", ""]]
        #expect(grids == [expected, expected])
    }

    @Test func inspectsExtendedChartsAndReportsReplacementProblems() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        _ = try slide.shapes.addExtendedChart(
            .waterfall,
            data: ChartData(
                categories: ["Start", "Growth", "Churn", "End"],
                series: [.init(name: "ARR Bridge", values: [100, 40, -15, 125])]),
            frame: Rect(x: .inches(0.5), y: .inches(1), width: .inches(5), height: .inches(3.5)),
            title: "ARR Waterfall",
            subtotals: [3]
        )
        _ = try slide.shapes.addExtendedChart(
            .treemap,
            data: ChartData(
                categories: ["Core", "Enterprise"],
                series: [.init(name: "Mix", values: [60, 40])]),
            frame: Rect(x: .inches(6), y: .inches(1), width: .inches(5), height: .inches(3.5)),
            title: "Revenue Mix"
        )
        let foreignChart = try #require(deck.extendedCharts.last)
        let numDim = try #require(
            foreignChart.part.dom()
                .firstChild(named: "cx:chartData")?
                .firstChild(named: "cx:data")?
                .firstChild(named: "cx:numDim")
        )
        numDim.firstChild(named: "cx:f")?.children = [.text("CustomTab!$D$5:$D$6")]
        foreignChart.part.markDirty()

        let inspection = try withDeckFile(try deck.serializedData(), named: "extended-charts.pptx") {
            try DeckInspector.inspect(deckAt: $0, renderPreviews: false)
        }

        #expect(inspection.chartCount == 2)
        #expect(inspection.charts.count == 2)
        guard inspection.charts.count == 2 else { return }

        let waterfall = inspection.charts[0]
        #expect(waterfall.index == 0)
        #expect(waterfall.slideIndex == 0)
        #expect(waterfall.title == "ARR Waterfall")
        #expect(waterfall.plotTypes == ["waterfall"])
        #expect(waterfall.categories == ["Start", "Growth", "Churn", "End"])
        #expect(waterfall.series.count == 1)
        #expect(waterfall.series[0].name == "ARR Bridge")
        #expect(waterfall.series[0].values == [100, 40, -15, 125])
        #expect(waterfall.canReplaceData)
        #expect(waterfall.replacementProblem == nil)

        let treemap = inspection.charts[1]
        #expect(treemap.index == 1)
        #expect(treemap.slideIndex == 0)
        #expect(treemap.title == "Revenue Mix")
        #expect(treemap.plotTypes == ["treemap"])
        #expect(treemap.categories == ["Core", "Enterprise"])
        #expect(treemap.series.first?.values == [60, 40])
        #expect(!treemap.canReplaceData)
        #expect(treemap.replacementProblem?.contains("CustomTab!$D$5:$D$6") == true)

        // Verify mixed classic + extended charts share contiguous chartIndices on a slide,
        // and an empty layoutId falls back to "chartEx".
        _ = try slide.shapes.addChart(
            .line,
            data: ChartData(categories: ["Q1", "Q2"], name: "Classic", values: [1, 2]),
            frame: Rect(x: .inches(0.5), y: .inches(4.5), width: .inches(4), height: .inches(2))
        )
        let firstSeries = try #require(
            foreignChart.part.dom()
                .firstChild(named: "cx:chart")?
                .firstChild(named: "cx:plotArea")?
                .firstChild(named: "cx:plotAreaRegion")?
                .firstChild(named: "cx:series")
        )
        firstSeries[attribute: "layoutId"] = ""
        foreignChart.part.markDirty()

        let mixed = DeckDetailExtractor.walk(deck)
        #expect(mixed.slideDetails[0]?.chartIndices == [0, 1, 2])
        #expect(mixed.charts.map(\.index) == [0, 1, 2])
        #expect(mixed.charts[0].plotTypes == ["lineChart"])
        #expect(mixed.charts[1].plotTypes == ["waterfall"])
        #expect(mixed.charts[2].plotTypes == ["chartEx"])
    }
}
