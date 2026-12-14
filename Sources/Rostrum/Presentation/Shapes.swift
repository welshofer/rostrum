import Foundation

/// The shapes on one slide — a live view over `p:spTree`. Holds the slide's
/// `Part` strongly (never a back-reference to the transient `Slide` facade).
public final class ShapeCollection: Sequence {
    let part: Part
    /// Present when the collection can create package-level resources
    /// (image parts for pictures); nil for detached usage.
    let package: OPCPackage?
    /// Optional explicit container (`p:grpSp`); `nil` targets the slide's `p:spTree`.
    let containerElement: XML.Element?

    init(part: Part, package: OPCPackage? = nil, containerElement: XML.Element? = nil) {
        self.part = part
        self.package = package
        self.containerElement = containerElement
    }

    var existingContainer: XML.Element? {
        containerElement ?? Slide.existingSpTree(of: part)
    }

    func mutableContainer() throws -> XML.Element {
        if let containerElement { return containerElement }
        return try Slide.spTree(of: part)
    }

    func appendShapeElement(_ child: XML.Element) throws {
        try mutableContainer().insertChild(child, beforeAnyOf: ["p:extLst"])
    }

    /// Every shape on the slide, in z-order (document order): autoshapes,
    /// pictures, tables, charts, SmartArt, groups and connectors alike, each
    /// as the most specific `Shape` subclass Rostrum models. Narrow with
    /// `as?` (`shape as? Picture`) or filter on the cheaper `shape.kind`.
    ///
    /// Shape types Rostrum does not model still appear — as plain `Shape`
    /// values with `kind == .other` — so nothing on a foreign deck is
    /// invisible to enumeration.
    ///
    /// A pure read: nothing here creates or dirties XML, and nothing is
    /// cached — the array is built from the tree as it stands right now, so
    /// it can never go stale behind a mutation. Materialising it costs one
    /// facade per shape; reach for `count` or `subscript` instead when you
    /// only need the total or a single shape, as those read `p:spTree` in
    /// place and allocate nothing they don't hand back.
    public var all: [Shape] {
        guard let spTree = existingContainer else { return [] }
        return Self.children(of: spTree, part: part, package: package)
    }

    /// Only the `p:sp` autoshapes and text boxes — what `all` returned before
    /// pictures, tables, charts, groups and connectors joined it.
    public var autoShapes: [Shape] {
        all.filter { $0.kind == .autoShape }
    }

    /// The shape-tree children of `container` (a `p:spTree` or a `p:grpSp`),
    /// skipping the container's own non-shape properties.
    static func children(of container: XML.Element, part: Part,
                         package: OPCPackage?) -> [Shape] {
        var shapes: [Shape] = []
        for node in container.children {
            guard case .element(let element) = node, isShape(element) else { continue }
            shapes.append(make(element, part: part, package: package))
        }
        return shapes
    }

    /// Whether a shape-tree child element is a shape at all.
    ///
    /// A shape tree's first children are its own properties, not shapes:
    /// p:nvGrpSpPr and p:grpSpPr (plus a trailing p:extLst). Enumerating
    /// those as shapes is the classic bug here.
    ///
    /// The one predicate behind `all`, `count`, `subscript` and iteration, so
    /// the four cannot disagree about what a shape is.
    static func isShape(_ element: XML.Element) -> Bool {
        switch element.name {
        case "p:nvGrpSpPr", "p:grpSpPr", "p:extLst": return false
        default: return true
        }
    }

    /// Hidden shapes remain editable and serialized, but do not contribute to
    /// preview output. A hidden group suppresses its complete subtree.
    static func isHidden(_ element: XML.Element) -> Bool {
        let properties: String
        switch element.name {
        case "p:sp": properties = "p:nvSpPr"
        case "p:pic": properties = "p:nvPicPr"
        case "p:cxnSp": properties = "p:nvCxnSpPr"
        case "p:grpSp": properties = "p:nvGrpSpPr"
        case "p:graphicFrame": properties = "p:nvGraphicFramePr"
        default: return false
        }
        let value = element.firstChild(named: properties)?.firstChild(named: "p:cNvPr")?[attribute: "hidden"]
        return value == "1" || value == "true"
    }

    /// How many shapes `container` holds, counted in place: no facades, no
    /// intermediate array.
    ///
    /// Walks `children` rather than `childElements` so it neither allocates
    /// nor miscounts a tree carrying comments, processing instructions or
    /// whitespace text — none of which is a shape.
    static func childCount(of container: XML.Element) -> Int {
        var count = 0
        for node in container.children {
            if case .element(let element) = node, isShape(element) { count += 1 }
        }
        return count
    }

    /// The `index`-th shape element of `container` in document order, or nil
    /// when `index` is out of range. Same walk as `childCount(of:)`, stopped
    /// early — no facade is built here either.
    static func childElement(of container: XML.Element, at index: Int) -> XML.Element? {
        guard index >= 0 else { return nil }
        var remaining = index
        for node in container.children {
            guard case .element(let element) = node, isShape(element) else { continue }
            if remaining == 0 { return element }
            remaining -= 1
        }
        return nil
    }

    /// The most specific facade for a shape-tree child.
    private static func make(_ element: XML.Element, part: Part,
                             package: OPCPackage?) -> Shape {
        switch ShapeKind(element: element) {
        case .picture: return Picture(element: element, part: part, package: package)
        case .connector: return Connector(element: element, part: part, package: package)
        case .group: return GroupShape(element: element, part: part, package: package)
        case .table: return TableFrame(element: element, part: part, package: package)
        case .chart: return ChartFrame(element: element, part: part, package: package)
        case .diagram: return DiagramFrame(element: element, part: part, package: package)
        case .graphicFrame: return GraphicFrame(element: element, part: part, package: package)
        case .autoShape, .other: return Shape(element: element, part: part, package: package)
        }
    }

    /// How many shapes are on the slide, counted straight off `p:spTree`.
    ///
    /// Reads the tree in place: no `Shape` facade is built and no array is
    /// materialised, so asking for the count of a hundred-shape slide costs a
    /// hundred name comparisons rather than a hundred allocations.
    public var count: Int {
        guard let spTree = existingContainer else { return 0 }
        return Self.childCount(of: spTree)
    }

    /// The shape at `index` in z-order, built by walking to that one child of
    /// `p:spTree` — exactly one facade per subscript, never the whole slide.
    /// That is what keeps the obvious `for i in 0..<shapes.count { shapes[i] }`
    /// from allocating a shape list per iteration.
    ///
    /// Traps on an out-of-range index, as indexing the array `all` returns
    /// always has.
    public subscript(index: Int) -> Shape {
        guard let spTree = existingContainer,
              let element = Self.childElement(of: spTree, at: index) else {
            preconditionFailure("shape index \(index) out of range")
        }
        return Self.make(element, part: part, package: package)
    }

    public func makeIterator() -> IndexingIterator<[Shape]> {
        all.makeIterator()
    }

    // MARK: - Adding

    /// Add a text box: no fill, no outline, text does not wrap-shrink.
    @discardableResult
    public func addTextBox(_ frame: Rect) throws -> Shape {
        let sp = try makeSp(name: "TextBox", frame: frame, textBox: true)
        let spPr = sp.firstChild(named: "p:spPr")!
        spPr.appendElement(Fill.none.makeElement())
        spPr.appendElement(Line.makeElement(nil))
        try appendShapeElement(sp)
        part.markDirty()
        return Shape(element: sp, part: part, package: package)
    }

    /// Add an autoshape with a preset geometry.
    @discardableResult
    public func addShape(
        _ geometry: ShapeGeometry, frame: Rect,
        fill: Fill, line: Line? = nil
    ) throws -> Shape {
        let sp = try makeSp(name: geometry.rawValue, frame: frame, textBox: false, geometry: geometry)
        let spPr = sp.firstChild(named: "p:spPr")!
        spPr.appendElement(try fill.fillElement(embeddingInto: part, package: package))
        spPr.appendElement(Line.makeElement(line))
        try appendShapeElement(sp)
        part.markDirty()
        return Shape(element: sp, part: part, package: package)
    }

    /// Add a rounded rectangle with an explicit corner radius (the DrawingML
    /// `roundRect` adjust value). A radius ≥ half the short side yields a full
    /// pill; the value is clamped to that maximum.
    @discardableResult
    public func addRoundedRectangle(
        _ frame: Rect, cornerRadius: EMU, fill: Fill, line: Line? = nil
    ) throws -> Shape {
        let sp = try makeSp(name: "roundRect", frame: frame, textBox: false, geometry: .roundedRectangle)
        let spPr = sp.firstChild(named: "p:spPr")!
        let minSide = Swift.min(frame.width.rawValue, frame.height.rawValue)
        if minSide > 0, let avLst = spPr.firstChild(named: "a:prstGeom")?.firstChild(named: "a:avLst") {
            // roundRect adj is the corner radius as a fraction (×100000) of the
            // shorter side, capped at 50% (a pill). Clamp in Double before Int
            // conversion so extreme cornerRadius values cannot trap.
            let rawRatio = Double(cornerRadius.rawValue) / Double(minSide) * 100_000
            let clamped = rawRatio.isFinite ? Swift.max(0.0, Swift.min(50_000.0, rawRatio)) : (rawRatio > 0 ? 50_000.0 : 0.0)
            let adj = Int(clamped.rounded())
            avLst.appendElement(XML.Element("a:gd", attributes: [("name", "adj"), ("fmla", "val \(adj)")]))
        }
        spPr.appendElement(try fill.fillElement(embeddingInto: part, package: package))
        spPr.appendElement(Line.makeElement(line))
        try appendShapeElement(sp)
        part.markDirty()
        return Shape(element: sp, part: part, package: package)
    }

    /// Add a connector (`p:cxnSp`) between two points, with optional shape
    /// connection-site attachments (`a:stCxn` / `a:endCxn`).
    @discardableResult
    public func addConnector(
        _ geometry: ConnectorGeometry = .straight,
        from start: (x: EMU, y: EMU),
        to end: (x: EMU, y: EMU),
        line: Line = Line(color: .black),
        startConnection: (shapeID: Int, index: Int)? = nil,
        endConnection: (shapeID: Int, index: Int)? = nil
    ) throws -> Connector {
        let id = try Slide.nextShapeID(of: part)
        let cxnSp = XML.Element("p:cxnSp")

        let nvCxnSpPr = XML.Element("p:nvCxnSpPr")
        nvCxnSpPr.appendElement(XML.Element("p:cNvPr", attributes: [
            ("id", String(id)), ("name", "Connector \(id)"),
        ]))
        let cNvCxnSpPr = XML.Element("p:cNvCxnSpPr")
        if let startConnection {
            cNvCxnSpPr.appendElement(XML.Element("a:stCxn", attributes: [
                ("id", String(startConnection.shapeID)),
                ("idx", String(Swift.max(0, startConnection.index))),
            ]))
        }
        if let endConnection {
            cNvCxnSpPr.appendElement(XML.Element("a:endCxn", attributes: [
                ("id", String(endConnection.shapeID)),
                ("idx", String(Swift.max(0, endConnection.index))),
            ]))
        }
        nvCxnSpPr.appendElement(cNvCxnSpPr)
        nvCxnSpPr.appendElement(XML.Element("p:nvPr"))
        cxnSp.appendElement(nvCxnSpPr)

        let minX = Swift.min(start.x.rawValue, end.x.rawValue)
        let maxX = Swift.max(start.x.rawValue, end.x.rawValue)
        let minY = Swift.min(start.y.rawValue, end.y.rawValue)
        let maxY = Swift.max(start.y.rawValue, end.y.rawValue)
        let width = Int(Swift.min(UInt(Int.max), UInt(bitPattern: maxX &- minX)))
        let height = Int(Swift.min(UInt(Int.max), UInt(bitPattern: maxY &- minY)))
        var xfrmAttrs: [(String, String)] = []
        if end.x.rawValue < start.x.rawValue { xfrmAttrs.append(("flipH", "1")) }
        if end.y.rawValue < start.y.rawValue { xfrmAttrs.append(("flipV", "1")) }

        let spPr = XML.Element("p:spPr")
        let xfrm = XML.Element("a:xfrm", attributes: xfrmAttrs)
        xfrm.appendElement(XML.Element("a:off", attributes: [
            ("x", String(minX)), ("y", String(minY)),
        ]))
        xfrm.appendElement(XML.Element("a:ext", attributes: [
            ("cx", String(width)), ("cy", String(height)),
        ]))
        spPr.appendElement(xfrm)
        let prstGeom = XML.Element("a:prstGeom", attributes: [("prst", geometry.rawValue)])
        prstGeom.appendElement(XML.Element("a:avLst"))
        spPr.appendElement(prstGeom)
        spPr.appendElement(Line.makeElement(line))
        cxnSp.appendElement(spPr)

        try appendShapeElement(cxnSp)
        part.markDirty()
        return Connector(element: cxnSp, part: part, package: package)
    }

    /// Add a group shape (`p:grpSp`). Populate children via `group.contents`.
    /// When `childSpace` is `nil`, the child coordinate space matches `frame`
    /// 1:1 so child shapes positioned inside `frame` appear without scaling.
    @discardableResult
    public func addGroup(
        _ frame: Rect,
        childSpace: Rect? = nil,
        name: String? = nil
    ) throws -> GroupShape {
        let id = try Slide.nextShapeID(of: part)
        let child = childSpace ?? frame
        let grpSp = XML.Element("p:grpSp")

        let nvGrpSpPr = XML.Element("p:nvGrpSpPr")
        nvGrpSpPr.appendElement(XML.Element("p:cNvPr", attributes: [
            ("id", String(id)), ("name", name ?? "Group \(id)"),
        ]))
        nvGrpSpPr.appendElement(XML.Element("p:cNvGrpSpPr"))
        nvGrpSpPr.appendElement(XML.Element("p:nvPr"))
        grpSp.appendElement(nvGrpSpPr)

        let grpSpPr = XML.Element("p:grpSpPr")
        let xfrm = XML.Element("a:xfrm")
        xfrm.appendElement(XML.Element("a:off", attributes: [
            ("x", String(frame.x.rawValue)), ("y", String(frame.y.rawValue)),
        ]))
        xfrm.appendElement(XML.Element("a:ext", attributes: [
            ("cx", String(Swift.max(0, frame.width.rawValue))),
            ("cy", String(Swift.max(0, frame.height.rawValue))),
        ]))
        xfrm.appendElement(XML.Element("a:chOff", attributes: [
            ("x", String(child.x.rawValue)), ("y", String(child.y.rawValue)),
        ]))
        xfrm.appendElement(XML.Element("a:chExt", attributes: [
            ("cx", String(Swift.max(0, child.width.rawValue))),
            ("cy", String(Swift.max(0, child.height.rawValue))),
        ]))
        grpSpPr.appendElement(xfrm)
        grpSp.appendElement(grpSpPr)

        try appendShapeElement(grpSp)
        part.markDirty()
        return GroupShape(element: grpSp, part: part, package: package)
    }

    /// Add a freeform custom-geometry shape (`p:sp` with `a:custGeom`).
    @discardableResult
    public func addFreeform(
        _ frame: Rect,
        path: FreeformPath,
        fill: Fill = .none,
        line: Line? = Line(color: .black)
    ) throws -> Shape {
        guard !path.commands.isEmpty else {
            throw RostrumError.packageInvalid("freeform path must contain at least one command")
        }
        let sp = try makeSp(name: "Freeform", frame: frame, textBox: false)
        let spPr = sp.firstChild(named: "p:spPr")!
        spPr.removeChildren(named: "a:prstGeom")
        spPr.appendElement(path.makeCustGeomElement())
        spPr.appendElement(try fill.fillElement(embeddingInto: part, package: package))
        spPr.appendElement(Line.makeElement(line))
        try appendShapeElement(sp)
        part.markDirty()
        return Shape(element: sp, part: part, package: package)
    }

    /// The shared `p:sp` skeleton: non-visual properties, transform, geometry,
    /// and an empty text body (PowerPoint expects one on every sp).
    private func makeSp(
        name: String, frame: Rect, textBox: Bool,
        geometry: ShapeGeometry = .rectangle
    ) throws -> XML.Element {
        let id = try Slide.nextShapeID(of: part)
        let sp = XML.Element("p:sp")

        let nvSpPr = XML.Element("p:nvSpPr")
        nvSpPr.appendElement(XML.Element("p:cNvPr", attributes: [
            ("id", String(id)), ("name", "\(name) \(id)"),
        ]))
        nvSpPr.appendElement(XML.Element(
            "p:cNvSpPr", attributes: textBox ? [("txBox", "1")] : []))
        nvSpPr.appendElement(XML.Element("p:nvPr"))
        sp.appendElement(nvSpPr)

        let spPr = XML.Element("p:spPr")
        let xfrm = XML.Element("a:xfrm")
        xfrm.appendElement(XML.Element("a:off", attributes: [
            ("x", String(frame.x.rawValue)), ("y", String(frame.y.rawValue)),
        ]))
        // a:ext is ST_PositiveCoordinate — a negative extent from an over-inset
        // layout is schema-invalid and makes PowerPoint offer to "repair". Clamp
        // it away at the one point every shape's size is written.
        xfrm.appendElement(XML.Element("a:ext", attributes: [
            ("cx", String(Swift.max(0, frame.width.rawValue))), ("cy", String(Swift.max(0, frame.height.rawValue))),
        ]))
        spPr.appendElement(xfrm)
        let prstGeom = XML.Element("a:prstGeom", attributes: [("prst", geometry.rawValue)])
        prstGeom.appendElement(XML.Element("a:avLst"))
        spPr.appendElement(prstGeom)
        sp.appendElement(spPr)

        let txBody = XML.Element("p:txBody")
        // txBody's children live in the DRAWINGML namespace: a:bodyPr, not
        // p:bodyPr — renderers silently drop the whole shape otherwise.
        let bodyPr = XML.Element("a:bodyPr")
        if textBox {
            bodyPr[attribute: "wrap"] = "square"
        }
        bodyPr[attribute: "rtlCol"] = "0"
        // Shrink text to fit its box rather than spill past the edges. This is the
        // single guard against overflow across every builder (long bullets, step
        // captions, headers); PowerPoint and LibreOffice both honor it.
        bodyPr.appendElement(XML.Element("a:normAutofit"))
        txBody.appendElement(bodyPr)
        txBody.appendElement(XML.Element("a:lstStyle"))
        txBody.appendElement(XML.Element("a:p"))
        sp.appendElement(txBody)

        return sp
    }
}

/// One child of a shape tree: an autoshape or text box (`p:sp`), or — via a
/// subclass — a `Picture`, `TableFrame`, `ChartFrame`, `DiagramFrame`,
/// `GroupShape` or `Connector`.
///
/// Public but not `open`: Rostrum owns every subclass, so `as?` narrowing is
/// exhaustive in practice while the taxonomy stays free to grow in a minor
/// version. `kind` is the cheap discriminator when you only need to filter.
public class Shape {
    package let element: XML.Element
    let part: Part
    /// The owning package, when known — required to embed image fills. `nil` for
    /// shapes built without package context (chart/SmartArt graphic frames).
    let package: OPCPackage?

    init(element: XML.Element, part: Part, package: OPCPackage? = nil) {
        self.element = element
        self.part = part
        self.package = package
        #if DEBUG
        Shape.facadeTally?.record()
        #endif
    }

    /// What this shape is — the cheap discriminator, derived from the element
    /// name (plus the payload URI for graphic frames) without building a
    /// facade. Narrow to a typed subclass with `as?` when you need its API.
    public var kind: ShapeKind { ShapeKind(element: element) }

    private var cNvPr: XML.Element? {
        for node in element.children {
            if case .element(let first) = node {
                return first.firstChild(named: "p:cNvPr")
            }
        }
        return nil
    }

    /// The shape id (`p:cNvPr@id`), unique within the slide.
    public var shapeID: Int? {
        cNvPr?[attribute: "id"].flatMap { Int($0) }
    }

    /// The `p:spPr` this shape can legally carry, created on demand — nil for
    /// graphic frames and groups, whose content models have none. Setters
    /// only: a *read* must never create XML (see `ShapeTransform`).
    private var mutableSpPr: XML.Element? {
        ShapeTransform.mutableShapeProperties(of: element)
    }

    /// The shape's name (`p:cNvPr@name`), read through whichever non-visual
    /// container this element kind uses — `p:nvSpPr` for an autoshape,
    /// `p:nvPicPr` for a picture, and so on. It is always the first child.
    public var name: String {
        get { cNvPr?[attribute: "name"] ?? "" }
        set {
            cNvPr?[attribute: "name"] = newValue
            part.markDirty()
        }
    }

    /// The transform written on this shape, or nil when it carries none — a
    /// placeholder inheriting its geometry from the layout, or a graphic frame
    /// that has not been positioned. Use this to tell "no transform" apart
    /// from a genuine zero rectangle; `Slide.effectiveFrame(of:)` resolves
    /// placeholder inheritance.
    public var explicitFrame: Rect? {
        ShapeTransform.rect(ShapeTransform.element(of: element))
    }

    /// Position and size, zero when the shape carries no transform.
    ///
    /// Reads the transform from wherever this element kind keeps it — a
    /// graphic frame's lives in `p:xfrm`, not `p:spPr/a:xfrm` — and writing to
    /// a kind with no legal home for one is a no-op rather than invalid XML.
    public var frame: Rect {
        get { explicitFrame ?? Rect(x: .zero, y: .zero, width: .zero, height: .zero) }
        set {
            guard let xfrm = ShapeTransform.mutableElement(of: element) else { return }
            let off = xfrm.getOrAddChild("a:off", beforeAnyOf: ["a:ext", "a:chOff", "a:chExt"])
            off[attribute: "x"] = String(newValue.x.rawValue)
            off[attribute: "y"] = String(newValue.y.rawValue)
            let ext = xfrm.getOrAddChild("a:ext", beforeAnyOf: ["a:chOff", "a:chExt"])
            ext[attribute: "cx"] = String(Swift.max(0, newValue.width.rawValue))
            ext[attribute: "cy"] = String(Swift.max(0, newValue.height.rawValue))
            part.markDirty()
        }
    }

    /// Rotation in degrees, clockwise.
    public var rotation: Double {
        get { ShapeTransform.rotation(of: element) }
        set {
            guard let xfrm = ShapeTransform.mutableElement(of: element) else { return }
            guard newValue.isFinite else {
                xfrm[attribute: "rot"] = nil
                part.markDirty()
                return
            }
            let scaled = (newValue * 60_000).rounded()
            let angle: Int
            if !scaled.isFinite || scaled > Double(Int32.max) || scaled < Double(Int32.min) {
                let wrapped = newValue.truncatingRemainder(dividingBy: 360)
                let wrappedScaled = (wrapped * 60_000).rounded()
                angle = wrappedScaled.isFinite ? Int(wrappedScaled) : 0
            } else {
                angle = Int(scaled)
            }
            xfrm[attribute: "rot"] = angle == 0 ? nil : String(angle)
            part.markDirty()
        }
    }

    /// - Throws: `RostrumError.packageInvalid` when this shape has no
    ///   `p:spPr` to put a fill in — graphic frames (charts, tables, SmartArt)
    ///   and groups. Style those through their own content instead.
    public func setFill(_ fill: Fill) throws {
        let supportsFill: Bool
        switch element.name {
        case "p:sp", "p:pic", "p:cxnSp", "p:grpSp":
            supportsFill = true
        default:
            supportsFill = false
        }
        guard supportsFill else {
            throw RostrumError.packageInvalid("\(element.name) has no p:spPr to fill")
        }
        let fillElement = try fill.fillElement(embeddingInto: part, package: package)
        guard let spPr = mutableSpPr ?? ShapeTransform.mutableGroupProperties(of: element) else {
            throw RostrumError.packageInvalid("\(element.name) has no properties container to fill")
        }
        for name in Fill.choiceNames { spPr.removeChildren(named: name) }
        spPr.insertChild(fillElement,
                         beforeAnyOf: ["a:ln", "a:effectLst", "a:effectDag", "a:scene3d", "a:sp3d", "a:extLst"])
        part.markDirty()
    }

    /// A no-op on graphic frames and groups, which have no `p:spPr`.
    public func setLine(_ line: Line?) {
        guard let spPr = mutableSpPr else { return }
        spPr.removeChildren(named: "a:ln")
        spPr.insertChild(Line.makeElement(line), beforeAnyOf: ["a:effectLst", "a:effectDag", "a:scene3d", "a:sp3d", "a:extLst"])
        part.markDirty()
    }

    /// A standard soft drop shadow (blur 40pt-ish, 45° down-right, 35% black).
    /// A no-op on graphic frames and groups, which have no `p:spPr`.
    public func enableSoftShadow() {
        guard let spPr = mutableSpPr else { return }
        spPr.removeChildren(named: "a:effectLst")
        spPr.removeChildren(named: "a:effectDag")
        let effectLst = XML.Element("a:effectLst")
        let shadow = XML.Element("a:outerShdw", attributes: [
            ("blurRad", "254000"), ("dist", "50800"), ("dir", "2700000"),
            ("rotWithShape", "0"),
        ])
        shadow.appendElement(Color.black.srgbElement(alpha: 0.35))
        effectLst.appendElement(shadow)
        spPr.insertChild(effectLst, beforeAnyOf: ["a:scene3d", "a:sp3d", "a:extLst"])
        part.markDirty()
    }

    /// True when the shape uses custom geometry (`a:custGeom`), such as a freeform path.
    public var isCustomGeometry: Bool {
        element.firstChild(named: "p:spPr")?.firstChild(named: "a:custGeom") != nil
    }

    /// Literal adjustment guides (`a:prstGeom/a:avLst/a:gd` with `fmla="val N"`)
    /// keyed by guide name (`"adj"`, `"adj1"`, `"adj2"`, …). Pure read.
    public var adjustments: [String: Int] {
        guard let avLst = element.firstChild(named: "p:spPr")?
            .firstChild(named: "a:prstGeom")?.firstChild(named: "a:avLst") else { return [:] }
        var result: [String: Int] = [:]
        for gd in avLst.children(named: "a:gd") {
            guard let name = gd[attribute: "name"], !name.isEmpty,
                  let fmla = gd[attribute: "fmla"] else { continue }
            let parts = fmla.split(whereSeparator: \.isWhitespace)
            if parts.count == 2, parts[0] == "val", let val = Int(parts[1]) {
                result[name] = val
            }
        }
        return result
    }

    /// Read a single literal adjustment guide (`"adj"`, `"adj1"`, …) on `a:prstGeom/a:avLst`.
    public func adjustment(_ name: String) -> Int? {
        adjustments[name]
    }

    /// Set or remove a literal adjustment guide (`fmla="val N"`) on `a:prstGeom/a:avLst`.
    /// Passing `nil` removes the named guide so PowerPoint's preset default applies.
    public func setAdjustment(_ name: String, value: Int?) {
        // Only shape kinds that legally carry p:spPr can hold adjustments, and shapes
        // without an existing p:spPr/a:prstGeom (such as inherited placeholders) must no-op.
        guard element.name == "p:sp" || element.name == "p:pic" || element.name == "p:cxnSp",
              let prstGeom = element.firstChild(named: "p:spPr")?.firstChild(named: "a:prstGeom") else { return }
        let avLst = prstGeom.getOrAddChild("a:avLst")
        if let value {
            if let existing = avLst.children(named: "a:gd").first(where: { $0[attribute: "name"] == name }) {
                existing[attribute: "fmla"] = "val \(value)"
            } else {
                avLst.appendElement(XML.Element("a:gd", attributes: [
                    ("name", name), ("fmla", "val \(value)"),
                ]))
            }
        } else {
            avLst.children.removeAll { node in
                guard case .element(let el) = node else { return false }
                return el.name == "a:gd" && el[attribute: "name"] == name
            }
        }
        part.markDirty()
    }

    /// The click hyperlink target on this shape (`p:cNvPr/a:hlinkClick`), resolved
    /// through the owning part's relationships (or the `action` URI when no relationship is used).
    public var hyperlink: String? {
        guard let hlink = cNvPr?.firstChild(named: "a:hlinkClick") else { return nil }
        if let rId = hlink[attribute: "r:id"], !rId.isEmpty,
           let target = part.rels.relationship(withId: rId)?.target {
            return target
        }
        return hlink[attribute: "action"]
    }

    /// Turn this shape (autoshape, picture, connector, or group) into an external
    /// click hyperlink (`p:cNvPr/a:hlinkClick`), or pass `nil` to remove the link.
    public func setHyperlink(_ url: String?) {
        guard let cNvPr else { return }
        cNvPr.removeChildren(named: "a:hlinkClick")
        if let url {
            let rId = part.rels.add(type: RelType.hyperlink, target: url, isExternal: true)
            cNvPr.insertChild(
                XML.Element("a:hlinkClick", attributes: [("r:id", rId)]),
                beforeAnyOf: ["a:hlinkHover", "a:extLst"])
        }
        part.markDirty()
    }

    /// Link this shape to another slide in the same deck (`ppaction://hlinksldjump`).
    public func setSlideLink(to slide: Slide) {
        guard let cNvPr else { return }
        let rId = part.rels.add(type: RelType.slide,
                                target: part.uri.relativeReference(to: slide.part.uri))
        cNvPr.removeChildren(named: "a:hlinkClick")
        cNvPr.insertChild(
            XML.Element("a:hlinkClick", attributes: [
                ("r:id", rId), ("action", "ppaction://hlinksldjump"),
            ]),
            beforeAnyOf: ["a:hlinkHover", "a:extLst"])
        part.markDirty()
    }

    /// Link this shape to a built-in slide show navigation action (next/previous/first/last/endShow).
    public func setActionLink(_ action: SlideAction) {
        guard let cNvPr else { return }
        cNvPr.removeChildren(named: "a:hlinkClick")
        cNvPr.insertChild(
            XML.Element("a:hlinkClick", attributes: [
                ("r:id", ""), ("action", action.rawValue),
            ]),
            beforeAnyOf: ["a:hlinkHover", "a:extLst"])
        part.markDirty()
    }

    /// The shape's text body. Every Rostrum-created shape has one.
    public var textFrame: TextFrame? {
        element.firstChild(named: "p:txBody").map { TextFrame(txBody: $0, part: part, package: package, shapeElement: element) }
    }
}

/// Built-in PowerPoint slide-show navigation actions (`a:hlinkClick@action`).
public enum SlideAction: String, Sendable, CaseIterable, Equatable {
    case nextSlide = "ppaction://hlinkshowjump?jump=nextslide"
    case previousSlide = "ppaction://hlinkshowjump?jump=previousslide"
    case firstSlide = "ppaction://hlinkshowjump?jump=firstslide"
    case lastSlide = "ppaction://hlinkshowjump?jump=lastslide"
    case endShow = "ppaction://hlinkshowjump?jump=endshow"
}

#if DEBUG
extension Shape {
    /// A tally of `Shape` facade constructions.
    ///
    /// The point of reading `p:spTree` in place is a cost model: `count`
    /// builds no facade at all and `subscript` builds exactly one. That is a
    /// structural claim, and no wall clock can check it — this is the seam
    /// that lets a test check it directly.
    ///
    /// Task-local, so a suite running its tests in parallel cannot perturb one
    /// reading with another test's shapes, and debug-only, so a shipping build
    /// carries neither the storage nor the lookup.
    final class FacadeTally: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0

        var built: Int {
            lock.lock()
            defer { lock.unlock() }
            return value
        }

        func record() {
            lock.lock()
            defer { lock.unlock() }
            value += 1
        }
    }

    @TaskLocal static var facadeTally: FacadeTally?
}
#endif
