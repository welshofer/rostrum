import Foundation

/// One slide — a facade over its part's DOM.
///
/// Ownership note: facades hold strong references to the stable object graph
/// (`Part`, `OPCPackage`) and never back-reference the transient facade that
/// created them — `deck.slides[0].shapes.addTextBox(…)` must be safe even
/// though the intermediate `Slide` dies mid-expression.
public final class Slide {
    public let part: Part
    /// The owning package — needed to create related parts (notes, comments,
    /// images) on demand. Strong reference; the package never points back.
    let package: OPCPackage

    init(part: Part, package: OPCPackage) {
        self.part = part
        self.package = package
    }

    /// The shape tree: iterate existing shapes, add text boxes, autoshapes
    /// and pictures.
    public var shapes: ShapeCollection {
        ShapeCollection(part: part, package: package)
    }

    func cSld() throws -> XML.Element {
        try Slide.cSld(of: part)
    }

    func spTree() throws -> XML.Element {
        try Slide.spTree(of: part)
    }

    static func cSld(of part: Part) throws -> XML.Element {
        try part.dom().getOrAddChild("p:cSld", beforeAnyOf: ["p:clrMapOvr", "p:transition", "p:timing", "p:extLst"])
    }

    static func spTree(of part: Part) throws -> XML.Element {
        try cSld(of: part).getOrAddChild("p:spTree")
    }

    /// The shape tree if the part has one. Unlike `spTree(of:)`, which is
    /// `getOrAddChild`-based and would inject `p:cSld`/`p:spTree` into the DOM
    /// on a pure read, this creates nothing — every read path uses it, so
    /// enumerating an untouched part leaves it byte-identical.
    static func existingSpTree(of part: Part) -> XML.Element? {
        (try? part.dom())?.firstChild(named: "p:cSld")?.firstChild(named: "p:spTree")
    }

    /// True when the slide carries a slide-entry transition (`p:transition`).
    public var hasTransition: Bool {
        (try? part.dom())?.firstChild(named: "p:transition") != nil
    }

    /// The slide's entry transition (`p:transition`), or `nil` when none is set.
    ///
    /// Reading is non-mutating and leaves untouched slide parts byte-identical.
    /// Writing inserts or updates `p:transition` in `CT_Slide` schema order
    /// (`beforeAnyOf: ["p:timing", "p:extLst"]`) while preserving any sound
    /// action (`p:sndAc`), extensions (`p:extLst`), or animation timing (`p:timing`).
    public var transition: SlideTransition? {
        get {
            (try? part.dom())?.firstChild(named: "p:transition").map(SlideTransition.init(element:))
        }
        set {
            guard let root = try? part.dom() else { return }
            if let newValue {
                let element = root.getOrAddChild("p:transition", beforeAnyOf: ["p:timing", "p:extLst"])
                newValue.apply(to: element)
            } else {
                root.removeChildren(named: "p:transition")
            }
            part.markDirty()
        }
    }

    /// True when the slide carries an animation or media timing tree (`p:timing`).
    public var hasTiming: Bool {
        (try? part.dom())?.firstChild(named: "p:timing") != nil
    }

    /// The slide's own solid background colour, if it sets one.
    ///
    /// `setBackground` had no counterpart, so a caller could write a background
    /// but never ask what one was — which makes "build a new slide that looks
    /// like this deck" impossible to do faithfully. Plenty of real decks carry
    /// their look on the slide rather than in the theme: a Keynote export puts
    /// `<p:bg><a:solidFill><a:srgbClr val="000000"/>` on every slide while the
    /// theme's `dk1`/`lt1` stay at the Office defaults, so a reader consulting
    /// only the theme concludes the deck is light.
    ///
    /// Nil when the slide inherits its background, or sets a gradient or
    /// picture fill rather than a solid one — this answers one narrow question
    /// and says nothing when the answer is not simple.
    public var solidBackground: Color? {
        guard let bg = (try? part.dom())?
            .firstChild(named: "p:cSld")?
            .firstChild(named: "p:bg")?
            .firstChild(named: "p:bgPr")?
            .firstChild(named: "a:solidFill") else { return nil }
        return BackgroundResolver.colour(in: bg, theme: resolvedTheme)
    }

    /// Set the slide's background fill (`p:bg`, always the first child of
    /// `p:cSld`).
    public func setBackground(_ fill: Fill) throws {
        let cSld = try cSld()
        let fillElement = try fill.fillElement(embeddingInto: part, package: package)
        cSld.removeChildren(named: "p:bg")
        let bg = XML.Element("p:bg")
        let bgPr = XML.Element("p:bgPr")
        bgPr.appendElement(fillElement)
        bgPr.appendElement(XML.Element("a:effectLst"))
        bg.appendElement(bgPr)
        cSld.children.insert(.element(bg), at: 0)
        part.markDirty()
    }

    /// Container elements that cannot contain a descendant `p:cNvPr`. Note that
    /// `a:graphic`, `a:graphicData`, `p:oleObj`, `mc:AlternateContent`, and
    /// `p:extLst` are deliberately NOT skipped so embedded OLE pictures and
    /// fallback shapes remain visible to shape-ID allocation.
    private static let nonShapeIDContainers: Set<String> = [
        "p:txBody", "p:spPr", "p:grpSpPr", "p:blipFill", "p:style", "p:xfrm",
        "p:bg", "p:clrMapOvr", "p:transition", "p:timing", "p:nvPr",
        "p:cNvSpPr", "p:cNvPicPr", "p:cNvCxnSpPr", "p:cNvGraphicFramePr",
        "p:cNvGrpSpPr", "p:cNvPr",
        "a:tbl", "a:txBody", "a:p", "a:r", "a:rPr", "a:pPr", "a:bodyPr",
        "a:lstStyle", "a:xfrm", "a:prstGeom", "a:custGeom", "a:solidFill",
        "a:gradFill", "a:blipFill", "a:pattFill", "a:noFill", "a:ln",
        "a:effectLst", "a:effectDag", "a:scene3d", "a:sp3d", "a:extLst",
        "a:hlinkClick", "a:hlinkHover", "a:spLocks", "a:picLocks",
        "a:cxnSpLocks", "a:graphicFrameLocks", "a:grpSpLocks",
    ]

    /// Allocate the next free shape id on a slide (`p:cNvPr id` must be a
    /// unique nonzero uint per slide; id 1 is the root group).
    static func nextShapeID(of part: Part) throws -> Int {
        var maxID = 1
        var stack: [XML.Element] = [try part.dom()]
        while let element = stack.popLast() {
            // An id outside the format's range is IGNORED, not clamped: a
            // clamp would let one hostile id pin maxID at the ceiling and
            // permanently refuse every future shape on the slide.
            if element.name == "p:cNvPr" {
                if let id = element.boundedInt("id", in: OOXMLBounds.drawingElementID) {
                    maxID = Swift.max(maxID, id)
                }
                continue
            }
            for node in element.children {
                if case .element(let child) = node {
                    if child.name == "p:cNvPr" {
                        if let id = child.boundedInt("id", in: OOXMLBounds.drawingElementID) {
                            maxID = Swift.max(maxID, id)
                        }
                    } else if !Self.nonShapeIDContainers.contains(child.name) {
                        stack.append(child)
                    }
                }
            }
        }
        guard maxID < Self.maxShapeID else {
            throw RostrumError.packageInvalid(
                "shape ids on this slide reach the format's maximum (\(Self.maxShapeID)); "
                    + "there is no id left to assign")
        }
        return maxID + 1
    }

    /// The largest `p:cNvPr@id` the format allows (`ST_DrawingElementId` is an
    /// `xsd:unsignedInt`).
    static let maxShapeID = OOXMLBounds.drawingElementID.upperBound
}
