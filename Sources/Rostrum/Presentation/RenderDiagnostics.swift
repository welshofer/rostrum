import Foundation

/// Stable categories for fidelity gaps observed in the rendered content.
public enum FidelityIssueCode: String, Sendable, Codable {
    case missingFont, missingGlyph, unsupportedShaping, textTruncated, unresolvedInheritance, viewerFontDependency, fontEmbeddingRestricted, unsupportedFontEmbedding
    case unsupportedGeometry, ignoredTransform, omittedEffect, unsupportedFill
    case gradientApproximation, chartApproximation, graphicPlaceholder
    case unresolvedTableStyle, unavailableImage, unsupportedImage
    case unsupportedTextProperty, omittedShape, unsupportedColor, unsupportedBorder
    case unverifiedTextLayout
}

public enum FidelityImpact: String, Sendable, Codable { case approximation, omission, missingResource }

/// A deterministic source location. slideIndex is zero-based; inherited
/// furniture names its owning layout/master part while retaining the slide index.
public struct FidelityLocation: Hashable, Sendable, Codable {
    public let slideIndex: Int
    public let partURI: String
    public let shapeID: String?
    public let path: String
    public init(slideIndex: Int, partURI: String, shapeID: String? = nil, path: String) {
        self.slideIndex = slideIndex; self.partURI = partURI; self.shapeID = shapeID; self.path = path
    }
}

public struct FidelityIssue: Hashable, Sendable, Codable {
    public let code: FidelityIssueCode
    public let impact: FidelityImpact
    public let location: FidelityLocation
    public let message: String
    public init(code: FidelityIssueCode, impact: FidelityImpact, location: FidelityLocation, message: String) {
        self.code = code; self.impact = impact; self.location = location; self.message = message
    }
}

/// Strict mode refuses known gaps; passing it is not an Office pixel-match or
/// universal OOXML conformance guarantee. The same source remains available to
/// permissive rendering and lossless save after a rejection.
public struct StrictRenderingError: Error, Sendable, CustomStringConvertible {
    public let problems: SlideRenderProblems
    public var description: String { "Strict rendering refused \(problems.fidelityIssues.count) known fidelity issue(s)." }
}

/// One render owns one collector. It never retains or mutates source XML.
final class RenderDiagnosticCollector {
    /// Namespace declarations locate an effect element; they do not add an
    /// effect to an otherwise empty override or theme component.
    static func hasEffectContent(_ element: XML.Element) -> Bool {
        !element.childElements.isEmpty || element.attributes.contains {
            $0.name != "xmlns" && !$0.name.hasPrefix("xmlns:")
        }
    }
    let images = RenderImageResources()
    let textAttributes = RenderTextAttributes()
    var themeEffectOverrideProblem: String?
    var location = FidelityLocation(slideIndex: 0, partURI: "", path: "/")
    private(set) var issues: [FidelityIssue] = []
    private var seen: Set<FidelityIssue> = []
    private var omittedEffectIndices: [FidelityLocation: Int] = [:]
    private struct RecentIssue: Equatable {
        let code: FidelityIssueCode
        let impact: FidelityImpact
        let message: String
    }
    // Cell text often reports the same missing face thousands of times at one
    // table location. A small lookaside avoids hashing the full location each
    // time; the complete set remains authoritative across location changes.
    private var recentLocation: FidelityLocation?
    private var recentIssues: [RecentIssue] = []
    private struct EmbeddedFace {
        let data: Data
        let encoded: String
        let bold: Bool
        let italic: Bool
        let family: String
        let format: String
    }
    private struct FaceResolution {
        let family: String?
        let issues: [(FidelityIssueCode, FidelityImpact, String)]
    }
    private var embeddedFaces: [EmbeddedFace] = []
    private var faceResolutions: [FontFaceKey: FaceResolution] = [:]
    func reset() { images.reset(); textAttributes.reset(); themeEffectOverrideProblem = nil; recentLocation = nil; recentIssues = []; issues = []; seen = []; omittedEffectIndices = [:]; embeddedFaces = []; faceResolutions = [:] }

    /// Names point at renderer-owned CSS faces, so aliases use one resource and
    /// the SVG does not accidentally pick a similarly named platform font.
    func embeddedFamily(for face: FontFaceKey, fonts: FontLibrary) -> String? {
        if let cached = faceResolutions[face] {
            for issue in cached.issues {
                record(issue.0, issue.1, issue.2)
            }
            return cached.family
        }
        let resourceFace = fonts.previewFace(for: face) ?? face
        // Face keys are case-folded; messages use a registered font's own name,
        // or the caller's spelling of a configured fallback registered by alias.
        func name(_ key: FontFaceKey) -> String {
            let names = ((fonts.metrics(for: key) ?? fonts.metrics(for: key.family))?.familyNames ?? [])
                + [fonts.previewFallbackFamily].compactMap { $0 } + fonts.previewSymbolFallbackFamilies
            return names.first { $0.lowercased() == key.family } ?? key.family
        }
        let requested = name(face), resource = name(resourceFace)
        var faceIssues: [(FidelityIssueCode, FidelityImpact, String)] = []
        if resourceFace.family != face.family {
            faceIssues.append((.missingFont, .missingResource, "Requested font \(requested) is unavailable; preview uses registered \(resource). The document font is unchanged."))
        } else if resourceFace != face {
            faceIssues.append((.viewerFontDependency, .approximation, "Requested style of \(requested) is unavailable; using its registered regular face with viewer style synthesis."))
        }
        func finish(_ family: String?, extra: (FidelityIssueCode, FidelityImpact, String)? = nil) -> String? {
            if let extra { faceIssues.append(extra) }
            faceResolutions[face] = FaceResolution(family: family, issues: faceIssues)
            for issue in faceIssues {
                record(issue.0, issue.1, issue.2)
            }
            return family
        }
        guard fonts.data(for: resourceFace) != nil else {
            return finish(nil, extra: (.viewerFontDependency, .approximation, "No embeddable registered font resource for \(requested)."))
        }
        let sfntData: Data
        do {
            guard let extracted = try fonts.embeddableSFNTData(for: resourceFace) else {
                return finish(nil, extra: (.viewerFontDependency, .approximation, "No embeddable registered font resource for \(requested)."))
            }
            sfntData = extracted
        } catch {
            return finish(nil, extra: (.unsupportedFontEmbedding, .approximation, "Collection-face extraction failed before embedding \(requested) in SVG."))
        }
        if let restriction = EOTLite.fsType(of: sfntData), restriction & 0x0202 != 0 {
            return finish(nil, extra: (.fontEmbeddingRestricted, .missingResource, "OS/2 embedding restrictions prevent embedding \(requested) in SVG."))
        }
        guard fonts.metrics(for: resourceFace)?.hasOutlines == true else {
            return finish(nil, extra: (.unsupportedFontEmbedding, .missingResource, "Font \(requested) has metrics but no supported outline tables for SVG."))
        }
        if let shared = embeddedFaces.first(where: { $0.data == sfntData && $0.bold == resourceFace.bold && $0.italic == resourceFace.italic }) {
            return finish(shared.family)
        }
        let family = "RostrumEmbeddedFace\(embeddedFaces.count + 1)"
        let signature = Array(sfntData.prefix(4))
        let format = signature == [0x4F, 0x54, 0x54, 0x4F] ? "opentype" : "truetype"
        embeddedFaces.append(EmbeddedFace(data: sfntData, encoded: fonts.encodedSource(for: resourceFace) ?? sfntData.base64EncodedString(), bold: resourceFace.bold, italic: resourceFace.italic, family: family, format: format))
        return finish(family)
    }

    var fontDefinitions: String {
        guard !embeddedFaces.isEmpty else { return "" }
        let rules = embeddedFaces.map { face in
            "@font-face{font-family:'\(face.family)';font-style:\(face.italic ? "italic" : "normal");font-weight:\(face.bold ? 700 : 400);src:url(data:font/\(face.format == "opentype" ? "otf" : "ttf");base64,\(face.encoded)) format('\(face.format)');}"
        }.joined()
        return "<style type=\"text/css\">" + rules + "</style>"
    }
    func record(_ code: FidelityIssueCode, _ impact: FidelityImpact, _ message: String,
                at location: FidelityLocation? = nil) {
        let resolvedLocation = location ?? self.location
        let recent = RecentIssue(code: code, impact: impact, message: message)
        if recentLocation == resolvedLocation {
            if recentIssues.contains(recent) { return }
        } else {
            recentLocation = resolvedLocation
            recentIssues.removeAll(keepingCapacity: true)
        }
        if recentIssues.count == 4 { recentIssues.removeFirst() }
        recentIssues.append(recent)
        let issue = FidelityIssue(code: code, impact: impact, location: resolvedLocation, message: message)
        if seen.insert(issue).inserted {
            if code == .omittedEffect && impact == .omission { omittedEffectIndices[resolvedLocation] = issues.count }
            issues.append(issue)
        }
    }

    /// The scanner conservatively reports effects before painting. Refine that
    /// same ordered issue only after the renderer has drawn the entire effect.
    func renderedEffects(_ effects: [String], at location: FidelityLocation) {
        guard let index = omittedEffectIndices.removeValue(forKey: location) else { return }
        let message = effects == ["outer shadow"]
            ? "Shape outer shadow is approximated with an SVG Gaussian blur."
            : "Shape effects (\(effects.joined(separator: ", "))) are approximated with SVG filters."
        let replacement = FidelityIssue(code: .omittedEffect, impact: .approximation, location: location, message: message)
        seen.remove(issues[index])
        issues[index] = replacement
        seen.insert(replacement)
        recentLocation = nil
        recentIssues.removeAll(keepingCapacity: true)
    }

    func text(_ layout: RichTextLayout) {
        for diagnostic in layout.diagnostics {
            switch diagnostic {
            case .missingGlyph(let scalar):
                let faces = Set(layout.lines.flatMap(\.spans).filter {
                    $0.run.text.unicodeScalars.contains { $0.value == scalar }
                }.map { span in
                    (span.run.fontFamily ?? "unspecified") + (span.run.bold ? " Bold" : "") + (span.run.italic ? " Italic" : "")
                }).sorted()
                let face = faces.isEmpty ? "the explicit face" : faces.joined(separator: ", ")
                record(.missingGlyph, .missingResource, "No glyph for U+\(String(scalar, radix: 16, uppercase: true)) in \(face).")
            case .unsupportedLayoutFeature(let reason) where reason.hasPrefix("Unregistered font face:"):
                record(.missingFont, .missingResource, reason)
            case .unsupportedLayoutFeature(let reason) where reason.hasPrefix("Preview symbol U+"):
                record(.viewerFontDependency, .approximation, reason)
            case .unsupportedLayoutFeature(let reason) where reason.hasPrefix("Native ") && reason.contains("not verified"):
                let note = reason.hasPrefix("Native advance rounding")
                    ? "Native character spacing is verified only for plain ASCII text; other characters use measured spacing"
                    : reason
                record(.unverifiedTextLayout, .approximation, note.hasSuffix(".") ? note : note + ".")
            case .unsupportedLayoutFeature(let reason) where reason.hasPrefix("Paragraph alignment") || reason.hasPrefix("Justification")
                || reason.hasPrefix("Tab alignment") || reason.hasPrefix("Unknown tab alignment")
                || reason.hasPrefix("Native explicit line spacing") || reason.hasPrefix("Native table")
                || reason.hasPrefix("Native glyph paint"):
                record(.unsupportedTextProperty, .approximation, reason)
            case .unsupportedLayoutFeature(let reason):
                record(.unsupportedShaping, .approximation, reason)
            case .unsupportedScript(let scalar):
                record(.unsupportedShaping, .approximation,
                    "Preview shaping is not supported for U+\(String(scalar, radix: 16, uppercase: true)).")
            case .unsupportedCombiningSequence:
                record(.unsupportedShaping, .approximation, "A combining or emoji sequence cannot be positioned faithfully by the preview.")
            case .unsupportedBidirectionalControl(let scalar):
                record(.unsupportedShaping, .approximation,
                    "Bidirectional positioning involving U+\(String(scalar, radix: 16, uppercase: true)) is not supported by the preview.")
            case .invalidPointSize:
                record(.unsupportedTextProperty, .approximation, "Text has an invalid point size.")
            }
        }
        if layout.truncated { record(.textTruncated, .omission, "Text exceeds the preview's 64-line bound.") }
    }

    /// Inspect only the shapes selected for rendering, not hidden placeholders.
    /// Traversal is iterative and document ordered; paths include same-name indices.
    func inspect(_ shape: XML.Element, owner: Part, slideIndex: Int, path: String, package: OPCPackage,
                 tableStyleReference: Bool = false, approximatedTableEffect: XML.Element? = nil,
                 ignoringPlaceholders: Bool = false) {
        guard !ShapeCollection.isHidden(shape) else { return }
        let id = shape.childElements.first?.firstChild(named: "p:cNvPr")?[attribute: "id"]
        location = FidelityLocation(slideIndex: slideIndex, partURI: owner.uri.description, shapeID: id, path: path)
        if !["p:sp", "p:pic", "p:cxnSp", "p:grpSp", "p:graphicFrame", "mc:AlternateContent", "p:bg", "p:bgPr", "a:solidFill", "a:gradFill", "a:blipFill", "a:pattFill", "a:tblStyle", "a:tableStyle", "a:ln", "a:effectStyle"].contains(shape.name) {
            if ShapeCollection.isShape(shape) { record(.omittedShape, .omission, "The SVG renderer does not draw \(shape.name).") }
            return
        }
        // Most visited nodes have no issue. Carry path components through the
        // same document-order traversal instead of allocating a full XPath for
        // every descendant (notably every run/color/border in large tables).
        var stack: [(element: XML.Element, occurrence: Int, depth: Int, parent: String, sourceShape: XML.Element)] = [(shape, 0, 0, "", shape)]
        var components: [(name: String, occurrence: Int)] = []
        let tableStyle = tableStyleReference || shape.name == "a:tblStyle" || shape.name == "a:tableStyle"
        while let (element, occurrence, depth, parent, enclosingShape) = stack.popLast() {
            if ShapeCollection.isHidden(element) { continue }
            // Shapes in a group or in a drawn alternate-content branch are
            // shape-tree members, like the renderer's children.
            let inShapeTree = parent == "p:grpSp" || parent == "mc:Choice" || parent == "mc:Fallback"
            if ignoringPlaceholders && inShapeTree && Placeholders.phElement(of: element) != nil { continue }
            // A group's child owns its properties. Carry that identity through
            // descendants without attributing every issue to the outer group.
            let currentShape = inShapeTree && ShapeCollection.isShape(element) ? element : enclosingShape
            if components.count > depth { components.removeLast(components.count - depth) }
            if occurrence > 0 { components.append((element.name, occurrence)) }
            func issue(_ code: FidelityIssueCode, _ impact: FidelityImpact, _ text: String) {
                let elementPath = path + components.map { "/\($0.name)[\($0.occurrence)]" }.joined()
                let shapeID = currentShape === shape ? id : currentShape.childElements.first?.firstChild(named: "p:cNvPr")?[attribute: "id"]
                let here = FidelityLocation(slideIndex: slideIndex, partURI: owner.uri.description, shapeID: shapeID, path: elementPath)
                record(code, impact, text, at: here)
            }
            // In the shape tree, inspect only the branch the renderer draws.
            if element.name == "mc:AlternateContent" && (element === shape || inShapeTree) {
                if let selected = MarkupCompatibility.selectedBranch(of: element) {
                    stack.append((selected.branch, selected.occurrence, components.count, element.name, currentShape))
                } else {
                    issue(.omittedShape, .omission, "Alternate content without a fallback is not drawn.")
                }
                continue
            }
            switch element.name {
            case "p:grpSp":
                if ShapeTransform.childSpace(ShapeTransform.element(of: element)) == nil {
                    issue(.omittedShape, .omission, "Malformed p:grpSp has no usable child coordinate space.")
                }
            case "p:cxnSp":
                if element.firstChild(named: "p:spPr") == nil {
                    issue(.omittedShape, .omission, "Malformed p:cxnSp has no shape properties.")
                }
            case "a:prstGeom":
                // Connector geometry is handled and diagnosed by its own painter.
                // It never uses the generic shape rectangle fallback.
                if currentShape.name == "p:cxnSp" { break }
                let preset = element[attribute: "prst"] ?? "rect"
                if !SVGPresetGeometry.supported.contains(preset) {
                    issue(.unsupportedGeometry, .approximation, "Preset \(preset) is approximated by a rectangle.")
                } else if element.firstChild(named: "a:avLst")?.children(named: "a:gd").contains(where: { guide in
                    let formula = (guide[attribute: "fmla"] ?? "").split(whereSeparator: \.isWhitespace)
                    return formula.count != 2 || formula.first != "val" || Double(formula.last ?? "")?.isFinite != true
                }) == true {
                    issue(.unsupportedGeometry, .approximation, "Unsupported geometry guide formulas use default adjustments.")
                }
            case "a:custGeom": break // Diagnosed using the resolved frame by the path renderer.
            case "a:xfrm", "p:xfrm":
                if ShapeTransform.rect(element) == nil, ["rot", "flipH", "flipV"].contains(where: { element[attribute: $0].map { $0 != "0" && $0 != "false" } ?? false }) {
                    issue(.ignoredTransform, .approximation, "A transform without valid bounds cannot be applied.")
                }
            case "a:effectLst", "a:effectDag", "a:scene3d", "a:sp3d":
                if element === approximatedTableEffect {
                    issue(.omittedEffect, .approximation, "Table background outer shadow is approximated with an SVG Gaussian blur.")
                } else if Self.hasEffectContent(element) {
                    issue(.omittedEffect, .omission, "\(element.name) effects are not rendered.")
                }
            case "a:gradFill":
                if (!tableStyle && parent != "a:tcPr") || element.firstChild(named: "a:path") != nil {
                    issue(.gradientApproximation, .approximation, "Gradient geometry is approximated by the preview.")
                }
            case "a:pattFill":
                if !SVGPaint.isRenderablePatternFill(element) {
                    issue(.unsupportedFill, .omission, "Pattern fill is not rendered in this shape path.")
                }
            case "a:srgbClr", "a:schemeClr", "a:sysClr", "a:scrgbClr", "a:prstClr", "a:hslClr":
                if element.childElements.contains(where: { $0.name != "a:extLst" && !DrawingColor.supportedTransforms.contains($0.name) }) {
                    issue(.unsupportedColor, .approximation, "A color transform is not applied by the preview.")
                }
                switch element.name {
                case "a:prstClr" where !DrawingColor.isSupportedPreset(element[attribute: "val"]):
                    issue(.unsupportedColor, .omission, "This preset color is not resolved by the preview.")
                case "a:sysClr" where !DrawingColor.isSupportedSystemColor(element):
                    issue(.unsupportedColor, .omission, "This system color has no cached or known fallback RGB value.")
                case "a:hslClr" where !DrawingColor.isValidHSL(element):
                    issue(.unsupportedColor, .omission, "HSL color attributes are missing or outside the supported range.")
                case "a:scrgbClr" where !DrawingColor.isValidScRGB(element):
                    issue(.unsupportedColor, .omission, "scRGB color attributes are missing or invalid.")
                default:
                    break
                }
            case "a:blipFill", "p:blipFill":
                if (element[attribute: "rotWithShape"] == "0" || element[attribute: "rotWithShape"] == "false"),
                   currentShape.name != "p:sp", currentShape.name != "p:pic" {
                    issue(.ignoredTransform, .approximation, "Image paint rotation independent of its shape is not applied.")
                }
            case "a:srcRect", "a:fillRect":
                if !PictureCrop.read(element).valid || ["l", "t", "r", "b"].contains(where: {
                    guard let raw = element[attribute: $0] else { return false }
                    guard let value = Int64(raw) else { return true }
                    return value < Int64(Int32.min) || value > Int64(Int32.max)
                }) {
                    issue(.unsupportedImage, .omission, "The image rectangle is empty, inverted or outside the supported percentage encoding.")
                }
            case "a:blip":
                guard let resource = SVGEmbeddedImage.resolve(in: element, owner: owner, package: package, resources: images) else {
                    issue(.unavailableImage, .missingResource, "Image bytes could not be resolved from the owning part."); break
                }
                if !resource.supported {
                    issue(.unsupportedImage, .omission, "The embedded bytes are not a recognized raster image or supported self-contained SVG.")
                }
                if SVGPaint.hasUnsupportedBlipEffects(element) { issue(.omittedEffect, .omission, "Image effects are not applied.") }
            case "a:graphicData":
                let uri = element[attribute: "uri"] ?? ""
                if uri.hasSuffix("/chart") { issue(.chartApproximation, .approximation, "Chart layout is approximated; PowerPoint positioning and unsupported formatting may differ.") }
                else if uri == ExtendedChart.namespace {
                    if GraphicFrame(element: currentShape, part: owner, package: package).extendedChart.map({ !$0.series.isEmpty }) == true {
                        issue(.chartApproximation, .approximation, "Chart layout is approximated; PowerPoint positioning and unsupported formatting may differ.")
                    } else {
                        issue(.graphicPlaceholder, .omission, "Graphic content is represented by a labeled placeholder.")
                    }
                } else if !uri.hasSuffix("/table") && uri != GraphicDataURI.diagram { issue(.graphicPlaceholder, .omission, "Graphic content is represented by a labeled placeholder.") }
            case "a:tbl":
                if !Self.hasTableStyle(element, package: package) { issue(.unresolvedTableStyle, .approximation, "The table style has no recognized native or embedded definition; preview uses fallback/direct formatting.") }
            case "a:tcPr":
                if let direction = element[attribute: "vert"], !["horz", "vert", "vert270"].contains(direction) {
                    issue(.unsupportedTextProperty, .approximation, "This vertical cell text direction is not implemented.")
                }
            case "a:bodyPr":
                let vertical = element[attribute: "vert"] ?? "horz"
                let columns = element[attribute: "numCol"] ?? "1"
                let validColCount = Int(columns).map { (1...16).contains($0) } == true
                if !["horz", "vert", "vert270"].contains(vertical) || (vertical != "horz" && columns != "1") {
                    issue(.unsupportedTextProperty, .approximation, "Vertical text layout is not implemented.")
                }
                if columns != "1" && (!validColCount || vertical != "horz") {
                    issue(.unsupportedTextProperty, .approximation, "Text columns are not implemented.")
                }
                if let warp = element.firstChild(named: "a:prstTxWarp"), warp[attribute: "prst"] != "textNoShape" { issue(.unsupportedTextProperty, .approximation, "Text warp is not implemented.") }
            case "a:pPr":
                // Resolved paragraph alignment is diagnosed by RichTextLayout,
                // including inherited modes and unsupported justification cases.
                if element[attribute: "rtl"] == "1" { issue(.unsupportedTextProperty, .approximation, "Paragraph RTL layout is not verified.") }
            case "a:rPr", "a:defRPr", "a:endParaRPr":
                if ["kumimoji", "normalizeH"].contains(where: { element[attribute: $0].map { $0 != "0" && $0 != "none" && $0 != "noStrike" } ?? false }) {
                    issue(.unsupportedTextProperty, .approximation, "Character transforms are not rendered.")
                }
            case "a:tab":
                if let alignment = element[attribute: "algn"], !["l", "ctr", "r", "dec"].contains(alignment) { issue(.unsupportedTextProperty, .approximation, "Unknown tab alignment is approximated as a left tab.") }
            case "a:buBlip":
                if element.firstChild(named: "a:blip").flatMap({ SVGEmbeddedImage.resolve(in: $0, owner: owner, package: package, resources: images) })?.supported != true {
                    issue(.unsupportedTextProperty, .omission, "Picture bullets are not rendered.")
                }
            case "a:ln":
                if currentShape.name == "p:cxnSp" { break }
                if !Self.isSupportedShapeLine(element, on: currentShape, tableStyle: tableStyle) {
                    issue(.unsupportedBorder, .approximation, "Compound, dashed or arrowed shape strokes are approximated.")
                }
            case "a:lnL", "a:lnR", "a:lnT", "a:lnB", "a:lnTlToBr", "a:lnBlToTr":
                if (element[attribute: "cmpd"].map({ $0 != "sng" }) == true
                    && !TableDoubleBorder.supports(element))
                    || ["a:custDash", "a:headEnd", "a:tailEnd"].contains(where: { element.firstChild(named: $0) != nil }) {
                    issue(.unsupportedBorder, .approximation, "Compound, custom-dashed or arrowed table borders are approximated.")
                }
            default: break
            }
            // Runs contain many leaves and single-child wrappers. Inspect
            // those directly instead of materializing a child-element array.
            let nodes = element.children
            if nodes.isEmpty { continue }
            if nodes.count == 1 {
                if case .element(let child) = nodes[0],
                   element.name != "a:tblPr" || child.name != "a:tableStyle" {
                    stack.append((child, 1, components.count, element.name, currentShape))
                }
                continue
            }
            // Assign same-name indices in one forward pass without a temporary
            // child array. Reverse only the newly queued entries so the LIFO
            // traversal still visits them in document order.
            let firstAdded = stack.count
            var counts: [String: Int] = [:]
            for case .element(let child) in nodes {
                let occurrence = (counts[child.name] ?? 0) + 1
                counts[child.name] = occurrence
                // Table rendering inspects only enabled style regions.
                if element.name == "a:tblPr", child.name == "a:tableStyle" { continue }
                stack.append((child, occurrence, components.count, element.name, currentShape))
            }
            var left = firstAdded, right = stack.count - 1
            while left < right {
                stack.swapAt(left, right)
                left += 1; right -= 1
            }
        }
    }

    private static func isSupportedShapeLine(_ line: XML.Element, on shape: XML.Element, tableStyle: Bool) -> Bool {
        if tableStyle {
            let unsupportedCompound = line[attribute: "cmpd"].map { $0 != "sng" } == true && !TableDoubleBorder.supports(line)
            let unsupportedChildren = ["a:custDash", "a:headEnd", "a:tailEnd"].contains { line.firstChild(named: $0) != nil }
            return !unsupportedCompound && !unsupportedChildren
        }
        let width = line.coordinate("w") ?? 12700
        if let cmpd = line[attribute: "cmpd"], cmpd != "sng" {
            guard shape.name == "p:sp", TableDoubleBorder.supports(line),
                  supportsShapeDoubleLine(shape, lineWidth: width) else { return false }
        }
        if let prstDash = line.firstChild(named: "a:prstDash"),
           !SVGRenderer.isSupportedPresetDash(prstDash[attribute: "val"]) {
            return false
        }
        if let custDash = line.firstChild(named: "a:custDash"),
           SVGRenderer.customDashValues(custDash, width: width) == nil {
            return false
        }
        for endName in ["a:headEnd", "a:tailEnd"] {
            guard let end = line.firstChild(named: endName),
                  let type = end[attribute: "type"], type != "none" else { continue }
            guard shape.name == "p:sp",
                  SVGRenderer.supportedArrowheadTypes.contains(type),
                  supportsShapeArrowheads(shape) else { return false }
        }
        return true
    }

    private static func supportsShapeDoubleLine(_ shape: XML.Element, lineWidth: Int) -> Bool {
        guard lineWidth > 0,
              let spPr = shape.firstChild(named: "p:spPr"),
              spPr.firstChild(named: "a:custGeom") == nil else { return false }
        let preset = spPr.firstChild(named: "a:prstGeom")?[attribute: "prst"] ?? "rect"
        switch preset {
        case "line", "straightConnector1":
            return true
        case "rect":
            guard let bounds = ShapeTransform.rect(spPr.firstChild(named: "a:xfrm")) else { return false }
            return bounds.width.rawValue > lineWidth && bounds.height.rawValue > lineWidth
        default:
            return false
        }
    }

    private static func supportsShapeArrowheads(_ shape: XML.Element) -> Bool {
        guard let spPr = shape.firstChild(named: "p:spPr") else { return false }
        if let custGeom = spPr.firstChild(named: "a:custGeom") {
            return SVGCustomGeometry.supportsArrowheads(custGeom)
        }
        let preset = spPr.firstChild(named: "a:prstGeom")?[attribute: "prst"] ?? "rect"
        return SVGPresetGeometry.openPresets.contains(preset)
    }

    private static func hasTableStyle(_ table: XML.Element, package: OPCPackage) -> Bool {
        let properties = table.firstChild(named: "a:tblPr")
        if properties?.firstChild(named: "a:tableStyle") != nil { return true }
        guard let id = properties?.firstChild(named: "a:tableStyleId")?.textContent else { return true }
        if let presentation = try? package.mainDocumentPart(),
           let styles = try? presentation.related(by: "http://schemas.openxmlformats.org/officeDocument/2006/relationships/tableStyles", in: package),
           let root = try? styles.dom() {
            if TableStyleXML.definitions(in: root).contains(where: { $0[attribute: "styleId"]?.lowercased() == id.lowercased() }) { return true }
        }
        return BuiltInTableStyle(id: id) != nil
    }
}
