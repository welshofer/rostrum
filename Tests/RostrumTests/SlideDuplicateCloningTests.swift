import Foundation
import Testing
@testable import Rostrum

@Suite struct SlideDuplicateCloningTests {
    @Test func stagedSlideCopiesDoNotConsumeCarriedRelationshipStreams() throws {
        let seed = try Presentation()
        let slide = try seed.slides[0]
        try slide.setNotes("Keep the notes")
        try slide.shapes.addChart(.line, data: .init(categories: ["A", "B"], values: [2, 5]),
                                  frame: .init(x: .zero, y: .zero, width: .inches(5), height: .inches(4)))
        let reader = try ZipReader(data: seed.serializedData())
        var zip = ZipWriter()
        for name in reader.entryNames { zip.addFile(name: name, data: try reader.data(forEntry: name)) }
        let streams = ["ppt/slides/_rels/SLIDE2.xml.rels", "ppt/charts/_rels/chart2.xml.rels",
                       "ppt/notesSlides/_rels/notesSlide2.xml.rels"]
        let payload = Relationships().serialized()
        for name in streams { zip.addFile(name: name, data: payload) }
        let bytes = try zip.finalize()
        for importing in [false, true] {
            let deck = try Presentation(data: bytes)
            if importing {
                try deck.slides.import(from: seed, at: 0)
            } else {
                try deck.slides.duplicate(at: 0)
            }
            let saved = try deck.serializedData()
            let archive = try ZipReader(data: saved)
            for name in streams { #expect(try archive.data(forEntry: name) == payload) }
            let reopened = try Presentation(data: saved)
            let copy = try reopened.slides[1]
            #expect(copy.part.uri.value == "/ppt/slides/slide3.xml")
            #expect(copy.charts.first?.part.uri.value == "/ppt/charts/chart3.xml")
            #expect(copy.charts.first?.workbookPart?.uri != reopened.charts.first?.workbookPart?.uri)
            #expect(copy.notesParagraphs == ["Keep the notes"])
            #expect(try reopened.serializedData() == saved)
        }
    }

    @Test func duplicateDeepClonesChartsExtendedChartsWorkbooksAndSmartArtIndependently() throws {
        let deck = try Presentation()
        let slide0 = try deck.slides[0]
        _ = try slide0.shapes.addChart(
            .barClustered,
            data: ChartData(categories: ["Q1", "Q2"], name: "Original ARR", values: [10, 20]),
            frame: Rect(x: .inches(0.5), y: .inches(0.5), width: .inches(4), height: .inches(2.5))
        )
        _ = try slide0.shapes.addExtendedChart(
            .waterfall,
            data: ChartData(categories: ["Start", "Delta", "End"], name: "Original Bridge", values: [100, 25, 125]),
            frame: Rect(x: .inches(5), y: .inches(0.5), width: .inches(4), height: .inches(2.5)),
            title: "Original Waterfall",
            subtotals: [2]
        )
        _ = try slide0.shapes.addSmartArt(
            items: ["Plan", "Build", "Ship"],
            frame: Rect(x: .inches(0.5), y: .inches(3.5), width: .inches(6), height: .inches(2.5)),
            layout: .process,
            includeDrawing: true
        )

        let png = Data([
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
            0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
            0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
            0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
            0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
            0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
            0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
            0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
            0x42, 0x60, 0x82,
        ])
        _ = try slide0.shapes.addPicture(png, frame: Rect(x: .inches(7), y: .inches(3.5), width: .inches(1), height: .inches(1)))

        let slide1 = try deck.slides.duplicate(at: 0)

        // Layout and media stay shared.
        #expect(slide0.layout?.part.uri == slide1.layout?.part.uri)
        let pic0Rel = try #require(slide0.part.rels.first(ofType: RelType.image))
        let pic1Rel = try #require(slide1.part.rels.first(ofType: RelType.image))
        #expect(
            PackURI.resolve(target: pic0Rel.target, relativeTo: slide0.part.uri.baseURI)
                == PackURI.resolve(target: pic1Rel.target, relativeTo: slide1.part.uri.baseURI)
        )

        // Classic chart and its embedded workbook are independently cloned.
        let chart0 = try #require(slide0.charts.first)
        let chart1 = try #require(slide1.charts.first)
        #expect(chart0.part.uri != chart1.part.uri)
        #expect(chart0.workbookPart?.uri != chart1.workbookPart?.uri)

        try chart1.replaceData(ChartData(categories: ["Q3", "Q4"], name: "Updated ARR", values: [99, 120]))
        #expect(chart0.categories == ["Q1", "Q2"])
        #expect(chart0.series.first?.name == "Original ARR")
        #expect(chart0.series.first?.values == [10, 20])
        #expect(chart1.categories == ["Q3", "Q4"])
        #expect(chart1.series.first?.values == [99, 120])

        let wb0 = try ChartWorkbookReader(data: try #require(chart0.workbookPart).decodedData())
        let wb1 = try ChartWorkbookReader(data: try #require(chart1.workbookPart).decodedData())
        #expect(wb0.cells(for: "Sheet1!$B$2:$B$3")?.compactMap { $0?.number } == [10, 20])
        #expect(wb1.cells(for: "Sheet1!$B$2:$B$3")?.compactMap { $0?.number } == [99, 120])

        // ExtendedChart and its embedded workbook are independently cloned.
        let ext0 = try #require(slide0.extendedCharts.first)
        let ext1 = try #require(slide1.extendedCharts.first)
        #expect(ext0.part.uri != ext1.part.uri)
        #expect(ext0.workbookPart?.uri != ext1.workbookPart?.uri)

        try ext1.replaceData(ChartData(categories: ["Base", "Lift", "Final"], name: "Updated Bridge", values: [200, 50, 250]))
        #expect(ext0.categories == ["Start", "Delta", "End"])
        #expect(ext0.series.first?.values == [100, 25, 125])
        #expect(ext1.categories == ["Base", "Lift", "Final"])
        #expect(ext1.series.first?.values == [200, 50, 250])

        let extWB0 = try ChartWorkbookReader(data: try #require(ext0.workbookPart).decodedData())
        let extWB1 = try ChartWorkbookReader(data: try #require(ext1.workbookPart).decodedData())
        #expect(extWB0.cells(for: "Sheet1!$B$2:$B$4")?.compactMap { $0?.number } == [100, 25, 125])
        #expect(extWB1.cells(for: "Sheet1!$B$2:$B$4")?.compactMap { $0?.number } == [200, 50, 250])

        // SmartArt data/layout/quickStyle/colors/drawing parts are independently cloned.
        for relType in [SmartArt.dataRelType, SmartArt.layoutRelType, SmartArt.quickStyleRelType, SmartArt.colorsRelType, SmartArt.drawingRelType] {
            let rel0 = try #require(slide0.part.rels.first(ofType: relType))
            let rel1 = try #require(slide1.part.rels.first(ofType: relType))
            let uri0 = PackURI.resolve(target: rel0.target, relativeTo: slide0.part.uri.baseURI)
            let uri1 = PackURI.resolve(target: rel1.target, relativeTo: slide1.part.uri.baseURI)
            #expect(uri0 != uri1, "Expected distinct SmartArt URI for \(relType)")
        }
        let data1Rel = try #require(slide1.part.rels.first(ofType: SmartArt.dataRelType))
        let data1Part = try deck.package.part(at: PackURI.resolve(target: data1Rel.target, relativeTo: slide1.part.uri.baseURI))
        let data1DOM = try data1Part.dom()
        var firstText: XML.Element?
        var stack: [XML.Element] = [data1DOM]
        while let element = stack.popLast() {
            if element.name == "a:t" && element.textContent == "Plan" {
                firstText = element
                break
            }
            stack.append(contentsOf: element.childElements.reversed())
        }
        try #require(firstText).children = [.text("Mutated Step")]
        data1Part.markDirty()

        #expect(slide0.smartArtTexts == [["Plan", "Build", "Ship"]])
        #expect(slide1.smartArtTexts == [["Mutated Step", "Build", "Ship"]])

        // Validation and save/reopen stay completely clean.
        #expect(try deck.validate().isEmpty)
        let reopened = try Presentation(data: deck.serializedData())
        #expect(try reopened.validate().isEmpty)
        #expect(try reopened.slides[0].charts.first?.series.first?.values == [10, 20])
        #expect(try reopened.slides[1].charts.first?.series.first?.values == [99, 120])
        #expect(try reopened.slides[0].extendedCharts.first?.series.first?.values == [100, 25, 125])
        #expect(try reopened.slides[1].extendedCharts.first?.series.first?.values == [200, 50, 250])
        #expect(try reopened.slides[0].smartArtTexts == [["Plan", "Build", "Ship"]])
        #expect(try reopened.slides[1].smartArtTexts == [["Mutated Step", "Build", "Ship"]])
    }

    @Test func duplicateWithMissingChartTargetFailsAtomicallyWithoutAddingSlide() throws {
        let deck = try Presentation()
        let slide0 = try deck.slides[0]
        slide0.part.rels.add(type: RelType.chart, target: "../charts/missing99.xml")
        let partCountBefore = deck.package.parts.count
        let slideCountBefore = deck.slides.count

        #expect(throws: RostrumError.self) {
            _ = try deck.slides.duplicate(at: 0)
        }
        #expect(deck.slides.count == slideCountBefore)
        #expect(deck.package.parts.count == partCountBefore)
    }

    @Test func duplicateRefusesOwnedObjectTargetingStructuralSlidePart() throws {
        let deck = try Presentation()
        let slide0 = try deck.slides[0]
        _ = try slide0.shapes.addChart(
            .line,
            data: ChartData(categories: ["A", "B"], name: "S1", values: [1, 2]),
            frame: Rect(x: .inches(1), y: .inches(1), width: .inches(4), height: .inches(3))
        )
        let chart = try #require(slide0.charts.first)
        chart.part.rels.add(type: RelType.package, target: "../slides/slide1.xml")
        let partCountBefore = deck.package.parts.count
        let slideCountBefore = deck.slides.count

        #expect(throws: RostrumError.self) {
            _ = try deck.slides.duplicate(at: 0)
        }
        #expect(deck.slides.count == slideCountBefore)
        #expect(deck.package.parts.count == partCountBefore)
    }

    @Test func duplicateRefusesOwnedObjectTargetingAnnotationsAndPackageSingletons() throws {
        // Test both relationship orderings: chart before notes/comments, and notes/comments before chart.
        for annotationsFirst in [false, true] {
            let deck = try Presentation()
            let slide0 = try deck.slides[0]
            if annotationsFirst {
                try slide0.setNotes("Original note")
                try slide0.addComment("Original comment", author: "Ada")
            }
            _ = try slide0.shapes.addChart(
                .line,
                data: ChartData(categories: ["A", "B"], name: "S1", values: [1, 2]),
                frame: Rect(x: .inches(1), y: .inches(1), width: .inches(4), height: .inches(3))
            )
            if !annotationsFirst {
                try slide0.setNotes("Original note")
                try slide0.addComment("Original comment", author: "Ada")
            }

            let notesRel = try #require(slide0.part.rels.first(ofType: RelType.notesSlide))
            let notesURI = PackURI.resolve(target: notesRel.target, relativeTo: slide0.part.uri.baseURI)
            let commentRel = try #require(slide0.part.rels.first(ofType: ModernComments.commentsRelType))
            let commentURI = PackURI.resolve(target: commentRel.target, relativeTo: slide0.part.uri.baseURI)

            for targetURI in [notesURI, commentURI, PackURI("/ppt/presProps.xml")] {
                let chart = try #require(slide0.charts.first)
                let badRelID = chart.part.rels.add(
                    type: RelType.package,
                    target: chart.part.uri.relativeReference(to: targetURI)
                )
                let partCountBefore = deck.package.parts.count
                let slideCountBefore = deck.slides.count
                #expect(throws: RostrumError.self) {
                    _ = try deck.slides.duplicate(at: 0)
                }
                #expect(deck.slides.count == slideCountBefore)
                #expect(deck.package.parts.count == partCountBefore)
                chart.part.rels.remove(rId: badRelID)
            }
        }
    }

    @Test func duplicatePreservesPercentEncodedNamesXlsxOverridesCyclesSubpartsAndPassthrough() throws {
        let deck = try Presentation()
        let slide0 = try deck.slides[0]
        _ = try slide0.shapes.addChart(
            .barClustered,
            data: ChartData(categories: ["Q1", "Q2"], name: "ARR", values: [10, 20]),
            frame: Rect(x: .inches(1), y: .inches(1), width: .inches(4), height: .inches(3))
        )
        let chart0 = try #require(slide0.charts.first)

        // 1. Replace workbook with a percent-encoded URI carrying a custom per-part Override,
        //    while keeping package Default["xlsx"] = ContentType.xlsx intact.
        let customXlsxCT = "application/vnd.ms-excel.sheet.macroEnabled.12"
        let encodedWBURI = PackURI("/ppt/embeddings/Book%201.xlsx")
        let origWB = try #require(chart0.workbookPart)
        let wbBytes = try origWB.decodedData()
        _ = deck.package.addPart(uri: encodedWBURI, contentType: customXlsxCT, blob: wbBytes)
        deck.package.contentTypes.setDefault(extension: "xlsx", contentType: ContentType.xlsx)
        if let oldPkgRel = chart0.part.rels.first(ofType: RelType.package) {
            chart0.part.rels.remove(rId: oldPkgRel.rId)
            chart0.part.rels.add(
                rId: oldPkgRel.rId,
                type: RelType.package,
                target: chart0.part.uri.relativeReference(to: encodedWBURI)
            )
        }
        // Also add a percent-escape ending in hex digits (Book%a5.xlsx) and a chartStyle + cycle + external package + case collision.
        let hexEncodedURI = PackURI("/ppt/embeddings/Book%a5.xlsx")
        _ = deck.package.addPart(uri: hexEncodedURI, contentType: ContentType.xlsx, blob: wbBytes)
        deck.package.contentTypes.removeOverride(partName: hexEncodedURI)
        chart0.part.rels.add(type: RelType.package, target: chart0.part.uri.relativeReference(to: hexEncodedURI))

        let chartStyleURI = PackURI("/ppt/charts/style1.xml")
        let chartStylePart = deck.package.addPart(
            uri: chartStyleURI,
            contentType: "application/vnd.ms-office.chartstyle+xml",
            blob: Data("<cs:chartStyle xmlns:cs=\"http://schemas.microsoft.com/office/drawing/2012/chartStyle\"/>".utf8)
        )
        // Cycle back from chartStyle to chart1.xml must terminate cleanly without infinite recursion.
        chartStylePart.rels.add(
            type: RelType.chart,
            target: chartStyleURI.relativeReference(to: chart0.part.uri)
        )
        chart0.part.rels.add(
            type: "http://schemas.microsoft.com/office/2011/relationships/chartStyle",
            target: chart0.part.uri.relativeReference(to: chartStyleURI)
        )
        // External workbook link stays external.
        chart0.part.rels.add(type: RelType.package, target: "https://example.com/linked.xlsx", isExternal: true)
        // Pre-existing uppercase collision /ppt/charts/CHART2.xml must be skipped case-insensitively.
        _ = deck.package.addPart(
            uri: PackURI("/ppt/charts/CHART2.xml"),
            contentType: ContentType.chart,
            blob: Data("<c:chartSpace/>".utf8)
        )

        // Reopen from serialized bytes to also verify deferred compressed bitstream passthrough.
        let archiveBytes = try deck.serializedData()
        let reopened = try Presentation(data: archiveBytes)
        let origChartPart = try reopened.package.part(at: PackURI("/ppt/charts/chart1.xml"))
        #expect(!origChartPart.isBlobMaterialized)

        let dup = try reopened.slides.duplicate(at: 0)
        #expect(!origChartPart.isBlobMaterialized)

        let dupChart = try #require(dup.charts.first)
        // Case-insensitive collision avoided: skipped CHART2.xml -> chart3.xml.
        #expect(dupChart.part.uri == PackURI("/ppt/charts/chart3.xml"))
        #expect(!dupChart.part.isBlobMaterialized)

        // Percent-encoded workbook names stay valid (never mangled to Book%1.xlsx or Book%a1.xlsx).
        let dupPkgTargets = dupChart.part.rels.items
            .filter { $0.type == RelType.package && !$0.isExternal }
            .map { PackURI.resolve(target: $0.target, relativeTo: dupChart.part.uri.baseURI) }
        #expect(dupPkgTargets.contains(PackURI("/ppt/embeddings/Book%202.xlsx")))
        #expect(dupPkgTargets.contains(PackURI("/ppt/embeddings/Book%a51.xlsx")))

        // Package-wide xlsx Default was NOT overwritten by customXlsxCT, and Override on Book%202.xlsx was preserved.
        #expect(reopened.package.contentTypes.defaults["xlsx"] == ContentType.xlsx)
        #expect(reopened.package.contentTypes.overrides[PackURI("/ppt/embeddings/Book%202.xlsx")] == customXlsxCT)
        #expect(reopened.package.contentTypes.overrides[PackURI("/ppt/embeddings/Book%a51.xlsx")] == nil)

        // Chart style subpart cloned independently and cycle points back to cloned chart3.xml.
        let dupStyleRel = try #require(dupChart.part.rels.first(ofType: "http://schemas.microsoft.com/office/2011/relationships/chartStyle"))
        let dupStyleURI = PackURI.resolve(target: dupStyleRel.target, relativeTo: dupChart.part.uri.baseURI)
        #expect(dupStyleURI == PackURI("/ppt/charts/style2.xml"))
        let dupStylePart = try reopened.package.part(at: dupStyleURI)
        let backRel = try #require(dupStylePart.rels.first(ofType: RelType.chart))
        #expect(PackURI.resolve(target: backRel.target, relativeTo: dupStyleURI.baseURI) == dupChart.part.uri)

        // External package relationship stayed external.
        #expect(dupChart.part.rels.items.contains { $0.type == RelType.package && $0.isExternal && $0.target == "https://example.com/linked.xlsx" })
    }
}
