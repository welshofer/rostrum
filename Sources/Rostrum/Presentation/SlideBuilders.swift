import Foundation

// One-call, design-aware slide builders. Each adds a FREE-SHAPE slide (never a
// template placeholder), laid out on a 12×12 Grid from the deck's DeckStyle, and
// returns the created Slide for further tweaking. Works on a blank Presentation()
// and inherits brand from a .potx + applyDesign alike — because everything reads
// from `deck.style`.

/// How many items each capped builder can lay out legibly. Items beyond the
/// cap are dropped — these constants exist so that is a decision you make
/// rather than a surprise: check `SlideCapacity.process` before calling, or
/// split the content across slides.
/// Which side of a slide a picture takes, leaving the rest for text.
///
/// The classic pairing: title and a few bullets on one side, a picture on the
/// other. Alternating the side down a deck is what stops a run of them reading
/// as the same slide repeated.
public enum SideImage: Sendable, Equatable {
    case left, right
}

public enum SlideCapacity {
    /// `processSlide(_:steps:)` — steps share one row of columns.
    public static let process = 5
    /// `smartArtSlide(_:kind:items:)` — nodes in one diagram.
    public static let smartArt = 6
    /// `bandsSlide(_:bands:)` — stacked full-width bands.
    public static let bands = 6
    /// `pyramidSlide(_:levels:)` — graduated stacked levels.
    public static let pyramid = 5
    /// `metricsSlide(_:metrics:)` — side-by-side headline numbers.
    public static let metrics = 4
    /// `timelineSlide(_:milestones:)` — markers sharing one rule.
    public static let timeline = 5
    /// `quadrantSlide(_:quadrants:)` — a 2x2 is exactly four.
    public static let quadrant = 4
    /// `tableSlide(_:rows:)` — header plus body rows that still read.
    public static let tableRows = 8
}

public extension Presentation {
    /// A cover: kicker, oversized display title, subtitle, and an accent rule.
    @discardableResult
    func titleSlide(_ title: String, subtitle: String? = nil,
                    kicker: String? = nil, style: DeckStyle? = nil) throws -> Slide {
        let s = style ?? self.style
        let slide = try titledCanvas(type: "title")
        try slide.setBackground(.solid(s.background))
        let grid = deckGrid(s)
        // Start at the configured display size when its face is registered.
        // The completed shape is fitted below: a line-count-only measurement
        // misses both the bold face and the height of this four-row band.
        let titleBand = grid.cell(column: 0, row: 4, columnSpan: 11, rowSpan: 4)
        let display = s.type(.display)
        let titleStyle = s.with(.display) {
            if fonts.metrics(for: display.font, bold: display.bold, italic: false) == nil {
                let fallback = title.count > 44 ? 60.0 : (title.count > 28 ? 74.0 : display.sizePt)
                $0.sizePt = Swift.min(display.sizePt, fallback)
            }
        }
        try slide.addAccentRule(
            in: Rect(x: grid.content.minX, y: grid.cell(column: 0, row: 3).minY,
                     width: .inches(1.4), height: .points(4)), style: s)
        if let kicker {
            // Below the rule, which sits on the top edge of the same row.
            let row = grid.cell(column: 0, row: 3, columnSpan: 12)
            try slide.addKicker(kicker, in: Rect(x: row.x, y: row.y + .points(10), width: row.width, height: row.height), style: s)
        }
        // The deck's title, as PowerPoint understands the word. Positioned by
        // the grid exactly as before; the `p:ph` binding is what puts it in the
        // outline view, the slide navigator and a screen reader.
        let titleShape = try slide.addText(title, in: titleBand,
                                           role: .display, style: titleStyle, anchor: .bottom)
        titleShape.markAsPlaceholder(type: "ctrTitle")
        titleShape.textFrame?.paragraphs.forEach { $0.setNoBullet() }
        // Write the computed scale, rather than bare normAutofit, which Office
        // need not recalculate until the user edits the shape. The shared rich
        // layout resolves bold/italic, tracking and inherited paragraph styles.
        titleShape.fitText(fonts: fonts)
        if let subtitle {
            let subtitleShape = try slide.addText(subtitle,
                in: grid.cell(column: 0, row: 9, columnSpan: 10, rowSpan: 2), role: .subhead, style: s)
            subtitleShape.markAsPlaceholder(type: "subTitle", idx: 1)
            // Binding this positioned box to a real template placeholder can
            // inherit a body bullet even though the author did not request one.
            subtitleShape.textFrame?.paragraphs.forEach { $0.setNoBullet() }
            // Two rows hold one line. A longer subtitle takes the free row below
            // before it is set smaller.
            if let fit = subtitleShape.fitText(fonts: fonts), fit.fontScale < 100 || !fit.fits {
                subtitleShape.frame = grid.cell(column: 0, row: 9, columnSpan: 10, rowSpan: 3)
                subtitleShape.fitText(fonts: fonts)
            }
        }
        return slide
    }

    /// A section divider on an accent field with auto-contrast text.
    @discardableResult
    func sectionSlide(_ title: String, subtitle: String? = nil,
                      number: Int? = nil, style: DeckStyle? = nil) throws -> Slide {
        let s = style ?? self.style
        let slide = try blankCanvas()
        let bg = s.accent(1)
        try slide.setBackground(.solid(bg))
        let onBg = s.textColor(on: bg)
        let grid = deckGrid(s)
        // Keep the section title/subtitle in the left half so a right-hand image
        // panel (added by the renderer) never overlaps the text; fit the title so
        // a long one stays ≤2 lines and clears the subtitle below.
        let titleBand = grid.cell(column: 0, row: 4, columnSpan: 6, rowSpan: 3)
        if let number {
            // Above the title's band, which the title fills from the bottom.
            let text = String(format: "%02d", number), top = grid.content.minY
            let band = Rect(x: titleBand.x, y: top, width: titleBand.width, height: titleBand.minY - .points(6) - top)
            // A line takes up to 1.6 times its size, depending on the font, and a digit up to 0.8.
            let numberStyle = s.with(.display) {
                $0.lineHeight = 1
                $0.sizePt = Swift.min($0.sizePt, band.height.points / 1.6, band.width.points / 0.8 / Double(text.count))
            }
            try slide.addText(text, in: band, role: .display, style: numberStyle, color: onBg, anchor: .bottom)
        }
        let fitted = fitSize([title], font: s.type(.title).font,
                             candidates: [s.type(.title).sizePt, 34, 30].filter { $0 <= s.type(.title).sizePt },
                             maxLines: 2, lineWidth: titleBand.width,
                             fallback: title.count > 40 ? 30.0 : (title.count > 24 ? 34.0 : s.type(.title).sizePt))
        let titleStyle = s.with(.title) { $0.sizePt = fitted }
        try slide.addText(title, in: titleBand,
                          role: .title, style: titleStyle, color: onBg, anchor: .bottom)
        if let subtitle {
            // Start higher (row 8) and run wider (9 cols) so a long closing CTA
            // wraps to a few lines well clear of the bottom edge, not off it. A
            // section header's subtitle is short, so the extra width is harmless.
            // Six columns, not nine: the renderer places a side image from
            // `sideImageColumn` on, and a nine-column subtitle ran straight
            // under it.
            try slide.addText(subtitle,
                              in: grid.cell(column: 0, row: 8,
                                            columnSpan: Self.sideImageColumn - 1, rowSpan: 4),
                              role: .subhead, style: s, color: onBg)
        }
        return slide
    }

    /// A closing slide: a near-full-width punchline title, an optional call to
    /// action, and an optional contact line pinned to its own bottom band. Unlike
    /// reusing `sectionSlide` (whose title is narrowed to leave room for a side
    /// image, and whose single subtitle box overflows when a CTA and a contact
    /// line share it), each element here owns a separate band, so a cramped title
    /// or a CTA/contact collision is structurally impossible.
    @discardableResult
    func closingSlide(_ title: String, callToAction: String? = nil,
                      contact: String? = nil, style: DeckStyle? = nil) throws -> Slide {
        let s = style ?? self.style
        let slide = try blankCanvas()
        let bg = s.accent(1)
        try slide.setBackground(.solid(bg))
        let onBg = s.textColor(on: bg)
        let grid = deckGrid(s)

        // Title uses (nearly) the full width so a real closing line — "Ship one
        // narrow agent this quarter" — never cramps to half-width and breaks badly.
        let titleBand = grid.cell(column: 0, row: 3, columnSpan: 11, rowSpan: 3)
        let fitted = fitSize([title], font: s.type(.title).font,
                             candidates: [46, 40, 34],
                             maxLines: 2, lineWidth: titleBand.width,
                             fallback: title.count > 48 ? 34.0 : (title.count > 30 ? 40.0 : 46.0))
        let titleStyle = s.with(.title) { $0.sizePt = fitted }
        try slide.addText(title, in: titleBand,
                          role: .title, style: titleStyle, color: onBg, anchor: .bottom)
        if let callToAction, !callToAction.isEmpty {
            try slide.addText(callToAction, in: grid.cell(column: 0, row: 7, columnSpan: 10, rowSpan: 3),
                              role: .subhead, style: s, color: onBg, anchor: .top)
        }
        if let contact, !contact.isEmpty {
            // A distinct bottom band (row 11), a clear row below the CTA — the
            // overlap the shared-with-section layout produced can't happen here.
            try slide.addText(contact, in: grid.cell(column: 0, row: 11, columnSpan: 12, rowSpan: 1),
                              role: .caption, style: s, color: onBg, anchor: .bottom)
        }
        return slide
    }

    /// A title + bulleted body.
    @discardableResult
    /// - Parameter reservingSideImage: narrow the body to seven columns.
    ///   The header spans the slide; use `sideImagePanel(_:belowHeaderOf:)` for the picture.
    ///   Text-only slides keep the full width, so nothing moves unless asked.
    func bulletSlide(_ title: String, _ bullets: [String],
                     kicker: String? = nil, lead: String? = nil,
                     reservingSideImage: Bool = false,
                     imageSide: SideImage = .right,
                     style: DeckStyle? = nil) throws -> Slide {
        let s = style ?? self.style
        let slide = try startContentSlide(s)
        let content = try header(on: slide, kicker: kicker, title: title, style: s,
                                 lead: lead,
                                 reservingSideImage: reservingSideImage, imageSide: imageSide)
        try slide.addBulletList(bullets, in: content, style: s, anchor: .top)   // start just below the title
        return slide
    }

    /// A title + two bulleted columns.
    @discardableResult
    func twoColumnSlide(_ title: String, left: [String], right: [String],
                        kicker: String? = nil, lead: String? = nil, style: DeckStyle? = nil) throws -> Slide {
        let s = style ?? self.style
        let slide = try startContentSlide(s)
        let content = try header(on: slide, kicker: kicker, title: title, style: s, lead: lead)
        let cols = content.split(.horizontal, count: 2, gutter: s.gutter)
        try slide.addBulletList(left, in: cols[0], style: s)
        try slide.addBulletList(right, in: cols[1], style: s)
        return slide
    }

    /// A title + two headed cards (comparison).
    @discardableResult
    func comparisonSlide(_ title: String, leftHeader: String, left: [String],
                         rightHeader: String, right: [String],
                         kicker: String? = nil, lead: String? = nil, style: DeckStyle? = nil) throws -> Slide {
        let s = style ?? self.style
        // Preflight card heading space before creating a slide so overflowing
        // headings never leave an orphan slide in the presentation.
        let headerPlan = headerLayout(kicker: kicker, title: title, style: s)
        let cardPadding = Swift.min(s.spacing.lg, .points(16))
        var content = deckGrid(s).cell(column: 0, row: headerPlan.contentRow,
                                       columnSpan: 12, rowSpan: 12 - headerPlan.contentRow)
        let leadPlan = leadLayout(lead, below: headerPlan.contentY, in: content, style: s)
        if let leadPlan {
            let top = Swift.max(content.y, leadPlan.contentY)
            content = Rect(x: content.x, y: top, width: content.width, height: Swift.max(.zero, content.maxY - top))
        }
        let cols = content.split(.horizontal, count: 2, gutter: s.gutter)
        let headStyle = s.with(.heading) { $0.sizePt = 24; $0.lineHeight = min($0.lineHeight, 1.15) }
        let heading = headStyle.type(.heading)
        for (col, headerText) in [(cols[0], leftHeader), (cols[1], rightHeader)] {
            let cardContent = col.inset(by: cardPadding)
            let headHeight = headerText.isEmpty ? EMU.zero : EMU.points(reservedHeight(headerText, style: heading,
                width: cardContent.width - .points(14.4), pitch: Swift.max(1.25, heading.lineHeight * 1.25)) + 7.2)
            let gap = headerText.isEmpty ? EMU.zero : s.spacing.sm
            let bodyHeight = cardContent.height - headHeight - gap
            guard bodyHeight > .points(20) else {
                throw RostrumError.packageInvalid("Comparison heading leaves no readable body area.")
            }
        }
        let slide = try startContentSlide(s)
        let headerInfo = try placeHeader(on: slide, kicker: kicker, title: title, style: s)
        if let lead, let leadPlan { try placeLead(lead, leadPlan, on: slide, style: s) }
        // Cards start where the header says content may start — no higher.
        //
        // They used to reach a row above it to buy their bullets headroom, which
        // was safe when `placeHeader` left a spare row below the title band. It
        // stopped being safe when that arithmetic tightened to `wraps ? 3 : 2`:
        // the row above content is now the *title's own* row, so a single-line
        // 40pt headline had its descenders covered by the cards — measured at
        // 0.29in of overlap. Headroom is not worth printing over the title, and
        // the bullets inside are size-fitted anyway.
        // Reserve measured header height before assigning the remaining body
        // space. A fixed percentage cannot accommodate real wrapped headings.
        for (col, headerText, items) in [(cols[0], leftHeader, left), (cols[1], rightHeader, right)] {
            let card = try slide.addCard(in: col, style: s, padding: cardPadding)
            let headHeight = headerText.isEmpty ? EMU.zero : EMU.points(reservedHeight(headerText, style: heading,
                width: card.content.width - .points(14.4), pitch: Swift.max(1.25, heading.lineHeight * 1.25)) + 7.2)
            let gap = headerText.isEmpty ? EMU.zero : s.spacing.sm
            let bodyHeight = card.content.height - headHeight - gap
            guard bodyHeight > .points(20) else {
                throw RostrumError.packageInvalid("Comparison heading leaves no readable body area.")
            }
            let head = Rect(x: card.content.x, y: card.content.y, width: card.content.width, height: headHeight)
            let body = Rect(x: card.content.x, y: head.maxY + gap, width: card.content.width, height: bodyHeight)
            if !headerText.isEmpty { try slide.addText(headerText, in: head, role: .heading, style: headStyle, anchor: .top) }
            // Cards are narrower than a full slide; a smaller body, tighter gaps,
            // AND tighter leading keep the bullets inside the card. At the body's
            // airy 150% line height, three two-line bullets need ~275pt in a
            // 245pt card — the last bullet rides off the card edge.
            let cardBody = s.with(.body) { $0.lineHeight = Swift.min($0.lineHeight, 1.25) }
            // A wrapped title costs the cards a row, so their bullets step down a
            // size to keep the same worst case inside the shorter card.
            try slide.addBulletList(items, in: body, style: cardBody,
                                    size: items.count >= 4 || headerInfo.titleWraps ? 20 : 24,
                                    gapPt: s.spacing.sm.points)
        }
        return slide
    }

    /// A horizontal numbered process: 2–5 steps, each a colored number badge and a
    /// caption, joined by arrows. For sequences, stages, and step-by-step plans.
    ///
    /// Lays out at most `SlideCapacity.process` steps; extras are dropped.
    /// Throws when a long `lead` leaves the steps no room.
    @discardableResult
    func processSlide(_ title: String, steps: [String], kicker: String? = nil, lead: String? = nil,
                      style: DeckStyle? = nil) throws -> Slide {
        let s = style ?? self.style
        let region = deckGrid(s).content
        if let plan = leadLayout(lead, below: headerLayout(kicker: kicker, title: title, style: s).contentY, in: region, style: s),
           region.maxY - plan.contentY < .points(54) {
            throw RostrumError.packageInvalid("The lead leaves no room for the steps.")
        }
        let slide = try startContentSlide(s)
        let content = try header(on: slide, kicker: kicker, title: title, style: s, lead: lead)
        let items = Array(steps.prefix(SlideCapacity.process))
        guard !items.isEmpty else { return slide }
        let cols = content.split(.horizontal, count: items.count, gutter: s.gutter)
        // Under a lead, on a small slide, the badges leave room for the captions.
        let scale = lead?.isEmpty == false ? Swift.max(0.3, Swift.min(1, content.height.points / 200)) : 1
        let badge = EMU.inches(1.1) * scale
        let numberStyle = s.with(.stat) { $0.sizePt = 44 * scale }
        // Step captions live in narrow columns (~200pt at 4 steps), where the
        // body's airy line height and full size wrap a long step to five lines
        // and off the bottom of the slide. Fit the size so every caption stays
        // inside its column, and tighten the leading.
        let longest = items.map(\.count).max() ?? 0
        let capSize = fitSize(items, font: s.type(.body).font,
                              candidates: [s.type(.body).sizePt, 22, 20],
                              maxLines: 4, lineWidth: cols[0].width,
                              fallback: longest > 44 ? 20 : (longest > 30 ? 22 : s.type(.body).sizePt))
        let captionStyle = s.with(.body) {
            $0.sizePt = Swift.min($0.sizePt, capSize)
            $0.lineHeight = Swift.min($0.lineHeight, 1.2)
        }
        for (i, step) in items.enumerated() {
            let col = cols[i]
            let accent = s.plotColor(i + 1)
            let badgeRect = Rect(x: col.midX - badge / 2.0, y: col.minY, width: badge, height: badge)
            try slide.shapes.addShape(.ellipse, frame: badgeRect, fill: .solid(accent))
            try slide.addText("\(i + 1)", in: badgeRect, role: .stat, style: numberStyle,
                              color: s.textColor(on: accent), align: .center, anchor: .middle)
            let top = badgeRect.maxY + EMU.points(16) * scale
            try slide.addText(step, in: Rect(x: col.minX, y: top, width: col.width, height: content.maxY - top),
                              role: .body, style: captionStyle, align: .center, anchor: .top)
            if i < items.count - 1 {                       // arrow into the gutter
                let a = badge / 3.5
                try slide.shapes.addShape(.rightArrow,
                                          frame: Rect(x: col.maxX, y: badgeRect.y + a, width: s.gutter, height: a),
                                          fill: .solid(s.mutedInk))
            }
        }
        return slide
    }

    /// A stacked pyramid: 2–5 graduated levels, widest at the base. For
    /// hierarchies, maturity ladders, and foundations that build to a peak.
    ///
    /// Lays out at most `SlideCapacity.pyramid` levels; extras are dropped.
    @discardableResult
    func pyramidSlide(_ title: String, levels: [String], kicker: String? = nil, lead: String? = nil,
                      style: DeckStyle? = nil) throws -> Slide {
        let s = style ?? self.style
        let slide = try startContentSlide(s)
        let content = try header(on: slide, kicker: kicker, title: title, style: s, lead: lead)
        let items = Array(levels.prefix(SlideCapacity.pyramid))
        guard !items.isEmpty else { return slide }
        let n = items.count
        let gap = s.spacing.sm.rawValue
        let bandH = (content.height.rawValue - gap * (n - 1)) / n
        // Pyramid labels carry a "Label — detail" line, so keep the type modest and
        // let autofit shrink it; combined with a gentle taper, the text fits.
        let levelStyle = s.with(.heading) { $0.sizePt = n >= 4 ? 17 : 21 }
        for (i, text) in items.enumerated() {
            let accent = s.plotColor(i + 1)
            // Gentle taper — the top slice is 0.7 of the width (not 0.5), so even the
            // narrow apex is wide enough for its label instead of clipping it.
            let frac = 0.7 + 0.3 * (Double(i) / Double(max(1, n - 1)))
            let w = content.width * frac
            let rect = Rect(x: content.midX - w / 2.0,
                            y: EMU(content.minY.rawValue + i * (bandH + gap)),
                            width: w, height: EMU(bandH))
            try slide.shapes.addShape(.trapezoid, frame: rect, fill: .solid(accent))
            // Text box inset from the slice's tapered edges so a label never runs
            // into (or past) the sloping sides.
            let tw = w * 0.86
            let textRect = Rect(x: content.midX - tw / 2.0, y: rect.y, width: tw, height: EMU(bandH))
            try slide.addText(text, in: textRect, role: .heading, style: levelStyle,
                              color: s.textColor(on: accent), align: .center, anchor: .middle)
        }
        return slide
    }

    /// A title over a native SmartArt diagram — a real, editable PowerPoint
    /// SmartArt object (not drawn shapes), a capability outside python-pptx's
    /// current scope.
    /// `kind` selects the layout family (e.g. `.process` for a chevron sequence);
    /// nodes are brand-colored by cycling the deck accents.
    ///
    /// Lays out at most `SlideCapacity.smartArt` nodes; extras are dropped.
    @discardableResult
    func smartArtSlide(_ title: String, kind: SmartArt.Layout, items: [String],
                       kicker: String? = nil, lead: String? = nil, style: DeckStyle? = nil) throws -> Slide {
        let s = style ?? self.style
        let slide = try startContentSlide(s)
        let content = try header(on: slide, kicker: kicker, title: title, style: s, lead: lead)
        let nodes = Array(items.prefix(SlideCapacity.smartArt))
        guard !nodes.isEmpty else { return slide }
        let colors = (0..<nodes.count).map { s.accent($0 + 1) }
        try slide.shapes.addSmartArt(items: nodes, frame: content, colors: colors, layout: kind)
        return slide
    }

    /// A vertical stack of full-width colored bands, one per item, each labeled —
    /// the "five layers" diagram. Ideal for 3–6 parallel concepts, phases, or
    /// layers instead of a plain bullet list.
    ///
    /// Lays out at most `SlideCapacity.bands` bands; extras are dropped.
    @discardableResult
    func bandsSlide(_ title: String, bands: [String], kicker: String? = nil, lead: String? = nil,
                    style: DeckStyle? = nil) throws -> Slide {
        let s = style ?? self.style
        let slide = try startContentSlide(s)
        let content = try header(on: slide, kicker: kicker, title: title, style: s, lead: lead)
        let items = Array(bands.prefix(SlideCapacity.bands))
        guard !items.isEmpty else { return slide }
        let gap = s.spacing.sm.rawValue
        let bandH = (content.height.rawValue - gap * (items.count - 1)) / items.count
        let bandStyle = s.with(.heading) { $0.sizePt = items.count >= 5 ? 22 : 26 }
        for (i, text) in items.enumerated() {
            let y = content.minY.rawValue + i * (bandH + gap)
            let rect = Rect(x: content.minX, y: EMU(y), width: content.width, height: EMU(bandH))
            // Raw accents on purpose, not `plotColors`. A contrast floor is
            // right for a chart series, which has to be told apart from
            // whitespace and from the other series; a band is a full-width
            // block in a contiguous stack, so its neighbours define its edges
            // and a pale tint reads as tonal variation rather than a mistake.
            // Verified by rendering: forcing 3:1 here flattens designs whose
            // bands are deliberately graduated.
            let fill = s.accent(i + 1)
            // Label goes in the band rect itself (always positive height). Using
            // the card's padded content would go negative on a thin band — a
            // negative extent PowerPoint rejects with a repair.
            _ = try slide.addCard(in: rect, style: s, fill: .solid(fill), radiusToken: "sm", shadow: false)
            try slide.addText(text, in: rect, role: .heading, style: bandStyle,
                              color: s.textColor(on: fill), align: .center, anchor: .middle)
        }
        return slide
    }

    /// A row of 2–4 headline metrics — each a colored rule, a big number, and a
    /// caption (the "180 / 0 / 11" layout).
    ///
    /// Lays out at most `SlideCapacity.metrics` metrics; extras are dropped.
    @discardableResult
    func metricsSlide(_ title: String, metrics: [(value: String, label: String)],
                      kicker: String? = nil, lead: String? = nil, style: DeckStyle? = nil) throws -> Slide {
        let s = style ?? self.style
        let slide = try startContentSlide(s)
        let content = try header(on: slide, kicker: kicker, title: title, style: s, lead: lead)
        let items = Array(metrics.prefix(SlideCapacity.metrics))
        guard !items.isEmpty else { return slide }
        let cols = content.split(.horizontal, count: items.count, gutter: s.gutter)
        // Fit the number to the column so a wide value ("$300B") stays on one line.
        let maxLen = items.map { $0.value.count }.max() ?? 2
        let base: Double = items.count >= 4 ? 54 : (items.count == 3 ? 68 : 104)
        let shrink: Bool
        if let metrics = fonts.metrics(for: s.type(.stat).font) {
            let columnPt = Double((cols[0].width - .points(22)).rawValue) / Double(EMU.perPoint)
            shrink = items.contains { metrics.width(of: $0.value, pointSize: base) > columnPt }
        } else {
            shrink = maxLen >= 6
        }
        // Fit the caption to the column as well as the number. Only the value
        // was ever fitted, so a label like "research domain categories" in a
        // 2.4in column ran past its tile and PowerPoint broke it mid-word
        // ("categorie" / "s").
        let labels = items.map(\.label)
        let captionWidth = cols[0].width - .points(22)
        let longestLabel = labels.map(\.count).max() ?? 0
        let captionSize = fitSize(labels, font: s.type(.caption).font,
                                  candidates: [s.type(.caption).sizePt, 16, 14, 12],
                                  maxLines: 3, lineWidth: captionWidth,
                                  fallback: longestLabel > 26 ? 12
                                      : (longestLabel > 18 ? 14 : s.type(.caption).sizePt))
        let tileStyle = s.with(.stat) { $0.sizePt = shrink ? base * 0.8 : base }
            .with(.caption) {
                $0.sizePt = Swift.min($0.sizePt, captionSize)
                $0.lineHeight = Swift.min($0.lineHeight, 1.25)
            }
        for (i, m) in items.enumerated() {
            let col = cols[i]
            // The rule takes the number's shade: two shades of one accent side by
            // side look like a mistake.
            let accent = s.emphasis(i + 1)
            let ruleH = EMU(Int(Double(col.height.rawValue) * 0.66))
            try slide.addAccentRule(in: Rect(x: col.minX, y: col.minY, width: .points(5), height: ruleH),
                                    style: s, color: accent)
            let textRect = Rect(x: col.minX + .points(22), y: col.minY,
                                width: col.width - .points(22), height: col.height)
            try slide.addStatTile(m.value, caption: m.label, in: textRect, style: tileStyle,
                                  valueColor: accent, anchor: .top)
        }
        return slide
    }

    /// A title + a full-width chart, colored from the brand accents by default.
    @discardableResult
    func chartSlide(_ title: String, _ kind: ChartKind, _ data: ChartData,
                    kicker: String? = nil, lead: String? = nil, colors: [Color]? = nil,
                    options: ChartOptions = ChartOptions(), style: DeckStyle? = nil) throws -> Slide {
        let s = style ?? self.style
        // Charts otherwise draw their own text in the theme font at a flat
        // 14pt, which is what makes a generated chart look bolted on next to
        // the slide it sits in. Default options.text before preflight so a
        // non-finite caption sizePt fails atomically without adding a slide.
        var options = options
        if options.text == nil {
            let caption = s.type(.caption)
            // Muted ink reads as "quiet" on a light deck and as "invisible" on
            // a dark one, so the caption color is nudged until it clears AA
            // against the background the chart actually sits on.
            options.text = ChartTextStyle(
                font: caption.font,
                color: DeckStyle.legibleEmphasis(s.mutedInk, on: s.background, ink: s.ink),
                sizePt: Swift.min(caption.sizePt, 12))
        }
        try data.requireFiniteValues()
        try options.requireFiniteAxes()
        _ = try ChartWorkbook.make(data: data)
        let slide = try startContentSlide(s)
        let content = try header(on: slide, kicker: kicker, title: title, style: s, lead: lead)
        try slide.shapes.addChart(kind, data: data, frame: content,
                                  colors: colors ?? s.plotColors, options: options)
        return slide
    }

    /// A big centered stat with a caption — an impact slide.
    @discardableResult
    func calloutSlide(stat: String, caption: String,
                      kicker: String? = nil, style: DeckStyle? = nil) throws -> Slide {
        let s = style ?? self.style
        let slide = try blankCanvas()
        try slide.setBackground(.solid(s.background))
        let grid = deckGrid(s)
        if let kicker {
            try slide.addKicker(kicker, in: grid.cell(column: 0, row: 3, columnSpan: 12),
                                style: s, alignment: .center, anchor: .bottom)
        }
        // One stacked tile (number + caption) centered — so the caption always
        // sits below the number instead of colliding with the 130pt stat. The
        // tile gets six rows, and a caption long enough to wrap steps the stat
        // down: a 130pt number line plus a two-line caption needs ~208pt, more
        // than the five-row band the tile used to get. Its text is centered, so
        // half the gap on either side is room as well.
        let rows = grid.cell(column: 1, row: 4, columnSpan: 10, rowSpan: 6)
        let tile = Rect(x: rows.x, y: rows.y - s.gutter / 2, width: rows.width, height: rows.height + s.gutter)
        let statStyle = caption.count > 55 ? s.with(.stat) { $0.sizePt = Swift.min($0.sizePt, 112) } : s
        let shape = try slide.addStatTile(stat, caption: caption, in: tile, style: statStyle, align: .center, anchor: .middle)
        // Some designs set numbers far larger, and a caption can run to several
        // lines. The number then takes the height the caption leaves, as long
        // as it is still a big number. Past that the words are too many.
        if let body = shape.element.firstChild(named: "p:txBody"),
           let number = shape.textFrame?.paragraphs.first?.runs.first, let designed = number.fontSize {
            func fits(_ size: Double) -> Bool {
                number.fontSize = size
                return RichTextLayout(textBody: body, width: tile.width.points, height: tile.height.points,
                                      fonts: fonts, theme: theme).fits
            }
            if !fits(designed) {
                var fitting = 40.0, tooLarge = designed
                let isPossible = designed > fitting && fits(fitting)
                while isPossible, tooLarge - fitting >= 2 {
                    let size = ((fitting + tooLarge) / 2).rounded(.down)
                    if fits(size) { fitting = size } else { tooLarge = size }
                }
                number.fontSize = isPossible ? fitting : designed
            }
        }
        return slide
    }

    /// A centered pull-quote with an attribution.
    @discardableResult
    func quoteSlide(_ quote: String, attribution: String? = nil, style: DeckStyle? = nil) throws -> Slide {
        let s = style ?? self.style
        let slide = try blankCanvas()
        try slide.setBackground(.solid(s.background))
        let grid = deckGrid(s)
        // Fit the quote: at the full 40pt a four-line quote runs ~240pt in a
        // ~163pt band and its overflow lands on the attribution row.
        let quoteBand = grid.cell(column: 1, row: 3, columnSpan: 10, rowSpan: 5)
        let fitted = fitSize(["\u{201C}\(quote)\u{201D}"], font: s.type(.quote).font,
                             candidates: [s.type(.quote).sizePt, 34, 28],
                             maxLines: 4, lineWidth: quoteBand.width,
                             fallback: quote.count > 220 ? 28.0 : (quote.count > 120 ? 34.0 : s.type(.quote).sizePt))
        let quoteStyle = s.with(.quote) { $0.sizePt = Swift.min($0.sizePt, fitted) }
        try slide.addText("\u{201C}\(quote)\u{201D}",
                          in: quoteBand,
                          role: .quote, style: quoteStyle, align: .center, anchor: .middle)
        if let attribution {
            try slide.addText("— \(attribution)",
                              in: grid.cell(column: 1, row: 9, columnSpan: 10, rowSpan: 1),
                              role: .caption, style: s, align: .center)
        }
        return slide
    }

    /// A horizontal timeline: milestones pegged to one rule, each with a short
    /// label above and its detail below.
    ///
    /// Lays out at most `SlideCapacity.timeline` milestones; extras are
    /// dropped, because a sixth marker leaves no room for the text under it.
    @discardableResult
    func timelineSlide(_ title: String, milestones: [(label: String, detail: String)],
                       kicker: String? = nil, lead: String? = nil, style: DeckStyle? = nil) throws -> Slide {
        let s = style ?? self.style
        let slide = try startContentSlide(s)
        let content = try header(on: slide, kicker: kicker, title: title, style: s, lead: lead)
        let items = Array(milestones.prefix(SlideCapacity.timeline))
        guard !items.isEmpty else { return slide }

        let columns = content.split(.horizontal, count: items.count, gutter: s.gutter)
        // The rule sits below the labels so the eye reads label → marker →
        // detail top to bottom, the order the milestones are spoken in.
        let ruleY = content.y + content.height * 0.5
        let ruleHeight = EMU.points(2)
        let marker = EMU.points(14)
        try slide.shapes.addShape(
            .rectangle,
            frame: Rect(x: columns[0].midX, y: ruleY,
                        width: columns[columns.count - 1].midX - columns[0].midX, height: ruleHeight),
            fill: .solid(s.mutedInk))

        let labelStyle = s.with(.heading) { $0.sizePt = Swift.min($0.sizePt, 22) }
        let detailStyle = s.with(.body) {
            $0.sizePt = Swift.min($0.sizePt, 18)
            $0.lineHeight = Swift.min($0.lineHeight, 1.2)
        }
        for (i, milestone) in items.enumerated() {
            let column = columns[i]
            let accent = s.emphasis(i + 1)
            let labelBottom = ruleY - EMU.points(18)
            try slide.addText(milestone.label,
                              in: Rect(x: column.x, y: content.y, width: column.width,
                                       height: Swift.max(.zero, labelBottom - content.y)),
                              role: .heading, style: labelStyle, color: accent,
                              align: .center, anchor: .bottom)
            try slide.shapes.addShape(
                .ellipse,
                frame: Rect(x: column.midX - marker / 2.0, y: ruleY + ruleHeight / 2.0 - marker / 2.0,
                            width: marker, height: marker),
                fill: .solid(accent))
            let detailTop = ruleY + marker
            try slide.addText(milestone.detail,
                              in: Rect(x: column.x, y: detailTop, width: column.width,
                                       height: Swift.max(.zero, content.maxY - detailTop)),
                              role: .body, style: detailStyle, align: .center, anchor: .top)
        }
        return slide
    }

    /// A 2x2 of labelled cards, read left to right and top to bottom, with
    /// optional axis captions down the left edge and along the bottom.
    ///
    /// Takes exactly `SlideCapacity.quadrant` entries — a 2x2 with a hole in it
    /// is a different diagram — and returns an empty slide otherwise.
    @discardableResult
    func quadrantSlide(_ title: String, quadrants: [(heading: String, detail: String)],
                       xAxis: String? = nil, yAxis: String? = nil,
                       kicker: String? = nil, lead: String? = nil, style: DeckStyle? = nil) throws -> Slide {
        let s = style ?? self.style
        let slide = try startContentSlide(s)
        let content = try header(on: slide, kicker: kicker, title: title, style: s, lead: lead)
        guard quadrants.count == SlideCapacity.quadrant else { return slide }

        // Axis captions get a gutter of their own so they never overlap a card.
        let axisGap = EMU.points(22)
        let grid = content.inset(top: yAxis == nil ? .zero : axisGap,
                                 bottom: xAxis == nil ? .zero : axisGap)
        let rows = grid.split(.vertical, count: 2, gutter: s.spacing.sm)
        let cells = rows.flatMap { $0.split(.horizontal, count: 2, gutter: s.spacing.sm) }

        let headingStyle = s.with(.heading) { $0.sizePt = Swift.min($0.sizePt, 22) }
        let detailStyle = s.with(.body) {
            $0.sizePt = Swift.min($0.sizePt, 17)
            $0.lineHeight = Swift.min($0.lineHeight, 1.2)
        }
        // A third of a card holds its heading while the card is tall enough. A
        // design with generous spacing, or lines above the grid, can leave less
        // than one readable line. The padding then gives way, so that both the
        // heading and the detail get at least what they had.
        let gap = s.spacing.xs
        let inside = cells[0].height - s.spacing.lg * 2.0 - gap
        let readable = EMU.points(17 * 1.2 + 7.2)
        let roomy = inside * 0.34 >= readable
        let detailHeight = Swift.max(EMU.points(17 * 2.5 + 7.2), inside * 0.66)
        let headLine = Swift.min(EMU.points(headingStyle.type(.heading).sizePt * 1.25 + 7.2),
                                 Swift.max(readable, cells[0].height - .points(16) - gap - detailHeight))
        let spare = (cells[0].height - headLine - gap - detailHeight) / 2.0
        let padding = roomy ? s.spacing.lg : Swift.min(s.spacing.lg, Swift.max(.points(8), spare))
        for (i, quadrant) in quadrants.enumerated() {
            let cell = cells[i]
            let card = try slide.addCard(in: cell, style: s, padding: padding)
            let area = card.content
            let (head, body) = roomy ? area.split(.vertical, ratio: 0.34, gutter: gap)
                : (Rect(x: area.x, y: area.y, width: area.width, height: headLine),
                   Rect(x: area.x, y: area.y + headLine + gap, width: area.width,
                        height: Swift.max(.zero, area.height - headLine - gap)))
            try slide.addText(quadrant.heading, in: head, role: .heading, style: headingStyle,
                              color: s.textColor(on: s.surface), anchor: .top)
            try slide.addText(quadrant.detail, in: body, role: .body, style: detailStyle, anchor: .top)
        }

        let axisStyle = s.with(.caption) { $0.sizePt = Swift.min($0.sizePt, 14) }
        if let xAxis {
            try slide.addText(xAxis,
                              in: Rect(x: grid.x, y: grid.maxY, width: grid.width, height: axisGap),
                              role: .caption, style: axisStyle, color: s.mutedInk,
                              align: .center, anchor: .middle)
        }
        if let yAxis {
            // Rotated text would need a transform the text path does not carry,
            // so the vertical caption takes a band above the grid rather than
            // the left margin — where, at this size, it printed over the cards.
            try slide.addText(yAxis,
                              in: Rect(x: grid.x, y: content.y, width: grid.width, height: axisGap),
                              role: .caption, style: axisStyle, color: s.mutedInk,
                              align: .left, anchor: .middle)
        }
        return slide
    }

    /// The argument in one sentence: an accent bar across the top, a short
    /// claim centred in the upper half, and the sentence that carries it below.
    ///
    /// Distinct from `quoteSlide` (someone else's words, attributed) and from
    /// `calloutSlide` (a number). This is the deck's own thesis, and it earns a
    /// slide with nothing else on it.
    @discardableResult
    func statementSlide(_ claim: String, detail: String? = nil,
                        kicker: String? = nil, style: DeckStyle? = nil) throws -> Slide {
        let s = style ?? self.style
        let slide = try blankCanvas()
        try slide.setBackground(.solid(s.background))
        let grid = deckGrid(s)
        let accent = s.plotColor(1)

        // A bar across the very top edge, outside the margin: the one piece of
        // furniture that says "this slide is a statement" before it is read.
        try slide.shapes.addShape(
            .rectangle,
            frame: Rect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: .points(10)),
            fill: .solid(accent))
        // A short rule under it, at the margin, echoing the title rules.
        try slide.shapes.addShape(
            .rectangle,
            frame: Rect(x: grid.content.minX, y: grid.cell(column: 0, row: 1).minY,
                        width: .inches(1.1), height: .points(3)),
            fill: .solid(accent))
        if let kicker {
            try slide.addKicker(kicker, in: grid.cell(column: 0, row: 2, columnSpan: 12), style: s)
        }
        let claimBand = grid.cell(column: 1, row: 3, columnSpan: 10, rowSpan: 3)
        let fitted = fitSize([claim], font: s.type(.quote).font,
                             candidates: [s.type(.quote).sizePt, 34, 28],
                             maxLines: 2, lineWidth: claimBand.width,
                             fallback: claim.count > 60 ? 28 : (claim.count > 38 ? 34 : s.type(.quote).sizePt))
        let claimStyle = s.with(.quote) { $0.sizePt = Swift.min($0.sizePt, fitted) }
        try slide.addText(claim, in: claimBand, role: .quote, style: claimStyle,
                          align: .center, anchor: .middle)
        if let detail, !detail.isEmpty {
            try slide.addText(detail, in: grid.cell(column: 1, row: 7, columnSpan: 10, rowSpan: 3),
                              role: .subhead, style: s, color: s.mutedInk,
                              align: .center, anchor: .top)
        }
        return slide
    }

    /// A title, one full-width banded line, and bullets beneath it.
    ///
    /// The band is for the thing the slide is *about* — an equation, a
    /// definition, a threshold — set on the deck's ink so it reads as a plate
    /// rather than a heading, with the argument for it underneath.
    @discardableResult
    func calloutBandSlide(_ title: String, band: String, bullets: [String] = [],
                          kicker: String? = nil, lead: String? = nil,
                          style: DeckStyle? = nil) throws -> Slide {
        let s = style ?? self.style
        let slide = try startContentSlide(s)
        let content = try header(on: slide, kicker: kicker, title: title, style: s, lead: lead)
        // The band takes the top of the content and the bullets take the rest,
        // so a long band pushes them down instead of printing on them.
        let (plate, rest) = content.split(.vertical, ratio: 0.26, gutter: s.spacing.md)
        let plateInk = s.ink
        _ = try slide.addCard(in: plate, style: s, fill: .solid(plateInk),
                              radiusToken: "sm", shadow: false)
        let bandStyle = s.with(.heading) {
            $0.sizePt = Swift.min($0.sizePt, band.count > 46 ? 22 : 28)
        }
        try slide.addText(band, in: plate, role: .heading, style: bandStyle,
                          color: s.textColor(on: plateInk), align: .center, anchor: .middle)
        if !bullets.isEmpty {
            try slide.addBulletList(bullets, in: rest, style: s, anchor: .top)
        }
        return slide
    }

    /// A titled table: header row on the brand primary, banded body rows, and
    /// column widths proportional to the widest cell in each column so a column
    /// of dates never takes the same space as a column of sentences.
    ///
    /// `rows` is the full grid including the header row. Ragged rows are padded
    /// so the table is always rectangular — a short row from a model is a
    /// missing cell, not a broken deck.
    @discardableResult
    func tableSlide(_ title: String, rows: [[String]], style: DeckStyle? = nil) throws -> Slide {
        let s = style ?? self.style
        let slide = try startContentSlide(s)
        let content = try header(on: slide, kicker: nil, title: title, style: s)
        let columns = rows.map(\.count).max() ?? 0
        guard !rows.isEmpty, columns > 0 else { return slide }
        let kept = Array(rows.prefix(SlideCapacity.tableRows))
        let grid = kept.map { row in row + Array(repeating: "", count: columns - row.count) }

        // Rows get equal height, but a table taller than its rect would run off
        // the slide, so cap the height at the content rect.
        let widths = Self.proportionalWidths(of: grid, in: content.width)
        // A declared row height is a MINIMUM. PowerPoint grows a row to fit its
        // text, so a table whose cells wrap runs off the bottom of the slide
        // however short we ask the rows to be — six policy rows at 26pt did
        // exactly that. Fit the type to the rows rather than the rows to the
        // type.
        let fitted = fitTableText(grid, widths: widths, height: content.height, style: s)
        let tableStyle = s.with(.body) { $0.sizePt = Swift.min($0.sizePt, fitted) }
            .with(.heading) { $0.sizePt = Swift.min($0.sizePt, fitted) }

        let table = try slide.shapes.addTable(rows: grid.count, columns: columns, frame: content)
        table.setContents(grid)
            .columnWidths(widths)
            .styleBanded(style: tableStyle, role: .body, anchor: .middle)
            .cellPadding(s.spacing.xs)
        // Figures read as a column only when their digits line up, so a column
        // whose body cells are all numeric flips to the right — header
        // included, or the header floats away from what it labels.
        for column in 0..<columns where Self.isNumericColumn(grid, column) {
            for row in 0..<grid.count {
                guard let cell = try? table.cell(row, column) else { continue }
                var text = tableStyle.type(row == 0 ? .heading : .body)
                text.color = cell.textFrame.paragraphs.first?.runs.first?.color ?? text.color
                cell.applyTextStyle(text, align: .right)
            }
        }
        return slide
    }

    /// Whether every body cell in `column` reads as a figure — digits with the
    /// punctuation money and percentages carry. An empty cell is ignored (a
    /// gap in a numeric column is still a numeric column); a column of empties
    /// is not numeric.
    private static func isNumericColumn(_ grid: [[String]], _ column: Int) -> Bool {
        var sawValue = false
        for row in grid.dropFirst() {
            guard column < row.count else { continue }
            let cell = row[column].trimmingCharacters(in: .whitespaces)
            if cell.isEmpty { continue }
            sawValue = true
            let digits = cell.filter(\.isNumber).count
            guard digits > 0,
                  cell.allSatisfy({ $0.isNumber || "+-.,%$€£¥ ()".contains($0) })
            else { return false }
        }
        return sawValue
    }

    /// The largest size at which every row's tallest cell still fits the height
    /// each row is given.
    ///
    /// Rows share the rect equally, so the budget per row is fixed; what varies
    /// is how many lines a cell needs at a given size in its own column. The
    /// first size where every row fits its share wins, and the floor is a size
    /// that is still a table rather than a diagram of text.
    private func fitTableText(_ grid: [[String]], widths: [EMU],
                              height: EMU, style: DeckStyle) -> Double {
        let clampedPad = Swift.min(Swift.max(0, style.spacing.xs.rawValue), OOXMLBounds.coordinate.upperBound)
        let padEMU = 2 * clampedPad
        let padPt = Double(padEMU) / Double(EMU.perPoint)
        let rowBudgetPt = Swift.max(
            0,
            Double(height.rawValue) / Double(Swift.max(1, grid.count)) / Double(EMU.perPoint) - padPt
        )
        let headingBase = style.type(.heading)
        let bodyBase = style.type(.body)
        for size in Array(Set([bodyBase.sizePt, 20, 18, 16, 14, 12, 11])).sorted(by: >) {
            var bodyText = bodyBase
            bodyText.sizePt = Swift.min(bodyBase.sizePt, size)
            var headerText = headingBase
            headerText.sizePt = Swift.min(headingBase.sizePt, size)
            let fits = grid.enumerated().allSatisfy { rowIdx, row in
                let cellStyle = rowIdx == 0 ? headerText : bodyText
                let lineHeight = cellStyle.sizePt * Swift.min(cellStyle.lineHeight, 1.25)
                let tallest = row.enumerated().map { column, cell -> Int in
                    guard column < widths.count else { return 1 }
                    let usableWidth = EMU(Swift.max(EMU.perPoint, widths[column].rawValue - padEMU))
                    return estimatedLines(cell, style: cellStyle, width: usableWidth)
                }.max() ?? 1
                return Double(tallest) * lineHeight <= rowBudgetPt
            }
            if fits { return size }
        }
        return 11
    }

    /// Split `total` across columns in proportion to each column's longest cell,
    /// clamped so no column collapses below a readable minimum.
    private static func proportionalWidths(of grid: [[String]], in total: EMU) -> [EMU] {
        let columns = grid.first?.count ?? 0
        guard columns > 0, total.rawValue > 0 else { return [] }
        let longest = (0..<columns).map { column in
            Swift.max(1, grid.map { $0[column].count }.max() ?? 1)
        }
        // A column never drops below half its equal share: proportional widths
        // keep tables readable, but a lone one-character column shouldn't
        // shrink to nothing.
        let equalShare = total.rawValue / columns
        let floorWidth = equalShare / 2
        let flexible = total.rawValue - floorWidth * columns
        let weightTotal = longest.reduce(0, +)
        var widths = longest.map { EMU(floorWidth + flexible * $0 / weightTotal) }
        // Rounding leaves a few EMU over; give them to the widest column so the
        // table spans the content rect exactly.
        let used = widths.reduce(0) { $0 + $1.rawValue }
        if let widest = longest.firstIndex(of: longest.max() ?? 0), used < total.rawValue {
            widths[widest] = EMU(widths[widest].rawValue + (total.rawValue - used))
        }
        return widths
    }

    // MARK: - Private layout helpers

    /// A blank, placeholder-free slide bound to a single layout — the canvas all
    /// free-shape builders paint on.
    private func blankCanvas() throws -> Slide { try slides.add() }

    /// A canvas bound to a layout that declares a title.
    ///
    /// The builders draw every shape themselves, so they do not want the
    /// layout's placeholder *shapes* — but they do need the binding, or the
    /// title they mark has nothing to inherit from. Falls back to whatever
    /// exists in a deck whose master was replaced by a template.
    private func titledCanvas(type: String) throws -> Slide {
        let available = layouts
        guard let layout = available.first(where: { $0.type == type })
                ?? (type == "obj" ? nil : available.first(where: { $0.type == "obj" }))
                ?? (type == "title" ? nil : available.first(where: { $0.type == "title" })) else {
            return try blankCanvas()
        }
        return try slides.addBound(to: layout)
    }

    private func deckGrid(_ style: DeckStyle) -> Grid {
        Grid(in: bounds, columns: 12, rows: 12, gutter: style.gutter, margin: style.margin)
    }

    /// Where a side image goes on a slide that reserved room for one — the
    /// right-hand five columns, clear of the title band.
    ///
    /// Derived from the same grid the builders lay text on, and published so
    /// the code that *places* the picture uses the identical rect to the code
    /// that *made room* for it. A caller computing its own panel from slide
    /// fractions is how text and image come to overlap: Lectern's did, at
    /// 55.5% of the slide width, while `sectionSlide`'s subtitle ran nine
    /// columns wide and straight underneath it.
    func sideImagePanel(_ side: SideImage = .right, belowHeaderOf slide: Slide? = nil, style: DeckStyle? = nil) -> Rect {
        let s = style ?? self.style
        let span = 12 - Self.sideImageColumn
        let panel = deckGrid(s).cell(column: side == .right ? Self.sideImageColumn : 0,
                                    row: 2, columnSpan: span, rowSpan: 9)
        guard let slide, let title = slide.title, let frame = slide.effectiveFrame(of: title) else { return panel }
        let top = Swift.max(panel.minY, frame.maxY + .points(20))
        return Rect(x: panel.x, y: top, width: panel.width, height: Swift.max(.zero, panel.maxY - top))
    }

    /// First column belonging to the side image. Text on a reserving slide
    /// stops here; `sideImagePanel` starts here.
    static let sideImageColumn = 7

    /// A content slide with the background painted; returns the slide.
    private func startContentSlide(_ style: DeckStyle) throws -> Slide {
        let slide = try titledCanvas(type: "obj")
        try slide.setBackground(.solid(style.background))
        return slide
    }

    /// Place an optional kicker + a title across the top rows; return the content
    /// rect below them.
    private func header(on slide: Slide, kicker: String?, title: String, style: DeckStyle,
                        lead: String? = nil,
                        reservingSideImage: Bool = false,
                        imageSide: SideImage = .right) throws -> Rect {
        let head = try placeHeader(on: slide, kicker: kicker, title: title, style: style,
                                   reservingSideImage: reservingSideImage, imageSide: imageSide)
        let grid = deckGrid(style)
        let span = reservingSideImage ? Self.sideImageColumn : 12
        let column = reservingSideImage && imageSide == .left ? 12 - Self.sideImageColumn : 0
        let region = grid.cell(column: column, row: 0, columnSpan: span, rowSpan: 12)
        var y = head.contentY
        if let lead, let plan = leadLayout(lead, below: y, in: region, style: style) {
            try placeLead(lead, plan, on: slide, style: style)
            y = plan.contentY
        }
        return Rect(x: region.x, y: y, width: region.width, height: Swift.max(.zero, region.maxY - y))
    }

    /// Room for the sentence under a title, and where content may start below it.
    private func leadLayout(_ lead: String?, below y: EMU, in region: Rect, style: DeckStyle)
        -> (style: DeckStyle, band: Rect, contentY: EMU)? {
        guard let lead, !lead.isEmpty else { return nil }
        let leadStyle = style.with(.subhead) { $0.sizePt = Swift.min($0.sizePt, 17); $0.lineHeight = Swift.min($0.lineHeight, 1.2) }
        let ts = leadStyle.type(.subhead)
        let height = reservedHeight(lead, style: ts, width: region.width, pitch: 1.3) + 6
        let band = Rect(x: region.x, y: y, width: region.width, height: .points(height))
        return (leadStyle, band, band.maxY + .points(14))
    }

    private func placeLead(_ lead: String, _ plan: (style: DeckStyle, band: Rect, contentY: EMU),
                           on slide: Slide, style: DeckStyle) throws {
        try slide.addText(lead, in: plan.band, role: .subhead, style: plan.style, color: style.mutedInk, anchor: .top)
    }

    private func headerLayout(kicker: String?, title: String, style: DeckStyle)
        -> (titleStyle: DeckStyle, band: Rect, contentRow: Int, titleWraps: Bool, contentY: EMU) {
        let grid = deckGrid(style)
        let columns = 11
        let column = 0
        let titleRow = kicker == nil ? 0 : 1
        let original = grid.cell(column: column, row: titleRow, columnSpan: columns, rowSpan: 2)
        let fitted = fitSize([title], font: style.type(.title).font,
                             candidates: [style.type(.title).sizePt, 34, 30],
                             maxLines: 2, lineWidth: original.width,
                             fallback: title.count > 60 ? 30.0 : (title.count > 36 ? 34.0 : style.type(.title).sizePt))
        func measured(_ size: Double) -> (style: DeckStyle, lines: Int, height: Double) {
            let titleStyle = style.with(.title) { $0.sizePt = Swift.min($0.sizePt, size) }
            let ts = titleStyle.type(.title)
            return (titleStyle, estimatedLines(title, style: ts, width: original.width),
                    reservedHeight(title, style: ts, width: original.width, pitch: Swift.max(1.2, ts.lineHeight * 1.2)) + 6)
        }
        // Set very large, a title can take more than half the slide and leave
        // too little for what it introduces, even if there is none.
        var (titleStyle, lines, height) = measured(fitted)
        let half = grid.content.height.points / 2
        if height > half { (titleStyle, lines, height) = measured(Swift.max(30, titleStyle.type(.title).sizePt * half / height)) }
        let band = Rect(x: original.x, y: original.y, width: original.width, height: .points(height))
        let y = band.maxY + .points(20)
        let row = (0...11).first { grid.cell(column: column, row: $0).y >= y } ?? 11
        return (titleStyle, band, row, lines > 1, y)
    }

    /// Reserve the title's measured height before positioning its divider or
    /// body. A three-line title requires three lines of space, not a wrap flag.
    private func placeHeader(on slide: Slide, kicker: String?, title: String,
                             style: DeckStyle,
                             reservingSideImage: Bool = false,
                             imageSide: SideImage = .right) throws -> (contentRow: Int, titleWraps: Bool, contentY: EMU) {
        let grid = deckGrid(style)
        // The headline belongs to the slide, not either body column.
        let columns = 11
        let column = 0
        if let kicker {
            try slide.addKicker(kicker, in: grid.cell(column: column, row: 0, columnSpan: columns), style: style)
        }
        let layout = headerLayout(kicker: kicker, title: title, style: style)
        try slide.addText(title, in: layout.band, role: .title, style: layout.titleStyle, anchor: .top).markAsPlaceholder(type: "title")
        let rule = style.mutedInk.mixed(with: style.background, amount: 0.72)
        try slide.shapes.addShape(.rectangle,
            frame: Rect(x: layout.band.x, y: layout.band.maxY + .points(4), width: layout.band.width, height: .points(1)), fill: .solid(rule))
        return (layout.contentRow, layout.titleWraps, layout.contentY)
    }

    /// Deterministic wrap estimate. With the style's font registered in
    /// `fonts`, the count is measured (real advance widths); otherwise it's
    /// estimated at an average glyph width of 0.52 × point size (a touch wider
    /// than most text faces, so the estimate errs toward reserving space
    /// rather than colliding).
    private func estimatedLines(_ text: String, style: TextStyle, width: EMU) -> Int {
        let widthPt = Double(width.rawValue) / Double(EMU.perPoint)
        let lines: Int
        if let metrics = fonts.metrics(for: style.font) {
            lines = TextMeasurer(metrics).wrap(text, pointSize: style.sizePt, width: widthPt * (style.bold ? 0.92 : 1)).count
        } else {
            let charsPerLine = Swift.max(1.0, widthPt / (0.52 * style.sizePt))
            lines = Int((Double(text.count) / charsPerLine).rounded(.up))
        }
        return Swift.max(lines, eastAsianLayout(text, style: style, width: width)?.lines.count ?? 0)
    }

    /// The height to reserve for text: its estimated lines at `pitch`, but no
    /// less than East Asian text takes.
    private func reservedHeight(_ text: String, style: TextStyle, width: EMU, pitch: Double) -> Double {
        Swift.max(Double(Swift.max(1, estimatedLines(text, style: style, width: width))) * style.sizePt * pitch,
                  eastAsianLayout(text, style: style, width: width)?.contentHeight ?? 0)
    }

    /// East Asian text as it is written and laid out, or nil for text without
    /// any. Its characters are wider than the estimate assumes, and punctuation
    /// decides where a line of them ends.
    private func eastAsianLayout(_ text: String, style: TextStyle, width: EMU) -> RichTextLayout? {
        guard text.unicodeScalars.contains(where: { TextShaper.eastAsianWidth($0.value) == 1 }) else { return nil }
        let body = XML.Element("p:txBody", children: [.element(XML.Element("a:bodyPr",
            attributes: [("lIns", "0"), ("tIns", "0"), ("rIns", "0"), ("bIns", "0")]))])
        let paragraph = TextFrame(txBody: body, part: Part(uri: PackURI("/estimate"), contentType: "", blob: Data())).addParagraph()
        paragraph.addRun(style.uppercase ? text.uppercased() : text)
        paragraph.apply(style)
        return RichTextLayout(textBody: body, width: Double(width.rawValue) / Double(EMU.perPoint), height: 1e9, fonts: fonts, theme: theme)
    }

    /// The largest of `candidates` at which every string in `texts` wraps to
    /// at most `maxLines` lines in `lineWidth` — measured with real metrics
    /// when `font` is registered in the deck's `fonts`. Unregistered fonts use
    /// `fallback` (each call site's calibrated character-count ladder), so a
    /// deck built without registered fonts is byte-identical to before the
    /// metrics engine existed.
    func fitSize(_ texts: [String], font: String, candidates: [Double],
                         maxLines: Int, lineWidth: EMU,
                         fallback: @autoclosure () -> Double) -> Double {
        guard let metrics = fonts.metrics(for: font) else { return fallback() }
        let widthPt = Double(lineWidth.rawValue) / Double(EMU.perPoint)
        let measurer = TextMeasurer(metrics)
        for size in candidates.sorted(by: >) {
            let fits = texts.allSatisfy {
                measurer.wrap($0, pointSize: size, width: widthPt).count <= maxLines
            }
            if fits { return size }
        }
        return candidates.min() ?? fallback()
    }
}
