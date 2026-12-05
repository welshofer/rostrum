import Foundation
import Testing
@testable import Rostrum

@Suite struct SlideDuplicateCloningTests {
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
}
