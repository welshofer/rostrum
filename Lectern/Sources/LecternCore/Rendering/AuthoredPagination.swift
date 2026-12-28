import Foundation
import RostrumLayout

/// Reflow accepted content without asking a model to summarize or rewrite it.
/// The fit callback uses the production builder and its actual font measurement.
enum AuthoredPagination {
    struct Result {
        var deck: DeckIR
        var images: [String: Data]
        var warnings: [String]
        /// Lines that fixed layouts had no room for.
        var omitted: [String] = []
    }

    static func prepare(_ input: DeckIR, images: [String: Data],
                        isolation: isolated (any Actor)? = #isolation,
                        usage: ((IRSlide, Bool) throws -> Double?)? = nil,
                        fits: (IRSlide, Bool) throws -> Bool) throws -> Result {
        var result = Result(deck: input, images: images, warnings: [])
        result.deck.slides = []
        var usedIDs = Set(input.slides.map(\.id)), additions: [String: [String]] = [:]
        for original in input.slides {
            try Task.checkCancellation()
            let panel = PanelRendering.content(original) != nil
            // A timeline or a big number cannot continue on another slide. One
            // that is too full must not cost the user the whole deck.
            let drawn = PanelPagination.blocks(original) != nil
            let supported = drawn || [.bullets, .imageLeft, .imageRight, .agenda, .twoColumn, .comparison].contains(original.kind)
            // A picture this layout does not show must not appear once it flows.
            // Panels have always taken theirs along.
            let hasImage = images[original.id] != nil && (panel || original.kind.imagePlacement != .none)
            guard supported || original.kind == .chart, try !fits(original, hasImage) else {
                result.deck.slides.append(original); continue
            }
            if let drawing = try makingRoom(on: original, omitted: &result.omitted, fits: { try fits($0, hasImage) }) {
                result.deck.slides.append(drawing); continue
            }
            if !hasImage { result.images[original.id] = nil }
            var base = original
            // A tall standfirst becomes ordinary visible content on overflow.
            // Its words remain intact and can flow with the other paragraphs.
            let lines = [base.body?.lead].compactMap { $0 }.filter { !$0.isEmpty }
            base.body?.lead = nil
            /// Two columns that continue together, with `lead` above both on the first page.
            func columns(_ base: IRSlide, under lead: String? = nil) throws -> [IRSlide] {
                let left = original.body?.left ?? Column(heading: "", bullets: [])
                let right = original.body?.right ?? Column(heading: "", bullets: [])
                // Keep each column's heading attached to its content; the IR
                // does not assert a row-by-row correspondence between columns.
                struct Piece { var bullet: Int; var text: String }
                struct Pair { var left: Piece?; var right: Piece? }
                /// Pieces of one bullet that share a page are one bullet again.
                func bullets(_ pieces: [Piece]) -> [String] {
                    pieces.reduce(into: [Piece]()) { joined, piece in
                        if joined.last?.bullet == piece.bullet { joined[joined.count - 1].text += piece.text } else { joined.append(piece) }
                    }.map(\.text)
                }
                func candidate(_ pairs: [Pair], continuation: Bool = false, isFirst: Bool = false) -> IRSlide {
                    var page = base
                    page.body?.lead = isFirst ? lead : nil
                    let lhs = bullets(pairs.compactMap(\.left)), rhs = bullets(pairs.compactMap(\.right))
                    if continuation, lhs.isEmpty != rhs.isEmpty {
                        // The other column has finished. Keep the active heading
                        // with its words and release the unused half of the slide.
                        page.layout = "bullets"
                        page.body?.lead = lhs.isEmpty ? right.heading : left.heading
                        page.body?.bullets = (lhs.isEmpty ? rhs : lhs).map { Bullet(text: $0) }
                        page.body?.left = nil; page.body?.right = nil
                    } else {
                        page.body?.left = Column(heading: left.heading, bullets: lhs)
                        page.body?.right = Column(heading: right.heading, bullets: rhs)
                    }
                    return page
                }
                func pieces(_ column: [String], _ pair: (Piece) -> Pair) throws -> [Piece] {
                    try column.enumerated().flatMap { index, text in
                        try MeasuredPaginator.text(text) { try fits(candidate([pair(Piece(bullet: index, text: $0))]), false) }
                            .map { Piece(bullet: index, text: $0) }
                    }
                }
                let leftPieces = try pieces(left.bullets) { Pair(left: $0) }
                let rightPieces = try pieces(right.bullets) { Pair(right: $0) }
                let pairs = (0..<max(leftPieces.count, rightPieces.count)).map {
                    Pair(left: $0 < leftPieces.count ? leftPieces[$0] : nil,
                         right: $0 < rightPieces.count ? rightPieces[$0] : nil)
                }
                // Headings alone are still content.
                if pairs.isEmpty, try fits(candidate([], isFirst: true), false) { return [candidate([], isFirst: true)] }
                var partitions = try MeasuredPaginator.pages(Array(pairs.enumerated())) {
                    try fits(candidate($0.map(\.element), isFirst: $0.first?.offset == 0), false)
                }.map { $0.map(\.element) }
                var useContinuation = false
                if let tail = partitions.indices.dropFirst().first(where: { index in
                    partitions[index].allSatisfy { $0.left == nil } || partitions[index].allSatisfy { $0.right == nil }
                }) {
                    let remaining = partitions[tail...].flatMap { $0 }
                    do {
                        let reflowed = try MeasuredPaginator.pages(remaining) {
                            try fits(candidate($0, continuation: true), false)
                        }
                        partitions.replaceSubrange(tail..., with: reflowed)
                        useContinuation = true
                    } catch is LayoutError {
                        // Keep the already-validated two-column partitions when single-column conversion cannot fit.
                    }
                }
                try balanceTail(&partitions, usage: usage.map { measure in
                    { values, index in try measure(candidate(values, continuation: useContinuation && index > 0, isFirst: index == 0), false) }
                })
                guard !partitions.isEmpty else { throw LayoutError.cannotFit("The column headings need a roomier layout.") }
                return partitions.enumerated().map { candidate($0.element, continuation: useContinuation && $0.offset > 0, isFirst: $0.offset == 0) }
            }
            /// `lines` are the kicker and the lead that lost their place around the title.
            func flow(_ base: IRSlide, _ lines: [String]) throws -> [IRSlide] {
                if original.kind == .comparison || original.kind == .twoColumn {
                    guard !lines.isEmpty else { return try columns(base) }
                    // The lead speaks for both columns, so it never joins one of
                    // them. It stays above them on the first page or, without room
                    // for that, comes first on a page of its own.
                    if lines.count == 1, let lead = original.body?.lead, lines[0] == lead {
                        do { return try columns(base, under: lead) } catch is LayoutError {}
                    }
                    func introduction(_ values: [String]) -> IRSlide {
                        var page = base
                        page.layout = "bullets"
                        page.body?.left = nil; page.body?.right = nil
                        page.body?.bullets = values.map { Bullet(text: $0) }
                        return page
                    }
                    let pieces = try lines.flatMap { value in try MeasuredPaginator.text(value) { try fits(introduction([$0]), false) } }
                    return try MeasuredPaginator.pages(pieces) { try fits(introduction($0), false) }.map(introduction) + columns(base)
                }
                var lines = lines
                if original.kind == .agenda { lines += original.body?.items ?? [] }
                else {
                    lines += (original.body?.bullets ?? []).flatMap { [$0.text] + ($0.subBullets ?? []).map { "– \($0)" } }
                }
                func candidate(_ values: [String]) -> IRSlide {
                    var page = base
                    if original.kind == .agenda { page.body?.items = values }
                    else { page.body?.bullets = values.map { Bullet(text: $0) } }
                    return page
                }
                let pieces = try lines.flatMap { value in
                    try MeasuredPaginator.text(value) { try fits(candidate([$0]), hasImage) }
                }
                var partitions = try MeasuredPaginator.pages(pieces) { try fits(candidate($0), hasImage) }
                try balanceTail(&partitions, usage: usage.map { measure in
                    { values, _ in try measure(candidate(values), hasImage) }
                })
                return partitions.map(candidate)
            }
            var pages: [IRSlide]
            do {
                if drawn {
                    pages = try PanelPagination.reflow(original) { try fits($0, hasImage) }
                } else if original.kind == .chart {
                    // Only its headline can leave a chart no height. Then the words
                    // come first, on their own, and the chart gets the next slide.
                    let words = IRSlide(id: original.id, sectionId: original.sectionId, layout: "statement",
                        body: Body(kicker: original.body?.kicker, claim: original.title, lead: original.body?.lead), notes: original.notes)
                    base.title = nil; base.body?.kicker = nil
                    guard try fits(base, false) else { throw LayoutError.cannotFit("The chart needs a roomier layout.") }
                    pages = try PanelPagination.reflow(words) { try fits($0, false) } + [base]
                } else {
                    do { pages = try flow(base, lines) }
                    catch let error as LayoutError {
                        // The kicker is repeated on every page, and takes a row from
                        // each. Where that is the row the content needs, it joins the
                        // words instead.
                        guard let kicker = base.body?.kicker, !kicker.isEmpty else { throw error }
                        base.body?.kicker = nil
                        pages = try flow(base, [kicker] + lines)
                    }
                }
                guard !pages.isEmpty else { throw LayoutError.cannotFit("The slide header or source needs a roomier layout.") }
            } catch let error as LayoutError {
                // Not with everything on it. Without the lines around its title,
                // unless its layout is made of them, the slide still gets its
                // chance: a drawing smaller than it should be, or without its last
                // items, and rows or columns on as many slides as they need.
                let columns = [.twoColumn, .comparison].contains(original.kind)
                guard original.kind == .chart || original.kind == .agenda || columns || drawn && !panel else { throw error }
                var bare = original
                if ![.statement, .callout].contains(original.kind) {
                    let kicker = original.kind == .sectionHeader ? nil : written(original.body?.kicker)
                    let lead = columns ? nil : written(original.body?.lead)
                    if kicker != nil { bare.body?.kicker = nil }
                    if lead != nil { bare.body?.lead = nil }
                    DeckRenderer.noteNoRoom(on: original, kicker: kicker, summary: lead, into: &result.omitted)
                }
                if try drawn || original.kind == .chart || fits(bare, hasImage) {
                    result.images[original.id] = images[original.id]
                    result.deck.slides.append(bare); continue
                }
                base = bare; base.body?.lead = nil
                pages = try flow(base, columns ? lines : [])
                guard !pages.isEmpty else { throw error }
            }
            for index in pages.indices {
                if index > 0 {
                    var id = original.id + "-continued-\(index + 1)"
                    while usedIDs.contains(id) { id += "-next" }
                    usedIDs.insert(id); pages[index].id = id
                    additions[original.id, default: []].append(id)
                    result.images[id] = hasImage ? images[original.id] : nil
                }
                // Keep the exact measured headline: appending text to it could
                // consume another line and invalidate the successful fit.
                result.deck.slides.append(pages[index])
            }
            let name = original.title ?? "Slide"
            if panel {
                result.warnings.append("\(name): crowded panels were reflowed across \(pages.count) slides to keep all text readable.")
            } else if drawn {
                result.warnings.append("\(name): too much text for its design, so it is shown as text on \(pages.count == 1 ? "one slide" : "\(pages.count) slides").")
            } else {
                result.warnings.append("\(name): content flows across \(pages.count) slides to keep it readable.")
            }
        }
        result.deck.sections = input.sections?.map { section in
            var section = section
            section.slideIds = section.slideIds.flatMap { [$0] + (additions[$0] ?? []) }
            return section
        }
        return result
    }

    private static func written(_ text: String?) -> String? { text.flatMap(DeckRenderer.written) }

    /// The lines around a title take height from the drawing below it. When the
    /// drawing fits without one or both it is worth more, so it stays and they
    /// are reported word for word. Nil when that is not enough either: then
    /// everything flows as text and nothing is left out.
    private static func makingRoom(on original: IRSlide, omitted: inout [String],
                                   fits: (IRSlide) throws -> Bool) throws -> IRSlide? {
        guard [.chart, .metrics, .bands, .diagram, .timeline, .quadrant].contains(original.kind) else { return nil }
        let kicker = written(original.body?.kicker), lead = written(original.body?.lead)
        // The shorter line first, because it says less.
        for (dropsKicker, dropsLead) in [(true, false), (false, true), (true, true)] {
            guard !dropsKicker || kicker != nil, !dropsLead || lead != nil else { continue }
            var slide = original
            if dropsKicker { slide.body?.kicker = nil }
            if dropsLead { slide.body?.lead = nil }
            guard try fits(slide) else { continue }
            DeckRenderer.noteNoRoom(on: original, kicker: dropsKicker ? kicker : nil, summary: dropsLead ? lead : nil, into: &omitted)
            return slide
        }
        return nil
    }

    /// Adjust only the last boundary, only for a sparse final page, and only
    /// after measuring both resulting pages. No global search or retained cache.
    private static func balanceTail<Item>(_ pages: inout [[Item]],
                                          usage: (([Item], Int) throws -> Double?)?) throws {
        guard pages.count > 1, let usage else { return }
        func measured(_ values: [Item], _ index: Int) throws -> Double? {
            try Task.checkCancellation()
            let result = try usage(values, index)
            try Task.checkCancellation()
            return result
        }
        let last = pages.count - 1, previous = last - 1
        guard let tail = try measured(pages[last], last), tail < 0.4,
              let head = try measured(pages[previous], previous), head - tail > 0.2,
              pages[previous].count > 1 else { return }
        let all = pages[previous] + pages[last]
        let boundary = pages[previous].count
        var best = boundary, difference = head - tail
        // At most eight candidate boundaries regardless of paragraph count.
        // Include the one-item move and spread the rest across the prior page.
        let shifts = Set((1...min(8, boundary - 1)).map {
            1 + ($0 - 1) * max(0, boundary - 2) / max(1, min(8, boundary - 1) - 1)
        }).sorted()
        for shift in shifts {
            let split = boundary - shift
            guard let lhs = try measured(Array(all[..<split]), previous),
                  let rhs = try measured(Array(all[split...]), last) else { continue }
            let delta = abs(lhs - rhs)
            if delta + 0.05 < difference {
                difference = delta; best = split
            }
        }
        if best != boundary {
            pages[previous] = Array(all[..<best]); pages[last] = Array(all[best...])
        }
    }
}
