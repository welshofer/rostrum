import Foundation

/// A fully resolved run; text and its style boundaries survive layout.
public struct ResolvedTextRun: Equatable, Sendable {
    public var text: String
    public var fontFamily: String?
    /// Authored point size after the applicable body scale, before native paint quantization.
    public var fontSize: Double
    public var bold: Bool
    public var italic: Bool
    public var color: String
    public var tracking: Double
    public var decoration: String = ""
    public var baselineShift: Double = 0
    public var smallCaps: Bool = false
    /// Minimum rendered point size at which DrawingML enables kerning.
    /// Native DrawingML resolves absent/zero kerning as disabled; general runs retain their default.
    public var kerningThreshold: Double = 0
    /// Native PowerPoint treats an explicit DrawingML `kern="0"` as disabled,
    /// independently of the inherited/default threshold. XML remains unchanged.
    public var explicitlyDisablesKerning = false
    // Internal DrawingML policy; general TextShaper callers retain optional liga.
    var usesStandardLigatures = true
    enum NativeSizing: Sendable { case authored, scaled }
    var nativeSizing: NativeSizing?
    var measurementPointSize: Double { nativeSizing == .scaled ? max(1, fontSize.rounded()) : fontSize }
    var paintedPointSize: Double {
        guard let nativeSizing else { return fontSize }
        return nativeSizing == .scaled ? max(1, fontSize.rounded()) : max(1, fontSize.rounded(.toNearestOrEven))
    }
    /// Actual resolved kerning when native DrawingML layout is calibrated;
    /// otherwise the general authored-size threshold predicate.
    public var usesKerning: Bool {
        !explicitlyDisablesKerning && (nativeSizing == nil || kerningThreshold > 0)
            && measurementPointSize >= kerningThreshold
    }
}

public struct RichTextSpan: Equatable, Sendable {
    public var run: ResolvedTextRun
    public var x: Double
    public var width: Double
    // Preserve the distinction between adjacent text runs and explicit tab or
    // list-marker positioning when viewer font advances are unavailable.
    var followsPreviousRun = false
    // Additional scalar origins only; a one-scalar span needs no array allocation.
    var scalarPositions: [Double]? = nil
}

public struct RichTextLine: Equatable, Sendable {
    public var spans: [RichTextSpan]
    public var baseline: Double
    public var height: Double
    public var width: Double
    /// Advance width excluding trailing ordinary (U+0020) spaces, not glyph
    /// ink bounds. Includes tab advances; excludes the separate bullet span,
    /// paragraph indentation, body insets and alignment offset.
    public let visibleWidth: Double
    /// Zero-based index of the source `<a:p>` paragraph in the laid-out text body.
    public let paragraphIndex: Int
}

/// Shared, read-only paragraph layout used by fitting and SVG previews.
/// Geometry is in points relative to the outer text box. Explicit fallback
/// metrics or the deterministic estimate are used when a face is unavailable.
public struct RichTextLayout: Sendable {
    /// Native host semantics cannot be inferred from XML namespace or padding.
    public enum Context: Sendable { case shape, tableCell }
    public let lines: [RichTextLine]
    public let contentHeight: Double
    public let fits: Bool
    public let truncated: Bool
    public let diagnostics: [ShapingDiagnostic]
    /// An otherwise unbreakable word was split to fit the supplied line width.
    /// Rendering preserves that existing fallback; rotated-height selection can
    /// instead provide more inline room before accepting a candidate.
    package let usedEmergencyLineBreak: Bool
    /// At least one laid-out line exceeded the available inline width.
    package let overflowsWidth: Bool
    /// A paragraph that can be measured as a whole elsewhere.
    package struct PlainParagraph: Sendable {
        package let text: String
        package let style: ResolvedTextRun
        /// The width that the first and the later lines can both take.
        package let width: Double
        /// The height of its lines here, and their spacing as a multiple.
        package let height: Double
        package let lineSpacing: Double
    }
    /// Nil unless every paragraph is plain: in one style, wrapped in one column,
    /// and without anything that depends on where a line breaks or on more than
    /// the text, which is markers, tabs, stretched or raised text, empty lines and
    /// exact line spacing.
    package let plainParagraphs: [PlainParagraph]?

    /// Insets and verticalAnchor can override bodyPr for DrawingML table cells.
    /// Insets are ordered left/top/right/bottom; nil preserves the body value.
    public init(textBody: XML.Element, width: Double, height: Double,
                fonts: FontLibrary? = nil, fallbackMetrics: FontMetrics? = nil,
                theme: Theme? = nil, inheritedStyles: [XML.Element] = [],
                defaultPointSize: Double = 18, lineSpacing: Double = 1,
                fontScale: Double? = nil, lineSpacingReduction: Double? = nil,
                slideNumber: Int? = nil, maxLines: Int = 4096,
                insets: (left: Double, top: Double, right: Double, bottom: Double)? = nil,
                verticalAnchor: String? = nil, context: Context = .shape) {
        self.init(textBody: textBody, width: width, height: height, fonts: fonts,
            fallbackMetrics: fallbackMetrics, theme: theme, inheritedStyles: inheritedStyles,
            defaultPointSize: defaultPointSize, lineSpacing: lineSpacing, fontScale: fontScale,
            lineSpacingReduction: lineSpacingReduction, slideNumber: slideNumber,
            maxLines: maxLines, insets: insets, verticalAnchor: verticalAnchor,
            context: context, preparation: nil)
    }

    package init(textBody: XML.Element, width: Double, height: Double,
                fonts: FontLibrary? = nil, fallbackMetrics: FontMetrics? = nil,
                theme: Theme? = nil, inheritedStyles: [XML.Element] = [],
                defaultPointSize: Double = 18, lineSpacing: Double = 1,
                fontScale: Double? = nil, lineSpacingReduction: Double? = nil,
                slideNumber: Int? = nil, maxLines: Int = 4096,
                insets: (left: Double, top: Double, right: Double, bottom: Double)? = nil,
                verticalAnchor: String? = nil, context: Context = .shape, preparation: Preparation?) {
        let bodies = [textBody.firstChild(named: "a:bodyPr")].compactMap { $0 }
            + inheritedStyles.filter { $0.name == "a:bodyPr" }
        let body = XML.Element("a:bodyPr")
        for source in bodies.reversed() {
            for (key, value) in source.attributes { body[attribute: key] = value }
        }
        if let autofit = bodies.lazy.compactMap({ source in
            source.childElements.first { ["a:normAutofit", "a:noAutofit", "a:spAutoFit"].contains($0.name) }
        }).first { body.appendElement(autofit) }
        func inset(_ key: String, _ value: Double) -> Double {
            body.coordinate(key).map { Double($0) / Double(EMU.perPoint) } ?? value
        }
        let margins = insets ?? (inset("lIns", 7.2), inset("tIns", 3.6), inset("rIns", 7.2), inset("bIns", 3.6))
        let availableWidth = max(0, width - margins.0 - margins.2)
        let availableHeight = max(0, height - margins.1 - margins.3)
        let autofit = body.firstChild(named: "a:normAutofit")
        let storedScale = Self.number(autofit, "fontScale", 100_000) / 1000
        let scale = Self.bounded(fontScale ?? (context == .tableCell ? 100 : storedScale), 0.1...100) / 100
        let reduction = Self.bounded(lineSpacingReduction ?? Self.number(autofit, "lnSpcReduction", 0) / 1000, 0...100) / 100
        let wrap = body[attribute: "wrap"] != "none"
        // DrawingML suppresses spacing at the text body's outer edges unless
        // explicitly requested. Interior paragraph spacing is unaffected.
        let useEdgeParagraphSpacing = ["1", "true"].contains(body[attribute: "spcFirstLastPara"] ?? "0")
        let paragraphs = textBody.children(named: "a:p")
        let lineLimit = max(1, min(maxLines, 65536))
        let hasRegisteredFonts = fonts?.isEmpty == false
        var output: [RichTextLine] = [], warnings: [ShapingDiagnostic] = []
        if context == .tableCell, storedScale != 100, fontScale == nil {
            warnings.append(.unsupportedLayoutFeature("Native table cells ignore stored fontScale; rendering at full size"))
        }
        let unsupportedTableReduction = context == .tableCell && Self.number(autofit, "lnSpcReduction", 0) != 0
        if unsupportedTableReduction {
            warnings.append(.unsupportedLayoutFeature("Native table line-spacing reduction is not verified"))
        }
        var cursor = 0.0, didTruncate = false, overflowWidth = false
        var emergencyLineBreak = false
        var measuredBottom = 0.0
        var trailingLineGap = 0.0
        var plain: [PlainParagraph]? = wrap && (body[attribute: "vert"] ?? "horz") == "horz"
            && (body[attribute: "numCol"] ?? "1") == "1" ? [] : nil
        var numberByLevel: [Int: Int] = [:]

        struct Atom {
            var text: String
            let styleIndex: Int
            var width: Double
            let ascent: Double
            let height: Double
            let drawingML: Bool
            // Run identity for text; original atom index for tab metadata.
            let source: Int
            var breakAfter: Bool
            var tab = false
            var hard = false
        }
        @inline(never)
        func appendOrderedGlyphs(_ glyphs: [ShapedGlyph], scalars: [Unicode.Scalar],
                                 breaks: Set<Int>, styleIndex: Int, tracking: Double,
                                 ascent: Double, lineHeight: Double, drawingML: Bool,
                                 source: Int, atoms: inout [Atom]) -> Bool {
            // General LTR shaping can already be in logical cluster order.
            // Validate before appending: repeated/overlapping ranges retain
            // dictionary accumulation, including all of its operation order.
            var previousEnd = 0
            for glyph in glyphs {
                guard glyph.bidiLevel == 0, !glyph.scalarRange.isEmpty,
                      glyph.scalarRange.lowerBound >= previousEnd else { return false }
                previousEnd = glyph.scalarRange.upperBound
            }
            if glyphs.isEmpty {
                if !breaks.isEmpty, let last = atoms.last, !last.hard, !last.tab {
                    atoms[atoms.count - 1].breakAfter = true
                }
                return true
            }
            if let firstRange = glyphs.first?.scalarRange, firstRange.lowerBound > 0,
               (1...firstRange.lowerBound).contains(where: breaks.contains),
               let last = atoms.last, !last.hard, !last.tab {
                atoms[atoms.count - 1].breakAfter = true
            }
            for i in glyphs.indices {
                let glyph = glyphs[i]
                let range = glyph.scalarRange
                let value = String(String.UnicodeScalarView(scalars[range]))
                // A single glyph may cover multiple source scalars (NFC or a
                // ligature). Match the dictionary's default-zero addition.
                let advance = 0.0 + glyph.advance
                let gapEnd = i + 1 < glyphs.count ? glyphs[i + 1].scalarRange.lowerBound : scalars.count
                let breakAfter = breaks.contains(range.upperBound)
                    || (range.upperBound < gapEnd && ((range.upperBound + 1)...gapEnd).contains(where: breaks.contains))
                atoms.append(Atom(text: value, styleIndex: styleIndex,
                    width: advance + tracking * Double(value.count),
                    ascent: ascent, height: lineHeight, drawingML: drawingML,
                    source: source, breakAfter: breakAfter))
            }
            return true
        }
        for (paragraphIndex, paragraph) in paragraphs.enumerated() {
            if output.count >= lineLimit { didTruncate = true; break }
            func prepare(at scale: Double) -> Preparation.Paragraph {
                Self.prepareParagraph(paragraph, textBody: textBody, fonts: fonts, fallbackMetrics: fallbackMetrics,
                    theme: theme, inheritedStyles: inheritedStyles, defaultSize: defaultPointSize,
                    scale: scale, slideNumber: slideNumber)
            }
            let input = preparation?.paragraph(for: paragraph) { prepare(at: 1) } ?? prepare(at: scale)
            let level = input.level, properties = input.properties, defaults = input.defaults, emptyDefaults = input.emptyDefaults
            func attribute(_ name: String) -> String? { properties.lazy.compactMap { $0[attribute: name] }.first }
            func child(_ name: String) -> XML.Element? { properties.lazy.compactMap { $0.firstChild(named: name) }.first }
            func choice(_ names: [String]) -> XML.Element? {
                properties.lazy.compactMap { property in property.childElements.first { names.contains($0.name) } }.first
            }
            var indent = input.indent, left = input.left, right = input.right
            let defaultTab = input.defaultTab, tabs = input.tabs
            let fixedSpacing = input.fixedSpacing, percentageSpacing = input.percentageSpacing
            var baseStyle = input.baseStyle, baseSize = input.baseSize, pieces = input.pieces
            if preparation != nil {
                // Preserve resolve's arithmetic order: bounds / 100, then scale.
                baseStyle?.fontSize *= scale
                baseStyle?.tracking *= scale
                baseSize *= scale
                for i in pieces.indices {
                    pieces[i].style.fontSize *= scale
                    pieces[i].style.tracking *= scale
                }
            }
            let baseMetrics = input.baseMetrics
            func face(_ style: ResolvedTextRun) -> FontMetrics? {
                if hasRegisteredFonts, let name = style.fontFamily,
                   let library = fonts,
                   let key = library.previewFace(for: FontFaceKey(family: name, bold: style.bold, italic: style.italic)) {
                    return library.metrics(for: key)
                }
                return fallbackMetrics
            }
            func lineMetrics(_ metrics: FontMetrics?, size: Double) -> (ascent: Double, height: Double, drawingML: Bool) {
                if let share = metrics?.drawingMLAscentShare {
                    let height = size * 1.2
                    return (height * share, height, true)
                }
                return (metrics?.ascent(pointSize: size) ?? size,
                        metrics?.lineHeight(pointSize: size) ?? size * 4 / 3, false)
            }
            var empty = lineMetrics(baseMetrics, size: baseSize)
            var emptyHeight = empty.height
            func spacing(_ element: XML.Element?, relativeTo height: Double) -> Double {
                guard let element else { return 0 }
                if let pts = element.firstChild(named: "a:spcPts") { return Self.bounded(Self.number(pts, "val", 0), 0...1e8) / 100 }
                if let pct = element.firstChild(named: "a:spcPct") { return height * Self.bounded(Self.number(pct, "val", 0), 0...1e7) / 100000 }
                return 0
            }
            var atoms: [Atom] = [], source = 0, hasTabs = false
            let nativeLeftToRight = input.nativeLeftToRight
            var usesNativeAdvanceGrid = nativeLeftToRight
            // Each nonempty piece owns one resolved style for this paragraph.
            // Atoms share its index instead of retaining all style strings per glyph.
            var runStyles: [ResolvedTextRun] = []
            // Native PowerPoint draws individual common Latin ligature components.
            // One policy covers all source text after field substitution, before
            // case conversion. Non-ASCII and RTL paragraphs retain general shaping.
            let nativeLatinLigatures = nativeLeftToRight && pieces.allSatisfy {
                $0.text.utf8.allSatisfy { $0 < 128 }
            }
            // Explicit spacing keeps its independently calibrated vertical
            // model. Native paint/measurement sizing is resolved separately.
            let explicitSpacing = fixedSpacing != nil || (percentageSpacing != nil && percentageSpacing != 100000)
            func supportsNativePaint(_ style: ResolvedTextRun, metrics: FontMetrics?) -> Bool {
                guard let metrics, style.baselineShift == 0,
                      metrics.isBold == style.bold, metrics.isItalic == style.italic else { return false }
                return !(explicitSpacing && scale != 1 && style.fontSize.rounded() == 0)
            }
            // Preflight is cheap and shares the already resolved run/face data.
            // Unexpected substitutions take the rare uncalibrated fallback below.
            var nativePaint = nativeLatinLigatures && !unsupportedTableReduction && scale >= 0.01
                && pieces.allSatisfy { piece in
                    guard !piece.text.isEmpty else { return true }
                    return supportsNativePaint(piece.style, metrics: piece.metrics)
                        && piece.text.utf8.allSatisfy { (32...126).contains($0) || [9, 10, 13].contains($0) }
                }
            if nativeLatinLigatures && !nativePaint && !unsupportedTableReduction,
               pieces.contains(where: { piece in
                   guard !piece.text.isEmpty, let metrics = piece.metrics else { return false }
                   return piece.style.baselineShift != 0 || metrics.isBold != piece.style.bold
                       || metrics.isItalic != piece.style.italic || scale < 0.01
               }) {
                warnings.append(.unsupportedLayoutFeature("Native glyph paint requires resolved scalar Latin faces without synthetic styles or baseline shifts"))
            }
            let nativeSpacing = explicitSpacing && nativeLatinLigatures && !unsupportedTableReduction
                && (fixedSpacing != nil || (percentageSpacing ?? 0) > reduction * 100000)
            // Nil identifies the single explicitly provided fallback metric.
            // Preserve actual source vertical metrics separately from scaled line
            // values; family names cannot establish metric equivalence.
            typealias SpacingMetric = (ascent: Double, height: Double, face: FontFaceKey?,
                                       ascentShare: Double, windowsHeight: Double)
            func spacingMetric(_ metrics: FontMetrics?, size: Double, style: ResolvedTextRun?) -> SpacingMetric? {
                guard nativeSpacing, let metrics, let share = metrics.drawingMLAscentShare,
                      let windowsHeight = metrics.drawingMLWindowsHeight else { return nil }
                let metricSize = scale == 1 ? size : size.rounded()
                // No native minimum is assumed for a tiny scaled font. Retain
                // its original metrics rather than create a zero-height ratio.
                guard metricSize > 0 else { return nil }
                let compatible = !["0", "false"].contains(body[attribute: "compatLnSpc"] ?? "1")
                let height = metricSize * (compatible ? 1.2 : windowsHeight)
                let face = style.flatMap { run in run.fontFamily.flatMap { family in
                    fonts?.previewFace(for: FontFaceKey(family: family, bold: run.bold, italic: run.italic))
                } }
                return (height * share, height, face, share, windowsHeight)
            }
            let emptySpacingMetric = spacingMetric(baseMetrics, size: baseSize, style: baseStyle)
            var spacingRunMetrics: [SpacingMetric?] = []
            var intactPieces: [(atomCount: Int, exact: Double)?] = []
            func shapePieces() {
                intactPieces = Array(repeating: nil, count: pieces.count)
                for piece in pieces {
                    let text = piece.text, metrics = piece.metrics
                    if let substitution = piece.previewSubstitution { warnings.append(.unsupportedLayoutFeature(substitution)) }
                    source += 1
                    var style = piece.style
                    style.usesStandardLigatures = !nativeLatinLigatures
                    if nativePaint { style.nativeSizing = scale == 1 ? .authored : .scaled }
                    let styleIndex = runStyles.count
                    if !text.isEmpty { runStyles.append(style) }
                    if nativeSpacing, !text.isEmpty {
                        spacingRunMetrics.append(spacingMetric(metrics, size: style.fontSize, style: style))
                    }
                    if metrics == nil {
                        warnings.append(.unsupportedLayoutFeature("Unregistered font face: " + (style.fontFamily ?? "unspecified")))
                    }
                    let vertical = lineMetrics(metrics, size: style.measurementPointSize)
                    let ascent = vertical.ascent, lineHeight = vertical.height
                    // Segment control characters before shaping: tabs are paragraph geometry.
                    var segment = ""
                    var hadControl = false
                    func appendSegment() {
                        guard !segment.isEmpty else { return }
                        if metrics == nil { usesNativeAdvanceGrid = false }
                        // ASCII fallback text has one scalar per grapheme and only
                        // space/hyphen break opportunities after control splitting.
                        // Keep the same atom arithmetic without rescanning it through
                        // the Unicode breaker and materializing an offset set.
                        if metrics == nil, segment.utf8.allSatisfy({ $0 < 128 }) {
                            for byte in segment.utf8 {
                                let value = String(Unicode.Scalar(byte))
                                atoms.append(Atom(text: value, styleIndex: styleIndex,
                                    width: style.fontSize * (byte == 32 ? 0.25 : 0.42) + style.tracking,
                                    ascent: ascent, height: lineHeight, drawingML: vertical.drawingML,
                                    source: source, breakAfter: byte == 32 || byte == 45))
                            }
                            segment = ""
                            return
                        }
                        if let metrics {
                            let startAtomCount = atoms.count
                            let input = preparation?.segment(segment)
                            let shaper = TextShaper(metrics)
                            let shaped = input.map {
                                shaper.shape($0.input, pointSize: style.measurementPointSize,
                                    kerning: style.usesKerning, standardLigatures: style.usesStandardLigatures)
                            } ?? shaper.shape(segment, pointSize: style.measurementPointSize,
                                kerning: style.usesKerning, standardLigatures: style.usesStandardLigatures)
                            let breaks = input?.breaks ?? Set(shaped.breaks.map(\.scalarOffset))
                            warnings.append(contentsOf: shaped.diagnostics)
                            if shaped.glyphs.contains(where: { $0.bidiLevel > 0 }) {
                                warnings.append(.unsupportedLayoutFeature("Rich-text bidirectional span ordering requires a verified paragraph renderer"))
                            }
                            let scalars = input?.scalars ?? Array(segment.unicodeScalars)
                            let nativeGrid = nativeLeftToRight && Self.supportsNativeAdvanceGrid(shaped, text: segment)
                            let exactAdvance = (nativeGrid ? shaped.glyphs.reduce(0) {
                                $0 + Self.nativeAdvance($1, font: metrics, pointSize: style.measurementPointSize)
                            } : shaped.width) + Double(segment.count) * style.tracking
                            if !nativeGrid {
                                usesNativeAdvanceGrid = false
                                warnings.append(.unsupportedLayoutFeature("Native advance rounding outside single-scalar left-to-right ASCII glyphs is not verified"))
                            }
                            if nativeGrid, shaped.glyphs.enumerated().allSatisfy({ $0.element.scalarRange.lowerBound == $0.offset }) {
                                // Verified one-scalar glyphs are already in logical order.
                                // Avoid a dictionary and sort for ordinary Latin slide text.
                                for glyph in shaped.glyphs {
                                    let value = String(scalars[glyph.scalarRange.lowerBound])
                                    atoms.append(Atom(text: value, styleIndex: styleIndex,
                                        width: Self.nativeAdvance(glyph, font: metrics, pointSize: style.measurementPointSize) + style.tracking,
                                        ascent: ascent, height: lineHeight, drawingML: vertical.drawingML,
                                        source: source, breakAfter: breaks.contains(glyph.scalarRange.upperBound)))
                                }
                                if !hadControl {
                                    intactPieces[source - 1] = (atoms.count - startAtomCount, exactAdvance)
                                }
                                segment = ""
                                return
                            }
                            if !nativeGrid, appendOrderedGlyphs(shaped.glyphs, scalars: scalars,
                                breaks: breaks, styleIndex: styleIndex, tracking: style.tracking,
                                ascent: ascent, lineHeight: lineHeight, drawingML: vertical.drawingML,
                                source: source, atoms: &atoms) {
                                if !hadControl, shaped.glyphs.reduce(0, { $0 + $1.scalarRange.count }) == scalars.count {
                                    intactPieces[source - 1] = (atoms.count - startAtomCount, exactAdvance)
                                }
                                segment = ""
                                return
                            }
                            // Logical cluster order makes line breaking independent of bidi.
                            // SVG delegates glyph drawing to its viewer; unsupported
                            // mixed-direction paragraph ordering is diagnosed above.
                            var grouped: [Range<Int>: Double] = [:]
                            for glyph in shaped.glyphs {
                                grouped[glyph.scalarRange, default: 0] += nativeGrid
                                    ? Self.nativeAdvance(glyph, font: metrics, pointSize: style.measurementPointSize) : glyph.advance
                            }
                            let sortedRanges = grouped.keys.sorted(by: { $0.lowerBound < $1.lowerBound })
                            if let firstRange = sortedRanges.first, firstRange.lowerBound > 0,
                               (1...firstRange.lowerBound).contains(where: breaks.contains),
                               let last = atoms.last, !last.hard, !last.tab {
                                atoms[atoms.count - 1].breakAfter = true
                            }
                            var expectedScalar = 0, coversAllScalars = true
                            for i in sortedRanges.indices {
                                let range = sortedRanges[i]
                                if range.lowerBound != expectedScalar { coversAllScalars = false }
                                expectedScalar = range.upperBound
                                let gapEnd = i + 1 < sortedRanges.count ? sortedRanges[i + 1].lowerBound : scalars.count
                                let breakAfter = breaks.contains(range.upperBound)
                                    || (range.upperBound < gapEnd && ((range.upperBound + 1)...gapEnd).contains(where: breaks.contains))
                                let value = String(String.UnicodeScalarView(scalars[range]))
                                atoms.append(Atom(text: value, styleIndex: styleIndex,
                                    width: (grouped[range] ?? 0) + style.tracking * Double(value.count),
                                    ascent: ascent, height: lineHeight, drawingML: vertical.drawingML,
                                    source: source, breakAfter: breakAfter))
                            }
                            if !hadControl, coversAllScalars, expectedScalar == scalars.count {
                                intactPieces[source - 1] = (atoms.count - startAtomCount, exactAdvance)
                            }
                        } else {
                            let breaks = Set(TextShaper.lineBreaks(in: segment).map(\.scalarOffset))
                            var scalarOffset = 0
                            for character in segment {
                                let value = String(character); scalarOffset += value.unicodeScalars.count
                                let ems = character.unicodeScalars.first.flatMap { TextShaper.eastAsianWidth($0.value) }
                                var breakAfter = breaks.contains(scalarOffset)
                                if ems == 0, let last = atoms.last, !last.hard, !last.tab {
                                    // A mark that begins a run stays with the character before it.
                                    breakAfter = breakAfter || last.breakAfter
                                    atoms[atoms.count - 1].breakAfter = false
                                }
                                atoms.append(Atom(text: value, styleIndex: styleIndex, width: ems == 0 ? 0
                                        : style.fontSize * (character == " " ? 0.25 : ems.map(Double.init) ?? 0.42) + style.tracking,
                                    ascent: ascent, height: lineHeight, drawingML: vertical.drawingML,
                                    source: source, breakAfter: breakAfter))
                            }
                        }
                        segment = ""
                    }
                    for character in style.text {
                        if character == "\t" || character == "\n" || character == "\r" || character == "\r\n" {
                            hadControl = true
                            intactPieces[source - 1] = nil
                            appendSegment()
                            if character == "\t" { hasTabs = true }
                            atoms.append(Atom(text: character == "\t" ? "\t" : "", styleIndex: styleIndex,
                                width: 0, ascent: ascent, height: lineHeight, drawingML: vertical.drawingML,
                                source: character == "\t" ? atoms.count : source,
                                breakAfter: false, tab: character == "\t", hard: character != "\t"))
                        } else { segment.append(character) }
                    }
                    appendSegment()
                }
            }
            let beforeShapingWarnings = warnings.count
            shapePieces()
            if nativePaint && !usesNativeAdvanceGrid {
                // Retry only the rejected paragraph once. A missing glyph or
                // substitution must not change neighboring paragraphs' policy.
                nativePaint = false
                atoms.removeAll(keepingCapacity: true)
                runStyles.removeAll(keepingCapacity: true)
                spacingRunMetrics.removeAll(keepingCapacity: true)
                source = 0; hasTabs = false; usesNativeAdvanceGrid = nativeLeftToRight
                warnings.removeSubrange(beforeShapingWarnings...)
                shapePieces()
                warnings.append(.unsupportedLayoutFeature("Native glyph paint rejected a paragraph with unsupported glyph mapping; retaining authored paint and measurement"))
            }
            // Native mixed-face exact-spacing controls cover real faces with
            // identical Windows vertical metrics in shapes, compatible spacing,
            // and zero reduction. Compute admission once after shaping fallback;
            // ordinary paragraphs do not parse or allocate any extra metadata.
            let equivalentSpacingFacesAllowed: Bool = {
                guard nativeSpacing, fixedSpacing != nil, context == .shape,
                      nativePaint, reduction == 0 else { return false }
                if let compatibility = body[attribute: "compatLnSpc"],
                   !["1", "true"].contains(compatibility) { return false }
                if let fontScale {
                    guard fontScale.isFinite, (1...100).contains(fontScale) else { return false }
                } else if let value = autofit?[attribute: "fontScale"] {
                    guard let value = Int(value), (1000...100000).contains(value) else { return false }
                }
                if let lineSpacingReduction {
                    guard lineSpacingReduction == 0 else { return false }
                } else if let value = autofit?[attribute: "lnSpcReduction"], Int(value) != 0 {
                    return false
                }
                return true
            }()
            if atoms.isEmpty, nativeLatinLigatures, let baseStyle, baseMetrics != nil,
               !supportsNativePaint(baseStyle, metrics: baseMetrics) {
                warnings.append(.unsupportedLayoutFeature("Native glyph paint requires resolved scalar Latin faces without synthetic styles or baseline shifts"))
            }
            if nativePaint, scale != 1, let baseStyle,
               supportsNativePaint(baseStyle, metrics: baseMetrics) {
                empty = lineMetrics(baseMetrics, size: max(1, baseSize.rounded()))
                emptyHeight = empty.height
            }
            if paragraphIndex > 0 || useEdgeParagraphSpacing {
                cursor += spacing(child("a:spcBef"), relativeTo: emptyHeight)
            }
            if usesNativeAdvanceGrid {
                // Paragraph coordinates use a twentieth-point conversion;
                // fractional body insets retain their original precision.
                indent = (indent * 20).rounded() / 20
                left = (left * 20).rounded() / 20
                right = (right * 20).rounded() / 20
            }
            // Measure each complete tab field once. Native PowerPoint anchors
            // the whole field even when its later words wrap to another line.
            // Trailing spaces do not contribute to center/right alignment.
            struct TabField {
                let width: Double
                let decimalWidth: Double
                let breakWidths: [Double]
            }
            // Sparse field metadata leaves the ordinary per-glyph atom small.
            var tabFields: [Int: TabField] = [:]
            if hasTabs {
                var tabIndex: Int?
                var fieldWidth = 0.0, decimalWidth: Double?, trailingWidth = 0.0
                var fieldBreakWidths: [Double] = []
                func finishField() {
                    guard let tabIndex else { return }
                    tabFields[atoms[tabIndex].source] = TabField(width: fieldWidth - trailingWidth,
                        decimalWidth: decimalWidth ?? (fieldWidth - trailingWidth),
                        breakWidths: fieldBreakWidths + [fieldWidth - trailingWidth])
                }
                for i in atoms.indices {
                    if atoms[i].tab || atoms[i].hard {
                        finishField()
                        tabIndex = atoms[i].tab ? i : nil
                        fieldWidth = 0; decimalWidth = nil; trailingWidth = 0; fieldBreakWidths = []
                    } else if tabIndex != nil {
                        if decimalWidth == nil, atoms[i].text == "." { decimalWidth = fieldWidth }
                        fieldWidth += atoms[i].width
                        trailingWidth = atoms[i].text == " " ? trailingWidth + atoms[i].width : 0
                        if atoms[i].breakAfter { fieldBreakWidths.append(fieldWidth - trailingWidth) }
                    }
                }
                finishField()
            }
            // A local buNone/choice suppresses inherited bullets as a group.
            let bulletProperties = properties.first { p in
                ["a:buNone", "a:buChar", "a:buAutoNum", "a:buBlip"].contains { p.firstChild(named: $0) != nil }
            }
            let hasPictureBullet = atoms.contains(where: { !$0.text.isEmpty })
                && bulletProperties?.firstChild(named: "a:buNone") == nil
                && bulletProperties?.firstChild(named: "a:buChar") == nil
                && bulletProperties?.firstChild(named: "a:buAutoNum") == nil
                && bulletProperties?.firstChild(named: "a:buBlip") != nil
            var bullet: ResolvedTextRun?
            var markerPositions: [Double]?
            var markerWidth = 0.0
            let markerBodyStyle = runStyles.first ?? baseStyle
            var markerSize: XML.Element?
            if atoms.contains(where: { !$0.text.isEmpty }), bulletProperties?.firstChild(named: "a:buNone") == nil {
                if let char = bulletProperties?.firstChild(named: "a:buChar")?[attribute: "char"] {
                    var run = runStyles.first ?? baseStyle ?? Self.resolve(text: "", properties: emptyDefaults,
                        theme: theme, defaultSize: defaultPointSize, scale: scale); run.text = char; bullet = run
                } else if let auto = bulletProperties?.firstChild(named: "a:buAutoNum") {
                    let start = Int(Self.bounded(Self.number(auto, "startAt", 1), 1...32767))
                    let hasLocalStart = bulletProperties === paragraph.firstChild(named: "a:pPr")
                        && auto[attribute: "startAt"] != nil
                    let value = hasLocalStart ? start : (numberByLevel[level] ?? start)
                    numberByLevel[level] = value + 1
                    var run = runStyles.first ?? baseStyle ?? Self.resolve(text: "", properties: emptyDefaults,
                        theme: theme, defaultSize: defaultPointSize, scale: scale); run.text = Self.numberLabel(value, type: auto[attribute: "type"] ?? "arabicPeriod"); bullet = run
                }
                if bullet != nil {
                    // A list marker follows text size/color, not its underline,
                    // strike or superscript decoration.
                    bullet?.decoration = ""
                    bullet?.baselineShift = 0
                    // Each schema choice inherits as a unit. Follow-text is an
                    // explicit override; a farther font/point size must not win.
                    // PowerPoint uses the text face for automatic numbering;
                    // the separate bullet face applies only to characters.
                    if bulletProperties?.firstChild(named: "a:buChar") != nil,
                       let font = choice(["a:buFontTx", "a:buFont"])?[attribute: "typeface"] {
                        bullet?.fontFamily = font == "+mj-lt" ? theme?.majorFont : font == "+mn-lt" ? theme?.minorFont : font
                    }
                    if let markerColor = choice(["a:buClrTx", "a:buClr"]),
                       markerColor.name == "a:buClr",
                       let resolved = DrawingColor.resolve(in: markerColor, theme: theme) {
                        bullet?.color = resolved.alpha < 1
                            ? "rgba(\(resolved.color.red),\(resolved.color.green),\(resolved.color.blue),\(resolved.alpha))"
                            : "#" + resolved.color.hex
                    }
                    markerSize = choice(["a:buSzTx", "a:buSzPct", "a:buSzPts"])
                    if let size = markerSize {
                        if size.name == "a:buSzPct" { bullet?.fontSize *= Self.bounded(Self.number(size, "val", 100000), 0...400000) / 100000 }
                        if size.name == "a:buSzPts" { bullet?.fontSize = Self.bounded(Self.number(size, "val", 1800), 100...400000) / 100 * scale }
                    }
                }
            }
            // Independent marker choices must be validated after changing face/size.
            bullet?.nativeSizing = nil
            // The native marker oracle covers ordinary LTR character bullets
            // and Arabic period numbering. Keep other marker forms on their
            // prior shaping path, independently of eligible body text.
            let characterMarker = bulletProperties?.firstChild(named: "a:buChar") != nil
            if var run = bullet, nativePaint, usesNativeAdvanceGrid, context == .shape,
               (attribute("algn") ?? "l") == "l", !explicitSpacing,
               Self.validNativeMarkerSize(markerSize),
               let firstAtom = atoms.first, !firstAtom.hard, !firstAtom.tab,
               let firstScalar = firstAtom.text.unicodeScalars.first, (33...126).contains(firstScalar.value),
               let bodyStyle = markerBodyStyle, bodyStyle.tracking == 0, !bodyStyle.italic, !bodyStyle.usesKerning,
               (characterMarker ? run.text == "•" : bulletProperties?.firstChild(named: "a:buAutoNum")?[attribute: "type"] == "arabicPeriod") {
                if characterMarker { run.bold = false; run.italic = false }
                run.nativeSizing = bodyStyle.nativeSizing
                if markerSize?.name == "a:buSzPct" {
                    run.fontSize = bodyStyle.measurementPointSize * Self.bounded(Self.number(markerSize, "val", 100000), 25000...400000) / 100000
                    run.nativeSizing = .scaled
                } else if markerSize?.name == "a:buSzPts" {
                    // An explicit marker size is independent of stored body autofit.
                    run.fontSize = Self.bounded(Self.number(markerSize, "val", 1800), 100...400000) / 100
                    run.nativeSizing = .scaled
                }
                if !run.usesKerning, let metrics = face(run), supportsNativePaint(run, metrics: metrics) {
                    let scalars = Array(run.text.unicodeScalars)
                    let glyphs = scalars.map { metrics.glyphID(for: $0) }
                    if glyphs.allSatisfy({ $0 != 0 }) {
                        var positions: [Double] = []
                        for glyph in glyphs {
                            positions.append(markerWidth)
                            let advance = Double(metrics.advance(ofGlyph: glyph)) * run.measurementPointSize / Double(metrics.unitsPerEm)
                            markerWidth += (advance * 8).rounded() / 8
                        }
                        // Preserve the public marker text's separator without
                        // using it to push body text or stretch painted glyphs.
                        positions.append(markerWidth)
                        markerPositions = positions
                        run.usesStandardLigatures = false
                        bullet = run
                    }
                }
            }
            let bulletAdvance: Double = bullet.map { run in
                if markerPositions != nil { return markerWidth }
                return face(run)?.width(of: run.text + " ", pointSize: run.fontSize)
                    ?? Double(run.text.count + 1) * run.fontSize * 0.42
            } ?? 0
            let defaultSpacing = Self.bounded(lineSpacing, 0...100)
            let align = attribute("algn") ?? "l"
            var lineAtoms: [Atom] = [], lineWidth = 0.0, firstLine = true, index = 0
            func startX() -> Double {
                let markerOffset = firstLine ? max(0, indent + bulletAdvance) : 0
                let nonTextBulletOffset = firstLine ? (hasPictureBullet ? max(0, indent) : indent) : 0
                let value = left + (bullet != nil ? markerOffset : nonTextBulletOffset)
                return usesNativeAdvanceGrid ? max(0, value) : value
            }
            func limit() -> Double { max(0, availableWidth - right - startX()) }
            // Native wrap decisions use an eighth-point capacity grid. Keep the
            // original extent for center alignment and paragraph geometry.
            func breakLimit() -> Double {
                usesNativeAdvanceGrid
                    ? max(0, floor(availableWidth * 8) / 8 - right - startX()) : limit()
            }
            // Word-space justification is verified for left-to-right Latin text.
            // Other scripts may require inter-character spacing or kashidas.
            // DrawingML `dist`/`thaiDist` distribute every line, including the
            // final one; otherwise they share `just`'s word-space expansion.
            let justifyLastLine = align == "dist" || align == "thaiDist"
            let justifiedAlignment = align == "just" || justifyLastLine
            let latinParagraph = !(hasTabs || justifiedAlignment) || !atoms.contains(where: { atom in
                    atom.text.unicodeScalars.contains { scalar in
                        let value = scalar.value
                        return !(value <= 0x024F || (0x0300...0x036F).contains(value)
                            || ((0x2000...0x206F).contains(value)
                                && !(0x202A...0x202E).contains(value)
                                && !(0x2066...0x2069).contains(value)
                                && value != 0x200F))
                    }
                })
            let standardTabs = latinParagraph && !["1", "true"].contains(attribute("rtl") ?? "0")
            if hasTabs, !standardTabs {
                warnings.append(.unsupportedLayoutFeature("Tab alignment outside left-to-right Latin text is not verified; using left tab alignment"))
            }
            if tabs.contains(where: { !["l", "ctr", "r", "dec"].contains($0.alignment) }) {
                warnings.append(.unsupportedLayoutFeature("Unknown tab alignment; using left tab alignment"))
            }
            func tabAdvance(_ atom: Atom, at position: Double) -> Double {
                var low = 0, high = tabs.count
                while low < high {
                    let middle = low + (high - low) / 2
                    if tabs[middle].position > position + 0.001 { high = middle }
                    else { low = middle + 1 }
                }
                let custom = low < tabs.count ? tabs[low] : nil
                let stop = custom?.position ?? (floor(position / defaultTab) + 1) * defaultTab
                let alignment = standardTabs ? custom?.alignment ?? "l" : "l"
                let field = tabFields[atom.source]
                let fieldWidth = field?.width ?? 0
                let offset: Double
                switch alignment {
                case "ctr":
                    let centeredStart = stop - fieldWidth / 2
                    let rightEdge = availableWidth - right
                    if wrap, centeredStart > position, stop + fieldWidth / 2 > rightEdge,
                       let visibleWidth = field?.breakWidths.last(where: { $0 <= rightEdge - position }) {
                        // Office fits the longest word-boundary prefix into the
                        // remaining line, then pins its right edge to the box.
                        // A center field already colliding with its prefix keeps
                        // zero tab advance; noWrap keeps the full-field center.
                        return max(0, rightEdge - visibleWidth - position)
                    }
                    offset = fieldWidth / 2
                case "r": offset = fieldWidth
                case "dec": offset = (field?.decimalWidth ?? 0)
                default: offset = 0
                }
                return max(0, stop - position - offset)
            }
            var canJustify = justifiedAlignment
            if !["l", "ctr", "r", "just", "dist", "thaiDist"].contains(align) {
                warnings.append(.unsupportedLayoutFeature("Paragraph alignment '\(align)' is not implemented; using left alignment"))
            }
            if canJustify {
                if ["1", "true"].contains(attribute("rtl") ?? "0") {
                    warnings.append(.unsupportedLayoutFeature("Justification of RTL paragraphs is not verified; using left alignment"))
                    canJustify = false
                }
                if !latinParagraph {
                    warnings.append(.unsupportedLayoutFeature("Justification outside left-to-right Latin text is not verified; using left alignment"))
                    canJustify = false
                }
            }
            // Office's distributed alignment also widens inter-character spacing
            // (a one-word line spans the box). Only word spaces are widened here,
            // so the layout remains a diagnosed approximation.
            if canJustify && justifyLastLine {
                warnings.append(.unsupportedLayoutFeature("Paragraph alignment '\(align)' is approximated: lines are distributed by word spacing; PowerPoint also spreads inter-character spacing, which is not modeled"))
            }
            func emit(justify: Bool = false, emptyMetrics: (ascent: Double, height: Double, drawingML: Bool)? = nil,
                      emptySpacing: SpacingMetric? = nil) {
                guard output.count < lineLimit else { didTruncate = true; return }
                let lastTab = hasTabs ? lineAtoms.lastIndex(where: \.tab) ?? -1 : -1
                // Re-shape complete line fragments: a kerning pair that crossed
                // an automatic break must not squeeze the final glyph of a line.
                // With neither registered faces nor fallback metrics, face()
                // always returns nil and this traversal cannot change any width.
                if hasRegisteredFonts || fallbackMetrics != nil {
                    var fragmentStart = 0
                    while fragmentStart < lineAtoms.count {
                        if lineAtoms[fragmentStart].tab { fragmentStart += 1; continue }
                        var end = fragmentStart + 1
                        while end < lineAtoms.count && !lineAtoms[end].tab
                            && lineAtoms[end].source == lineAtoms[fragmentStart].source { end += 1 }
                        let fragment = lineAtoms[fragmentStart..<end]
                        let style = runStyles[lineAtoms[fragmentStart].styleIndex]
                        // Text atoms retain their one-based source-piece index,
                        // including empty runs. Font resolution is already complete
                        // for this immutable paragraph; only fragment text changes.
                        if let font = pieces[lineAtoms[fragmentStart].source - 1].metrics {
                            let exact: Double
                            if let intact = intactPieces[lineAtoms[fragmentStart].source - 1],
                               fragment.count == intact.atomCount {
                                exact = intact.exact
                            } else {
                                let value = fragment.map(\.text).joined()
                                func measureFragment() -> Double {
                                    let shaped = TextShaper(font).shape(value, pointSize: style.measurementPointSize, kerning: style.usesKerning, standardLigatures: style.usesStandardLigatures)
                                    let nativeGrid = nativeLeftToRight && Self.supportsNativeAdvanceGrid(shaped, text: value)
                                    return nativeGrid ? shaped.glyphs.reduce(0) {
                                        $0 + Self.nativeAdvance($1, font: font, pointSize: style.measurementPointSize)
                                    } : shaped.width
                                }
                                let advance = preparation?.fragments?.advance(value, style: style,
                                    nativeLTR: nativeLeftToRight, create: measureFragment) ?? measureFragment()
                                exact = advance + Double(value.count) * style.tracking
                            }
                            let adjustment = exact - fragment.reduce(0) { $0 + $1.width }
                            lineAtoms[end - 1].width += adjustment; lineWidth += adjustment
                        }
                        fragmentStart = end
                    }
                }
                // Re-anchor tabs after fragment shaping without remeasuring the
                // complete fields. Prefix kerning changes must not move a stop.
                if lastTab >= 0 {
                    lineWidth = 0
                    for i in lineAtoms.indices {
                        if lineAtoms[i].tab { lineAtoms[i].width = tabAdvance(lineAtoms[i], at: startX() + lineWidth) }
                        lineWidth += lineAtoms[i].width
                    }
                }
                // Only interior word spaces after the last tab receive the remaining width. Keep
                // edge spaces in the text, but exclude trailing whitespace from
                // the visible right edge, just as the overflow test does.
                var expandedSpaces: Set<Int> = []
                if canJustify && justify,
                   let first = lineAtoms.indices.first(where: {
                       $0 > lastTab && lineAtoms[$0].text != " "
                   }),
                   let last = lineAtoms.lastIndex(where: { $0.text != " " }), first < last {
                    let trailing = lineAtoms[(last + 1)...].reduce(0) { $0 + $1.width }
                    let remaining = max(0, limit() - (lineWidth - trailing))
                    if remaining > 0 {
                        for i in first..<last where lineAtoms[i].text == " " { expandedSpaces.insert(i) }
                        if !expandedSpaces.isEmpty {
                            let added = remaining / Double(expandedSpaces.count)
                            for i in expandedSpaces { lineAtoms[i].width += added }
                            lineWidth += remaining
                        }
                    }
                }
                // Read numeric fields directly instead of copying the complete
                // styled Atom through separate lazy-map reductions. Initialize
                // from the first element and keep max()'s strict comparison order.
                let emptyLine = emptyMetrics ?? empty
                var naturalHeight = emptyLine.height, maximumAscent = emptyLine.ascent
                var drawingML = emptyLine.drawingML
                if !lineAtoms.isEmpty {
                    naturalHeight = lineAtoms[0].height
                    maximumAscent = lineAtoms[0].ascent
                    drawingML = lineAtoms[0].drawingML
                    for i in lineAtoms.indices.dropFirst() {
                        let height = lineAtoms[i].height, ascent = lineAtoms[i].ascent
                        if naturalHeight < height { naturalHeight = height }
                        if maximumAscent < ascent { maximumAscent = ascent }
                        drawingML = drawingML && lineAtoms[i].drawingML
                    }
                }
                var ascent: Double
                if drawingML, !lineAtoms.isEmpty {
                    // Share the line box between the participating faces. Sizes
                    // determine the box height; each face supplies its normalized
                    // ascent/descent, rather than bringing its hhea line gap.
                    var above = lineAtoms[0].ascent / lineAtoms[0].height
                    var below = 1 - lineAtoms[0].ascent / lineAtoms[0].height
                    for i in lineAtoms.indices.dropFirst() {
                        let nextAbove = lineAtoms[i].ascent / lineAtoms[i].height
                        let nextBelow = 1 - lineAtoms[i].ascent / lineAtoms[i].height
                        if above < nextAbove { above = nextAbove }
                        if below < nextBelow { below = nextBelow }
                    }
                    ascent = naturalHeight * above / (above + below)
                } else {
                    ascent = maximumAscent
                }
                var calibratedMetric: SpacingMetric?
                if nativeSpacing, usesNativeAdvanceGrid, drawingML {
                    if let first = lineAtoms.first {
                        calibratedMetric = spacingRunMetrics[first.styleIndex]
                        for atom in lineAtoms.dropFirst() {
                            guard let candidate = spacingRunMetrics[atom.styleIndex],
                                  let current = calibratedMetric else { calibratedMetric = nil; break }
                            if candidate.face != current.face {
                                guard equivalentSpacingFacesAllowed,
                                      candidate.face != nil, current.face != nil,
                                      candidate.ascentShare == current.ascentShare,
                                      candidate.windowsHeight == current.windowsHeight else {
                                    warnings.append(.unsupportedLayoutFeature("Native explicit line spacing with multiple font faces on one line is not verified"))
                                    calibratedMetric = nil; break
                                }
                            }
                            if candidate.height > current.height { calibratedMetric = candidate }
                        }
                    } else { calibratedMetric = emptySpacing ?? (emptyMetrics == nil ? emptySpacingMetric : nil) }
                }
                if let metric = calibratedMetric {
                    naturalHeight = metric.height
                    ascent = metric.ascent
                }
                let naturalDescent = naturalHeight - ascent
                let spacingAdvance: Double
                if let fixedSpacing { spacingAdvance = calibratedMetric == nil ? fixedSpacing : fixedSpacing.rounded() }
                else if let percentageSpacing {
                    // Native percentage reduction subtracts percentage points;
                    // exact spacing ignores reduction. Ordinary/100% spacing
                    // retains its prior proportional-reduction behavior.
                    let percentage = calibratedMetric == nil ? percentageSpacing : percentageSpacing - reduction * 100000
                    spacingAdvance = naturalHeight * percentage / 100000
                }
                else { spacingAdvance = input.hasDeclaredSpacing ? 0 : naturalHeight * defaultSpacing }
                if calibratedMetric != nil { ascent = spacingAdvance * 0.75 }
                let advance = calibratedMetric == nil ? spacingAdvance * (1 - reduction) : spacingAdvance
                // Explicit line spacing determines the next baseline, not an
                // extra gap below the final line. Including that gap in the
                // anchored block moves bottom/center-aligned text upward.
                // Retain generic fallback metrics until native evidence covers
                // them; the DrawingML line box has an explicit natural height.
                trailingLineGap = drawingML && (fixedSpacing != nil || calibratedMetric != nil)
                    ? max(0, advance - naturalHeight) : 0
                let extra = align == "ctr" ? (limit() - lineWidth) / 2 : align == "r" ? breakLimit() - lineWidth : 0
                var spans: [RichTextSpan] = [], x = margins.0 + startX() + max(0, extra)
                if firstLine, var run = bullet {
                    run.text += " "
                    let width = markerPositions != nil ? markerWidth : face(run)?.width(of: run.text, pointSize: run.fontSize) ?? Double(run.text.count) * run.fontSize * 0.42
                    let markerX = margins.0 + left + indent + max(0, extra)
                    var span = RichTextSpan(run: run, x: markerX, width: width)
                    span.scalarPositions = markerPositions?.map { markerX + $0 }
                    spans.append(span)
                }
                var previousSource: Int?
                for (atomIndex, atom) in lineAtoms.enumerated() {
                    if atom.tab { x += atom.width; previousSource = nil; continue }
                    // Isolate expanded spaces so SVG's textLength never scales
                    // the letters of a justified word along with its whitespace.
                    let expanded = expandedSpaces.contains(atomIndex)
                    if previousSource == atom.source, !spans.isEmpty, !expanded {
                        if nativePaint {
                            if spans[spans.count - 1].scalarPositions == nil {
                                spans[spans.count - 1].scalarPositions = [spans[spans.count - 1].x]
                            }
                            spans[spans.count - 1].scalarPositions?.append(x)
                        }
                        spans[spans.count - 1].run.text += atom.text
                        spans[spans.count - 1].width += atom.width
                    } else {
                        var run = runStyles[atom.styleIndex]; run.text = atom.text
                        spans.append(RichTextSpan(run: run, x: x, width: atom.width,
                            followsPreviousRun: previousSource != nil && !expanded))
                    }
                    previousSource = expanded ? nil : atom.source; x += atom.width
                }
                let trailingSpace = lineAtoms.reversed().prefix(while: { $0.text == " " }).reduce(0) { $0 + $1.width }
                overflowWidth = overflowWidth || lineWidth - trailingSpace > limit() + 0.01
                // PowerPoint's content-relative baseline is rounded after the
                // unrounded line advances accumulate. Rounding the ascent first
                // gives incorrect mixed-size and repeated-line spacing. This is
                // point geometry, independent of SVG pixel size or rasterizer.
                // Guard exact half-point ties from binary accumulation error in
                // fractional percentage pitches. Ordinary geometry is unchanged.
                let baseline = drawingML ? (cursor + ascent + (calibratedMetric == nil ? 0 : 1e-9)).rounded() : cursor + ascent
                if drawingML {
                    // Rounding and reduced/exact line spacing can place the last
                    // descent beyond the flow advance. Fitting must include that
                    // extent, without feeding it back into subsequent line pitch.
                    let bottom = calibratedMetric == nil
                        ? baseline + naturalHeight - ascent : cursor + ascent + naturalDescent
                    measuredBottom = max(measuredBottom, bottom)
                }
                output.append(RichTextLine(spans: spans, baseline: baseline,
                                           height: advance, width: lineWidth,
                                           visibleWidth: lineWidth - trailingSpace,
                                           paragraphIndex: paragraphIndex))
                cursor += advance; lineAtoms = []; lineWidth = 0; firstLine = false
            }
            let firstOutput = output.count, firstLimit = limit()
            while index < atoms.count {
                if output.count >= lineLimit { didTruncate = true; break }
                var atom = atoms[index]
                if atom.hard {
                    // a:br ends a line, not the paragraph. PowerPoint also
                    // justifies this line; only the final paragraph line is exempt.
                    // Only an empty line uses its terminating break's metrics.
                    // A populated line keeps the metrics of its visible runs.
                    emit(justify: true, emptyMetrics: (atom.ascent, atom.height, atom.drawingML),
                        emptySpacing: nativeSpacing ? spacingRunMetrics[atom.styleIndex] : nil)
                    index += 1; continue
                }
                if atom.tab {
                    let position = startX() + lineWidth
                    atom.width = tabAdvance(atom, at: position)
                }
                if wrap && atom.text != " " && !lineAtoms.isEmpty && lineWidth + atom.width > breakLimit() + 0.001 {
                    let tabBoundary = hasTabs ? lineAtoms.lastIndex(where: \.tab) : nil
                    let wordBoundary = lineAtoms.lastIndex(where: \.breakAfter)
                    if let tabBoundary, tabBoundary > 0, tabBoundary > (wordBoundary ?? -1),
                       lineAtoms[...tabBoundary].reduce(0, { $0 + $1.width }) < limit() - 0.001 {
                        // If the first word after a tab does not fit, the tab
                        // travels with that field and selects a stop on its new
                        // line. A tab exactly at the right edge ends its current
                        // line; a tab-only line beyond the box still overflows.
                        let carry = Array(lineAtoms[tabBoundary...])
                        lineAtoms.removeSubrange(tabBoundary...)
                        lineWidth = lineAtoms.reduce(0) { $0 + $1.width }; emit(justify: true)
                        lineAtoms = carry; lineWidth = 0
                        for i in lineAtoms.indices {
                            if lineAtoms[i].tab { lineAtoms[i].width = tabAdvance(lineAtoms[i], at: startX() + lineWidth) }
                            lineWidth += lineAtoms[i].width
                        }
                    } else if let split = wordBoundary, split + 1 < lineAtoms.count {
                        let carry = Array(lineAtoms[(split + 1)...])
                        lineAtoms.removeSubrange((split + 1)...)
                        lineWidth = lineAtoms.reduce(0) { $0 + $1.width }; emit(justify: true)
                        lineAtoms = carry; lineWidth = 0
                        for i in lineAtoms.indices {
                            if lineAtoms[i].tab { lineAtoms[i].width = tabAdvance(lineAtoms[i], at: startX() + lineWidth) }
                            lineWidth += lineAtoms[i].width
                        }
                    } else {
                        if wordBoundary == nil && !atom.tab { emergencyLineBreak = true }
                        emit(justify: true)
                    }
                    continue
                }
                lineAtoms.append(atom); lineWidth += atom.width; index += 1
            }
            if !lineAtoms.isEmpty || atoms.isEmpty || atoms.last?.hard == true {
                if lineAtoms.isEmpty, atoms.last?.hard == true,
                   let end = paragraph.firstChild(named: "a:endParaRPr") {
                    // A trailing break leaves the paragraph's final empty line.
                    // Its insertion properties override paragraph defaults even
                    // when earlier lines contain text. Resolve this lazily.
                    var style = Self.resolve(text: "", properties: [end] + defaults,
                        theme: theme, defaultSize: defaultPointSize, scale: scale)
                    let metrics = face(style)
                    if nativePaint, supportsNativePaint(style, metrics: metrics) {
                        style.nativeSizing = scale == 1 ? .authored : .scaled
                    } else if nativePaint, metrics != nil {
                        warnings.append(.unsupportedLayoutFeature("Native glyph paint requires resolved scalar Latin faces without synthetic styles or baseline shifts"))
                    }
                    emit(emptyMetrics: lineMetrics(metrics, size: style.measurementPointSize),
                        emptySpacing: spacingMetric(metrics, size: style.fontSize, style: style))
                } else { emit(justify: justifyLastLine) }
            }
            if plain != nil {
                let text = atoms.map { $0.hard ? "\n" : $0.text }.joined()
                let styles = Set(atoms.lazy.filter { !$0.hard }.map(\.styleIndex)).map { index in
                    var style = runStyles[index]
                    style.text = ""
                    return style
                }
                // Shaping can drop characters, such as a zero-width space between two words.
                if text == pieces.map(\.style.text).joined(),
                   !hasTabs, bullet == nil, !hasPictureBullet, !justifiedAlignment, fixedSpacing == nil,
                   !"\n\(text)\n".contains("\n\n"), let style = styles.first, styles.allSatisfy({ $0 == style }),
                   style.baselineShift == 0, !style.smallCaps {
                    plain?.append(PlainParagraph(text: text, style: style, width: min(firstLimit, limit()),
                        height: output[firstOutput...].reduce(0) { $0 + $1.height },
                        lineSpacing: percentageSpacing.map { $0 / 100000 } ?? defaultSpacing))
                } else { plain = nil }
            }
            if paragraphIndex < paragraphs.count - 1 || useEdgeParagraphSpacing {
                cursor += spacing(child("a:spcAft"), relativeTo: emptyHeight)
            }
        }
        if didTruncate, !output.isEmpty {
            if !output[output.count - 1].spans.isEmpty {
                let lastSpan = output[output.count - 1].spans.count - 1
                output[output.count - 1].spans[lastSpan].run.text += "…"
                // The synthesized truncation marker is outside the native scalar oracle.
                output[output.count - 1].spans[lastSpan].run.nativeSizing = nil
                output[output.count - 1].spans[lastSpan].scalarPositions = nil
            }
        }
        cursor = max(cursor - trailingLineGap, measuredBottom)
        let offset: Double
        switch verticalAnchor ?? body[attribute: "anchor"] {
        case "ctr": offset = margins.1 + (availableHeight - cursor) / 2
        case "b": offset = margins.1 + availableHeight - cursor
        default: offset = margins.1
        }
        for i in output.indices { output[i].baseline += offset }
        lines = output; contentHeight = cursor; truncated = didTruncate
        plainParagraphs = didTruncate ? nil : plain
        usedEmergencyLineBreak = emergencyLineBreak
        overflowsWidth = overflowWidth
        fits = !didTruncate && !overflowWidth && cursor <= availableHeight + 0.01
        var unique: [ShapingDiagnostic] = [], seen: Set<ShapingDiagnostic> = []
        for warning in warnings where seen.insert(warning).inserted { unique.append(warning) }
        diagnostics = unique
    }

    /// Shared placeholder inheritance chain, in closest-first order.
    package static func inheritedStyles(for shape: XML.Element, owner: Part, package: OPCPackage) -> [XML.Element] {
        guard let layout = try? owner.related(by: RelType.slideLayout, in: package) else { return [] }
        return inheritedStyles(for: shape, layout: layout, package: package)
    }

    /// Resolve a prospective slide placeholder without adding a temporary slide
    /// or changing package relationships. The same chain is used after saving.
    package static func inheritedStyles(for shape: XML.Element, layout: Part, package: OPCPackage) -> [XML.Element] {
        let ph = Placeholders.phElement(of: shape)
        let index = ph?[attribute: "idx"].flatMap(Int.init) ?? 0
        var kind = ph?[attribute: "type"] ?? "obj", result: [XML.Element] = []
        if ph != nil, let tree = Slide.existingSpTree(of: layout) {
            for element in tree.childElements {
                guard let candidate = Placeholders.phElement(of: element),
                      (candidate[attribute: "idx"].flatMap(Int.init) ?? 0) == index else { continue }
                kind = candidate[attribute: "type"] ?? kind
                if let text = element.firstChild(named: "p:txBody") {
                    if let body = text.firstChild(named: "a:bodyPr") { result.append(body) }
                    if let styles = text.firstChild(named: "a:lstStyle") { result.append(styles) }
                }
                break
            }
        }
        if let master = try? layout.related(by: RelType.slideMaster, in: package) {
            if ph != nil, let tree = Slide.existingSpTree(of: master) {
                let reduced = Slide.masterTypeReduction[kind] ?? kind
                if let placeholder = tree.childElements.first(where: {
                    guard let candidate = Placeholders.phElement(of: $0) else { return false }
                    let type = candidate[attribute: "type"] ?? "obj"
                    return (Slide.masterTypeReduction[type] ?? type) == reduced
                }), let text = placeholder.firstChild(named: "p:txBody") {
                    if let body = text.firstChild(named: "a:bodyPr") { result.append(body) }
                    if let styles = text.firstChild(named: "a:lstStyle") { result.append(styles) }
                }
            }
            let styles = try? master.dom().firstChild(named: "p:txStyles")
            let bucket: String
            switch ph == nil ? "other" : Slide.masterTypeReduction[kind] ?? "body" {
            case "title": bucket = "p:titleStyle"
            case "body": bucket = "p:bodyStyle"
            default: bucket = "p:otherStyle"
            }
            if let style = styles?.firstChild(named: bucket) {
                // Native ordinary shapes do not acquire marker/font/size choices
                // from master otherStyle. Placeholder body inheritance remains
                // distinct, including local follow-text overrides.
                result.append(ph == nil ? Self.withoutInheritedMasterMarkers(style) : style)
            } else if bucket == "p:titleStyle" {
                result.append(Self.implicitTitleStyle())
            }
        }
        return result
    }

    /// Native PowerPoint's title fallback for masters without p:titleStyle.
    /// Older Rostrum decks omitted p:txStyles entirely. Resolve the observed
    /// 44 pt title without modifying their imported master or layout parts.
    static func implicitTitleStyle() -> XML.Element {
        XML.Element("p:titleStyle", children: (1...9).map { level in
            .element(XML.Element("a:lvl\(level)pPr", children: [
                .element(XML.Element("a:defRPr", attributes: [("sz", "4400")], children: [
                    .element(XML.Element("a:latin", attributes: [("typeface", "+mj-lt")]))]))]))
        })
    }

    /// Layout consumers only read these nodes. Project the affected paragraph
    /// containers and share every untouched descendant; unknown extension trees
    /// must neither be cloned per shape nor modified in the package DOM.
    private static func withoutInheritedMasterMarkers(_ style: XML.Element) -> XML.Element {
        var projected: XML.Element?
        for (index, node) in style.children.enumerated() {
            guard case .element(let level) = node else { continue }
            switch level.name {
            case "a:defPPr", "a:lvl1pPr", "a:lvl2pPr", "a:lvl3pPr", "a:lvl4pPr", "a:lvl5pPr",
                 "a:lvl6pPr", "a:lvl7pPr", "a:lvl8pPr", "a:lvl9pPr": break
            default: continue
            }
            // At the last inheritance tier, buNone alone is equivalent to no
            // marker. Local/list activation already wins before this tier.
            guard level.children.contains(where: { child in
                guard case .element(let element) = child else { return false }
                return element.name != "a:buNone" && inheritedMarkerChoices.contains(element.name)
            }) else { continue }
            let children = level.children.filter { child in
                guard case .element(let element) = child else { return true }
                return !inheritedMarkerChoices.contains(element.name)
            }
            if projected == nil {
                projected = XML.Element(style.name, attributes: style.attributes, children: style.children)
            }
            projected?.children[index] = .element(XML.Element(level.name, attributes: level.attributes, children: children))
        }
        return projected ?? style
    }

    private static let inheritedMarkerChoices: Set<String> = ["a:buNone", "a:buChar", "a:buAutoNum", "a:buBlip",
        "a:buClr", "a:buClrTx", "a:buFont", "a:buFontTx", "a:buSzPct", "a:buSzPts", "a:buSzTx"]

    private static func validNativeMarkerSize(_ size: XML.Element?) -> Bool {
        guard let size else { return true }
        if size.name == "a:buSzTx" { return true }
        guard let value = size[attribute: "val"].flatMap(Int.init) else { return false }
        switch size.name {
        case "a:buSzPct": return (25000...400000).contains(value)
        case "a:buSzPts": return (100...400000).contains(value)
        default: return false
        }
    }

    private static func supportsNativeAdvanceGrid(_ shaped: ShapedGlyphRun, text: String) -> Bool {
        text.utf8.allSatisfy { (32...126).contains($0) }
            && shaped.glyphs.count == text.utf8.count
            && shaped.glyphs.allSatisfy { $0.bidiLevel == 0 && $0.scalarRange.count == 1 && $0.glyphID != 0 }
    }

    private static func nativeAdvance(_ glyph: ShapedGlyph, font: FontMetrics, pointSize: Double) -> Double {
        // Native threshold probes establish rounding after autofit scaling.
        // Preserve pair positioning separately from the rounded hmtx base.
        let base = Double(font.advance(ofGlyph: glyph.glyphID)) * pointSize / Double(font.unitsPerEm)
        return (base * 8).rounded() / 8 + (glyph.advance - base)
    }

    static func number(_ element: XML.Element?, _ attribute: String, _ fallback: Double) -> Double {
        element?[attribute: attribute].flatMap(Double.init).flatMap { $0.isFinite ? $0 : nil } ?? fallback
    }
    static func bounded(_ value: Double, _ range: ClosedRange<Double>) -> Double {
        value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : range.lowerBound
    }
    static func resolve(text: String, properties: [XML.Element], theme: Theme?,
                                defaultSize: Double, scale: Double) -> ResolvedTextRun {
        func attr(_ name: String) -> String? { properties.lazy.compactMap { $0[attribute: name] }.first }
        let named = properties.lazy.compactMap { $0.firstChild(named: "a:latin")?[attribute: "typeface"] }.first
        let family: String?
        switch named {
        case "+mj-lt": family = theme?.majorFont
        case "+mn-lt": family = theme?.minorFont
        case .some(let name): family = name
        default: family = theme?.minorFont ?? theme?.majorFont
        }
        var color = "#1A1A1A"
        for element in properties {
            guard let fill = element.firstChild(named: "a:solidFill") else { continue }
            if let resolved = DrawingColor.resolve(in: fill, theme: theme) {
                color = resolved.alpha < 1 ? "rgba(\(resolved.color.red),\(resolved.color.green),\(resolved.color.blue),\(resolved.alpha))" : "#" + resolved.color.hex
                break
            }
        }
        return ResolvedTextRun(text: attr("cap") == "all" ? text.uppercased() : text, fontFamily: family,
            fontSize: bounded(attr("sz").flatMap(Double.init) ?? defaultSize * 100, 100...400000) / 100 * scale,
            bold: ["1", "true"].contains(attr("b") ?? "0"), italic: ["1", "true"].contains(attr("i") ?? "0"), color: color,
            tracking: bounded(attr("spc").flatMap(Double.init) ?? 0, -400000...400000) / 100 * scale,
            decoration: (["sng", "dbl"].contains(attr("u") ?? "") ? ["underline"] : []) .joined(separator: " ")
                + (["sngStrike", "dblStrike"].contains(attr("strike") ?? "") ? " line-through" : ""),
            baselineShift: bounded(attr("baseline").flatMap(Double.init) ?? 0, -100000...100000) / 1000,
            smallCaps: attr("cap") == "small",
            kerningThreshold: bounded(attr("kern").flatMap(Double.init) ?? 0, 0...400000) / 100,
            explicitlyDisablesKerning: attr("kern").flatMap(Double.init) == 0)
    }
    private static func numberLabel(_ number: Int, type: String) -> String {
        var value = String(number)
        if type.hasPrefix("alpha") {
            var n = number, letters = ""
            while n > 0 { n -= 1; letters = String(Unicode.Scalar(65 + n % 26)!) + letters; n /= 26 }
            value = type.hasPrefix("alphaLc") ? letters.lowercased() : letters
        }
        if type.hasPrefix("roman") {
            var n = number, roman = ""
            for (amount, label) in [(1000, "M"), (900, "CM"), (500, "D"), (400, "CD"), (100, "C"), (90, "XC"), (50, "L"), (40, "XL"), (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")] {
                while n >= amount { roman += label; n -= amount }
            }
            value = type.hasPrefix("romanLc") ? roman.lowercased() : roman
        }
        if type.hasSuffix("ParenBoth") { return "(\(value))" }
        if type.hasSuffix("ParenR") { return value + ")" }
        if type.hasSuffix("Plain") { return value }
        return value + "."
    }
}
