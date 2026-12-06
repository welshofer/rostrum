import Foundation
import Rostrum
import RostrumLayout

/// Keep a citation with its content when an unused band can hold it. Imported
/// templates and measured table captions retain their own placement rules.
enum AuthoredSourcePlacement {
    @discardableResult
    static func add(_ text: String, to slide: Slide, in deck: Presentation,
                    fitter: AuthoredLayoutEngine, reserved: [Rect] = []) throws -> Shape {
        let source = try deck.addSource(text, to: slide)
        do {
            guard let sourceID = source.shapeID else {
                throw LayoutError.cannotFit("The source shape has no identifier.")
            }
            do {
                try fitter.fitText(in: slide, only: [sourceID])
                return source
            } catch is LayoutError {
                // Try a separate full-width band above the running furniture.
                // Use complete object frames, not estimated ink bounds: empty
                // space inside a chart, image or text frame is still occupied.
            }
            try Task.checkCancellation()
            let margin = deck.style.margin
            let left = deck.bounds.minX + margin, right = deck.bounds.maxX - margin
            let bottom = deck.bounds.maxY - .inches(0.55) - .points(6)
            var top = deck.bounds.minY + margin
            let occupied = slide.shapes.all.filter { $0.shapeID != sourceID }
                .compactMap { slide.effectiveFrame(of: $0) } + reserved
            for frame in occupied where frame.maxX > left && frame.minX < right && frame.minY < bottom {
                top = max(top, frame.maxY + .points(8))
            }
            let height = min(EMU.points(72), bottom - top)
            guard height >= .points(24), right > left else {
                throw LayoutError.cannotFit("The source has no unused readable band on this slide.")
            }
            source.frame = Rect(x: left, y: bottom - height, width: right - left, height: height)
            // Do not carry the narrow footer's 8–10pt fitting into a roomier
            // caption. Preserve its actual family, color and run content, and
            // step down toward 8pt only if the preferred caption size overflows.
            let rawCaption = deck.style.type(.caption).sizePt
            let preferred = rawCaption.isFinite ? min(14.0, max(10.0, rawCaption)) : 10.0
            var candidateSizes = [preferred]
            var step = preferred.rounded(.down)
            if step == preferred { step -= 1 }
            while step >= 8 {
                candidateSizes.append(step)
                step -= 1
            }
            if candidateSizes.last != 8 { candidateSizes.append(8) }
            var lastError: LayoutError?
            for size in candidateSizes {
                try Task.checkCancellation()
                for paragraph in source.textFrame?.paragraphs ?? [] {
                    for run in paragraph.runs { run.fontSize = size }
                }
                do {
                    try fitter.fitText(in: slide, only: [sourceID])
                    return source
                } catch let error as LayoutError {
                    lastError = error
                }
            }
            throw lastError ?? LayoutError.cannotFit("The source has no unused readable band on this slide.")
        } catch {
            if let sourceID = source.shapeID,
               let tree = try? slide.part.dom().firstChild(named: "p:cSld")?.firstChild(named: "p:spTree") {
                tree.children.removeAll { node in
                    if case .element(let element) = node {
                        return element.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:cNvPr")?[attribute: "id"] == String(sourceID)
                    }
                    return false
                }
                slide.part.markDirty()
            }
            throw error
        }
    }
}
