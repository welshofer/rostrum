import Foundation
import Testing
@testable import Rostrum

@Suite struct SmartArtTests {
    @Test func richDiagramLabelsPreserveRunBoundariesAndCachedFields() throws {
        let deck = try Presentation()
        try deck.slides[0].shapes.addSmartArt(items: ["Plan", "Control"],
            frame: Rect(x: .zero, y: .zero, width: .inches(6), height: .inches(4)))
        let part = try deck.package.part(at: PackURI("/ppt/diagrams/data1.xml"))
        let root = try part.dom()
        let point = try #require(root.firstChild(named: "dgm:ptLst")?.children(named: "dgm:pt")
            .first { $0[attribute: "type"] == nil })
        let body = try #require(point.firstChild(named: "dgm:t"))
        body.children = try XML.parse(Data("""
        <dgm:t><a:bodyPr/><a:p><a:r><a:t>Q</a:t></a:r><a:r><a:t>3</a:t></a:r><a:br/>
          <a:fld id="{971BFA8D-5D1E-4586-A6AA-49B4732DBEA1}"><a:t>results</a:t></a:fld></a:p>
          <a:p/><a:p><a:r><a:t>Final</a:t></a:r><a:extLst><a:ext>Ignored</a:ext></a:extLst></a:p></dgm:t>
        """.utf8)).children
        part.markDirty()
        let bytes = try deck.serializedData()
        let reopened = try Presentation(data: bytes)
        let expected = ["Q3\nresults\n\nFinal", "Control"]
        let slide = try reopened.slides[0]
        #expect(slide.smartArtTexts == [expected])
        #expect(slide.smartArtTrees.first?.map(\.text) == expected)
        #expect(reopened.outline().slides.first?.diagrams == [expected])
        #expect(try reopened.serializedData() == bytes)
        root.removeChildren(named: "dgm:cxnLst")
        #expect(try deck.slides[0].smartArtTrees.first?.map(\.text) == expected)
    }

    @Test func quadrupletPartsRelsAndFrame() throws {
        let deck = try Presentation()
        try deck.slides[0].shapes.addSmartArt(
            items: ["Plan", "Build", "Ship"],
            frame: Rect(x: .inches(2), y: .inches(1), width: .inches(9), height: .inches(5)))

        let reopened = try Presentation(data: try deck.serializedData())
        for (name, ct) in [
            ("data", SmartArt.dataContentType),
            ("layout", SmartArt.layoutContentType),
            ("quickStyle", SmartArt.quickStyleContentType),
            ("colors", SmartArt.colorsContentType),
        ] {
            let part = try reopened.package.part(at: PackURI("/ppt/diagrams/\(name)1.xml"))
            #expect(part.contentType == ct)
            _ = try part.dom()  // well-formed
        }

        // dgm:relIds resolves all four through the slide's rels.
        let relIds = try reopened.slides[0].spTree()
            .firstChild(named: "p:graphicFrame")!
            .firstChild(named: "a:graphic")!.firstChild(named: "a:graphicData")!
            .firstChild(named: "dgm:relIds")!
        let rels = try reopened.slides[0].part.rels
        #expect(rels.relationship(withId: relIds[attribute: "r:dm"]!)?.type == SmartArt.dataRelType)
        #expect(rels.relationship(withId: relIds[attribute: "r:lo"]!)?.type == SmartArt.layoutRelType)
        #expect(rels.relationship(withId: relIds[attribute: "r:qs"]!)?.type == SmartArt.quickStyleRelType)
        #expect(rels.relationship(withId: relIds[attribute: "r:cs"]!)?.type == SmartArt.colorsRelType)
    }

    @Test func dataModelStructureForNItems() throws {
        let xml = try XML.parse(Data(SmartArt.dataModelXML(items: ["A", "B", "C", "D"]).utf8))
        let pts = xml.firstChild(named: "dgm:ptLst")!.children(named: "dgm:pt")
        let cxns = xml.firstChild(named: "dgm:cxnLst")!.children(named: "dgm:cxn")

        // 1 doc + 4 items + 4 parTrans + 4 sibTrans + 1 presRoot + 4 presNodes + 3 spacers.
        #expect(pts.count == 1 + 4 + 8 + 1 + 4 + 3)
        // 4 parOf + 1 doc-presOf + 4 item-presOf + 7 presParOf.
        #expect(cxns.count == 4 + 1 + 4 + 7)

        // Unique modelIds across points and connections.
        let ids = pts.compactMap { $0[attribute: "modelId"] } + cxns.compactMap { $0[attribute: "modelId"] }
        #expect(Set(ids).count == ids.count)

        // parTrans/sibTrans point back at their cxn, which points back at them.
        let parOf = cxns.filter { $0[attribute: "type"] == nil }
        for cxn in parOf {
            let cxnId = cxn[attribute: "modelId"]!
            let parTrans = pts.first { $0[attribute: "modelId"] == cxn[attribute: "parTransId"] }
            #expect(parTrans?[attribute: "cxnId"] == cxnId)
            #expect(parTrans?[attribute: "type"] == "parTrans")
        }

        // Pres cache: styleIdx 0..<n with styleCnt n; presParOf ordering alternates node/spacer.
        let presNodes = pts.filter { $0[attribute: "type"] == "pres" }
        let nodeLabels = presNodes.compactMap { $0.firstChild(named: "dgm:prSet")?[attribute: "presStyleIdx"] }
        #expect(nodeLabels == ["0", "1", "2", "3"])
        let presParOf = cxns.filter { $0[attribute: "type"] == "presParOf" }
        #expect(presParOf.compactMap { $0[attribute: "srcOrd"] } == (0...6).map(String.init))
    }

    @Test func textExtractionReadsBack() throws {
        let deck = try Presentation()
        try deck.slides[0].shapes.addSmartArt(
            items: ["Reduce & Reuse", "Recycle"],
            frame: Rect(x: .zero, y: .zero, width: .inches(6), height: .inches(4)))
        let reopened = try Presentation(data: try deck.serializedData())
        #expect(try reopened.slides[0].smartArtTexts == [["Reduce & Reuse", "Recycle"]])
    }

    @Test func brandColorsCycleThroughNodes() throws {
        let deck = try Presentation()
        try deck.slides[0].shapes.addSmartArt(
            items: ["A", "B", "C"],
            frame: Rect(x: .zero, y: .zero, width: .inches(6), height: .inches(4)),
            colors: [Color("F05138"), Color("FFB454"), Color("18A999")])
        let colors = try deck.package.part(at: PackURI("/ppt/diagrams/colors1.xml")).dom()
        let node1 = colors.children(named: "dgm:styleLbl").first { $0[attribute: "name"] == "node1" }!
        let fills = node1.firstChild(named: "dgm:fillClrLst")!
        #expect(fills[attribute: "meth"] == "cycle")
        #expect(fills.children(named: "a:srgbClr").compactMap { $0[attribute: "val"] }
                == ["F05138", "FFB454", "18A999"])
        // Outlines match fills — no hairline borders.
        #expect(node1.firstChild(named: "dgm:linClrLst")?[attribute: "meth"] == "cycle")
    }

    @Test func multipleDiagramsNumberIndependently() throws {
        let deck = try Presentation()
        try deck.slides.add()
        try deck.slides[0].shapes.addSmartArt(items: ["A"], frame: Rect(x: .zero, y: .zero, width: .inches(4), height: .inches(3)))
        try deck.slides[1].shapes.addSmartArt(items: ["B"], frame: Rect(x: .zero, y: .zero, width: .inches(4), height: .inches(3)))
        #expect(deck.package.parts[PackURI("/ppt/diagrams/data2.xml")] != nil)
        #expect(try deck.slides[1].smartArtTexts == [["B"]])
    }

    @Test func addSmartArtAvoidsPartCollisionIsAtomicOnFailureAndStripsIllegalXMLChars() throws {
        // 1. Pre-existing /ppt/diagrams/layout1.xml without data1.xml must not be clobbered.
        let deck = try Presentation()
        let sentinel = Data("<sentinel/>".utf8)
        let layout1 = PackURI("/ppt/diagrams/layout1.xml")
        deck.package.addPart(uri: layout1, contentType: SmartArt.layoutContentType, blob: sentinel)
        let frame = Rect(x: .inches(1), y: .inches(1), width: .inches(6), height: .inches(4))

        try deck.slides[0].shapes.addSmartArt(
            items: ["A\u{0000}B", "C\u{000B}D"], frame: frame, includeDrawing: true)
        #expect(try deck.package.part(at: layout1).blob == sentinel)
        #expect(deck.package.parts[PackURI("/ppt/diagrams/data2.xml")] != nil)
        #expect(deck.package.parts[PackURI("/ppt/diagrams/drawing2.xml")] != nil)

        // Pre-existing /ppt/diagrams/colors3.xml must push hierarchy diagram to index 4.
        let colors3 = PackURI("/ppt/diagrams/colors3.xml")
        deck.package.addPart(uri: colors3, contentType: SmartArt.colorsContentType, blob: sentinel)
        try deck.slides[0].shapes.addSmartArt(
            nodes: [SmartArt.Node("Root\u{0000}", children: [SmartArt.Node("Leaf\u{000B}")])],
            frame: frame, includeDrawing: true)
        #expect(try deck.package.part(at: colors3).blob == sentinel)
        #expect(deck.package.parts[PackURI("/ppt/diagrams/data4.xml")] != nil)

        // Control characters must be stripped so all generated diagram/drawing XML parses cleanly.
        _ = try deck.package.part(at: PackURI("/ppt/diagrams/data2.xml")).dom()
        _ = try deck.package.part(at: PackURI("/ppt/diagrams/drawing2.xml")).dom()
        _ = try deck.package.part(at: PackURI("/ppt/diagrams/data4.xml")).dom()
        _ = try deck.package.part(at: PackURI("/ppt/diagrams/drawing4.xml")).dom()
        #expect(try deck.slides[0].smartArtTexts == [["AB", "CD"], ["Root", "Leaf"]])

        // 2. Failing slide DOM must leave zero orphaned diagram parts or relationships.
        let brokenDeck = try Presentation()
        let brokenSlide = try brokenDeck.slides[0]
        brokenSlide.part.replaceBlob(Data("<p:sld><unclosed".utf8))
        let partsBefore = Set(brokenDeck.package.parts.keys)
        let relsBefore = brokenSlide.part.rels.items
        #expect(throws: Error.self) {
            try brokenSlide.shapes.addSmartArt(items: ["X"], frame: frame, includeDrawing: true)
        }
        #expect(throws: Error.self) {
            try brokenSlide.shapes.addSmartArt(nodes: [SmartArt.Node("X")], frame: frame, includeDrawing: true)
        }
        #expect(Set(brokenDeck.package.parts.keys) == partsBefore)
        #expect(brokenSlide.part.rels.items == relsBefore)
    }
}
