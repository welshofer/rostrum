import Foundation

/// A slot in `a:clrScheme` — the theme-facing color names (fixed order).
public enum ThemeSlot: String, CaseIterable, Sendable {
    case dk1, lt1, dk2, lt2
    case accent1, accent2, accent3, accent4, accent5, accent6
    case hlink, folHlink
}

/// A value legal in `<a:schemeClr val="…">`. `bg*/tx*` resolve through the
/// master's clrMap (bg1→lt1, tx1→dk1 in a standard theme — the swap); the
/// accents/hlinks also route through clrMap (usually identity); `dk*/lt*` are
/// direct theme slots; `phClr` is a style-matrix placeholder (unresolvable
/// without style context).
public enum SchemeColor: String, Hashable, Sendable {
    case bg1, tx1, bg2, tx2
    case accent1, accent2, accent3, accent4, accent5, accent6
    case hlink, folHlink
    case dk1, lt1, dk2, lt2
    case phClr
}

/// A DrawingML color transform (wire value = fraction × 100000). Applied in
/// order to a base color.
public enum ColorTransform: Hashable, Sendable {
    case tint(Double), shade(Double)
    case lumMod(Double), lumOff(Double)
    case satMod(Double)
    case alpha(Double)

    var name: String {
        switch self {
        case .tint: return "tint"; case .shade: return "shade"
        case .lumMod: return "lumMod"; case .lumOff: return "lumOff"
        case .satMod: return "satMod"; case .alpha: return "alpha"
        }
    }
    var fraction: Double {
        switch self {
        case .tint(let v), .shade(let v), .lumMod(let v), .lumOff(let v),
             .satMod(let v), .alpha(let v): return v
        }
    }
    var element: XML.Element {
        let clamped: Double
        switch self {
        case .tint(let v), .shade(let v), .alpha(let v):
            clamped = v.isNaN ? 1.0 : min(max(v, 0.0), 1.0)
        case .lumMod(let v), .satMod(let v):
            clamped = v.isNaN ? 1.0 : min(max(v, 0.0), 10_000.0)
        case .lumOff(let v):
            clamped = v.isNaN ? 0.0 : min(max(v, -10_000.0), 10_000.0)
        }
        return XML.Element("a:\(name)", attributes: [("val", String(Int((clamped * 100_000).rounded())))])
    }
}

/// A presentation's theme — the palette and fonts every `schemeClr` reference
/// resolves against. Editing a slot recolors every shape that references it.
public final class Theme {
    public let part: Part
    /// The slide master, needed to read its clrMap for bg*/tx* routing.
    let master: Part?
    /// Operation-local override from the slide/layout color-map cascade.
    let colorMap: XML.Element?

    init(part: Part, master: Part?, colorMap: XML.Element? = nil) {
        self.part = part
        self.master = master
        self.colorMap = colorMap
    }

    private var clrScheme: XML.Element? {
        try? part.dom().firstChild(named: "a:themeElements")?.firstChild(named: "a:clrScheme")
    }
    private var fontScheme: XML.Element? {
        try? part.dom().firstChild(named: "a:themeElements")?.firstChild(named: "a:fontScheme")
    }

    // MARK: - Palette

    /// The concrete RGB of a theme slot across DrawingML color models and transforms.
    public func color(_ slot: ThemeSlot) -> Color? {
        guard let el = clrScheme?.firstChild(named: "a:\(slot.rawValue)") else { return nil }
        // Passing `theme: nil` resolves every concrete DrawingML color model
        // (`srgbClr`, `sysClr` with or without `lastClr`, `prstClr`, `scrgbClr`,
        // `hslClr`) and child color transforms while refusing cyclic `schemeClr`.
        return DrawingColor.resolve(in: el, theme: nil)?.color
    }

    /// Set a slot to a concrete RGB (replaces sysClr/srgbClr with srgbClr).
    public func setColor(_ slot: ThemeSlot, _ color: Color) {
        guard let el = clrScheme?.firstChild(named: "a:\(slot.rawValue)") else { return }
        // Through the shared helper, so a comment annotating the slot in a
        // hand-authored theme is not lost when the colour is changed.
        el.replaceChildElements(with: [color.srgbElement()])
        part.markDirty()
    }

    /// Accent 1…6 convenience (a brand's core palette). An out-of-range index
    /// reads as `nil` and sets as a no-op — the optional signature already
    /// promises "may be absent", so it must not trap for the caller iterating
    /// an accent list of unknown length. (`DeckStyle.accent(_:)` is likewise
    /// total; it cycles.)
    public func accent(_ n: Int) -> Color? { accentSlot(n).flatMap(color) }
    public func setAccent(_ n: Int, _ color: Color) {
        guard let slot = accentSlot(n) else { return }
        setColor(slot, color)
    }

    private func accentSlot(_ n: Int) -> ThemeSlot? {
        guard (1...6).contains(n) else { return nil }
        return ThemeSlot(rawValue: "accent\(n)")
    }

    // MARK: - Fonts

    public var majorFont: String? {
        get { fontScheme?.firstChild(named: "a:majorFont")?.firstChild(named: "a:latin")?[attribute: "typeface"] }
        set { setFont(major: true, newValue) }
    }
    public var minorFont: String? {
        get { fontScheme?.firstChild(named: "a:minorFont")?.firstChild(named: "a:latin")?[attribute: "typeface"] }
        set { setFont(major: false, newValue) }
    }

    private func setFont(major: Bool, _ typeface: String?) {
        guard let typeface,
              let latin = fontScheme?.firstChild(named: major ? "a:majorFont" : "a:minorFont")?
                  .firstChild(named: "a:latin") else { return }
        latin[attribute: "typeface"] = typeface
        part.markDirty()
    }

    // MARK: - Resolution

    /// Resolve a scheme color (with transforms) to a concrete RGB. Returns nil
    /// for `phClr` (needs style-matrix context) or an unmappable value.
    public func resolve(_ scheme: SchemeColor, transforms: [ColorTransform] = []) -> Color? {
        guard scheme != .phClr, let slot = slot(for: scheme), var rgb = color(slot).map(RGB.init)
        else { return nil }
        for t in transforms { rgb = rgb.applying(t) }
        return rgb.color
    }

    /// The theme slot a scheme value resolves to: bg*/tx*/accent*/hlink route
    /// through the master clrMap; dk*/lt* are direct.
    private func slot(for scheme: SchemeColor) -> ThemeSlot? {
        switch scheme {
        case .dk1: return .dk1
        case .lt1: return .lt1
        case .dk2: return .dk2
        case .lt2: return .lt2
        case .phClr: return nil
        default:
            // A partial overrideClrMapping only overrides the attributes it
            // declares; omitted attributes cascade to the master's p:clrMap.
            if let mapped = colorMap?[attribute: scheme.rawValue] {
                return ThemeSlot(rawValue: mapped)
            }
            if let masterMap = try? master?.dom().firstChild(named: "p:clrMap"),
               let mapped = masterMap[attribute: scheme.rawValue] {
                return ThemeSlot(rawValue: mapped)
            }
            // No master/clrMap: accents map to themselves.
            return ThemeSlot(rawValue: scheme.rawValue)
        }
    }
}

extension Presentation {
    /// The deck's theme (via the first slide master), for brand-kit editing
    /// and color resolution.
    public var theme: Theme {
        let master = try? firstPresentationMaster(presentationPart, in: package)
        let themePart: Part? = {
            if let master, let t = try? master.related(by: RelType.theme, in: package) { return t }
            return package.parts[PackURI("/ppt/theme/theme1.xml")]
        }()
        return Theme(part: themePart ?? presentationPart, master: master)
    }
}
