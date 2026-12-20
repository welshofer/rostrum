import Foundation

// Footer text, slide numbers, and dates — dropped as small text boxes in the
// bottom band of each slide. Numbers/dates use a live `a:fld` run so PowerPoint
// keeps them dynamic; field GUIDs are derived deterministically (byte-stable).
// Slide-XML-only: no master/layout placeholder wiring, no new parts.

extension Slide {
    /// What this slide is actually painted with, as far as text drawn on top
    /// of it is concerned.
    ///
    /// Furniture is added after the builders have set backgrounds, so asking
    /// the slide is the difference between "legible on the deck's canvas" and
    /// "legible on this slide".
    enum Backdrop {
        case canvas                 // no explicit background; the deck's own
        case solid(Color)           // a section field, a coloured panel
        case picture                // a photograph: texture, not a flat tone
    }

    var backdrop: Backdrop {
        switch effectiveBackground {
        case .none:
            return .canvas
        case .solid(let color), .gradient(let color):
            return .solid(color)
        case .picture:
            return .picture
        }
    }
}

public extension Presentation {
    /// A source or citation line along the bottom-left of one slide.
    ///
    /// Sits in the same band as the running footer but hard left, where a
    /// reader looks for provenance and not before. Quiet by construction: a
    /// citation that competes with the content it supports is worse than none,
    /// and this is the line that makes a claim checkable.
    @discardableResult
    func addSource(_ text: String, to slide: Slide, style: DeckStyle? = nil) throws -> Shape {
        let s = style ?? self.style
        let b = bounds
        // Aligned with the content margin, not the slide edge: a citation
        // touching the trim reads as a printing accident.
        let left = b.minX + s.margin
        let frame = Rect(x: left, y: b.maxY - .inches(0.55),
                         width: Swift.max(EMU.inches(1), b.midX - .inches(2.6) - left),
                         height: .inches(0.35))
        // One line: a citation that wraps stops reading as a margin note and
        // starts competing with the footer beside it.
        let fitted = fitSize([text], font: s.type(.caption).font,
                             candidates: [10, 9, 8], maxLines: 1, lineWidth: frame.width,
                             fallback: text.count > 64 ? 8 : (text.count > 46 ? 9 : 10))
        let sourceStyle = s.with(.caption) { $0.sizePt = Swift.min($0.sizePt, fitted) }
        return try slide.addText(text, in: frame, role: .caption, style: sourceStyle,
                                 color: furnitureColor(on: slide, style: s),
                                 align: .left, anchor: .middle)
    }

    /// Add a live slide-number field to the bottom-right of every slide.
    @discardableResult
    func showSlideNumbers(from firstSlide: Int = 0, style: DeckStyle? = nil) throws -> Presentation {
        let s = style ?? self.style
        let b = bounds
        let frame = Rect(x: b.maxX - .inches(1.3), y: b.maxY - .inches(0.55),
                         width: .inches(1.0), height: .inches(0.35))
        try forEachSlide(from: firstSlide) { index, slide in
            try slide.shapes.addFieldBox(type: "slidenum", text: String(index + 1), frame: frame,
                                         style: s, align: .right,
                                         color: furnitureColor(on: slide, style: s))
        }
        return self
    }

    /// Add a live date field to the bottom-left of every slide.
    @discardableResult
    func showDate(from firstSlide: Int = 0, style: DeckStyle? = nil) throws -> Presentation {
        let s = style ?? self.style
        let b = bounds
        let frame = Rect(x: b.minX, y: b.maxY - .inches(0.55), width: .inches(2.4), height: .inches(0.35))
        try forEachSlide(from: firstSlide) { _, slide in
            try slide.shapes.addFieldBox(type: "datetime", text: "2020-01-01", frame: frame,
                                         style: s, align: .left,
                                         color: furnitureColor(on: slide, style: s))
        }
        return self
    }

    /// Add footer text to the bottom-center of every slide.
    @discardableResult
    func footer(_ text: String, from firstSlide: Int = 0,
                style: DeckStyle? = nil) throws -> Presentation {
        let s = style ?? self.style
        let b = bounds
        // The band between the date and the slide number, not a fixed 5in: a
        // deck title is as long as it is, and 63 characters needed 567pt of a
        // 360pt box.
        let width = Swift.max(EMU.inches(2), b.width - .inches(3.4))
        let frame = Rect(x: b.midX - width / 2.0, y: b.maxY - .inches(0.55),
                         width: width, height: .inches(0.35))
        // Furniture, not content. The caption role is sized for captions —
        // 18pt in some designs — which is far too big for a running footer and
        // was never fitted to the box it had to sit in.
        let fitted = fitSize([text], font: s.type(.caption).font,
                             candidates: [furnitureSizePt, 10, 9],
                             maxLines: 1, lineWidth: width,
                             fallback: text.count > 70 ? 9 : (text.count > 48 ? 10 : furnitureSizePt))
        let furniture = s.with(.caption) { $0.sizePt = Swift.min($0.sizePt, fitted) }
        try forEachSlide(from: firstSlide) { _, slide in
            try slide.addText(text, in: frame, role: .caption, style: furniture,
                              color: furnitureColor(on: slide, style: s), align: .center, anchor: .middle)
        }
        return self
    }

    /// Running furniture sits below the smallest thing a design calls text;
    /// it is there to be found, not read.
    private var furnitureSizePt: Double { 11 }

    /// The colour furniture should take on `slide`.
    ///
    /// Muted ink is right on a flat canvas — it is what makes a footer read as
    /// furniture rather than content. Over a photograph it is just washed out,
    /// whatever its contrast ratio says, because the eye is fighting texture
    /// rather than a tone; there, full-strength ink is the legible choice. A
    /// section slide painted with an accent field is a third case again: the
    /// deck's muted ink was picked against the canvas, not against that field.
    internal func furnitureColor(on slide: Slide, style s: DeckStyle) -> Color {
        switch slide.backdrop {
        case .canvas:
            return s.mutedInk
        case .picture:
            return s.textColor(on: s.background)
        case .solid(let fill):
            let ink = s.textColor(on: fill)
            // Keep the quieter tone when it still carries on this field.
            return s.mutedInk.contrastRatio(with: fill) >= 4.5 ? s.mutedInk : ink
        }
    }

    /// `firstSlide` skips the opener: a title slide already says what the deck
    /// is, so a footer repeating it and a "1" under it are noise.
    private func forEachSlide(from firstSlide: Int = 0, _ body: (Int, Slide) throws -> Void) throws {
        let start = Swift.max(0, firstSlide)
        for (offset, entry) in slides.indexedSnapshot(from: start).enumerated() {
            try body(start + offset, entry.get())
        }
    }
}

extension ShapeCollection {
    /// A small text box carrying a live field (`a:fld`) — slide number or date.
    @discardableResult
    func addFieldBox(type: String, text: String, frame: Rect, style: DeckStyle,
                     align: TextAlignment, color: Color? = nil) throws -> Shape {
        var existingIDs: Set<String> = []
        if let root = try? part.dom() {
            var stack = [root]
            while let el = stack.popLast() {
                if el.name == "a:fld", let id = el[attribute: "id"] {
                    existingIDs.insert(id)
                    existingIDs.insert(id.uppercased())
                }
                for child in el.childElements { stack.append(child) }
            }
        }
        let box = try addTextBox(frame)
        let tf = box.textFrame!
        tf.setMargins(left: .zero, top: .zero, right: .zero, bottom: .zero)
        tf.verticalAnchor = .middle
        tf.clear()
        let paragraph = tf.addParagraph()
        paragraph.alignment = align

        let caption = style.type(.caption)
        let fld = XML.Element("a:fld", attributes: [
            ("id", SectionGUID.make(name: "\(type):\(part.uri.value)", index: 0, avoiding: existingIDs)),
            ("type", type),
        ])
        let rawPt = caption.sizePt
        let clampedPt = rawPt.isFinite ? Swift.min(Swift.max(rawPt, 1.0), 4000.0) : 11.0
        let sizeHundredths = Swift.min(Swift.max(Int((clampedPt * 100).rounded()), 100), 400_000)
        let rPr = XML.Element("a:rPr", attributes: [("lang", "en-US"), ("sz", String(sizeHundredths))])
        let fill = XML.Element("a:solidFill")
        fill.appendElement((color ?? style.mutedInk).srgbElement())
        rPr.appendElement(fill)                                   // a:solidFill before a:latin (schema order)
        rPr.appendElement(XML.Element("a:latin", attributes: [("typeface", caption.font)]))
        fld.appendElement(rPr)
        let t = XML.Element("a:t")
        t.children = [.text(text)]
        fld.appendElement(t)
        paragraph.p.appendElement(fld)                           // a:pPr (from alignment) then a:fld
        part.markDirty()
        return box
    }
}
