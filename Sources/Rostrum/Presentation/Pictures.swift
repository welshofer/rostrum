import Foundation

extension OPCPackage {
    /// Get-or-add an image part under `/ppt/media/`, deduplicating by content:
    /// identical bytes are stored once no matter how many slides use them
    /// (python-pptx's SHA-1 registry, done with direct comparison).
    func imagePart(for data: Data, info: ImageInfo) -> Part {
        if let existing = matchingMedia(for: data) { return existing }
        let untypedLower = Set(untypedEntries.map { "/" + $0.name.lowercased() })
        var n = 1
        var uri = PackURI("/ppt/media/image\(n).\(info.format.fileExtension)")
        while (try? part(at: uri)) != nil || untypedLower.contains(uri.value.lowercased()) {
            n += 1
            uri = PackURI("/ppt/media/image\(n).\(info.format.fileExtension)")
        }
        contentTypes.setDefault(extension: info.format.fileExtension, contentType: info.format.contentType)
        // Image content types ride on extension Defaults, not per-part
        // Overrides — undo addPart's override to keep [Content_Types].xml lean.
        let part = addPart(uri: uri, contentType: info.format.contentType, blob: data)
        contentTypes.removeOverride(partName: uri)
        return part
    }
    func svgPart(for data: Data) -> Part {
        if let existing = matchingMedia(for: data) { return existing }
        let untypedLower = Set(untypedEntries.map { "/" + $0.name.lowercased() })
        var n = 1
        var uri = PackURI("/ppt/media/image\(n).svg")
        while (try? part(at: uri)) != nil || untypedLower.contains(uri.value.lowercased()) {
            n += 1
            uri = PackURI("/ppt/media/image\(n).svg")
        }
        contentTypes.setDefault(extension: "svg", contentType: ContentType.svg)
        let part = addPart(uri: uri, contentType: ContentType.svg, blob: data)
        contentTypes.removeOverride(partName: uri)
        return part
    }

    static let fallbackTransparentPNG = Data(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScLbtAAAAABJRU5ErkJggg=="
    )!
}

/// How a picture maps its source pixels onto its frame.
public enum PictureFit: Sendable {
    /// Scale the whole image to the frame, distorting if the aspect differs
    /// (the default; matches a bare `a:stretch/a:fillRect`).
    case stretch
    /// Cover: scale to fill the frame with no distortion, cropping the
    /// overflowing edges into the fill via `a:srcRect`. The picture shape
    /// stays exactly on `frame` — nothing bleeds off-slide.
    case fill
}

extension ShapeCollection {
    /// Add a picture at an explicit frame. With `fit: .fill`, the image covers
    /// the frame with no distortion by cropping (source-rect), so the shape
    /// never extends past its frame.
    @discardableResult
    public func addPicture(_ data: Data, frame: Rect, fit: PictureFit = .stretch) throws -> Picture {
        guard frame.width.rawValue > 0, frame.height.rawValue > 0,
              [frame.x.rawValue, frame.y.rawValue, frame.width.rawValue, frame.height.rawValue].allSatisfy(OOXMLBounds.coordinate.contains) else {
            throw RostrumError.packageInvalid("picture frame must have positive bounded dimensions")
        }
        guard let info = ImageSniffer.sniff(data) else {
            throw RostrumError.packageInvalid("unrecognized image format (PNG, JPEG, GIF, TIFF, BMP, and WebP are supported)")
        }
        return try insertPicture(data, info: info, frame: frame, crop: coverCrop(info: info, frame: frame, fit: fit))
    }

    /// Add a vector SVG picture (`asvg:svgBlip`) with a raster PNG fallback for older Office clients.
    @discardableResult
    public func addSVGPicture(_ svgData: Data, fallbackPNG: Data? = nil, frame: Rect) throws -> Picture {
        guard let package else {
            throw RostrumError.packageInvalid("this shape collection has no package attached")
        }
        guard frame.width.rawValue > 0, frame.height.rawValue > 0,
              [frame.x.rawValue, frame.y.rawValue, frame.width.rawValue, frame.height.rawValue].allSatisfy(OOXMLBounds.coordinate.contains) else {
            throw RostrumError.packageInvalid("picture frame must have positive bounded dimensions")
        }
        guard SVGEmbeddedImage.size(svgData) != nil else {
            throw RostrumError.packageInvalid("SVG data is not a valid self-contained vector SVG")
        }
        let pngBytes = fallbackPNG ?? OPCPackage.fallbackTransparentPNG
        guard let pngInfo = ImageSniffer.sniff(pngBytes), pngInfo.format == .png else {
            throw RostrumError.packageInvalid("SVG picture fallback must be valid PNG data")
        }
        let pic = try insertPicture(pngBytes, info: pngInfo, frame: frame)
        let svgPart = package.svgPart(for: svgData)
        let svgRelID = part.rels.add(
            type: RelType.image,
            target: part.uri.relativeReference(to: svgPart.uri))
        if let blip = pic.element.firstChild(named: "p:blipFill")?.firstChild(named: "a:blip") {
            let extLst = blip.getOrAddChild("a:extLst")
            let ext = XML.Element("a:ext", attributes: [("uri", "{96DAC541-7B7A-43D3-8B79-37D633B846F1}")])
            ext.appendElement(XML.Element("asvg:svgBlip", attributes: [
                ("xmlns:asvg", "http://schemas.microsoft.com/office/drawing/2016/SVG/main"),
                ("r:embed", svgRelID)
            ]))
            extLst.appendElement(ext)
        }
        part.markDirty()
        return pic
    }

    /// The `a:srcRect` edge insets (fractions 0…1) that make `info` cover
    /// `frame` without distortion, or nil for `.stretch`.
    private func coverCrop(info: ImageInfo, frame: Rect, fit: PictureFit) -> SrcCrop? {
        guard fit == .fill else { return nil }
        let imageAspect = Double(info.pixelWidth) / Double(info.pixelHeight)
        let frameAspect = Double(frame.width.rawValue) / Double(frame.height.rawValue)
        if imageAspect < frameAspect {          // image relatively taller: crop top & bottom
            let c = (1 - imageAspect / frameAspect) / 2
            return SrcCrop(left: 0, top: c, right: 0, bottom: c)
        } else if imageAspect > frameAspect {   // relatively wider: crop left & right
            let c = (1 - frameAspect / imageAspect) / 2
            return SrcCrop(left: c, top: 0, right: c, bottom: 0)
        }
        return nil
    }

    /// Add a picture at its natural size (pixels ÷ dpi), top-left at (x, y).
    @discardableResult
    public func addPicture(_ data: Data, x: EMU, y: EMU) throws -> Picture {
        guard let info = ImageSniffer.sniff(data) else {
            throw RostrumError.packageInvalid("unrecognized image format (PNG, JPEG, GIF, TIFF, BMP, and WebP are supported)")
        }
        let natural = info.nativeSize
        return try insertPicture(
            data, info: info,
            frame: Rect(x: x, y: y, width: natural.width, height: natural.height))
    }

    /// Source-rectangle crop, as edge insets expressed in fractions 0…1.
    struct SrcCrop { var left, top, right, bottom: Double }

    private func insertPicture(_ data: Data, info: ImageInfo, frame: Rect, crop: SrcCrop? = nil) throws -> Picture {
        guard let package else {
            throw RostrumError.packageInvalid("this shape collection has no package attached")
        }
        guard frame.width.rawValue > 0, frame.height.rawValue > 0,
              [frame.x.rawValue, frame.y.rawValue, frame.width.rawValue, frame.height.rawValue].allSatisfy(OOXMLBounds.coordinate.contains) else {
            throw RostrumError.packageInvalid("picture frame must have positive bounded dimensions")
        }
        let id = try Slide.nextShapeID(of: part)
        _ = try mutableContainer()
        let image = package.imagePart(for: data, info: info)
        let rId = part.rels.add(
            type: RelType.image,
            target: part.uri.relativeReference(to: image.uri))

        let pic = XML.Element("p:pic")

        let nvPicPr = XML.Element("p:nvPicPr")
        nvPicPr.appendElement(XML.Element("p:cNvPr", attributes: [
            ("id", String(id)), ("name", "Picture \(id)"),
        ]))
        let cNvPicPr = XML.Element("p:cNvPicPr")
        cNvPicPr.appendElement(XML.Element("a:picLocks", attributes: [("noChangeAspect", "1")]))
        nvPicPr.appendElement(cNvPicPr)
        nvPicPr.appendElement(XML.Element("p:nvPr"))
        pic.appendElement(nvPicPr)

        let blipFill = XML.Element("p:blipFill")
        blipFill.appendElement(XML.Element("a:blip", attributes: [("r:embed", rId)]))
        if let crop {
            // srcRect trims a fraction (in 1000ths of a percent) off each edge
            // of the source image before it is stretched to the frame.
            // Clamp each inset to 0...49_999 so opposing edges never round to
            // 50_000 + 50_000 == 100_000 (empty source rect) under extreme ratios.
            func pct(_ v: Double) -> String {
                let clamped = v.isFinite ? Swift.min(Swift.max(v, 0), 0.5) : 0
                let raw = Int((clamped * 100_000).rounded())
                return String(Swift.min(Swift.max(raw, 0), 49_999))
            }
            blipFill.appendElement(XML.Element("a:srcRect", attributes: [
                ("l", pct(crop.left)), ("t", pct(crop.top)),
                ("r", pct(crop.right)), ("b", pct(crop.bottom)),
            ]))
        }
        let stretch = XML.Element("a:stretch")
        stretch.appendElement(XML.Element("a:fillRect"))
        blipFill.appendElement(stretch)
        pic.appendElement(blipFill)

        let spPr = XML.Element("p:spPr")
        let xfrm = XML.Element("a:xfrm")
        xfrm.appendElement(XML.Element("a:off", attributes: [
            ("x", String(frame.x.rawValue)), ("y", String(frame.y.rawValue)),
        ]))
        xfrm.appendElement(XML.Element("a:ext", attributes: [
            ("cx", String(frame.width.rawValue)), ("cy", String(frame.height.rawValue)),
        ]))
        spPr.appendElement(xfrm)
        let prstGeom = XML.Element("a:prstGeom", attributes: [("prst", "rect")])
        prstGeom.appendElement(XML.Element("a:avLst"))
        spPr.appendElement(prstGeom)
        pic.appendElement(spPr)

        try appendShapeElement(pic)
        part.markDirty()
        return Picture(element: pic, part: part, package: package)
    }
}
