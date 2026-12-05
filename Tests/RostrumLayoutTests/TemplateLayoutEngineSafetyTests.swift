import Foundation
import Testing
@testable import Rostrum
@testable import RostrumLayout

@Suite struct TemplateLayoutEngineSafetyTests {
    private func makePlaceholderShape(id: Int, name: String, type: String, idx: Int, frame: Rect?) -> XML.Element {
        let spPr = XML.Element("p:spPr")
        if let frame {
            spPr.appendElement(XML.Element("a:xfrm", children: [
                .element(XML.Element("a:off", attributes: [("x", String(frame.x.rawValue)), ("y", String(frame.y.rawValue))])),
                .element(XML.Element("a:ext", attributes: [("cx", String(frame.width.rawValue)), ("cy", String(frame.height.rawValue))])),
            ]))
        }
        return XML.Element("p:sp", children: [
            .element(XML.Element("p:nvSpPr", children: [
                .element(XML.Element("p:cNvPr", attributes: [("id", String(id)), ("name", name)])),
                .element(XML.Element("p:cNvSpPr")),
                .element(XML.Element("p:nvPr", children: [
                    .element(XML.Element("p:ph", attributes: [("type", type), ("idx", String(idx))])),
                ])),
            ])),
            .element(spPr),
            .element(XML.Element("p:txBody", children: [
                .element(XML.Element("a:bodyPr")),
                .element(XML.Element("a:lstStyle")),
                .element(XML.Element("a:p", children: [.element(XML.Element("a:endParaRPr"))])),
            ])),
        ])
    }

    @Test func bodySortingCombinedCoverPictureAndObjectHeightGuardsHold() throws {
        // 1. Strict weak ordering with mixed framed and nil-frame body placeholders:
        //    idx=1 at x=400pt, idx=2 with nil frame (master body frame stripped), idx=3 at x=40pt.
        //    Pre-fix comparator had cycle (1 < 2 < 3 < 1) and could sort nil-frame ahead of framed slots.
        let sortDeck = try Presentation()
        let masterTree = try #require(sortDeck.slideMasters[0].part.dom().firstChild(named: "p:cSld")?.firstChild(named: "p:spTree"))
        for shape in masterTree.children(named: "p:sp") {
            let ph = shape.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:nvPr")?.firstChild(named: "p:ph")
            if ph?[attribute: "type"] == "body" {
                shape.firstChild(named: "p:spPr")?.removeChildren(named: "a:xfrm")
            }
        }
        let sortLayout = try #require(sortDeck.layout(type: "obj"))
        let sortTree = try #require(sortLayout.part.dom().firstChild(named: "p:cSld")?.firstChild(named: "p:spTree"))
        for shape in sortTree.children(named: "p:sp") {
            let ph = shape.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:nvPr")?.firstChild(named: "p:ph")
            if ph?[attribute: "idx"] == "1" { sortTree.removeChild(shape) }
        }
        sortTree.appendElement(makePlaceholderShape(id: 201, name: "RightBody", type: "body", idx: 1,
            frame: Rect(x: .points(400), y: .points(160), width: .points(280), height: .points(260))))
        sortTree.appendElement(makePlaceholderShape(id: 202, name: "UnframedBody", type: "body", idx: 2, frame: nil))
        sortTree.appendElement(makePlaceholderShape(id: 203, name: "LeftBody", type: "body", idx: 3,
            frame: Rect(x: .points(40), y: .points(160), width: .points(280), height: .points(260))))

        let sortEngine = TemplateLayoutEngine(presentation: sortDeck, measure: { _ in 10 })
        let sortPlan = try sortEngine.plan(
            title: "Two columns",
            columns: [[LayoutParagraph("Left")], [LayoutParagraph("Right")]],
            preferredTypes: ["obj"],
            layoutURI: sortLayout.part.uri.value
        )
        #expect(sortPlan.textSlots.map(\.index) == [3, 1])

        // 2. Combined cover with a 0x0 pic placeholder and imageAspect must never produce a NaN penalty or invalid pictureSlot.
        let coverDeck = try Presentation()
        let coverLayout = try #require(coverDeck.layout(type: "title"))
        let coverTree = try #require(coverLayout.part.dom().firstChild(named: "p:cSld")?.firstChild(named: "p:spTree"))
        for shape in coverTree.children(named: "p:sp") {
            let ph = shape.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:nvPr")?.firstChild(named: "p:ph")
            if ph?[attribute: "type"] == "subTitle" { coverTree.removeChild(shape); continue }
            guard ph?[attribute: "type"] == "ctrTitle" else { continue }
            ph?[attribute: "type"] = "body"
            ph?[attribute: "idx"] = "16"
            let text = try #require(shape.firstChild(named: "p:txBody"))
            text.removeChildren(named: "a:lstStyle")
            let styles = XML.Element("a:lstStyle")
            text.appendElement(styles)
            for (level, size) in [(1, 6000), (2, 4000)] {
                let p = XML.Element("a:lvl\(level)pPr")
                styles.appendElement(p)
                p.appendElement(XML.Element("a:defRPr", attributes: [("sz", String(size))]))
            }
        }
        coverTree.appendElement(makePlaceholderShape(id: 210, name: "ZeroPic", type: "pic", idx: 17,
            frame: Rect(x: .points(40), y: .points(40), width: .zero, height: .zero)))

        let coverEngine = TemplateLayoutEngine(presentation: coverDeck, measure: { _ in 10 })
        do {
            let coverPlan = try coverEngine.plan(
                title: "Cover",
                columns: [[LayoutParagraph("Sub")]],
                preferredTypes: ["title"],
                picture: true,
                imageAspect: 16.0 / 9.0,
                layoutURI: coverLayout.part.uri.value
            )
            // If accepted without a valid picture slot, penalty must be finite and pictureSlot must not be 0x0.
            #expect(coverPlan.score.penalty.isFinite)
            if let pic = coverPlan.pictureSlot?.frame {
                #expect(pic.width > .zero && pic.height > .zero)
            }
        } catch is LayoutError {
            // Rejecting a layout with an invalid 0x0 pic slot is also valid.
        }

        // Non-finite imageAspect on a valid cover with a valid picture slot must still produce a finite score.
        let validPicDeck = try Presentation()
        let validPicLayout = try #require(validPicDeck.layout(type: "obj"))
        let validPicTree = try #require(validPicLayout.part.dom().firstChild(named: "p:cSld")?.firstChild(named: "p:spTree"))
        validPicTree.appendElement(makePlaceholderShape(id: 211, name: "GoodPic", type: "pic", idx: 20,
            frame: Rect(x: .points(40), y: .points(120), width: .points(200), height: .points(150))))
        let validPicEngine = TemplateLayoutEngine(presentation: validPicDeck, measure: { _ in 10 })
        for badAspect in [Double.nan, .infinity, -.infinity] {
            let plan = try validPicEngine.plan(
                title: "Headline",
                columns: [[LayoutParagraph("Point")]],
                preferredTypes: ["obj"],
                picture: true,
                imageAspect: badAspect,
                layoutURI: validPicLayout.part.uri.value
            )
            #expect(plan.score.penalty.isFinite)
        }

        // 3. Non-finite/negative minimumObjectHeight, non-finite/negative measureObjectHeight,
        //    and caption consuming the full objectFrame when minimumObjectHeight == 0 must throw LayoutError.
        let objDeck = try Presentation()
        let objLayout = try #require(objDeck.layout(type: "obj"))
        let objSlot = try #require(objLayout.placeholders.first { $0.index == 1 })
        let objHeightPts = try #require(objSlot.frame?.height.points)

        let objEngine = TemplateLayoutEngine(presentation: objDeck, measure: { _ in 10 })
        for badMin in [Double.nan, .infinity, -.infinity, -1.0] {
            #expect(throws: LayoutError.self) {
                _ = try objEngine.plan(
                    title: "Chart",
                    columns: [],
                    preferredTypes: ["obj"],
                    object: "chart",
                    minimumObjectHeight: badMin,
                    layoutURI: objLayout.part.uri.value
                )
            }
        }
        for badMeasured in [Double.nan, .infinity, -.infinity, -5.0] {
            #expect(throws: LayoutError.self) {
                _ = try objEngine.plan(
                    title: "Chart",
                    columns: [],
                    preferredTypes: ["obj"],
                    object: "chart",
                    minimumObjectHeight: 0,
                    measureObjectHeight: { _, _ in badMeasured },
                    layoutURI: objLayout.part.uri.value
                )
            }
        }

        // Caption taking exactly objHeightPts - 8pt leaves 0pt for objectFrame when minimumObjectHeight == 0.
        let exactCaptionEngine = TemplateLayoutEngine(presentation: objDeck, measure: { req in
            req.text == "FullHeightCaption" ? max(0, objHeightPts - 8.0) : 10
        })
        #expect(throws: LayoutError.self) {
            _ = try exactCaptionEngine.plan(
                title: "Table",
                columns: [],
                preferredTypes: ["obj"],
                object: "tbl",
                objectCaption: "FullHeightCaption",
                minimumObjectHeight: 0,
                layoutURI: objLayout.part.uri.value
            )
        }
    }
}
