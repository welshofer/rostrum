import Foundation
import Testing
@testable import Rostrum

@Suite("Table.layoutTheme slide and layout p:clrMapOvr resolution")
struct TableLayoutThemeOverrideTests {

    @Test func layoutThemeHonorsSlideAndLayoutColorMapOverridesAndMasterReset() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        let table = try slide.shapes.addTable(
            rows: 2,
            columns: 2,
            frame: Rect(x: .inches(1), y: .inches(1), width: .inches(6), height: .inches(2))
        )
        let layout = try #require(slide.layout)
        let masterTheme = deck.theme
        let masterBg1 = try #require(masterTheme.resolve(.bg1))
        let masterTx1 = try #require(masterTheme.resolve(.tx1))
        let masterAccent1 = try #require(masterTheme.resolve(.accent1))
        #expect(masterBg1 != masterTx1)
        #expect(masterAccent1 != masterBg1)

        // 1. Layout overrideClrMapping applies when slide has no p:clrMapOvr.
        let slideDOM = try slide.part.dom()
        slideDOM.removeChildren(named: "p:clrMapOvr")
        let layoutDOM = try layout.part.dom()
        layoutDOM.removeChildren(named: "p:clrMapOvr")
        layoutDOM.insertChild(XML.Element("p:clrMapOvr", children: [
            .element(XML.Element("a:overrideClrMapping", attributes: [("bg1", "dk1"), ("tx1", "lt1")])),
        ]), beforeAnyOf: ["p:transition", "p:timing", "p:extLst"])

        let fromLayout = table.layoutTheme(fallback: masterTheme)
        #expect(fromLayout.resolve(.bg1) == masterTx1)
        #expect(fromLayout.resolve(.tx1) == masterBg1)

        // 2. Slide overrideClrMapping takes precedence over layout overrideClrMapping.
        slideDOM.insertChild(XML.Element("p:clrMapOvr", children: [
            .element(XML.Element("a:overrideClrMapping", attributes: [("bg1", "accent1")])),
        ]), beforeAnyOf: ["p:transition", "p:timing", "p:extLst"])

        let fromSlide = table.layoutTheme(fallback: masterTheme)
        #expect(fromSlide.resolve(.bg1) == masterAccent1)

        // 3. Slide a:masterClrMapping stops inheritance and restores master clrMap.
        slideDOM.removeChildren(named: "p:clrMapOvr")
        slideDOM.insertChild(XML.Element("p:clrMapOvr", children: [
            .element(XML.Element("a:masterClrMapping")),
        ]), beforeAnyOf: ["p:transition", "p:timing", "p:extLst"])

        let resetToMaster = table.layoutTheme(fallback: masterTheme)
        #expect(resetToMaster.resolve(.bg1) == masterBg1)
        #expect(resetToMaster.resolve(.tx1) == masterTx1)
    }
}
