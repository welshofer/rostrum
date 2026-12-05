import Foundation
import Testing
@testable import Rostrum

@Suite("Chart and ExtendedChart numeric, title, replaceData, and empty-series hardening")
struct ChartReadWriteHardeningTests {

    private static let frame = Rect(x: .inches(1), y: .inches(1), width: .inches(8), height: .inches(4))

    @Test func extendedChartReadNumberDimensionFiltersNonFiniteToNil() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        _ = try slide.shapes.addExtendedChart(
            .waterfall,
            data: ChartData(categories: ["A", "B", "C", "D"], name: "Values", values: [10, 20, 30, 40]),
            frame: Self.frame
        )
        let chart = try #require(slide.extendedCharts.first)
        let numDim = try #require(
            try chart.part.dom().firstChild(named: "cx:chartData")?.firstChild(named: "cx:data")?.firstChild(named: "cx:numDim")
        )
        let lvl = try #require(numDim.firstChild(named: "cx:lvl"))
        let pts = lvl.children(named: "cx:pt")
        pts[0].children = [.text("NaN")]
        pts[1].children = [.text("Infinity")]
        pts[2].children = [.text("-inf")]
        pts[3].children = [.text("42.5")]

        let values = try #require(chart.series.first?.values)
        #expect(values.count == 4)
        #expect(values[0] == nil)
        #expect(values[1] == nil)
        #expect(values[2] == nil)
        #expect(values[3] == 42.5)
    }

    @Test func extendedChartReplaceDataPreflightsHeaderFormulaAndClearsStaleRich() throws {
        // Part A: non-canonical cx:tx/cx:txData/cx:f must fail atomically before mutating DOM or workbook.
        let deckA = try Presentation()
        let slideA = try deckA.slides[0]
        _ = try slideA.shapes.addExtendedChart(
            .funnel,
            data: ChartData(categories: ["Leads", "Won"], name: "Pipe", values: [100, 25]),
            frame: Self.frame
        )
        let chartA = try #require(slideA.extendedCharts.first)
        let serA = try #require(
            try chartA.part.dom()
                .firstChild(named: "cx:chart")?
                .firstChild(named: "cx:plotArea")?
                .firstChild(named: "cx:plotAreaRegion")?
                .firstChild(named: "cx:series")
        )
        let txDataA = try #require(serA.firstChild(named: "cx:tx")?.firstChild(named: "cx:txData"))
        txDataA.insertChild(XML.Element("cx:f", children: [.text("Summary!$Z$99")]), beforeAnyOf: ["cx:v"])
        chartA.part.flushIfDirty()
        let beforeChartBytes = try chartA.part.decodedData()
        let beforeWorkbookBytes = try #require(chartA.workbookPart).decodedData()

        let replacement = ChartData(categories: ["Stage 1", "Stage 2"], name: "Updated", values: [50, 10])
        #expect {
            try chartA.replaceData(replacement)
        } throws: { error in
            guard case Chart.ReplacementProblem.workbookLayoutNotRecognized(let formula) = error else { return false }
            return formula == "Summary!$Z$99"
        }
        #expect(!chartA.part.isDirty)
        #expect(try chartA.part.decodedData() == beforeChartBytes)
        #expect(try #require(chartA.workbookPart).decodedData() == beforeWorkbookBytes)

        // Part B: canonical header formula is rewritten and stale cx:rich is removed on replaceData.
        let deckB = try Presentation()
        let slideB = try deckB.slides[0]
        _ = try slideB.shapes.addExtendedChart(
            .funnel,
            data: ChartData(categories: ["Leads", "Won"], name: "OldName", values: [100, 25]),
            frame: Self.frame
        )
        let chartB = try #require(slideB.extendedCharts.first)
        let serB = try #require(
            try chartB.part.dom()
                .firstChild(named: "cx:chart")?
                .firstChild(named: "cx:plotArea")?
                .firstChild(named: "cx:plotAreaRegion")?
                .firstChild(named: "cx:series")
        )
        let txB = try #require(serB.firstChild(named: "cx:tx"))
        let txDataB = try #require(txB.firstChild(named: "cx:txData"))
        txDataB.insertChild(XML.Element("cx:f", children: [.text("Sheet1!$C$1")]), beforeAnyOf: ["cx:v"])
        let staleRich = XML.Element("cx:rich", children: [
            .element(XML.Element("a:p", children: [
                .element(XML.Element("a:r", children: [.element(XML.Element("a:t", children: [.text("Stale Rich")]))])),
            ])),
        ])
        txB.appendElement(staleRich)

        try chartB.replaceData(replacement)

        #expect(txB.firstChild(named: "cx:rich") == nil)
        #expect(txB.firstChild(named: "a:rich") == nil)
        #expect(txB.firstChild(named: "cx:txData")?.firstChild(named: "cx:v")?.textContent == "Updated")
        #expect(txB.firstChild(named: "cx:txData")?.firstChild(named: "cx:f")?.textContent == "Sheet1!$B$1")
    }

    @Test func chartAndExtendedChartTitlesPreserveBreaksAndFields() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        _ = try slide.shapes.addChart(
            .barClustered,
            data: ChartData(categories: ["A"], name: "S", values: [10]),
            frame: Self.frame,
            options: ChartOptions(title: "Placeholder")
        )
        let stdChart = try #require(slide.charts.first)
        let stdRich = try #require(
            try stdChart.part.dom()
                .firstChild(named: "c:chart")?
                .firstChild(named: "c:title")?
                .firstChild(named: "c:tx")?
                .firstChild(named: "c:rich")
        )
        let richPara = XML.Element("a:p", children: [
            .element(XML.Element("a:r", children: [.element(XML.Element("a:t", children: [.text("Revenue")]))])),
            .element(XML.Element("a:br")),
            .element(XML.Element("a:fld", attributes: [("id", "{11111111-1111-1111-1111-111111111111}"), ("type", "slidenum")], children: [
                .element(XML.Element("a:t", children: [.text("FY26")])),
            ])),
        ])
        stdRich.removeChildren(named: "a:p")
        stdRich.appendElement(richPara)
        #expect(stdChart.title == "Revenue\nFY26")

        _ = try slide.shapes.addExtendedChart(
            .waterfall,
            data: ChartData(categories: ["A"], name: "S", values: [10]),
            frame: Self.frame,
            title: "Placeholder"
        )
        let extChart = try #require(slide.extendedCharts.first)
        let extTx = try #require(
            try extChart.part.dom()
                .firstChild(named: "cx:chart")?
                .firstChild(named: "cx:title")?
                .firstChild(named: "cx:tx")
        )
        extTx.removeChildren(named: "cx:txData")
        extTx.appendElement(XML.Element("cx:rich", children: [.element(richPara.deepCopy())]))
        #expect(extChart.title == "Revenue\nFY26")
    }

    @Test func emptyScatterAndBubbleSeriesEmitNumLitWithoutInvertedRanges() throws {
        let scatterBytes = ChartXML.scatterChartSpace(
            data: XYChartData(name: "EmptyXY", points: []),
            colors: nil,
            options: ChartOptions()
        )
        let scatterText = String(decoding: scatterBytes, as: UTF8.self)
        #expect(!scatterText.contains("$2:$"))
        let scatterDOM = try XML.parse(scatterBytes)
        let scatterSer = try #require(
            scatterDOM.firstChild(named: "c:chart")?
                .firstChild(named: "c:plotArea")?
                .firstChild(named: "c:scatterChart")?
                .firstChild(named: "c:ser")
        )
        #expect(scatterSer.firstChild(named: "c:xVal")?.firstChild(named: "c:numLit")?.firstChild(named: "c:ptCount")?[attribute: "val"] == "0")
        #expect(scatterSer.firstChild(named: "c:yVal")?.firstChild(named: "c:numLit")?.firstChild(named: "c:ptCount")?[attribute: "val"] == "0")

        let bubbleBytes = ChartXML.bubbleChartSpace(
            data: BubbleChartData(name: "EmptyBubble", points: []),
            colors: nil,
            options: ChartOptions()
        )
        let bubbleText = String(decoding: bubbleBytes, as: UTF8.self)
        #expect(!bubbleText.contains("$2:$"))
        let bubbleDOM = try XML.parse(bubbleBytes)
        let bubbleSer = try #require(
            bubbleDOM.firstChild(named: "c:chart")?
                .firstChild(named: "c:plotArea")?
                .firstChild(named: "c:bubbleChart")?
                .firstChild(named: "c:ser")
        )
        #expect(bubbleSer.firstChild(named: "c:xVal")?.firstChild(named: "c:numLit")?.firstChild(named: "c:ptCount")?[attribute: "val"] == "0")
        #expect(bubbleSer.firstChild(named: "c:yVal")?.firstChild(named: "c:numLit")?.firstChild(named: "c:ptCount")?[attribute: "val"] == "0")
        #expect(bubbleSer.firstChild(named: "c:bubbleSize")?.firstChild(named: "c:numLit")?.firstChild(named: "c:ptCount")?[attribute: "val"] == "0")
    }
}
