import Foundation
import Rostrum

/// Headed cards, open columns, or ordered rows. These compositions keep text
/// editable and use caller typography; they never truncate or silently shrink.
public enum PanelKind: String, Sendable, CaseIterable { case cards, threeColumn, numberedSteps }

public enum PanelLayout {
    public static func frames(kind: PanelKind, count: Int, in region: Rect, scale: Double = 1) throws -> [Rect] {
        let allowed = kind == .threeColumn ? 3...3 : 2...4
        guard allowed.contains(count), scale.isFinite, scale > 0,
              region.width > .zero, region.height > .zero else {
            throw LayoutError.cannotFit("\(kind.rawValue) needs \(allowed.lowerBound)–\(allowed.upperBound) panels and a positive region.")
        }
        let maxSafePoints = Double(Int.max / EMU.perPoint / 16)
        let gap = 18.0 * scale
        guard gap.isFinite, gap < maxSafePoints, 96.0 * scale < maxSafePoints else {
            throw LayoutError.cannotFit("The content region is too small for readable panels.")
        }
        let columns = kind == .threeColumn ? 3 : (kind == .numberedSteps ? 1 : 2)
        let rows = (count + columns - 1) / columns
        let gapEMU = EMU.points(gap).rawValue
        let totalGapX = (columns - 1) * gapEMU
        let totalGapY = (rows - 1) * gapEMU
        guard region.width.rawValue > totalGapX, region.height.rawValue > totalGapY else {
            throw LayoutError.cannotFit("The content region is too small for readable panels.")
        }
        let cellWidth = (region.width.rawValue - totalGapX) / columns
        let cellHeight = (region.height.rawValue - totalGapY) / rows
        guard cellWidth > 0, cellHeight > 0,
              EMU(cellWidth).points >= 96 * scale, EMU(cellHeight).points >= 48 * scale else {
            throw LayoutError.cannotFit("The content region is too small for readable panels.")
        }
        return (0..<count).map { index in
            let column = index % columns
            let row = index / columns
            let xOffset = column == 0 ? 0 : column * (cellWidth + gapEMU)
            let yOffset = row == 0 ? 0 : row * (cellHeight + gapEMU)
            return Rect(x: region.x + EMU(xOffset),
                        y: region.y + EMU(yOffset),
                        width: EMU(cellWidth), height: EMU(cellHeight))
        }
    }

    private struct TextPlan {
        let cell: Rect
        let heading: Rect
        let detail: Rect
    }
    private static func typography(_ style: DeckStyle, scale: Double) -> DeckStyle {
        var result = style
        result.type = result.type.overriding(.heading) { $0.sizePt = 22 * scale; $0.lineHeight = 1.1 }
            .overriding(.body) { $0.sizePt = 18 * scale; $0.lineHeight = 1.1 }
        return result
    }
    private static func plan(kind: PanelKind, items: [StructuredItem], in region: Rect,
                             style: DeckStyle, engine: TemplateLayoutEngine) throws -> (plans: [TextPlan], local: DeckStyle, scale: Double) {
        let scale = engine.objectScale, inset = (kind == .numberedSteps ? 8.0 : 12.0) * scale
        let local = typography(style, scale: scale)
        let headingStyle = local.type(.heading)
        let bodyStyle = local.type(.body)
        let cells = try frames(kind: kind, count: items.count, in: region, scale: scale)
        let plans = try zip(items, cells).map { item, cell -> TextPlan in
            try Task.checkCancellation()
            let numberSpace = kind == .numberedSteps ? 44 * scale : 0
            let width = cell.width.points - 2 * inset - numberSpace
            let sideBySide = kind == .numberedSteps && !item.detail.isEmpty
            let headingWidth = sideBySide ? width * 0.30 : width
            let detailWidth = sideBySide ? width - headingWidth - 16 * scale : width
            guard !item.heading.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  width > 0, headingWidth > 0, (item.detail.isEmpty || detailWidth > 0) else {
                let available = cell.height.points - 2 * inset
                throw LayoutError.cannotFit("\(kind.rawValue) panel ‘\(item.heading.prefix(80))’ needs more width; the frame allows \(available.rounded(.down)) pt. Choose a roomier layout or less content.")
            }
            let hh = engine.measuredHeight(item.heading, style: headingStyle, width: headingWidth)
            let dh = item.detail.isEmpty ? 0 : engine.measuredHeight(item.detail, style: bodyStyle, width: detailWidth)
            let gap = dh > 0 ? 8 * scale : 0
            let needed = sideBySide ? max(hh, dh) : hh + gap + dh
            guard hh.isFinite, dh.isFinite, needed <= cell.height.points - 2 * inset else {
                let available = cell.height.points - 2 * inset
                throw LayoutError.cannotFit("\(kind.rawValue) panel ‘\(item.heading.prefix(80))’ needs \(needed.rounded(.up)) pt of height; the frame allows \(available.rounded(.down)) pt. Choose a roomier layout or less content.")
            }
            let heading = Rect(x: cell.x + .points(inset + numberSpace),
                y: cell.y + .points(kind == .numberedSteps ? (cell.height.points - hh) / 2 : inset),
                width: .points(headingWidth), height: .points(hh))
            let detail = Rect(x: sideBySide ? heading.maxX + .points(16 * scale) : heading.x,
                y: sideBySide ? cell.y + .points((cell.height.points - dh) / 2) : heading.maxY + .points(gap),
                width: .points(detailWidth), height: .points(dh))
            return TextPlan(cell: cell, heading: heading, detail: detail)
        }
        return (plans, local, scale)
    }

    public static func validate(kind: PanelKind, items: [StructuredItem], in region: Rect,
                                style: DeckStyle, engine: TemplateLayoutEngine) throws {
        _ = try plan(kind: kind, items: items, in: region, style: style, engine: engine)
    }

    @discardableResult
    public static func compose(kind: PanelKind, items: [StructuredItem], in region: Rect,
                               on slide: Slide, style: DeckStyle, engine: TemplateLayoutEngine) throws -> Shape {
        // Complete preflight before writing even the boundary shape.
        let (plans, local, scale) = try plan(kind: kind, items: items, in: region, style: style, engine: engine)
        let boundary = try slide.shapes.addShape(.rectangle, frame: region, fill: .none)
        for (index, pair) in zip(items, plans).enumerated() {
            let (item, plan) = pair, accent = style.accent(index + 1)
            if kind == .cards {
                _ = try slide.shapes.addShape(.rectangle, frame: plan.cell,
                    fill: .solid(style.background), line: Line(color: accent.lighten(0.6), width: .points(scale)))
            }
            if kind == .numberedSteps {
                let badge = Rect(x: plan.cell.x + .points(10 * scale), y: plan.cell.y + (plan.cell.height - .points(32 * scale)) / 2,
                    width: .points(32 * scale), height: .points(32 * scale))
                _ = try slide.shapes.addShape(.ellipse, frame: badge, fill: .solid(accent))
                let badgeShape = try slide.shapes.addText(String(index + 1), in: badge, role: .body, style: local,
                    color: Color.bestTextColor(on: accent), align: .center, anchor: .middle)
                badgeShape.textFrame?.setMargins(left: .zero, top: .zero, right: .zero, bottom: .zero)
            } else {
                let rule = Rect(x: plan.cell.x, y: plan.cell.y, width: plan.cell.width, height: .points(3 * scale))
                _ = try slide.shapes.addShape(.rectangle, frame: rule, fill: .solid(accent))
            }
            let headingShape = try slide.shapes.addText(item.heading, in: plan.heading, role: .heading, style: local, anchor: .top)
            headingShape.textFrame?.setMargins(left: .zero, top: .zero, right: .zero, bottom: .zero)
            if !item.detail.isEmpty {
                let detailShape = try slide.shapes.addText(item.detail, in: plan.detail, role: .body, style: local, anchor: .top)
                detailShape.textFrame?.setMargins(left: .zero, top: .zero, right: .zero, bottom: .zero)
            }
        }
        return boundary
    }
}
