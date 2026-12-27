import Foundation
import Rostrum

/// Alt text for the graphics Lectern draws, written from the same data the
/// slide shows. A screen reader otherwise announces a chart or a SmartArt
/// diagram only as "graphic", and PowerPoint's accessibility checker flags it.
enum GraphicDescription {
    /// Reading out every value suits a small chart and buries a large one.
    private static let spokenValues = 24
    private static let spokenSeries = 8

    static func chart(_ kind: ChartKind, _ chart: IRChart) -> String {
        // Pie and doughnut charts draw only their first series.
        let drawn = kind == .pie || kind == .doughnut ? Array(chart.series.prefix(1)) : chart.series
        let categories = chart.categories.map(spoken)
        let named = drawn.prefix(spokenSeries).enumerated().map { index, series in
            (name: spoken(series.name).isEmpty ? "Series \(index + 1)" : spoken(series.name), values: series.values)
        }
        var sentences = [name(of: kind)]
        if categories.count * drawn.count <= spokenValues {
            sentences += named.map { series in
                series.name + ": " + zip(categories, series.values).map { "\($0) \(number($1))" }.joined(separator: ", ")
            }
        } else {
            sentences.append("\(categories.count) categories, from \(categories.first ?? "") to \(categories.last ?? "")")
            sentences += named.map { series in
                "\(series.name) ranges from \(number(series.values.min() ?? 0)) to \(number(series.values.max() ?? 0))"
            }
        }
        if drawn.count > spokenSeries { sentences.append("\(drawn.count - spokenSeries) more series") }
        return sentences.joined(separator: ". ") + "."
    }

    static func smartArt(_ layout: SmartArt.Layout, _ items: [String]) -> String {
        let shown = items.prefix(SlideCapacity.smartArt).map(spoken)
        let lead = switch layout {
        case .process: "Process diagram, \(shown.count) steps"
        case .cycle: "Cycle diagram, \(shown.count) steps"
        case .pyramid: "Pyramid diagram, \(shown.count) levels"
        case .blockList: "List diagram, \(shown.count) items"
        }
        return lead + ": " + shown.joined(separator: ", ") + "."
    }

    private static func name(of kind: ChartKind) -> String {
        switch kind {
        case .barClustered: "Column chart"
        case .barStacked: "Stacked column chart"
        case .barPercentStacked: "100% stacked column chart"
        case .line: "Line chart"
        case .area: "Area chart"
        case .pie: "Pie chart"
        case .doughnut: "Doughnut chart"
        case .radar, .radarFilled: "Radar chart"
        }
    }

    /// One line, without the breaks a label may carry for layout.
    private static func spoken(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The same rule Rostrum uses to store a value (`chartNumber`), so a
    /// listener hears the number on the slide: 0.1 + 0.2 is "0.3".
    private static func number(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 9_007_199_254_740_992 { return String(Int64(value)) }
        return String(format: "%.15g", locale: Locale(identifier: "en_US_POSIX"), value)
    }
}
