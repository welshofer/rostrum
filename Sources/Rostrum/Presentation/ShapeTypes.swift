import Foundation

// Typed views over the shape-tree children that are not autoshapes. Each is a
// subclass of `Shape`, so `slide.shapes` stays a collection of `Shape` and
// existing code keeps compiling, while `as?` narrows to the typed API:
//
//     for shape in slide.shapes {
//         if let picture = shape as? Picture { … picture.imageData … }
//     }
//
// Rostrum owns every subclass (none are `open`), so switching over them is
// exhaustive in practice; `shape.kind` is the cheap, stable discriminator when
// you only need to filter or count.

/// A picture (`p:pic`) — an image placed on a slide.
public final class Picture: Shape {
    /// The relationship id of the embedded image (`a:blip@r:embed`).
    public var imageRelationshipID: String? {
        element.firstChild(named: "p:blipFill")?
            .firstChild(named: "a:blip")?[attribute: "r:embed"]
    }

    /// The package part holding this picture's bytes, resolved through the
    /// owning part's relationships.
    public var imagePart: Part? {
        guard let rId = imageRelationshipID,
              let rel = part.rels.relationship(withId: rId), !rel.isExternal,
              let package else { return nil }
        let uri = PackURI.resolve(target: rel.target, relativeTo: part.uri.baseURI)
        return try? package.part(at: uri)
    }

    /// The image bytes exactly as stored in the package — the read-back half
    /// of `addPicture`.
    public var imageData: Data? { try? imagePart?.decodedData() }

    /// The image's file extension in the package (`png`, `jpeg`, `gif`, …),
    /// which is how OPC records its format.
    public var imageFormat: String? { imagePart?.uri.ext }

    /// The relationship id of the vector SVG alternate (`asvg:svgBlip@r:embed`), when present.
    public var svgRelationshipID: String? {
        guard let blip = element.firstChild(named: "p:blipFill")?.firstChild(named: "a:blip") else {
            return nil
        }
        return SVGEmbeddedImage.svgReference(in: blip)
    }

    /// The package part holding this picture's vector SVG bytes (`asvg:svgBlip`), when present.
    public var svgPart: Part? {
        guard let rId = svgRelationshipID,
              let rel = part.rels.relationship(withId: rId), !rel.isExternal,
              let package else { return nil }
        let uri = PackURI.resolve(target: rel.target, relativeTo: part.uri.baseURI)
        return try? package.part(at: uri)
    }

    /// The vector SVG bytes stored in the package (`asvg:svgBlip`), when present.
    public var svgData: Data? { try? svgPart?.decodedData() }

    /// Picture opacity (`a:alphaModFix@amt`), expressed in `0.0...1.0`, or `nil` when unmodified.
    public var opacity: Double? {
        guard let alpha = element.firstChild(named: "p:blipFill")?
            .firstChild(named: "a:blip")?
            .firstChild(named: "a:alphaModFix") else { return nil }
        guard let raw = alpha[attribute: "amt"] else { return 1.0 }
        guard let value = DrawingColor.percentage(raw), (0.0...1.0).contains(value) else { return nil }
        return value
    }

    /// Set or clear picture opacity (`a:alphaModFix@amt`, clamped to `0.0...1.0`).
    public func setOpacity(_ value: Double?) {
        guard let blip = element.firstChild(named: "p:blipFill")?.firstChild(named: "a:blip") else { return }
        blip.removeChildren(named: "a:alphaModFix")
        if let value, !value.isNaN {
            let clamped = min(max(value, 0.0), 1.0)
            let amt = Int((clamped * 100_000).rounded())
            let alpha = blip.getOrAddChild("a:alphaModFix", beforeAnyOf: ["a:extLst"])
            alpha[attribute: "amt"] = String(amt)
        }
        part.markDirty()
    }

    /// Whether the picture has a grayscale blip effect (`a:grayscl`).
    public var isGrayscale: Bool {
        element.firstChild(named: "p:blipFill")?
            .firstChild(named: "a:blip")?
            .firstChild(named: "a:grayscl") != nil
    }

    /// Enable or disable the grayscale blip effect (`a:grayscl`).
    public func setGrayscale(_ enabled: Bool) {
        guard let blip = element.firstChild(named: "p:blipFill")?.firstChild(named: "a:blip") else { return }
        blip.removeChildren(named: "a:grayscl")
        if enabled {
            _ = blip.getOrAddChild("a:grayscl", beforeAnyOf: ["a:extLst"])
        }
        part.markDirty()
    }

    /// Bi-level threshold (`a:biLevel@thresh`), expressed in `0.0...1.0`, or `nil` when absent.
    public var biLevelThreshold: Double? {
        guard let biLevel = element.firstChild(named: "p:blipFill")?
            .firstChild(named: "a:blip")?
            .firstChild(named: "a:biLevel"),
              let value = DrawingColor.percentage(biLevel[attribute: "thresh"]),
              (0.0...1.0).contains(value) else { return nil }
        return value
    }

    /// Set or clear a bi-level threshold effect (`a:biLevel@thresh`, clamped to `0.0...1.0`).
    public func setBiLevel(threshold: Double?) {
        guard let blip = element.firstChild(named: "p:blipFill")?.firstChild(named: "a:blip") else { return }
        blip.removeChildren(named: "a:biLevel")
        if let threshold, !threshold.isNaN {
            let clamped = min(max(threshold, 0.0), 1.0)
            let biLevel = blip.getOrAddChild("a:biLevel", beforeAnyOf: ["a:extLst"])
            biLevel[attribute: "thresh"] = String(Int((clamped * 100_000).rounded()))
        }
        part.markDirty()
    }

    /// Brightness and contrast adjustments (`a:lum`), each in `-1.0...1.0`, or `nil` when absent.
    public var luminanceEffect: (brightness: Double, contrast: Double)? {
        guard let lum = element.firstChild(named: "p:blipFill")?
            .firstChild(named: "a:blip")?
            .firstChild(named: "a:lum") else { return nil }
        func fixedPct(_ name: String) -> Double {
            guard let value = DrawingColor.percentage(lum[attribute: name]),
                  (-1.0...1.0).contains(value) else { return 0 }
            return value
        }
        return (fixedPct("bright"), fixedPct("contrast"))
    }

    /// Set or clear brightness and contrast adjustments (`a:lum`, each clamped to `-1.0...1.0`).
    public func setBrightnessContrast(brightness: Double, contrast: Double) {
        guard let blip = element.firstChild(named: "p:blipFill")?.firstChild(named: "a:blip") else { return }
        blip.removeChildren(named: "a:lum")
        let clampedBrightness = brightness.isNaN ? 0.0 : min(max(brightness, -1.0), 1.0)
        let clampedContrast = contrast.isNaN ? 0.0 : min(max(contrast, -1.0), 1.0)
        let b = Int((clampedBrightness * 100_000).rounded())
        let c = Int((clampedContrast * 100_000).rounded())
        if b != 0 || c != 0 {
            let lum = blip.getOrAddChild("a:lum", beforeAnyOf: ["a:extLst"])
            if b != 0 { lum[attribute: "bright"] = String(b) }
            if c != 0 { lum[attribute: "contrast"] = String(c) }
        }
        part.markDirty()
    }

    /// Set or clear a duotone color-mapping effect (`a:duotone`).
    public func setDuotone(shadow: Color, highlight: Color) {
        guard let blip = element.firstChild(named: "p:blipFill")?.firstChild(named: "a:blip") else { return }
        blip.removeChildren(named: "a:duotone")
        let duotone = blip.getOrAddChild("a:duotone", beforeAnyOf: ["a:extLst"])
        duotone.appendElement(shadow.srgbElement())
        duotone.appendElement(highlight.srgbElement())
        part.markDirty()
    }
}

/// Preset connector geometries (`p:cxnSp` / `a:prstGeom@prst`).
public enum ConnectorGeometry: String, CaseIterable, Hashable, Sendable {
    case straight = "straightConnector1"
    case line = "line"
    case elbow2 = "bentConnector2"
    case elbow = "bentConnector3"
    case elbow4 = "bentConnector4"
    case elbow5 = "bentConnector5"
    case curved2 = "curvedConnector2"
    case curved = "curvedConnector3"
    case curved4 = "curvedConnector4"
    case curved5 = "curvedConnector5"
}

/// A connector (`p:cxnSp`) — a line, optionally attached to other shapes.
public final class Connector: Shape {
    /// The connector's preset geometry (`straightConnector1`, `bentConnector3`, …).
    public var connectorGeometry: ConnectorGeometry? {
        element.firstChild(named: "p:spPr")?.firstChild(named: "a:prstGeom")?[attribute: "prst"]
            .flatMap(ConnectorGeometry.init(rawValue:))
    }

    /// The connector's start coordinate in parent space, accounting for `flipH`/`flipV`.
    public var startPoint: (x: EMU, y: EMU) {
        let rect = frame
        let xfrm = ShapeTransform.element(of: element)
        let flipH = ["1", "true"].contains(xfrm?[attribute: "flipH"] ?? "")
        let flipV = ["1", "true"].contains(xfrm?[attribute: "flipV"] ?? "")
        return (
            x: flipH ? rect.maxX : rect.minX,
            y: flipV ? rect.maxY : rect.minY
        )
    }

    /// The connector's end coordinate in parent space, accounting for `flipH`/`flipV`.
    public var endPoint: (x: EMU, y: EMU) {
        let rect = frame
        let xfrm = ShapeTransform.element(of: element)
        let flipH = ["1", "true"].contains(xfrm?[attribute: "flipH"] ?? "")
        let flipV = ["1", "true"].contains(xfrm?[attribute: "flipV"] ?? "")
        return (
            x: flipH ? rect.minX : rect.maxX,
            y: flipV ? rect.minY : rect.maxY
        )
    }

    /// The shape id and connection-site index this connector starts at
    /// (`a:stCxn`), when it is attached.
    public var startConnection: (shapeID: Int, index: Int)? {
        connection(named: "a:stCxn")
    }

    /// The shape id and connection-site index this connector ends at
    /// (`a:endCxn`), when it is attached.
    public var endConnection: (shapeID: Int, index: Int)? {
        connection(named: "a:endCxn")
    }

    private func connection(named name: String) -> (shapeID: Int, index: Int)? {
        guard let cxn = element.firstChild(named: "p:nvCxnSpPr")?
            .firstChild(named: "p:cNvCxnSpPr")?.firstChild(named: name),
            let id = cxn[attribute: "id"].flatMap({ Int($0) }),
            let idx = cxn[attribute: "idx"].flatMap({ Int($0) }) else { return nil }
        return (id, idx)
    }
}

/// A graphic frame (`p:graphicFrame`) — the container PowerPoint uses for
/// tables, charts, SmartArt diagrams and OLE objects. Its transform lives in
/// `p:xfrm`, not `p:spPr`, and it has no fill or line of its own.
public class GraphicFrame: Shape {
    /// The `a:graphicData` payload element, whatever it holds.
    public var graphicData: XML.Element? {
        element.firstChild(named: "a:graphic")?.firstChild(named: "a:graphicData")
    }
}

/// A graphic frame holding a table.
public final class TableFrame: GraphicFrame {
    /// The table, reconstructed over the parsed `a:tbl` — the read-back half
    /// of `addTable`, with the same cell/row/column API.
    public var table: Table? {
        guard let tbl = graphicData?.firstChild(named: "a:tbl") else { return nil }
        return Table(tbl: tbl, part: part, graphicFrame: element, package: package)
    }
}

/// A graphic frame holding a chart.
public final class ChartFrame: GraphicFrame {
    /// The relationship id of the chart part (`c:chart@r:id`).
    public var chartRelationshipID: String? {
        graphicData?.firstChild(named: "c:chart")?[attribute: "r:id"]
    }

    /// The chart part itself. Reading its data back is M4; today this is the
    /// escape hatch to the `chartSpace` XML.
    public var chartPart: Part? {
        guard let rId = chartRelationshipID,
              let rel = part.rels.relationship(withId: rId), !rel.isExternal,
              let package else { return nil }
        let uri = PackURI.resolve(target: rel.target, relativeTo: part.uri.baseURI)
        return try? package.part(at: uri)
    }
}

/// A graphic frame holding a SmartArt diagram.
public final class DiagramFrame: GraphicFrame {
    /// The diagram's data part (`dgm:relIds@r:dm`), which holds its points
    /// and the text `smartArtTexts` extracts.
    public var dataPart: Part? {
        guard let relIds = graphicData?.firstChild(named: "dgm:relIds"),
              let rId = relIds[attribute: "r:dm"],
              let rel = part.rels.relationship(withId: rId), !rel.isExternal,
              let package else { return nil }
        let uri = PackURI.resolve(target: rel.target, relativeTo: part.uri.baseURI)
        return try? package.part(at: uri)
    }
}

/// A group (`p:grpSp`) — shapes positioned in the group's own child
/// coordinate space.
public final class GroupShape: Shape {
    /// The shapes inside this group, one level down. Nested groups appear as
    /// `GroupShape` values you can recurse into.
    ///
    /// Their `frame`s are expressed in this group's **child space**, not slide
    /// coordinates — map one with `convertToParentSpace(_:)`.
    public var shapes: [Shape] {
        ShapeCollection.children(of: element, part: part, package: package)
    }

    /// Mutable shape collection scoped to this group's child coordinate space
    /// (`p:grpSp`), supporting `addShape`, `addTextBox`, `addPicture`,
    /// `addConnector`, `addFreeform`, and nested `addGroup`.
    public var contents: ShapeCollection {
        ShapeCollection(part: part, package: package, containerElement: element)
    }

    /// The group's own child coordinate space (`a:chOff`/`a:chExt`).
    public var childSpace: Rect? {
        ShapeTransform.childSpace(ShapeTransform.element(of: element))
    }

    /// Map a child's rectangle from this group's child space into the space
    /// the group itself lives in (the slide, or an enclosing group).
    ///
    /// Applies the group's `flipH`/`flipV`, which mirror children within the
    /// child extent. The group's `@rot` is **not** composed — rotation turns
    /// an axis-aligned rectangle into a quadrilateral, which `Rect` cannot
    /// express; read `rotation` and compose it yourself if you need it.
    ///
    /// Returns `rect` unchanged when the group declares no child space or a
    /// degenerate one — the transform is undefined then, and inventing a
    /// scale factor would be worse than reporting raw coordinates.
    public func convertToParentSpace(_ rect: Rect) -> Rect {
        guard let child = childSpace, let outer = explicitFrame,
              child.width.rawValue != 0, child.height.rawValue != 0 else { return rect }

        // Every coordinate here came out of a file, where `a:off x="…"` can be
        // any Int. The arithmetic therefore runs in Double — Int addition and
        // subtraction TRAP on overflow, and so does Int(someDouble) when the
        // double is out of range or not finite.
        let xfrm = ShapeTransform.element(of: element)
        var localX = Double(rect.x.rawValue)
        var localY = Double(rect.y.rawValue)
        let flipH = xfrm?[attribute: "flipH"]
        if flipH == "1" || flipH == "true" {
            localX = 2 * Double(child.x.rawValue) + Double(child.width.rawValue)
                - (localX + Double(rect.width.rawValue))
        }
        let flipV = xfrm?[attribute: "flipV"]
        if flipV == "1" || flipV == "true" {
            localY = 2 * Double(child.y.rawValue) + Double(child.height.rawValue)
                - (localY + Double(rect.height.rawValue))
        }

        let scaleX = Double(outer.width.rawValue) / Double(child.width.rawValue)
        let scaleY = Double(outer.height.rawValue) / Double(child.height.rawValue)
        return Rect(
            x: Self.emu(Double(outer.x.rawValue) + (localX - Double(child.x.rawValue)) * scaleX),
            y: Self.emu(Double(outer.y.rawValue) + (localY - Double(child.y.rawValue)) * scaleY),
            width: Self.emu(Double(rect.width.rawValue) * scaleX),
            height: Self.emu(Double(rect.height.rawValue) * scaleY))
    }

    /// Round to an EMU, clamping instead of trapping. A group whose declared
    /// child space is absurd produces an absurd frame — which the caller can
    /// see and reject — rather than killing the process.
    private static func emu(_ value: Double) -> EMU {
        guard value.isFinite else { return EMU(0) }
        return EMU(Int(min(max(value.rounded(), -9e18), 9e18)))
    }
}
