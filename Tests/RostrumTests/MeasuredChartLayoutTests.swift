import Foundation
import Testing
@testable import Rostrum

@Suite struct MeasuredChartLayoutTests {
    private let frame = Rect(x: .points(30), y: .points(25), width: .points(640), height: .points(350))
    private func descendants(_ node: XML.Element, _ name: String) -> [XML.Element] {
        (node.name == name ? [node] : []) + node.childElements.flatMap { descendants($0, name) }
    }
    private func make(_ kind: ChartKind = .barClustered, categories: [String] = ["A", "B"],
                      series: [ChartData.Series] = [.init(name: "Series", values: [25, 75])],
                      options: ChartOptions = .init()) throws -> Presentation {
        let deck = try Presentation()
        try deck.fonts.register(TestFont.standard(familyName: "Measured"))
        var options = options
        options.text = .init(font: "Measured", color: Color("112233"), sizePt: 12)
        try deck.slides[0].shapes.addChart(kind, data: ChartData(categories: categories, series: series), frame: frame, options: options)
        return deck
    }
    private func groups(_ deck: Presentation, role: String) throws -> [XML.Element] {
        descendants(try XML.parse(Data(deck.renderSVG(slideAt: 0).utf8)), "g").filter { $0[attribute: "data-rostrum-chart-role"] == role }
    }
    private func bounds(_ group: XML.Element) throws -> ChartTextRect {
        let values = try #require(group[attribute: "data-rostrum-chart-bounds"]).split(separator: " ").compactMap { Double($0) }
        #expect(values.count == 4)
        return ChartTextRect(x: values[0], y: values[1], width: values[2], height: values[3])
    }
    private func assertContained(_ deck: Presentation) throws {
        let svg = try XML.parse(Data(deck.renderSVG(slideAt: 0).utf8))
        let rect = ChartTextRect(x: 30 * 12700, y: 25 * 12700, width: 640 * 12700, height: 350 * 12700)
        for group in descendants(svg, "g") where group[attribute: "data-rostrum-chart-bounds"] != nil {
            #expect(rect.contains(try bounds(group)), "\(group.textContent)")
        }
    }

    @Test func registeredGlyphWidthsAndWholeWordsDetermineWrapping() throws {
        let fonts = FontLibrary()
        try fonts.register(TestFont.standard(familyName: "Measured"))
        let measurer = ChartTextMeasurer(fonts: fonts) { _, _, _ in }
        let style = ChartTextMeasurer.Style(face: FontFaceKey(family: "Measured"), size: 10 * 12700)
        let narrow = try #require(measurer.block("iiii iiii", style: style, width: 20 * 12700))
        let wide = try #require(measurer.block("WW WW", style: style, width: 20 * 12700))
        #expect(narrow.lines.map(\.text) == ["iiii iiii"])
        #expect(abs(narrow.width / 12700 - 18.5) < 0.001)
        #expect(wide.lines.map(\.text) == ["WW", "WW"])
        #expect(wide.lines.allSatisfy { abs($0.width / 12700 - 18) < 0.001 })
        #expect(wide.height > narrow.height)
    }

    @Test func compoundCategoriesBreakAtDashesAndKeepNonbreakingSpaces() throws {
        let fonts = FontLibrary()
        try fonts.register(TestFont.standard(familyName: "Measured"))
        let measure = ChartTextMeasurer(fonts: fonts) { _, _, _ in }
        let style = ChartTextMeasurer.Style(face: FontFaceKey(family: "Measured"), size: 10 * 12700)
        let compound = try #require(measure.block("Industry-academia", style: style, width: 65 * 12700))
        #expect(compound.lines.map(\.text) == ["Industry-", "academia"])
        let explicit = try #require(measure.block("First\r\nSecond", style: style, width: 65 * 12700))
        #expect(explicit.lines.map(\.text) == ["First", "Second"])
        #expect(measure.block("VeryLong\u{00A0}NonbreakingWord", style: style, width: 40 * 12700) == nil)
    }

    @Test func nativeAdvanceIsReusedWithinAnOperationButFreshOnTheNext() throws {
        let fonts = FontLibrary()
        try fonts.register(TestFont.standard(familyName: "Measured"))
        var calls = 0
        fonts.previewAdvance = { _, _, _, _, _ in calls += 1; return 25 }
        let style = ChartTextMeasurer.Style(face: FontFaceKey(family: "Measured"), size: 10 * 12700)
        let first = ChartTextMeasurer(fonts: fonts) { _, _, _ in }
        #expect(first.width("Value", style: style) == 25 * 12700)
        #expect(first.width("Value", style: style) == 25 * 12700)
        #expect(calls == 1)
        fonts.previewAdvance = { _, _, _, _, _ in calls += 1; return 35 }
        let second = ChartTextMeasurer(fonts: fonts) { _, _, _ in }
        #expect(second.width("Value", style: style) == 35 * 12700)
        #expect(calls == 2)
    }

    @Test func axesReserveMeasuredWidthsAndRereadFontChanges() throws {
        let deck = try make(categories: ["WWWWWWWWWWWWWW", "iiiiiiiiiiiiii"], options: .init(
            title: "A wide measured chart title", legend: .bottom,
            dataLabels: .init(showValue: true), valueAxis: .init(numberFormat: "0\" long units\"")))
        let part = try deck.package.part(at: PackURI("/ppt/charts/chart1.xml"))
        let root = try part.dom()
        let plot = try #require(descendants(root, "c:barChart").first)
        plot.firstChild(named: "c:barDir")?[attribute: "val"] = "bar"
        part.markDirty()
        let saved = try deck.serializedData()
        let before = try deck.renderSVG(slideAt: 0)
        let cats = try groups(deck, role: "category")
        #expect(cats.count == 2)
        let width = try bounds(cats[0]).width
        #expect(try width > bounds(cats[1]).width * 3)
        try assertContained(deck)
        // An operation must observe the replaced font file/alias, not stale widths.
        let altered = TestFont.assemble(tables: [
            ("head", TestFont.head(upem: 1000)),
            ("hhea", TestFont.hhea(ascender: 800, descender: -200, lineGap: 0, numberOfHMetrics: 96)),
            ("maxp", TestFont.maxp(numGlyphs: 96)),
            ("hmtx", TestFont.hmtx(advances: Array(repeating: 400, count: 96))),
            ("cmap", TestFont.cmapFormat4()), ("name", TestFont.nameTable(family: "Measured"))])
        try deck.fonts.register(Data(altered))
        #expect(try deck.renderSVG(slideAt: 0) != before)
        #expect(try deck.serializedData() == saved)
        #expect(try deck.renderSVG(slideAt: 0) == deck.renderSVG(slideAt: 0))
    }

    @Test func categoriesAndLegendsHaveNoArbitraryTwelveOrSixEntryCutoff() throws {
        let names = (1...16).map { "C\($0)" }
        let entries = (1...8).map { ChartData.Series(name: "Team \($0)", values: Array(repeating: Double($0), count: 16)) }
        for position in [LegendPosition.bottom, .right, .top, .left] {
            let deck = try make(categories: names, series: entries, options: .init(legend: position))
            #expect(try groups(deck, role: "category").count == 16)
            #expect(try groups(deck, role: "legend").count == 8)
            try assertContained(deck)
        }
    }

    private func legendEntry(_ slot: Int, deletion: String) throws -> XML.Element {
        try XML.parse(Data("<c:legendEntry><c:idx val=\"\(slot)\"/>\(deletion)</c:legendEntry>".utf8))
    }

    @Test func legendDeletionUsesOriginalSlotsBeforeEmptySeriesAreSkipped() throws {
        let deck = try make(.line, series: [
            .init(name: "Empty", values: [1, 2]), .init(name: "Juniper", values: [3, 4]),
            .init(name: "Cedar", values: [5, 6])
        ], options: .init(legend: .right))
        let chart = try #require(deck.charts.first)
        chart.seriesElements[1].firstChild(named: "c:idx")?[attribute: "val"] = "7"
        let legend = try #require(chart.root?.firstChild(named: "c:chart")?.firstChild(named: "c:legend"))
        legend.insertChild(try legendEntry(1, deletion: "<c:delete/>"), beforeAnyOf: ["c:layout"])
        legend.insertChild(try legendEntry(2, deletion: "<c:delete val=\"false\"/>"), beforeAnyOf: ["c:layout"])
        #expect(try groups(deck, role: "legend").map(\.textContent) == ["Empty", "Cedar"])
        chart.seriesElements[0].removeChildren(named: "c:val")
        chart.part.markDirty()
        let saved = try deck.serializedData()
        let reopened = try Presentation(data: saved)
        #expect(try groups(reopened, role: "legend").map(\.textContent) == ["Cedar"])
        let svg = try XML.parse(Data(reopened.renderSVG(slideAt: 0).utf8))
        #expect(descendants(svg, "polyline").count == 2)
        #expect(try reopened.serializedData() == saved)
    }

    @Test(arguments: [ChartKind.pie, .doughnut])
    func hiddenPointKeysKeepSliceColorsAndDoNotReserveSpace(_ kind: ChartKind) throws {
        let deck = try make(kind, categories: ["East", "North", "West"],
            series: [.init(name: "Sales", values: [2, 3, 5])], options: .init(legend: .bottom))
        let chart = try #require(deck.charts.first)
        let node = try #require(chart.root?.firstChild(named: "c:chart"))
        let legend = try #require(node.firstChild(named: "c:legend"))
        func swatches() throws -> [String] {
            let root = try XML.parse(Data(deck.renderSVG(slideAt: 0).utf8))
            return root.children(named: "rect").dropFirst().compactMap { $0[attribute: "fill"] }
        }
        let colors = try swatches()
        try #require(colors.count == 3)
        legend.insertChild(try legendEntry(1, deletion: "<c:delete val=\"1\"/>"), beforeAnyOf: ["c:layout"])
        legend.insertChild(try legendEntry(4294967295, deletion: "<c:delete/>"), beforeAnyOf: ["c:layout"])
        #expect(try groups(deck, role: "legend").map(\.textContent) == ["East", "West"])
        #expect(try swatches() == [colors[0], colors[2]])
        let svg = try XML.parse(Data(deck.renderSVG(slideAt: 0).utf8))
        let paint = kind == .doughnut ? "stroke" : "fill"
        #expect(descendants(svg, "path").compactMap { $0[attribute: paint] } == colors)
        for slot in [0, 2] {
            legend.insertChild(try legendEntry(slot, deletion: "<c:delete val=\"true\"/>"), beforeAnyOf: ["c:layout"])
        }
        let hidden = try deck.renderSVG(slideAt: 0)
        node.removeChild(legend)
        #expect(try deck.renderSVG(slideAt: 0) == hidden)
    }

    @Test(arguments: [false, true])
    func reversedCategoriesMoveBarsAndLabelsWithoutReorderingData(horizontal: Bool) throws {
        let deck = try make(categories: ["East", "North", "West"],
            series: [.init(name: "Growth", values: [12, 30, 19])],
            options: .init(dataLabels: .init(showValue: true), valueAxis: .init(min: 0, max: 40)))
        let chart = try #require(deck.charts.first)
        let axis = try #require(descendants(chart.part.dom(), "c:catAx").first)
        chart.plots.first?.firstChild(named: "c:barDir")?[attribute: "val"] = horizontal ? "bar" : "col"
        let normal = try groups(deck, role: "category").map { try bounds($0) }
        axis.firstChild(named: "c:scaling")?.firstChild(named: "c:orientation")?[attribute: "val"] = "maxMin"
        chart.part.markDirty()
        let bytes = try deck.serializedData()
        let reopened = try Presentation(data: bytes)
        try reopened.fonts.register(TestFont.standard(familyName: "Measured"))
        let labels = try groups(reopened, role: "category")
        let values = try groups(reopened, role: "data-label")
        let svg = try XML.parse(Data(reopened.renderSVG(slideAt: 0).utf8))
        let bars = descendants(svg, "rect").filter { $0[attribute: "fill"] != "#FFFFFF" }
        try #require(normal.count == 3 && bars.count == 3)
        try #require(labels.map(\.textContent) == ["East", "North", "West"])
        try #require(values.map(\.textContent) == ["12", "30", "19"])
        func center(_ rect: ChartTextRect) -> Double {
            horizontal ? rect.y + rect.height / 2 : rect.x + rect.width / 2
        }
        for i in 0..<3 {
            let origin = try #require(Double(bars[i][attribute: horizontal ? "y" : "x"] ?? ""))
            let size = try #require(Double(bars[i][attribute: horizontal ? "height" : "width"] ?? ""))
            let midpoint = origin + size / 2
            #expect(abs(center(normal[2 - i]) - midpoint) <= 2)
            #expect(try abs(center(bounds(labels[i])) - midpoint) <= 2)
            #expect(try abs(center(bounds(values[i])) - midpoint) <= 2)
        }
        #expect(reopened.charts.first?.categories == ["East", "North", "West"])
        #expect(try reopened.serializedData() == bytes)
    }

    @Test(arguments: [false, true])
    func reversedValuesMoveTicksAndOutsideLabelsWithSignedBarEnds(horizontal: Bool) throws {
        let deck = try make(series: [.init(name: "Change", values: [20, -10])],
            options: .init(dataLabels: .init(showValue: true, position: "outEnd"),
                           valueAxis: .init(min: -20, max: 30, majorUnit: 10)))
        let chart = try #require(deck.charts.first)
        chart.plots.first?.firstChild(named: "c:barDir")?[attribute: "val"] = horizontal ? "bar" : "col"
        let axis = try #require(descendants(chart.part.dom(), "c:valAx").first)
        axis.firstChild(named: "c:scaling")?.firstChild(named: "c:orientation")?[attribute: "val"] = "maxMin"
        chart.part.markDirty()
        let saved = try deck.serializedData()
        let reopened = try Presentation(data: saved)
        try reopened.fonts.register(TestFont.standard(familyName: "Measured"))
        let ticks = try groups(reopened, role: "value-axis")
        let labels = try groups(reopened, role: "data-label")
        let svg = try XML.parse(Data(reopened.renderSVG(slideAt: 0).utf8))
        let bars = descendants(svg, "rect").filter { $0[attribute: "fill"] != "#FFFFFF" }
        try #require(labels.map(\.textContent) == ["20", "-10"] && bars.count == 2)
        for i in 0..<2 {
            let start = try #require(Double(bars[i][attribute: horizontal ? "x" : "y"] ?? ""))
            let size = try #require(Double(bars[i][attribute: horizontal ? "width" : "height"] ?? ""))
            let tick = try bounds(#require(ticks.first { $0.textContent == labels[i].textContent }))
            let label = try bounds(labels[i])
            let before = horizontal == (i == 0)
            let center = horizontal ? tick.x + tick.width / 2 : tick.y + tick.height / 2
            #expect(abs(center - (before ? start : start + size)) <= 2)
            #expect(before ? (horizontal ? label.right : label.bottom) < start
                           : (horizontal ? label.x : label.y) > start + size)
        }
        #expect(try reopened.serializedData() == saved)
    }

    @Test(arguments: [ChartKind.line, .area])
    func reversedDateSlotsKeepTheGapAndSourcePointLabels(_ kind: ChartKind) throws {
        let deck = try make(kind, categories: ["A", "B", "C", "D"],
            series: [.init(name: "Input", values: [10, nil, 30, 20])],
            options: .init(dataLabels: .init(showValue: true), valueAxis: .init(min: 0, max: 40)))
        let chart = try #require(deck.charts.first)
        let axis = try #require(descendants(chart.part.dom(), "c:catAx").first)
        axis.name = "c:dateAx"
        axis.firstChild(named: "c:scaling")?.firstChild(named: "c:orientation")?[attribute: "val"] = "maxMin"
        let svg = try XML.parse(Data(deck.renderSVG(slideAt: 0).utf8))
        let run = try #require(descendants(svg, "polyline").first?[attribute: "points"])
        let xs = run.split(separator: " ").compactMap { $0.split(separator: ",").first.flatMap { Double($0) } }
        try #require(xs.count == 2)
        let categories = try groups(deck, role: "category")
        try #require(categories.map(\.textContent) == ["A", "B", "C", "D"])
        #expect(xs[0] > xs[1])
        for i in 0..<2 {
            let label = try bounds(categories[i + 2])
            #expect(abs(label.x + label.width / 2 - xs[i]) <= 2)
        }
        #expect(try groups(deck, role: "data-label").map(\.textContent) == ["10", "30", "20"])
    }

    @Test func lineLabelsKeepGapsAndPerPointOverridesAndStayOutsideTheClip() throws {
        let deck = try make(.line, categories: ["First", "Gap", "Third", "Last"],
            series: [.init(name: "S", values: [10, nil, 30, 20])], options: .init(
                dataLabels: .init(showValue: true, numberFormat: "0\" units\"", position: "t")))
        let chart = try deck.package.part(at: PackURI("/ppt/charts/chart1.xml"))
        let series = try #require(descendants(chart.dom(), "c:ser").first)
        series.appendElement(try XML.parse(Data("<c:dLbls><c:dLbl><c:idx val=\"3\"/><c:delete val=\"1\"/></c:dLbl></c:dLbls>".utf8)))
        chart.markDirty()
        let saved = try deck.serializedData()
        let reopened = try Presentation(data: saved)
        try reopened.fonts.register(TestFont.standard(familyName: "Measured"))
        let labels = try groups(reopened, role: "data-label")
        #expect(labels.map(\.textContent) == ["10 units", "30 units"])
        let svg = try XML.parse(Data(reopened.renderSVG(slideAt: 0).utf8))
        let clipped = descendants(svg, "svg").filter { $0[attribute: "overflow"] == "hidden" }
        #expect(!clipped.isEmpty)
        #expect(clipped.allSatisfy { descendants($0, "g").isEmpty })
        try assertContained(reopened)
        #expect(try reopened.serializedData() == saved)
    }

    @Test func savedLineAndAreaBreakAtGapsWithoutLosingIsolatedObservations() throws {
        let values: [Double?] = [nil, 1, 2, nil, nil, 5, nil, 3, 4, nil]
        for kind in [ChartKind.line, .area] {
            let deck = try make(kind, categories: values.indices.map { "C\($0)" },
                series: [.init(name: "Measured", values: values)], options: .init(dataLabels: .init(showValue: true)))
            let saved = try deck.serializedData()
            let reopened = try Presentation(data: saved)
            let svg = try XML.parse(Data(reopened.renderSVG(slideAt: 0).utf8))
            let runs = descendants(svg, "polyline").compactMap { $0[attribute: "points"]?.split(separator: " ").count }
            #expect(runs == [2, 2])
            let areas = descendants(svg, "polygon").compactMap { $0[attribute: "points"]?.split(separator: " ").count }
            #expect(areas == (kind == .area ? [4, 4] : []))
            #expect(try groups(reopened, role: "data-label").map(\.textContent) == ["1", "2", "5", "3", "4"])
            #expect(reopened.charts.first?.series.first?.values == values)
            #expect(try reopened.serializedData() == saved)
        }
    }

    @Test func lineSpanAndZeroAffectGeometryButNotDataOrMarkers() throws {
        let deck = try make(.line, categories: ["A", "B", "C", "D", "E"],
                            series: [.init(name: "S", values: [0, 3, nil, 4, 5])])
        let chart = try #require(deck.charts.first)
        let node = try #require(chart.root?.firstChild(named: "c:chart"))
        let mode = try #require(node.firstChild(named: "c:dispBlanksAs"))
        let series = try #require(chart.seriesElements.first)
        series.firstChild(named: "c:marker")?.firstChild(named: "c:symbol")?[attribute: "val"] = "circle"
        for policy in ["span", "zero"] {
            mode[attribute: "val"] = policy
            let svg = try XML.parse(Data(deck.renderSVG(slideAt: 0).utf8))
            let lines = descendants(svg, "polyline")
            try #require(lines.count == 1)
            let points = try #require(lines[0][attribute: "points"]).split(separator: " ")
            try #require(points.count == (policy == "span" ? 4 : 5))
            if policy == "zero" {
                #expect(points[2].split(separator: ",").last == points[0].split(separator: ",").last)
            }
            #expect(descendants(svg, "circle").count == 4)
            #expect(chart.series[0].values[2] == nil)
        }
        node.removeChildren(named: "c:dispBlanksAs")
        series.firstChild(named: "c:smooth")?[attribute: "val"] = "1"
        let curves = descendants(try XML.parse(Data(deck.renderSVG(slideAt: 0).utf8)), "path")
        #expect(curves.count == 2)
        #expect(curves.allSatisfy { $0[attribute: "d"]?.filter { $0 == "C" }.count == 1 })
    }

    @Test func cachedNAConnectsUnlessOfficeExplicitlyTreatsItAsBlank() throws {
        let deck = try make(.line, categories: ["A", "B", "C", "D", "E"],
                            series: [.init(name: "S", values: [1, 2, 3, 4, 5])])
        let chart = try #require(deck.charts.first)
        let wrapper = try #require(chart.seriesElements.first?.firstChild(named: "c:val"))
        let cache = try #require(Chart.numberCache(in: wrapper))
        let error = try #require(cache.children(named: "c:pt").first { $0[attribute: "idx"] == "2" })
        error.firstChild(named: "c:v")?.children = [.text("#N/A")]
        let node = try #require(chart.root?.firstChild(named: "c:chart"))
        let connected = try XML.parse(Data(deck.renderSVG(slideAt: 0).utf8))
        #expect(descendants(connected, "polyline").compactMap { $0[attribute: "points"]?.split(separator: " ").count } == [4])
        node.appendElement(try XML.parse(Data("""
        <c:extLst><c:ext uri="{56B9EC1D-385E-4148-901F-78D8002777C0}" xmlns:c16r3="http://schemas.microsoft.com/office/drawing/2017/03/chart">
          <c16r3:dataDisplayOptions16><c16r3:dispNaAsBlank val="1"/></c16r3:dataDisplayOptions16>
        </c:ext></c:extLst>
        """.utf8)))
        chart.part.markDirty()
        let reopened = try Presentation(data: deck.serializedData())
        let split = try XML.parse(Data(reopened.renderSVG(slideAt: 0).utf8))
        #expect(descendants(split, "polyline").compactMap { $0[attribute: "points"]?.split(separator: " ").count } == [2, 2])
    }

    @Test func scatterGapsKeepOriginalXYMarkersAndDoNotConnectAcrossMissingY() throws {
        let deck = try Presentation()
        try deck.slides[0].shapes.addScatterChart(.init(points: [(1, 1), (2, 3), (3, 5), (4, 6), (5, 4)]), frame: frame)
        let chart = try #require(deck.charts.first)
        let wrapper = try #require(chart.seriesElements.first?.firstChild(named: "c:yVal"))
        let cache = try #require(Chart.numberCache(in: wrapper))
        let missing = try #require(cache.children(named: "c:pt").first { $0[attribute: "idx"] == "2" })
        cache.removeChild(missing)
        chart.part.markDirty()
        let reopened = try Presentation(data: deck.serializedData())
        let source = try #require(reopened.charts.first)
        let mode = try #require(source.root?.firstChild(named: "c:chart")?.firstChild(named: "c:dispBlanksAs"))
        for (policy, expected) in [("gap", [2, 2]), ("span", [4]), ("zero", [5])] {
            mode[attribute: "val"] = policy
            let svg = try XML.parse(Data(reopened.renderSVG(slideAt: 0).utf8))
            let runs = descendants(svg, "polyline").compactMap { $0[attribute: "points"]?.split(separator: " ").count }
            #expect(runs == expected)
            #expect(descendants(svg, "circle").count == 4)
        }
    }

    @Test func pieLabelsRenderPercentagesAndPackWithoutCollisions() throws {
        for kind in [ChartKind.pie, .doughnut] {
            let deck = try make(kind, categories: ["First contribution", "Second contribution", "Third contribution", "Final contribution"],
                series: [.init(name: "Shares", values: [15, 25, 20, 40])], options: .init(
                    legend: .bottom, dataLabels: .init(showCategory: true, showPercent: true, numberFormat: "0%", position: "outEnd")))
            let labels = try groups(deck, role: "data-label")
            #expect(labels.count == 4)
            for percent in ["15%", "25%", "20%", "40%"] { #expect(labels.contains { $0.textContent.contains(percent) }) }
            for i in labels.indices {
                for j in labels.indices where i < j { #expect(try !bounds(labels[i]).intersects(bounds(labels[j]))) }
            }
            try assertContained(deck)
        }
    }

    @Test func denseDataLabelsAreDiagnosedRatherThanOverlapping() throws {
        let categories = (1...80).map { "Category \($0)" }
        let deck = try make(categories: categories, series: [.init(name: "S", values: Array(repeating: 50, count: 80))],
            options: .init(dataLabels: .init(showValue: true, numberFormat: "0\" points\"")))
        let result = try deck.renderSVGReportingProblems(slideAt: 0)
        #expect(result.problems.fidelityIssues.contains { $0.impact == .omission && $0.message.contains("data labels") })
        let labels = try groups(deck, role: "data-label")
        #expect(labels.count > 0 && labels.count < 80)
        for i in labels.indices {
            for j in labels.indices where i < j { #expect(try !bounds(labels[i]).intersects(bounds(labels[j]))) }
        }
        try assertContained(deck)
    }

    @Test func pieValueAndPercentLabelsKeepDistinctDefaultUnits() throws {
        let deck = try make(.pie, categories: ["A", "B"], series: [.init(name: "Shares", values: [30, 90])],
            options: .init(dataLabels: .init(showValue: true, showPercent: true, position: "outEnd")))
        let bytes = try deck.serializedData()
        let reopened = try Presentation(data: bytes)
        try reopened.fonts.register(TestFont.standard(familyName: "Measured"))
        #expect(Set(try groups(reopened, role: "data-label").map(\.textContent)) == ["30, 25%", "90, 75%"])
        #expect(try reopened.serializedData() == bytes)
    }

    @Test(arguments: [1.0, 1e306])
    func percentStackedGeometryUsesFractionalAxisUnits(multiplier: Double) throws {
        let deck = try make(.barPercentStacked, categories: ["Only"], series: [
            .init(name: "A", values: [25 * multiplier]), .init(name: "B", values: [75 * multiplier])], options: .init(
                valueAxis: .init(min: 0, max: 1, majorUnit: 0.25, numberFormat: "0%")))
        let svg = try XML.parse(Data(deck.renderSVG(slideAt: 0).utf8))
        let bars = descendants(svg, "rect").filter { $0[attribute: "fill"] != "#FFFFFF" }
        #expect(bars.count == 2)
        let heights = try bars.map { try #require(Double($0[attribute: "height"] ?? "")) }
        #expect(abs(heights[1] / heights[0] - 3) < 0.001)
        #expect(try groups(deck, role: "value-axis").contains { $0.textContent == "100%" })
    }

    @Test func inheritedKerningThresholdUsesTheFinalAxisFontSize() throws {
        let deck = try make()
        let root = try deck.package.part(at: PackURI("/ppt/charts/chart1.xml")).dom()
        let defaults = try #require(root.firstChild(named: "c:txPr")?.firstChild(named: "a:p")?
            .firstChild(named: "a:pPr")?.firstChild(named: "a:defRPr"))
        defaults[attribute: "kern"] = "1800"
        let axis = try #require(descendants(root, "c:valAx").first)
        axis.appendElement(try XML.parse(Data("<c:txPr><a:bodyPr/><a:lstStyle/><a:p><a:pPr><a:defRPr sz=\"2400\"/></a:pPr></a:p></c:txPr>".utf8)))
        let ticks = try groups(deck, role: "value-axis").flatMap { $0.children(named: "text") }
        let categories = try groups(deck, role: "category").flatMap { $0.children(named: "text") }
        #expect(!ticks.isEmpty && !categories.isEmpty)
        #expect(ticks.allSatisfy { $0[attribute: "font-kerning"] == "normal" })
        #expect(categories.allSatisfy { $0[attribute: "font-kerning"] == "none" })
    }

    @Test func hiddenAxesAndAuthoredTickSkippingAreRespected() throws {
        let names = (1...16).map { "C\($0)" }
        let deck = try make(categories: names, series: [.init(name: "S", values: Array(repeating: 3, count: 16))],
            options: .init(valueAxis: .init(title: "Hidden value title", hidden: true), categoryAxisTitle: "Visible category title"))
        let root = try deck.package.part(at: PackURI("/ppt/charts/chart1.xml")).dom()
        let axis = try #require(descendants(root, "c:catAx").first)
        axis.appendElement(XML.Element("c:tickLblSkip", attributes: [("val", "2")]))
        #expect(try groups(deck, role: "value-axis").isEmpty)
        let titles = try groups(deck, role: "axis-title").map(\.textContent)
        #expect(titles == ["Visible category title"])
        #expect(try groups(deck, role: "category").map(\.textContent) == stride(from: 1, through: 16, by: 2).map { "C\($0)" })
        #expect(try !deck.renderSVGReportingProblems(slideAt: 0).problems.fidelityIssues.contains {
            $0.impact == .omission && $0.message.contains("category labels")
        })
    }

    @Test func axisTitlesAndLongCategoriesSurviveSavedPreview() throws {
        let deck = try make(categories: ["First category with multiple words", "Second category with multiple words"],
            options: .init(valueAxis: .init(title: "Annual contribution in measured units"), categoryAxisTitle: "Survey groups"))
        let bytes = try deck.serializedData()
        let reopened = try Presentation(data: bytes)
        try reopened.fonts.register(TestFont.standard(familyName: "Measured"))
        #expect(try groups(reopened, role: "axis-title").count == 2)
        #expect(try groups(reopened, role: "category").count == 2)
        #expect(try !reopened.renderSVG(slideAt: 0).contains("…"))
        try assertContained(reopened)
        #expect(try reopened.serializedData() == bytes)
    }

    @Test func topEndpointTickClearsAnAuthoredFrameEdgeAnnotation() throws {
        let deck = try make(.line, categories: ["First", "Last"], series: [.init(name: "S", values: [8.5, 5.9])],
            options: .init(valueAxis: .init(min: 5, max: 9, majorUnit: 1, numberFormat: "0.0")))
        // The source deck's independent annotation begins above the chart and
        // extends into its top edge. Its position must not be rewritten.
        let annotation = ChartTextRect(x: 33 * 12700, y: 19 * 12700, width: 65 * 12700, height: 15 * 12700)
        let ticks = try groups(deck, role: "value-axis")
        #expect(ticks.count == 5)
        for tick in ticks { #expect(try !bounds(tick).intersects(annotation)) }
        try assertContained(deck)
    }

    @Test func scatterAndBubbleChartsRenderMeasuredXYAxesMarkersAndBubbles() throws {
        let scatterDeck = try Presentation()
        try scatterDeck.fonts.register(TestFont.standard(familyName: "Measured"))
        try scatterDeck.slides[0].shapes.addScatterChart(
            XYChartData(name: "Trajectory", points: [(x: 1, y: 10), (x: 3, y: 30), (x: 5, y: 20)]),
            frame: frame,
            options: .init(title: "Scatter Trajectory", legend: .bottom,
                           dataLabels: .init(showValue: true, showCategory: true),
                           valueAxis: .init(title: "Altitude"),
                           text: .init(font: "Measured", color: Color("112233"), sizePt: 12)))
        let scatterSVG = try scatterDeck.renderSVG(slideAt: 0)
        #expect(!scatterSVG.contains("[chart]"))
        let scatterDOM = try XML.parse(Data(scatterSVG.utf8))
        #expect(descendants(scatterDOM, "polyline").count == 1)
        #expect(descendants(scatterDOM, "circle").count == 3)
        #expect(try groups(scatterDeck, role: "data-label").map(\.textContent) == ["1, 10", "3, 30", "5, 20"])
        try assertContained(scatterDeck)

        let bubbleDeck = try Presentation()
        try bubbleDeck.fonts.register(TestFont.standard(familyName: "Measured"))
        try bubbleDeck.slides[0].shapes.addBubbleChart(
            BubbleChartData(name: "Clusters", points: [
                .init(x: 2, y: 15, size: 10),
                .init(x: 6, y: 45, size: 40),
            ]),
            frame: frame,
            options: .init(title: "Bubble Clusters",
                           dataLabels: .init(showValue: true),
                           valueAxis: .init(title: "Score"),
                           text: .init(font: "Measured", color: Color("112233"), sizePt: 12)))
        let bubbleSVG = try bubbleDeck.renderSVG(slideAt: 0)
        #expect(!bubbleSVG.contains("[chart]"))
        let bubbleDOM = try XML.parse(Data(bubbleSVG.utf8))
        let circles = descendants(bubbleDOM, "circle")
        #expect(circles.count == 2)
        let r0 = try #require(Double(circles[0][attribute: "r"] ?? ""))
        let r1 = try #require(Double(circles[1][attribute: "r"] ?? ""))
        #expect(abs(r1 / r0 - 2.0) < 0.05)
        #expect(try groups(bubbleDeck, role: "data-label").map(\.textContent) == ["15", "45"])
        try assertContained(bubbleDeck)
    }

    @Test func radarAndComboChartsRenderMeasuredWebSpokesSecondaryAxisAndSeries() throws {
        let radarDeck = try Presentation()
        try radarDeck.fonts.register(TestFont.standard(familyName: "Measured"))
        try radarDeck.slides[0].shapes.addChart(
            .radarFilled,
            data: ChartData(categories: ["Speed", "Reliability", "Efficiency", "Reach"],
                            series: [.init(name: "Current", values: [80, 90, 70, 85])]),
            frame: frame,
            options: .init(title: "Capability Radar",
                           dataLabels: .init(showValue: true),
                           text: .init(font: "Measured", color: Color("112233"), sizePt: 12)))
        let radarSVG = try radarDeck.renderSVG(slideAt: 0)
        #expect(!radarSVG.contains("[chart]"))
        let radarDOM = try XML.parse(Data(radarSVG.utf8))
        // 4 concentric web polygons + 1 filled series polygon = 5 polygons; 4 radial spokes.
        #expect(descendants(radarDOM, "polygon").count == 5)
        #expect(descendants(radarDOM, "line").count == 4)
        #expect(try groups(radarDeck, role: "category").map(\.textContent) == ["Speed", "Reliability", "Efficiency", "Reach"])
        #expect(try groups(radarDeck, role: "data-label").map(\.textContent) == ["80", "90", "70", "85"])
        try assertContained(radarDeck)

        let comboDeck = try Presentation()
        try comboDeck.fonts.register(TestFont.standard(familyName: "Measured"))
        try comboDeck.slides[0].shapes.addComboChart(
            ComboChartData(
                categories: ["Q1", "Q2", "Q3"],
                groups: [
                    .init(kind: .barClustered,
                          series: [.init(name: "Revenue", values: [120, 180, 240])],
                          axis: .primary,
                          colors: [Color("225588")],
                          dataLabels: .init(showValue: true)),
                    .init(kind: .line,
                          series: [.init(name: "Margin", values: [12, 18, 25])],
                          axis: .secondary,
                          colors: [Color("CC4422")],
                          dataLabels: .init(showValue: true)),
                ]),
            frame: frame,
            options: .init(title: "Revenue vs Margin",
                           legend: .top,
                           valueAxis: .init(title: "Revenue"),
                           categoryAxisTitle: "Quarter",
                           secondaryValueAxis: .init(title: "Margin %"),
                           text: .init(font: "Measured", color: Color("112233"), sizePt: 11)))
        let comboSVG = try comboDeck.renderSVG(slideAt: 0)
        #expect(!comboSVG.contains("[chart]"))
        let comboDOM = try XML.parse(Data(comboSVG.utf8))
        #expect(descendants(comboDOM, "polyline").count == 1)
        #expect(comboSVG.contains("#225588"))
        #expect(comboSVG.contains("#CC4422"))
        #expect(try groups(comboDeck, role: "axis-title").count == 3)
        #expect(try groups(comboDeck, role: "category").map(\.textContent) == ["Q1", "Q2", "Q3"])
        try assertContained(comboDeck)
        let chart = try #require(comboDeck.charts.first)
        let axes = try descendants(chart.part.dom(), "c:catAx")
        try #require(axes.count == 2)
        axes[1].firstChild(named: "c:scaling")?.firstChild(named: "c:orientation")?[attribute: "val"] = "maxMin"
        let reversed = try XML.parse(Data(comboDeck.renderSVG(slideAt: 0).utf8))
        let line = try #require(descendants(reversed, "polyline").first?[attribute: "points"])
        let xs = line.split(separator: " ").compactMap { $0.split(separator: ",").first.flatMap { Double($0) } }
        try #require(xs.count == 3)
        #expect(xs[0] > xs[2])
        #expect(descendants(reversed, "rect").map { $0.serialized() } == descendants(comboDOM, "rect").map { $0.serialized() })
    }
}

