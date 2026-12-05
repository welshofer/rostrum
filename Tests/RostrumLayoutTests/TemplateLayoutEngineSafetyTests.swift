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
        #expect(throws: LayoutError.self) {
            _ = try coverEngine.plan(
                title: "Cover",
                columns: [[LayoutParagraph("Sub")]],
                preferredTypes: ["title"],
                picture: true,
                imageAspect: 16.0 / 9.0,
                layoutURI: coverLayout.part.uri.value
            )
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
        let objShape = try #require(ShapeCollection(part: objLayout.part, package: objDeck.package).all.first { $0.placeholder?.idx == 1 })
        let oddFrame = Rect(x: EMU(508_001), y: EMU(1_600_003), width: EMU(7_620_005), height: EMU(3_810_003))
        objShape.frame = oddFrame
        let objHeightPts = oddFrame.height.points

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

        // Valid caption on odd-EMU frame height preserves exact EMU boundary (captionFrame.maxY == oddFrame.maxY).
        let validCapPlan = try objEngine.plan(
            title: "Chart",
            columns: [],
            preferredTypes: ["obj"],
            object: "chart",
            objectCaption: "Source: Q3",
            minimumObjectHeight: 100,
            layoutURI: objLayout.part.uri.value
        )
        let splitObj = try #require(validCapPlan.objectFrame)
        let splitCap = try #require(validCapPlan.captionFrame)
        #expect(splitObj.height > .zero)
        #expect(splitObj.maxY + .points(8) == splitCap.y)
        #expect(splitCap.maxY == oddFrame.maxY)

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

    private func makePicturePlaceholder(id: Int, name: String, idx: Int, frame: Rect) -> XML.Element {
        XML.Element("p:pic", children: [
            .element(XML.Element("p:nvPicPr", children: [
                .element(XML.Element("p:cNvPr", attributes: [("id", String(id)), ("name", name)])),
                .element(XML.Element("p:cNvPicPr")),
                .element(XML.Element("p:nvPr", children: [
                    .element(XML.Element("p:ph", attributes: [("type", "pic"), ("idx", String(idx))])),
                ])),
            ])),
            .element(XML.Element("p:blipFill")),
            .element(XML.Element("p:spPr", children: [
                .element(XML.Element("a:xfrm", children: [
                    .element(XML.Element("a:off", attributes: [("x", String(frame.x.rawValue)), ("y", String(frame.y.rawValue))])),
                    .element(XML.Element("a:ext", attributes: [("cx", String(frame.width.rawValue)), ("cy", String(frame.height.rawValue))])),
                ])),
            ])),
        ])
    }

    @Test func placeholderShadowingAndWriteRollbackPreventCorruption() throws {
        // (a) Furniture placeholder `ftr` (idx=1) preceding `body` (idx=1) must shadow idx=1 so plan() skips it.
        let ftrDeck = try Presentation()
        let ftrLayout = try #require(ftrDeck.layout(type: "obj"))
        let ftrTree = try #require(ftrLayout.part.dom().firstChild(named: "p:cSld")?.firstChild(named: "p:spTree"))
        let ftrShape = makePlaceholderShape(id: 301, name: "FooterShadow", type: "ftr", idx: 1,
            frame: Rect(x: .points(40), y: .points(500), width: .points(200), height: .points(24)))
        let bodyInsertIndex = try #require(ftrTree.children.firstIndex {
            if case .element(let e) = $0 { return e.name == "p:sp" }
            return false
        })
        ftrTree.children.insert(.element(ftrShape), at: bodyInsertIndex)

        let ftrEngine = TemplateLayoutEngine(presentation: ftrDeck, measure: { _ in 10 })
        // With only shadowed idx=1 available, plan must refuse the layout rather than overwriting FooterShadow.
        #expect(throws: LayoutError.self) {
            _ = try ftrEngine.plan(
                title: "Headline",
                columns: [[LayoutParagraph("Body copy")]],
                preferredTypes: ["obj"],
                layoutURI: ftrLayout.part.uri.value
            )
        }

        // Adding an unshadowed body (idx=2) allows planning to select idx=2 while leaving FooterShadow untouched.
        ftrTree.appendElement(makePlaceholderShape(id: 302, name: "RealBody", type: "body", idx: 2,
            frame: Rect(x: .points(40), y: .points(160), width: .points(600), height: .points(280))))
        let ftrPlan = try ftrEngine.plan(
            title: "Headline",
            columns: [[LayoutParagraph("Body copy")]],
            preferredTypes: ["obj"],
            layoutURI: ftrLayout.part.uri.value
        )
        #expect(ftrPlan.textSlots.map(\.index) == [2])
        let ftrSlide = try ftrEngine.compose(ftrPlan, title: "Headline", columns: [[LayoutParagraph("Body copy")]])
        #expect(ftrSlide.placeholder(idx: 1)?.textFrame?.text == "")
        #expect(ftrSlide.placeholder(idx: 2)?.textFrame?.text == "Body copy")

        // Also test cloned furniture (`hdr`) shadowing idx=1: hdr is cloned onto the slide and must stay untouched.
        let hdrDeck = try Presentation()
        let hdrLayout = try #require(hdrDeck.layout(type: "obj"))
        let hdrTree = try #require(hdrLayout.part.dom().firstChild(named: "p:cSld")?.firstChild(named: "p:spTree"))
        let hdrInsertIndex = try #require(hdrTree.children.firstIndex {
            if case .element(let e) = $0 { return e.name == "p:sp" }
            return false
        })
        hdrTree.children.insert(.element(makePlaceholderShape(id: 305, name: "HeaderShadow", type: "hdr", idx: 1,
            frame: Rect(x: .points(40), y: .points(12), width: .points(200), height: .points(24)))), at: hdrInsertIndex)
        hdrTree.appendElement(makePlaceholderShape(id: 306, name: "RealBody", type: "body", idx: 2,
            frame: Rect(x: .points(40), y: .points(160), width: .points(600), height: .points(280))))
        let hdrEngine = TemplateLayoutEngine(presentation: hdrDeck, measure: { _ in 10 })
        let hdrPlan = try hdrEngine.plan(
            title: "Headline",
            columns: [[LayoutParagraph("Body copy")]],
            preferredTypes: ["obj"],
            layoutURI: hdrLayout.part.uri.value
        )
        #expect(hdrPlan.textSlots.map(\.index) == [2])
        let hdrSlide = try hdrEngine.compose(hdrPlan, title: "Headline", columns: [[LayoutParagraph("Body copy")]])
        #expect(hdrSlide.placeholder(idx: 1)?.placeholder?.type == "hdr")
        #expect(hdrSlide.placeholder(idx: 2)?.textFrame?.text == "Body copy")

        // (b) Non-p:sp (`p:pic`) placeholder (idx=1) preceding `p:sp` body (idx=1) must shadow idx=1.
        let picDeck = try Presentation()
        let picLayout = try #require(picDeck.layout(type: "obj"))
        let picTree = try #require(picLayout.part.dom().firstChild(named: "p:cSld")?.firstChild(named: "p:spTree"))
        let picInsertIndex = try #require(picTree.children.firstIndex {
            if case .element(let e) = $0 { return e.name == "p:sp" }
            return false
        })
        picTree.children.insert(.element(makePicturePlaceholder(id: 310, name: "PicShadow", idx: 1,
            frame: Rect(x: .points(40), y: .points(160), width: .points(200), height: .points(150)))), at: picInsertIndex)
        picTree.appendElement(makePlaceholderShape(id: 311, name: "RealBody", type: "body", idx: 2,
            frame: Rect(x: .points(280), y: .points(160), width: .points(400), height: .points(260))))
        let picEngine = TemplateLayoutEngine(presentation: picDeck, measure: { _ in 10 })
        let picPlan = try picEngine.plan(
            title: "Headline",
            columns: [[LayoutParagraph("Body copy")]],
            preferredTypes: ["obj"],
            layoutURI: picLayout.part.uri.value
        )
        #expect(picPlan.textSlots.map(\.index) == [2])

        // (c) Post-slide-addition failure inside write() must roll back the newly added slide cleanly.
        let rollbackDeck = try Presentation()
        let rollbackLayout = try #require(rollbackDeck.layout(type: "obj"))
        let rollbackEngine = TemplateLayoutEngine(presentation: rollbackDeck, measure: { _ in 10 })
        let table = TemplateTableContent(rows: [["Col A", "Col B"], ["1", "2"]])
        let tablePlan = try rollbackEngine.plan(
            title: "Rollback Table",
            columns: [],
            preferredTypes: ["obj"],
            object: "tbl",
            layoutURI: rollbackLayout.part.uri.value,
            table: table
        )
        let prepared = try rollbackEngine.prepare(tablePlan, title: "Rollback Table", columns: [])
        // Mutate the layout after prepare() so slides.add(clonedFrom:) succeeds but replacePlaceholder(index: 1) throws.
        let rollbackTree = try #require(rollbackLayout.part.dom().firstChild(named: "p:cSld")?.firstChild(named: "p:spTree"))
        for shape in rollbackTree.children(named: "p:sp") {
            let ph = shape.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:nvPr")?.firstChild(named: "p:ph")
            if ph?[attribute: "idx"] == "1" { rollbackTree.removeChild(shape) }
        }
        let slideCountBefore = rollbackDeck.slides.count
        #expect(throws: Error.self) {
            _ = try rollbackEngine.write(tablePlan, prepared: prepared)
        }
        #expect(rollbackDeck.slides.count == slideCountBefore)

        // (d) Missing planned text placeholder during write() throws LayoutError and rolls back.
        let missingTextPrepared = TemplateLayoutEngine.PreparedSlide(
            bodies: [(999, XML.Element("p:txBody"))],
            tableStyle: nil,
            tableLayout: nil
        )
        #expect(throws: LayoutError.self) {
            _ = try rollbackEngine.write(tablePlan, prepared: missingTextPrepared)
        }
        #expect(rollbackDeck.slides.count == slideCountBefore)

        // (e) Multi-page writeTablePages rolls back already-written page 1 if page 2 fails.
        let multiDeck = try Presentation()
        let multiLayout = try #require(multiDeck.layout(type: "obj"))
        let multiEngine = TemplateLayoutEngine(presentation: multiDeck, measure: { _ in 10 })
        var rows = [["Item", "Value"]]
        for i in 0..<25 { rows.append(["Row \(i)", "Exact value \(i) that forces pagination across multiple slides"]) }
        let multiPlan = try multiEngine.planTablePages(
            title: "Paginated",
            table: TemplateTableContent(rows: rows),
            layoutURI: multiLayout.part.uri.value
        )
        #expect(multiPlan.pages.count >= 2)
        let style = multiEngine.objectStyle(layout: multiLayout, slot: multiPlan.pages[0].slide.objectSlot?.index)
        var preparedPages = try multiPlan.pages.map {
            try multiEngine.prepare($0.slide, title: multiPlan.title, columns: [], measuredTable: $0.slide.tableLayout, resolvedTableStyle: style)
        }
        // Corrupt page 2 so page 1 writes successfully and page 2 fails inside write().
        preparedPages[1] = TemplateLayoutEngine.PreparedSlide(
            bodies: [(999, XML.Element("p:txBody"))],
            tableStyle: nil,
            tableLayout: nil
        )
        let multiCountBefore = multiDeck.slides.count
        #expect(throws: LayoutError.self) {
            _ = try multiEngine.writeTablePages(multiPlan, prepared: preparedPages, style: style)
        }
        #expect(multiDeck.slides.count == multiCountBefore)
    }
}
