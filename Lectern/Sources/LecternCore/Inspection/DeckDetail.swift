import Foundation
import Rostrum

/// The deeper reading of a deck: who wrote it, what type it is, which fonts it
/// leans on, how its masters are built, and what its charts actually plot.
///
/// `DeckInspection` answers "what is in this file"; these answer "and what is
/// it made of". They are plain values for the same reason `SlideDigest` is —
/// LecternCore is the app's entire API surface, so nothing below it crosses.

// MARK: - Document properties

public struct DeckPropertyInspection: Sendable, Equatable {
    public let title: String?
    public let author: String?
    public let subject: String?
    public let comments: String?
    public let keywords: String?
    public let category: String?
    public let company: String?
    public let application: String?
    public let created: Date?
    public let modified: Date?

    /// Nothing worth showing a person — every field a deck could name itself
    /// with came back empty.
    public var isEmpty: Bool {
        title == nil && author == nil && subject == nil && comments == nil
            && keywords == nil && category == nil && company == nil
            && application == nil && created == nil && modified == nil
    }
}

// MARK: - Masters

public struct MasterInspection: Sendable, Equatable, Identifiable {
    public let index: Int
    public let name: String
    public let layoutNames: [String]
    public let majorFont: String?
    public let minorFont: String?

    public var id: Int { index }
}

// MARK: - Sections

public struct SectionInspection: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let slideIndices: [Int]

    public var slideCount: Int { slideIndices.count }
}

// MARK: - Comments

public struct CommentInspection: Sendable, Equatable, Identifiable {
    public let index: Int
    public let author: String
    public let text: String
    public let replyCount: Int
    public let resolved: Bool
    /// Modern threads and legacy comments coexist in imported presentations.
    public let kind: String
    public let replies: [CommentReplyInspection]

    public var id: Int { index }
}

public struct CommentReplyInspection: Sendable, Equatable, Identifiable {
    public let index: Int
    public let author: String
    public let text: String
    public var id: Int { index }
}

public struct TableInspection: Sendable, Equatable, Identifiable {
    public let index: Int
    public let rows: [[String]]
    public var id: Int { index }
    public let columnCount: Int

    public init(index: Int, rows: [[String]]) {
        self.index = index
        self.rows = rows
        columnCount = rows.reduce(0) { max($0, $1.count) }
    }
}

// MARK: - Charts

public struct ChartInspection: Sendable, Equatable, Identifiable {
    public let index: Int
    public let slideIndex: Int
    public let title: String
    public let plotTypes: [String]
    public let categories: [String]
    public let series: [ChartSeriesInspection]
    /// Whether Lectern could write new numbers back into this chart.
    public let canReplaceData: Bool
    public let replacementProblem: String?

    public var id: Int { index }
}

public struct ChartSeriesInspection: Sendable, Equatable, Identifiable {
    public let index: Int
    public let name: String
    public let values: [Double?]

    public var id: Int { index }
}

// MARK: - Errors

/// Why a deck could not be inspected at all.
///
/// Distinct from a *finding*: a finding is a fact about a file that opened,
/// while these mean there was nothing to read.
public enum DeckInspectionError: Error, Sendable, Equatable, CustomStringConvertible {
    case emptyFile
    case cannotOpen(String)

    public var description: String {
        switch self {
        case .emptyFile:
            "The selected file is empty."
        case .cannotOpen(let message):
            "Rostrum could not open this PowerPoint file: \(message)"
        }
    }
}

// MARK: - Extraction

/// The single walk over an opened deck that produces everything
/// `DeckInspection` reports beyond its part counts.
///
/// One pass, because a sixty-slide deck with photographic media is seconds of
/// work and there is no reason to pay for it more than once.
enum DeckDetailExtractor {
    struct Result {
        var slideDetails: [Int: SlideDetail] = [:]
        var charts: [ChartInspection] = []
        var explicitFonts: Set<String> = []
        var issues: [String] = []
    }

    /// The per-slide facts that come from the slide itself rather than from
    /// Rostrum's outline.
    struct SlideDetail {
        var hasNotesPage: Bool
        var layoutName: String
        var masterName: String
        var shapeCounts: [String: Int]
        var comments: [CommentInspection]
        var tables: [TableInspection]
        var mediaCount: Int
        var chartIndices: [Int]
    }

    static func walk(_ presentation: Presentation) -> Result {
        walkCore(presentation, enforceBudget: false, checkCancellation: {}, onBudgetExceeded: {})
    }

    static func walkEnforcingTableBudget(_ presentation: Presentation) throws -> Result {
        try walkCore(presentation, enforceBudget: true,
                     checkCancellation: { try Task.checkCancellation() },
                     onBudgetExceeded: { throw TableTextExtractor.BudgetError() })
    }

    private static func walkCore(_ presentation: Presentation,
                                 enforceBudget: Bool,
                                 checkCancellation: () throws -> Void,
                                 onBudgetExceeded: () throws -> Void) rethrows -> Result {
        var result = Result()
        var chartIndex = 0
        var remainingTableCells = TableTextExtractor.maximumTotalCells
        var lexicalTableCells = TableTextExtractor.maximumTotalCells

        try checkCancellation()
        for (index, entry) in presentation.slides.indexedSnapshot().enumerated() {
            try checkCancellation()
            let slide: Slide
            do {
                slide = try entry.get()
            } catch {
                // One unreadable slide is a finding, not a failed inspection.
                result.issues.append("slide \(index + 1) cannot be resolved: \(error)")
                continue
            }

            let shapes = flatten(slide.shapes.all)
            if enforceBudget {
                for shape in shapes {
                    guard let table = (shape as? TableFrame)?.table else { continue }
                    let rows = table.rowCount, columns = table.columnCount
                    guard columns > 0 else { continue }
                    guard rows <= lexicalTableCells / columns else {
                        try onBudgetExceeded()
                        return result
                    }
                    lexicalTableCells -= rows * columns
                }
            }

            var counts: [String: Int] = [:]
            for shape in shapes {
                counts[name(of: shape.kind), default: 0] += 1
            }

            var tables: [TableInspection] = []
            if let dom = try? slide.part.dom() {
                result.explicitFonts.formUnion(declaredFonts(in: dom))
                let extraction = TableTextExtractor.extract(in: dom, remainingCells: &remainingTableCells)
                if enforceBudget && extraction.budgetExceeded {
                    try onBudgetExceeded()
                    return result
                }
                tables = extraction.tables
                result.issues += extraction.warnings.map { "slide \(index + 1): " + $0 }
            }

            let slideCharts = slide.charts
            let slideExtendedCharts = slide.extendedCharts
            let indices = Array(chartIndex..<(chartIndex + slideCharts.count + slideExtendedCharts.count))
            // Preflight already decoded the aligned data. Keep the tolerant
            // reads for ragged charts that cannot form a ChartData value.
            for chart in slideCharts {
                let data = chart.data
                let problem = data.flatMap { chart.replacementProblem(for: $0) }
                result.charts.append(ChartInspection(
                    index: chartIndex,
                    slideIndex: index,
                    title: chart.title ?? "Chart \(chartIndex + 1)",
                    plotTypes: chart.plotTypes,
                    categories: data?.categories ?? chart.categories,
                    series: (data?.series ?? chart.series).enumerated().map { seriesIndex, series in
                        ChartSeriesInspection(index: seriesIndex,
                                              name: series.name,
                                              values: series.values)
                    },
                    canReplaceData: data != nil && problem == nil,
                    replacementProblem: problem.map(String.init(describing:))))
                chartIndex += 1
            }
            for extChart in slideExtendedCharts {
                let data = extChart.data
                let problem = data.flatMap { extChart.replacementProblem(for: $0) }
                let plotType = (extChart.kind?.rawValue ?? extChart.rawLayoutId)
                    .flatMap { $0.isEmpty ? nil : $0 } ?? "chartEx"
                result.charts.append(ChartInspection(
                    index: chartIndex,
                    slideIndex: index,
                    title: extChart.title ?? "Chart \(chartIndex + 1)",
                    plotTypes: [plotType],
                    categories: data?.categories ?? extChart.categories,
                    series: (data?.series ?? extChart.series).enumerated().map { seriesIndex, series in
                        ChartSeriesInspection(index: seriesIndex,
                                              name: series.name,
                                              values: series.values)
                    },
                    canReplaceData: data != nil && problem == nil,
                    replacementProblem: problem.map(String.init(describing:))))
                chartIndex += 1
            }

            result.slideDetails[index] = SlideDetail(
                hasNotesPage: slide.hasNotes,
                layoutName: slide.layout?.name ?? "Unknown layout",
                masterName: slide.master?.name ?? "",
                shapeCounts: counts,
                comments: comments(in: slide),
                tables: tables,
                mediaCount: shapes.compactMap { $0 as? Picture }.filter(\.isMedia).count,
                chartIndices: indices)
        }
        return result
    }

    static func comments(in slide: Slide) -> [CommentInspection] {
        var result = slide.comments.enumerated().map { index, comment in
            let replies = comment.replies.enumerated().map {
                CommentReplyInspection(index: $0.offset, author: $0.element.authorName ?? "Unknown",
                                       text: $0.element.text)
            }
            return CommentInspection(index: index, author: comment.authorName ?? "Unknown",
                                     text: comment.text, replyCount: replies.count,
                                     resolved: comment.isResolved, kind: "modern", replies: replies)
        }
        let firstLegacy = result.count
        result += slide.legacyComments.enumerated().map { index, comment in
            CommentInspection(index: firstLegacy + index, author: comment.authorName ?? "Unknown",
                              text: comment.text, replyCount: 0, resolved: false,
                              kind: "legacy", replies: [])
        }
        return result
    }

    private static let drawingMLTransitional = "http://schemas.openxmlformats.org/drawingml/2006/main"
    private static let drawingMLStrict = "http://purl.oclc.org/ooxml/drawingml/main"

    /// Include table/default/field/bullet/symbol fonts across Transitional and
    /// Strict DrawingML namespaces, with namespace aliases and local rebinding.
    /// Font registration later excludes theme tokens and preserves embedded faces.
    static func declaredFonts(in root: XML.Element) -> Set<String> {
        var names: Set<String> = []
        var stack: [(XML.Element, [String: String])] = [(root, [:])]
        while let (element, inherited) = stack.popLast() {
            var namespaces = inherited
            for (name, value) in element.attributes {
                if name == "xmlns" {
                    namespaces[""] = value
                } else if name.hasPrefix("xmlns:") {
                    namespaces[String(name.dropFirst(6))] = value
                }
            }
            let rawName = element.name
            let prefix: Substring
            let local: Substring
            if let colon = rawName.firstIndex(of: ":") {
                prefix = rawName[..<colon]
                local = rawName[rawName.index(after: colon)...]
            } else {
                prefix = ""
                local = rawName[...]
            }
            if local == "latin" || local == "ea" || local == "cs" || local == "buFont" || local == "sym" {
                let ns = prefix.isEmpty ? namespaces[""] : namespaces[String(prefix)]
                if (ns == drawingMLTransitional || ns == drawingMLStrict),
                   let name = element[attribute: "typeface"], !name.isEmpty, !name.hasPrefix("+") {
                    names.insert(name)
                }
            }
            for child in element.childElements { stack.append((child, namespaces)) }
        }
        return names
    }

    static func masters(of presentation: Presentation) -> [MasterInspection] {
        presentation.slideMasters.enumerated().map { index, master in
            MasterInspection(index: index,
                             name: master.name,
                             layoutNames: master.layouts.map(\.name),
                             majorFont: master.theme?.majorFont,
                             minorFont: master.theme?.minorFont)
        }
    }

    static func properties(of presentation: Presentation) -> DeckPropertyInspection {
        let properties = presentation.documentProperties
        return DeckPropertyInspection(title: properties.title,
                                      author: properties.author,
                                      subject: properties.subject,
                                      comments: properties.comments,
                                      keywords: properties.keywords,
                                      category: properties.category,
                                      company: properties.company,
                                      application: properties.application,
                                      created: properties.created,
                                      modified: properties.modified)
    }

    static func themeFonts(of presentation: Presentation) -> [String] {
        let fonts = [presentation.theme.majorFont, presentation.theme.minorFont]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
        return Array(Set(fonts)).sorted()
    }

    static func flatten(_ shapes: [Shape]) -> [Shape] {
        var result: [Shape] = []
        result.reserveCapacity(shapes.count)
        var stack: [Shape] = Array(shapes.reversed())
        while let shape = stack.popLast() {
            result.append(shape)
            if let group = shape as? GroupShape {
                stack.append(contentsOf: group.shapes.reversed())
            }
        }
        return result
    }

    static func name(of kind: DocumentKind) -> String {
        switch kind {
        case .presentation: "Presentation (.pptx)"
        case .template: "Template (.potx)"
        case .slideShow: "Slide show (.ppsx)"
        }
    }

    static func name(of kind: ShapeKind) -> String {
        switch kind {
        case .autoShape: "Text / shape"
        case .picture: "Picture"
        case .connector: "Connector"
        case .group: "Group"
        case .table: "Table"
        case .chart: "Chart"
        case .diagram: "SmartArt"
        case .graphicFrame: "Other graphic"
        case .other: "Other"
        }
    }
}
