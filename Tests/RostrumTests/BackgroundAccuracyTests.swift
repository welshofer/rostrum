import Foundation
import Testing
@testable import Rostrum

@Suite struct BackgroundAccuracyTests {
    private func background(_ slide: Slide, _ xml: String) throws {
        let c = try slide.cSld(); c.removeChildren(named: "p:bg")
        c.children.insert(.element(try XML.parse(Data(xml.utf8))), at: 0)
        slide.part.markDirty()
    }
    @Test func colorTransformsAffectPublicAndRenderedColors() throws {
        let p = try Presentation(); let slide = try p.slides[0]
        try background(slide, "<p:bg><p:bgPr><a:solidFill><a:srgbClr val=\"808080\"><a:shade val=\"50000\"/></a:srgbClr></a:solidFill></p:bgPr></p:bg>")
        #expect(slide.solidBackground == Color("5C5C5C"))
        #expect(slide.effectiveBackgroundColor == Color("5C5C5C"))
        #expect(try p.renderSVG(slideAt: 0).contains("fill=\"#5C5C5C\""))
        try background(slide, "<p:bg><p:bgPr><a:solidFill><a:schemeClr val=\"accent1\"/></a:solidFill></p:bgPr></p:bg>")
        #expect(slide.solidBackground == p.theme.resolve(.accent1))
    }
    @Test func nearestColorMapAndExplicitMasterReset() throws {
        let p = try Presentation(); let slide = try p.slides[0]
        p.theme.setColor(.accent1, Color("112233")); p.theme.setColor(.accent2, Color("AABBCC"))
        let layout = slide.inheritanceParts[1]
        try slide.part.dom().removeChildren(named: "p:clrMapOvr")
        try layout.dom().removeChildren(named: "p:clrMapOvr")
        let map = XML.Element("p:clrMapOvr")
        map.appendElement(XML.Element("a:overrideClrMapping", attributes: [("accent1", "accent2")]))
        try layout.dom().appendElement(map)
        try background(slide, "<p:bg><p:bgPr><a:solidFill><a:schemeClr val=\"accent1\"/></a:solidFill></p:bgPr></p:bg>")
        #expect(slide.effectiveBackgroundColor == Color("AABBCC"))
        let own = XML.Element("p:clrMapOvr"); own.appendElement(XML.Element("a:masterClrMapping"))
        try slide.part.dom().removeChildren(named: "p:clrMapOvr")
        try slide.part.dom().appendElement(own)
        #expect(slide.effectiveBackgroundColor == Color("112233"))
    }
    @Test func diagnosticsFollowInvalidSolidFallbackToTheSelectedThemeFill() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        let layout = try #require(slide.inheritanceParts.dropFirst().first)
        let common = try #require(layout.dom().firstChild(named: "p:cSld"))
        common.removeChildren(named: "p:bg")
        common.children.insert(.element(try XML.parse(Data("""
        <p:bg><p:bgRef idx="1003"><a:schemeClr val="accent1"/></p:bgRef></p:bg>
        """.utf8))), at: 0)
        layout.markDirty()
        try background(slide, "<p:bg><p:bgPr><a:solidFill><a:srgbClr val=\"invalid\"/></a:solidFill></p:bgPr></p:bg>")
        let bytes = try deck.serializedData()
        let reopened = try Presentation(data: bytes)
        let result = try reopened.renderSVGReportingProblems(slideAt: 0)
        #expect(result.svg.contains("linearGradient"))
        let gradients = result.problems.fidelityIssues.filter { $0.code == .gradientApproximation }
        #expect(gradients.map(\.location.partURI) == [reopened.theme.part.uri.description])
        #expect(gradients.first?.location.path == "/a:theme/a:themeElements/a:fmtScheme/a:bgFillStyleLst[3]")
        #expect(throws: StrictRenderingError.self) { try reopened.renderSVG(slideAt: 0, strictRendering: true) }
        #expect(try reopened.serializedData() == bytes)

        try reopened.slides[0].setBackground(.solid(Color("112233")))
        let overridden = try reopened.renderSVG(slideAt: 0, strictRendering: true)
        #expect(overridden.contains("#112233") && !overridden.contains("linearGradient"))
    }
    @Test func referenceIndexSelectsActualPaint() throws {
        let p = try Presentation(); let slide = try p.slides[0]
        for index in [Int.min, -1, 0, 1000, 9999, Int.max] {
            try background(slide, "<p:bg><p:bgRef idx=\"\(index)\"><a:srgbClr val=\"FF0000\"/></p:bgRef></p:bg>")
            #expect(slide.effectiveBackground == .none)
            #expect(try !p.renderSVG(slideAt: 0).contains("#FF0000"))
        }
        let matrix = try #require(p.theme.part.dom().firstChild(named: "a:themeElements")?.firstChild(named: "a:fmtScheme"))
        let list = matrix.getOrAddChild("a:bgFillStyleLst")
        list.children = [.element(try XML.parse(Data("<a:gradFill><a:gsLst><a:gs pos=\"0\"><a:schemeClr val=\"phClr\"><a:shade val=\"50000\"/></a:schemeClr></a:gs><a:gs pos=\"100000\"><a:srgbClr val=\"FFFFFF\"/></a:gs></a:gsLst><a:lin ang=\"0\"/></a:gradFill>".utf8)))]
        try background(slide, "<p:bg><p:bgRef idx=\"1001\"><a:srgbClr val=\"808080\"/></p:bgRef></p:bg>")
        #expect(slide.effectiveBackground == .gradient(Color("5C5C5C")))
        let svg = try p.renderSVG(slideAt: 0)
        #expect(svg.contains("linearGradient") && svg.contains("#5C5C5C"))
    }
    @Test func luminanceTransformsUseHSL() throws {
        let p = try Presentation(); p.theme.setColor(.accent1, Color("FF0000"))
        #expect(p.theme.resolve(.accent1, transforms: [.lumOff(0.25)]) == Color("FF8080"))
        #expect(p.theme.resolve(.accent1, transforms: [.lumMod(0.5)]) == Color("800000"))
    }
}
