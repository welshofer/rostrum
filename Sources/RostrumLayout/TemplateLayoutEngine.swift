import Foundation
import Rostrum

/// One paragraph. Embedded line endings are authored as native soft breaks;
/// CR and CRLF read back as LF. Use separate values for paragraph spacing.
public struct LayoutParagraph: Sendable, Equatable {
    public var text: String
    public var level: Int
    public var role: TypeRole?
    public init(_ text: String, level: Int = 0, role: TypeRole? = nil) { self.text = text; self.level = level; self.role = role }
}

/// A platform adapter may measure with a shaping engine (CoreText on Apple).
/// The portable engine never discovers fonts or consults the network itself.
public struct TextMeasureRequest: Sendable, Hashable {
    public let text: String
    public let font: String
    public let size: Double
    public let bold: Bool
    public let italic: Bool
    public let tracking: Double
    public let width: Double

    public init(
        text: String,
        font: String,
        size: Double,
        bold: Bool,
        italic: Bool = false,
        tracking: Double,
        width: Double
    ) {
        self.text = text
        self.font = font
        self.size = size
        self.bold = bold
        self.italic = italic
        self.tracking = tracking
        self.width = width
    }
}

public typealias TextHeightMeasurer = (TextMeasureRequest) -> Double

public enum LayoutError: Error, CustomStringConvertible {
    case cannotFit(String)
    public var description: String {
        switch self { case .cannotFit(let message): return message }
    }
}

public struct TemplateTextFit {
    public let frame: Rect
    public let fontScale: Double
    // Only present when planning writes a new scale; otherwise inheritance stays intact.
    var autofit: XML.Element? = nil
    var occupiedHeight: Double = 0
}

public struct CompositionScore: Sendable, Equatable {
    public let penalty: Double
    public let reasons: [String]
}

public struct TemplateSlidePlan {
    public let layout: SlideLayout
    public let title: TemplatePlaceholder
    public let textSlots: [TemplatePlaceholder]
    public let objectSlot: TemplatePlaceholder?
    public let pictureSlot: TemplatePlaceholder?
    public let objectFrame: Rect?
    public let captionFrame: Rect?
    /// Some custom covers use one body placeholder with title/subtitle levels.
    public let combinesTitleAndBody: Bool
    public let textFits: [Int: TemplateTextFit]
    public var score = CompositionScore(penalty: 0, reasons: [])
    public internal(set) var tableLayout: TableLayoutPlan? = nil
    var tableContent: TemplateTableContent? = nil
}

/// Chooses and fills actual template layouts. Geometry and typography belong
/// to the template. A failed fit tries another compatible layout, then fails
/// explicitly; it never paints a free-form slide over the master's artwork.
public final class TemplateLayoutEngine {
    public let presentation: Presentation
    /// Normalize generated object typography to a 540-point-high widescreen canvas.
    public var objectScale: Double { presentation.bounds.height.points / 540 }
    private let measure: TextHeightMeasurer?
    var hasHostMeasurer: Bool { measure != nil }
    private var measurements: [TextMeasureRequest: Double] = [:]
    private struct ContextKey: Hashable { let layout: PackURI; let slot: Int }
    private var textContexts: [ContextKey: TemplateTextContext] = [:]
    private var activeFragments: RichTextLayout.FragmentMeasurements?
    private func context(_ layout: SlideLayout, slot: Int, firstPlaceholder: XML.Element? = nil) -> TemplateTextContext? {
        let key = ContextKey(layout: layout.part.uri, slot: slot)
        if let value = textContexts[key] { return value }
        guard let value = TemplateTextContext(layout: layout, slot: slot, presentation: presentation, firstPlaceholder: firstPlaceholder) else { return nil }
        if textContexts.count < 64 { textContexts[key] = value }
        return value
    }
    public private(set) var measurementCacheHits = 0

    private func height(_ request: TextMeasureRequest) -> Double? {
        guard let measure else { return nil }
        if let cached = measurements[request] { measurementCacheHits += 1; return cached }
        let value = measure(request)
        guard value.isFinite, value >= 0 else { return value }
        // Bound memory on large decks; a cache miss never changes layout behavior.
        if measurements.count >= 8192 { measurements.removeAll(keepingCapacity: true) }
        measurements[request] = value
        return value
    }
    public init(presentation: Presentation, measure: TextHeightMeasurer? = nil) {
        self.presentation = presentation; self.measure = measure
    }

    private func scaledStyle(base: DeckStyle) -> DeckStyle {
        var style = base
        let scale = objectScale
        for role in TypeRole.allCases { style.type = style.type.overriding(role) { $0.sizePt *= scale } }
        return style
    }

    private func applySlotFont(to style: DeckStyle, layout: SlideLayout, slot: Int?) -> DeckStyle {
        guard let slot else { return style }
        let run = layout.textDefaults(for: slot).paragraph.firstChild(named: "a:defRPr")
        guard let raw = run?.firstChild(named: "a:latin")?[attribute: "typeface"], !raw.isEmpty else { return style }
        var style = style
        let font = raw.hasPrefix("+mj") ? style.headingFont : raw.hasPrefix("+mn") ? style.bodyFont : raw
        style.headingFont = font; style.bodyFont = font
        for role in TypeRole.allCases { style.type = style.type.overriding(role) { $0.font = font } }
        return style
    }

    /// Structured objects inherit the content placeholder's typeface as well
    /// as the master palette. Corporate templates often override theme fonts.
    public func objectStyle(layout: SlideLayout, slot: Int?) -> DeckStyle {
        let base = scaledStyle(base: layout.master?.theme.map { DeckStyle(theme: $0) } ?? presentation.style)
        return applySlotFont(to: base, layout: layout, slot: slot)
    }

    public func plan(title: String, columns: [[LayoutParagraph]], preferredTypes: [String],
                     object: String? = nil, picture: Bool = false,
                     masterURI: String? = nil, objectCaption: String = "",
                     minimumObjectHeight: Double = 144,
                     measureObjectHeight: ((Double, DeckStyle) -> Double)? = nil,
                     imageAspect: Double? = nil, variant: Int = 0, layoutURI: String? = nil,
                     table: TemplateTableContent? = nil,
                     validateObject: ((Rect, DeckStyle) throws -> Void)? = nil) throws -> TemplateSlidePlan {
        try Task.checkCancellation()
        let selectedLayouts = presentation.allLayouts.filter {
            (masterURI == nil || $0.master?.part.uri.value == masterURI)
                && (layoutURI == nil || $0.part.uri.value == layoutURI)
        }
        return try planLayouts(selectedLayouts, title: title, columns: columns, preferredTypes: preferredTypes,
            object: object, picture: picture, objectCaption: objectCaption,
            minimumObjectHeight: minimumObjectHeight, measureObjectHeight: measureObjectHeight,
            imageAspect: imageAspect, variant: variant, table: table, validateObject: validateObject)
    }

    func planLayouts(_ selectedLayouts: [SlideLayout], title: String, columns: [[LayoutParagraph]], preferredTypes: [String],
                     object: String? = nil, picture: Bool = false, objectCaption: String = "",
                     minimumObjectHeight: Double = 144,
                     measureObjectHeight: ((Double, DeckStyle) -> Double)? = nil,
                     imageAspect: Double? = nil, variant: Int = 0,
                     table: TemplateTableContent? = nil,
                     validateObject: ((Rect, DeckStyle) throws -> Void)? = nil) throws -> TemplateSlidePlan {
        try Task.checkCancellation()
        guard table == nil || object == "tbl" else { throw LayoutError.cannotFit("Table content requires a table object slot.") }
        guard minimumObjectHeight.isFinite, minimumObjectHeight >= 0 else {
            throw LayoutError.cannotFit("Minimum object height must be finite and non-negative.")
        }
        // Reject malformed content before selecting or mutating any slide.
        if let table { _ = try table.widths(for: presentation.bounds.width) }
        textContexts.removeAll(keepingCapacity: true)
        activeFragments = RichTextLayout.FragmentMeasurements()
        defer {
            textContexts.removeAll(keepingCapacity: true)
            activeFragments = nil
        }
        var failures: [String] = []
        var candidates: [(plan: TemplateSlidePlan, rank: Int)] = []
        struct TableKey: Hashable { let width: EMU; let font: Data; let theme: PackURI; let availableHeight: EMU? }
        var tablePlans: [TableKey: TableLayoutPlan] = [:]
        var remainingTableCells = 8192
        var masterBaseStyles: [PackURI: DeckStyle] = [:]
        var fallbackBaseStyle: DeckStyle?
        struct ObjectStyleKey: Hashable { let layout: PackURI; let slot: Int? }
        var objectStyleCache: [ObjectStyleKey: DeckStyle] = [:]
        func resolvedObjectStyle(layout: SlideLayout, slot: Int?) -> DeckStyle {
            let key = ObjectStyleKey(layout: layout.part.uri, slot: slot)
            if let cached = objectStyleCache[key] { return cached }
            let base: DeckStyle
            if let master = layout.master, let theme = master.theme {
                if let cached = masterBaseStyles[master.part.uri] {
                    base = cached
                } else {
                    let built = scaledStyle(base: DeckStyle(theme: theme))
                    masterBaseStyles[master.part.uri] = built
                    base = built
                }
            } else {
                if let cached = fallbackBaseStyle {
                    base = cached
                } else {
                    let built = scaledStyle(base: presentation.style)
                    fallbackBaseStyle = built
                    base = built
                }
            }
            let resolved = applySlotFont(to: base, layout: layout, slot: slot)
            objectStyleCache[key] = resolved
            return resolved
        }
        var artworkCache: [PackURI: [Rect]] = [:]
        func cachedArtworkFrames(for layout: SlideLayout) -> [Rect] {
            if let cached = artworkCache[layout.part.uri] { return cached }
            let frames = layout.artworkFrames
            artworkCache[layout.part.uri] = frames
            return frames
        }
        func usableSlots(placeholders: [TemplatePlaceholder], firstByIndex: [Int: XML.Element]) -> [TemplatePlaceholder] {
            var seen: Set<Int> = []
            return placeholders.filter { slot in
                guard seen.insert(slot.index).inserted else { return false }
                guard !slot.isFurniture else { return false }
                return firstByIndex[slot.index]?.name == "p:sp"
            }
        }
        func combinedCover(_ layout: SlideLayout, usable: [TemplatePlaceholder]) -> TemplatePlaceholder? {
            let text = usable.filter { ["title", "ctrTitle", "body", "obj", "subTitle"].contains($0.type) }
            guard text.count == 1, let slot = text.first, slot.type == "body" else { return nil }
            let title = layout.textDefaults(for: slot.index).paragraph.firstChild(named: "a:defRPr")?[attribute: "sz"].flatMap(Double.init) ?? 0
            let subtitle = layout.textDefaults(for: slot.index, level: 1).paragraph.firstChild(named: "a:defRPr")?[attribute: "sz"].flatMap(Double.init) ?? title
            return title >= 3600 && subtitle < title ? slot : nil
        }
        struct PreparedLayout {
            let offset: Int
            let layout: SlideLayout
            let placeholders: [TemplatePlaceholder]
            let firstByIndex: [Int: XML.Element]
            let usable: [TemplatePlaceholder]
            let cover: TemplatePlaceholder?
            let rank: Int
            let area: Double
        }
        let required = columns.count + (object == nil ? 0 : 1)
        var preparedLayouts: [PreparedLayout] = []
        preparedLayouts.reserveCapacity(selectedLayouts.count)
        for (offset, layout) in selectedLayouts.enumerated() {
            try Task.checkCancellation()
            let slots = layout.placeholders
            let firstByIndex = firstPlaceholderElements(in: layout)
            let usable = usableSlots(placeholders: slots, firstByIndex: firstByIndex)
            let cover = combinedCover(layout, usable: usable)
            let bodyCount = usable.filter { ["body", "obj"].contains($0.type) }.count
            let hasPicture = usable.contains { $0.type == "pic" }
            let inferred: String
            if cover != nil || (bodyCount == 0 && usable.contains(where: { $0.type == "subTitle" })) { inferred = "title" }
            else if bodyCount == 0 { inferred = "secHead" }
            else if bodyCount >= 2 { inferred = "twoObj" }
            else if hasPicture { inferred = "picTx" }
            else { inferred = "obj" }
            let typeRank = preferredTypes.firstIndex(of: layout.type ?? inferred)
                ?? preferredTypes.firstIndex(of: inferred) ?? preferredTypes.count
            // Match content cardinality before falling back to a layout that
            // leaves a column unused. Small heading slots do not count as bodies.
            let objects = usable.filter { $0.type == "obj" }
            let count = objects.isEmpty ? bodyCount : objects.count
            let layoutRank = typeRank * 10 + (picture == hasPicture ? 0 : 100)
                + max(0, count - required) * 40
            // Templates often ship narrow and full-width variants of the same
            // layout type. Use their available content area, not package order.
            let contentArea = usable.filter { ["obj", "body", "tbl", "chart"].contains($0.type) }
                .compactMap(\.frame).reduce(0) { $0 + $1.width.points * $1.height.points }
            preparedLayouts.append(PreparedLayout(offset: offset, layout: layout, placeholders: slots,
                firstByIndex: firstByIndex, usable: usable, cover: cover, rank: layoutRank, area: contentArea))
        }
        if preparedLayouts.count > 1 {
            preparedLayouts.sort { a, b in
                if a.rank != b.rank { return a.rank < b.rank }
                return a.area == b.area ? a.offset < b.offset : a.area > b.area
            }
        }
        for prepared in preparedLayouts {
            try Task.checkCancellation()
            let layout = prepared.layout
            let slots = prepared.usable
            let cover = preferredTypes.first == "title" ? prepared.cover : nil
            guard let titleSlot = slots.first(where: \.isTitle) ?? cover, let titleFrame = titleSlot.frame else { continue }
            if cover != nil {
                guard columns.count <= 1, object == nil, valid(titleFrame) else { continue }
                let coverPic = picture ? slots.first(where: { $0.type == "pic" && $0.index != titleSlot.index }) : nil
                guard coverPic == nil || valid(coverPic?.frame) else {
                    failures.append("\(layout.name): overlapping or invalid placeholder bounds"); continue
                }
                let paragraphs = coverParagraphs(title: title, columns: columns)
                guard let fit = textFit(paragraphs, in: titleFrame, layout: layout, slot: titleSlot.index,
                    firstPlaceholder: prepared.firstByIndex[titleSlot.index],
                    placeholders: prepared.placeholders,
                    artworkFrames: { cachedArtworkFrames(for: layout) }) else {
                    failures.append("\(layout.name): cover text exceeds its placeholder"); continue
                }
                candidates.append((TemplateSlidePlan(layout: layout, title: titleSlot, textSlots: [], objectSlot: nil,
                    pictureSlot: coverPic, objectFrame: nil, captionFrame: nil, combinesTitleAndBody: true, textFits: [titleSlot.index: fit]), prepared.rank))
                continue
            }
            let distinctSlots = slots.filter { !$0.isTitle && $0.index != titleSlot.index }
            let body = distinctSlots.filter { ["body", "obj", "subTitle"].contains($0.type) }
                .sorted { a, b in
                    switch (a.frame, b.frame) {
                    case let (af?, bf?):
                        if af.x != bf.x { return af.x < bf.x }
                        if af.y != bf.y { return af.y < bf.y }
                        return a.index < b.index
                    case (_?, nil): return true
                    case (nil, _?): return false
                    case (nil, nil): return a.index < b.index
                    }
                }
            let objectSlot = object.flatMap { kind in distinctSlots.first { $0.type == kind } ?? body.first { $0.type == "obj" } }
            if object != nil && objectSlot == nil { continue }
            let pictureSlot = picture ? distinctSlots.first { $0.type == "pic" && $0.index != objectSlot?.index } : nil
            let available = body.filter { $0.index != objectSlot?.index && $0.index != pictureSlot?.index }
            // A subtitle above a real content region is not a body column.
            let content = available.filter { $0.type != "subTitle" }
            let objects = content.filter { $0.type == "obj" }
            // Comparison layouts often have separate small column-heading slots.
            // Prefer the actual content regions for complete headed columns.
            let texts = objects.count >= columns.count && !objects.isEmpty ? objects : (content.isEmpty ? available : content)
            guard texts.count >= columns.count else { continue }
            let occupied = [titleSlot] + Array(texts.prefix(columns.count)) + [objectSlot, pictureSlot].compactMap { $0 }
            guard occupied.allSatisfy({ valid($0.frame) }), !overlaps(occupied.filter { $0.type != "pic" }) else {
                failures.append("\(layout.name): overlapping or invalid placeholder bounds"); continue
            }
            guard let titleFit = titleFit(title, frame: titleFrame, layout: layout, slot: titleSlot.index,
                firstPlaceholder: prepared.firstByIndex[titleSlot.index],
                placeholders: prepared.placeholders,
                artworkFrames: { cachedArtworkFrames(for: layout) }) else {
                failures.append("\(layout.name): title exceeds its placeholder"); continue
            }
            // Allocate explanatory text before accepting the layout, not after
            // placing an object in a fixed-height region.
            var objectFrame = objectSlot?.frame
            var captionFrame: Rect?
            let style = resolvedObjectStyle(layout: layout, slot: objectSlot?.index)
            var captionHeightPt: Double?
            var tableLayout: TableLayoutPlan?
            if let table, let frame = objectFrame {
                let theme = layout.master?.theme ?? presentation.theme
                var availableHeight: EMU?
                if table.measuresColumns {
                    let measuredCaption: Double
                    if objectCaption.isEmpty {
                        measuredCaption = 0
                    } else {
                        let h = measuredHeight(objectCaption, style: style.type(.caption), width: frame.width.points)
                        captionHeightPt = h
                        measuredCaption = h + 8
                    }
                    guard measuredCaption.isFinite, measuredCaption >= 0, measuredCaption < frame.height.points else {
                        failures.append("\(layout.name): caption leaves no table area"); continue
                    }
                    let remaining = frame.height - .points(measuredCaption)
                    guard remaining > .zero else {
                        failures.append("\(layout.name): caption leaves no table area"); continue
                    }
                    availableHeight = remaining
                }
                let key = TableKey(width: frame.width, font: Data(style.bodyFont.utf8), theme: theme.part.uri, availableHeight: availableHeight)
                do {
                    if let cached = tablePlans[key] { tableLayout = cached }
                    else {
                        tableLayout = try table.planned(in: presentation, width: frame.width, font: style.bodyFont,
                            size: 18 * objectScale, theme: theme, availableHeight: availableHeight)
                        if let tableLayout, tablePlans.count < 64, tableLayout.cells.count <= remainingTableCells {
                            tablePlans[key] = tableLayout; remainingTableCells -= tableLayout.cells.count
                        }
                    }
                } catch is CancellationError { throw CancellationError() }
                catch { failures.append("\(layout.name): \(error)"); continue }
                guard tableLayout?.fits == true else { failures.append("\(layout.name): unsupported or overflowing table cells"); continue }
            }
            let measuredObjectHeight: Double
            if let tableHeight = tableLayout?.totalHeight.points {
                measuredObjectHeight = tableHeight
            } else if let measureObjectHeight, let frame = objectFrame {
                let measured = measureObjectHeight(frame.width.points, style)
                guard measured.isFinite, measured >= 0 else {
                    failures.append("\(layout.name): invalid measured object height"); continue
                }
                measuredObjectHeight = measured
            } else {
                measuredObjectHeight = 0
            }
            let requiredObjectHeight = max(minimumObjectHeight, measuredObjectHeight)
            if let frame = objectFrame, !(frame.height.points >= requiredObjectHeight && frame.height > .zero) {
                failures.append("\(layout.name): object region is too short"); continue
            }
            if let frame = objectFrame, !objectCaption.isEmpty {
                let height = captionHeightPt ?? measuredHeight(objectCaption, style: style.type(.caption), width: frame.width.points)
                let gap = 8.0
                guard height.isFinite, height >= 0, height + gap < frame.height.points else {
                    failures.append("\(layout.name): object and caption need more space"); continue
                }
                let captionHeightEMU = EMU.points(height)
                let gapEMU = EMU.points(gap)
                let objectHeightEMU = frame.height - captionHeightEMU - gapEMU
                let fitsRequired: Bool
                if let tableHeight = tableLayout?.totalHeight {
                    fitsRequired = objectHeightEMU >= tableHeight && objectHeightEMU.points >= minimumObjectHeight
                } else {
                    fitsRequired = objectHeightEMU.points >= requiredObjectHeight
                }
                guard objectHeightEMU > .zero, fitsRequired else {
                    failures.append("\(layout.name): object and caption need more space"); continue
                }
                objectFrame = Rect(x: frame.x, y: frame.y, width: frame.width, height: objectHeightEMU)
                captionFrame = Rect(x: frame.x, y: frame.y + objectHeightEMU + gapEMU,
                                    width: frame.width, height: captionHeightEMU)
            }
            if let objectFrame, let validateObject {
                do { try validateObject(objectFrame, style) }
                catch is CancellationError { throw CancellationError() }
                catch { failures.append("\(layout.name): \(error)"); continue }
            }
            var textFits = [titleSlot.index: titleFit]
            var fitsBody = true
            for (paragraphs, slot) in zip(columns, texts) {
                try Task.checkCancellation()
                guard let fit = textFit(paragraphs, in: slot.frame!, layout: layout, slot: slot.index,
                    firstPlaceholder: prepared.firstByIndex[slot.index],
                    placeholders: prepared.placeholders,
                    artworkFrames: { cachedArtworkFrames(for: layout) }) else { fitsBody = false; break }
                textFits[slot.index] = fit
            }
            guard fitsBody else { failures.append("\(layout.name): content exceeds its placeholder"); continue }
            let frames = occupied.filter { $0.type != "pic" }.compactMap { textFits[$0.index]?.frame ?? $0.frame }
            guard !frames.indices.contains(where: { i in frames.indices.contains { j in
                j > i && min(frames[i].maxX, frames[j].maxX) > max(frames[i].x, frames[j].x)
                    && min(frames[i].maxY, frames[j].maxY) > max(frames[i].y, frames[j].y)
            } }) else { failures.append("\(layout.name): fitted content collides"); continue }
            var candidate = TemplateSlidePlan(layout: layout, title: titleSlot, textSlots: Array(texts.prefix(columns.count)),
                                     objectSlot: objectSlot, pictureSlot: pictureSlot, objectFrame: objectFrame, captionFrame: captionFrame, combinesTitleAndBody: false, textFits: textFits)
            candidate.tableLayout = tableLayout; candidate.tableContent = table
            candidates.append((candidate, prepared.rank))
        }
        for i in candidates.indices {
            try Task.checkCancellation()
            let candidate = candidates[i].plan
            var penalty = Double(candidates[i].rank) * 10
            var reasons: [String] = []
            // Custom templates can label a large callout as subTitle and its
            // small explanatory line as title. Prefer a layout whose visual
            // hierarchy matches the supplied headline without rewriting it.
            let titleSize = paragraphSize(LayoutParagraph(title), layout: candidate.layout, slot: candidate.title.index)
                * (candidate.textFits[candidate.title.index]?.fontScale ?? 1)
            let supportingSize = zip(columns, candidate.textSlots).flatMap { paragraphs, slot in
                paragraphs.map { paragraphSize($0, layout: candidate.layout, slot: slot.index)
                    * (candidate.textFits[slot.index]?.fontScale ?? 1) }
            }.max() ?? 0
            if supportingSize > titleSize {
                penalty += 2000 * (supportingSize / max(1, titleSize) - 1)
                reasons.append("Supporting text would dominate the headline")
            }
            let shrink = candidate.textFits.values.reduce(0) { $0 + (1 - $1.fontScale) * 300 }
            penalty += shrink
            if shrink > 0 { reasons.append("Text requires autofit") }
            let regions = candidate.textSlots.compactMap(\.frame) + [candidate.objectFrame].compactMap { $0 }
            let area = regions.reduce(0.0) { $0 + $1.width.points * $1.height.points }
            let canvas = presentation.bounds.width.points * presentation.bounds.height.points
            // Object slides benefit strongly from usable area, while body text
            // also considers column balance. Empty canvas is not itself a defect.
            penalty -= (object == nil ? 20 : 100) * area / max(1, canvas)
            // Fitting already measured each accepted body at its saved scale.
            // Ranking must not repeat shaping or measure an unfitted version.
            let heights = candidate.textSlots.compactMap { candidate.textFits[$0.index]?.occupiedHeight }
            if heights.count > 1, let hi = heights.max(), let lo = heights.min() {
                penalty += 15 * (hi - lo) / max(1, hi)
            }
            if picture && candidate.pictureSlot == nil { penalty += 500; reasons.append("No image placeholder") }
            if let aspect = imageAspect, aspect.isFinite, aspect > 0,
               let frame = candidate.pictureSlot?.frame, frame.width > .zero, frame.height > .zero {
                let slotAspect = frame.width.points / frame.height.points
                if slotAspect.isFinite, slotAspect > 0 {
                    penalty += 40 * (1 - min(aspect, slotAspect) / max(aspect, slotAspect))
                }
            }
            reasons.append("Compared semantic match, readable text, content area and balance")
            candidates[i].plan.score = CompositionScore(penalty: penalty, reasons: reasons)
        }
        let ranked = candidates.enumerated().sorted {
            $0.element.plan.score.penalty == $1.element.plan.score.penalty ? $0.offset < $1.offset : $0.element.plan.score.penalty < $1.element.plan.score.penalty
        }.map(\.element.plan)
        if !ranked.isEmpty { return ranked[max(0, variant) % ranked.count] }
        let detail = failures.prefix(4).joined(separator: "; ")
        throw LayoutError.cannotFit("No template layout can fit ‘\(title)’. " + (detail.isEmpty
            ? "The selected master needs a title and enough compatible content placeholders."
            : detail) + " Shorten the content or choose a roomier template layout.")
    }

    private func coverParagraphs(title: String, columns: [[LayoutParagraph]]) -> [LayoutParagraph] {
        [LayoutParagraph(title)] + (columns.first ?? []).map {
            LayoutParagraph($0.text, level: max(0, min(7, $0.level) + 1))
        }
    }

    public func compose(_ plan: TemplateSlidePlan, title: String, columns: [[LayoutParagraph]]) throws -> Slide {
        try write(plan, prepared: prepare(plan, title: title, columns: columns))
    }

    struct PreparedSlide {
        let bodies: [(Int, XML.Element)]
        let tableStyle: DeckStyle?
        let tableLayout: TableLayoutPlan?
    }

    private func firstPlaceholderElements(in layout: SlideLayout) -> [Int: XML.Element] {
        guard let spTree = try? layout.part.dom().firstChild(named: "p:cSld")?.firstChild(named: "p:spTree") else {
            return [:]
        }
        var firstByIndex: [Int: XML.Element] = [:]
        for child in spTree.childElements {
            guard !["p:nvGrpSpPr", "p:grpSpPr", "p:extLst"].contains(child.name),
                  let ph = child.childElements.first?.firstChild(named: "p:nvPr")?.firstChild(named: "p:ph") else {
                continue
            }
            let idx = ph[attribute: "idx"].flatMap(Int.init) ?? 0
            if firstByIndex[idx] == nil { firstByIndex[idx] = child }
        }
        return firstByIndex
    }

    // Pagination prepares every page before inserting any slides. Its table
    // geometry was freshly measured as one complete operation.
    func prepare(_ plan: TemplateSlidePlan, title: String, columns: [[LayoutParagraph]],
                 measuredTable: TableLayoutPlan? = nil, resolvedTableStyle: DeckStyle? = nil) throws -> PreparedSlide {
        try Task.checkCancellation()
        textContexts.removeAll(keepingCapacity: true)
        activeFragments = RichTextLayout.FragmentMeasurements()
        defer {
            textContexts.removeAll(keepingCapacity: true)
            activeFragments = nil
        }
        guard plan.combinesTitleAndBody ? columns.count <= 1 : columns.count == plan.textSlots.count else {
            throw LayoutError.cannotFit("The supplied columns do not match the planned placeholders.")
        }
        let titleParagraphs = plan.combinesTitleAndBody ? coverParagraphs(title: title, columns: columns) : [LayoutParagraph(title)]
        var prepared: [(Int, XML.Element)] = []
        let contents = [(plan.title.index, titleParagraphs)] + zip(plan.textSlots, columns).map { ($0.index, $1) }
        let firstByIndex = firstPlaceholderElements(in: plan.layout)
        let layoutPlaceholders = plan.layout.placeholders
        // Validate the exact written bodies before adding a slide. Content,
        // template styles or registered fonts may have changed since planning.
        for (index, paragraphs) in contents {
            try Task.checkCancellation()
            guard let firstNode = firstByIndex[index], firstNode.name == "p:sp",
                  let firstSlot = layoutPlaceholders.first(where: { $0.index == index }), !firstSlot.isFurniture,
                  let context = context(plan.layout, slot: index, firstPlaceholder: firstNode), context.supported,
                  let fit = plan.textFits[index], valid(fit.frame) else {
                throw LayoutError.cannotFit("The planned text placeholder is unavailable or unsupported.")
            }
            let body = context.textBody(paragraphs, objectScale: objectScale).deepCopy()
            if let autofit = fit.autofit {
                body.firstChild(named: "a:bodyPr")?.appendElement(autofit.deepCopy())
            }
            guard measured(body, width: fit.frame.width.points, context: context,
                preparation: RichTextLayout.Preparation(fragments: activeFragments)).height <= fit.frame.height.points + 0.01 else {
                throw LayoutError.cannotFit("The supplied text no longer fits its plan. Plan the slide again before composing it.")
            }
            prepared.append((index, body))
        }
        var tableLayout: TableLayoutPlan?
        let tableStyle = plan.tableContent.map { _ in
            resolvedTableStyle ?? objectStyle(layout: plan.layout, slot: plan.objectSlot?.index)
        }
        if let table = plan.tableContent, let tableStyle {
            guard let frame = plan.objectFrame, valid(frame), let slot = plan.objectSlot,
                  firstByIndex[slot.index]?.name == "p:sp",
                  let firstSlot = layoutPlaceholders.first(where: { $0.index == slot.index }),
                  !firstSlot.isFurniture, firstSlot.frame == slot.frame else {
                throw LayoutError.cannotFit("The planned table slot is unavailable.")
            }
            let current = try measuredTable ?? table.planned(in: presentation, width: frame.width, font: tableStyle.bodyFont,
                size: 18 * objectScale, theme: plan.layout.master?.theme ?? presentation.theme,
                fixedColumnWidths: table.measuresColumns ? plan.tableLayout?.columnWidths : nil)
            guard current.fits, current.totalHeight <= frame.height else {
                throw LayoutError.cannotFit("The table no longer fits its plan. Plan the slide again before composing it.")
            }
            tableLayout = current
        }
        return PreparedSlide(bodies: prepared, tableStyle: tableStyle, tableLayout: tableLayout)
    }

    func write(_ plan: TemplateSlidePlan, prepared: PreparedSlide) throws -> Slide {
        let slide = try presentation.slides.add(clonedFrom: plan.layout)
        do {
            let layoutPlaceholders = plan.layout.placeholders
            for (index, body) in prepared.bodies {
                guard let shape = slide.placeholder(idx: index),
                      shape.element.name == "p:sp",
                      let type = shape.placeholder?.type,
                      !["dt", "ftr", "sldNum", "hdr"].contains(type) else {
                    throw LayoutError.cannotFit("The planned text placeholder is unavailable on the cloned slide.")
                }
                shape.element.removeChildren(named: "p:txBody")
                if let extIndex = shape.element.children.firstIndex(where: {
                    if case .element(let e) = $0 { return e.name == "p:extLst" }
                    return false
                }) {
                    shape.element.children.insert(.element(body), at: extIndex)
                } else {
                    shape.element.appendElement(body)
                }
                if let fit = plan.textFits[index], fit.frame != layoutPlaceholders.first(where: { $0.index == index })?.frame {
                    shape.frame = fit.frame
                }
            }
            slide.part.markDirty()
            if let table = plan.tableContent, let tableStyle = prepared.tableStyle,
               let tableLayout = prepared.tableLayout, let frame = plan.objectFrame, let slot = plan.objectSlot {
                let native = try slide.shapes.addTable(rows: table.rows.count, columns: tableLayout.columnWidths.count,
                    frame: Rect(x: frame.x, y: frame.y, width: frame.width, height: tableLayout.totalHeight))
                native.setLayoutContents(table.rows, font: tableStyle.bodyFont, size: 18 * objectScale)
                try native.merge(table.merges)
                try table.applyTextDirections(to: native)
                native.columnWidths(tableLayout.columnWidths).rowHeights(tableLayout.rowHeights)
                if let shape = slide.shapes.all.last { try slide.replacePlaceholder(index: slot.index, with: shape) }
            }
            return slide
        } catch {
            let addedIndex = presentation.slides.count - 1
            if addedIndex >= 0, let added = try? presentation.slides[addedIndex], added.part.uri == slide.part.uri {
                try? presentation.slides.remove(at: addedIndex)
            }
            throw error
        }
    }

    /// Height for a zero-inset, styled text block, including explicit newlines.
    /// Uses shared rich-text geometry and an optional conservative host check.
    public func measuredHeight(_ text: String, style: TextStyle, width: Double, italic: Bool = false) -> Double {
        measuredHeight(text, style: style, width: width, italic: italic, preparation: nil)
    }

    func measuredHeight(_ text: String, style: TextStyle, width: Double, italic: Bool = false,
                        preparation: RichTextLayout.Preparation?) -> Double {
        guard width.isFinite, width > 0, style.sizePt.isFinite, (1...4000).contains(style.sizePt),
              style.trackingPt.isFinite, abs(style.trackingPt) <= 4000,
              style.lineHeight.isFinite, (0...100).contains(style.lineHeight) else { return .infinity }
        let properties = XML.Element("a:pPr", children: [.element(XML.Element("a:lnSpc", children: [
            .element(XML.Element("a:spcPct", attributes: [("val", String(Int((style.lineHeight * 100000).rounded())))]))]))])
        let run = XML.Element("a:r", children: [.element(XML.Element("a:rPr", attributes: [
            ("sz", String(Int((style.sizePt * 100).rounded()))), ("b", style.bold ? "1" : "0"),
            ("i", italic ? "1" : "0"),
            ("spc", String(Int((style.trackingPt * 100).rounded())))], children: [
                .element(XML.Element("a:latin", attributes: [("typeface", style.font)]))])),
            .element(XML.Element("a:t", children: [.text(style.uppercase ? text.uppercased() : text)]))])
        let body = XML.Element("p:txBody", children: [
            .element(XML.Element("a:bodyPr", attributes: [("lIns", "0"), ("rIns", "0"), ("tIns", "0"), ("bIns", "0")])),
            .element(XML.Element("a:lstStyle")), .element(XML.Element("a:p", children: [.element(properties), .element(run)]))])
        let prep = preparation ?? activeFragments.map { RichTextLayout.Preparation(fragments: $0) }
        return ceil(measured(body, width: width, context: nil, preparation: prep).height)
    }

    private func measured(_ body: XML.Element, width: Double, context: TemplateTextContext?,
                          preparation: RichTextLayout.Preparation? = nil,
                          fontScale: Double? = nil) -> (layout: RichTextLayout, height: Double) {
        let geometry = RichTextLayout(textBody: body, width: width, height: 1e9,
            fonts: presentation.fonts, theme: context?.theme ?? presentation.theme,
            inheritedStyles: context?.styles ?? [], fontScale: fontScale, maxLines: 65, preparation: preparation)
        // The renderer emits at most 64 lines. Height is measured independently
        // of the candidate frame so native vertical flow can grow into safe space.
        guard geometry.fits, geometry.lines.count <= 64 else { return (geometry, .infinity) }
        let left = context?.inset("lIns", default: 7.2) ?? 0
        let right = context?.inset("rIns", default: 7.2) ?? 0
        var height = geometry.contentHeight
        if measure != nil {
            for line in geometry.lines {
                var hostHeight = line.height
                for span in line.spans where !span.run.text.isEmpty {
                    let run = span.run
                    guard let value = self.height(TextMeasureRequest(text: run.text,
                        font: run.fontFamily ?? context?.theme?.minorFont ?? presentation.theme.minorFont ?? "Arial",
                        size: run.fontSize, bold: run.bold, italic: run.italic, tracking: run.tracking, width: max(0, width - left - right))),
                          value.isFinite, value >= 0 else { return (geometry, .infinity) }
                    hostHeight = max(hostHeight, value)
                }
                height += hostHeight - line.height
            }
            if height > geometry.contentHeight,
               let whole = geometry.hostHeight(defaultFont: context?.theme?.minorFont ?? presentation.theme.minorFont ?? "Arial",
                                               measure: { self.height($0) }) {
                height = min(height, whole)
            }
        }
        height += (context?.inset("tIns", default: 3.6) ?? 0) + (context?.inset("bIns", default: 3.6) ?? 0)
        return (geometry, height)
    }

    private func valid(_ frame: Rect?) -> Bool {
        guard let f = frame else { return false }
        let b = presentation.bounds
        return f.width > .zero && f.height > .zero && f.x >= .zero && f.y >= .zero
            && f.maxX <= b.maxX && f.maxY <= b.maxY
    }

    private func overlaps(_ slots: [TemplatePlaceholder]) -> Bool {
        for i in slots.indices {
            for j in slots.indices where j > i {
                guard let a = slots[i].frame, let b = slots[j].frame else { continue }
                if min(a.maxX, b.maxX) > max(a.x, b.x) && min(a.maxY, b.maxY) > max(a.y, b.y) { return true }
            }
        }
        return false
    }

    public func fits(_ paragraphs: [LayoutParagraph], in frame: Rect, layout: SlideLayout, slot: Int) -> Bool {
        textContexts.removeAll(keepingCapacity: true)
        activeFragments = RichTextLayout.FragmentMeasurements()
        defer {
            textContexts.removeAll(keepingCapacity: true)
            activeFragments = nil
        }
        return textFit(paragraphs, in: frame, layout: layout, slot: slot) != nil
    }

    private func titleFit(_ title: String, frame: Rect, layout: SlideLayout, slot: Int,
                          firstPlaceholder: XML.Element? = nil,
                          placeholders: [TemplatePlaceholder]? = nil,
                          artworkFrames: (() -> [Rect])? = nil) -> TemplateTextFit? {
        let paragraphs = [LayoutParagraph(title)]
        if let fit = textFit(paragraphs, in: frame, layout: layout, slot: slot,
            firstPlaceholder: firstPlaceholder, placeholders: placeholders, artworkFrames: artworkFrames) {
            return fit
        }
        // Some templates provide a narrow title above a full-width content area.
        // Grow only into that area's horizontal span, bounded by fixed artwork
        // and other placeholders. The original master/layout remains untouched.
        let allPlaceholders = placeholders ?? layout.placeholders
        let content = allPlaceholders.filter { ["obj", "body", "tbl", "chart"].contains($0.type) }.compactMap(\.frame)
        var rightEMU = min(presentation.bounds.maxX.rawValue, content.map { $0.maxX.rawValue }.max() ?? frame.maxX.rawValue)
        let gapEMU = EMU.points(4).rawValue
        let barriers = allPlaceholders.filter { $0.index != slot }.compactMap(\.frame) + (artworkFrames?() ?? layout.artworkFrames)
        for other in barriers where min(frame.maxY, other.maxY) > max(frame.y, other.y) && other.x >= frame.maxX {
            rightEMU = min(rightEMU, other.x.rawValue - gapEMU)
        }
        guard rightEMU > frame.maxX.rawValue else { return nil }
        var wider = frame
        wider.width = EMU(rightEMU - frame.x.rawValue)
        return textFit(paragraphs, in: wider, layout: layout, slot: slot,
            firstPlaceholder: firstPlaceholder, placeholders: allPlaceholders, artworkFrames: artworkFrames)
    }

    private func textFit(_ paragraphs: [LayoutParagraph], in frame: Rect, layout: SlideLayout, slot: Int,
                         firstPlaceholder: XML.Element? = nil,
                         placeholders: [TemplatePlaceholder]? = nil,
                         artworkFrames: (() -> [Rect])? = nil) -> TemplateTextFit? {
        guard valid(frame), let context = context(layout, slot: slot, firstPlaceholder: firstPlaceholder), context.supported else { return nil }
        let text = context.textBody(paragraphs, objectScale: objectScale)
        let body = context.body
        let preparation = RichTextLayout.Preparation(fragments: activeFragments)
        let original = measured(text, width: frame.width.points, context: context, preparation: preparation)
        let required = original.height
        let scale = context.storedScale
        if required <= frame.height.points + 0.01 {
            return TemplateTextFit(frame: frame, fontScale: Double(scale) / 100000, occupiedHeight: required)
        }
        if context.autofit != nil {
            var authoredMinimum: Double?
            for paragraph in paragraphs where !paragraph.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let size = context.size(paragraph, objectScale: objectScale)
                authoredMinimum = authoredMinimum.map { min($0, size) } ?? size
            }
            let minimum = authoredMinimum ?? original.layout.lines.lazy
                .flatMap(\.spans)
                .map(\.run.fontSize)
                .min()
                .map { $0 / (Double(scale) / 100000) } ?? 18
            let readable = context.isTitle ? 18.0 : 12.0
            let lower = min(scale, max(60000, Int(ceil(readable / max(1, minimum) * 100000))))
            guard lower < scale else { return nil }
            func height(_ trialScale: Int) -> Double {
                measured(text, width: frame.width.points, context: context,
                    preparation: preparation, fontScale: Double(trialScale) / 1000.0).height
            }
            var lowHeight = height(lower)
            guard lowHeight <= frame.height.points + 0.01 else { return nil }
            var low = lower, high = scale - 1
            for _ in 0..<12 where low < high {
                let mid = (low + high + 1) / 2
                let candidateHeight = height(mid)
                if candidateHeight <= frame.height.points + 0.01 { low = mid; lowHeight = candidateHeight }
                else { high = mid - 1 }
            }
            // low is an accepted integer scale at the exact saved precision.
            return TemplateTextFit(frame: frame, fontScale: Double(low) / 100000,
                autofit: context.autofitElement(scale: low), occupiedHeight: lowHeight)
        }
        // noAutofit means do not shrink, not prohibit wrapping. Default vertical
        // overflow may flow into available space; spAutoFit explicitly grows the
        // box. Materialize the measured height on this slide only so other clients
        // and subsequent editing see the same occupied region.
        guard body.firstChild(named: "a:spAutoFit") != nil || !["clip", "ellipsis"].contains(body[attribute: "vertOverflow"] ?? "overflow"),
              required.isFinite, required >= 0 else { return nil }
        var bottomEMU = presentation.bounds.maxY.rawValue
        let gapEMU = EMU.points(4).rawValue
        let allPlaceholders = placeholders ?? layout.placeholders
        let barriers = allPlaceholders.filter { $0.index != slot }.compactMap(\.frame) + (artworkFrames?() ?? layout.artworkFrames)
        for other in barriers where min(frame.maxX, other.maxX) > max(frame.x, other.x) {
            // Ignore existing enclosing/background artwork; prevent new collisions.
            if other.y >= frame.maxY { bottomEMU = min(bottomEMU, other.y.rawValue - gapEMU) }
        }
        guard bottomEMU > frame.y.rawValue else { return nil }
        let availableHeightEMU = bottomEMU - frame.y.rawValue
        let requiredCeilPt = ceil(required)
        guard requiredCeilPt <= Double(availableHeightEMU) / Double(EMU.perPoint) else { return nil }
        let expandedHeightEMU = EMU.points(requiredCeilPt)
        guard expandedHeightEMU.rawValue > 0,
              expandedHeightEMU.rawValue <= availableHeightEMU,
              expandedHeightEMU.points >= required else { return nil }
        var expanded = frame
        expanded.height = expandedHeightEMU
        return TemplateTextFit(frame: expanded, fontScale: Double(scale) / 100000, occupiedHeight: required)
    }

    private func paragraphSize(_ item: LayoutParagraph, layout: SlideLayout, slot: Int) -> Double {
        context(layout, slot: slot)?.size(item, objectScale: objectScale) ?? 18
    }

}
