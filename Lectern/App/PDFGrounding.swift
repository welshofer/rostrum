import Foundation
import PDFKit

/// Extracts text from a dropped PDF to ground generation (§7.4). The first rung of
/// the ladder: raw text, capped so a huge document can't blow the context window.
/// Runs off-main (I6); the extracted text becomes `DeckRequest.groundingText`.
enum PDFGrounding {
    /// About 50,000 tokens. Current models accept far more; this bounds what one
    /// attachment can add to the cost of a deck.
    static let maxChars = 200_000

    struct Source: Sendable, Equatable {
        var name: String
        var text: String
        var pageCount: Int
        var truncated: Bool
        /// The last page any text was taken from, or `nil` when every page was read.
        var lastPage: Int?
        /// Pages up to there that had no selectable text, such as scans.
        var blankPages = 0

        /// Which pages the deck will draw on, for the card.
        var summary: String {
            let blank = blankPages == 0 ? ""
                : " · \(blankPages) \(blankPages == 1 ? "has" : "have") no selectable text"
            if truncated {
                return "Using pages 1–\(lastPage ?? pageCount) of \(pageCount)" + blank
            }
            if blankPages > 0 { return "Using \(pageCount - blankPages) of \(pageCount) pages" + blank }
            return pageCount == 1 ? "Using 1 page" : "Using all \(pageCount) pages"
        }
    }

    /// Why `extract` found nothing, to follow the file's name in a sentence.
    static func problem(with url: URL) async -> String {
        guard let document = PDFDocument(url: url) else { return "could not be opened as a PDF." }
        if document.isLocked { return "is password-protected. Save a copy without the password and try again." }
        return "has no selectable text (scans need OCR)."
    }

    /// Returns `nil` for an image-only / unreadable PDF (no extractable text).
    static func extract(from url: URL, limit: Int = maxChars) async -> Source? {
        guard !Task.isCancelled else { return nil }
        let worker = Task.detached(priority: .userInitiated) { () -> Source? in
            guard !Task.isCancelled else { return nil }
            guard let doc = PDFDocument(url: url) else { return nil }
            // Counted as pages are added: `text.count` walks the whole string,
            // so asking for it on every page of a long report is quadratic.
            var text = "", characters = 0, truncated = false
            var lastPage = 0, blankPages = 0, blankSinceLastPage = 0
            for i in 0..<doc.pageCount {
                guard !Task.isCancelled else { return nil }
                let page = doc.page(at: i)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !page.isEmpty else { blankSinceLastPage += 1; continue }
                let separator = text.isEmpty ? "" : "\n"
                let used = page.prefix(max(0, limit - characters - separator.count))
                truncated = used.count < page.count
                if !used.isEmpty {
                    text += separator + used
                    characters += separator.count + used.count
                    blankPages += blankSinceLastPage
                    blankSinceLastPage = 0
                    lastPage = i + 1
                }
                if truncated { break }
            }
            guard !Task.isCancelled, !text.isEmpty else { return nil }
            if !truncated { blankPages += blankSinceLastPage }
            return Source(name: url.lastPathComponent,
                          text: text,
                          pageCount: doc.pageCount,
                          truncated: truncated,
                          lastPage: truncated ? lastPage : nil,
                          blankPages: blankPages)
        }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }
}
