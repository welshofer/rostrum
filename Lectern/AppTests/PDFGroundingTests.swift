import AppKit
import CoreText
import Foundation
import PDFKit
import Testing
@testable import Lectern

@Suite struct PDFGroundingTests {
    /// One page per element; `nil` is a page with nothing selectable on it.
    private func pdf(_ pages: [String?]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Grounding-\(UUID().uuidString).pdf")
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        for page in pages {
            context.beginPDFPage(nil)
            if let page {
                let text = NSAttributedString(string: page, attributes: [.font: NSFont.systemFont(ofSize: 6)])
                context.textPosition = CGPoint(x: 36, y: 700)
                CTLineDraw(CTLineCreateWithAttributedString(text), context)
            }
            context.endPDFPage()
        }
        context.closePDF()
        return url
    }

    @Test func aLongDocumentSaysWhichPagesWereUsed() async throws {
        // 100 characters a page, so 1,350 runs out partway through page 14.
        let pages = (1...30).map { String("Page \($0) " + String(repeating: "word ", count: 20)).prefix(99) + "." }
        let url = try pdf(pages.map(String.init))
        defer { try? FileManager.default.removeItem(at: url) }
        let source = try #require(await PDFGrounding.extract(from: url, limit: 1_350))
        #expect(source.summary == "Using pages 1–14 of 30")
        #expect(source.text.count == 1_350)
        #expect(source.text.contains("Page 14 ") && !source.text.contains("Page 15 "))

        // Pages 1 to 13 and the breaks between them take 1,312 characters. The
        // card must not claim page 14 when there was no room for any of it.
        for (limit, last) in [(1_312, 13), (1_313, 13), (1_314, 14)] {
            let full = try #require(await PDFGrounding.extract(from: url, limit: limit))
            #expect(full.summary == "Using pages 1–\(last) of 30" && full.text.count <= limit)
        }

        let whole = try #require(await PDFGrounding.extract(from: url))
        #expect(whole.summary == "Using all 30 pages" && !whole.truncated)
        #expect(whole.text.contains("Page 30 "))
    }

    @Test func pagesWithoutSelectableTextAreMentioned() async throws {
        let mixed = try pdf(["First page", nil, "Third page"])
        let single = try pdf(["Only page"])
        let scan = try pdf([nil, nil])
        defer { for url in [mixed, single, scan] { try? FileManager.default.removeItem(at: url) } }
        #expect(await PDFGrounding.extract(from: mixed)?.summary == "Using 2 of 3 pages · 1 has no selectable text")
        #expect(await PDFGrounding.extract(from: single)?.summary == "Using 1 page")
        #expect(await PDFGrounding.extract(from: scan) == nil)
    }

    /// The card kept the earlier PDF and said nothing, so a deck could be
    /// written from the wrong document.
    @MainActor
    @Test func aFailedReplacementSaysWhyAndWhatIsStillInUse() async throws {
        let context = try AppStateTestContext()
        defer { context.remove() }
        let report = try pdf(["Quarterly numbers"]), scan = try pdf([nil])
        let locked = FileManager.default.temporaryDirectory.appendingPathComponent("Locked-\(UUID().uuidString).pdf")
        defer { for url in [report, scan, locked] { try? FileManager.default.removeItem(at: url) } }
        try #require(PDFDocument(url: report)?.write(to: locked, withOptions: [
            .userPasswordOption: "secret", .ownerPasswordOption: "secret"]) == true)
        let app = context.app

        await app.attachPDF(scan)
        #expect(app.groundingError == "“\(scan.lastPathComponent)” has no selectable text (scans need OCR).")
        await app.attachPDF(report)
        #expect(app.groundingError == nil && app.grounding?.name == report.lastPathComponent)
        await app.attachPDF(locked)
        #expect(app.groundingError?.contains("is password-protected") == true)
        #expect(app.groundingError?.hasSuffix("Still using “\(report.lastPathComponent)”.") == true)
        let picture = FileManager.default.temporaryDirectory.appendingPathComponent("Chart-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: picture) }
        try Data("not a PDF".utf8).write(to: picture)
        await app.attachPDF(picture)
        #expect(app.groundingError == "“\(picture.lastPathComponent)” could not be opened as a PDF. Still using “\(report.lastPathComponent)”.")
        #expect(app.grounding?.text == "Quarterly numbers")
    }
}
