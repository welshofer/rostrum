import Foundation

/// An sRGB color, stored as six uppercase hex digits (the DrawingML wire form).
public struct Color: Hashable, Sendable {
    public let hex: String

    private static let hexDigits: [UInt8] = Array("0123456789ABCDEF".utf8)

    private static func normalizeHex(_ raw: String) -> String? {
        let utf8 = raw.utf8
        var idx = utf8.startIndex
        if idx < utf8.endIndex, utf8[idx] == 0x23 { // '#'
            utf8.formIndex(after: &idx)
        }
        var buf: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 0, 0, 0)
        var count = 0
        var needsCopy = idx != utf8.startIndex
        while idx < utf8.endIndex {
            guard count < 6 else { return nil }
            var b = utf8[idx]
            if (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x46) {
                // '0'...'9' or 'A'...'F'
            } else if b >= 0x61 && b <= 0x66 {
                b &-= 32
                needsCopy = true
            } else {
                return nil
            }
            switch count {
            case 0: buf.0 = b
            case 1: buf.1 = b
            case 2: buf.2 = b
            case 3: buf.3 = b
            case 4: buf.4 = b
            default: buf.5 = b
            }
            count += 1
            utf8.formIndex(after: &idx)
        }
        guard count == 6 else { return nil }
        guard needsCopy else { return raw }
        return withUnsafeBytes(of: buf) { String(decoding: $0, as: UTF8.self) }
    }

    /// Six hex digits, with or without a leading `#`. A bad literal here is a
    /// programmer error and traps.
    ///
    /// For a value that came out of a **file**, use `init?(validating:)`:
    /// `a:srgbClr@val` is untrusted, and third-party writers really do emit
    /// three-digit shorthand, eight-digit ARGB and bare names like "red".
    public init(_ hex: String) {
        guard let normalized = Self.normalizeHex(hex) else {
            preconditionFailure("Color requires 6 hex digits, got \(hex)")
        }
        self.hex = normalized
    }

    /// Parse a wire-form color, returning nil for anything that is not six hex
    /// digits — so reading a hostile deck reports "no color" instead of
    /// aborting the host process.
    public init?(validating hex: String) {
        guard let normalized = Self.normalizeHex(hex) else { return nil }
        self.hex = normalized
    }

    public init(red: Int, green: Int, blue: Int) {
        precondition((0...255).contains(red) && (0...255).contains(green) && (0...255).contains(blue),
                     "Color RGB channels must be in 0...255, got (\(red), \(green), \(blue))")
        let table = Self.hexDigits
        let buf: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (
            table[red >> 4], table[red & 0xF],
            table[green >> 4], table[green & 0xF],
            table[blue >> 4], table[blue & 0xF]
        )
        self.hex = withUnsafeBytes(of: buf) { String(decoding: $0, as: UTF8.self) }
    }

    public static let white = Color("FFFFFF")
    public static let black = Color("000000")

    /// `<a:srgbClr val="…">` with an optional `<a:alpha>` child
    /// (alpha in 0…1; wire unit is thousandths of a percent).
    func srgbElement(alpha: Double? = nil) -> XML.Element {
        let element = XML.Element("a:srgbClr", attributes: [("val", hex)])
        if let alpha {
            let clamped = alpha.isNaN ? 1.0 : min(1.0, max(0.0, alpha))
            if clamped < 1.0 {
                element.appendElement(XML.Element(
                    "a:alpha", attributes: [("val", String(Int((clamped * 100_000).rounded())))]))
            }
        }
        return element
    }
}

/// One stop of a gradient. `position` runs 0…1.
public struct GradientStop: Hashable, Sendable {
    public var position: Double
    public var color: Color
    public var alpha: Double

    public init(position: Double, color: Color, alpha: Double = 1) {
        self.position = position
        self.color = color
        self.alpha = alpha
    }
}

/// A gradient. Linear by default: `angleDegrees` is clockwise from "pointing
/// right" (0 = left→right, 90 = top→bottom; wire unit 1/60000 degree). Radial
/// gradients (`isRadial`) run from the center outward and ignore the angle.
public struct GradientFill: Hashable, Sendable {
    public var stops: [GradientStop]
    public var angleDegrees: Double
    /// Radial (center → edge) instead of linear. Ignores `angleDegrees`.
    public var isRadial: Bool
    /// Optional focal center X (0…1) for radial/path gradients (`a:fillToRect`).
    public var focalCenterX: Double?
    /// Optional focal center Y (0…1) for radial/path gradients (`a:fillToRect`).
    public var focalCenterY: Double?

    public init(stops: [GradientStop], angleDegrees: Double = 90, isRadial: Bool = false,
                focalCenterX: Double? = nil, focalCenterY: Double? = nil) {
        precondition(stops.count >= 2, "a gradient needs at least 2 stops")
        self.stops = stops
        self.angleDegrees = angleDegrees
        self.isRadial = isRadial
        self.focalCenterX = focalCenterX
        self.focalCenterY = focalCenterY
    }

    /// Two-color convenience, top→bottom by default.
    public init(from: Color, to: Color, angleDegrees: Double = 90) {
        self.init(stops: [
            GradientStop(position: 0, color: from),
            GradientStop(position: 1, color: to),
        ], angleDegrees: angleDegrees)
    }

    /// A radial gradient from the center outward.
    public static func radial(stops: [GradientStop]) -> GradientFill {
        GradientFill(stops: stops, isRadial: true)
    }

    /// A radial gradient with an explicit focal center (`0…1` in X and Y).
    public static func radial(stops: [GradientStop], focalX: Double, focalY: Double) -> GradientFill {
        GradientFill(stops: stops, isRadial: true, focalCenterX: focalX, focalCenterY: focalY)
    }

    /// A two-color radial gradient, `from` at the center to `to` at the edge.
    public static func radial(from: Color, to: Color) -> GradientFill {
        GradientFill(stops: [
            GradientStop(position: 0, color: from),
            GradientStop(position: 1, color: to),
        ], isRadial: true)
    }
}

/// DrawingML preset pattern fills (`a:pattFill@prst`, ECMA-376 `ST_PresetPatternVal`).
public enum PatternFillPreset: String, CaseIterable, Hashable, Sendable {
    case pct5, pct10, pct20, pct25, pct30, pct40, pct50, pct60, pct70, pct75, pct80, pct90
    case horz, vert, ltHorz, ltVert, dkHorz, dkVert, narHorz, narVert, dashHorz, dashVert, cross
    case dnDiag, upDiag, ltDnDiag, ltUpDiag, dkDnDiag, dkUpDiag, wdDnDiag, wdUpDiag, dashDnDiag, dashUpDiag, diagCross
    case smCheck, lgCheck, smGrid, lgGrid, dotGrid, smConfetti, lgConfetti
    case horzBrick, diagBrick, solidDmnd, openDmnd, dotDmnd
    case plaid, sphere, weave, divot, shingle, wave, trellis, zigZag
}

/// A two-color DrawingML pattern fill (`a:pattFill`).
public struct PatternFill: Hashable, Sendable {
    public var preset: PatternFillPreset
    public var foreground: Color
    public var background: Color

    public init(preset: PatternFillPreset, foreground: Color, background: Color = .white) {
        self.preset = preset
        self.foreground = foreground
        self.background = background
    }
}

/// How an image fill maps onto the shape (or background) it fills. Distinct
/// from `PictureFit`, which is for `p:pic` picture shapes — tiling is a
/// fill-only capability.
public enum ImageFillMode: Hashable, Sendable {
    /// Scale the image to fill the region (`a:stretch`/`a:fillRect`).
    case stretch
    /// Tile the image at `scale` (1.0 = native), repeating to fill (`a:tile`).
    case tile(scale: Double = 1.0)
}

/// A shape or background fill.
public enum Fill: Hashable, Sendable {
    case solid(Color)
    /// Solid color with opacity 0…1 — overlays, scrims, subtle accents.
    case solidAlpha(Color, Double)
    case gradient(GradientFill)
    /// A two-color pattern fill (`a:pattFill`).
    case pattern(PatternFill)
    /// Inherit fill from the enclosing group (`a:grpFill`).
    case group
    /// An image fill (`a:blipFill`). The image is embedded (deduplicated) and a
    /// relationship added when the fill is written — so this case must be
    /// realized through `fillElement(embeddingInto:package:)`, never the pure
    /// `makeElement()`.
    case image(Data, ImageFillMode)
    /// A theme color reference (with optional transforms). Shapes filled this
    /// way recolor automatically when the theme palette is edited.
    case themeScheme(SchemeColor, [ColorTransform])
    case none

    /// A theme color fill, e.g. `.themeColor(.accent1)` or with transforms.
    public static func themeColor(_ scheme: SchemeColor, _ transforms: [ColorTransform] = []) -> Fill {
        .themeScheme(scheme, transforms)
    }

    /// A two-color pattern fill convenience.
    public static func pattern(_ preset: PatternFillPreset, foreground: Color, background: Color = .white) -> Fill {
        .pattern(PatternFill(preset: preset, foreground: foreground, background: background))
    }

    /// An image fill from raw image bytes (PNG/JPEG/GIF).
    public static func image(_ data: Data, fit: ImageFillMode = .stretch) -> Fill {
        .image(data, fit)
    }

    /// The DrawingML fill element (`a:solidFill`/`a:gradFill`/`a:pattFill`/`a:grpFill`/`a:noFill`).
    func makeElement() -> XML.Element {
        switch self {
        case .solid(let color):
            let fill = XML.Element("a:solidFill")
            fill.appendElement(color.srgbElement())
            return fill
        case .themeScheme(let scheme, let transforms):
            let fill = XML.Element("a:solidFill")
            let clr = XML.Element("a:schemeClr", attributes: [("val", scheme.rawValue)])
            for t in transforms { clr.appendElement(t.element) }
            fill.appendElement(clr)
            return fill
        case .solidAlpha(let color, let alpha):
            let fill = XML.Element("a:solidFill")
            fill.appendElement(color.srgbElement(alpha: alpha))
            return fill
        case .gradient(let gradient):
            let fill = XML.Element("a:gradFill", attributes: [("rotWithShape", "1")])
            let stopList = XML.Element("a:gsLst")
            let clampedStops = gradient.stops.map { stop -> (pos: Double, stop: GradientStop) in
                let pos = stop.position.isNaN ? 0.0 : min(1.0, max(0.0, stop.position))
                return (pos, stop)
            }
            for item in clampedStops.sorted(by: { $0.pos < $1.pos }) {
                let gs = XML.Element("a:gs", attributes: [
                    ("pos", String(Int((item.pos * 100_000).rounded()))),
                ])
                gs.appendElement(item.stop.color.srgbElement(alpha: item.stop.alpha))
                stopList.appendElement(gs)
            }
            fill.appendElement(stopList)
            if gradient.isRadial {
                // Radial: a:gsLst then a:path (never a:lin). fillToRect at the
                // focal center makes the last stop the outer edge.
                let rawFX = gradient.focalCenterX ?? 0.5
                let rawFY = gradient.focalCenterY ?? 0.5
                let fx = Int(((rawFX.isNaN ? 0.5 : min(1.0, max(0.0, rawFX))) * 100_000).rounded())
                let fy = Int(((rawFY.isNaN ? 0.5 : min(1.0, max(0.0, rawFY))) * 100_000).rounded())
                let path = XML.Element("a:path", attributes: [("path", "circle")])
                path.appendElement(XML.Element("a:fillToRect", attributes: [
                    ("l", String(fx)), ("t", String(fy)),
                    ("r", String(100_000 - fx)), ("b", String(100_000 - fy)),
                ]))
                fill.appendElement(path)
            } else {
                let angle: Int
                if gradient.angleDegrees.isFinite {
                    let mod = gradient.angleDegrees.truncatingRemainder(dividingBy: 360)
                    let normalized = mod < 0 ? mod + 360 : mod
                    let units = Int((normalized * 60_000).rounded())
                    angle = units >= 21_600_000 ? 0 : units
                } else {
                    angle = 0
                }
                fill.appendElement(XML.Element("a:lin", attributes: [
                    ("ang", String(angle)),
                    ("scaled", "1"),
                ]))
            }
            return fill
        case .pattern(let pattern):
            let fill = XML.Element("a:pattFill", attributes: [("prst", pattern.preset.rawValue)])
            let fg = XML.Element("a:fgClr")
            fg.appendElement(pattern.foreground.srgbElement())
            let bg = XML.Element("a:bgClr")
            bg.appendElement(pattern.background.srgbElement())
            fill.appendElement(fg)
            fill.appendElement(bg)
            return fill
        case .group:
            return XML.Element("a:grpFill")
        case .image:
            preconditionFailure(
                "image fills must be written via Fill.fillElement(embeddingInto:package:)")
        case .none:
            return XML.Element("a:noFill")
        }
    }

    /// The DrawingML fill choice-group members, for remove-before-replace.
    static let choiceNames = [
        "a:noFill", "a:solidFill", "a:gradFill", "a:blipFill", "a:pattFill", "a:grpFill",
    ]
}

/// DrawingML compound stroke arrangements (`a:ln@cmpd`).
public enum LineCompound: String, CaseIterable, Hashable, Sendable {
    case single = "sng", double = "dbl", thickThin, thinThick, triple = "tri"
}

/// DrawingML preset dash patterns (`a:prstDash@val`).
public enum LineDash: String, CaseIterable, Hashable, Sendable {
    case solid, dot, dash, largeDash = "lgDash", dashDot
    case largeDashDot = "lgDashDot", largeDashDotDot = "lgDashDotDot"
    case systemDash = "sysDash", systemDot = "sysDot"
    case systemDashDot = "sysDashDot", systemDashDotDot = "sysDashDotDot"
}

/// DrawingML line-end arrowhead shapes (`a:headEnd@type`, `a:tailEnd@type`).
public enum ArrowheadType: String, CaseIterable, Hashable, Sendable {
    case none, triangle, stealth, diamond, oval, arrow
}

/// DrawingML line-end arrowhead width and length presets (`sm`, `med`, `lg`).
public enum ArrowheadSize: String, CaseIterable, Hashable, Sendable {
    case small = "sm", medium = "med", large = "lg"
}

/// A line-end arrowhead (`a:headEnd` or `a:tailEnd`).
public struct Arrowhead: Hashable, Sendable {
    public var type: ArrowheadType
    public var width: ArrowheadSize?
    public var length: ArrowheadSize?

    public init(_ type: ArrowheadType, width: ArrowheadSize? = nil, length: ArrowheadSize? = nil) {
        self.type = type
        self.width = width
        self.length = length
    }

    public static let none = Arrowhead(.none)
    public static let triangle = Arrowhead(.triangle)
    public static let stealth = Arrowhead(.stealth)
    public static let diamond = Arrowhead(.diamond)
    public static let oval = Arrowhead(.oval)
    public static let arrow = Arrowhead(.arrow)

    func makeElement(named elementName: String) -> XML.Element {
        var attributes: [(String, String)] = [("type", type.rawValue)]
        if let width { attributes.append(("w", width.rawValue)) }
        if let length { attributes.append(("len", length.rawValue)) }
        return XML.Element(elementName, attributes: attributes)
    }

    init?(element: XML.Element) {
        guard let rawType = element[attribute: "type"],
              let parsedType = ArrowheadType(rawValue: rawType) else { return nil }
        self.type = parsedType
        self.width = element[attribute: "w"].flatMap(ArrowheadSize.init(rawValue:))
        self.length = element[attribute: "len"].flatMap(ArrowheadSize.init(rawValue:))
    }
}

/// A shape outline. `nil` on a Rostrum shape means an explicit `a:ln` with
/// `a:noFill` — design shapes shouldn't inherit theme outlines by surprise.
public struct Line: Hashable, Sendable {
    public var color: Color
    public var width: EMU
    /// Nil leaves the arrangement unspecified; existing table borders retain it.
    public var compound: LineCompound?
    /// Nil leaves the pattern unspecified; existing table borders retain it.
    public var dash: LineDash?
    /// Optional start-of-path arrowhead (`a:headEnd`).
    public var headEnd: Arrowhead?
    /// Optional end-of-path arrowhead (`a:tailEnd`).
    public var tailEnd: Arrowhead?

    public init(color: Color, width: EMU = .points(1)) {
        self.init(color: color, width: width, compound: nil, dash: nil)
    }

    public init(color: Color, width: EMU = .points(1),
                compound: LineCompound? = nil, dash: LineDash? = nil) {
        self.color = color
        self.width = width
        self.compound = compound
        self.dash = dash
        self.headEnd = nil
        self.tailEnd = nil
    }

    public init(color: Color, width: EMU = .points(1),
                compound: LineCompound? = nil, dash: LineDash? = nil,
                headEnd: Arrowhead?, tailEnd: Arrowhead? = nil) {
        self.color = color
        self.width = width
        self.compound = compound
        self.dash = dash
        self.headEnd = headEnd
        self.tailEnd = tailEnd
    }

    public init(color: Color, width: EMU = .points(1),
                compound: LineCompound? = nil, dash: LineDash? = nil,
                tailEnd: Arrowhead) {
        self.color = color
        self.width = width
        self.compound = compound
        self.dash = dash
        self.headEnd = nil
        self.tailEnd = tailEnd
    }

    static func makeElement(_ line: Line?) -> XML.Element {
        let ln = XML.Element("a:ln")
        if let line {
            ln[attribute: "w"] = String(line.width.rawValue)
            ln[attribute: "cmpd"] = line.compound?.rawValue
            let fill = XML.Element("a:solidFill")
            fill.appendElement(line.color.srgbElement())
            ln.appendElement(fill)
            if let dash = line.dash {
                ln.appendElement(XML.Element("a:prstDash", attributes: [("val", dash.rawValue)]))
            }
            if let headEnd = line.headEnd {
                ln.appendElement(headEnd.makeElement(named: "a:headEnd"))
            }
            if let tailEnd = line.tailEnd {
                ln.appendElement(tailEnd.makeElement(named: "a:tailEnd"))
            }
        } else {
            ln.appendElement(XML.Element("a:noFill"))
        }
        return ln
    }
}

/// A position + size in EMU. Origin is the slide's top-left corner.
public struct Rect: Hashable, Sendable {
    public var x: EMU
    public var y: EMU
    public var width: EMU
    public var height: EMU

    public init(x: EMU, y: EMU, width: EMU, height: EMU) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}
