import RostrumLayout

/// A drawing is a presentation choice, not a limit on accepted source content.
/// Called only after the original arrangement fails its real fit check.
enum PanelPagination {
    struct Block {
        var heading: String?
        var text: String
        var visibleText: String {
            guard let heading, !heading.isEmpty else { return text }
            return text.isEmpty ? heading : heading + "\n" + text
        }
    }

    /// What a layout that cannot continue on another slide says, in reading
    /// order. Nil for the layouts that can, and for charts and tables.
    static func blocks(_ slide: IRSlide) -> [Block]? {
        let body = slide.body ?? Body()
        func lines(_ texts: String?...) -> [Block] {
            texts.compactMap { $0 }.filter { !$0.isEmpty }.map { Block(text: $0) }
        }
        let bullets = (body.bullets ?? []).flatMap { [$0.text] + ($0.subBullets ?? []).map { "– \($0)" } }.map { Block(text: $0) }
        let blocks: [Block]
        switch slide.kind {
        case .cards, .threeColumn, .numberedSteps:
            return (body.panels ?? []).enumerated().map { index, panel in
                // Text continuations retain the source step number; rebuilding a
                // shorter numberedSteps slide would silently restart its badges.
                let heading = slide.kind == .numberedSteps ? "\(index + 1). \(panel.heading)" : panel.heading
                return Block(heading: heading, text: panel.detail)
            }
        case .timeline: blocks = (body.milestones ?? []).map { Block(heading: $0.label, text: $0.detail) }
        case .quadrant:
            // The axes first and together: alone at the end they say nothing.
            let axes = [body.xAxis, body.yAxis].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " × ")
            let corners = (body.quadrants ?? []).map { Block(heading: $0.heading, text: $0.detail) }
            blocks = corners.isEmpty ? [] : lines(axes) + corners
        case .diagram:
            let numbered = body.diagram?.kind.lowercased() != "pyramid"
            blocks = (body.diagram?.items ?? []).enumerated().map { Block(text: numbered ? "\($0 + 1). \($1)" : $1) }
        case .bands: blocks = (body.items ?? []).map { Block(text: $0) }
        case .metrics: blocks = (body.stats ?? []).map { Block(heading: $0.value, text: $0.label) }
        case .bigNumber: blocks = [Block(heading: body.value, text: body.label ?? "")].filter { !$0.visibleText.isEmpty }
        case .callout: return lines(body.band) + bullets
        case .statement: blocks = lines(body.claim, body.lead, body.subtitle)
        case .quote: blocks = lines(body.quote.map { "“\($0)”" }, body.attribution.map { "— \($0)" })
        case .title: blocks = lines(body.subtitle)
        case .closing: blocks = lines(body.callToAction, body.contact)
        case .sectionHeader: return (body.items ?? []).filter { !$0.isEmpty }.map { Block(text: $0) } + bullets
        case .agenda, .bullets, .imageLeft, .imageRight, .twoColumn, .comparison, .chart, .table, .unknown: return nil
        }
        return blocks.isEmpty ? bullets : blocks
    }

    static func reflow(_ original: IRSlide,
                       isolation: isolated (any Actor)? = #isolation,
                       fits: (IRSlide) throws -> Bool) throws -> [IRSlide] {
        try Task.checkCancellation()
        let panels = original.body?.panels ?? []
        // Four cards can often retain their visual treatment in two taller rows
        // on separate slides. Validate both before committing to that choice.
        if original.kind == .cards, panels.count == 4 {
            var first = original, second = original
            first.body?.panels = Array(panels.prefix(2))
            second.body?.panels = Array(panels.suffix(2))
            if try fits(first), try fits(second) {
                try Task.checkCancellation()
                return [first, second]
            }
        }

        var base = original
        base.layout = "bullets"
        // Release the fixed caption/header area as well. A long lead or source
        // must be allowed to flow, rather than shrinking every continuation.
        base.body = Body()
        func candidate(_ blocks: [Block]) -> IRSlide {
            var page = base
            page.body?.bullets = blocks.map { Bullet(text: $0.visibleText) }
            return page
        }
        // A statement's lead follows its claim instead of introducing it.
        var blocks = [original.body?.kicker, original.kind == .statement ? nil : original.body?.lead]
            .compactMap { $0 }.filter { !$0.isEmpty }.map { Block(text: $0) }
        blocks += Self.blocks(original) ?? []
        if let source = original.body?.source, !source.isEmpty { blocks.append(Block(text: source)) }
        // A long title alone still needs the roomier header of a text slide.
        if blocks.isEmpty, try fits(candidate([])) { return [candidate([])] }
        var pieces: [Block] = []
        for block in blocks {
            // Repeat a panel's heading with each piece of its detail. Never
            // orphan a heading or change the exact Unicode/whitespace payload.
            do {
                let chunks = try MeasuredPaginator.text(block.text) { text in
                    try fits(candidate([Block(heading: block.heading, text: text)]))
                }
                guard !chunks.isEmpty else {
                    throw LayoutError.cannotFit("A heading exceeds the readable page area.")
                }
                pieces += chunks.map { Block(heading: block.heading, text: $0) }
            } catch is LayoutError where block.heading?.isEmpty == false {
                // Too long to be repeated, the heading continues like other words.
                pieces += try MeasuredPaginator.text(block.visibleText) { try fits(candidate([Block(text: $0)])) }.map { Block(text: $0) }
            }
        }
        let pages = try MeasuredPaginator.pages(pieces) { try fits(candidate($0)) }.map(candidate)
        guard !pages.isEmpty else { throw LayoutError.cannotFit("The slide has no content to reflow.") }
        return pages
    }
}
