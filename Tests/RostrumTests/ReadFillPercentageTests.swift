import Foundation
import Testing
@testable import Rostrum

@Suite("ReadFill ECMA-376 percentage parsing and 0...1 clamping")
struct ReadFillPercentageTests {
    private func parseFill(_ xml: String) throws -> ReadFill? {
        let wrapped = "<p:spPr xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\" xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\">\(xml)</p:spPr>"
        return ReadFill(container: try XML.parse(Data(wrapped.utf8)))
    }

    @Test func solidFillParsesPercentageAlphaAndClampsRange() throws {
        #expect(try parseFill("<a:solidFill><a:srgbClr val=\"112233\"><a:alpha val=\"50%\"/></a:srgbClr></a:solidFill>")
            == .solid(Color("112233"), alpha: 0.5))
        #expect(try parseFill("<a:solidFill><a:srgbClr val=\"112233\"><a:alpha val=\"150%\"/></a:srgbClr></a:solidFill>")
            == .solid(Color("112233"), alpha: 1.0))
        #expect(try parseFill("<a:solidFill><a:srgbClr val=\"112233\"><a:alpha val=\"-10%\"/></a:srgbClr></a:solidFill>")
            == .solid(Color("112233"), alpha: 0.0))
        #expect(try parseFill("<a:solidFill><a:srgbClr val=\"112233\"><a:alpha val=\"40000\"/></a:srgbClr></a:solidFill>")
            == .solid(Color("112233"), alpha: 0.4))
        #expect(try parseFill("<a:solidFill><a:srgbClr val=\"112233\"><a:alpha val=\"200000\"/></a:srgbClr></a:solidFill>")
            == .solid(Color("112233"), alpha: 1.0))
        #expect(try parseFill("<a:solidFill><a:srgbClr val=\"112233\"><a:alpha val=\"-5000\"/></a:srgbClr></a:solidFill>")
            == .solid(Color("112233"), alpha: 0.0))
        #expect(try parseFill("<a:solidFill><a:srgbClr val=\"112233\"><a:alpha val=\"bad\"/></a:srgbClr></a:solidFill>")
            == .solid(Color("112233"), alpha: 1.0))
    }

    @Test func gradientFillParsesPercentageStopsAndAlphasInDocumentOrder() throws {
        let fill = try parseFill("""
        <a:gradFill>
          <a:gsLst>
            <a:gs pos="100%"><a:srgbClr val="FF0000"><a:alpha val="25%"/></a:srgbClr></a:gs>
            <a:gs pos="37.5%"><a:srgbClr val="00FF00"><a:alpha val="75000"/></a:srgbClr></a:gs>
            <a:gs pos="0%"><a:srgbClr val="0000FF"><a:alpha val="120%"/></a:srgbClr></a:gs>
            <a:gs pos="-20%"><a:srgbClr val="111111"/></a:gs>
            <a:gs pos="150%"><a:srgbClr val="EEEEEE"/></a:gs>
          </a:gsLst>
        </a:gradFill>
        """)
        #expect(fill == .gradient([
            GradientStop(position: 1.0, color: Color("FF0000"), alpha: 0.25),
            GradientStop(position: 0.375, color: Color("00FF00"), alpha: 0.75),
            GradientStop(position: 0.0, color: Color("0000FF"), alpha: 1.0),
            GradientStop(position: 0.0, color: Color("111111"), alpha: 1.0),
            GradientStop(position: 1.0, color: Color("EEEEEE"), alpha: 1.0),
        ]))
    }
}
