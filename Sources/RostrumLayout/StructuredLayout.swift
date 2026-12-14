import Foundation
import Rostrum

/// Semantic content stays editable. Coordinates are confined to a template's
/// content region; masters, layouts and their artwork are never rewritten.
public struct StructuredItem: Sendable, Equatable {
    public let heading: String
    public let detail: String
    public init(_ heading: String, detail: String = "") { self.heading = heading; self.detail = detail }
}

public enum StructuredKind: String, Sendable { case metrics, process, cycle, pyramid, timeline, quadrant, bands }

public enum StructuredLayout {
    public static func frames(kind: StructuredKind, count: Int, in region: Rect, scale: Double = 1) throws -> [Rect] {
        guard count > 0, count <= 12, scale.isFinite, scale > 0,
              region.width > .zero, region.height > .zero else {
            throw LayoutError.cannotFit("Structured content needs 1–12 items and a positive region.")
        }
        let maxSafePoints = Double(Int.max / EMU.perPoint / 16)
        let gapPts = 16.0 * scale
        guard gapPts.isFinite, gapPts < maxSafePoints, 72.0 * scale < maxSafePoints else {
            throw LayoutError.cannotFit("The template content region is too small for this structure.")
        }
        let gapEMU = EMU.points(gapPts).rawValue
        let regionW = region.width.rawValue
        let regionH = region.height.rawValue
        func rect(_ x: Int, _ y: Int, _ width: Int, _ height: Int) -> Rect {
            Rect(x: region.x + EMU(x), y: region.y + EMU(y), width: EMU(width), height: EMU(height))
        }
        if kind == .cycle {
            let columns = count == 4 ? 2 : min(3, count)
            let rows = (count + columns - 1) / columns
            let totalGapX = (columns - 1) * gapEMU
            let totalGapY = (rows - 1) * gapEMU
            guard regionW > totalGapX, regionH > totalGapY else {
                throw LayoutError.cannotFit("The template content region is too small for this structure.")
            }
            let cwEMU = (regionW - totalGapX) / columns
            let chEMU = (regionH - totalGapY) / rows
            guard EMU(cwEMU).points >= 72 * scale, EMU(chEMU).points >= 48 * scale else {
                throw LayoutError.cannotFit("The template content region is too small for this structure.")
            }
            // A serpentine cycle remains legible with long labels and has explicit
            // ordered arrows; circular arrangements otherwise waste text width.
            return (0..<count).map { i in
                let row = i / columns, col = row % 2 == 0 ? i % columns : columns - 1 - i % columns
                let xOffset = col == 0 ? 0 : col * (cwEMU + gapEMU)
                let yOffset = row == 0 ? 0 : row * (chEMU + gapEMU)
                return rect(xOffset, yOffset, cwEMU, chEMU)
            }
        }
        if kind == .bands || kind == .pyramid {
            let totalGapY = (count - 1) * gapEMU
            guard regionH > totalGapY else {
                throw LayoutError.cannotFit("The template content region is too small for this structure.")
            }
            let chEMU = (regionH - totalGapY) / count
            func bandWidthEMU(level: Int) -> Int {
                guard kind == .pyramid else { return regionW }
                if level == count { return regionW }
                let fraction: Double = 0.55 + 0.45 * Double(level) / Double(count)
                let floored: Double = (Double(regionW) * fraction).rounded(.down)
                guard floored < Double(regionW) else { return regionW }
                return max(0, min(regionW, Int(floored)))
            }
            let minWidthEMU = bandWidthEMU(level: 1)
            guard EMU(minWidthEMU).points >= 72 * scale, EMU(chEMU).points >= 28 * scale else {
                throw LayoutError.cannotFit("The template content region is too small for this structure.")
            }
            return (0..<count).map { i -> Rect in
                let widthEMU = bandWidthEMU(level: i + 1)
                let xOffset = (regionW - widthEMU) / 2
                let yOffset = i == 0 ? 0 : i * (chEMU + gapEMU)
                return rect(xOffset, yOffset, widthEMU, chEMU)
            }
        }
        let columns = kind == .quadrant ? 2 : min(count, count > 4 ? 3 : count)
        let rows = (count + columns - 1) / columns
        let totalGapX = (columns - 1) * gapEMU
        let totalGapY = (rows - 1) * gapEMU
        guard regionW > totalGapX, regionH > totalGapY else {
            throw LayoutError.cannotFit("The template content region is too small for this structure.")
        }
        let cwEMU = (regionW - totalGapX) / columns
        let chEMU = (regionH - totalGapY) / rows
        guard EMU(cwEMU).points >= 72 * scale, EMU(chEMU).points >= 48 * scale else {
            throw LayoutError.cannotFit("The template content region is too small for this structure.")
        }
        return (0..<count).map { i in
            let row = i / columns
            let col = [.process, .timeline].contains(kind) && row % 2 == 1 ? columns - 1 - i % columns : i % columns
            let xOffset = col == 0 ? 0 : col * (cwEMU + gapEMU)
            let yOffset = row == 0 ? 0 : row * (chEMU + gapEMU)
            return rect(xOffset, yOffset, cwEMU, chEMU)
        }
    }

    /// Checks that `compose` with the same arguments would fit, without touching
    /// a slide. Pass the same `cycleReturnLabel` that `compose` will receive.
    public static func validate(kind: StructuredKind, items: [StructuredItem], in region: Rect,
                                style: DeckStyle, engine: TemplateLayoutEngine,
                                cycleReturnLabel: String? = "Repeat cycle") throws {
        _ = try preflight(kind: kind, items: items, in: region, style: style, engine: engine,
                          cycleReturnLabel: cycleReturnLabel)
    }

    // A cycle reserves `cycleCaptionGap + cycleCaptionHeight` points (times the
    // object scale) under its cells for the return path and its caption.
    private static let cycleCaptionGap = 6.0, cycleCaptionHeight = 22.0
    /// Wide enough that no caption wraps, so it measures one line's height.
    private static let cycleCaptionUnwrappedWidth = 1_000_000.0

    /// The caption is body text at 14 pt (times the object scale) with the
    /// style's own line height; preflight measures it with exactly this style.
    private static func cycleCaptionStyle(_ style: DeckStyle, scale: Double) -> DeckStyle {
        var local = style
        local.type = local.type.overriding(.body) { $0.sizePt = 14 * scale }
        return local
    }

    private struct PreflightPlan {
        let typography: [(Double, Double, Double)]
        let cells: [Rect]
        let availableRegion: Rect
        let loopSpace: EMU
    }

    private static func preflight(kind: StructuredKind, items: [StructuredItem], in region: Rect,
                                  style: DeckStyle, engine: TemplateLayoutEngine,
                                  cycleReturnLabel: String?) throws -> PreflightPlan {
        let scale = engine.objectScale
        let maxSafePoints = Double(Int.max / EMU.perPoint / 16)
        guard scale.isFinite, scale > 0, 28.0 * scale < maxSafePoints else {
            throw LayoutError.cannotFit("Structured content needs 1–12 items and a positive region.")
        }
        let loopSpace = kind == .cycle ? EMU.points(28 * scale) : .zero
        guard region.width > .zero, region.height > loopSpace else {
            throw LayoutError.cannotFit("Structured content needs 1–12 items and a positive region.")
        }
        let availableRegion = Rect(x: region.x, y: region.y, width: region.width,
            height: region.height - loopSpace)
        let cells = try frames(kind: kind, count: items.count, in: availableRegion, scale: scale)
        // The caption band is one line across the full region width (compose's
        // `compact.width`). A caller-supplied translation that would wrap, or that
        // carries its own line breaks, would spill below the band and the region.
        // The limit is the label's own unwrapped height rather than the band's
        // 22 pt: a single 14-pt line at the body line height can measure taller
        // than the band (the shipped default does), and its output is unchanged.
        if kind == .cycle, let label = cycleReturnLabel, !label.isEmpty {
            guard !label.contains(where: \.isNewline) else {
                throw LayoutError.cannotFit("The cycle caption would wrap past its single line in this template region.")
            }
            let caption = cycleCaptionStyle(style, scale: scale).type(.body)
            let wrapped = engine.measuredHeight(label, style: caption, width: region.width.points)
            let unwrapped = engine.measuredHeight(label, style: caption, width: cycleCaptionUnwrappedWidth)
            guard wrapped.isFinite, wrapped <= max(cycleCaptionHeight * scale, unwrapped) else {
                throw LayoutError.cannotFit("The cycle caption would wrap past its single line in this template region.")
            }
        }
        // Preflight all text before mutating the slide. No truncation or silent
        // fallback to paragraphs when a semantic structure cannot fit.
        let insetEMU = EMU.points(24 * scale)
        let floorSize = 20 * scale
        let startHeadingSize = (kind == .metrics ? 40 : 24) * scale
        let detailGap = 10 * scale
        var baseHeadingStyle = style.type(kind == .metrics ? .stat : .heading)
        baseHeadingStyle.lineHeight = 1.05
        var detailStyle = style.type(.body)
        detailStyle.sizePt = 18 * scale
        detailStyle.lineHeight = 1.1
        var typography: [(Double, Double, Double)] = []
        typography.reserveCapacity(items.count)
        for (item, cell) in zip(items, cells) {
            try Task.checkCancellation()
            let widthEMU = cell.width - insetEMU
            let width = widthEMU.points
            let available = (cell.height - insetEMU).points
            guard widthEMU > .zero, width > 0, available > 0 else {
                throw LayoutError.cannotFit("Structured item ‘\(item.heading)’ needs a roomier template layout.")
            }
            let dh = item.detail.isEmpty ? 0 : engine.measuredHeight(item.detail, style: detailStyle, width: width) + detailGap
            guard dh.isFinite, dh < available else {
                throw LayoutError.cannotFit("Structured item ‘\(item.heading)’ needs a roomier template layout.")
            }
            var hs = baseHeadingStyle
            hs.sizePt = startHeadingSize
            var hh = engine.measuredHeight(item.heading, style: hs, width: width)
            if hh + dh > available, hs.sizePt > floorSize {
                let monotoneTracking = hs.trackingPt.isFinite
                    && (hs.trackingPt >= 0 || (floorSize - 0.005) * 0.25 + hs.trackingPt >= 0.01)
                let canBinarySearch = !engine.hasHostMeasurer
                    && engine.presentation.fonts.isEmpty
                    && engine.presentation.fonts.previewAdvance == nil
                    && monotoneTracking
                    && !item.heading.utf8.contains(where: { $0 == 9 || $0 == 10 || $0 == 13 })
                if canBinarySearch {
                    var maxSteps = Int(ceil(startHeadingSize - floorSize))
                    while startHeadingSize - Double(maxSteps) > floorSize { maxSteps += 1 }
                    while maxSteps > 1, startHeadingSize - Double(maxSteps - 1) <= floorSize { maxSteps -= 1 }
                    if maxSteps > 2 {
                        hs.sizePt = floorSize
                        let minH = engine.measuredHeight(item.heading, style: hs, width: width)
                        if minH + dh <= available {
                            var bestSize = floorSize
                            var bestHeight = minH
                            var low = 1
                            var high = maxSteps - 1
                            while low <= high {
                                try Task.checkCancellation()
                                let mid = (low + high) / 2
                                let candidateSize = max(floorSize, startHeadingSize - Double(mid))
                                hs.sizePt = candidateSize
                                let candidateH = engine.measuredHeight(item.heading, style: hs, width: width)
                                if candidateH + dh <= available {
                                    bestSize = candidateSize
                                    bestHeight = candidateH
                                    high = mid - 1
                                } else {
                                    low = mid + 1
                                }
                            }
                            hs.sizePt = bestSize
                            hh = bestHeight
                        } else {
                            hh = minH
                        }
                    } else {
                        while hh + dh > available && hs.sizePt > floorSize {
                            try Task.checkCancellation()
                            hs.sizePt = max(floorSize, hs.sizePt - 1)
                            hh = engine.measuredHeight(item.heading, style: hs, width: width)
                        }
                    }
                } else {
                    while hh + dh > available && hs.sizePt > floorSize {
                        try Task.checkCancellation()
                        hs.sizePt = max(floorSize, hs.sizePt - 1)
                        hh = engine.measuredHeight(item.heading, style: hs, width: width)
                    }
                }
            }
            guard hh + dh <= available else { throw LayoutError.cannotFit("Structured item ‘\(item.heading)’ needs a roomier template layout.") }
            typography.append((hs.sizePt, hh, dh))
        }
        return PreflightPlan(typography: typography, cells: cells, availableRegion: availableRegion, loopSpace: loopSpace)
    }

    /// - Parameter cycleReturnLabel: Caption under a `.cycle` diagram's return path.
    ///   Defaults to the historical English "Repeat cycle"; pass a localized string,
    ///   or `nil`/empty to omit the caption. The caption is measured before the slide
    ///   is touched and must fit on one line across the region (its 22-pt scaled
    ///   band), or `LayoutError.cannotFit` is thrown; `validate` applies the same check.
    ///   Omitting it does not reclaim that band: the return-path space below the
    ///   cells stays reserved, so cell frames are identical with or without a
    ///   caption. A "↑" return arrow is drawn only when the serpentine's last cell
    ///   sits in the first cell's column below it (4, 6, 7 or 12 items); other
    ///   counts draw no return arrow, with or without a caption.
    @discardableResult
    public static func compose(kind: StructuredKind, items: [StructuredItem], in region: Rect,
                               on slide: Slide, style: DeckStyle, engine: TemplateLayoutEngine,
                               cycleReturnLabel: String? = "Repeat cycle") throws -> Shape {
        let scale = engine.objectScale
        let planned = try preflight(kind: kind, items: items, in: region, style: style, engine: engine,
                                    cycleReturnLabel: cycleReturnLabel)
        let typography = planned.typography
        let rows = Set(planned.cells.map(\.y)).count
        let rowHeight = max(64 * scale, typography.map { $0.1 + $0.2 + 24 * scale }.max() ?? 64 * scale)
        let gapEMU = EMU.points(16 * scale).rawValue
        let availableHeightEMU = planned.availableRegion.height.rawValue
        let compactHeightEMU: EMU
        if rowHeight.isFinite, rowHeight < planned.availableRegion.height.points {
            let rowHeightEMU = Int(ceil(rowHeight * Double(EMU.perPoint)))
            let (rowsHeight, rowsOverflow) = rowHeightEMU.multipliedReportingOverflow(by: rows)
            let totalGapY = (rows - 1) * gapEMU
            let (desiredRaw, addOverflow) = rowsHeight.addingReportingOverflow(totalGapY)
            if !rowsOverflow, !addOverflow, desiredRaw < availableHeightEMU {
                compactHeightEMU = EMU(desiredRaw)
            } else {
                compactHeightEMU = planned.availableRegion.height
            }
        } else {
            compactHeightEMU = planned.availableRegion.height
        }
        let yOffset = EMU((availableHeightEMU - compactHeightEMU.rawValue) / 2)
        let compact = Rect(x: region.x, y: region.y + yOffset, width: region.width, height: compactHeightEMU)
        let cells: [Rect]
        if compact == planned.availableRegion {
            cells = planned.cells
        } else {
            cells = try frames(kind: kind, count: items.count, in: compact, scale: scale)
        }
        let boundary = try slide.shapes.addShape(.rectangle, frame: region, fill: .none)
        for (i, pair) in zip(items, cells).enumerated() {
            let (item, cell) = pair, (size, hh, dh) = typography[i]
            let fill = style.background
            _ = try slide.shapes.addShape(.rectangle, frame: cell, fill: .solid(fill),
                                          line: Line(color: style.accent(1).lighten(0.6), width: .points(0.5 * scale)))
            let stripe = Rect(x: cell.x, y: cell.y, width: .points(3 * scale), height: cell.height)
            _ = try slide.shapes.addShape(.rectangle, frame: stripe, fill: .solid(style.accent(1)))
            let headingRole: TypeRole = kind == .metrics ? .stat : .heading
            var local = style
            local.type = local.type.overriding(headingRole) { $0.sizePt = size; $0.lineHeight = 1.05 }
                .overriding(.body) { $0.sizePt = 18 * scale; $0.lineHeight = 1.1 }
            let head = Rect(x: cell.x + .points(12 * scale), y: cell.y + .points(12 * scale), width: cell.width - .points(24 * scale), height: .points(hh))
            let headShape = try slide.shapes.addText(item.heading, in: head, role: headingRole, style: local)
            headShape.textFrame?.setMargins(left: .zero, top: .zero, right: .zero, bottom: .zero)
            if dh > 0 {
                let detail = Rect(x: head.x, y: head.maxY + .points(10 * scale), width: head.width, height: .points(dh - 10 * scale))
                let detailShape = try slide.shapes.addText(item.detail, in: detail, role: .body, style: local)
                detailShape.textFrame?.setMargins(left: .zero, top: .zero, right: .zero, bottom: .zero)
            }
            if [.process, .timeline, .cycle].contains(kind), i + 1 < cells.count {
                let next = cells[(i + 1) % cells.count]
                let arrow = next.y == cell.y ? (next.x > cell.x ? "→" : "←") : (next.y > cell.y ? "↓" : "↑")
                let x = next.y == cell.y ? min(cell.maxX.points, next.maxX.points) : cell.x.points + cell.width.points / 2 - 8 * scale
                let y = next.y == cell.y ? cell.y.points + cell.height.points / 2 - 12 * scale : min(cell.maxY.points, next.maxY.points)
                let box = Rect(x: .points(x), y: .points(y), width: .points(16 * scale), height: .points(next.y == cell.y ? 24 * scale : 16 * scale))
                var arrows = style; arrows.type = arrows.type.overriding(.body) { $0.sizePt = 12 * scale; $0.lineHeight = 1 }
                let arrowShape = try slide.shapes.addText(arrow, in: box, role: .body, style: arrows, align: .center)
                arrowShape.textFrame?.setMargins(left: .zero, top: .zero, right: .zero, bottom: .zero)
            }
        }
        if kind == .cycle, let first = cells.first, let last = cells.last, cells.count > 1,
           first.x == last.x, first.y < last.y {
            var arrows = style
            arrows.type = arrows.type.overriding(.body) { $0.sizePt = 12 * scale; $0.lineHeight = 1 }
            let loopArrow = try slide.shapes.addText("↑", in: Rect(x: first.x + first.width / 2 - .points(8 * scale),
                y: first.maxY, width: .points(16 * scale), height: .points(16 * scale)), role: .body, style: arrows, align: .center)
            loopArrow.textFrame?.setMargins(left: .zero, top: .zero, right: .zero, bottom: .zero)
        }
        if kind == .cycle, let label = cycleReturnLabel, !label.isEmpty {
            let local = cycleCaptionStyle(style, scale: scale)
            let labelGap = EMU.points(cycleCaptionGap * scale)
            let labelHeight = max(.zero, planned.loopSpace - labelGap)
            let labelShape = try slide.shapes.addText(label,
                in: Rect(x: compact.x, y: compact.maxY + labelGap, width: compact.width, height: labelHeight),
                role: .body, style: local, align: .center)
            labelShape.textFrame?.setMargins(left: .zero, top: .zero, right: .zero, bottom: .zero)
        }
        return boundary
    }
}
