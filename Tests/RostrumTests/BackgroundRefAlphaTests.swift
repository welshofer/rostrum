import Foundation
import Testing
@testable import Rostrum

@Suite("BackgroundResolver p:bgRef alpha and transform preservation")
struct BackgroundRefAlphaTests {
    private func setBackground(_ slide: Slide, _ xml: String) throws {
        let cSld = try slide.cSld()
        cSld.removeChildren(named: "p:bg")
        cSld.children.insert(.element(try XML.parse(Data(xml.utf8))), at: 0)
        slide.part.markDirty()
    }

    private func setBgFillStyle(_ deck: Presentation, _ xml: String) throws {
        let matrix = try #require(
            deck.theme.part.dom()
                .firstChild(named: "a:themeElements")?
                .firstChild(named: "a:fmtScheme")
        )
        let list = matrix.getOrAddChild("a:bgFillStyleLst")
        list.children = [.element(try XML.parse(Data(xml.utf8)))]
        deck.theme.part.markDirty()
    }

    @Test func bgRefPreservesAlphaOnSolidAndGradientThemeStyles() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]

        // 1. Solid theme background style with alpha on p:bgRef.
        try setBgFillStyle(deck, "<a:solidFill xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\"><a:schemeClr val=\"phClr\"/></a:solidFill>")
        try setBackground(slide, "<p:bg xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\" xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\"><p:bgRef idx=\"1001\"><a:srgbClr val=\"FF0000\"><a:alpha val=\"50000\"/></a:srgbClr></p:bgRef></p:bg>")
        #expect(slide.effectiveBackground == .solid(Color("FF0000")))
        let solidSVG = try deck.renderSVG(slideAt: 0)
        #expect(solidSVG.contains("fill=\"rgba(255,0,0,0.5)\""))
        #expect(!solidSVG.contains("fill=\"#FF0000\""))

        // 2. Gradient theme background style composing p:bgRef alpha with phClr shade + alphaMod.
        try setBgFillStyle(deck, """
        <a:gradFill xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
          <a:gsLst>
            <a:gs pos="0"><a:schemeClr val="phClr"><a:shade val="50000"/><a:alphaMod val="50000"/></a:schemeClr></a:gs>
            <a:gs pos="100000"><a:srgbClr val="FFFFFF"/></a:gs>
          </a:gsLst>
          <a:lin ang="0"/>
        </a:gradFill>
        """)
        try setBackground(slide, "<p:bg xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\" xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\"><p:bgRef idx=\"1001\"><a:srgbClr val=\"808080\"><a:alpha val=\"60000\"/></a:srgbClr></p:bgRef></p:bg>")
        #expect(slide.effectiveBackground == .gradient(Color("5C5C5C")))
        let gradSVG = try deck.renderSVG(slideAt: 0)
        #expect(gradSVG.contains("stop-color=\"rgba(92,92,92,0.3)\""))
        #expect(!gradSVG.contains("stop-color=\"rgba(92,92,92,0.5)\""))

        // 3. Preset transparent color on p:bgRef preserves zero opacity.
        try setBgFillStyle(deck, "<a:solidFill xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\"><a:schemeClr val=\"phClr\"/></a:solidFill>")
        try setBackground(slide, "<p:bg xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\" xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\"><p:bgRef idx=\"1001\"><a:prstClr val=\"transparent\"/></p:bgRef></p:bg>")
        let transparentSVG = try deck.renderSVG(slideAt: 0)
        #expect(transparentSVG.contains("fill=\"rgba(0,0,0,0.0)\""))

        // 4. Multi-phClr gradient leaves slide and theme DOMs unmutated.
        try setBgFillStyle(deck, """
        <a:gradFill xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
          <a:gsLst>
            <a:gs pos="0"><a:schemeClr val="phClr"><a:tint val="50000"/></a:schemeClr></a:gs>
            <a:gs pos="100000"><a:schemeClr val="phClr"><a:shade val="50000"/></a:schemeClr></a:gs>
          </a:gsLst>
          <a:lin ang="0"/>
        </a:gradFill>
        """)
        try setBackground(slide, "<p:bg xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\" xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\"><p:bgRef idx=\"1001\"><a:srgbClr val=\"808080\"><a:alpha val=\"50000\"/></a:srgbClr></p:bgRef></p:bg>")
        let themeBefore = try XML.document(deck.theme.part.dom())
        let slideBefore = try XML.document(slide.part.dom())
        let multiSVG = try deck.renderSVG(slideAt: 0)
        #expect(multiSVG.contains("rgba(191,191,191,0.5)") || multiSVG.contains("rgba(192,192,192,0.5)"))
        #expect(multiSVG.contains("rgba(92,92,92,0.5)"))
        #expect(try XML.document(deck.theme.part.dom()) == themeBefore)
        #expect(try XML.document(slide.part.dom()) == slideBefore)

        // 5. Malformed or cyclic phClr bgRef fails closed to .none.
        try setBackground(slide, "<p:bg xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\" xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\"><p:bgRef idx=\"1001\"><a:srgbClr val=\"BAD\"/></p:bgRef></p:bg>")
        #expect(slide.effectiveBackground == .none)
        try setBackground(slide, "<p:bg xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\" xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\"><p:bgRef idx=\"1001\"><a:schemeClr val=\"phClr\"/></p:bgRef></p:bg>")
        #expect(slide.effectiveBackground == .none)
    }
}
