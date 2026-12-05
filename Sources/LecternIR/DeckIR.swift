import Foundation

// The `lectern.deck/1` intermediate representation — the versioned contract
// between every provider and the renderer, and the ONLY thing the renderer
// accepts (invariant I3). Codable is authoritative; the JSON Schema handed to
// providers is generated from it.
//
// This module is the IR alone, Foundation only, so every consumer shares one
// definition: LecternCore renders it to .pptx through Rostrum, DeckMonkey to
// .key. How a layout places a generated image is rendering policy and lives in
// LecternCore (`SlideLayoutKind.imagePlacement`).

public struct DeckIR: Codable, Sendable, Equatable {
    public static let currentVersion = "lectern.deck/1"

    public var irVersion: String
    public var meta: Meta
    public var sections: [IRSection]?
    public var slides: [IRSlide]

    public init(irVersion: String = DeckIR.currentVersion, meta: Meta,
                sections: [IRSection]? = nil, slides: [IRSlide]) {
        self.irVersion = irVersion
        self.meta = meta
        self.sections = sections
        self.slides = slides
    }

    enum CodingKeys: String, CodingKey { case irVersion, meta, sections, slides }

    /// Tolerant decode: a real model often omits `irVersion` (or names the whole
    /// thing differently) — default it rather than reject an otherwise-valid deck.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.irVersion = (try? c.decodeIfPresent(String.self, forKey: .irVersion)) ?? DeckIR.currentVersion
        self.meta = try c.decode(Meta.self, forKey: .meta)
        if c.contains(.sections), (try? c.decodeNil(forKey: .sections)) != true {
            self.sections = try? c.decodeArray([IRSection].self, forKey: .sections)
        } else {
            self.sections = nil
        }
        self.slides = try c.decodeArray([IRSlide].self, forKey: .slides)
    }
}

public extension KeyedDecodingContainer {
    /// Decode an array that a model may have handed back as a *string* holding
    /// the array's JSON.
    ///
    /// Tool-calling models double-encode a nested array often enough to be a
    /// failure mode rather than a curiosity: one 29-slide draft arrived with
    /// `meta` and `sections` as proper JSON and `slides` as an 11,649-character
    /// string. Both attempts of the repair loop came back the same way, so the
    /// deck was lost to a quoting mistake in one field.
    ///
    /// The strict decode is still tried first; this only rescues the shape that
    /// would otherwise be thrown away.
    func decodeArray<T: Decodable>(_ type: [T].Type, forKey key: Key) throws -> [T] {
        let arrayError: any Error
        do {
            return try decode([T].self, forKey: key)
        } catch {
            arrayError = error
        }
        guard let embedded = try? decode(String.self, forKey: key) else {
            throw arrayError
        }
        guard let data = embedded.data(using: .utf8) else {
            throw DecodingError.dataCorruptedError(
                forKey: key, in: self, debugDescription: "\(key.stringValue) was not decodable text")
        }
        do {
            return try JSONDecoder().decode([T].self, from: data)
        } catch {
            // Keep the underlying error attached: the line and column or nested
            // schema path live inside it, and that is the only part a repair
            // attempt can actually act on.
            func formatPath(_ path: [any CodingKey]) -> String {
                path.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }.joined(separator: ".")
            }
            let summary: String
            switch error {
            case let DecodingError.keyNotFound(missing, ctx):
                let path = formatPath(ctx.codingPath)
                let location = path.isEmpty ? "" : "at \(path): "
                summary = "decoding failed — \(location)missing required key '\(missing.stringValue)' (\(ctx.debugDescription))"
            case let DecodingError.typeMismatch(expected, ctx):
                let path = formatPath(ctx.codingPath)
                let location = path.isEmpty ? "" : "at \(path): "
                summary = "decoding failed — \(location)type mismatch expecting \(expected) (\(ctx.debugDescription))"
            case let DecodingError.valueNotFound(expected, ctx):
                let path = formatPath(ctx.codingPath)
                let location = path.isEmpty ? "" : "at \(path): "
                summary = "decoding failed — \(location)null value where \(expected) was expected (\(ctx.debugDescription))"
            case let DecodingError.dataCorrupted(ctx):
                // Foundation nests syntax errors: the DecodingError says only "not valid
                // JSON", and the line and column are in the error underneath it.
                let deeper = (ctx.underlyingError as NSError?)?.userInfo["NSDebugDescription"] as? String
                let detail = deeper ?? (!ctx.debugDescription.isEmpty ? ctx.debugDescription : nil)
                let path = formatPath(ctx.codingPath)
                let location = path.isEmpty ? "" : " at \(path)"
                summary = "that JSON is malformed\(location)" + (detail.map { " — \($0)" } ?? "")
            default:
                let detail = (error as NSError).userInfo["NSDebugDescription"] as? String
                summary = "that JSON is malformed" + (detail.map { " — \($0)" } ?? "")
            }
            throw DecodingError.dataCorrupted(DecodingError.Context(
                codingPath: codingPath + [key],
                debugDescription: "was sent as a string containing JSON, and \(summary)"
                    + ". Send it as a real JSON array, not a quoted string.",
                underlyingError: error))
        }
    }
}

public struct Meta: Codable, Sendable, Equatable {
    public var title: String
    public var subtitle: String?
    public var audience: String?
    public var goal: String?          // inform | persuade | entertain | inspire
    public var language: String?

    public init(title: String, subtitle: String? = nil, audience: String? = nil,
                goal: String? = nil, language: String? = nil) {
        self.title = title; self.subtitle = subtitle; self.audience = audience
        self.goal = goal; self.language = language
    }
}

public struct IRSection: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String?
    public var slideIds: [String]

    public init(id: String, title: String? = nil, slideIds: [String]) {
        self.id = id; self.title = title; self.slideIds = slideIds
    }
}

public struct IRSlide: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var sectionId: String?
    public var layout: String
    public var title: String?
    public var body: Body?
    public var notes: String?
    public var image: ImageBrief?          // populated by the model only when a visual helps

    public init(id: String, sectionId: String? = nil, layout: String,
                title: String? = nil, body: Body? = nil, notes: String? = nil,
                image: ImageBrief? = nil) {
        self.id = id; self.sectionId = sectionId; self.layout = layout
        self.title = title; self.body = body; self.notes = notes; self.image = image
    }

    /// The parsed layout, or `.unknown(raw)`.
    public var kind: SlideLayoutKind { SlideLayoutKind(layout) }
}

/// A request for a generated illustration on a slide (§image grounding). Only
/// present when the deck model decided a visual materially helps. `prompt` is the
/// subject to depict; art direction (palette/vibe) is added from `design.md` at
/// generation time so imagery stays on-brand.
public struct ImageBrief: Codable, Sendable, Equatable {
    public var prompt: String
    public var aspect: String?             // "16:9" | "4:3" | "1:1" | "3:4" | "9:16"

    public init(prompt: String, aspect: String? = nil) {
        self.prompt = prompt; self.aspect = aspect
    }
}

/// The `body` payload — a superset covering every layout's shape (§8.2). Which
/// fields are required is enforced per-layout by validation.
public struct Body: Codable, Sendable, Equatable {
    public var subtitle: String?              // title
    public var items: [String]?               // agenda
    public var kicker: String?                // sectionHeader
    public var bullets: [Bullet]?             // bullets
    public var left: Column?                  // twoColumn / comparison
    public var right: Column?
    public var quote: String?                 // quote
    public var attribution: String?
    public var value: String?                 // bigNumber
    public var label: String?
    public var callToAction: String?          // closing
    public var contact: String?
    public var chart: IRChart?                // chart
    public var stats: [IRStat]?               // metrics (2–4 headline numbers)
    public var diagram: IRDiagram?            // diagram (process | pyramid | cycle)
    public var table: IRTable?                // table (header row + body rows)
    public var claim: String?                 // statement — the argument in one sentence
    public var band: String?                   // callout — the plated line (formula, threshold)
    public var lead: String?                  // one-sentence standfirst under the title
    public var source: String?                // citation / provenance, bottom-left
    public var milestones: [IRMilestone]?     // timeline
    public var quadrants: [IRQuadrant]?       // quadrant (exactly four)
    public var panels: [IRPanel]?             // cards / threeColumn / numberedSteps
    public var xAxis: String?                 // quadrant axis captions
    public var yAxis: String?

    public init(subtitle: String? = nil, items: [String]? = nil, kicker: String? = nil,
                bullets: [Bullet]? = nil, left: Column? = nil, right: Column? = nil,
                quote: String? = nil, attribution: String? = nil, value: String? = nil,
                label: String? = nil, callToAction: String? = nil, contact: String? = nil,
                chart: IRChart? = nil, stats: [IRStat]? = nil, diagram: IRDiagram? = nil,
                table: IRTable? = nil, claim: String? = nil, band: String? = nil,
                lead: String? = nil, source: String? = nil,
                milestones: [IRMilestone]? = nil,
                quadrants: [IRQuadrant]? = nil, xAxis: String? = nil, yAxis: String? = nil,
                panels: [IRPanel]? = nil) {
        self.subtitle = subtitle; self.items = items; self.kicker = kicker
        self.bullets = bullets; self.left = left; self.right = right
        self.quote = quote; self.attribution = attribution; self.value = value
        self.label = label; self.callToAction = callToAction; self.contact = contact
        self.chart = chart; self.stats = stats; self.diagram = diagram; self.table = table
        self.claim = claim; self.band = band
        self.lead = lead; self.source = source
        self.milestones = milestones; self.quadrants = quadrants
        self.xAxis = xAxis; self.yAxis = yAxis; self.panels = panels
    }
}

/// A diagram on a `diagram` slide. `kind` is process | pyramid | cycle; `items`
/// are the steps/levels (each a short "Label — detail").
public struct IRDiagram: Codable, Sendable, Equatable {
    public var kind: String
    public var items: [String]
    public init(kind: String, items: [String]) { self.kind = kind; self.items = items }
}

/// A native table. Coordinates index `grid`: first header, additional headers,
/// then body rows. Covered merge cells must be empty. Optional fields preserve
/// the original single-header JSON contract when absent.
public struct IRTable: Codable, Sendable, Equatable {
    public var headers: [String]
    public var rows: [[String]]
    public var additionalHeaders: [[String]]?
    public var merges: [IRTableMerge]?
    public var textDirections: [IRTableTextDirection]?
    public init(headers: [String], rows: [[String]], additionalHeaders: [[String]]? = nil,
                merges: [IRTableMerge]? = nil, textDirections: [IRTableTextDirection]? = nil) {
        self.headers = headers; self.rows = rows; self.additionalHeaders = additionalHeaders
        self.merges = merges; self.textDirections = textDirections
    }
    public var headerRowCount: Int { 1 + (additionalHeaders?.count ?? 0) }
    public var grid: [[String]] { [headers] + (additionalHeaders ?? []) + rows }
}

public struct IRTableMerge: Codable, Sendable, Equatable {
    public var row: Int
    public var column: Int
    public var rowSpan: Int
    public var columnSpan: Int
    public init(row: Int, column: Int, rowSpan: Int, columnSpan: Int) {
        self.row = row; self.column = column; self.rowSpan = rowSpan; self.columnSpan = columnSpan
    }
}

public struct IRTableTextDirection: Codable, Sendable, Equatable {
    public enum Direction: String, Codable, Sendable { case horizontal, vertical, vertical270 }
    public var row: Int
    public var column: Int
    public var direction: Direction
    public init(row: Int, column: Int, direction: Direction) {
        self.row = row; self.column = column; self.direction = direction
    }
}

/// A headed text panel; order is meaningful for numberedSteps.
public struct IRPanel: Codable, Sendable, Equatable {
    public var heading: String
    public var detail: String
    public init(heading: String, detail: String) { self.heading = heading; self.detail = detail }
}

/// One marker on a `timeline` slide: a short `label` (a date or phase) and the
/// `detail` printed under it.
public struct IRMilestone: Codable, Sendable, Equatable {
    public var label: String
    public var detail: String
    public init(label: String, detail: String) { self.label = label; self.detail = detail }
}

/// One cell of a `quadrant` slide, in reading order: top-left, top-right,
/// bottom-left, bottom-right.
public struct IRQuadrant: Codable, Sendable, Equatable {
    public var heading: String
    public var detail: String
    public init(heading: String, detail: String) { self.heading = heading; self.detail = detail }
}

/// A chart on a `chart` slide. `kind` is bar | line | pie; `series[i].values`
/// align to `categories`.
public struct IRChart: Codable, Sendable, Equatable {
    public var kind: String
    public var categories: [String]
    public var series: [IRSeries]
    public init(kind: String, categories: [String], series: [IRSeries]) {
        self.kind = kind; self.categories = categories; self.series = series
    }
}

public struct IRSeries: Codable, Sendable, Equatable {
    public var name: String
    public var values: [Double]
    public init(name: String, values: [Double]) { self.name = name; self.values = values }
}

/// One headline metric on a `metrics` slide.
public struct IRStat: Codable, Sendable, Equatable {
    public var value: String
    public var label: String
    public init(value: String, label: String) { self.value = value; self.label = label }
}

public struct Bullet: Codable, Sendable, Equatable {
    public var text: String
    public var subBullets: [String]?
    public init(text: String, subBullets: [String]? = nil) { self.text = text; self.subBullets = subBullets }
}

public struct Column: Codable, Sendable, Equatable {
    public var heading: String
    public var bullets: [String]
    public init(heading: String, bullets: [String]) { self.heading = heading; self.bullets = bullets }
}

/// The known layout vocabulary (§8.2), plus `.unknown` for forward-compat.
public enum SlideLayoutKind: Sendable, Equatable {
    case title, agenda, sectionHeader, bullets, twoColumn, comparison, quote, bigNumber, closing
    case chart, metrics, bands, diagram, table, timeline, quadrant
    case imageLeft, imageRight, statement, callout, cards, threeColumn, numberedSteps
    case unknown(String)

    public init(_ raw: String) {
        switch raw {
        case "title": self = .title
        case "agenda": self = .agenda
        case "sectionHeader": self = .sectionHeader
        case "bullets": self = .bullets
        case "twoColumn": self = .twoColumn
        case "comparison": self = .comparison
        case "quote": self = .quote
        case "bigNumber": self = .bigNumber
        case "closing": self = .closing
        case "chart": self = .chart
        case "metrics": self = .metrics
        case "bands": self = .bands
        case "diagram": self = .diagram
        case "table": self = .table
        case "timeline": self = .timeline
        case "quadrant": self = .quadrant
        case "imageLeft": self = .imageLeft
        case "imageRight": self = .imageRight
        case "statement": self = .statement
        case "callout": self = .callout
        case "cards": self = .cards
        case "threeColumn": self = .threeColumn
        case "numberedSteps": self = .numberedSteps
        default: self = .unknown(raw)
        }
    }

    /// Every known case, in vocabulary order. `unknown` is absent by
    /// construction; `name`'s round-trip through `init(_:)` is pinned by a
    /// test so a new case cannot silently miss this list.
    public static let knownCases: [SlideLayoutKind] = [
        .title, .agenda, .sectionHeader, .bullets, .twoColumn, .comparison, .quote,
        .bigNumber, .closing, .chart, .metrics, .bands, .diagram, .table, .timeline,
        .quadrant, .imageLeft, .imageRight, .statement, .callout, .cards, .threeColumn, .numberedSteps,
    ]

    /// The vocabulary name — the inverse of `init(_:)`.
    public var name: String {
        switch self {
        case .title: return "title"
        case .agenda: return "agenda"
        case .sectionHeader: return "sectionHeader"
        case .bullets: return "bullets"
        case .twoColumn: return "twoColumn"
        case .comparison: return "comparison"
        case .quote: return "quote"
        case .bigNumber: return "bigNumber"
        case .closing: return "closing"
        case .chart: return "chart"
        case .metrics: return "metrics"
        case .bands: return "bands"
        case .diagram: return "diagram"
        case .table: return "table"
        case .timeline: return "timeline"
        case .quadrant: return "quadrant"
        case .imageLeft: return "imageLeft"
        case .imageRight: return "imageRight"
        case .statement: return "statement"
        case .callout: return "callout"
        case .cards: return "cards"
        case .threeColumn: return "threeColumn"
        case .numberedSteps: return "numberedSteps"
        case .unknown(let raw): return raw
        }
    }
}
