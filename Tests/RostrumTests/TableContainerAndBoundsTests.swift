import Foundation
import Testing
@testable import Rostrum

@Suite("Table group container placement, p:extLst ordering, and non-negative extents")
struct TableContainerAndBoundsTests {
    @Test func addTableHonorsGroupContainerAndPrecedesExtLst() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]

        let spTree = try slide.spTree()
        spTree.appendElement(XML.Element("p:extLst"))
        let group = try slide.shapes.addGroup(
            Rect(x: .inches(1), y: .inches(1), width: .inches(6), height: .inches(4))
        )
        group.element.appendElement(XML.Element("p:extLst"))

        // 1. Table added through group.contents must live inside p:grpSp before its p:extLst.
        let grouped = try group.contents.addTable(
            rows: 2,
            columns: 2,
            frame: Rect(x: .inches(1), y: .inches(1), width: .inches(4), height: .inches(2))
        )
        let groupedFrame = try #require(grouped.graphicFrame)
        let groupChildren = group.element.childElements
        let groupedIndex = try #require(groupChildren.firstIndex { $0 === groupedFrame })
        let groupExtIndex = try #require(groupChildren.firstIndex { $0.name == "p:extLst" })
        #expect(groupedIndex < groupExtIndex)
        #expect(!spTree.childElements.contains { $0 === groupedFrame })

        // 2. Top-level table added to slide.shapes must precede spTree's p:extLst.
        let topLevel = try slide.shapes.addTable(
            rows: 1,
            columns: 2,
            frame: Rect(x: .inches(1), y: .inches(4), width: .inches(4), height: .inches(1))
        )
        let topFrame = try #require(topLevel.graphicFrame)
        let treeChildren = spTree.childElements
        let topIndex = try #require(treeChildren.firstIndex { $0 === topFrame })
        let treeExtIndex = try #require(treeChildren.firstIndex { $0.name == "p:extLst" })
        #expect(topIndex < treeExtIndex)
    }

    @Test func addTableAndSizingAPIsClampNegativeExtentsToNonNegative() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        let table = try slide.shapes.addTable(
            rows: 2,
            columns: 3,
            frame: Rect(x: .inches(1), y: .inches(1), width: EMU(-500_000), height: EMU(-200_000))
        )
        let frame = try #require(table.graphicFrame)
        let ext = try #require(frame.firstChild(named: "p:xfrm")?.firstChild(named: "a:ext"))
        #expect(ext[attribute: "cx"] == "0")
        #expect(ext[attribute: "cy"] == "0")
        for col in table.tbl.firstChild(named: "a:tblGrid")?.children(named: "a:gridCol") ?? [] {
            #expect((col[attribute: "w"].flatMap(Int.init) ?? -1) >= 0)
        }
        for row in table.tbl.children(named: "a:tr") {
            #expect((row[attribute: "h"].flatMap(Int.init) ?? -1) >= 0)
        }

        // Direct sizing setters must also clamp negative EMUs to 0.
        table.columnWidths([EMU(-100), EMU(200_000), EMU(-50)])
        table.rowHeights([EMU(-300), EMU(100_000)])
        table.setColumnWidth(1, EMU(-999))
        table.setRowHeight(1, EMU(-888))
        #expect(ext[attribute: "cx"] == "0")
        #expect(ext[attribute: "cy"] == "0")
        for col in table.tbl.firstChild(named: "a:tblGrid")?.children(named: "a:gridCol") ?? [] {
            #expect(col[attribute: "w"] == "0")
        }
        for row in table.tbl.children(named: "a:tr") {
            #expect(row[attribute: "h"] == "0")
        }
    }
}
