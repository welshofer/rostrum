import Rostrum
import RostrumLayout

enum PanelRendering {
    static func content(_ slide: IRSlide) -> (PanelKind, [StructuredItem])? {
        guard let kind = PanelKind(rawValue: slide.layout) else { return nil }
        return (kind, (slide.body?.panels ?? []).map { StructuredItem($0.heading, detail: $0.detail) })
    }

    static func build(_ input: IRSlide, in deck: Presentation) throws -> Slide {
        guard let content = content(input) else { throw LayoutError.cannotFit("Unknown panel layout") }
        // The ordinary header builder owns title/eyebrow/lead geometry. Its empty
        // body supplies the same content region used by existing authored slides.
        let slideIndex = deck.slides.count
        let slide = try deck.bulletSlide(input.title ?? "", [], kicker: input.body?.kicker, lead: input.body?.lead)
        do {
            guard let body = slide.shapes.all.last, let frame = slide.effectiveFrame(of: body) else {
                throw LayoutError.cannotFit("The panel slide has no content region")
            }
            if let bodyID = body.shapeID,
               let tree = try slide.part.dom().firstChild(named: "p:cSld")?.firstChild(named: "p:spTree") {
                tree.children.removeAll { node in
                    if case .element(let element) = node {
                        return element.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:cNvPr")?[attribute: "id"] == String(bodyID)
                    }
                    return false
                }
                slide.part.markDirty()
            }
            let bottom = min(frame.maxY, deck.bounds.maxY - .inches(0.65))
            guard bottom > frame.y else {
                throw LayoutError.cannotFit("The panel slide has no content region")
            }
            let region = Rect(x: frame.x, y: frame.y, width: frame.width, height: bottom - frame.y)
            _ = try PanelLayout.compose(kind: content.0, items: content.1, in: region, on: slide,
                style: deck.style, engine: TemplateLayoutEngine(presentation: deck, measure: TemplateRendering.measurer))
            return slide
        } catch {
            try? deck.slides.remove(at: slideIndex)
            throw error
        }
    }
}
