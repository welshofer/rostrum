import Foundation
import Testing
@testable import Rostrum

@Suite struct ChartPreviewFidelityTests {
    @Test func numericFormatsPreserveUnitsAndDistinguishLiteralPercent() {
        let cases: [(String, Double, String)] = [
            (#"0"%""#, 20, "20%"), (#"0.0"%""#, 1.2, "1.2%"),
            (#"0\%"#, 20, "20%"), ("0%", 0.2, "20%"), ("0.0%", -0.125, "-12.5%"),
            ("\"$\"#,##0.0\"B\"", 64.7, "$64.7B"), ("#,##0\"K\"", 1200, "1,200K"),
            (#"0.0,,"M""#, 1250000, "1.3M"), ("0.##", 1.2, "1.2"),
            (#"0.0;(0.0);"—""#, -3.2, "(3.2)"), (#"0.0;(0.0);"—""#, 0, "—"),
            (#"0"; units""#, 5, "5; units"), (#"0"\"quoted\"""#, 5, "5\"quoted\""),
            ("0;;", -3, ""), ("000", 3, "003"), ("General", 123.25, "123.25")
        ]
        for (code, value, expected) in cases {
            let format = ChartNumberFormat(code)
            #expect(format.isSupported, "\(code)")
            #expect(format.string(value) == expected, "\(code) for \(value)")
        }
        for code in ["0.0E+00", "yyyy-mm-dd", "mm:ss", "# ?/?", "[Red]0", "0_)", "0* ", "[>=0]0", "0\"unterminated", "0\\", "0;0;0;0;0"] {
            #expect(!ChartNumberFormat(code).isSupported, "\(code)")
        }
        #expect(ChartNumberFormat("0").string(.infinity).isEmpty)
    }

    private func make(_ kind: ChartKind = .barClustered, values: [Double] = [17, 31], options: ChartOptions = .init()) throws -> (Presentation, XML.Element) {
        let deck = try Presentation()
        try deck.slides[0].shapes.addChart(kind,
            data: ChartData(categories: values.indices.map { "Group \($0 + 1)" }, name: "Sample", values: values),
            frame: Rect(x: .inches(1), y: .inches(1), width: .inches(8), height: .inches(4)), options: options)
        return (deck, try deck.package.part(at: PackURI("/ppt/charts/chart1.xml")).dom())
    }

    private func descendants(_ root: XML.Element, _ name: String) -> [XML.Element] {
        (root.name == name ? [root] : []) + root.childElements.flatMap { descendants($0, name) }
    }
    private func text(_ svg: String) throws -> [XML.Element] { descendants(try XML.parse(Data(svg.utf8)), "text") }
    private func style(_ hex: String, size: Int, extra: String = "") throws -> XML.Element {
        try XML.parse(Data("""
        <c:txPr><a:bodyPr/><a:lstStyle/><a:p><a:pPr><a:defRPr sz="\(size)" \(extra)>
        <a:solidFill><a:srgbClr val="\(hex)"/></a:solidFill><a:latin typeface="Chosen Font"/>
        </a:defRPr></a:pPr></a:p></c:txPr>
        """.utf8))
    }

    @Test func savedChartsKeepLiteralPercentLabelsAndTheirSourceStyle() throws {
        let (deck, root) = try make(options: ChartOptions(
            dataLabels: DataLabelOptions(showValue: true, numberFormat: #"0"%""#, position: "outEnd"),
            valueAxis: AxisOptions(min: 0, max: 40, majorUnit: 10, numberFormat: #"0"%""#)))
        root.removeChildren(named: "c:txPr")
        root.appendElement(try style("FFFFFF", size: 1300))
        let plot = try #require(descendants(root, "c:barChart").first)
        let labels = try #require(plot.firstChild(named: "c:dLbls"))
        labels.appendElement(try style("FFAA00", size: 1500, extra: "b=\"1\" i=\"1\""))
        let part = try deck.package.part(at: PackURI("/ppt/charts/chart1.xml")); part.markDirty()
        let saved = try deck.serializedData()
        let reopened = try Presentation(data: saved)
        let svg = try reopened.renderSVG(slideAt: 0)
        let texts = try text(svg)
        #expect(texts.contains { $0.textContent == "20%" && $0[attribute: "fill"] == "#FFFFFF" && $0[attribute: "font-size"] == "13" })
        #expect(!texts.contains { $0.textContent == "2000%" })
        for value in ["17%", "31%"] {
            let label = try #require(texts.first { $0.textContent == value })
            #expect(label[attribute: "fill"] == "#FFAA00")
            #expect(label[attribute: "font-size"] == "15")
            #expect(label[attribute: "font-weight"] == "bold")
            #expect(label[attribute: "font-style"] == "italic")
            #expect(label[attribute: "font-family"]?.contains("Chosen Font") == true)
        }
        #expect(try reopened.serializedData() == saved)
        #expect(try reopened.renderSVG(slideAt: 0) == svg)
        #expect(try reopened.validate().isEmpty)
    }

    @Test func compactChartFlagsKeepExplicitVisibilityAndGeometryAfterReopening() throws {
        let (deck, root) = try make(options: .init(dataLabels: .init(showValue: true),
            valueAxis: .init(title: "Units", hidden: true), categoryAxisTitle: "Groups"))
        let chart = try #require(deck.charts.first)
        let labels = try #require(descendants(root, "c:dLbls").first)
        let point = try XML.parse(Data("<c:dLbl><c:idx val=\"1\"/><c:delete val=\"1\"/></c:dLbl>".utf8))
        labels.insertChild(point, beforeAnyOf: ["c:showLegendKey", "c:showVal"])
        let axes = descendants(root, "c:catAx") + descendants(root, "c:valAx")
        let deletions = axes.compactMap { $0.firstChild(named: "c:delete") }
        try #require(deletions.count == 2)
        let show = try #require(labels.firstChild(named: "c:showVal"))
        let hide = try #require(point.firstChild(named: "c:delete"))
        let flags = deletions + [show, hide]
        for flag in flags { flag[attribute: "val"] = "true" }
        let explicit = try deck.renderSVGReportingProblems(slideAt: 0)
        #expect(try text(explicit.svg).map(\.textContent) == ["17"])
        for flag in flags { flag[attribute: "val"] = nil }
        chart.part.markDirty()
        let saved = try deck.serializedData()
        let reopened = try Presentation(data: saved)
        let compact = try reopened.renderSVGReportingProblems(slideAt: 0)
        #expect(compact.svg == explicit.svg)
        #expect(compact.problems == explicit.problems)
        #expect(try reopened.serializedData() == saved)
        hide[attribute: "val"] = "false"
        #expect(try text(deck.renderSVG(slideAt: 0)).map(\.textContent) == ["17", "31"])
        show[attribute: "val"] = "0"
        #expect(try text(deck.renderSVG(slideAt: 0)).isEmpty)
    }

    @Test func doughnutPercentageAndCompactHoleUseTheNativeBounds() throws {
        let (deck, root) = try make(.doughnut)
        let hole = try #require(descendants(root, "c:holeSize").first)
        func preview(_ value: String?) throws -> String {
            hole[attribute: "val"] = value
            return try deck.renderSVG(slideAt: 0)
        }
        let narrow = try preview("1%")
        let wide = try preview("90%")
        #expect(narrow != wide)
        #expect(try preview("1") == narrow)
        #expect(try preview("90") == wide)
        #expect(try preview(nil) == preview("10"))
        let fallback = try preview("58")
        for token in ["0%", "91%", "60%%", "50.0%", "1e1%", "+60%", "9999999999999999999999%"] {
            #expect(try preview(token) == fallback)
        }
    }

    @Test(arguments: [1.0, 1e-20])
    func bubbleWidthUsesLinearRatiosWithoutChangingCoordinatesOrWorkbook(unit: Double) throws {
        func make(_ mode: BubbleChartData.SizeMode) throws -> Data {
            let deck = try Presentation()
            var data = BubbleChartData(name: "Share", points: [
                .init(x: 1, y: 2, size: 10 * unit), .init(x: 3, y: 4, size: 40 * unit)
            ])
            data.sizeMode = mode
            try deck.slides[0].shapes.addBubbleChart(data, frame: .init(x: .zero, y: .zero, width: .inches(8), height: .inches(4)))
            return try deck.serializedData()
        }
        let area = try Presentation(data: make(.area))
        let saved = try make(.width)
        let width = try Presentation(data: saved)
        let defaultChart = try #require(area.charts.first)
        let chart = try #require(width.charts.first)
        #expect(defaultChart.bubbleSizeMode == .area)
        #expect(defaultChart.plots.first?.firstChild(named: "c:sizeRepresents") == nil)
        #expect(chart.bubbleSizeMode == .width)
        #expect(chart.workbookPart?.blob == defaultChart.workbookPart?.blob)
        #expect(chart.xySeries.first?.points == defaultChart.xySeries.first?.points)
        let a = try descendants(XML.parse(Data(area.renderSVG(slideAt: 0).utf8)), "circle")
        let w = try descendants(XML.parse(Data(width.renderSVG(slideAt: 0).utf8)), "circle")
        try #require(a.count == 2 && w.count == 2)
        for attribute in ["cx", "cy", "fill"] {
            #expect(a.map { $0[attribute: attribute] } == w.map { $0[attribute: attribute] })
        }
        let large = try #require(Int(a[1][attribute: "r"] ?? ""))
        #expect(a[1][attribute: "r"] == w[1][attribute: "r"])
        let areaRadius = try #require(Int(a[0][attribute: "r"] ?? ""))
        let widthRadius = try #require(Int(w[0][attribute: "r"] ?? ""))
        #expect(abs(2 * areaRadius - large) <= 1)
        #expect(abs(4 * widthRadius - large) <= 2)
        #expect(try width.serializedData() == saved)
        let setting = try #require(chart.plots.first?.firstChild(named: "c:sizeRepresents"))
        setting[attribute: "val"] = nil
        #expect(chart.bubbleSizeMode == .area)
        #expect(try width.renderSVG(slideAt: 0) == area.renderSVG(slideAt: 0))
    }

    @Test func compactBubbleVisibilityKeepsNegativeSizes() throws {
        let deck = try Presentation()
        try deck.slides[0].shapes.addBubbleChart(.init(name: "Net", points: [
            .init(x: 1, y: 3, size: -9), .init(x: 2, y: 5, size: 4)
        ]), frame: Rect(x: .zero, y: .zero, width: .inches(8), height: .inches(4)))
        let chart = try #require(deck.charts.first)
        let show = try #require(chart.plots.first?.firstChild(named: "c:showNegBubbles"))
        func bubbles() throws -> [XML.Element] {
            descendants(try XML.parse(Data(deck.renderSVG(slideAt: 0).utf8)), "circle")
        }
        #expect(try bubbles().count == 1)
        show[attribute: "val"] = nil
        #expect(try bubbles().count == 2)
        let compact = try deck.renderSVG(slideAt: 0)
        show[attribute: "val"] = "1"
        #expect(try deck.renderSVG(slideAt: 0) == compact)
        let scale = try #require(chart.plots.first?.firstChild(named: "c:bubbleScale"))
        scale[attribute: "val"] = "150%"
        let enlarged = try deck.renderSVG(slideAt: 0)
        #expect(enlarged != compact)
        scale[attribute: "val"] = "150"
        #expect(try deck.renderSVG(slideAt: 0) == enlarged)
    }

    @Test func seriesAndPointLabelOverridesCanSuppressAndRestyleValues() throws {
        let (deck, root) = try make(values: [17, 31, 42], options: ChartOptions(dataLabels: DataLabelOptions(showValue: true)))
        let series = try #require(descendants(root, "c:ser").first)
        series.appendElement(try XML.parse(Data("""
        <c:dLbls><c:dLbl><c:idx val="1"/><c:delete val="1"/></c:dLbl>
        <c:dLbl><c:idx val="2"/><c:numFmt formatCode='0"K"' sourceLinked="0"/></c:dLbl>
        <c:numFmt formatCode='0"%"' sourceLinked="0"/></c:dLbls>
        """.utf8)))
        let texts = try text(deck.renderSVG(slideAt: 0)).map(\.textContent)
        #expect(texts.contains("17%"))
        #expect(!texts.contains("31%"))
        #expect(texts.contains("42K"))
    }

    @Test func lineMarkersSurviveAndPointNoneOverrideIsRespected() throws {
        let (deck, root) = try make(.line, values: [329, 502, 488, 429])
        let series = try #require(descendants(root, "c:ser").first)
        series.removeChildren(named: "c:marker")
        series.appendElement(try XML.parse(Data("<c:marker><c:symbol val=\"circle\"/><c:size val=\"8\"/></c:marker>".utf8)))
        series.appendElement(try XML.parse(Data("<c:dPt><c:idx val=\"1\"/><c:marker><c:symbol val=\"none\"/></c:marker></c:dPt>".utf8)))
        series.appendElement(try XML.parse(Data("<c:dPt><c:idx val=\"2\"/><c:marker><c:spPr><a:solidFill><a:srgbClr val=\"FFAA00\"/></a:solidFill></c:spPr></c:marker></c:dPt>".utf8)))
        let svg = try XML.parse(Data(deck.renderSVG(slideAt: 0).utf8))
        #expect(descendants(svg, "circle").count == 3)
        #expect(descendants(svg, "circle").allSatisfy { $0[attribute: "r"] == "50800" })
        #expect(descendants(svg, "circle").filter { $0[attribute: "fill"] == "#FFAA00" }.count == 1)
        #expect(descendants(svg, "polyline").first?[attribute: "points"]?.split(separator: " ").count == 4)
    }

    @Test func limitsOnlyReportOmissionWhenTheyActuallyDiscardPoints() throws {
        let (small, _) = try make()
        #expect(try !small.renderSVGReportingProblems(slideAt: 0).problems.fidelityIssues.contains { $0.impact == .omission })
        let (large, _) = try make(values: Array(repeating: 3, count: 513))
        #expect(try large.renderSVGReportingProblems(slideAt: 0).problems.fidelityIssues.contains {
            $0.impact == .omission && $0.message.contains("512")
        })
    }

    @Test func chartLabelBudgetSkipsGapsAndDeletedLabelsWithoutDroppingLaterSeries() throws {
        let deck = try Presentation()
        let values = (0..<256).map { Double($0 + 1) }
        let series = [ChartData.Series(name: "A", values: values), .init(name: "B", values: values),
                      .init(name: "C", values: [nil, 9] + Array(repeating: nil, count: 254)),
                      .init(name: "D", values: values)]
        try deck.slides[0].shapes.addChart(.line,
            data: .init(categories: values.indices.map { String($0) }, series: series),
            frame: .init(x: .zero, y: .zero, width: .inches(8), height: .inches(4)),
            options: .init(dataLabels: .init(showValue: true)))
        let chart = try #require(deck.charts.first)
        let nodes = chart.seriesElements
        try #require(nodes.count == 4)
        let hidden = try XML.parse(Data("<c:dLbls><c:dLbl><c:idx val=\"1\"/><c:delete/></c:dLbl></c:dLbls>".utf8))
        nodes[2].insertChild(hidden, beforeAnyOf: ["c:cat"])
        nodes[3].insertChild(try XML.parse(Data("<c:dLbls><c:delete/></c:dLbls>".utf8)), beforeAnyOf: ["c:cat"])
        let exact = try deck.renderSVGReportingProblems(slideAt: 0)
        #expect(!exact.problems.fidelityIssues.contains { $0.message.contains("512-label") })
        nodes[2].removeChild(hidden)
        let overflow = try deck.renderSVGReportingProblems(slideAt: 0)
        #expect(overflow.problems.fidelityIssues.filter { $0.message.contains("512-label") }.count == 1)
        #expect(overflow.svg == exact.svg)
        #expect(try descendants(XML.parse(Data(overflow.svg.utf8)), "polyline").count == 3)
    }

    @Test func omittedSparseOutlierDoesNotFlattenVisibleBarsOrTruncateReads() throws {
        let (deck, _) = try make()
        let chart = try #require(deck.charts.first)
        let wrapper = try #require(chart.seriesElements.first?.firstChild(named: "c:val"))
        let cache = try XML.parse(Data("""
        <c:numLit>
          <c:pt idx="511"><c:v>4</c:v></c:pt>
          <c:pt idx="0"><c:v>2</c:v></c:pt>
        </c:numLit>
        """.utf8))
        wrapper.children = [.element(cache)]
        let visible = try deck.renderSVGReportingProblems(slideAt: 0)
        #expect(!visible.problems.fidelityIssues.contains { $0.message.contains("first 512") })
        let bars = descendants(try XML.parse(Data(visible.svg.utf8)), "rect").filter { $0[attribute: "fill"] != "#FFFFFF" }
        #expect(bars.count == 2)

        cache.children.insert(.element(try XML.parse(Data("<c:pt idx=\"512\"><c:v>1000000</c:v></c:pt>".utf8))), at: 0)
        chart.part.markDirty()
        let bytes = try deck.serializedData()
        let reopened = try Presentation(data: bytes)
        let preview = try reopened.renderSVGReportingProblems(slideAt: 0)
        #expect(preview.svg == visible.svg)
        #expect(preview.problems.fidelityIssues.contains { $0.impact == .omission && $0.message.contains("first 512") })
        let values = try #require(reopened.charts.first?.series.first?.values)
        #expect(values.count == 513)
        #expect(values.prefix(2).elementsEqual([2, nil]))
        #expect(values.suffix(2).elementsEqual([4, 1_000_000]))
        #expect(try reopened.serializedData() == bytes)
    }

    @Test func truncatedPreviewKeepsOneSidedAxisBoundsOutsideVisibleData() throws {
        for sign in [1.0, -1.0] {
            let axis = sign > 0 ? AxisOptions(min: 5, majorUnit: 1) : AxisOptions(max: -5, majorUnit: 1)
            let (deck, root) = try make(values: [2 * sign, 4 * sign], options: .init(valueAxis: axis))
            let wrapper = try #require(descendants(root, "c:val").first)
            let cache = try #require(Chart.numberCache(in: wrapper))
            cache.firstChild(named: "c:ptCount")?[attribute: "val"] = "513"
            cache.appendElement(try XML.parse(Data("<c:pt idx=\"512\"><c:v>\(100 * sign)</c:v></c:pt>".utf8)))
            let svg = try XML.parse(Data(deck.renderSVG(slideAt: 0).utf8))
            let ticks = descendants(svg, "g").filter { $0[attribute: "data-rostrum-chart-role"] == "value-axis" }
            #expect(ticks.contains { $0.textContent == (sign > 0 ? "5" : "-5") })
            let bars = descendants(svg, "rect").filter { $0[attribute: "fill"] != "#FFFFFF" }
            #expect(bars.count == 2)
            #expect(bars.allSatisfy { $0[attribute: "height"] == "0" })
        }
    }

    @Test func clippedPlotCannotExpandAnotherPlotsSharedAxis() throws {
        for sign in [1.0, -1.0] {
            let deck = try Presentation()
            let axis = sign > 0 ? AxisOptions(min: 5) : AxisOptions(max: -5)
            let groups: [ComboChartData.Group] = [
                .init(kind: .line, series: [.init(name: "Clipped", values: [2 * sign, 4 * sign])]),
                .init(kind: .barClustered, series: [.init(name: "Visible", values: [5.0001 * sign, 5.0002 * sign])],
                      colors: [Color("225588")]),
                .init(kind: .line, series: [.init(name: "Other axis", values: [100, 200])], axis: .secondary)
            ]
            try deck.slides[0].shapes.addComboChart(.init(categories: ["A", "B"], groups: groups),
                frame: Rect(x: .zero, y: .zero, width: .inches(8), height: .inches(4)),
                options: .init(valueAxis: axis))
            let chart = try #require(deck.charts.first)
            chart.root?.firstChild(named: "c:chart")?.removeChildren(named: "c:legend")
            chart.part.markDirty()
            let reopened = try Presentation(data: deck.serializedData())
            let svg = try XML.parse(Data(reopened.renderSVG(slideAt: 0).utf8))
            let heights = descendants(svg, "rect").filter { $0[attribute: "fill"] == "#225588" }
                .compactMap { $0[attribute: "height"].flatMap(Int.init) }
            try #require(heights.count == 2)
            #expect(heights[1] > EMU.inches(2).rawValue)
            #expect(abs(heights[0] * 2 - heights[1]) <= 1)
        }
    }

    @Test func boundedProjectionRespectsCacheIndicesAndWorkbookFallback() throws {
        let (deck, _) = try make(values: [17, 31])
        let chart = try #require(deck.charts.first)
        let series = try #require(chart.seriesElements.first)
        let wrapper = try #require(series.firstChild(named: "c:val"))
        let reference = try #require(wrapper.firstChild(named: "c:numRef"))
        let cache = try #require(Chart.numberCache(in: wrapper))
        let count = try #require(cache.firstChild(named: "c:ptCount"))
        count[attribute: "val"] = "1000000"
        cache.appendElement(try XML.parse(Data("<c:pt idx=\"0\"><c:v>42</c:v></c:pt>".utf8)))
        #expect(chart.readSeries(in: series, limit: 3).values == [42, 31, nil])
        count[attribute: "val"] = "1000001"
        #expect(chart.readSeries(in: series, limit: 3).values.isEmpty)

        reference.removeChildren(named: "c:numCache")
        let formula = try #require(reference.firstChild(named: "c:f"))
        formula.children = [.text("Sheet1!$B$2:$B$1001")]
        #expect(chart.readSeries(in: series, limit: 3).values == [17, 31, nil])
        #expect(chart.series.first?.values.count == 1000)
        #expect(try deck.renderSVGReportingProblems(slideAt: 0).problems.fidelityIssues.contains {
            $0.impact == .omission && $0.message.contains("first 512")
        })
    }

    @Test func seriesLimitCountsOnlyNonemptySeries() throws {
        let deck = try Presentation()
        let data = ChartData(categories: ["A"], series: (0..<34).map {
            ChartData.Series(name: "S\($0)", values: [Double($0 + 1)])
        })
        try deck.slides[0].shapes.addChart(.barClustered, data: data,
            frame: Rect(x: .zero, y: .zero, width: .inches(8), height: .inches(4)))
        let chart = try #require(deck.charts.first)
        let sources = chart.seriesElements
        sources.first?.removeChildren(named: "c:val")
        let limited = try deck.renderSVGReportingProblems(slideAt: 0)
        #expect(limited.problems.fidelityIssues.contains { $0.impact == .omission && $0.message.contains("first 32") })
        let bars = descendants(try XML.parse(Data(limited.svg.utf8)), "rect").filter { $0[attribute: "fill"] != "#FFFFFF" }
        #expect(bars.count == 32)
        sources.last?.removeChildren(named: "c:val")
        let exact = try deck.renderSVGReportingProblems(slideAt: 0)
        #expect(exact.svg == limited.svg)
        #expect(!exact.problems.fidelityIssues.contains { $0.message.contains("first 32") })
    }

    @Test func skippedXYSourceDoesNotDonateItsStyleToTheNextBubble() throws {
        let deck = try Presentation()
        let data = BubbleChartData(series: [
            .init(name: "Skipped", points: [.init(x: 1, y: 10, size: 5)]),
            .init(name: "Shown", points: [.init(x: 2, y: 15, size: 10)])
        ])
        try deck.slides[0].shapes.addBubbleChart(data,
            frame: Rect(x: .zero, y: .zero, width: .inches(8), height: .inches(4)),
            colors: [Color("CC0033"), Color("119955")])
        let chart = try #require(deck.charts.first)
        chart.seriesElements.first?.removeChildren(named: "c:yVal")
        chart.part.markDirty()
        let reopened = try Presentation(data: deck.serializedData())
        let svg = try XML.parse(Data(reopened.renderSVG(slideAt: 0).utf8))
        #expect(descendants(svg, "circle").compactMap { $0[attribute: "fill"] } == ["#119955"])
    }

    @Test func scatterTrendlineSpansTheObservedRangeEvenWithEqualFirstAndLastX() throws {
        let deck = try Presentation()
        try deck.slides[0].shapes.addScatterChart(.init(name: "Rate", points: [
            (x: 2, y: 4), (x: 4, y: 8), (x: 1, y: 2), (x: 2, y: 4)
        ]), frame: Rect(x: .zero, y: .zero, width: .inches(8), height: .inches(4)))
        let chart = try #require(deck.charts.first)
        let trend = try XML.parse(Data("<c:trendline><c:trendlineType/></c:trendline>".utf8))
        chart.seriesElements[0].insertChild(trend, beforeAnyOf: ["c:xVal"])
        chart.part.markDirty()
        let saved = try deck.serializedData()
        let reopened = try Presentation(data: saved)
        let svg = try XML.parse(Data(reopened.renderSVG(slideAt: 0).utf8))
        let line = try #require(descendants(svg, "line").first { $0[attribute: "data-rostrum-chart-role"] == "trendline" })
        let dots = descendants(svg, "circle")
        try #require(dots.count == 4)
        #expect(line[attribute: "x1"] == dots[2][attribute: "cx"])
        #expect(line[attribute: "y1"] == dots[2][attribute: "cy"])
        #expect(line[attribute: "x2"] == dots[1][attribute: "cx"])
        #expect(line[attribute: "y2"] == dots[1][attribute: "cy"])
        #expect(try reopened.serializedData() == saved)
    }

    @Test(arguments: [[20.0], [20.0, 20.0, 20.0]])
    func absentOrClippedLinearSegmentDoesNotAddAFinding(values: [Double]) throws {
        let (deck, root) = try make(values: values, options: .init(valueAxis: .init(min: 0, max: 10)))
        let baseline = try deck.renderSVGReportingProblems(slideAt: 0)
        let series = try #require(descendants(root, "c:ser").first)
        let trend = try XML.parse(Data("<c:trendline><c:trendlineType val=\"linear\"/></c:trendline>".utf8))
        series.insertChild(trend, beforeAnyOf: ["c:cat"])
        let preview = try deck.renderSVGReportingProblems(slideAt: 0)
        #expect(preview.svg == baseline.svg)
        #expect(preview.problems == baseline.problems)
    }

    @Test func horizontalFitUsesCategoriesAndRejectsSubstitutedModels() throws {
        let (deck, root) = try make(values: [20, 20, 20], options: .init(valueAxis: .init(min: 0, max: 40)))
        let plot = try #require(descendants(root, "c:barChart").first)
        plot.firstChild(named: "c:barDir")?[attribute: "val"] = "bar"
        let series = try #require(plot.firstChild(named: "c:ser"))
        let trend = try XML.parse(Data("<c:trendline><c:trendlineType val=\"linear\"/></c:trendline>".utf8))
        series.insertChild(trend, beforeAnyOf: ["c:cat"])
        let svg = try XML.parse(Data(deck.renderSVG(slideAt: 0).utf8))
        let line = try #require(descendants(svg, "line").first { $0[attribute: "data-rostrum-chart-role"] == "trendline" })
        #expect(line[attribute: "x1"] == line[attribute: "x2"])
        #expect(line[attribute: "y1"] != line[attribute: "y2"])
        plot.firstChild(named: "c:barDir")?[attribute: "val"] = "col"
        for type in ["movingAvg", "exp", "poly", "log", "power", "linear"] {
            trend.firstChild(named: "c:trendlineType")?[attribute: "val"] = type
            if type == "linear" { trend.appendElement(XML.Element("c:intercept", attributes: [("val", "0")])) }
            let result = try deck.renderSVGReportingProblems(slideAt: 0)
            #expect(!result.svg.contains("data-rostrum-chart-role=\"trendline\""))
            #expect(result.problems.fidelityIssues.contains { $0.impact == .omission && $0.message.contains("trendline") })
        }
        #expect(throws: StrictRenderingError.self) { _ = try deck.renderSVG(slideAt: 0, strictRendering: true) }
    }

    @Test(arguments: [false, true])
    func oneSidedErrorBarsMeetAtTheObservationAndCapOnlyTheOuterEnd(horizontal: Bool) throws {
        let (deck, root) = try make(values: [20, -10], options: .init(valueAxis: .init(min: -40, max: 40)))
        let plot = try #require(descendants(root, "c:barChart").first)
        plot.firstChild(named: "c:barDir")?[attribute: "val"] = horizontal ? "bar" : "col"
        let series = try #require(plot.firstChild(named: "c:ser"))
        let bars = try XML.parse(Data("""
        <c:errBars><c:errDir val="\(horizontal ? "x" : "y")"/><c:errBarType val="both"/>
        <c:errValType val="\(horizontal ? "percentage" : "fixedVal")"/><c:val val="\(horizontal ? 20 : 4)"/>
        <c:spPr><a:ln><a:solidFill><a:srgbClr val="123456"/></a:solidFill></a:ln></c:spPr></c:errBars>
        """.utf8))
        series.insertChild(bars, beforeAnyOf: ["c:cat"])
        func lines(_ side: String) throws -> [XML.Element] {
            bars.firstChild(named: "c:errBarType")?[attribute: "val"] = side
            let svg = try XML.parse(Data(deck.renderSVG(slideAt: 0).utf8))
            return descendants(svg, "line").filter { $0[attribute: "stroke"] == "#123456" }
        }
        let both = try lines("both"), plus = try lines("plus"), minus = try lines("minus")
        try #require(both.count == 6 && plus.count == 4 && minus.count == 4)
        let low = horizontal ? "x1" : "y2", high = horizontal ? "x2" : "y1"
        var lengths: [Int] = []
        for i in 0...1 {
            let full = both[3 * i], up = plus[2 * i], down = minus[2 * i]
            let lo = try #require(Int(full[attribute: low] ?? ""))
            let hi = try #require(Int(full[attribute: high] ?? ""))
            let middle = try #require(Int(up[attribute: low] ?? ""))
            #expect(abs(hi + lo - 2 * middle) <= 2)
            #expect(down[attribute: high] == up[attribute: low])
            #expect(up[attribute: high] == full[attribute: high])
            #expect(down[attribute: low] == full[attribute: low])
            #expect(plus[2 * i + 1][attribute: low] == up[attribute: high])
            #expect(minus[2 * i + 1][attribute: high] == down[attribute: low])
            lengths.append(abs(hi - lo))
        }
        #expect(abs(lengths[0] - (horizontal ? 2 : 1) * lengths[1]) <= 2)
        let axis = try #require(descendants(root, "c:valAx").first)
        axis.firstChild(named: "c:scaling")?.firstChild(named: "c:orientation")?[attribute: "val"] = "maxMin"
        let reversed = try lines("plus")
        try #require(reversed.count == 4)
        let observed = try #require(Int(reversed[0][attribute: low] ?? ""))
        let outer = try #require(Int(reversed[0][attribute: high] ?? ""))
        #expect(horizontal ? outer < observed : outer > observed)
        #expect(reversed[1][attribute: low] == reversed[0][attribute: high])
        bars.insertChild(XML.Element("c:noEndCap"), beforeAnyOf: ["c:val"])
        #expect(try lines("plus").count == 2)
        let chart = try #require(deck.charts.first)
        chart.part.markDirty()
        let saved = try deck.serializedData()
        let reopened = try Presentation(data: saved)
        #expect(try reopened.renderSVG(slideAt: 0) == deck.renderSVG(slideAt: 0))
        #expect(try reopened.serializedData() == saved)
    }

    @Test(arguments: [false, true])
    func xyErrorBarsUseMatchingRawValuesAndIndependentScales(bubble: Bool) throws {
        let deck = try Presentation()
        let shapes = try deck.slides[0].shapes
        let frame = Rect(x: .zero, y: .zero, width: .inches(8), height: .inches(4))
        let options = ChartOptions(valueAxis: .init(min: 0, max: 100))
        if bubble {
            try shapes.addBubbleChart(.init(points: [
                .init(x: -3, y: 20, size: 5), .init(x: 2, y: 80, size: -1), .init(x: 6, y: 60, size: 10)
            ]), frame: frame, options: options)
        } else {
            try shapes.addScatterChart(.init(points: [(-3, 20), (2, 80), (6, 60)]), frame: frame, options: options)
        }
        let chart = try #require(deck.charts.first)
        let series = try #require(chart.seriesElements.first)
        if !bubble {
            let cache = try #require(series.firstChild(named: "c:yVal")?.firstChild(named: "c:numRef")?.firstChild(named: "c:numCache"))
            let gap = try #require(cache.children(named: "c:pt").first { $0[attribute: "idx"] == "1" })
            cache.removeChild(gap)
        }
        let xAxis = try #require(descendants(chart.part.dom(), "c:valAx").first { $0.firstChild(named: "c:axPos")?[attribute: "val"] == "b" })
        let scaling = try #require(xAxis.firstChild(named: "c:scaling"))
        scaling.firstChild(named: "c:orientation")?[attribute: "val"] = "maxMin"
        scaling.appendElement(XML.Element("c:max", attributes: [("val", "10")]))
        scaling.appendElement(XML.Element("c:min", attributes: [("val", "-10")]))
        let overlays = try XML.parse(Data("""
        <overlays><c:trendline><c:trendlineType val="linear"/></c:trendline>
        <c:errBars><c:errDir val="x"/><c:errBarType val="plus"/><c:errValType val="percentage"/><c:noEndCap/><c:val val="20"/></c:errBars>
        <c:errBars><c:errDir val="y"/><c:errBarType val="minus"/><c:errValType val="fixedVal"/><c:val val="5"/></c:errBars>
        </overlays>
        """.utf8))
        for node in overlays.childElements { series.insertChild(node, beforeAnyOf: ["c:xVal"]) }
        chart.part.markDirty()
        let saved = try deck.serializedData()
        let reopened = try Presentation(data: saved)
        let result = try reopened.renderSVGReportingProblems(slideAt: 0)
        #expect(!result.problems.fidelityIssues.contains { $0.message.contains("error bar") })
        let svg = try XML.parse(Data(result.svg.utf8))
        let area = try #require(svg.firstChild(named: "svg"))
        let marks = descendants(svg, "circle")
        let lines = area.children(named: "line")
        let errors = lines.filter { $0[attribute: "data-rostrum-chart-role"] == "error-bar" }
        try #require(marks.count == 2 && errors.count == 4)
        #expect(lines.filter { $0[attribute: "data-rostrum-chart-role"] == "trendline" }.count == 1)
        func number(_ element: XML.Element, _ key: String) throws -> Double {
            try #require(element[attribute: key].flatMap(Double.init))
        }
        let width = try number(area, "width"), height = try number(area, "height")
        for (i, magnitude) in [3.0, 6.0].enumerated() {
            let x = try number(marks[i], "cx"), y = try number(marks[i], "cy")
            let horizontal = errors[i], vertical = errors[i + 2]
            #expect(try number(horizontal, "y1") == y && number(horizontal, "y2") == y)
            #expect(try number(horizontal, "x1") == x)
            #expect(try abs(x - number(horizontal, "x2") - width * magnitude * 0.2 / 20) <= 1)
            #expect(try number(vertical, "x1") == x && number(vertical, "x2") == x)
            #expect(try number(vertical, "y1") == y)
            #expect(try abs(number(vertical, "y2") - y - height * 0.05) <= 1)
        }
        #expect(try reopened.serializedData() == saved)
        let duplicate = try #require(series.firstChild(named: "c:errBars")?.deepCopy())
        series.insertChild(duplicate, beforeAnyOf: ["c:xVal"])
        let repeated = try deck.renderSVGReportingProblems(slideAt: 0)
        #expect(repeated.svg == result.svg)
        #expect(repeated.problems.fidelityIssues.contains { $0.impact == .omission && $0.message.contains("duplicate") })
    }

    @Test func unsupportedErrorMagnitudesAreNotInventedOrAppliedToTrendlines() throws {
        let (deck, root) = try make(.line)
        let series = try #require(descendants(root, "c:ser").first)
        let trend = try XML.parse(Data("<c:trendline><c:trendlineType val=\"linear\"/></c:trendline>".utf8))
        series.insertChild(trend, beforeAnyOf: ["c:cat"])
        let bars = try XML.parse(Data("<c:errBars><c:errBarType val=\"both\"/><c:errValType/></c:errBars>".utf8))
        series.insertChild(bars, beforeAnyOf: ["c:cat"])
        for mode in ["stdErr", "stdDev", "cust", "fixedVal", "percentage"] {
            bars.removeChildren(named: "c:val")
            if mode == "stdDev" { bars.appendElement(XML.Element("c:val", attributes: [("val", "2")])) }
            bars.firstChild(named: "c:errValType")?[attribute: "val"] = mode
            let result = try deck.renderSVGReportingProblems(slideAt: 0)
            #expect(!result.svg.contains("data-rostrum-chart-role=\"error-bar\""))
            #expect(result.svg.contains("data-rostrum-chart-role=\"trendline\""))
            #expect(result.problems.fidelityIssues.contains {
                $0.code == .chartApproximation && $0.impact == .omission && $0.message.contains("error bars")
            })
        }
        #expect(throws: StrictRenderingError.self) { _ = try deck.renderSVG(slideAt: 0, strictRendering: true) }
    }

    @Test func outsideLabelsFollowPositiveAndNegativeBarEndsInBothOrientations() throws {
        for horizontal in [false, true] {
            let (deck, root) = try make(values: [17, -31], options: ChartOptions(
                dataLabels: DataLabelOptions(showValue: true, numberFormat: "0\" units\"", position: "outEnd")))
            let plot = try #require(descendants(root, "c:barChart").first)
            plot.firstChild(named: "c:barDir")?[attribute: "val"] = horizontal ? "bar" : "col"
            let svg = try XML.parse(Data(deck.renderSVG(slideAt: 0).utf8))
            let bars = descendants(svg, "rect").filter { $0[attribute: "fill"] != "#FFFFFF" }
            #expect(bars.count == 2)
            let labels = descendants(svg, "text").filter { $0.textContent.hasSuffix(" units") }
            #expect(labels.count == 2)
            for (index, value) in ["17 units", "-31 units"].enumerated() {
                let label = try #require(labels.first { $0.textContent == value })
                let origin = try #require(label[attribute: "transform"]?.split(separator: "(").dropFirst().first?.split(separator: ")").first)
                let xy = origin.split(separator: ",").compactMap { Double($0) }
                let bar = bars[index]
                let edge = try #require(Double(bar[attribute: horizontal ? "x" : "y"] ?? ""))
                let length = try #require(Double(bar[attribute: horizontal ? "width" : "height"] ?? ""))
                if horizontal {
                    #expect(index == 0 ? xy[0] > edge + length : xy[0] < edge)
                    #expect(label[attribute: "text-anchor"] == (index == 0 ? "start" : "end"))
                } else {
                    #expect(index == 0 ? xy[1] < edge : xy[1] > edge + length)
                }
            }
        }
    }
}
