import Foundation
import Testing
@testable import Rostrum
@testable import RostrumLayout

@Suite("Table pagination and rotated cell measurement fidelity")
struct TablePaginationAndRotatedFidelityTests {
    private func fixture() throws -> Presentation {
        let deck = try Presentation()
        deck.theme.minorFont = "DejaVu Sans"
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("RostrumTests/Fixtures/NativeGlyphPlacement/eligibility/fonts")
        for face in ["DejaVuSans", "DejaVuSans-Bold", "DejaVuSans-Oblique"] {
            try deck.fonts.register(contentsOf: directory.appendingPathComponent(face + ".ttf"))
        }
        return deck
    }

    @Test func planTablePagesPreservesColumnSizingOnEachPage() throws {
        let deck = try fixture()
        let engine = TemplateLayoutEngine(presentation: deck)
        let rows = [["Metric", "Notes"]] + (1...30).map { i in
            ["M\(i)", "Detailed observation row \(i) carrying enough text to span multiple pages."]
        }
        let constraints = [TableColumnConstraint(minimum: .points(90)), TableColumnConstraint()]
        let content = TemplateTableContent(rows: rows, columnSizing: .measured(constraints: constraints))
        let plan = try engine.planTablePages(title: "Measured Sizing", table: content)
        #expect(plan.pages.count > 1)
        for page in plan.pages {
            let pageContent = try #require(page.slide.tableContent)
            if case .measured(let preserved) = pageContent.columnSizing {
                #expect(preserved.count == constraints.count)
                #expect(preserved[0].minimum == .points(90))
            } else {
                Issue.record("Expected page.slide.tableContent.columnSizing to preserve .measured, got \(pageContent.columnSizing)")
            }
        }
    }

    @Test func composeTablePagesRejectsStaleObjectSlotIndexWithoutMutation() throws {
        let deck = try fixture()
        let engine = TemplateLayoutEngine(presentation: deck)
        let rows = [["Item", "Detail"]] + (1...25).map { i in
            ["Row \(i)", "Some body content for pagination check \(i)."]
        }
        let plan = try engine.planTablePages(title: "Slot Index Guard", table: TemplateTableContent(rows: rows))
        #expect(plan.pages.count > 1)

        // Mutate the chosen layout so the object placeholder keeps the exact same frame
        // (inherited from master body placeholder), but switches idx from 1 to 7.
        let layout = plan.pages[0].slide.layout
        let oldIndex = try #require(plan.pages[0].slide.objectSlot?.index)
        let layoutDOM = try layout.part.dom()
        let spTree = try #require(layoutDOM.firstChild(named: "p:cSld")?.firstChild(named: "p:spTree"))
        var mutated = false
        for sp in spTree.children(named: "p:sp") {
            if let ph = sp.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:nvPr")?.firstChild(named: "p:ph"),
               (Int(ph[attribute: "idx"] ?? "0") ?? 0) == oldIndex {
                ph[attribute: "idx"] = "7"
                mutated = true
                break
            }
        }
        #expect(mutated)
        layout.part.markDirty()

        let slidesBefore = deck.slides.count
        #expect(throws: LayoutError.self) {
            _ = try engine.composeTablePages(plan)
        }
        #expect(deck.slides.count == slidesBefore)
    }

    @Test func composeTablePagesDeepCopiesPreparedBodiesAcrossSlides() throws {
        let deck = try fixture()
        let engine = TemplateLayoutEngine(presentation: deck)
        let rows = [["Item", "Detail"]] + (1...32).map { i in
            ["Row \(i)", "Paragraph \(i) with sufficient words to require multiple continuation slides."]
        }
        let plan = try engine.planTablePages(
            title: "Shared Title",
            table: TemplateTableContent(rows: rows, columnSizing: .measured()),
            caption: "Repeated caption"
        )
        #expect(plan.pages.count >= 2)
        let slides = try engine.composeTablePages(plan)
        #expect(slides.count == plan.pages.count)
        // Mutating page 0's title must not alias or mutate page 1's title XML element.
        slides[0].title?.textFrame?.text = "Edited First Page Only"
        #expect(slides[1].title?.textFrame?.text == "Shared Title")
        #expect(try deck.validate().isEmpty)
    }

    @Test func rotatedTableCellMeasurementReportsActualOccupiedWidthOnHorizontalOverflow() throws {
        let deck = try fixture()
        let table = try deck.slides[0].shapes.addTable(rows: 1, columns: 1, frame: deck.bounds)
        table.setLayoutContents([["Rotated overflow cell"]], font: "DejaVu Sans", size: 18)
        table.clearBuiltInStyle()
        try table.cell(0, 0).textDirection = .vertical

        var source = try TableLayoutSource(table: table, theme: deck.theme)
        let input = try #require(TableCellInput.resolve(source: &source, row: 0, column: 0, pagination: false).first)
        let narrow = EMU.points(12)
        let result = RotatedTableCellMeasurement(input: input, width: narrow, fonts: deck.fonts, theme: deck.theme)
        #expect(result.issues.contains(.horizontalOverflow))
        #expect(result.occupiedWidth > narrow, "Expected actual occupiedWidth > \(narrow), got \(result.occupiedWidth)")
    }

    @Test func rotatedTableCellMeasurementHandlesIndentsNowrapAndTrailingSpacesAccurately() throws {
        let deck = try fixture()
        let table = try deck.slides[0].shapes.addTable(rows: 3, columns: 1, frame: deck.bounds)
        table.setLayoutContents([
            ["Indented rotated label"],
            ["NoWrap rotated label"],
            ["Trailing spaces   "],
        ], font: "DejaVu Sans", size: 18)
        table.clearBuiltInStyle()
        for row in 0..<3 { try table.cell(row, 0).textDirection = .vertical270 }
        // Add explicit marL (20pt) and marR (10pt) to row 0.
        let p0 = try #require(table.cell(0, 0).tc.firstChild(named: "a:txBody")?.firstChild(named: "a:p"))
        let pPr0 = p0.getOrAddChild("a:pPr", beforeAnyOf: ["a:r", "a:endParaRPr", "a:extLst"])
        pPr0[attribute: "marL"] = String(EMU.points(20).rawValue)
        pPr0[attribute: "marR"] = String(EMU.points(10).rawValue)
        // Set wrap="none" on rows 1 and 2.
        for row in [1, 2] {
            let bodyPr = try #require(table.cell(row, 0).tc.firstChild(named: "a:txBody")?.firstChild(named: "a:bodyPr"))
            bodyPr[attribute: "wrap"] = "none"
        }

        let engine = TableLayoutEngine(presentation: deck)
        let reuse = try TableColumnMeasurements(table: table, theme: deck.theme)
        let cached = try engine.plan(table, columnWidths: [.points(80)], minimumRowHeight: .points(30), theme: deck.theme, pagination: false, reuse: reuse)
        let fresh = try engine.plan(table, columnWidths: [.points(80)], minimumRowHeight: .points(30), theme: deck.theme)
        #expect(cached.fits && fresh.fits)
        #expect(cached.rowHeights == fresh.rowHeights)
        for row in 0..<3 {
            let text = try #require(table.cell(row, 0).existingTextFrame)
            let frame = Rect(x: .zero, y: .zero, width: .points(80), height: cached.rowHeights[row])
            #expect(text.fitText(in: frame, fonts: deck.fonts, theme: deck.theme).fits)
        }
    }
}
