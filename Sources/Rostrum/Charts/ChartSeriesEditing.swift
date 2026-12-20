import Foundation

// MARK: - XY read-back (scatter and bubble)

public extension Chart {
    /// One point of an XY series. `x` and `y` are nil where the cache has a
    /// gap; `size` is nil on scatter charts — only bubble carries a size axis.
    struct XYPoint: Sendable, Equatable {
        public let x: Double?
        public let y: Double?
        public let size: Double?

        public init(x: Double?, y: Double?, size: Double? = nil) {
            self.x = x
            self.y = y
            self.size = size
        }
    }

    /// A scatter or bubble series: a name and a list of points, read from the
    /// chart caches, or stored embedded-workbook values when caches are absent.
    struct XYSeries: Sendable {
        public let name: String
        public let points: [XYPoint]
        /// The x-axis labels when the chart encodes its x values as *text*
        /// (a `c:strRef` in `c:xVal`) — legal, and what PowerPoint writes for
        /// a scatter chart built over a text column. When this is non-empty
        /// every point's `x` is nil, and these are the labels in point order.
        public let xLabels: [String]

        public init(name: String, points: [XYPoint], xLabels: [String] = []) {
            self.name = name
            self.points = points
            self.xLabels = xLabels
        }
    }

    /// True when every plot group is an XY plot. Such a chart has no category
    /// axis, so `categories` is empty and `data` is nil by design — read it
    /// through `xySeries` instead.
    var isXY: Bool {
        let plots = self.plots
        return !plots.isEmpty && plots.allSatisfy {
            $0.name == "c:scatterChart" || $0.name == "c:bubbleChart"
        }
    }

    /// The XY series across every plot group, in document order. Empty for a
    /// chart whose series carry no `c:yVal` (i.e. any category chart).
    ///
    /// Series are read independently, so a bubble chart whose series have
    /// different point counts — legal, and what a hand-edited deck often has —
    /// reads back faithfully rather than collapsing to nil the way the
    /// category-shaped `data` does.
    var xySeries: [XYSeries] {
        seriesElements.compactMap { readXYSeries(in: $0, limit: .max) }
    }

    internal func readXYSeries(in element: XML.Element, limit: Int) -> XYSeries? {
        guard let yWrapper = element.firstChild(named: "c:yVal") else { return nil }
        let name = element.firstChild(named: "c:tx").flatMap { readStrings(in: $0, limit: 1).first } ?? ""
        let xWrapper = element.firstChild(named: "c:xVal")
        // A c:xVal is a choice: numeric (the usual case) or text. Only one
        // of the two reads back, and which one it was must stay visible.
        let xValues = xWrapper.map { readNumbers(in: $0, limit: limit) } ?? []
        let xLabels = xValues.isEmpty
            ? (xWrapper.map { readStrings(in: $0, limit: limit) } ?? []) : []
        let yValues = readNumbers(in: yWrapper, limit: limit)
        let sizes = element.firstChild(named: "c:bubbleSize")
            .map { readNumbers(in: $0, limit: limit) } ?? []
        let count = max(max(xValues.count, xLabels.count), max(yValues.count, sizes.count))
        let points = (0..<count).map { index in
            XYPoint(x: index < xValues.count ? xValues[index] : nil,
                    y: index < yValues.count ? yValues[index] : nil,
                    size: index < sizes.count ? sizes[index] : nil)
        }
        return XYSeries(name: name, points: points, xLabels: xLabels)
    }
}

// MARK: - Adding and removing series

public extension Chart {
    /// Why a series could not be added or removed. Like `ReplacementProblem`,
    /// every case is decided *before* anything is written.
    enum SeriesEditProblem: Error, Equatable, CustomStringConvertible {
        /// The chart is not a plain categories × series chart — scatter,
        /// bubble, a multi-level category axis, or series of differing lengths.
        case notACategoryChart
        /// The chart plots more than one group; which group a new series
        /// belongs to, and how the workbook columns interleave, is ambiguous.
        case comboChartNotSupported(plotTypes: [String])
        /// The chart's existing structure blocks any in-place write. Carries
        /// the same diagnosis `replacementProblem(for:)` gives.
        case structureNotEditable(ReplacementProblem)
        /// The chart has no embedded Edit-Data workbook, so its series
        /// reference something Rostrum did not write and cannot renumber.
        case noEmbeddedWorkbook
        /// A series stores its data inline (`c:strLit`/`c:numLit`) instead of
        /// referencing the workbook, so the column layout an edit depends on
        /// does not exist.
        case literalDataNotSupported(index: Int)
        /// This chart type plots only its first series, so an added one would
        /// be invisible.
        case chartTypePlotsOneSeries(plotType: String)
        /// This chart type's schema fixes how many series it may hold, and the
        /// edit would take it outside that range.
        case seriesCountFixedByChartType(plotType: String, allowed: ClosedRange<Int>)
        /// The plot hides a filtered-out series in its `c:extLst`, which shares
        /// the visible series' index and column space.
        case filteredSeriesNotSupported
        /// The new series has a different number of values than the chart has
        /// categories.
        case valueCountMismatch(categories: Int, values: Int)
        /// `removeSeries(at:)` was given an index the chart does not have.
        case seriesIndexOutOfRange(index: Int, count: Int)
        /// Removing this series would leave the chart with none.
        case wouldLeaveNoSeries
        /// The chart would exceed the number of series a workbook column
        /// layout can address.
        case tooManySeries(limit: Int)
        /// A supplied value is NaN or infinite and cannot be written to XML.
        case nonFiniteValue

        public var description: String {
            switch self {
            case .notACategoryChart:
                return "this chart is not a categories × series chart, so a series cannot "
                    + "be added or removed by category values"
            case .comboChartNotSupported(let plotTypes):
                return "this chart plots \(plotTypes.joined(separator: " + ")); which group a "
                    + "series belongs to is ambiguous, so Rostrum refuses to guess"
            case .structureNotEditable(let problem):
                return "the chart cannot be edited in place: \(problem)"
            case .noEmbeddedWorkbook:
                return "the chart has no embedded Edit-Data workbook; its series reference "
                    + "data Rostrum did not write and must not renumber"
            case .literalDataNotSupported(let index):
                return "series \(index) stores its data inline rather than referencing the "
                    + "workbook, so there are no columns to renumber"
            case .chartTypePlotsOneSeries(let plotType):
                return "a \(plotType) plots only its first series, so an added one would "
                    + "never be drawn"
            case .seriesCountFixedByChartType(let plotType, let allowed):
                return "a \(plotType) must hold between \(allowed.lowerBound) and "
                    + "\(allowed.upperBound) series; this edit would take it outside that range"
            case .filteredSeriesNotSupported:
                return "this chart hides a filtered-out series in its extension list, which "
                    + "still owns an index and a workbook column; editing the series list "
                    + "would overwrite it"
            case .valueCountMismatch(let categories, let values):
                return "the chart has \(categories) categories but the new series has "
                    + "\(values) values"
            case .seriesIndexOutOfRange(let index, let count):
                return "series \(index) does not exist; the chart has \(count)"
            case .wouldLeaveNoSeries:
                return "removing the last series would leave the chart with nothing to plot; "
                    + "delete the chart shape instead"
            case .tooManySeries(let limit):
                return "a chart can hold at most \(limit) series"
            case .nonFiniteValue:
                return "series values must be finite numbers; NaN and infinity cannot be plotted"
            }
        }
    }

    /// Check whether a series of `values` can be appended. Returns nil when it
    /// can. `name` is accepted for symmetry with `addSeries` and never itself
    /// a reason to refuse.
    func addSeriesProblem(name: String, values: [Double?]) -> SeriesEditProblem? {
        switch editableState() {
        case .blocked(let problem):
            return problem
        case .ok(let plot, let data):
            return Self.additionProblem(to: plot, data: data, values: values)
        }
    }

    /// Check whether the series at `index` can be removed. Returns nil when it
    /// can.
    func removeSeriesProblem(at index: Int) -> SeriesEditProblem? {
        switch editableState() {
        case .blocked(let problem):
            return problem
        case .ok(let plot, _):
            return Self.removalProblem(from: plot, at: index)
        }
    }

    /// Append a series to the chart, keeping every existing series exactly as
    /// it is.
    ///
    /// The new `c:ser` is cloned from the last existing one so it inherits the
    /// per-kind children its siblings have (`c:marker`, `c:smooth`,
    /// `c:invertIfNegative`, and any series-level `c:dLbls` settings), then
    /// four things are replaced: its index, its name, its values, and the
    /// workbook columns its formulas name. Identity-carrying formatting is
    /// *not* inherited: `c:spPr` (the sibling's explicit color) — including
    /// the nested one inside `c:marker` and `c:dLbls`, where PowerPoint also
    /// stores it — `c:dPt` and the per-point `c:dLbl` entries (point
    /// overrides), `c:trendline` and `c:errBars` (per-series analysis, not
    /// series structure), and `c:extLst` (which carries a unique series id
    /// that must not be duplicated). PowerPoint colors the new series from the
    /// theme the way it does when you add one by hand.
    ///
    /// A template with no `c:tx` at all — a chart built over a range with no
    /// header row — gets one synthesized, so `name` is never silently dropped.
    ///
    /// The embedded workbook is rewritten so Edit Data shows the new column.
    ///
    /// - Throws: `SeriesEditProblem` when the chart's structure cannot take a
    ///   series without Rostrum having to guess. Nothing is written in that
    ///   case.
    func addSeries(name: String, values: [Double?]) throws {
        try requireFiniteChartNumbers(
            values.lazy.compactMap { $0 }, in: "series \"\(name)\"")
        let plot: XML.Element
        let current: ChartData
        switch editableState() {
        case .blocked(let problem): throw problem
        case .ok(let element, let data):
            plot = element
            current = data
        }
        if let problem = Self.additionProblem(to: plot, data: current, values: values) {
            throw problem
        }

        let existing = plot.children(named: "c:ser")
        // additionProblem proved the chart has at least one series to clone.
        guard let template = existing.last else { throw SeriesEditProblem.notACategoryChart }
        let element = template.deepCopy()
        Self.stripIdentity(from: element)

        let index = existing.count
        let column = seriesColumn(index)
        let nextIdx = Self.nextUnusedSeriesNumber(in: existing, childName: "c:idx")
        let nextOrder = Self.nextUnusedSeriesNumber(in: existing, childName: "c:order")
        element.firstChild(named: "c:idx")?[attribute: "val"] = String(nextIdx)
        element.firstChild(named: "c:order")?[attribute: "val"] = String(nextOrder)
        Self.retarget(element, at: index, lastRow: current.categories.count + 1)
        if let tx = element.firstChild(named: "c:tx") {
            Self.setStrings([name], in: tx)
        } else {
            // c:tx is optional, and a chart built over a headerless range has
            // none. Writing the name into the workbook while the chart never
            // gains it would label the series "Series N" in PowerPoint and
            // disagree with Edit Data.
            element.insertChild(Self.seriesName(name, column: column),
                                beforeAnyOf: Self.childrenAfterSeriesName)
        }
        if let val = element.firstChild(named: "c:val") { Self.setNumbers(values, in: val) }

        // A c:ser run is contiguous and precedes the plot's own children
        // (c:dLbls, c:gapWidth, c:axId …), so "after the last one" is the only
        // schema-correct place for it.
        if let last = plot.children.lastIndex(where: {
            if case .element(let e) = $0 { return e.name == "c:ser" }
            return false
        }) {
            plot.children.insert(.element(element), at: last + 1)
        } else {
            plot.appendElement(element)
        }
        part.markDirty()

        let updated = ChartData(categories: current.categories,
                                series: current.series
                                    + [ChartData.Series(name: name, values: values)])
        workbookPart?.replaceBlob(try ChartWorkbook.make(data: updated))
    }

    /// Append a series with no gaps.
    func addSeries(name: String, values: [Double]) throws {
        try addSeries(name: name, values: values.map { Optional($0) })
    }

    /// Remove the series at `index`, renumbering the survivors.
    ///
    /// Each surviving series keeps its own formatting but has its `c:idx`,
    /// `c:order` and workbook formulas rewritten to its new position, and the
    /// embedded workbook is rewritten without the removed column. On the chart
    /// types whose legend lists series, any `c:legendEntry` referring to the
    /// removed series is dropped and the later entries shifted down.
    ///
    /// - Throws: `SeriesEditProblem`, including when this is the chart's last
    ///   series — an empty chart is a shape to delete, not a chart to write.
    ///   Nothing is written when it throws.
    func removeSeries(at index: Int) throws {
        let plot: XML.Element
        let current: ChartData
        switch editableState() {
        case .blocked(let problem): throw problem
        case .ok(let element, let data):
            plot = element
            current = data
        }
        if let problem = Self.removalProblem(from: plot, at: index) { throw problem }

        let seriesBefore = plot.children(named: "c:ser")
        let originalIndices = seriesBefore.map {
            $0.firstChild(named: "c:idx")?[attribute: "val"].flatMap(UInt32.init)
        }
        let removedIdx = originalIndices[index]
        var survivingMap: [UInt32: Int] = [:]
        var nextPosition = 0
        for (position, oldIdx) in originalIndices.enumerated() where position != index {
            if let oldIdx {
                survivingMap[oldIdx] = nextPosition
            }
            nextPosition += 1
        }

        let removedSeries = seriesBefore[index]
        let removedCat = removedSeries.firstChild(named: "c:cat")
        let removedHasReadableCategories = removedCat.map { !readStrings(in: $0).isEmpty } ?? false
        plot.removeChild(removedSeries)
        let survivors = plot.children(named: "c:ser")
        if removedHasReadableCategories, let removedCat, let firstSurvivor = survivors.first {
            if let existingCat = firstSurvivor.firstChild(named: "c:cat") {
                if readStrings(in: existingCat).isEmpty {
                    Self.setStrings(current.categories, in: existingCat)
                }
            } else {
                firstSurvivor.insertChild(removedCat.deepCopy(),
                                          beforeAnyOf: Self.childrenAfterCategories)
            }
        }
        let lastRow = current.categories.count + 1
        for (position, element) in survivors.enumerated() {
            element.firstChild(named: "c:idx")?[attribute: "val"] = String(position)
            element.firstChild(named: "c:order")?[attribute: "val"] = String(position)
            Self.retarget(element, at: position, lastRow: lastRow)
        }
        remapLegendEntries(removing: removedIdx, remapping: survivingMap, in: plot)
        part.markDirty()

        var series = current.series
        series.remove(at: index)
        workbookPart?.replaceBlob(
            try ChartWorkbook.make(data: ChartData(categories: current.categories, series: series)))
    }
}

// MARK: - Eligibility

extension Chart {
    /// A chart that can take a structural edit, or the reason it cannot.
    enum EditableState {
        case ok(plot: XML.Element, data: ChartData)
        case blocked(SeriesEditProblem)
    }

    /// Chart types that draw their first series and ignore the rest.
    private static let singleSeriesPlots: Set<String> = [
        "c:pieChart", "c:pie3DChart", "c:ofPieChart",
    ]

    /// Chart types whose legend enumerates *data points* rather than series,
    /// so a `c:legendEntry` index there names a category and must not be
    /// shifted when a series goes away. Doughnut belongs here even though it
    /// draws one ring per series — its legend still lists the categories.
    private static let pointLegendPlots: Set<String> = [
        "c:pieChart", "c:pie3DChart", "c:ofPieChart", "c:doughnutChart",
    ]

    /// Chart types whose schema fixes how many series they may hold. Stock is
    /// the only one: CT_StockChart declares `ser` with `minOccurs="3"
    /// maxOccurs="4"` (high-low-close and open-high-low-close), where every
    /// other plot type allows any number. Pushing one outside that range
    /// produces a part PowerPoint offers to repair.
    private static let seriesCountBounds: [String: ClosedRange<Int>] = [
        "c:stockChart": 3...4,
    ]

    /// Everything a structural edit needs to be safe, checked once.
    ///
    /// The core test is deliberately the strictest one available: a chart is
    /// editable only if it could accept *its own data* back through
    /// `replaceData`. That single question covers writable caches, a text
    /// category axis, readable series, and — crucially — that the chart's
    /// formulas describe the workbook layout Rostrum rewrites, because after
    /// an add or a remove the workbook must still agree with them.
    func editableState() -> EditableState {
        let plots = self.plots
        guard plots.count <= 1 else {
            return .blocked(.comboChartNotSupported(plotTypes: plotTypes))
        }
        guard let plot = plots.first, let current = data else {
            return .blocked(.notACategoryChart)
        }
        if let problem = replacementProblem(for: current) {
            return .blocked(.structureNotEditable(problem))
        }
        guard workbookPart != nil else { return .blocked(.noEmbeddedWorkbook) }
        if Self.hasFilteredSeries(plot) { return .blocked(.filteredSeriesNotSupported) }

        for (index, element) in plot.children(named: "c:ser").enumerated() {
            // Renumbering writes c:idx/c:order; a series without them is not
            // something we can reposition.
            for required in ["c:idx", "c:order"] where element.firstChild(named: required) == nil {
                return .blocked(.structureNotEditable(
                    .seriesNotWritable(index: index, missing: required)))
            }
            // Renumbering also rewrites formulas. Literal caches have none, so
            // their column layout is not ours to shift.
            for wrapper in ["c:tx", "c:cat", "c:val"] {
                guard let child = element.firstChild(named: wrapper) else { continue }
                if Chart.formula(in: child) == nil {
                    return .blocked(.literalDataNotSupported(index: index))
                }
            }
        }
        return .ok(plot: plot, data: current)
    }

    private static func additionProblem(
        to plot: XML.Element, data: ChartData, values: [Double?]
    ) -> SeriesEditProblem? {
        if singleSeriesPlots.contains(plot.name) {
            return .chartTypePlotsOneSeries(plotType: String(plot.name.dropFirst(2)))
        }
        let count = plot.children(named: "c:ser").count
        guard count > 0 else { return .notACategoryChart }
        guard count < 255 else { return .tooManySeries(limit: 255) }
        if let bounds = seriesCountBounds[plot.name], !bounds.contains(count + 1) {
            return .seriesCountFixedByChartType(
                plotType: String(plot.name.dropFirst(2)), allowed: bounds)
        }
        if values.contains(where: { $0.map { !$0.isFinite } ?? false }) {
            return .nonFiniteValue
        }
        guard values.count == data.categories.count else {
            return .valueCountMismatch(categories: data.categories.count, values: values.count)
        }
        return nil
    }

    private static func removalProblem(
        from plot: XML.Element, at index: Int
    ) -> SeriesEditProblem? {
        let count = plot.children(named: "c:ser").count
        guard index >= 0, index < count else {
            return .seriesIndexOutOfRange(index: index, count: count)
        }
        guard count > 1 else { return .wouldLeaveNoSeries }
        if let bounds = seriesCountBounds[plot.name], !bounds.contains(count - 1) {
            return .seriesCountFixedByChartType(
                plotType: String(plot.name.dropFirst(2)), allowed: bounds)
        }
        return nil
    }

    /// True when the plot hides a series in its `c:extLst`. PowerPoint 2013+
    /// does not delete a filtered-out series: it moves it into a
    /// `c15:filteredBarSeries`-style wrapper whose `c15:ser` keeps its original
    /// index and workbook column, ready to come back when the filter clears.
    /// Rostrum does not model that index space, and an added series that
    /// happened to claim a hidden one's column would rewrite its numbers — so
    /// the edit is refused instead.
    private static func hasFilteredSeries(_ plot: XML.Element) -> Bool {
        guard let extensions = plot.firstChild(named: "c:extLst") else { return false }
        func search(_ element: XML.Element) -> Bool {
            if element.name == "c15:ser" { return true }
            if element.name.hasPrefix("c15:filtered"), element.name.hasSuffix("Series") {
                return true
            }
            return element.childElements.contains(where: search)
        }
        return extensions.childElements.contains(where: search)
    }

    /// Everything on a cloned `c:ser` that belongs to the series it was copied
    /// from rather than to the *kind* of series it is. `removeChildren` is
    /// shallow by design, and explicit color hides one level down: both
    /// `CT_Marker` and `CT_DLbls` carry their own `c:spPr`, which is where
    /// PowerPoint stores a marker's color on line and radar charts.
    private static func stripIdentity(from element: XML.Element) {
        for name in ["c:spPr", "c:dPt", "c:trendline", "c:errBars", "c:extLst"] {
            element.removeChildren(named: name)
        }
        element.firstChild(named: "c:marker")?.removeChildren(named: "c:spPr")
        if let labels = element.firstChild(named: "c:dLbls") {
            labels.removeChildren(named: "c:dLbl")
            labels.removeChildren(named: "c:spPr")
        }
    }

    /// Everything `CT_*Ser` allows after `c:tx`, so a synthesized name lands in
    /// its schema position (right after `c:idx`/`c:order`) whatever kind of
    /// series it is being added to.
    private static let childrenAfterSeriesName = [
        "c:spPr", "c:invertIfNegative", "c:pictureOptions", "c:marker", "c:explosion",
        "c:dPt", "c:dLbls", "c:trendline", "c:errBars", "c:cat", "c:xVal", "c:val",
        "c:yVal", "c:smooth", "c:shape", "c:bubbleSize", "c:bubble3D", "c:extLst",
    ]

    /// Everything `CT_*Ser` allows after `c:cat`, so a category reference
    /// transferred from a removed series lands in its schema position.
    private static let childrenAfterCategories = [
        "c:val", "c:yVal", "c:smooth", "c:shape", "c:bubbleSize", "c:bubble3D", "c:extLst",
    ]

    /// A `c:tx` naming the series and pointing at row 1 of its column, in the
    /// reference form every other series in a Rostrum-layout chart uses.
    private static func seriesName(_ name: String, column: String) -> XML.Element {
        let tx = XML.Element("c:tx")
        let ref = XML.Element("c:strRef")
        let formula = XML.Element("c:f")
        formula.children = [.text("Sheet1!$\(column)$1")]
        ref.appendElement(formula)
        let cache = XML.Element("c:strCache")
        cache.appendElement(XML.Element("c:ptCount", attributes: [("val", "1")]))
        let point = XML.Element("c:pt", attributes: [("idx", "0")])
        let value = XML.Element("c:v")
        value.children = [.text(name)]
        point.appendElement(value)
        cache.appendElement(point)
        ref.appendElement(cache)
        tx.appendElement(ref)
        return tx
    }

    /// Point a series' formulas at the workbook columns for `index`. The
    /// category range is shared by every series and never moves.
    private static func retarget(_ element: XML.Element, at index: Int, lastRow: Int) {
        let column = seriesColumn(index)
        if let tx = element.firstChild(named: "c:tx") {
            setFormula("Sheet1!$\(column)$1", in: tx)
        }
        if let val = element.firstChild(named: "c:val") {
            setFormula("Sheet1!$\(column)$2:$\(column)$\(lastRow)", in: val)
        }
    }

    private static func nextUnusedSeriesNumber(in series: [XML.Element], childName: String) -> UInt32 {
        var used: Set<UInt32> = []
        var highest: UInt32?
        for element in series {
            if let raw = element.firstChild(named: childName)?[attribute: "val"],
               let value = UInt32(raw) {
                used.insert(value)
                highest = highest.map { max($0, value) } ?? value
            }
        }
        if let highest, highest < UInt32.max {
            return highest + 1
        }
        var candidate: UInt32 = 0
        while used.contains(candidate) && candidate < UInt32.max {
            candidate += 1
        }
        return candidate
    }

    /// On most chart types a `c:legendEntry` addresses a series by its `c:idx`,
    /// so removal drops entries matching the removed `c:idx` and remaps each
    /// surviving `c:idx` to its renumbered position.
    ///
    /// On the pie family (including doughnut) the legend enumerates the
    /// *categories* instead, and removing a series changes none of them; there
    /// the entries are left exactly as they are.
    private func remapLegendEntries(removing removedIdx: UInt32?, remapping map: [UInt32: Int], in plot: XML.Element) {
        guard !Self.pointLegendPlots.contains(plot.name) else { return }
        guard let legend = root?.firstChild(named: "c:chart")?
            .firstChild(named: "c:legend") else { return }
        for entry in legend.children(named: "c:legendEntry") {
            guard let idx = entry.firstChild(named: "c:idx"),
                  let value = idx[attribute: "val"].flatMap({ UInt32($0) }) else { continue }
            if value == removedIdx {
                legend.removeChild(entry)
            } else if let newPosition = map[value] {
                idx[attribute: "val"] = String(newPosition)
            }
        }
    }
}
