import Foundation
import Rostrum

/// Outcome of one authored fitting pass over a slide.
public struct AuthoredFitReport: Sendable, Equatable {
    /// A text shape the pass deliberately left untouched.
    public struct Skipped: Sendable, Equatable {
        /// The shape's `p:cNvPr` id, or nil when the shape has none.
        public var shapeID: Int?
        public var reason: String

        public init(shapeID: Int?, reason: String) {
            self.shapeID = shapeID
            self.reason = reason
        }
    }

    /// Shapes whose text was verified to fit, either at its authored size or
    /// with a saved normal-autofit scale, in slide order. Nil marks a shape
    /// without a `p:cNvPr` id.
    public var fitted: [Int?]
    /// Shapes whose geometry authored fitting cannot verify (vertical or
    /// multi-column text). Their XML is unchanged; other shapes still fit.
    public var skipped: [Skipped]

    public init(fitted: [Int?] = [], skipped: [Skipped] = []) {
        self.fitted = fitted
        self.skipped = skipped
    }
}

/// Final composition pass for slides authored from a design system. Imported
/// templates use TemplateLayoutEngine instead: this pass may adjust typography
/// within the author's own regions, but never rewrites a supplied template.
public final class AuthoredLayoutEngine {
    private let presentation: Presentation
    private let measure: TextHeightMeasurer?

    private struct FitKey: Hashable {
        let text: Data
        let inherited: [Data]
        let width: EMU
        let height: EMU
        let title: Bool
    }
    private enum FitChange {
        case unchanged
        case autofit(XML.Element)
    }

    /// Portable fitting uses the same rich-text geometry as SVG rendering.
    /// An optional host measurement adds a conservative height check for each
    /// positioned span; it cannot approve text rejected by the shared layout.
    public init(presentation: Presentation, measure: TextHeightMeasurer? = nil) {
        self.presentation = presentation
        self.measure = measure
    }

    /// Fit the slide, then publish its layout. The returned report lists any
    /// vertical or multi-column shapes that were published without being
    /// verified; callers decide how to surface them.
    @discardableResult
    public func finish(_ slide: Slide, layoutName: String) throws -> AuthoredFitReport {
        try finish(slide, layoutName: layoutName, title: nil)
    }

    /// Fit the slide and publish its layout. `title` is the text that names a
    /// slide without a title; see `Presentation.publishLayout(of:named:title:)`.
    @discardableResult
    public func finish(_ slide: Slide, layoutName: String, title: Shape?) throws -> AuthoredFitReport {
        let report = try fitText(in: slide)
        try presentation.publishLayout(of: slide, named: layoutName, title: title)
        return report
    }

    /// Fit complete rich-text bodies, preserving run properties and fields.
    /// A selected scale is saved as normal autofit. Explicit percentage line
    /// spacing and point paragraph gaps may be compacted; exact line spacing
    /// and inherited styles are preserved. An unfit body is left unchanged.
    /// Vertical and multi-column bodies are reported as skipped and left
    /// byte-identical; the remaining shapes on the slide are still fitted.
    @discardableResult
    public func fitText(in slide: Slide, only ids: [Int]? = nil) throws -> AuthoredFitReport {
        var report = AuthoredFitReport()
        let theme = slide.master?.theme ?? presentation.theme
        let selected = ids.map(Set.init)
        // Reuse only within this operation: font registration, theme changes
        // and later text edits cannot leave stale fit decisions in an engine.
        // Bound both entry count and serialized key bytes. Large bodies bypass
        // the cache. Custom host callbacks retain their per-shape invocation.
        var fits: [FitKey: FitChange] = [:]
        var keyBytes = 0
        struct BucketKey: Hashable { let width: EMU; let height: EMU; let title: Bool }
        var firstByBucket: [BucketKey: (text: XML.Element, inherited: [XML.Element], isPureOrdinary: Bool, change: FitChange)] = [:]
        var promotedBuckets: Set<BucketKey> = []
        var ordinaryStyles: [XML.Element]?
        var ordinaryStylesData: [Data]?
        let fragments = RichTextLayout.FragmentMeasurements()
        var slideNumber: Int?
        var resolvedSlideNumber = false
        var pending: [(text: XML.Element, fit: XML.Element)] = []

        func serializedInherited(_ styles: [XML.Element], isPureOrdinary: Bool) -> [Data] {
            if isPureOrdinary {
                if let cached = ordinaryStylesData { return cached }
                let built = styles.map(XML.document)
                ordinaryStylesData = built
                return built
            }
            return styles.map(XML.document)
        }

        func makeFitKey(text: XML.Element, inherited: [XML.Element], isPureOrdinary: Bool, bucket: BucketKey) -> FitKey {
            FitKey(text: XML.document(text),
                   inherited: serializedInherited(inherited, isPureOrdinary: isPureOrdinary),
                   width: bucket.width, height: bucket.height, title: bucket.title)
        }

        func storeFit(key: FitKey, change: FitChange) {
            guard fits.count < 64 else { return }
            let bytes = key.text.count + key.inherited.reduce(0) { $0 + $1.count }
            guard bytes <= 65536, bytes <= 262144 - keyBytes else { return }
            fits[key] = change
            keyBytes += bytes
        }

        for shape in slide.shapes.all {
            try Task.checkCancellation()
            if let selected, !(shape.shapeID.map(selected.contains) ?? false) { continue }
            let node = shape.element
            guard let text = node.firstChild(named: "p:txBody"),
                  text.children(named: "a:p").contains(where: { paragraph in
                      paragraph.childElements.contains { $0.name == "a:r" ? $0.firstChild(named: "a:t")?.textContent.isEmpty == false : ["a:fld", "a:br"].contains($0.name) }
                  }), let frame = slide.effectiveFrame(of: shape) else { continue }
            func cannotFit(_ reason: String) -> LayoutError {
                .cannotFit("‘\(shape.textFrame?.text.prefix(70) ?? "")’ \(reason)")
            }
            guard frame.width > .zero, frame.height > .zero,
                  frame.x >= .zero, frame.y >= .zero, frame.maxX <= presentation.bounds.maxX,
                  frame.maxY <= presentation.bounds.maxY else {
                throw cannotFit("is outside the slide or has an empty frame.")
            }
            if !resolvedSlideNumber, text.children(named: "a:p").contains(where: { paragraph in
                paragraph.children(named: "a:fld").contains { $0[attribute: "type"] == "slidenum" }
            }) {
                // Preserve declared positions, including malformed preceding
                // entries, without opening every slide or rescanning by index.
                let part = try presentation.package.mainDocumentPart()
                let ids = Set(part.rels.items.filter {
                    $0.type == RelType.slide && PackURI.resolve(target: $0.target, relativeTo: part.uri.baseURI) == slide.part.uri
                }.map(\.rId))
                slideNumber = try part.dom().firstChild(named: "p:sldIdLst")?.childElements.firstIndex {
                    $0[attribute: "r:id"].map(ids.contains) ?? false
                }.map { $0 + 1 }
                resolvedSlideNumber = true
            }
            var inherited: [XML.Element]
            if shape.placeholder == nil, let ordinaryStyles { inherited = ordinaryStyles }
            else {
                inherited = RichTextLayout.inheritedStyles(for: node, owner: slide.part, package: presentation.package)
                if shape.placeholder == nil { ordinaryStyles = inherited }
            }
            // Match the renderer's shape-level theme font reference precedence.
            var insertedFontRef = false
            if let index = node.firstChild(named: "p:style")?.firstChild(named: "a:fontRef")?[attribute: "idx"],
               ["major", "minor"].contains(index) {
                let style = XML.Element("a:lstStyle")
                for level in 1...9 {
                    style.appendElement(XML.Element("a:lvl\(level)pPr", children: [.element(
                        XML.Element("a:defRPr", children: [.element(XML.Element("a:latin", attributes: [
                            ("typeface", index == "major" ? "+mj-lt" : "+mn-lt")]))]))]))
                }
                inherited.insert(style, at: 0)
                insertedFontRef = true
            }
            let isPureOrdinary = shape.placeholder == nil && !insertedFontRef
            let isTitle = ["title", "ctrTitle"].contains(shape.placeholder?.type ?? "")
            let bucket = BucketKey(width: frame.width, height: frame.height, title: isTitle)
            var key: FitKey?
            if measure == nil {
                if let first = firstByBucket.removeValue(forKey: bucket) {
                    promotedBuckets.insert(bucket)
                    let firstKey = makeFitKey(text: first.text, inherited: first.inherited,
                                              isPureOrdinary: first.isPureOrdinary, bucket: bucket)
                    storeFit(key: firstKey, change: first.change)
                }
                if promotedBuckets.contains(bucket) {
                    let currentKey = makeFitKey(text: text, inherited: inherited,
                                                isPureOrdinary: isPureOrdinary, bucket: bucket)
                    key = currentKey
                    if let cached = fits[currentKey] {
                        if case .autofit(let fit) = cached { pending.append((text, fit)) }
                        report.fitted.append(shape.shapeID)
                        continue
                    }
                }
            }
            func remember(_ change: FitChange) {
                guard measure == nil else { return }
                if let key {
                    storeFit(key: key, change: change)
                } else {
                    firstByBucket[bucket] = (text, inherited, isPureOrdinary, change)
                }
            }
            let bodies = [text.firstChild(named: "a:bodyPr")].compactMap { $0 }
                + inherited.filter { $0.name == "a:bodyPr" }
            func bodyAttribute(_ name: String) -> String? {
                bodies.lazy.compactMap { $0[attribute: name] }.first
            }
            func inset(_ name: String, default fallback: Double) -> Double {
                bodies.first { $0[attribute: name] != nil }?.coordinate(name)
                    .map { Double($0) / Double(EMU.perPoint) } ?? fallback
            }
            let availableWidth = max(0, frame.width.points - inset("lIns", default: 7.2) - inset("rIns", default: 7.2))
            guard (bodyAttribute("vert") ?? "horz") == "horz",
                  (bodyAttribute("numCol") ?? "1") == "1" else {
                // Leave unverifiable geometry untouched rather than failing
                // every other shape on the slide (e.g. a decorative sidebar).
                report.skipped.append(.init(shapeID: shape.shapeID,
                    reason: "uses vertical or multi-column text that authored fitting does not support."))
                continue
            }
            var preparation: RichTextLayout.Preparation? = RichTextLayout.Preparation(fragments: fragments)
            func layout(_ body: XML.Element, maxLines: Int = 4096) -> RichTextLayout {
                RichTextLayout(textBody: body, width: frame.width.points, height: frame.height.points,
                    fonts: presentation.fonts, theme: theme, inheritedStyles: inherited,
                    slideNumber: slideNumber, maxLines: maxLines, preparation: preparation)
            }
            func accepted(_ value: RichTextLayout) -> Bool {
                // SVG currently emits at most 64 lines. Never approve content
                // that would be truncated in that consumer.
                guard value.fits, value.lines.count <= 64 else { return false }
                guard let measure else { return true }
                var extraHeight = 0.0
                for line in value.lines {
                    var hostHeight = line.height
                    for span in line.spans where !span.run.text.isEmpty {
                        let run = span.run
                        // A tight glyph advance from one shaping policy can
                        // wrap in another. Give the host the actual text-box
                        // width; shared layout already checks line geometry.
                        let height = measure(TextMeasureRequest(text: run.text,
                            font: run.fontFamily ?? theme.minorFont ?? "Arial", size: run.fontSize,
                            bold: run.bold, italic: run.italic, tracking: run.tracking, width: availableWidth))
                        guard height.isFinite, height >= 0 else { return false }
                        hostHeight = max(hostHeight, height)
                    }
                    extraHeight += hostHeight - line.height
                }
                let top = inset("tIns", default: 3.6)
                let bottom = inset("bIns", default: 3.6)
                let available = frame.height.points - top - bottom + 0.01
                return value.contentHeight + extraHeight <= available
                    || value.hostHeight(defaultFont: theme.minorFont ?? "Arial", measure: measure).map { $0 <= available } ?? false
            }
            let original = layout(text, maxLines: 4096)
            if accepted(original) { remember(.unchanged); report.fitted.append(shape.shapeID); continue }
            guard !original.truncated else { throw cannotFit("exceeds the bounded text-layout limit.") }
            let analysis = analyzeTextRuns(in: original, text: text, inherited: inherited)
            let minimum = analysis.minimumFontSize
            // Preserve intentionally small captions; body never falls below 17pt.
            let floor = minimum < 17 ? minimum : (isTitle ? 24.0 : 17.0)
            let minimumRatio = min(1, floor / minimum)
            let autofit = bodies.lazy.compactMap { source in
                source.childElements.first { ["a:normAutofit", "a:noAutofit", "a:spAutoFit"].contains($0.name) }
            }.first
            let storedScale = autofit?.name == "a:normAutofit" ? autofit?[attribute: "fontScale"] : nil
            let currentScale = min(100000, max(100, Int(storedScale ?? "100000") ?? 100000))
            let minimumScale = min(currentScale, Int(ceil(Double(currentScale) * minimumRatio)))
            let candidate = text.deepCopy()
            let didCompact = compact(candidate)
            let body = candidate.getOrAddChild("a:bodyPr", beforeAnyOf: ["a:lstStyle", "a:p"])
            for name in ["a:noAutofit", "a:normAutofit", "a:spAutoFit"] { body.removeChildren(named: name) }
            let fit = body.getOrAddChild("a:normAutofit", beforeAnyOf: ["a:scene3d", "a:sp3d", "a:flatTx", "a:extLst"])
            // Retain line reduction and unmodeled content of normal autofit.
            if let autofit, autofit.name == "a:normAutofit" {
                fit.attributes = autofit.attributes
                fit.children = autofit.deepCopy().children
            }
            preparation = RichTextLayout.Preparation(fragments: fragments)
            var scales: [Int] = []
            var step = currentScale
            while true {
                scales.append(step)
                if step <= minimumScale { break }
                step = max(minimumScale, step - 2500)
            }
            let storedScaleMatchesCurrent = storedScale == nil || Int(storedScale!) == currentScale
            var startIndex = (!didCompact && autofit?.name == "a:normAutofit" && storedScaleMatchesCurrent) ? 1 : 0
            func tryScale(_ scaleValue: Int) throws -> Bool {
                try Task.checkCancellation()
                fit[attribute: "fontScale"] = String(scaleValue)
                return accepted(layout(candidate, maxLines: 65))
            }
            var acceptedScale: Int?
            if startIndex < scales.count {
                let hasNonMonotonicRun = analysis.hasMixedParagraphStyle || original.lines.contains { line in
                    line.spans.contains { span in
                        span.run.kerningThreshold > 0
                            || span.run.usesKerning
                            || span.run.tracking < 0
                            || span.run.fontSize * Double(minimumScale) < 0.5 * Double(currentScale)
                    }
                }
                let hasTabOrSmallScaleEmptyLine = text.children(named: "a:p").contains { paragraph in
                    var hasVisibleText = false
                    for child in paragraph.childElements {
                        if child.name == "a:r" || child.name == "a:fld" {
                            let content = child.firstChild(named: "a:t")?.textContent ?? ""
                            if content.utf8.contains(9) { return true }
                            if minimumScale < 50_000 && content.utf8.contains(where: { $0 == 10 || $0 == 13 }) { return true }
                            if content.utf8.contains(where: { $0 != 10 && $0 != 13 }) { hasVisibleText = true }
                        } else if minimumScale < 50_000 && child.name == "a:br" {
                            return true
                        }
                    }
                    return minimumScale < 50_000 && !hasVisibleText
                }
                // Explicitly test 100000 first when present because scale == 1.0 uses
                // authored sizing while scale < 1.0 uses monotonic rounded scaled sizing.
                if startIndex == 0 && scales[0] == 100_000 {
                    if try tryScale(100_000) {
                        acceptedScale = 100_000
                    } else {
                        startIndex = 1
                    }
                }
                if acceptedScale == nil, startIndex < scales.count {
                    if measure == nil && minimumScale >= 1000 && !hasNonMonotonicRun && !hasTabOrSmallScaleEmptyLine {
                        // Without host callbacks, mixed per-paragraph styles, kerning, negative tracking,
                        // tabs, or sub-50% empty-line/break quantization, scaled layout is monotonic over
                        // scales[startIndex...] (< 100000).
                        if try tryScale(scales[scales.count - 1]) {
                            var lo = startIndex
                            var hi = scales.count - 1
                            while lo < hi {
                                let mid = lo + (hi - lo) / 2
                                if try tryScale(scales[mid]) {
                                    hi = mid
                                } else {
                                    lo = mid + 1
                                }
                            }
                            acceptedScale = scales[hi]
                            fit[attribute: "fontScale"] = String(scales[hi])
                        }
                    } else {
                        // Host measurements or non-uniform paragraphs need not be monotonic.
                        // Rejecting the smallest size cannot rule out a valid intermediate size.
                        for index in startIndex..<scales.count {
                            if try tryScale(scales[index]) {
                                acceptedScale = scales[index]
                                break
                            }
                        }
                    }
                }
            }
            guard acceptedScale != nil else {
                throw cannotFit("does not fit at a readable size. Use a roomier layout or split this slide.")
            }
            // Buffer the measured edit; apply atomically only once every shape
            // on the slide succeeds. Retain paragraph/run identities so
            // previously obtained facades still edit the document after fitting.
            pending.append((text, fit))
            remember(.autofit(fit))
            report.fitted.append(shape.shapeID)
        }
        try Task.checkCancellation()
        for (text, fit) in pending {
            apply(fit, to: text)
        }
        if !pending.isEmpty {
            slide.part.markDirty()
        }
        return report
    }

    private struct RunStyleSignature: Equatable {
        let fontSize: Double
        let fontFamily: String?
        let bold: Bool
        let italic: Bool
        let tracking: Double
        let smallCaps: Bool
        let baselineShift: Double
    }

    /// Exclude synthetic text bullet marker spans (`a:buChar`/`a:buAutoNum`) from
    /// the authored text readability floor (falling back to all spans if needed)
    /// and detect whether any paragraph mixes run sizes or faces.
    private func analyzeTextRuns(in layout: RichTextLayout, text: XML.Element, inherited: [XML.Element]) -> (minimumFontSize: Double, hasMixedParagraphStyle: Bool) {
        let styleContainers = [text.firstChild(named: "a:lstStyle")].compactMap { $0 }
            + inherited.filter { $0.name != "a:bodyPr" && $0.name != "a:defRPr" }
        let paragraphs = text.children(named: "a:p")
        var hasTextBullet = [Bool](repeating: false, count: paragraphs.count)
        for (index, paragraph) in paragraphs.enumerated() {
            let pPr = paragraph.firstChild(named: "a:pPr")
            let rawLevel = pPr?[attribute: "lvl"].flatMap(Double.init) ?? 0
            let level = Int(min(8, max(0, rawLevel.isFinite ? rawLevel : 0)))
            let levelName = "a:lvl\(level + 1)pPr"
            var bulletProps: XML.Element?
            func check(_ element: XML.Element?) -> Bool {
                guard let element else { return false }
                if element.firstChild(named: "a:buNone") != nil
                    || element.firstChild(named: "a:buChar") != nil
                    || element.firstChild(named: "a:buAutoNum") != nil
                    || element.firstChild(named: "a:buBlip") != nil {
                    bulletProps = element
                    return true
                }
                return false
            }
            if !check(pPr) {
                for container in styleContainers {
                    if check(container.firstChild(named: levelName)) { break }
                    if check(container.firstChild(named: "a:defPPr")) { break }
                }
            }
            if let bulletProps,
               bulletProps.firstChild(named: "a:buNone") == nil,
               bulletProps.firstChild(named: "a:buChar")?[attribute: "char"] != nil
                || bulletProps.firstChild(named: "a:buAutoNum") != nil {
                hasTextBullet[index] = true
            }
        }
        var seenParagraphs: Set<Int> = []
        var styleByParagraph: [Int: RunStyleSignature] = [:]
        var hasMixedParagraphStyle = false
        var nonBulletMin: Double?
        var anyMin: Double?
        for line in layout.lines {
            let isFirstLine = seenParagraphs.insert(line.paragraphIndex).inserted
            let skipFirst = isFirstLine
                && hasTextBullet.indices.contains(line.paragraphIndex)
                && hasTextBullet[line.paragraphIndex]
            for (spanIndex, span) in line.spans.enumerated() {
                let run = span.run
                let sz = run.fontSize
                anyMin = anyMin.map { min($0, sz) } ?? sz
                if skipFirst && spanIndex == 0 { continue }
                nonBulletMin = nonBulletMin.map { min($0, sz) } ?? sz
                if !hasMixedParagraphStyle {
                    let sig = RunStyleSignature(fontSize: run.fontSize, fontFamily: run.fontFamily,
                                                bold: run.bold, italic: run.italic, tracking: run.tracking,
                                                smallCaps: run.smallCaps, baselineShift: run.baselineShift)
                    if let existing = styleByParagraph[line.paragraphIndex] {
                        if existing != sig { hasMixedParagraphStyle = true }
                    } else {
                        styleByParagraph[line.paragraphIndex] = sig
                    }
                }
            }
        }
        return (nonBulletMin ?? anyMin ?? 18, hasMixedParagraphStyle)
    }

    private func apply(_ fit: XML.Element, to text: XML.Element) {
        _ = compact(text)
        let body = text.getOrAddChild("a:bodyPr", beforeAnyOf: ["a:lstStyle", "a:p"])
        for name in ["a:noAutofit", "a:normAutofit", "a:spAutoFit"] { body.removeChildren(named: name) }
        let saved = body.getOrAddChild("a:normAutofit", beforeAnyOf: ["a:scene3d", "a:sp3d", "a:flatTx", "a:extLst"])
        saved.attributes = fit.attributes
        saved.children = fit.deepCopy().children
    }

    @discardableResult
    private func compact(_ text: XML.Element) -> Bool {
        var didCompact = false
        for paragraph in text.children(named: "a:p") {
            guard let properties = paragraph.firstChild(named: "a:pPr") else { continue }
            if let percentage = properties.firstChild(named: "a:lnSpc")?.firstChild(named: "a:spcPct"),
               let value = Int(percentage[attribute: "val"] ?? ""), value > 110000 {
                percentage[attribute: "val"] = "110000"
                didCompact = true
            }
            for name in ["a:spcBef", "a:spcAft"] {
                if let points = properties.firstChild(named: name)?.firstChild(named: "a:spcPts"),
                   let value = Int(points[attribute: "val"] ?? ""), value > 400 {
                    points[attribute: "val"] = "400"
                    didCompact = true
                }
            }
        }
        return didCompact
    }
}
