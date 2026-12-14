import Foundation
import Testing
@testable import Rostrum

@Suite("Loop 70 XML serialization/parser, TableStyleResolver, and SVGPaint perf & fidelity")
struct XMLAndTableStyleFinalPerfFidelityTests {
    @Test func tableStyleMergeTextFallsBackToFontRefColorWhileDirectColorWins() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        let table = try slide.shapes.addTable(rows: 2, columns: 2, frame: Rect(x: .inches(1), y: .inches(1), width: .inches(6), height: .inches(2)))
        table.setContents([["H1", "H2"], ["A", "B"]])

        // Build an inline tableStyle where:
        // - wholeTbl declares text color ONLY inside <a:fontRef idx="minor"><a:schemeClr val="accent1"/></a:fontRef>
        // - firstRow declares BOTH <a:fontRef idx="major"><a:schemeClr val="accent2"/></a:fontRef>
        //   AND a direct <a:srgbClr val="112233"/> (direct color must win over fontRef color).
        let inlineStyle = XML.Element("a:tableStyle", attributes: [("styleId", "{LOOP70-FONTREF-CLR}"), ("styleName", "FontRef Color")], children: [
            .element(XML.Element("a:wholeTbl", children: [
                .element(XML.Element("a:tcTxStyle", children: [
                    .element(XML.Element("a:fontRef", attributes: [("idx", "minor")], children: [
                        .element(XML.Element("a:schemeClr", attributes: [("val", "accent1")])),
                    ])),
                ])),
            ])),
            .element(XML.Element("a:firstRow", children: [
                .element(XML.Element("a:tcTxStyle", children: [
                    .element(XML.Element("a:fontRef", attributes: [("idx", "major")], children: [
                        .element(XML.Element("a:schemeClr", attributes: [("val", "accent2")])),
                    ])),
                    .element(XML.Element("a:srgbClr", attributes: [("val", "112233")])),
                ])),
            ])),
        ])
        let tblPr = try #require(table.tbl.firstChild(named: "a:tblPr"))
        tblPr[attribute: "firstRow"] = "1"
        tblPr.removeChildren(named: "a:tableStyleId")
        tblPr.appendElement(inlineStyle)

        let resolver = TableStyleResolver(table: table, theme: deck.theme)
        let accent1Hex = try #require(deck.theme.resolve(.accent1)?.hex)

        let bodyEffective = resolver.effective(row: 1, column: 0)
        let bodyColor = bodyEffective.text.firstChild(named: "a:solidFill")?.firstChild(named: "a:srgbClr")?[attribute: "val"]
        #expect(bodyColor == accent1Hex, "a:tcTxStyle without direct color must inherit color from a:fontRef per ECMA-376")

        let headerEffective = resolver.effective(row: 0, column: 0)
        let headerColor = headerEffective.text.firstChild(named: "a:solidFill")?.firstChild(named: "a:srgbClr")?[attribute: "val"]
        #expect(headerColor == "112233", "Direct color on a:tcTxStyle must take precedence over a:fontRef color")

        // Also verify fittingStyle matches effective().text.
        let bodyCell = try table.cell(1, 0).tc
        let fitting = try #require(TableStyleResolver.fittingStyle(for: bodyCell, in: table, theme: deck.theme))
        let fittingColor = fitting.text.firstChild(named: "a:solidFill")?.firstChild(named: "a:srgbClr")?[attribute: "val"]
        #expect(fittingColor == accent1Hex)
    }

    @Test func renderSessionPreservesSourceDOMForDirectSchemeAndPlainSRGBCellColors() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        let table = try slide.shapes.addTable(rows: 2, columns: 2, frame: Rect(x: .inches(1), y: .inches(1), width: .inches(6), height: .inches(2)))
        table.setContents([["Plain", "Scheme"], ["Tint", "Border"]])

        // Cell (0,0): plain sRGB fill (read-only zero-copy fast path in RenderSession).
        let tc00 = try table.cell(0, 0).tc
        let tcPr00 = tc00.firstChild(named: "a:tcPr") ?? XML.Element("a:tcPr")
        if tc00.firstChild(named: "a:tcPr") == nil { tc00.appendElement(tcPr00) }
        tcPr00.appendElement(XML.Element("a:solidFill", children: [
            .element(XML.Element("a:srgbClr", attributes: [("val", "AABBCC")]))
        ]))

        // Cell (0,1): direct schemeClr fill (MUST be copied before resolveColors so source DOM stays a:schemeClr).
        let tc01 = try table.cell(0, 1).tc
        let tcPr01 = tc01.firstChild(named: "a:tcPr") ?? XML.Element("a:tcPr")
        if tc01.firstChild(named: "a:tcPr") == nil { tc01.appendElement(tcPr01) }
        tcPr01.appendElement(XML.Element("a:solidFill", children: [
            .element(XML.Element("a:schemeClr", attributes: [("val", "accent1")], children: [
                .element(XML.Element("a:alpha", attributes: [("val", "50000")])),
            ]))
        ]))

        // Cell (1,0): direct srgbClr WITH transform child (MUST also be copied and resolved, leaving source DOM untouched).
        let tc10 = try table.cell(1, 0).tc
        let tcPr10 = tc10.firstChild(named: "a:tcPr") ?? XML.Element("a:tcPr")
        if tc10.firstChild(named: "a:tcPr") == nil { tc10.appendElement(tcPr10) }
        tcPr10.appendElement(XML.Element("a:solidFill", children: [
            .element(XML.Element("a:srgbClr", attributes: [("val", "224466")], children: [
                .element(XML.Element("a:tint", attributes: [("val", "50000")])),
            ]))
        ]))

        let resolver = TableStyleResolver(table: table, theme: deck.theme)
        var session = TableStyleResolver.RenderSession(resolver)
        let r00 = session.effective(row: 0, column: 0)
        let r01 = session.effective(row: 0, column: 1)
        let r10 = session.effective(row: 1, column: 0)

        #expect(r00.properties.firstChild(named: "a:solidFill")?.firstChild(named: "a:srgbClr")?[attribute: "val"] == "AABBCC")
        let expectedAccent = try #require(deck.theme.resolve(.accent1)?.hex)
        let resolved01 = try #require(r01.properties.firstChild(named: "a:solidFill")?.firstChild(named: "a:srgbClr"))
        #expect(resolved01[attribute: "val"] == expectedAccent)
        #expect(resolved01.firstChild(named: "a:alpha")?[attribute: "val"] == "50000")

        let resolved10 = try #require(r10.properties.firstChild(named: "a:solidFill")?.firstChild(named: "a:srgbClr"))
        #expect(resolved10[attribute: "val"] != "224466")
        #expect(resolved10.childElements.isEmpty)

        // Source DOM MUST remain completely unmodified!
        #expect(tcPr01.firstChild(named: "a:solidFill")?.firstChild(named: "a:schemeClr")?[attribute: "val"] == "accent1")
        #expect(tcPr10.firstChild(named: "a:solidFill")?.firstChild(named: "a:srgbClr")?.firstChild(named: "a:tint") != nil)

        // SVGPaint duotone direct resolution parity (no wrapper elements).
        let blip = XML.Element("a:blip", children: [
            .element(XML.Element("a:duotone", children: [
                .element(XML.Element("a:srgbClr", attributes: [("val", "000000")])),
                .element(XML.Element("a:schemeClr", attributes: [("val", "accent1")])),
            ]))
        ])
        #expect(!SVGPaint.hasUnsupportedBlipEffects(blip, theme: deck.theme))
        let filter = SVGPaint.blipFilterSVG(id: "dt0", blip: blip, theme: deck.theme)
        #expect(filter.filterDef?.contains("feComponentTransfer") == true)
    }

    @Test func xmlDirectByteSerializationMatchesExpectedOutputAndRoundTrips() throws {
        // Test escaping of &, <, >, ", \t, \n, \r, combining mark after &, non-XMLChar stripping,
        // comments with -- / trailing -, dataless and data PIs, and wide + deep trees.
        let root = XML.Element("p:root", attributes: [
            ("xmlns:p", "urn:p"),
            ("clean", "plain-value"),
            ("comb", "&\u{0301}"),
            ("dirty", "a&b<c>d\"e\tf\ng\rh\u{0001}i\u{FFFE}j"),
        ], children: [
            .comment("safe--comment-"),
            .processingInstruction(target: "dataless", data: nil),
            .processingInstruction(target: "withdata", data: "x?>y"),
            .element(XML.Element("p:empty", attributes: [("a", "1"), ("b", "2")])),
            .element(XML.Element("p:txt", children: [
                .text("plain text"),
                .text(" & < > \r &\u{0301} \u{0002}\u{FFFF} caf\u{E9} \u{1F600}"),
            ])),
        ])
        let doc = XML.Document(
            root: root,
            prologue: [.comment("pro"), .processingInstruction(target: "pi", data: nil)],
            epilogue: [.comment("epi")]
        )
        let data = XML.document(doc)
        let text = String(decoding: data, as: UTF8.self)
        let expected =
            "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\r\n"
            + "<!--pro--><?pi?>"
            + "<p:root xmlns:p=\"urn:p\" clean=\"plain-value\" comb=\"&amp;\u{0301}\" dirty=\"a&amp;b&lt;c&gt;d&quot;e&#9;f&#10;g&#13;hij\">"
            + "<!--safe- -comment- --><?dataless?><?withdata x? >y?>"
            + "<p:empty a=\"1\" b=\"2\"/>"
            + "<p:txt>plain text &amp; &lt; &gt; &#13; &amp;\u{0301}  caf\u{E9} \u{1F600}</p:txt>"
            + "</p:root>"
            + "<!--epi-->"
        #expect(text == expected)
        #expect(root.serialized() == String(text.dropFirst("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\r\n<!--pro--><?pi?>".count).dropLast("<!--epi-->".count)))

        // Round-trip through XML.parseDocument preserves structure and attributes identically.
        let reparsed = try XML.parseDocument(data)
        #expect(XML.document(reparsed) == data)

        // Deep iterative serialization (2,000 nested elements) does not overflow stack.
        var deep = XML.Element("leaf", children: [.text("bottom")])
        for _ in 0..<2_000 {
            deep = XML.Element("n", children: [.element(deep)])
        }
        let deepSerialized = deep.serialized()
        #expect(deepSerialized.hasPrefix("<n><n>"))
        #expect(deepSerialized.contains("<leaf>bottom</leaf>"))
        #expect(deepSerialized.hasSuffix("</n></n>"))
    }
}
