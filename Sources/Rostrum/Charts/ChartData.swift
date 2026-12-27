import Foundation

/// Categories × series data for a chart. `nil` values are gaps (the point is
/// omitted from the cache but keeps its index, python-pptx semantics).
public struct ChartData: Sendable {
    public struct Series: Sendable {
        public var name: String
        public var values: [Double?]

        public init(name: String, values: [Double?]) {
            self.name = name
            self.values = values
        }

        public init(name: String, values: [Double]) {
            self.name = name
            self.values = values.map { $0 }
        }
    }

    public var categories: [String]
    public var series: [Series]

    public init(categories: [String], series: [Series]) {
        precondition(!categories.isEmpty, "chart needs at least one category")
        precondition(!series.isEmpty, "chart needs at least one series")
        precondition(series.count <= 255, "too many series")
        for s in series {
            precondition(s.values.count == categories.count,
                         "series \"\(s.name)\" has \(s.values.count) values for \(categories.count) categories")
        }
        self.categories = categories
        self.series = series
    }

    /// Single-series convenience.
    public init(categories: [String], name: String = "Series 1", values: [Double]) {
        self.init(categories: categories, series: [Series(name: name, values: values)])
    }
}

public enum ChartKind: Sendable, CaseIterable {
    /// Clustered column chart.
    case barClustered
    /// Stacked column chart.
    case barStacked
    /// 100%-stacked column chart.
    case barPercentStacked
    /// Line chart, no markers.
    case line
    /// Area chart.
    case area
    /// Pie chart (first series only).
    case pie
    /// Doughnut chart (first series only).
    case doughnut
    /// Radar (spider) chart with a line per series and a marker per point.
    case radar
    /// Radar chart with each series' area filled.
    case radarFilled
}

/// Categories × series data for a bubble chart: each point carries an x, a y
/// and a size. The size axis is what distinguishes it from scatter.
public struct BubbleChartData: Sendable {
    /// Which geometric quantity is proportional to the stored size.
    public enum SizeMode: String, Sendable {
        case area
        case width = "w"
    }

    public struct Point: Sendable {
        public var x: Double
        public var y: Double
        public var size: Double

        public init(x: Double, y: Double, size: Double) {
            self.x = x
            self.y = y
            self.size = size
        }
    }

    public struct Series: Sendable {
        public var name: String
        public var points: [Point]

        public init(name: String, points: [Point]) {
            self.name = name
            self.points = points
        }
    }

    public var series: [Series]
    /// PowerPoint uses area unless width is explicitly requested.
    public var sizeMode: SizeMode = .area

    public init(series: [Series]) {
        precondition(!series.isEmpty, "bubble chart needs at least one series")
        precondition(series.count <= 255, "too many bubble series")
        self.series = series
    }

    public init(name: String = "Series 1", points: [Point]) {
        self.init(series: [Series(name: name, points: points)])
    }
}

/// Legend placement (`c:legendPos`). Absence of a legend is `nil`.
public enum LegendPosition: String, Sendable {
    case bottom = "b", topRight = "tr", left = "l", right = "r", top = "t"
}

/// Data-label controls (`c:dLbls`). All flags default off.
public struct DataLabelOptions: Sendable {
    public var showValue: Bool
    public var showCategory: Bool
    public var showSeriesName: Bool
    /// Only renders on pie/doughnut.
    public var showPercent: Bool
    /// Number format (e.g. "0.0%", "#,##0"); nil inherits the workbook format.
    public var numberFormat: String?
    /// Label position token (ctr/outEnd/inEnd/bestFit/…); nil = chart default.
    /// Only emit a value valid for the chart kind, or PowerPoint repairs.
    public var position: String?

    public init(showValue: Bool = false, showCategory: Bool = false,
                showSeriesName: Bool = false, showPercent: Bool = false,
                numberFormat: String? = nil, position: String? = nil) {
        self.showValue = showValue
        self.showCategory = showCategory
        self.showSeriesName = showSeriesName
        self.showPercent = showPercent
        self.numberFormat = numberFormat
        self.position = position
    }
}

/// Value-axis controls.
public struct AxisOptions: Sendable {
    public var min: Double?
    public var max: Double?
    public var majorUnit: Double?
    public var numberFormat: String?
    public var title: String?
    /// Hide the axis entirely (`c:delete`). A chart that labels every point
    /// does not also need a scale to read them against.
    public var hidden: Bool
    /// Override the plot's default gridlines. nil keeps the chart kind's own
    /// choice.
    public var gridlines: Bool?

    public init(min: Double? = nil, max: Double? = nil, majorUnit: Double? = nil,
                numberFormat: String? = nil, title: String? = nil,
                hidden: Bool = false, gridlines: Bool? = nil) {
        self.min = min
        self.max = max
        self.majorUnit = majorUnit
        self.numberFormat = numberFormat
        self.title = title
        self.hidden = hidden
        self.gridlines = gridlines
    }
}

/// Typography for a chart's own text — axis labels, legend and data labels.
/// Charts otherwise render at a flat 14pt in whatever the theme supplies,
/// which is the main reason a generated chart reads as bolted-on rather than
/// designed.
public struct ChartTextStyle: Sendable {
    public var font: String?
    public var color: Color?
    public var sizePt: Double

    public init(font: String? = nil, color: Color? = nil, sizePt: Double = 14) {
        self.font = font
        self.color = color
        self.sizePt = sizePt
    }
}

/// Optional presentation controls for a chart. Defaults reproduce the prior
/// behaviour (auto title from the series name, legend only on multi-series
/// line charts).
public struct ChartOptions: Sendable {
    public var title: String?
    public var legend: LegendPosition?
    public var dataLabels: DataLabelOptions?
    public var valueAxis: AxisOptions
    /// Titles the category axis, or the horizontal axis of a scatter or bubble
    /// chart. Pie and doughnut charts have no axes and ignore it.
    public var categoryAxisTitle: String?
    /// The right-hand value axis of a combo chart. Ignored by every other
    /// chart kind, and by a combo with no `.secondary` group.
    public var secondaryValueAxis: AxisOptions
    /// Typography for every piece of text the chart draws itself.
    public var text: ChartTextStyle?

    public init(title: String? = nil, legend: LegendPosition? = nil,
                dataLabels: DataLabelOptions? = nil, valueAxis: AxisOptions = AxisOptions(),
                categoryAxisTitle: String? = nil,
                secondaryValueAxis: AxisOptions = AxisOptions(),
                text: ChartTextStyle? = nil) {
        self.title = title
        self.legend = legend
        self.dataLabels = dataLabels
        self.valueAxis = valueAxis
        self.categoryAxisTitle = categoryAxisTitle
        self.secondaryValueAxis = secondaryValueAxis
        self.text = text
    }
}

/// XY (scatter) data: each series is a set of (x, y) points; scatter has no
/// shared categories.
public struct XYChartData: Sendable {
    public struct Series: Sendable {
        public var name: String
        public var points: [(x: Double, y: Double)]
        public init(name: String, points: [(x: Double, y: Double)]) {
            self.name = name
            self.points = points
        }
    }
    public var series: [Series]
    public init(series: [Series]) {
        precondition(!series.isEmpty, "scatter chart needs at least one series")
        // Scatter uses two columns per series; seriesColumn now spans multi-
        // letter Excel columns, so the practical bound is just sanity.
        precondition(series.count <= 255, "too many scatter series")
        self.series = series
    }
    public init(name: String = "Series 1", points: [(x: Double, y: Double)]) {
        self.init(series: [Series(name: name, points: points)])
    }
}

/// `nan`/`inf` serialize as invalid `xsd:double` in `c:v`/`c:min`/`c:max`,
/// and PowerPoint answers an invalid double with a repair prompt — the one
/// outcome this library refuses to risk. Checked at every write boundary
/// (`addChart` and friends, `replaceData`, `addSeries`), so by the time a
/// number reaches `chartNumber` it is already real.
func requireFiniteChartNumbers<S: Sequence>(_ values: S, in context: String) throws
where S.Element == Double {
    for value in values where !value.isFinite {
        throw RostrumError.packageInvalid(
            "\(context) contains a non-finite value (\(value)); a chart can only plot real numbers")
    }
}

extension ChartData {
    func requireFiniteValues() throws {
        for s in series {
            // `nil` is a gap — legal, and omitted from the cache entirely.
            try requireFiniteChartNumbers(
                s.values.lazy.compactMap { $0 }, in: "series \"\(s.name)\"")
        }
    }
}

extension XYChartData {
    func requireFiniteValues() throws {
        for s in series {
            try requireFiniteChartNumbers(
                s.points.lazy.flatMap { [$0.x, $0.y] }, in: "series \"\(s.name)\"")
        }
    }
}

extension BubbleChartData {
    func requireFiniteValues() throws {
        for s in series {
            try requireFiniteChartNumbers(
                s.points.lazy.flatMap { [$0.x, $0.y, $0.size] }, in: "series \"\(s.name)\"")
        }
    }
}

extension AxisOptions {
    func requireFiniteBounds(axis: String) throws {
        try requireFiniteChartNumbers(
            [min, max, majorUnit].compactMap { $0 }, in: "the \(axis) axis options")
        if let majorUnit, majorUnit <= 0 {
            throw RostrumError.packageInvalid(
                "the \(axis) axis majorUnit (\(majorUnit)) must be positive")
        }
        if let min, let max, min >= max {
            throw RostrumError.packageInvalid(
                "the \(axis) axis min (\(min)) must be less than max (\(max))")
        }
    }
}

extension ChartOptions {
    func requireFiniteAxes() throws {
        try valueAxis.requireFiniteBounds(axis: "value")
        try secondaryValueAxis.requireFiniteBounds(axis: "secondary value")
        if let sizePt = text?.sizePt {
            try requireFiniteChartNumbers([sizePt], in: "chart text style sizePt")
        }
    }
}

private let chartNumberLocale = Locale(identifier: "en_US_POSIX")

/// Invariant-locale minimal decimal formatting for c:v values ("19.2", "42").
func chartNumber(_ value: Double) -> String {
    if value == 0 { return "0" }
    if value == value.rounded(), abs(value) < 9_007_199_254_740_992 {
        return String(Int64(value))
    }
    return String(format: "%.15g", locale: chartNumberLocale, value)
}

/// Spreadsheet column letter for series index 0 → "B", 1 → "C", … 24 → "Z",
/// 25 → "AA", … — proper multi-letter Excel columns (column A holds the
/// categories/x-values). A single-letter `65 + index` would overflow past "Z"
/// into invalid columns like "[" for scatter charts, which pack two columns
/// per series and so reach index 25+ well before 24 series.
func seriesColumn(_ index: Int) -> String {
    var column = index + 1  // 0-based spreadsheet column: A=0, B=1, …
    var letters = ""
    repeat {
        letters = String(UnicodeScalar(UInt8(65 + column % 26))) + letters
        column = column / 26 - 1
    } while column >= 0
    return letters
}
