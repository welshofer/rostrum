import Foundation
import Testing
@testable import Rostrum
@testable import RostrumLayout

@Suite struct TableCoreFidelityAndPerfTests {
    private func fixture(rows: [[String]]) throws -> (Presentation, Table) {
        let deck = try Presentation()
        deck.theme.minorFont = "DejaVu Sans"
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("RostrumTests/Fixtures/NativeGlyphPlacement/eligibility/fonts")
        for face in ["DejaVuSans", "DejaVuSans-Bold", "DejaVuSans-Oblique"] {
            try deck.fonts.register(contentsOf: folder.appendingPathComponent(face + ".ttf"))
        }
        let table = try deck.slides[0].shapes.addTable(
            rows: rows.count, columns: rows[0].count,
            frame: Rect(x: .zero, y: .zero, width: .points(400), height: .points(30 * Double(rows.count))))
        table.setLayoutContents(rows, font: "DejaVu Sans", size: 14)
        return (deck, table)
    }

    @Test func percentageStringLineSpacingReductionIsDetected() throws {
        let (deck, table) = try fixture(rows: [["Header", "Value"], ["Row A", "10"], ["Row B", "20"], ["Row C", "30"]])

        // 1. "20%" must report .lineSpacingReduction
        let bp1 = try #require(table.cell(1, 0).tc.firstChild(named: "a:txBody")?.firstChild(named: "a:bodyPr"))
        bp1.appendElement(XML.Element("a:normAutofit", attributes: [("lnSpcReduction", "20%")]))

        // 2. "12.5%" must report .lineSpacingReduction
        let bp2 = try #require(table.cell(2, 0).tc.firstChild(named: "a:txBody")?.firstChild(named: "a:bodyPr"))
        bp2.appendElement(XML.Element("a:normAutofit", attributes: [("lnSpcReduction", "12.5%")]))

        // 3. "0%" must NOT report .lineSpacingReduction
        let bp3 = try #require(table.cell(3, 0).tc.firstChild(named: "a:txBody")?.firstChild(named: "a:bodyPr"))
        bp3.appendElement(XML.Element("a:normAutofit", attributes: [("lnSpcReduction", "0%")]))

        let engine = TableLayoutEngine(presentation: deck)
        for pagination in [false, true] {
            let plan = try engine.plan(table, columnWidths: [.points(200), .points(200)],
                                       minimumRowHeight: .points(24), theme: deck.theme, pagination: pagination)
            #expect(!plan.fits)
            #expect(plan.cells[1 * 2 + 0].issues.contains(.lineSpacingReduction),
                    "lnSpcReduction='20%' must be flagged (pagination=\(pagination))")
            #expect(plan.cells[2 * 2 + 0].issues.contains(.lineSpacingReduction),
                    "lnSpcReduction='12.5%' must be flagged (pagination=\(pagination))")
            #expect(!plan.cells[3 * 2 + 0].issues.contains(.lineSpacingReduction),
                    "lnSpcReduction='0%' must not be flagged (pagination=\(pagination))")
        }
    }

    @Test func exactIntegerEMUBoundsAndTotalHeightAvoidDoubleDrift() throws {
        let (deck, table) = try fixture(rows: [["A", "B"], ["C", "D"], ["E", "F"]])
        let engine = TableLayoutEngine(presentation: deck)
        let limit = EMU.points(1_000_000)

        // Exact integer residual on minimumRowHeight sums with zero floating-point drift.
        let oddMin = EMU(381_001) // 30 pt + 1 EMU
        let plan = try engine.plan(table, columnWidths: [EMU(2_540_001), EMU(2_539_999)],
                                   minimumRowHeight: oddMin, theme: deck.theme)
        #expect(plan.fits)
        #expect(plan.rowHeights == [oddMin, oddMin, oddMin])
        #expect(plan.totalHeight == EMU(3 * oddMin.rawValue))

        // Width sum exceeding limit by 1 EMU must throw LayoutError.cannotFit.
        #expect(throws: LayoutError.self) {
            _ = try engine.plan(table, columnWidths: [EMU(limit.rawValue / 2 + 1), EMU(limit.rawValue / 2)],
                                minimumRowHeight: .points(24), theme: deck.theme)
        }
        #expect(throws: LayoutError.self) {
            _ = try TableColumnOptimizer.Bounds(
                initial: [EMU(limit.rawValue / 2 + 1), EMU(limit.rawValue / 2)], constraints: [])
        }

        // Row heights whose sum exceeds limit produce totalHeight == limit and fits == false.
        let hugeMin = EMU(limit.rawValue / 2 + 1)
        let overflowPlan = try engine.plan(table, columnWidths: [.points(200), .points(200)],
                                           minimumRowHeight: hugeMin, theme: deck.theme)
        #expect(!overflowPlan.fits)
        #expect(overflowPlan.totalHeight == limit)
    }

    @Test func paginationThreeProbesMatchAllNativeStyleRegionsAndReuseParity() throws {
        let rows = [["Header", "Notes", "Status"]] + (1...12).map {
            ["Item \($0)", "A moderately long note that wraps across multiple lines when narrow.", $0 % 2 == 0 ? "Done" : "Open"]
        }
        let (deck, table) = try fixture(rows: rows)
        // Enable firstRow, lastRow, bandRow, firstCol, lastCol, bandCol with distinct styles.
        let styleDef = try XML.parse(Data("""
        <a:tblStyle xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" styleId="\(Table.defaultStyleGUID)" styleName="AllRegions">
          <a:wholeTbl><a:tcTxStyle b="off" i="off"/></a:wholeTbl>
          <a:band1H><a:tcTxStyle b="on"/></a:band1H>
          <a:band2H><a:tcTxStyle i="on"/></a:band2H>
          <a:lastRow><a:tcTxStyle b="on" i="on"/></a:lastRow>
          <a:firstRow><a:tcTxStyle b="on"/></a:firstRow>
        </a:tblStyle>
        """.utf8))
        try table.setStyleDefinition(styleDef)
        if let tblPr = table.tbl.firstChild(named: "a:tblPr") {
            tblPr[attribute: "lastRow"] = "1"
            tblPr[attribute: "bandRow"] = "1"
            tblPr[attribute: "firstRow"] = "1"
        }

        let engine = TableLayoutEngine(presentation: deck)
        let reuse = try TableColumnMeasurements(table: table, theme: deck.theme)
        for widths in [[EMU.points(80), .points(220), .points(100)],
                       [.points(80), .points(160), .points(160)],
                       [.points(100), .points(200), .points(100)],
                       [.points(80), .points(220), .points(100)]] {
            let uncached = try engine.plan(table, columnWidths: widths, minimumRowHeight: .points(30),
                                           theme: deck.theme, pagination: true)
            let cached = try engine.plan(table, columnWidths: widths, minimumRowHeight: .points(30),
                                         theme: deck.theme, pagination: true, reuse: reuse)
            #expect(cached.rowHeights == uncached.rowHeights)
            #expect(cached.totalHeight == uncached.totalHeight)
            #expect(cached.fits == uncached.fits)
            #expect(cached.cells.map(\.requiredHeight) == uncached.cells.map(\.requiredHeight))
            #expect(cached.cells.map(\.issues) == uncached.cells.map(\.issues))
        }
        #expect(reuse.reusedCells > 0)
    }

    @Test func rotatedCellRecheckAndRowSpanReuseMatchUncachedPlan() throws {
        let rows = [
            ["ColA", "ColB", "ColC"],
            ["Rotated label", "Short", "A very long paragraph in the neighbor column that forces row one taller than the rotated cell alone requires."],
            ["Second", "Merged", "Another line of normal text"],
            ["Third", "", "Final row"],
        ]
        let (deck, table) = try fixture(rows: rows)
        try table.merge(row: 2, column: 1, rowSpan: 2, columnSpan: 1)
        // Rotate cell (1, 0) vertically (vert="vert270")
        let tcPr = try #require(table.cell(1, 0).tc.firstChild(named: "a:tcPr"))
        tcPr[attribute: "vert"] = "vert270"

        let engine = TableLayoutEngine(presentation: deck)
        for pagination in [false, true] {
            let reuse = try TableColumnMeasurements(table: table, theme: deck.theme)
            for widths in [[EMU.points(80), .points(120), .points(200)],
                           [.points(80), .points(180), .points(140)],
                           [.points(80), .points(120), .points(200)]] {
                let expected = try engine.plan(table, columnWidths: widths, minimumRowHeight: .points(30),
                                               theme: deck.theme, pagination: pagination)
                let actual = try engine.plan(table, columnWidths: widths, minimumRowHeight: .points(30),
                                             theme: deck.theme, pagination: pagination, reuse: reuse)
                #expect(actual.rowHeights == expected.rowHeights)
                #expect(actual.totalHeight == expected.totalHeight)
                #expect(actual.fits == expected.fits)
                #expect(actual.cells.map(\.requiredHeight) == expected.cells.map(\.requiredHeight))
                #expect(actual.cells.map(\.issues) == expected.cells.map(\.issues))
            }
        }
    }

    @Test func columnOptimizerRanksExcessWrappingAndCleanDonorsCorrectly() throws {
        // Column 0: narrow clean column with spare width.
        // Column 1: invalid/overflowing narrow column (long unbreakable word).
        // Column 2: tall wrapping column (>30pt excess height).
        let rows = [["Tag", "Identifier", "Narrative"]] + (1...8).map {
            ["T\($0)", "Supercalifragilistic\($0)", "This column contains multi-line narrative prose that wraps well past thirty points when squeezed."]
        }
        let (deck, table) = try fixture(rows: rows)
        let optimizer = TableColumnOptimizer(presentation: deck, table: table, theme: deck.theme,
                                             pagination: true, availableHeight: .points(320), headerRowCount: 1)
        let plan = try optimizer.plan(initial: [.points(200), .points(50), .points(150)], constraints: [])
        #expect(plan.columnWidths.reduce(.zero, +) == .points(400))
        #expect(plan.columnWidths[0] < .points(200))
        #expect(plan.columnWidths[1] > .points(50))
        #expect(plan.fits)
    }

    @Test func tableRowGroupsHandlesOutOfBoundsRangesAndHorizontalOnlyFastPath() throws {
        let horizOnly = try TableRowGroups(merges: [
            TableMergeRegion(row: 0, column: 0, rowSpan: 1, columnSpan: 2),
            TableMergeRegion(row: 1, column: 1, rowSpan: 1, columnSpan: 2),
        ], headerRowCount: 1)
        #expect(horizOnly.isEmpty)
        let heights: [EMU] = [.points(30), .points(40)]
        #expect(horizOnly.height(0..<2, in: heights, capacity: .points(100)) == .points(70))
        #expect(horizOnly.height(0..<3, in: heights, capacity: .points(500)) == nil)
        #expect(horizOnly.height((-1)..<1, in: heights, capacity: .points(500)) == nil)
    }
}
