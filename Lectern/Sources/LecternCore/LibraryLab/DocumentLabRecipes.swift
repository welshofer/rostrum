import Foundation
import Rostrum

/// Document operations use only locally authored examples and public Rostrum APIs.
enum DocumentLabRecipes {
    static let catalog: [LibraryLabRecipe] = [
        .init(.slides, title: "Slide lifecycle", summary: "Add, duplicate, move and remove slides, then add live furniture.",
              operations: ["slides.add", "slides.duplicate", "slides.move", "slides.remove", "slides.indexedSnapshot", "forEachSlidePreview", "showDate", "showSlideNumbers", "footer", "addSource"],
              limitations: ["A snapshot keeps slide positions, including failures, but does not copy slide contents. Read a new snapshot after reordering."],
              inputs: [.text, .sampleSize, .alternative], alternativeLabel: "Move the copy to the end"),
        .init(.charts, title: "Chart gallery", summary: "Native category, XY, combo, waterfall and histogram charts with editable workbooks.",
              operations: ["addChart", "addScatterChart", "addBubbleChart", "BubbleChartData.sizeMode", "Chart.bubbleSizeMode", "addComboChart", "addExtendedChart", "ExtendedChart.series", "ExtendedChart.workbookPart", "Chart.series", "Chart.xySeries", "Chart.workbookPart"],
              limitations: ["Preview support varies by chart kind; the saved file retains native charts and embedded workbooks.",
                            "The waterfall uses Office 2016+ ChartEx. Its preview approximates the first series, not native style or pixel layout.",
                            "PowerPoint bins the histogram. The preview shows sample magnitudes and the CSV keeps the original observations.",
                            "The line and pie examples hide the first legend key, not its data. Custom legend formatting is not reproduced.",
                            "The measured bars have minus-only error bars. Custom and statistical error amounts are omitted from previews.",
                            "Scatter includes X and Y errors and a linear trendline. Nonlinear fits, fixed intercepts and forecast extensions are not drawn.",
                            "The area chart reverses category positions, not its workbook. Calendar spacing and axis crossings remain approximate.",
                            "The combo line uses a reversed secondary scale: larger values plot lower. Axis crossings are approximate.",
                            "The gallery writes whole-number chart sizes for PowerPoint. Percent-suffixed sizes are a preview-only import check.",
                            "Bubble width represents the sample size. The preview keeps a minimum visible radius, so tiny bubbles may look larger.",
                            "Standard line and area previews break at blank samples. Stacked and 3D plots remain approximations."],
              inputs: [.text, .accent, .sampleSize, .alternative], alternativeLabel: "Include gaps in category data"),
        .init(.chartEditing, title: "Chart editing", summary: "Edit single-plot and combo data, then exercise atomic refusals for combo, pie and XY series edits.",
              operations: ["Chart.replaceData", "Chart.addSeries", "Chart.removeSeries", "Chart.replacementProblem", "Chart.addSeriesProblem", "Chart.removeSeriesProblem"],
              limitations: ["The line example keeps a hidden first legend key across edits with reordered series IDs. Combo charts support data replacement, not series removal."],
              inputs: [.text, .accent, .sampleSize, .alternative], alternativeLabel: "Edit a line chart"),
        .init(.chartCacheRepair, title: "Missing chart caches", summary: "Rebuild absent chart caches from an embedded workbook, preserving the source data and every unrelated part.",
              operations: ["Chart.rebuildMissingCachesFromWorkbook"],
              limitations: ["Explicit repair only; inspection and ordinary open/save never repair a deck.",
                            "Local A1 cells and one-dimensional ranges, stored text and General numeric values only. No formula evaluation, external links, named ranges, multilevel categories or date/number-format conversion.",
                            "The scatter preview is a diagnosed placeholder; the saved XY caches and extracted CSV are checked independently.",
                            "Existing caches remain authoritative. Native PowerPoint slide-view and export acceptance are pending."],
              inputs: [.text, .sampleSize, .alternative], alternativeLabel: "Repair an XY scatter chart"),
        .init(.smartArt, title: "SmartArt gallery", summary: "Create Basic Block List, Process, Cycle and experimental Pyramid diagrams, then extract their labels.",
              operations: ["addSmartArt", "Slide.smartArtTexts", "Slide.smartArtTrees"],
              limitations: ["The local preview does not run PowerPoint’s SmartArt layout engine. Open the PPTX in PowerPoint to see the native diagram; extracted labels are verified here.",
                            "Native line breaks survive in extracted labels. Markdown uses spaces to keep each diagram item on one line.",
                            "SmartArt needs at least one item or root. Hierarchies deeper than 64 levels are rejected before writing.",
                             "Pyramid is experimental: its current native layout renders as a block grid in PowerPoint. The saved layout identity and labels are verified; a pyramid-shaped PowerPoint rendering is not promised."],
              inputs: [.text, .accent, .sampleSize, .alternative], alternativeLabel: "Reverse node order"),
        .init(.notes, title: "Rich speaker notes", summary: "Format, duplicate, import and independently edit speaker notes.",
              operations: ["setNotes", "appendNote", "notesTextFrame", "notesParagraphs", "slides.duplicate", "slides.import"],
              inputs: [.text, .accent, .sampleSize, .alternative], alternativeLabel: "Replace the copied notes"),
        .init(.comments, title: "Comments and anchors", summary: "Modern threads and legacy comments with editing, replies, resolution and deletion.",
              operations: ["addComment", "Comment.setText", "Comment.addReply", "Comment.resolve", "Comment.reopen", "Comment.setAnchor", "Comment.setPosition", "Comment.delete", "addLegacyComment", "LegacyComment.setText", "LegacyComment.setPosition", "LegacyComment.delete"],
              limitations: ["Comments are verified and included in the report; slide previews do not display a PowerPoint review pane."],
              inputs: [.text, .sampleSize, .alternative], alternativeLabel: "Leave the thread resolved"),
        .init(.sections, title: "Sections", summary: "Maintain section membership through slide edits, reorder sections and remove one.",
              operations: ["setSections", "addSection", "Section.name", "Sections.move", "Sections.remove", "Sections.membershipSnapshot", "slides.add", "slides.duplicate", "slides.move", "slides.remove"],
              limitations: ["A membership snapshot keeps the names and positions from one read. Take a new snapshot after editing sections."],
              inputs: [.text, .sampleSize, .alternative], alternativeLabel: "Move the first section last"),
        .init(.slideImport, title: "Import slides", summary: "Import one slide and a whole deck, preserving embedded fonts, images, notes, comments, layouts and table styles.",
              operations: ["slides.import", "slides.importAll", "Presentation.embedFont", "Presentation.registerEmbeddedFonts", "addPicture", "setNotes", "addComment", "addLegacyComment", "Table.applyBuiltInStyle"],
              limitations: ["The bundled licensed font is an offline preservation fixture, not a required library font. All source embedded families are copied; conflicting faces or metadata refuse the import atomically.", "Exact saved font bytes and measured advances are checked. This does not establish native PowerPoint rendering; the bundled DejaVu face has a reported PowerPoint for Mac slide-view spacing issue."],
              inputs: [.text, .accent, .sampleSize, .alternative], alternativeLabel: "Insert the single import before the destination slide")
    ]

    static func make(_ id: LibraryDemoID, options: LibraryLabOptions) throws -> LibraryLabDraft {
        switch id {
        case .slides: return try slides(options)
        case .charts: return try charts(options)
        case .chartEditing: return try chartEditing(options)
        case .chartCacheRepair: return try ChartCacheRepairRecipe.make(options)
        case .smartArt: return try smartArt(options)
        case .notes: return try notes(options)
        case .comments: return try comments(options)
        case .sections: return try sections(options)
        case .slideImport: return try slideImport(options)
        default: throw RostrumError.packageInvalid("Not a document recipe: \(id.rawValue)")
        }
    }

    private static func count(_ options: LibraryLabOptions) -> Int { min(12, max(2, options.sampleSize)) }
    private static func color(_ options: LibraryLabOptions) -> Color {
        Color(validating: options.accentHex) ?? Color("276D89")
    }
    private static func text(_ slide: Slide) -> String {
        slide.shapes.all.compactMap { $0.textFrame?.text }.joined(separator: "\n")
    }
    private static func firstChart(_ slide: Slide) throws -> Chart {
        guard let chart = slide.charts.first else { throw RostrumError.packageInvalid("Recipe chart missing") }
        return chart
    }
    private static func refusal(_ name: String, deck: Presentation, operation: () throws -> Void) throws -> LibraryLabCheck {
        let before = try deck.serializedData()
        var rejected = false
        do { try operation() } catch { rejected = true }
        let after = try deck.serializedData()
        return LibraryLabCheck(name, rejected && after == before,
                               "The operation must throw and leave every package byte unchanged.")
    }

    private static func slides(_ options: LibraryLabOptions) throws -> LibraryLabDraft {
        let deck = try LibraryLabSupport.deck(title: "Slide lifecycle")
        let n = count(options)
        for i in 0..<n {
            let slide = i == 0 ? try deck.slides[0] : try deck.slides.add()
            try LibraryLabSupport.text("\(options.text) · Slide \(i + 1)", on: slide)
        }
        let before = try deck.serializedData()
        let original = try deck.slides[0]
        let copied = try deck.slides.duplicate(at: 0)
        copied.shapes.all.first?.textFrame?.text = "\(options.text) · Independent copy"
        var expected = (1...n).map { "\(options.text) · Slide \($0)" }
        expected.insert("\(options.text) · Independent copy", at: 1)
        let destination = options.alternative ? n : 0
        try deck.slides.move(from: 1, to: destination)
        let copyLabel = expected.remove(at: 1)
        expected.insert(copyLabel, at: destination)
        let removed = options.alternative ? 1 : n
        try deck.slides.remove(at: removed)
        expected.remove(at: removed)
        var checks = [LibraryLabCheck("Original text independent", text(original) == "\(options.text) · Slide 1", "Editing the duplicate did not edit the original.")]
        checks.append(try refusal("Out-of-range removal refused", deck: deck) { try deck.slides.remove(at: -1) })
        try deck.showDate()
        try deck.showSlideNumbers()
        try deck.footer("Lectern Library Lab")
        // Keep the source line above the furniture band for a legible preview.
        let source = try deck.addSource("Source: authored lab data", to: deck.slides[0])
        source.frame = LibraryLabSupport.frame(0.6, 5.7, 8, 0.4)
        return LibraryLabDraft(deck: deck, before: before, checks: checks, verify: { reopened in
            let actual = try reopened.slides.indexedSnapshot().map { try $0.get() }
            let second = try reopened.slides.indexedSnapshot(from: 1, limit: 1).map { try $0.get().part.uri }
            let labels = actual.map { $0.shapes.all.first?.textFrame?.text ?? "" }
            let fields = try actual.map { try $0.part.dom().serialized() }
            var previewOrder: [PackURI] = []
            var matches = true
            try reopened.forEachSlidePreview(pixelWidth: 640) { index, slide, render in
                let preview = try render()
                let individual = try reopened.renderSVGReportingProblems(slideAt: index, pixelWidth: 640)
                if let slide { previewOrder.append(slide.part.uri) }
                matches = matches && preview.svg == individual.svg && preview.problems == individual.problems
            }
            return [
                .init("Slide order survives reopen", labels == expected, labels.joined(separator: " → ")),
                .init("Numbered preview walk", matches && previewOrder == actual.map(\.part.uri),
                      "After reopening, every slide's identity, SVG and diagnostics match individual reads in the saved order."),
                .init("Bounded slide lookup", second == actual.dropFirst().prefix(1).map(\.part.uri),
                      "Reading one slot starting at index 1 returns only the second slide in the saved order."),
                .init("Live fields and footer survive", fields.allSatisfy { $0.contains("type=\"slidenum\"") && $0.contains("type=\"datetime\"") } && actual.allSatisfy { text($0).contains("Lectern Library Lab") }, "Every retained slide carries date, slide number and footer."),
                .init("Source line survives", actual.first.map { text($0).contains("Source: authored lab data") } == true, "The first final slide carries the source line.")
            ]
        })
    }

    private static func categoryData(_ options: LibraryLabOptions) -> ChartData {
        let n = count(options)
        return ChartData(categories: (1...n).map { "Sample \($0)" }, series: [
            .init(name: options.text, values: (1...n).map { i -> Double? in options.alternative && i == 2 ? nil : Double(i * 3) }),
            .init(name: "Comparison", values: (1...n).map { Double(n + $0) })
        ])
    }

    private static func hideFirstLegendKey(_ chart: Chart) throws {
        guard let legend = try chart.part.dom().firstChild(named: "c:chart")?.firstChild(named: "c:legend"),
              legend.childElements.first?.name == "c:legendPos" else {
            throw RostrumError.packageInvalid("Missing chart legend position")
        }
        let entry = XML.Element("c:legendEntry", children: [
            .element(XML.Element("c:idx", attributes: [("val", "0")])),
            .element(XML.Element("c:delete", attributes: [("val", "1")]))
        ])
        legend.children.insert(.element(entry), at: 1)
        chart.part.markDirty()
    }

    private static func insertOverlay(_ overlay: XML.Element, on slide: Slide, plot: String, before name: String) throws {
        let chart = try firstChart(slide)
        let area = try chart.part.dom().firstChild(named: "c:chart")?.firstChild(named: "c:plotArea")
        guard let series = area?.firstChild(named: plot)?.firstChild(named: "c:ser"),
              let position = series.children.firstIndex(where: {
                  if case .element(let node) = $0 { return node.name == name }
                  return false
              }) else { throw RostrumError.packageInvalid("Missing \(name) in gallery \(plot)") }
        series.children.insert(.element(overlay), at: position)
        chart.part.markDirty()
    }

    private static func charts(_ options: LibraryLabOptions) throws -> LibraryLabDraft {
        let deck = try LibraryLabSupport.deck(title: "Native chart gallery")
        let data = categoryData(options)
        let palette = [color(options), Color("E2A34A")]
        let styles = ChartOptions(title: options.text, legend: .bottom,
                                  dataLabels: .init(showValue: true, numberFormat: "0"),
                                  valueAxis: .init(min: 0, max: Double(max(48, count(options) * count(options))), majorUnit: 12, title: "Units", gridlines: true),
                                  categoryAxisTitle: "Samples", secondaryValueAxis: .init(title: "Secondary units"),
                                  text: .init(font: "Arial", color: color(options), sizePt: 14))
        let kinds = ChartKind.allCases
        for (index, kind) in kinds.enumerated() {
            let slide = index == 0 ? try deck.slides[0] : try deck.slides.add()
            try LibraryLabSupport.text("\(kind) · \(options.text)", on: slide)
            var kindOptions = styles
            if kind == .barClustered {
                kindOptions.dataLabels = .init(showValue: true, numberFormat: "0\"%\"", position: "outEnd")
                kindOptions.valueAxis.numberFormat = "0\"%\""
            }
            if kind == .barPercentStacked {
                kindOptions.valueAxis = .init(min: 0, max: 1, majorUnit: 0.25,
                                              numberFormat: "0%", title: "Share", gridlines: true)
            }
            if kind == .pie || kind == .doughnut {
                kindOptions.dataLabels = .init(showCategory: true, showPercent: true, numberFormat: "0%")
            }
            try slide.shapes.addChart(kind, data: data, frame: LibraryLabSupport.frame(), colors: palette, options: kindOptions)
            if kind == .barClustered {
                let chart = try firstChart(slide)
                let plot = try chart.part.dom().firstChild(named: "c:chart")?.firstChild(named: "c:plotArea")?.firstChild(named: "c:barChart")
                guard let show = plot?.firstChild(named: "c:dLbls")?.firstChild(named: "c:showVal") else {
                    throw RostrumError.packageInvalid("Missing bar chart value-label setting")
                }
                show[attribute: "val"] = nil
                chart.part.markDirty()
            }
            if kind == .line || kind == .pie {
                try hideFirstLegendKey(firstChart(slide))
            }
            if kind == .area {
                let chart = try firstChart(slide)
                let area = try chart.part.dom().firstChild(named: "c:chart")?.firstChild(named: "c:plotArea")
                guard let orientation = area?.firstChild(named: "c:catAx")?.firstChild(named: "c:scaling")?.firstChild(named: "c:orientation") else {
                    throw RostrumError.packageInvalid("Missing area chart category orientation")
                }
                orientation[attribute: "val"] = "maxMin"
                chart.part.markDirty()
            }
        }
        let xy = try deck.slides.add()
        try LibraryLabSupport.text("Scatter · \(options.text)", on: xy)
        let points = (1...count(options)).map { (x: Double($0), y: Double($0 * $0)) }
        try xy.shapes.addScatterChart(.init(name: options.text, points: points), frame: LibraryLabSupport.frame(), colors: palette, options: styles)
        let trend = XML.Element("c:trendline", children: [
            .element(XML.Element("c:trendlineType", attributes: [("val", "linear")]))
        ])
        try insertOverlay(trend, on: xy, plot: "c:scatterChart", before: "c:xVal")
        func minusErrors(_ direction: String, _ mode: String, _ amount: String) -> XML.Element {
            XML.Element("c:errBars", children: [
                .element(XML.Element("c:errDir", attributes: [("val", direction)])),
                .element(XML.Element("c:errBarType", attributes: [("val", "minus")])),
                .element(XML.Element("c:errValType", attributes: [("val", mode)])),
                .element(XML.Element("c:val", attributes: [("val", amount)]))
            ])
        }
        try insertOverlay(minusErrors("x", "fixedVal", "0.25"), on: xy, plot: "c:scatterChart", before: "c:xVal")
        try insertOverlay(minusErrors("y", "percentage", "10"), on: xy, plot: "c:scatterChart", before: "c:xVal")
        let bubbles = try deck.slides.add()
        try LibraryLabSupport.text("Bubble width · \(options.text)", on: bubbles)
        let bubblePoints = points.map { BubbleChartData.Point(x: $0.x, y: $0.y, size: $0.x * 5) }
        var bubbleData = BubbleChartData(name: options.text, points: bubblePoints)
        bubbleData.sizeMode = .width
        try bubbles.shapes.addBubbleChart(bubbleData, frame: LibraryLabSupport.frame(), colors: palette, options: styles)
        let combo = try deck.slides.add()
        try LibraryLabSupport.text("Combo · primary bars, secondary line", on: combo)
        try combo.shapes.addComboChart(.init(categories: data.categories, groups: [
            .init(kind: .barClustered, series: [data.series[0]], colors: palette, dataLabels: .init(showValue: true)),
            .init(kind: .line, series: [data.series[1]], axis: .secondary, colors: [palette[1]])
        ]), frame: LibraryLabSupport.frame(), options: styles)
        let comboChart = try firstChart(combo)
        let valueAxes = try comboChart.part.dom().firstChild(named: "c:chart")?.firstChild(named: "c:plotArea")?.children(named: "c:valAx")
        guard let secondary = valueAxes?.first(where: { $0.firstChild(named: "c:axPos")?[attribute: "val"] == "r" }),
              let direction = secondary.firstChild(named: "c:scaling")?.firstChild(named: "c:orientation") else {
            throw RostrumError.packageInvalid("Missing secondary value axis in combo chart")
        }
        direction[attribute: "val"] = "maxMin"
        comboChart.part.markDirty()
        let measured = try deck.slides.add()
        try LibraryLabSupport.text("Measured labels · long categories", on: measured)
        let longData = ChartData(categories: ["Undergraduate instructional support", "Graduate research and public service", "Student services and academic support"],
            name: "Annual expenditure", values: [25, 40, 35])
        try measured.shapes.addChart(.barClustered, data: longData, frame: LibraryLabSupport.frame(), colors: palette,
            options: .init(title: "Complete labels use their measured font widths", legend: .bottom,
                dataLabels: .init(showValue: true, numberFormat: "0\"M\"", position: "outEnd"),
                valueAxis: .init(numberFormat: "0\"M\"", title: "Expenditure"), categoryAxisTitle: "Funding categories",
                text: .init(font: "Arial", color: color(options), sizePt: 14)))
        try insertOverlay(minusErrors("y", "fixedVal", "3"), on: measured, plot: "c:barChart", before: "c:cat")
        let waterfall = try deck.slides.add()
        try LibraryLabSupport.text("Waterfall · \(options.text)", on: waterfall)
        let bridge = ChartData(categories: ["Start", "Added", "Removed", "Total"], name: "Units", values: [30, 12, -5, 37])
        try waterfall.shapes.addExtendedChart(.waterfall, data: bridge, frame: LibraryLabSupport.frame(),
                                               title: "Change in units", subtotals: [3])
        let histogram = try deck.slides.add()
        try LibraryLabSupport.text("Histogram · \(options.text)", on: histogram)
        let observations = ChartData(categories: (1...6).map { "Trial \($0)" }, name: "Delay", values: [-1, 0, 2, 2, 4, 9])
        try histogram.shapes.addExtendedChart(.histogram, data: observations, frame: LibraryLabSupport.frame(),
                                              title: "Distribution of delays")
        return LibraryLabDraft(deck: deck, verify: { reopened in
            let all = reopened.charts
            var checks = [LibraryLabCheck("Complete chart gallery", all.count == kinds.count + 4, "Nine category kinds, scatter, bubble, combo, and measured long categories.")]
            for (index, kind) in kinds.enumerated() {
                let chart = try firstChart(reopened.slides[index])
                let expected = (kind == .pie || kind == .doughnut) ? [data.series[0]] : data.series
                checks.append(.init("\(kind) data readback", chart.categories == data.categories && chart.series.map(\.name) == expected.map(\.name) && chart.series.map(\.values) == expected.map(\.values), "Categories, series names, values and gaps match the authored dataset."))
                let plotType: String
                let setting: (name: String, value: String)?
                switch kind {
                case .barClustered: (plotType, setting) = ("barChart", ("grouping", "clustered"))
                case .barStacked: (plotType, setting) = ("barChart", ("grouping", "stacked"))
                case .barPercentStacked: (plotType, setting) = ("barChart", ("grouping", "percentStacked"))
                case .line: (plotType, setting) = ("lineChart", nil)
                case .area: (plotType, setting) = ("areaChart", nil)
                case .pie: (plotType, setting) = ("pieChart", nil)
                case .doughnut: (plotType, setting) = ("doughnutChart", nil)
                case .radar: (plotType, setting) = ("radarChart", ("radarStyle", "marker"))
                case .radarFilled: (plotType, setting) = ("radarChart", ("radarStyle", "filled"))
                }
                let plot = try chart.part.dom().firstChild(named: "c:chart")?.firstChild(named: "c:plotArea")?.firstChild(named: "c:\(plotType)")
                let settingMatches = setting.map { plot?.firstChild(named: "c:\($0.name)")?[attribute: "val"] == $0.value } ?? true
                checks.append(.init("\(kind) plot identity survives", chart.plotType == plotType && settingMatches, "Native plot type, stacking mode or radar style matches the requested kind."))
                if kind == .area {
                    let svg = try XML.parse(Data(reopened.renderSVG(slideAt: index).utf8))
                    let categories = svg.children(named: "g").filter { $0[attribute: "data-rostrum-chart-role"] == "category" }
                    let xs = categories.compactMap { $0[attribute: "data-rostrum-chart-bounds"]?.split(separator: " ").first.flatMap { Double($0) } }
                    let first = categories.first?.children(named: "text").map(\.textContent).joined(separator: " ")
                    checks.append(.init("Reversed category positions", xs.count == categories.count && xs.count >= 2 &&
                        zip(xs, xs.dropFirst()).allSatisfy { $0 > $1 } && first == data.categories.first,
                        "The area chart starts on the right; the reopened categories and values remain in source order."))
                }
                if kind == .barClustered {
                    let svg = try reopened.renderSVG(slideAt: index)
                    let value = data.series[0].values.compactMap { $0 }.first ?? 0
                    let flag = plot?.firstChild(named: "c:dLbls")?.firstChild(named: "c:showVal")
                    checks.append(.init("Compact value-label flag", flag != nil && flag?[attribute: "val"] == nil &&
                        svg.contains("data-rostrum-chart-role=\"data-label\""),
                        "A present showVal without an explicit value still shows the bar labels after reopening."))
                    checks.append(.init("Literal percent chart preview", svg.contains(">12%</text>") && !svg.contains(">1200%</text>") && svg.contains(">\(Int(value))%</text>"), "Saved/reopened axis ticks and above-bar value labels preserve literal percent units."))
                    checks.append(.init("Chart preview honors typography", svg.contains("font-size=\"14\"") && svg.contains("Arial, sans-serif") && svg.contains("#" + color(options).hex), "Chart labels carry the authored family, size, and color."))
                }
                if [.line, .pie, .doughnut].contains(kind) {
                    let preview = try reopened.renderSVG(slideAt: index)
                    checks.append(.init("\(kind) data labels preview", preview.contains("data-rostrum-chart-role=\"data-label\""),
                        "Saved chart value or percentage labels are present in the measured SVG preview; crowded omissions remain diagnosed."))
                    let svg = try XML.parse(Data(preview.utf8))
                    if kind == .doughnut {
                        // PowerPoint may request repair for a percent suffix. Exercise
                        // the alternate spelling only on a disposable, unsaved copy.
                        let copy = try Presentation(data: reopened.serializedData())
                        let variant = try firstChart(copy.slides[index])
                        guard let hole = try variant.part.dom().firstChild(named: "c:chart")?.firstChild(named: "c:plotArea")?
                            .firstChild(named: "c:doughnutChart")?.firstChild(named: "c:holeSize"),
                              let value = hole[attribute: "val"], Int(value) != nil else {
                            throw RostrumError.packageInvalid("Missing integral gallery hole size")
                        }
                        hole[attribute: "val"] = value + "%"
                        let alternate = try copy.renderSVG(slideAt: index)
                        checks.append(.init("Doughnut hole size spellings", alternate == preview,
                            "The saved integer and the imported percent token give the same ring and labels."))
                    }
                    if kind == .line || kind == .pie {
                        let keys = svg.children(named: "g").filter { $0[attribute: "data-rostrum-chart-role"] == "legend" }
                        let visible = kind == .line ? [data.series[1].name] : Array(data.categories.dropFirst())
                        let entry = try chart.part.dom().firstChild(named: "c:chart")?.firstChild(named: "c:legend")?.firstChild(named: "c:legendEntry")
                        checks.append(.init("\(kind) hidden legend key",
                            entry?.firstChild(named: "c:idx")?[attribute: "val"] == "0" &&
                            entry?.firstChild(named: "c:delete")?[attribute: "val"] == "1" &&
                            keys.map(\.textContent) == visible,
                            "The first key stays hidden after reopening; the underlying data remains editable."))
                    }
                    if kind == .line {
                        let lengths = svg.children(named: "svg").flatMap { $0.children(named: "polyline") }
                            .compactMap { $0[attribute: "points"]?.split(separator: " ").count }
                        let n = data.categories.count
                        // Sample 2 is blank in the alternative. Sample 1 then stands alone.
                        let first = options.alternative ? n - 2 : n
                        checks.append(.init("Line continuity after reopening", lengths == [first, n].filter { $0 > 1 },
                            "Only adjacent samples form lines. The comparison series remains continuous."))
                    }
                }
                if kind == .pie || kind == .doughnut {
                    checks.append(.init("\(kind) percent labels survive", plot?.firstChild(named: "c:dLbls")?.firstChild(named: "c:showPercent")?[attribute: "val"] == "1", "Pie and doughnut show percentages alongside category labels."))
                }
                if kind == .barPercentStacked {
                    let axis = try chart.part.dom().firstChild(named: "c:chart")?.firstChild(named: "c:plotArea")?.firstChild(named: "c:valAx")
                    let scaling = axis?.firstChild(named: "c:scaling")
                    let boundsMatch = scaling?.firstChild(named: "c:min")?[attribute: "val"] == "0"
                        && scaling?.firstChild(named: "c:max")?[attribute: "val"] == "1"
                    let ticksMatch = axis?.firstChild(named: "c:majorUnit")?[attribute: "val"] == "0.25"
                        && axis?.firstChild(named: "c:numFmt")?[attribute: "formatCode"] == "0%"
                    checks.append(.init("Percent-stacked native axis survives", boundsMatch && ticksMatch && axis?.firstChild(named: "c:title")?.textContent == "Share",
                                        "The saved value axis spans 0–100%, with 25% ticks and the title Share."))
                }
            }
            let titles = try [kinds.count, kinds.count + 1].map { index in
                try firstChart(reopened.slides[index]).part.dom().firstChild(named: "c:chart")?.firstChild(named: "c:plotArea")?
                    .children(named: "c:valAx").map { $0.firstChild(named: "c:title")?.firstChild(named: "c:tx")?.textContent ?? "" }
            }
            checks.append(.init("Scatter and bubble axis titles", titles == [["Samples", "Units"], ["Samples", "Units"]],
                "The horizontal title reaches charts whose two axes both hold values."))
            let scatter = try firstChart(reopened.slides[kinds.count])
            let scatterPlot = try scatter.part.dom().firstChild(named: "c:chart")?.firstChild(named: "c:plotArea")?.firstChild(named: "c:scatterChart")
            let trendType = scatterPlot?.firstChild(named: "c:ser")?.firstChild(named: "c:trendline")?.firstChild(named: "c:trendlineType")
            let scatterSVG = try reopened.renderSVG(slideAt: kinds.count)
            checks.append(.init("Linear trendline survives", trendType?[attribute: "val"] == "linear" &&
                scatterSVG.contains("data-rostrum-chart-role=\"trendline\""),
                "The saved scatter series retains a native linear trendline and its preview stroke."))
            let directions = scatterPlot?.firstChild(named: "c:ser")?.children(named: "c:errBars")
                .compactMap { $0.firstChild(named: "c:errDir")?[attribute: "val"] }
            let scatterErrors = try XML.parse(Data(scatterSVG.utf8)).children(named: "svg")
                .flatMap { $0.children(named: "line") }.filter { $0[attribute: "data-rostrum-chart-role"] == "error-bar" }
            let horizontal = scatterErrors.filter { $0[attribute: "y1"] == $0[attribute: "y2"] }
            let vertical = scatterErrors.filter { $0[attribute: "x1"] == $0[attribute: "x2"] }
            checks.append(.init("Independent scatter errors", directions == ["x", "y"] &&
                horizontal.count == points.count && vertical.count == points.count,
                "Each saved observation has a quarter-unit X error and a 10% Y error."))
            let bubble = try firstChart(reopened.slides[kinds.count + 1])
            let bubbleSVG = try XML.parse(Data(reopened.renderSVG(slideAt: kinds.count + 1).utf8))
            let radii = bubbleSVG.children(named: "svg").flatMap { $0.children(named: "circle") }
                .compactMap { $0[attribute: "r"].flatMap(Double.init) }
            let middle = bubblePoints.count / 2 - 1
            checks.append(.init("Width-scaled bubbles", bubble.bubbleSizeMode == .width &&
                radii.count == bubblePoints.count &&
                abs(radii[middle] - radii[bubblePoints.count - 1] * bubblePoints[middle].size / bubblePoints[bubblePoints.count - 1].size) <= 2,
                "Bubble diameters follow the original size ratios rather than their square roots."))
            checks.append(.init("XY points read back", scatter.xySeries.first?.points == points.map { Chart.XYPoint(x: $0.x, y: $0.y) } && bubble.xySeries.first?.points == bubblePoints.map { Chart.XYPoint(x: $0.x, y: $0.y, size: $0.size) }, "Scatter coordinates and bubble sizes survive."))
            let last = try firstChart(reopened.slides[kinds.count + 2])
            checks.append(.init("Combo groups read back", last.isCombo && last.plotTypes == ["barChart", "lineChart"] && last.series.map(\.values) == data.series.map(\.values), "Primary bars and secondary line share categories."))
            let comboSVG = try XML.parse(Data(reopened.renderSVG(slideAt: kinds.count + 2).utf8))
            let line = comboSVG.children(named: "svg").flatMap { $0.children(named: "polyline") }.first
            let ys = line?[attribute: "points"]?.split(separator: " ").compactMap { $0.split(separator: ",").last.flatMap { Double($0) } } ?? []
            checks.append(.init("Reversed secondary scale", ys.count == data.categories.count &&
                zip(ys, ys.dropFirst()).allSatisfy { $0 < $1 },
                "The increasing comparison series runs down the plot without reversing its saved values."))
            checks.append(.init("Titles and workbooks survive", all.prefix(kinds.count + 3).allSatisfy { $0.title == options.text && $0.workbookPart?.blob.isEmpty == false }, "Every original gallery chart has its authored title and editable workbook."))
            let longChart = try firstChart(reopened.slides[kinds.count + 3])
            let longPreview = try reopened.renderSVG(slideAt: kinds.count + 3)
            let errorBars = try longChart.part.dom().firstChild(named: "c:chart")?.firstChild(named: "c:plotArea")?
                .firstChild(named: "c:barChart")?.firstChild(named: "c:ser")?.firstChild(named: "c:errBars")
            checks.append(.init("Minus-only error bars", errorBars?.firstChild(named: "c:errBarType")?[attribute: "val"] == "minus" &&
                errorBars?.firstChild(named: "c:val")?[attribute: "val"] == "3" &&
                longPreview.components(separatedBy: "data-rostrum-chart-role=\"error-bar\"").count == 4,
                "The saved chart keeps a three-unit lower error bar for each observation."))
            checks.append(.init("Measured long categories survive", longChart.categories == longData.categories &&
                longPreview.contains("data-rostrum-chart-role=\"category\"") && !longPreview.contains("…"),
                "Long labels wrap at measured widths without ellipsizing the original content."))
            checks.append(.init("Measured axis titles preview", longPreview.contains(">Expenditure</text>") && longPreview.contains(">Funding categories</text>"),
                "Both axis titles receive reserved space in the saved/reopened preview."))
            let index = kinds.count + 4
            guard let savedBridge = try reopened.slides[index].extendedCharts.first else {
                throw RostrumError.packageInvalid("Missing gallery waterfall")
            }
            let bridgePreview = try reopened.renderSVG(slideAt: index)
            checks.append(.init("Editable waterfall survives", savedBridge.kind == .waterfall &&
                savedBridge.categories == bridge.categories && savedBridge.series.first?.values == bridge.series.first?.values &&
                savedBridge.subtotalIndices == [3] && savedBridge.workbookPart?.blob.isEmpty == false &&
                bridgePreview.contains("data-rostrum-chart-kind=\"waterfall\""),
                "The reopened ChartEx retains all changes, the final total, its workbook and a plotted preview."))
            guard let distribution = try reopened.slides[index + 1].extendedCharts.first else {
                throw RostrumError.packageInvalid("Missing gallery histogram")
            }
            let samplePreview = try reopened.renderSVGReportingProblems(slideAt: index + 1)
            checks.append(.init("Native histogram with unbinned samples", distribution.kind == .histogram &&
                distribution.rawLayoutId == "clusteredColumn" && distribution.categories == observations.categories &&
                distribution.series.first?.values == observations.series.first?.values &&
                distribution.workbookPart?.blob.isEmpty == false &&
                samplePreview.problems.fidelityIssues.contains { $0.message.contains("binned frequencies") },
                "PowerPoint bins the original observations. Repeated values and the negative sample survive."))
            let xml = try firstChart(reopened.slides[0]).part.dom().serialized()
            checks.append(.init("Chart appearance survives", xml.contains("Units") && xml.contains("Samples") && xml.contains("showVal") && xml.contains(color(options).hex), "Axis titles, labels and selected series color survive."))
            return checks
        })
    }

    private static func chartEditing(_ options: LibraryLabOptions) throws -> LibraryLabDraft {
        let deck = try LibraryLabSupport.deck(title: "Edit native chart data")
        let slide = try deck.slides[0]
        try LibraryLabSupport.text("Replace, add and remove series", on: slide)
        let initial = categoryData(options)
        try slide.shapes.addChart(options.alternative ? .line : .barClustered, data: initial,
                                  frame: LibraryLabSupport.frame(), colors: [color(options)], options: .init(title: options.text))
        let chart = try firstChart(slide)
        if options.alternative {
            let plot = try chart.part.dom().firstChild(named: "c:chart")?.firstChild(named: "c:plotArea")?.firstChild(named: "c:lineChart")
            guard let ids = plot?.children(named: "c:ser").compactMap({ $0.firstChild(named: "c:idx") }), ids.count == 2 else {
                throw RostrumError.packageInvalid("Expected two line series IDs")
            }
            ids[0][attribute: "val"] = "1"
            ids[1][attribute: "val"] = "0"
            try hideFirstLegendKey(chart)
        }
        let comboSlide = try deck.slides.add()
        try LibraryLabSupport.text("Combo: replace both groups; series edits are refused", on: comboSlide)
        try comboSlide.shapes.addComboChart(.init(categories: initial.categories, groups: [
            .init(kind: .barClustered, series: [initial.series[0]], colors: [color(options)]),
            .init(kind: .line, series: [initial.series[1]], axis: .secondary)
        ]), frame: LibraryLabSupport.frame(), options: .init(title: options.text))
        let combo = try firstChart(comboSlide)
        let pieSlide = try deck.slides.add()
        try LibraryLabSupport.text("Pie: a second series or removing the last is refused", on: pieSlide)
        try pieSlide.shapes.addChart(.pie, data: initial, frame: LibraryLabSupport.frame(), colors: [color(options)])
        let pie = try firstChart(pieSlide)
        let xySlide = try deck.slides.add()
        try LibraryLabSupport.text("Scatter: category-data edits are refused", on: xySlide)
        let xyPoints = (1...count(options)).map { (x: Double($0), y: Double($0 * 2)) }
        try xySlide.shapes.addScatterChart(.init(name: options.text, points: xyPoints), frame: LibraryLabSupport.frame(), colors: [color(options)])
        let xy = try firstChart(xySlide)
        let before = try deck.serializedData()
        let replacement = ChartData(categories: initial.categories.map { "Revised \($0)" }, series: initial.series.map {
            .init(name: "Updated \($0.name)", values: $0.values.map { $0.map { $0 + 10 } })
        })
        let problem = chart.replacementProblem(for: replacement)
        try chart.replaceData(replacement)
        let comboWorkbookBefore = combo.workbookPart?.blob
        try combo.replaceData(replacement)
        let workbookBeforeAdd = chart.workbookPart?.blob
        let appended = (1...count(options)).map { Double($0 * 7) as Double? }
        let addProblem = chart.addSeriesProblem(name: "Added", values: appended)
        try chart.addSeries(name: "Added", values: appended)
        var checks: [LibraryLabCheck] = [
            .init("Replacement and addition preflight", problem == nil && addProblem == nil, "Both valid operations are permitted."),
            .init("Existing series preserved by append", Array(chart.series.prefix(2)).map(\.values) == replacement.series.map(\.values), "Appending preserves both previously edited series."),
            .init("Workbook updated on append", chart.workbookPart?.blob != workbookBeforeAdd, "The embedded workbook changes together with the series caches.")
        ]
        let removeProblem = chart.removeSeriesProblem(at: 1)
        try chart.removeSeries(at: 1)
        checks.append(.init("Removal preflight", removeProblem == nil, "The comparison series can be removed."))
        let bad = ChartData(categories: ["Wrong count"], name: "Rejected", values: [1])
        checks.append(.init("Replacement mismatch diagnosed", chart.replacementProblem(for: bad) != nil, "The preflight identifies incompatible replacement dimensions."))
        checks.append(try refusal("Replacement refusal is atomic", deck: deck) { try chart.replaceData(bad) })
        checks.append(try refusal("Add-series refusal is atomic", deck: deck) { try chart.addSeries(name: "Rejected", values: [1]) })
        checks.append(try refusal("Remove-series refusal is atomic", deck: deck) { try chart.removeSeries(at: 99) })
        checks.append(.init("Combo replacement updates workbook", combo.workbookPart?.blob != comboWorkbookBefore && combo.series.map(\.values) == replacement.series.map(\.values), "Replacement changes both plot groups and their shared editable workbook."))
        let comboProblem = Chart.SeriesEditProblem.comboChartNotSupported(plotTypes: ["barChart", "lineChart"])
        checks.append(.init("Structural refusals diagnosed", combo.addSeriesProblem(name: "Rejected", values: appended) == comboProblem && combo.removeSeriesProblem(at: 0) == comboProblem && pie.addSeriesProblem(name: "Rejected", values: appended) == .chartTypePlotsOneSeries(plotType: "pieChart") && pie.removeSeriesProblem(at: 0) == .wouldLeaveNoSeries && xy.addSeriesProblem(name: "Rejected", values: appended) == .notACategoryChart,
                            "Preflight names the combo, single-series pie, final series and XY restrictions."))
        checks.append(try refusal("Combo addition refusal is atomic", deck: deck) { try combo.addSeries(name: "Rejected", values: appended) })
        checks.append(try refusal("Combo removal refusal is atomic", deck: deck) { try combo.removeSeries(at: 0) })
        checks.append(try refusal("Pie addition refusal is atomic", deck: deck) { try pie.addSeries(name: "Rejected", values: appended) })
        checks.append(try refusal("Final series removal refusal is atomic", deck: deck) { try pie.removeSeries(at: 0) })
        checks.append(try refusal("XY addition refusal is atomic", deck: deck) { try xy.addSeries(name: "Rejected", values: appended) })
        let categoryReplacement = ChartData(categories: initial.categories, series: [initial.series[0]])
        checks.append(try refusal("XY replacement refusal is atomic", deck: deck) { try xy.replaceData(categoryReplacement) })
        return LibraryLabDraft(deck: deck, before: before, checks: checks, verify: { reopened in
            let saved = try firstChart(reopened.slides[0])
            let savedCombo = try firstChart(reopened.slides[1])
            let savedPie = try firstChart(reopened.slides[2])
            let savedXY = try firstChart(reopened.slides[3])
            var checks: [LibraryLabCheck] = [
                    .init("Combo replacement survives", savedCombo.plotTypes == ["barChart", "lineChart"] && savedCombo.categories == replacement.categories && savedCombo.series.map(\.name) == replacement.series.map(\.name) && savedCombo.series.map(\.values) == replacement.series.map(\.values), "Both groups retain the replacement values, names and shared categories after refused structural edits."),
                    .init("Refused pie and XY edits preserve their data", savedPie.series.map(\.values) == [initial.series[0].values] && savedXY.xySeries.first?.points == xyPoints.map { Chart.XYPoint(x: $0.x, y: $0.y) }, "All originally authored pie and scatter values survive the rejected edits."),
                    .init("Edited categories and series survive", saved.categories == replacement.categories && saved.series.map(\.name) == [replacement.series[0].name, "Added"] && saved.series.map(\.values) == [replacement.series[0].values, appended], "Updated first series and appended series remain; comparison is absent."),
                    .init("Chart formatting survives edits", try saved.title == options.text && saved.part.dom().serialized().contains(color(options).hex), "Title and original series color remain after data edits.")]
            if options.alternative {
                let svg = try XML.parse(Data(reopened.renderSVG(slideAt: 0).utf8))
                let keys = svg.children(named: "g").filter { $0[attribute: "data-rostrum-chart-role"] == "legend" }
                checks.append(.init("Hidden key survives series removal", keys.map(\.textContent) == ["Added"],
                    "The first series remains plotted but hidden in the legend; only the added key is visible."))
            }
            return checks
        })
    }

    private static func smartArt(_ options: LibraryLabOptions) throws -> LibraryLabDraft {
        let deck = try LibraryLabSupport.deck(title: "SmartArt layout gallery")
        let authoredLabels = (1...count(options)).map { "\(options.text) · Step \($0)" }
        let labels = options.alternative ? Array(authoredLabels.reversed()) : authoredLabels
        let layouts = SmartArt.Layout.allCases
        for (index, layout) in layouts.enumerated() {
            let slide = index == 0 ? try deck.slides[0] : try deck.slides.add()
            let title: String
            switch layout {
            case .blockList: title = "Basic Block List"
            case .process: title = "Process"
            case .cycle: title = "Cycle"
            case .pyramid: title = "Pyramid · experimental"
            }
            try LibraryLabSupport.text("SmartArt · \(title)", on: slide)
            try slide.shapes.addSmartArt(items: labels, frame: LibraryLabSupport.frame(0.7, 1.1, 8, 4.4), colors: [color(options)], layout: layout)
            let note = layout == .pyramid
                ? "Experimental: PowerPoint renders this Pyramid layout as a block grid."
                : "Preview: labels verified; PowerPoint runs the diagram layout."
            try LibraryLabSupport.text(note, on: slide, frame: LibraryLabSupport.frame(0.6, 6, 12, 0.7))
        }
        let empty = try refusal("Empty SmartArt leaves the gallery intact", deck: deck) {
            try deck.slides[0].shapes.addSmartArt(items: [], frame: LibraryLabSupport.frame())
        }
        let sample = try Presentation()
        try sample.slides[0].shapes.addSmartArt(items: ["Q3", "Review"], frame: LibraryLabSupport.frame())
        let data = try sample.slides[0].part.related(by: "http://schemas.openxmlformats.org/officeDocument/2006/relationships/diagramData", in: sample.package)
        guard let paragraph = try data.dom().firstChild(named: "dgm:ptLst")?.children(named: "dgm:pt")
            .first(where: { $0[attribute: "type"] == nil })?.firstChild(named: "dgm:t")?.firstChild(named: "a:p") else {
            throw RostrumError.packageInvalid("Missing diagram label paragraph")
        }
        paragraph.appendElement(XML.Element("a:br"))
        paragraph.appendElement(XML.Element("a:r", children: [.element(XML.Element("a:t", children: [.text("results")]))]))
        data.markDirty()
        let rich = try sample.serializedData()
        let restored = try Presentation(data: rich)
        let first = try restored.slides[0]
        let expectedLabels = ["Q3\nresults", "Review"]
        let lineBreak = LibraryLabCheck("Native diagram line break", first.smartArtTexts == [expectedLabels] &&
            first.smartArtTrees.first?.map(\.text) == expectedLabels && restored.outline().markdown(title: "Report").contains("Q3 results"),
            "The companion diagram keeps the break in both label views and separates the words in Markdown.")
        return LibraryLabDraft(deck: deck, checks: [empty, lineBreak],
            extraFiles: ["smartart-labels.txt": Data(labels.joined(separator: "\n").utf8), "smartart-break.pptx": rich], verify: { reopened in
            var checks = [LibraryLabCheck("Every public SmartArt layout authored", reopened.slides.count == layouts.count,
                                          "Basic Block List, Process, Cycle and experimental Pyramid each have a native diagram.")]
            for (index, expected) in layouts.enumerated() {
                let slide = try reopened.slides[index]
                let layout = try slide.part.related(by: "http://schemas.openxmlformats.org/officeDocument/2006/relationships/diagramLayout", in: reopened.package).dom()
                let model = try slide.part.related(by: "http://schemas.openxmlformats.org/officeDocument/2006/relationships/diagramData", in: reopened.package).dom()
                let modelLayout = model.firstChild(named: "dgm:ptLst")?.children(named: "dgm:pt")
                    .first { $0[attribute: "type"] == "doc" }?.firstChild(named: "dgm:prSet")?[attribute: "loTypeId"]
                checks.append(.init("\(expected.rawValue) layout and labels survive", layout[attribute: "uniqueId"] == expected.urn && modelLayout == expected.urn && slide.smartArtTexts == [labels],
                                    "The slide’s layout and data relationships resolve to \(expected.urn), with every label in the selected order."))
            }
            checks.append(.init("SmartArt dependency parts survive", reopened.package.parts.values.filter { $0.contentType.contains("drawingml.diagram") }.count == layouts.count * 4,
                                "Each diagram retains data, layout, quick style and colors."))
            return checks
        })
    }

    private static func notes(_ options: LibraryLabOptions) throws -> LibraryLabDraft {
        let deck = try LibraryLabSupport.deck(title: "Independent rich notes")
        let original = try deck.slides[0]
        try LibraryLabSupport.text("Original notes", on: original)
        let paragraphs = (1...count(options)).map { "\(options.text) · Cue \($0)" }
        try original.setNotes(paragraphs)
        let run = try original.notesTextFrame().paragraphs[0].runs[0]
        run.bold = true
        run.fontSize = 22
        run.color = color(options)
        let before = try deck.serializedData()
        let copied = try deck.slides.duplicate(at: 0)
        copied.shapes.all.first?.textFrame?.text = "Duplicated notes"
        if options.alternative { try copied.setNotes("Replacement on copy") } else { try copied.appendNote("Copy only") }
        let source = try LibraryLabSupport.deck(title: "Notes import source")
        let sourceSlide = try source.slides[0]
        try LibraryLabSupport.text("Imported notes", on: sourceSlide)
        try sourceSlide.setNotes(["Import source", options.text])
        try sourceSlide.notesTextFrame().paragraphs[0].runs[0].italic = true
        let sourceBefore = try source.serializedData()
        let imported = try deck.slides.import(from: source, at: 0)
        try imported.appendNote("Imported only")
        try original.appendNote("Original only")
        let expectedCopy = options.alternative ? ["Replacement on copy"] : paragraphs + ["Copy only"]
        return LibraryLabDraft(deck: deck, before: before,
                               checks: [.init("Source notes unchanged", try source.serializedData() == sourceBefore, "Import and editing the imported notes did not change the source package.")],
                               extraFiles: ["notes-source.pptx": sourceBefore], verify: { reopened in
            let slides = Array(reopened.slides)
            let originalRun = try slides[0].notesTextFrame().paragraphs[0].runs[0]
            let importedRun = try slides[2].notesTextFrame().paragraphs[0].runs[0]
            return [.init("Notes remain independent", slides.map(\.notesParagraphs) == [paragraphs + ["Original only"], expectedCopy, ["Import source", options.text, "Imported only"]], "The three slides have distinct expected paragraphs."),
                    .init("Rich formatting survives", originalRun.bold && originalRun.fontSize == 22 && originalRun.color == color(options) && importedRun.italic, "Original bold/color/size and imported italic remain."),
                    .init("Duplicated rich formatting survives", try options.alternative || slides[1].notesTextFrame().paragraphs[0].runs[0].bold, "The append variant retains the copied rich run; replacement deliberately replaces it.")]
        })
    }

    private static func comments(_ options: LibraryLabOptions) throws -> LibraryLabDraft {
        let deck = try LibraryLabSupport.deck(title: "Comment editing")
        let slide = try deck.slides[0]
        let box = try slide.shapes.addTextBox(LibraryLabSupport.frame(1, 1, 10, 2))
        box.textFrame?.text = "Review 😀 \(options.text)"
        let thread = try slide.addComment("Original comment", author: "Lab Reviewer", initials: "LR")
        guard case .slide(let slideID) = thread.anchor, let shapeID = box.shapeID else {
            throw RostrumError.packageInvalid("Authored comment anchor missing")
        }
        let id = thread.id
        let timestamp = thread.createdTimestamp
        let legacy = try slide.addLegacyComment("Original legacy", author: "Legacy Reviewer", initials: "LC")
        let before = try deck.serializedData()
        try thread.setText("\(options.text)\nEdited thread")
        try thread.setAnchor(.shape(slideID: slideID, shapeID: shapeID))
        let shapeAnchorWorked = thread.anchor == .shape(slideID: slideID, shapeID: shapeID)
        let anchor = CommentAnchor.text(slideID: slideID, shapeID: shapeID, start: 7, length: 2)
        try thread.setAnchor(anchor)
        try thread.setPosition(x: .inches(2), y: .inches(1))
        for i in 1...count(options) {
            let reply = try thread.addReply("Reply \(i)", author: "Lab Editor", initials: "LE")
            try reply.setText("Edited reply \(i)")
        }
        let temporaryReply = try thread.addReply("Delete this reply", author: "Lab Editor")
        try temporaryReply.delete()
        let resolved = thread.resolve() && thread.isResolved
        let reopened = thread.reopen() && !thread.isResolved
        if options.alternative { _ = thread.resolve() }
        let deleted = try slide.addComment("Delete this thread", author: "Lab Reviewer")
        try deleted.delete()
        try legacy.setText("\(options.text) · Edited legacy")
        try legacy.setPosition(x: .inches(3), y: .inches(2))
        let temporaryLegacy = try slide.addLegacyComment("Delete this legacy", author: "Legacy Reviewer")
        try temporaryLegacy.delete()
        var checks: [LibraryLabCheck] = [
            .init("Resolve and reopen execute", resolved && reopened, "Both status transitions were observed before choosing the final status."),
            .init("Shape anchor executes", shapeAnchorWorked, "The thread first targeted the text box, then its emoji text range.")
        ]
        checks.append(try refusal("Invalid anchor refused atomically", deck: deck) { try thread.setAnchor(.shape(slideID: slideID, shapeID: Int.max)) })
        checks.append(try refusal("Nested reply refused atomically", deck: deck) { _ = try thread.replies[0].addReply("Invalid", author: "No author added") })
        return LibraryLabDraft(deck: deck, before: before, checks: checks, verify: { reopened in
            let savedSlide = try reopened.slides[0]
            let saved = savedSlide.comments.first
            let old = savedSlide.legacyComments.first
            return [.init("Edited modern thread survives", savedSlide.comments.count == 1 && saved?.text == "\(options.text)\nEdited thread" && saved?.id == id && saved?.createdTimestamp == timestamp && saved?.authorName == "Lab Reviewer", "Identity and author are preserved; the temporary thread is gone."),
                    .init("Replies and status survive", saved?.replies.map(\.text) == (1...count(options)).map { "Edited reply \($0)" } && saved?.isResolved == options.alternative, "Edited replies remain; the deleted reply is absent."),
                    .init("Text anchor and position survive", saved?.anchor == anchor && saved?.position?.x == .inches(2) && saved?.position?.y == .inches(1), "The UTF-16 range selects the emoji, with explicit slide position."),
                    .init("Legacy edit and deletion survive", savedSlide.legacyComments.count == 1 && old?.text == "\(options.text) · Edited legacy" && old?.position?.x == .inches(3) && old?.position?.y == .inches(2) && old?.authorName == "Legacy Reviewer", "Legacy text, author and position remain; the temporary legacy comment is gone.")]
        })
    }

    private static func sections(_ options: LibraryLabOptions) throws -> LibraryLabDraft {
        let deck = try LibraryLabSupport.deck(title: "Section lifecycle")
        for i in 0..<(count(options) + 2) {
            let slide = i == 0 ? try deck.slides[0] : try deck.slides.add()
            try LibraryLabSupport.text("\(options.text) · Slide \(i + 1)", on: slide)
        }
        try deck.setSections([("Opening", 0), ("Body", 2)])
        try deck.addSection("Closing", startingAtSlide: deck.slides.count - 1)
        try deck.sections[0].name = "\(options.text) · Opening"
        let before = try deck.serializedData()
        let openingID = try deck.sections[0].id
        try deck.slides.duplicate(at: 0)
        let duplicationCorrect = try deck.sections[0].slideIndices == [0, 1, 2]
        try deck.slides.add()
        let appendCorrect = try deck.sections[2].slideCount == 2
        try LibraryLabSupport.text("Appended in Closing", on: deck.slides[deck.slides.count - 1])
        try deck.slides.move(from: 0, to: 2)
        let moveCorrect = try deck.sections[0].slideIndices == [0, 1] && deck.sections[1].slideIndices.contains(2)
        try deck.slides.remove(at: 1)
        let removeCorrect = try deck.sections[0].slideCount == 1
        let sectionOrder = Array(deck.sections)
        let expectedOrder: [Section] = options.alternative ? [sectionOrder[1], sectionOrder[2], sectionOrder[0]] : [sectionOrder[2], sectionOrder[0], sectionOrder[1]]
        let expectedTexts = expectedOrder.flatMap(\.slides).map(text)
        try deck.sections.move(from: options.alternative ? 0 : 2, to: options.alternative ? 2 : 0)
        let movedCorrect = Array(deck.slides).map(text) == expectedTexts
        let namesBeforeRemove = Array(deck.sections).map(\.name)
        try deck.sections.remove(at: 1)
        let expectedMembership = deck.sections.membershipSnapshot()
        var names = namesBeforeRemove
        names.remove(at: 1)
        var checks: [LibraryLabCheck] = [
            .init("Slide membership maintained", duplicationCorrect && appendCorrect && moveCorrect && removeCorrect, "Duplicate joins original section; append joins last; move transfers ownership; remove updates membership."),
            .init("Section move carries its slides", movedCorrect, "Moving the entire section produces the independently predicted slide order."),
            .init("Original section identity stable", sectionOrder[0].id == openingID, "Slide operations preserve the section identity.")
        ]
        checks.append(try refusal("Invalid section move is atomic", deck: deck) { try deck.sections.move(from: 99, to: 0) })
        return LibraryLabDraft(deck: deck, before: before, checks: checks, verify: { reopened in
            let membership = reopened.sections.membershipSnapshot()
            let indices = membership.flatMap(\.slideIndices)
            return [.init("Section identities survive reopen", membership == expectedMembership,
                          "Section IDs, names and original slide positions agree with the final edited deck."),
                    .init("Sections survive reorder and removal", membership.map(\.name) == names && Array(reopened.slides).map(text) == expectedTexts, "Removing a section preserves slide order and transfers its membership."),
                    .init("Every slide belongs exactly once", indices == Array(0..<reopened.slides.count) && Set(indices).count == indices.count, "The remaining sections form a complete ordered partition.")]
        })
    }

    private static func slideImport(_ options: LibraryLabOptions) throws -> LibraryLabDraft {
        let source = try LibraryLabSupport.deck(title: "Import source")
        let fontData = try PlatformLabRecipes.resource("DejaVuSans", "ttf")
        let fontFamily = "DejaVu Sans"
        try source.embedFont(fontFamily, faces: FontFaces(regular: fontData))
        source.registerEmbeddedFonts()
        let sourceAdvance = source.fonts.metrics(for: fontFamily)?.advance(of: "W")
        let n = count(options)
        let style: BuiltInTableStyle = .themedStyle1Accent1
        for i in 0..<n {
            let slide = i == 0 ? try source.slides[0] : try source.slides.add(clonedFrom: source.layouts[0])
            try LibraryLabSupport.text("\(options.text) · Source \(i + 1)", on: slide)
            try slide.setBackground(.solid(color(options)))
            for run in slide.shapes.all.flatMap({ $0.textFrame?.paragraphs.flatMap(\.runs) ?? [] }) {
                run.color = Color.bestTextColor(on: color(options))
                run.fontName = fontFamily
            }
            try slide.shapes.addPicture(LibraryLabSupport.pixels, frame: LibraryLabSupport.frame(0.8, 1.1, 2, 2))
            let table = try slide.shapes.addTable(rows: 2, columns: 2, frame: LibraryLabSupport.frame(3.2, 1.1, 6, 2))
            table.applyBuiltInStyle(style)
            try table.cell(0, 0).text = "Source \(i + 1)"
            try table.cell(1, 1).text = options.text
            try slide.setNotes(["Speaker notes \(i + 1)", options.text])
            try slide.addComment("Review source \(i + 1)", author: "Source Reviewer")
            try slide.addLegacyComment("Legacy source \(i + 1)", author: "Source Archivist")
        }
        let sourceData = try source.serializedData()
        let deck = try LibraryLabSupport.deck(title: "Slide import destination")
        try LibraryLabSupport.text("Destination original", on: deck.slides[0])
        let before = try deck.serializedData()
        let singleIndex = options.alternative ? 0 : 1
        let single = try deck.slides.import(from: source, at: 0, insertAt: singleIndex)
        let imported = try deck.slides.importAll(from: source)
        try single.appendNote("Single import only")
        try single.comments[0].setText("Single import edited")
        let checks = [LibraryLabCheck("Import source unchanged", try source.serializedData() == sourceData, "Single and bulk imports plus destination edits leave the complete source package byte-identical.")]
        return LibraryLabDraft(deck: deck, before: before, checks: checks, extraFiles: ["import-source.pptx": sourceData], verify: { reopened in
            let all = Array(reopened.slides)
            let savedSingle = try reopened.slides[singleIndex]
            let bulk = Array(all.suffix(imported.count))
            let copiedSlides = [savedSingle] + bulk
            let destinationIndex = options.alternative ? 1 : 0
            let images = copiedSlides.flatMap { $0.shapes.all.compactMap { $0 as? Picture } }
            let tables = copiedSlides.flatMap { $0.shapes.all.compactMap { ($0 as? TableFrame)?.table } }
            let layouts = try copiedSlides.map { try $0.part.related(by: RelType.slideLayout, in: reopened.package) }
            let registered = reopened.registerEmbeddedFonts()
            let face = FontFaceKey(family: fontFamily)
            let fontRelationships = try reopened.package.mainDocumentPart().rels.all(ofType: RelType.font)
            return [.init("Embedded font survives repeated imports", registered == [fontFamily]
                            && reopened.fonts.data(for: face) == fontData
                            && sourceAdvance != nil && reopened.fonts.metrics(for: face)?.advance(of: "W") == sourceAdvance
                            && fontRelationships.count == 1,
                          "Single and bulk imports retain the exact embedded face once, without separately embedding it into the destination."),
                    .init("Import ordering and destination survive", all.count == n + 2 && text(all[destinationIndex]) == "Destination original" && bulk.enumerated().allSatisfy { text($0.element).contains("\(options.text) · Source \($0.offset + 1)") }, "Single import uses the selected position; bulk import preserves source order."),
                    .init("Images and table styles survive", images.count == n + 1 && images.allSatisfy { $0.imageData == LibraryLabSupport.pixels } && tables.count == n + 1 && tables.allSatisfy { $0.builtInStyle == style }, "All imported slides retain exact image bytes and the native table style."),
                    .init("Layouts and backgrounds survive", layouts.count == n + 1 && layouts.allSatisfy { $0.contentType == ContentType.slideLayout } && copiedSlides.allSatisfy { $0.solidBackground == color(options) }, "Every imported slide resolves its copied layout and selected background."),
                    .init("Notes and modern comments independent", savedSingle.notesParagraphs == ["Speaker notes 1", options.text, "Single import only"] && savedSingle.comments.first?.text == "Single import edited" && bulk.enumerated().allSatisfy { $0.element.notesParagraphs == ["Speaker notes \($0.offset + 1)", options.text] && $0.element.comments.first?.text == "Review source \($0.offset + 1)" }, "Editing the single import did not change any bulk import."),
                    .init("Legacy comments survive import", copiedSlides.allSatisfy { $0.legacyComments.count == 1 && $0.legacyComments[0].authorName == "Source Archivist" }, "Legacy comment parts and author mappings remain reachable.")]
        })
    }
}
