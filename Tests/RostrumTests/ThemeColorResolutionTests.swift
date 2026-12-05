import Foundation
import Testing
@testable import Rostrum

@Suite("Theme color models and partial clrMapOvr cascade")
struct ThemeColorResolutionTests {
    private func setSlotXML(_ slot: ThemeSlot, xml: String, in theme: Theme) throws {
        let dom = try theme.part.dom()
        let scheme = try #require(dom.firstChild(named: "a:themeElements")?.firstChild(named: "a:clrScheme"))
        let slotEl = try #require(scheme.firstChild(named: "a:\(slot.rawValue)"))
        let child = try XML.parse(Data(xml.utf8))
        slotEl.replaceChildElements(with: [child])
        theme.part.markDirty()
    }

    @Test func themeColorResolvesAllDrawingMLModelsAndTransformsCycleSafely() throws {
        let deck = try Presentation()
        let theme = deck.theme

        // 1. sysClr without lastClr resolves via system color table (windowText -> 000000, window -> FFFFFF).
        try setSlotXML(.dk1, xml: "<a:sysClr xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" val=\"windowText\"/>", in: theme)
        try setSlotXML(.lt1, xml: "<a:sysClr xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" val=\"window\"/>", in: theme)
        #expect(theme.color(.dk1) == Color("000000"))
        #expect(theme.color(.lt1) == Color("FFFFFF"))

        // 2. prstClr, scrgbClr, hslClr, and child color transforms on srgbClr.
        try setSlotXML(.accent1, xml: "<a:prstClr xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" val=\"orange\"/>", in: theme)
        try setSlotXML(.accent2, xml: "<a:scrgbClr xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" r=\"100000\" g=\"0\" b=\"0\"/>", in: theme)
        try setSlotXML(.accent3, xml: "<a:hslClr xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" hue=\"7200000\" sat=\"100000\" lum=\"50000\"/>", in: theme)
        try setSlotXML(.accent4, xml: "<a:srgbClr xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" val=\"808080\"><a:shade val=\"50000\"/></a:srgbClr>", in: theme)
        #expect(theme.color(.accent1) == Color("FFA500"))
        #expect(theme.color(.accent2) == Color("FF0000"))
        #expect(theme.color(.accent3) == Color("00FF00"))
        #expect(theme.color(.accent4) == Color("5C5C5C"))

        // 3. Pathological cyclic schemeClr inside clrScheme fails closed to nil without recursing.
        try setSlotXML(.accent5, xml: "<a:schemeClr xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" val=\"accent5\"/>", in: theme)
        #expect(theme.color(.accent5) == nil)
        #expect(theme.resolve(.accent5) == nil)

        // 4. Malformed srgbClr still returns nil.
        try setSlotXML(.accent6, xml: "<a:srgbClr xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" val=\"NOTHEX\"/>", in: theme)
        #expect(theme.color(.accent6) == nil)
    }

    @Test func partialOverrideClrMappingCascadesOmittedSlotsToMasterClrMap() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        deck.theme.setColor(.dk1, Color("111111"))
        deck.theme.setColor(.lt1, Color("EEEEEE"))
        deck.theme.setColor(.accent1, Color("AA0000"))
        deck.theme.setColor(.accent2, Color("00AA00"))

        let slideDom = try slide.part.dom()
        slideDom.removeChildren(named: "p:clrMapOvr")
        let ovr = XML.Element("p:clrMapOvr")
        ovr.appendElement(XML.Element("a:overrideClrMapping", attributes: [("accent1", "accent2")]))
        slideDom.appendElement(ovr)
        slide.part.markDirty()

        let resolved = slide.resolvedTheme
        // Overridden slot uses overrideClrMapping.
        #expect(resolved.resolve(.accent1) == Color("00AA00"))
        // Omitted slots cascade to master's p:clrMap (bg1 -> lt1, tx1 -> dk1) instead of nil.
        #expect(resolved.resolve(.bg1) == Color("EEEEEE"))
        #expect(resolved.resolve(.tx1) == Color("111111"))
        #expect(resolved.resolve(.accent2) == Color("00AA00"))

        // An explicitly invalid attribute on overrideClrMapping still fails closed to nil.
        ovr.firstChild(named: "a:overrideClrMapping")?[attribute: "bg2"] = "invalidSlot"
        #expect(slide.resolvedTheme.resolve(.bg2) == nil)
    }
}
