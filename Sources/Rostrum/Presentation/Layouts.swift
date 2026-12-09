import Foundation

/// A slide layout.
public final class SlideLayout {
    public let part: Part
    let package: OPCPackage

    init(part: Part, package: OPCPackage) {
        self.part = part
        self.package = package
    }

    /// "Title Slide", "Blank", … (from `p:cSld@name`).
    public var name: String {
        (try? part.dom())?.firstChild(named: "p:cSld")?[attribute: "name"] ?? ""
    }

    /// The `p:sldLayout@type` token: "title", "obj", "secHead", "blank", …
    public var type: String? {
        (try? part.dom())?[attribute: "type"]
    }
}

extension Presentation {
    /// The first master's layouts, in `sldLayoutIdLst` order.
    public var layouts: [SlideLayout] {
        guard let master = try? firstPresentationMaster(presentationPart, in: package),
              let dom = try? master.dom(),
              let list = dom.firstChild(named: "p:sldLayoutIdLst") else { return [] }
        return list.childElements.compactMap { entry in
            guard let rId = entry[attribute: "r:id"],
                  let rel = master.rels.relationship(withId: rId),
                  let part = try? package.part(at: PackURI.resolve(target: rel.target, relativeTo: master.uri.baseURI))
            else { return nil }
            return SlideLayout(part: part, package: package)
        }
    }

    /// First layout with the given `p:sldLayout@type` token
    /// ("title", "obj", "secHead", "blank").
    public func layout(type: String) -> SlideLayout? {
        layouts.first { $0.type == type }
    }

    public func layout(named name: String) -> SlideLayout? {
        layouts.first { $0.name == name }
    }
}

/// Master relationships are an unordered lookup table. The presentation's
/// master-id list supplies the display order used by every public accessor.
func firstPresentationMaster(_ presentationPart: Part, in package: OPCPackage) throws -> Part {
    guard let entry = try presentationPart.dom().firstChild(named: "p:sldMasterIdLst")?.children(named: "p:sldMasterId").first,
          let id = entry[attribute: "r:id"],
          let relationship = presentationPart.rels.relationship(withId: id),
          relationship.type == RelType.slideMaster, !relationship.isExternal else {
        throw RostrumError.packageInvalid("presentation has no resolvable first slide master")
    }
    return try package.part(at: PackURI.resolve(target: relationship.target, relativeTo: presentationPart.uri.baseURI))
}

extension Slides {
    /// Add a slide based on `layout`, **cloning the layout's placeholder shapes
    /// onto it**, and return it.
    ///
    /// This is the adder that copies: the new slide gets a placeholder shape for
    /// each of the layout's (title, body, …), ready for a caller to fill in, so
    /// the slide looks like the layout out of the box. For a slide that is bound
    /// to the layout but carries *none* of its placeholder shapes — the canvas
    /// for builders that draw everything themselves — use `addBound(to:)`.
    ///
    /// Cloning is synthesis, not copying (python-pptx semantics): each layout
    /// placeholder — except the latent date/footer/slide-number types — yields
    /// a fresh minimal `p:sp` carrying only the `p:ph` binding (type/idx/
    /// orient/sz), an empty `p:spPr` (geometry inherits), and an empty text
    /// body for text-bearing types. Copying layout geometry or prompt text
    /// would break inheritance.
    @discardableResult
    public func add(clonedFrom layout: SlideLayout) throws -> Slide {
        try validateLayout(layout)
        let specs = try Placeholders.cloneSpecs(from: layout.part)
        let slide = try add(boundToLayoutPart: layout.part)
        try Placeholders.append(specs, to: slide.part)
        return slide
    }

    /// Renamed to `add(clonedFrom:)`, whose label states plainly that it copies
    /// the layout's placeholder shapes — so it can no longer be confused with
    /// `addBound(to:)`, which copies nothing.
    @available(*, deprecated, renamed: "add(clonedFrom:)")
    @discardableResult
    public func add(layout: SlideLayout) throws -> Slide {
        try add(clonedFrom: layout)
    }
}

extension Slides {
    /// Add a slide **bound to `layout` but with none of its placeholder shapes
    /// copied**, and return it.
    ///
    /// This is the adder that copies nothing: the new slide has the layout
    /// relationship set — so a shape a caller marks as the title has a layout
    /// declaring one to inherit from, and PowerPoint reads the slide as titled —
    /// but the layout's own placeholder shapes are left off it. For a slide that
    /// *does* carry a copy of each of the layout's placeholders, use
    /// `add(clonedFrom:)`.
    ///
    /// For builders that place every shape themselves: they need the *binding*,
    /// not the layout's empty placeholder shapes, which would otherwise sit on
    /// top of the drawn ones showing "Click to add title".
    @discardableResult
    func addBound(to layout: SlideLayout) throws -> Slide {
        try validateLayout(layout)
        return try add(boundToLayoutPart: layout.part)
    }

    private func validateLayout(_ layout: SlideLayout) throws {
        guard layout.package === package,
              (try? package.part(at: layout.part.uri)) === layout.part else {
            throw RostrumError.packageInvalid("slide layout does not belong to this presentation")
        }
    }
}

public extension Shape {
    /// Make this shape the slide's title (or any other placeholder).
    ///
    /// Rostrum's builders position every shape on their own grid, which is why
    /// they drew the title as a plain text box — and a deck of plain text boxes
    /// has no titles at all as far as PowerPoint is concerned: nothing in the
    /// outline view, nothing in the slide navigator, nothing for a screen
    /// reader, and nothing for anything that summarises a deck. Adding the
    /// `p:ph` binding costs no pixels — the explicit `a:xfrm` still wins — and
    /// buys back every one of those.
    ///
    /// - Parameters:
    ///   - type: `"title"`, `"ctrTitle"`, `"subTitle"`, `"body"`, …
    ///   - idx: the layout placeholder index, for the types that carry one.
    func markAsPlaceholder(type: String, idx: Int? = nil) {
        guard let nvSpPr = element.childElements.first,
              let nvPr = nvSpPr.firstChild(named: "p:nvPr") else { return }
        // Never two of them: a second p:ph on one shape is invalid, and a
        // rebuild that marked twice would produce it.
        nvPr.children.removeAll { node in
            if case .element(let child) = node, child.name == "p:ph" { return true }
            return false
        }
        var attributes = [(String, String)]()
        if !type.isEmpty { attributes.append(("type", type)) }
        if let idx { attributes.append(("idx", String(idx))) }
        nvPr.insertChild(XML.Element("p:ph", attributes: attributes))
        part.markDirty()
    }
}

enum Placeholders {
    /// Layout ph types never cloned onto slides.
    static let latentTypes: Set<String> = ["dt", "ftr", "sldNum"]
    /// Types whose clone carries an empty text body.
    static let textTypes: Set<String> = ["title", "ctrTitle", "subTitle", "body", "obj"]

    static let basenames: [String: String] = [
        "title": "Title", "ctrTitle": "Title", "subTitle": "Subtitle",
        "body": "Text Placeholder", "obj": "Content Placeholder",
        "chart": "Chart Placeholder", "tbl": "Table Placeholder",
        "pic": "Picture Placeholder", "clipArt": "ClipArt Placeholder",
        "media": "Media Placeholder", "dgm": "SmartArt Placeholder",
        "dt": "Date Placeholder", "ftr": "Footer Placeholder",
        "sldNum": "Slide Number Placeholder", "hdr": "Header Placeholder",
    ]

    struct CloneSpec {
        let type: String
        let attributes: [(name: String, value: String)]
    }

    static func cloneSpecs(from layoutPart: Part) throws -> [CloneSpec] {
        let layoutDOM = try layoutPart.dom()
        guard let layoutTree = layoutDOM.firstChild(named: "p:cSld")?.firstChild(named: "p:spTree") else {
            return []
        }
        var specs: [CloneSpec] = []
        for sp in layoutTree.children(named: "p:sp") {
            guard let ph = phElement(of: sp) else { continue }
            let type = ph[attribute: "type"] ?? "obj"
            if latentTypes.contains(type) { continue }
            specs.append(CloneSpec(type: type, attributes: ph.attributes))
        }
        return specs
    }

    static func append(_ specs: [CloneSpec], to slidePart: Part) throws {
        guard !specs.isEmpty else { return }
        let slideTree = try Slide.spTree(of: slidePart)

        for spec in specs {
            let id = try Slide.nextShapeID(of: slidePart)
            let basename = basenames[spec.type] ?? "Placeholder"

            let clone = XML.Element("p:sp")
            let nvSpPr = XML.Element("p:nvSpPr")
            nvSpPr.appendElement(XML.Element("p:cNvPr", attributes: [
                ("id", String(id)), ("name", "\(basename) \(id - 1)"),
            ]))
            let cNvSpPr = XML.Element("p:cNvSpPr")
            cNvSpPr.appendElement(XML.Element("a:spLocks", attributes: [("noGrp", "1")]))
            nvSpPr.appendElement(cNvSpPr)
            let nvPr = XML.Element("p:nvPr")
            // Copy the ph binding attributes exactly as present (our templates
            // only carry non-default attributes, matching write-omission).
            nvPr.appendElement(XML.Element("p:ph", attributes: spec.attributes))
            nvSpPr.appendElement(nvPr)
            clone.appendElement(nvSpPr)
            clone.appendElement(XML.Element("p:spPr"))
            if textTypes.contains(spec.type) {
                let txBody = XML.Element("p:txBody")
                txBody.appendElement(XML.Element("a:bodyPr"))
                txBody.appendElement(XML.Element("a:lstStyle"))
                txBody.appendElement(XML.Element("a:p"))
                clone.appendElement(txBody)
            }
            slideTree.insertChild(clone, beforeAnyOf: ["p:extLst"])
        }
        slidePart.markDirty()
    }

    static func clone(from layoutPart: Part, to slidePart: Part) throws {
        let specs = try cloneSpecs(from: layoutPart)
        try append(specs, to: slidePart)
    }

    /// The `p:ph` binding, read through whichever non-visual container this
    /// element kind uses — `p:nvSpPr`, `p:nvPicPr`, `p:nvGraphicFramePr`,
    /// `p:nvCxnSpPr` or `p:nvGrpSpPr`, always the first child. A picture or a
    /// table dropped into a content placeholder is a placeholder too.
    static func phElement(of sp: XML.Element) -> XML.Element? {
        sp.childElements.first?.firstChild(named: "p:nvPr")?.firstChild(named: "p:ph")
    }
}

extension Shape {
    /// The placeholder binding, if this shape is a placeholder.
    /// Absent attributes resolve to their schema defaults (type "obj", idx 0).
    public var placeholder: (type: String, idx: Int)? {
        guard let ph = Placeholders.phElement(of: element) else { return nil }
        return (ph[attribute: "type"] ?? "obj", ph[attribute: "idx"].flatMap { Int($0) } ?? 0)
    }
}

extension Slide {
    /// The slide's placeholder shapes, in document order.
    public var placeholders: [Shape] {
        shapes.all.filter { $0.placeholder != nil }
    }

    /// The title placeholder: first placeholder with idx 0, whether its type
    /// is `title` or `ctrTitle`.
    public var title: Shape? {
        placeholders.first { $0.placeholder?.idx == 0 }
    }

    public func placeholder(idx: Int) -> Shape? {
        placeholders.first { $0.placeholder?.idx == idx }
    }

    /// A shape's effective frame after placeholder inheritance:
    /// its own transform when present, else the layout's matching placeholder
    /// (by idx), else the master's (by reduced type). Returns nil for an
    /// orphan placeholder with no geometry anywhere in the chain.
    public func effectiveFrame(of shape: Shape) -> Rect? {
        if let own = explicitFrame(of: shape.element) { return own }
        for source in inheritedPlaceholders(of: shape) {
            if let frame = explicitFrame(of: source.element) { return frame }
        }
        return nil
    }

    /// The layout and master placeholders a slide placeholder inherits from,
    /// nearest first: the layout's matching idx, then the master's matching
    /// reduced type. Empty for a non-placeholder or a broken chain.
    func inheritedPlaceholders(of shape: Shape) -> [(element: XML.Element, part: Part)] {
        guard let ph = shape.placeholder,
              let layoutRel = part.rels.first(ofType: RelType.slideLayout),
              let layoutPart = try? package.part(
                at: PackURI.resolve(target: layoutRel.target, relativeTo: part.uri.baseURI)),
              // Slide → layout: match on idx only.
              let layoutSp = try? placeholderSp(in: layoutPart, matching: { lph in
                  (lph[attribute: "idx"].flatMap { Int($0) } ?? 0) == ph.idx
              })
        else { return [] }
        // Layout → master: match on reduced type.
        let layoutType = Placeholders.phElement(of: layoutSp)?[attribute: "type"] ?? "obj"
        let masterType = Self.masterTypeReduction[layoutType] ?? "body"
        guard let masterRel = layoutPart.rels.first(ofType: RelType.slideMaster),
              let masterPart = try? package.part(
                at: PackURI.resolve(target: masterRel.target, relativeTo: layoutPart.uri.baseURI)),
              let masterSp = try? placeholderSp(in: masterPart, matching: { mph in
                  (mph[attribute: "type"] ?? "obj") == masterType
              })
        else { return [(element: layoutSp, part: layoutPart)] }
        return [(element: layoutSp, part: layoutPart), (element: masterSp, part: masterPart)]
    }

    static let masterTypeReduction: [String: String] = [
        "body": "body", "chart": "body", "clipArt": "body", "dgm": "body",
        "media": "body", "obj": "body", "pic": "body", "subTitle": "body", "tbl": "body",
        "ctrTitle": "title", "title": "title",
        "dt": "dt", "ftr": "ftr", "sldNum": "sldNum",
    ]

    /// Scans every shape-tree child, not just `p:sp`: layouts and masters put
    /// placeholders on pictures and graphic frames too.
    private func placeholderSp(
        in phPart: Part, matching predicate: (XML.Element) -> Bool
    ) throws -> XML.Element? {
        guard let tree = Slide.existingSpTree(of: phPart) else { return nil }
        for element in tree.childElements {
            // The tree's own properties are not shapes.
            switch element.name {
            case "p:nvGrpSpPr", "p:grpSpPr", "p:extLst": continue
            default: break
            }
            guard let ph = Placeholders.phElement(of: element), predicate(ph) else { continue }
            return element
        }
        return nil
    }

    /// The transform written on an element, through the same per-kind
    /// dispatch `Shape.explicitFrame` uses — so a chart, table or group
    /// reports the geometry it actually carries instead of nil.
    private func explicitFrame(of sp: XML.Element) -> Rect? {
        ShapeTransform.rect(ShapeTransform.element(of: sp))
    }
}
