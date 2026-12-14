import Foundation
import Testing
@testable import Rostrum

@Suite struct ChartFidelityAndPerfTests {
    private let frame = Rect(x: .inches(1), y: .inches(1), width: .inches(8), height: .inches(4))

    private func makeBarDeck() throws -> (Presentation, Chart, ChartData) {
        let deck = try Presentation()
        let data = ChartData(categories: ["Q1", "Q2", "Q3"], series: [
            .init(name: "Rev", values: [10, 20, 30]),
            .init(name: "Cost", values: [4, 5, 6]),
        ])
        _ = try deck.slides[0].shapes.addChart(.barClustered, data: data, frame: frame)
        let chart = try #require(deck.charts.first)
        return (deck, chart, data)
    }

    @Test func workbookFormulaGuardRejectsMangledQuotesAndExtraWorkbookReferences() throws {
        // 1. Standard quoted 'Sheet1'! is still accepted.
        do {
            let (_, chart, data) = try makeBarDeck()
            let tx = try #require(chart.seriesElements[0].firstChild(named: "c:tx"))
            Chart.setFormula("'Sheet1'!$B$1", in: tx)
            #expect(chart.replacementProblem(for: data) == nil)
        }

        // 2. Mangled single quotes must be refused instead of globally stripped.
        for bad in ["'S'h'e'e't'1'!$B$1", "Sheet1!'$B$1", "'Sheet1''!$B$1"] {
            let (_, chart, data) = try makeBarDeck()
            let tx = try #require(chart.seriesElements[0].firstChild(named: "c:tx"))
            Chart.setFormula(bad, in: tx)
            #expect(chart.replacementProblem(for: data) == .workbookLayoutNotRecognized(formula: bad))
        }

        // 3. Extra workbook c:f outside c:tx/c:cat/c:val (linked chart title, custom error bars, c15:datalabelsRange) must be refused.
        do {
            let (_, chart, data) = try makeBarDeck()
            let cChart = try #require(chart.root?.firstChild(named: "c:chart"))
            let title = try XML.parse(Data("<c:title><c:tx><c:strRef><c:f>Sheet1!$E$1</c:f><c:strCache><c:ptCount val=\"1\"/><c:pt idx=\"0\"><c:v>Linked</c:v></c:pt></c:strCache></c:strRef></c:tx></c:title>".utf8))
            cChart.insertChild(title, beforeAnyOf: ["c:plotArea"])
            #expect(chart.replacementProblem(for: data) == .workbookLayoutNotRecognized(formula: "Sheet1!$E$1"))
        }
        do {
            let (_, chart, data) = try makeBarDeck()
            let errBars = try XML.parse(Data("<c:errBars><c:errDir val=\"y\"/><c:errBarType val=\"both\"/><c:errValType val=\"cust\"/><c:plus><c:numRef><c:f>Sheet1!$D$2:$D$4</c:f></c:numRef></c:plus></c:errBars>".utf8))
            chart.seriesElements[0].insertChild(errBars, beforeAnyOf: ["c:cat", "c:val"])
            #expect(chart.replacementProblem(for: data) == .workbookLayoutNotRecognized(formula: "Sheet1!$D$2:$D$4"))
        }
        do {
            let (_, chart, data) = try makeBarDeck()
            let extLst = try XML.parse(Data("<c:extLst><c:ext uri=\"{02D57815-91ED-43cb-92C2-25804820EDAC}\"><c15:datalabelsRange><c15:f>Sheet1!$F$2:$F$4</c15:f></c15:datalabelsRange></c:ext></c:extLst>".utf8))
            chart.seriesElements[0].appendElement(extLst)
            #expect(chart.replacementProblem(for: data) == .workbookLayoutNotRecognized(formula: "Sheet1!$F$2:$F$4"))
        }

        // 4. Formula-less error bars (e.g. percentage or empty c:errBars) remain allowed.
        do {
            let (_, chart, data) = try makeBarDeck()
            let errBars = try XML.parse(Data("<c:errBars><c:errValType val=\"percentage\"/><c:val val=\"10\"/></c:errBars>".utf8))
            chart.seriesElements[0].insertChild(errBars, beforeAnyOf: ["c:cat", "c:val"])
            #expect(chart.replacementProblem(for: data) == nil)
        }
    }

    @Test func axisBoundsValidationChartNumberPrecisionAndNumericCacheParsing() throws {
        let deck = try Presentation()
        let data = ChartData(categories: ["A", "B"], values: [1, 2])

        // majorUnit <= 0 and min >= max must be rejected before writing.
        #expect(throws: RostrumError.self) {
            _ = try deck.slides[0].shapes.addChart(.barClustered, data: data, frame: frame,
                options: ChartOptions(valueAxis: AxisOptions(majorUnit: 0)))
        }
        #expect(throws: RostrumError.self) {
            _ = try deck.slides[0].shapes.addChart(.barClustered, data: data, frame: frame,
                options: ChartOptions(valueAxis: AxisOptions(majorUnit: -5)))
        }
        #expect(throws: RostrumError.self) {
            _ = try deck.slides[0].shapes.addChart(.barClustered, data: data, frame: frame,
                options: ChartOptions(valueAxis: AxisOptions(min: 10, max: 10)))
        }
        #expect(throws: RostrumError.self) {
            _ = try deck.slides[0].shapes.addChart(.barClustered, data: data, frame: frame,
                options: ChartOptions(valueAxis: AxisOptions(min: 20, max: 10)))
        }

        // chartNumber preserves 15 significant digits, exact integers < 2^53, -0.0 -> "0", and 0.1+0.2 == "0.3".
        #expect(chartNumber(0.1 + 0.2) == "0.3")
        #expect(chartNumber(-0.0) == "0")
        #expect(chartNumber(1_000_000_000_000_001.0) == "1000000000000001")
        #expect(chartNumber(3.14159265358979) == "3.14159265358979")
        #expect(chartNumber(1234567890.12345) == "1234567890.12345")

        // Chart.numbers trims XML whitespace and rejects C99 hex floats.
        let val = try XML.parse(Data("""
        <c:val><c:numRef><c:numCache><c:ptCount val="5"/>
          <c:pt idx="0"><c:v>  42.5 \n</c:v></c:pt>
          <c:pt idx="1"><c:v>0x1p4</c:v></c:pt>
          <c:pt idx="2"><c:v>-0X1.8p1</c:v></c:pt>
          <c:pt idx="3"><c:v>\t-12.25\r</c:v></c:pt>
          <c:pt idx="4"><c:v>NaN</c:v></c:pt>
        </c:numCache></c:numRef></c:val>
        """.utf8))
        #expect(Chart.numbers(in: val) == [42.5, nil, nil, -12.25, nil])
    }

    @Test func barAreaComboOmitsMidCatAndPieDataLabelsHonorTextStyle() throws {
        let deck = try Presentation()
        let combo = ComboChartData(categories: ["Q1", "Q2", "Q3"], groups: [
            .init(kind: .barClustered, series: [.init(name: "Bars", values: [10, 20, 30])], axis: .primary),
            .init(kind: .area, series: [.init(name: "Area", values: [5, 15, 25])], axis: .primary),
            .init(kind: .area, series: [.init(name: "SecArea", values: [1, 2, 3])], axis: .secondary),
        ])
        _ = try deck.slides[0].shapes.addComboChart(combo, frame: frame)
        let comboChart = try #require(deck.charts.first)
        let valAxes = try #require(comboChart.root?.firstChild(named: "c:chart")?.firstChild(named: "c:plotArea")?.children(named: "c:valAx"))
        #expect(valAxes.count == 2)
        // Primary axis has bar + area -> must omit midCat so bars are not clipped.
        #expect(valAxes[0].firstChild(named: "c:crossBetween") == nil)
        // Secondary axis is area-only -> still emits midCat.
        #expect(valAxes[1].firstChild(named: "c:crossBetween")?[attribute: "val"] == "midCat")

        // Pie and doughnut charts must apply options.text to c:dLbls (c:txPr).
        let textStyle = ChartTextStyle(font: "Avenir Next", color: Color("123456"), sizePt: 11)
        let pieData = ChartData(categories: ["A", "B", "C"], values: [30, 50, 20])
        for kind in [ChartKind.pie, ChartKind.doughnut] {
            let pieDeck = try Presentation()
            _ = try pieDeck.slides[0].shapes.addChart(kind, data: pieData, frame: frame,
                options: ChartOptions(dataLabels: DataLabelOptions(showValue: true), text: textStyle))
            let pieChart = try #require(pieDeck.charts.first)
            let dLbls = try #require(pieChart.plots.first?.firstChild(named: "c:dLbls"))
            let defRPr = dLbls.firstChild(named: "c:txPr")?.firstChild(named: "a:p")?
                .firstChild(named: "a:pPr")?.firstChild(named: "a:defRPr")
            #expect(defRPr?[attribute: "sz"] == "1100")
            #expect(defRPr?.firstChild(named: "a:latin")?[attribute: "typeface"] == "Avenir Next")
            #expect(defRPr?.firstChild(named: "a:solidFill")?.firstChild(named: "a:srgbClr")?[attribute: "val"] == "123456")
        }
    }

    @Test func replaceDataPreservesCacheOrderBeforeExtLstWithGaps() throws {
        let deck = try Presentation()
        let categories = (0..<200).map { "C\($0)" }
        let initialValues: [Double?] = (0..<200).map { $0 % 10 == 0 ? nil : Double($0) }
        let updatedValues: [Double?] = (0..<200).map { $0 % 7 == 0 ? nil : Double($0) * 1.5 }
        let data = ChartData(categories: categories, series: [.init(name: "S1", values: initialValues)])
        _ = try deck.slides[0].shapes.addChart(.line, data: data, frame: frame)
        let chart = try #require(deck.charts.first)
        let numCache = try #require(chart.seriesElements[0].firstChild(named: "c:val").flatMap(Chart.numberCache(in:)))
        numCache.appendElement(XML.Element("c:extLst"))

        let replacement = ChartData(categories: categories, series: [.init(name: "S1-New", values: updatedValues)])
        try chart.replaceData(replacement)

        let childNames = numCache.childElements.map(\.name)
        #expect(childNames.first == "c:formatCode")
        #expect(childNames[1] == "c:ptCount")
        #expect(childNames.last == "c:extLst")
        #expect(chart.data?.series.first?.values == updatedValues)
    }
}
