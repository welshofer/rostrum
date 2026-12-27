import Rostrum

extension RichTextLayout {
    /// The height of plain text when the host lays out each paragraph as a
    /// whole, but never less than this layout needs. Nil for other text, or if
    /// the host cannot measure it.
    ///
    /// The engines measure every line by itself, which can count too many: the
    /// host wraps a line once more when its face is wider than this layout
    /// assumed, and without metrics for a font every line here is a guess. A
    /// headline of two lines counted as three.
    func hostHeight(defaultFont: String, measure: (TextMeasureRequest) -> Double?) -> Double? {
        guard let plainParagraphs else { return nil }
        var result = contentHeight
        for paragraph in plainParagraphs {
            let style = paragraph.style
            guard let height = measure(TextMeasureRequest(text: paragraph.text, font: style.fontFamily ?? defaultFont,
                size: style.fontSize, bold: style.bold, italic: style.italic, tracking: style.tracking, width: paragraph.width)),
                height.isFinite, height > 0 else { return nil }
            // The host knows nothing of the line spacing. Lines closer than
            // single count as single, as they do one by one.
            result += max(0, height * max(1, paragraph.lineSpacing) - paragraph.height)
        }
        return result
    }
}
