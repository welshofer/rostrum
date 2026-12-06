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

    @Test func textFitReadabilityFloorUsesAuthoredParagraphSizes() throws {
        // 1. Small bullet marker (9pt via a:buSzPts) on an 18pt autofit body placeholder
        //    must NOT distort the 12pt body readability floor and reject a valid autofit.
        let markerDeck = try Presentation()
        let markerLayout = try #require(markerDeck.layout(type: "obj"))
        let markerShape = try #require(
            markerLayout.part.dom().firstChild(named: "p:cSld")?.firstChild(named: "p:spTree")?
                .children(named: "p:sp").first { shape in
                    shape.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:nvPr")?.firstChild(named: "p:ph")?[attribute: "idx"] == "1"
                }
        )
        let markerTxBody = try #require(markerShape.firstChild(named: "p:txBody"))
        markerTxBody.removeChildren(named: "a:bodyPr")
        markerTxBody.children.insert(.element(XML.Element("a:bodyPr", children: [
            .element(XML.Element("a:normAutofit")),
        ])), at: 0)
        markerTxBody.removeChildren(named: "a:lstStyle")
        let markerLstStyle = XML.Element("a:lstStyle", children: [
            .element(XML.Element("a:lvl1pPr", children: [
                .element(XML.Element("a:buSzPts", attributes: [("val", "900")])),
                .element(XML.Element("a:buChar", attributes: [("char", "•")])),
                .element(XML.Element("a:defRPr", attributes: [("sz", "1800")])),
            ])),
        ])
        markerTxBody.children.insert(.element(markerLstStyle), at: 1)
        markerShape.firstChild(named: "p:spPr")?.removeChildren(named: "a:xfrm")
        markerShape.firstChild(named: "p:spPr")?.appendElement(XML.Element("a:xfrm", children: [
            .element(XML.Element("a:off", attributes: [("x", String(EMU.points(40).rawValue)), ("y", String(EMU.points(120).rawValue))])),
            .element(XML.Element("a:ext", attributes: [("cx", String(EMU.points(400).rawValue)), ("cy", String(EMU.points(90).rawValue))])),
        ]))
        markerLayout.part.markDirty()

        // 4 lines at 18pt (~100pt > 90pt frame) shrink comfortably at ~80% (~14.4pt >= 12pt),
        // whereas using the 9pt bullet marker as minimum would force lower = 100% and fail.
        let markerParagraphs = (1...4).map { LayoutParagraph("Point \($0): concise authored copy") }
        let markerEngine = TemplateLayoutEngine(presentation: markerDeck)
        let markerPlan = try markerEngine.plan(
            title: "Bullet Marker Floor",
            columns: [markerParagraphs],
            preferredTypes: ["obj"],
            layoutURI: markerLayout.part.uri.value
        )
        let markerFit = try #require(markerPlan.textFits[1])
        #expect(markerFit.fontScale < 1.0)
        #expect(markerFit.fontScale * 18.0 >= 12.0 - 0.01)
    }

    @Test func textFitEnforcesReadabilityFloorForTruncatedAuthoredParagraphs() throws {
        // Truncated (>64-line) overflow must still enforce the 12pt floor of a smaller
        // level-1 authored paragraph that sits past line 64 in the unscaled measurement.
        let truncDeck = try Presentation()
        truncDeck.slideSize = (.points(960), .points(1300))
        let truncLayout = try #require(truncDeck.layout(type: "obj"))
        let truncShape = try #require(
            truncLayout.part.dom().firstChild(named: "p:cSld")?.firstChild(named: "p:spTree")?
                .children(named: "p:sp").first { shape in
                    shape.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:nvPr")?.firstChild(named: "p:ph")?[attribute: "idx"] == "1"
                }
        )
        let truncTxBody = try #require(truncShape.firstChild(named: "p:txBody"))
        truncTxBody.removeChildren(named: "a:bodyPr")
        truncTxBody.children.insert(.element(XML.Element("a:bodyPr", children: [
            .element(XML.Element("a:normAutofit")),
        ])), at: 0)
        truncTxBody.removeChildren(named: "a:lstStyle")
        let truncLstStyle = XML.Element("a:lstStyle", children: [
            .element(XML.Element("a:lvl1pPr", children: [
                .element(XML.Element("a:buNone")),
                .element(XML.Element("a:defRPr", attributes: [("sz", "2400")])),
            ])),
            .element(XML.Element("a:lvl2pPr", children: [
                .element(XML.Element("a:buNone")),
                .element(XML.Element("a:defRPr", attributes: [("sz", "1400")])),
            ])),
        ])
        truncTxBody.children.insert(.element(truncLstStyle), at: 1)
        truncShape.firstChild(named: "p:spPr")?.removeChildren(named: "a:xfrm")
        truncShape.firstChild(named: "p:spPr")?.appendElement(XML.Element("a:xfrm", children: [
            .element(XML.Element("a:off", attributes: [("x", String(EMU.points(40).rawValue)), ("y", String(EMU.points(120).rawValue))])),
            .element(XML.Element("a:ext", attributes: [("cx", String(EMU.points(180).rawValue)), ("cy", String(EMU.points(1000).rawValue))])),
        ]))
        truncLayout.part.markDirty()

        // At 100% (24pt), level-0 wraps to 66 lines (>65 maxLines) so the trailing 14pt level-1
        // paragraph is truncated from `original.layout.lines`. At ~60% scale all 660 words + footnote
        // fit within 1000pt (<64 lines), but shrink level-1 below 12pt, whereas at >= 85.7% (12/14)
        // it still exceeds 1000pt. Without the 14pt level-1 paragraph, 24pt alone scales down and fits.
        let leadWords = String(repeating: "M ", count: 660)
        let truncEngine = TemplateLayoutEngine(presentation: truncDeck)
        let level0OnlyPlan = try truncEngine.plan(
            title: "Truncated Level Floor Control",
            columns: [[LayoutParagraph(leadWords, level: 0)]],
            preferredTypes: ["obj"],
            layoutURI: truncLayout.part.uri.value
        )
        let level0Fit = try #require(level0OnlyPlan.textFits[1])
        #expect(level0Fit.fontScale < 0.85)
        let truncParagraphs = [
            LayoutParagraph(leadWords, level: 0),
            LayoutParagraph("Footnote detail", level: 1),
        ]
        #expect(throws: LayoutError.self) {
            _ = try truncEngine.plan(
                title: "Truncated Level Floor",
                columns: [truncParagraphs],
                preferredTypes: ["obj"],
                layoutURI: truncLayout.part.uri.value
            )
        }
    }

    @Test func planningAndTablePaginationPropagateCancellationError() async throws {
        // 1. validateObject throwing CancellationError must propagate CancellationError,
        //    not be swallowed into LayoutError.cannotFit.
        let deck = try Presentation()
        let layout = try #require(deck.layout(type: "obj"))
        let engine = TemplateLayoutEngine(presentation: deck, measure: { _ in 10 })
        #expect(throws: CancellationError.self) {
            _ = try engine.plan(
                title: "Cancelled object",
                columns: [],
                preferredTypes: ["obj"],
                object: "chart",
                layoutURI: layout.part.uri.value,
                validateObject: { _, _ in throw CancellationError() }
            )
        }

        // 2. Cancelled Task calling TemplateLayoutEngine.plan must throw CancellationError.
        let planTask = Task<Void, Error> {
            let d = try Presentation()
            let e = TemplateLayoutEngine(presentation: d, measure: { _ in 10 })
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try e.plan(title: "Cancelled", columns: [[LayoutParagraph("Body")]], preferredTypes: ["obj"])
        }
        await #expect(throws: CancellationError.self) { try await planTask.value }

        // 3. Cancelled Task calling planTablePages (estimated and measured column sizing) must throw CancellationError.
        for sizing in [TableColumnSizing.estimated, .measured()] {
            let pagesTask = Task<Void, Error> {
                let d = try Presentation()
                let e = TemplateLayoutEngine(presentation: d, measure: { _ in 10 })
                let table = TemplateTableContent(
                    rows: [["Col A", "Col B"], ["Row 1", "Longer detail text for column sizing"]],
                    columnSizing: sizing
                )
                withUnsafeCurrentTask { $0?.cancel() }
                _ = try e.planTablePages(title: "Cancelled table", table: table)
            }
            await #expect(throws: CancellationError.self) { try await pagesTask.value }
        }

        // 4. Cancelled Task calling TableLayoutEngine.plan must throw CancellationError.
        let tableTask = Task<Void, Error> {
            let d = try Presentation()
            let slide = try d.slides[0]
            let table = try slide.shapes.addTable(
                rows: 2, columns: 2,
                frame: Rect(x: .inches(1), y: .inches(1), width: .inches(8), height: .inches(3))
            )
            table.setContents([["A", "B"], ["1", "2"]])
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try TableLayoutEngine(presentation: d).plan(table)
        }
        await #expect(throws: CancellationError.self) { try await tableTask.value }

        // 5. Mid-plan cancellation during titleFit enters `table.planned(...)` (exercising
        //    TableColumnOptimizer.plan / TableLayoutEngine.plan and `TemplateLayoutEngine.plan`'s
        //    `catch is CancellationError` block) and propagates CancellationError cleanly.
        for sizing in [TableColumnSizing.measured(), .estimated] {
            let midPlanTask = Task<Bool, Error> {
                let d = try Presentation()
                let objLayout = try #require(d.layout(type: "obj"))
                var measuredTitle = false
                let e = TemplateLayoutEngine(presentation: d, measure: { _ in
                    measuredTitle = true
                    withUnsafeCurrentTask { $0?.cancel() }
                    return 10
                })
                let rows = [["Header A", "Header B", "Header C"]] + (1...8).map {
                    ["Item \($0)", "Medium description text \($0) that triggers width transfers", "Short \($0)"]
                }
                let table = TemplateTableContent(rows: rows, columnSizing: sizing)
                do {
                    _ = try e.plan(
                        title: "Measured table",
                        columns: [],
                        preferredTypes: ["obj"],
                        object: "tbl",
                        layoutURI: objLayout.part.uri.value,
                        table: table
                    )
                    return false
                } catch is CancellationError {
                    return measuredTitle
                }
            }
            let enteredPlanBeforeCancelling = try await midPlanTask.value
            #expect(enteredPlanBeforeCancelling)
        }

        // 6. Mid-operation cancellation triggered inside planTablePages's per-layout `do/catch`
        //    must rethrow CancellationError instead of swallowing it into `failures`.
        let midPaginateTask = Task<Void, Error> {
            let d = try Presentation()
            let e = TemplateLayoutEngine(presentation: d, measure: { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return 10
            })
            let table = TemplateTableContent(
                rows: [["Col A", "Col B"], ["Row 1", "Detail text"]],
                columnSizing: .measured()
            )
            _ = try e.planTablePages(title: "Mid-cancelled table", table: table)
        }
        await #expect(throws: CancellationError.self) { try await midPaginateTask.value }
    }

    @Test func tableWidthsEnforceOneEMUFloorForExtremeWeights() throws {
        let twoColExtreme = TemplateTableContent(
            rows: [["A", "B"], ["1", "2"]],
            columnWeights: [1.0, 1e12],
            columnSizing: .measured()
        )
        let eightInches = EMU.inches(8)
        let widthsA = try twoColExtreme.widths(for: eightInches)
        #expect(widthsA.count == 2)
        #expect(widthsA.allSatisfy { $0.rawValue >= 1 })
        #expect(widthsA.reduce(.zero, +) == eightInches)

        let reversedExtreme = TemplateTableContent(
            rows: [["A", "B"], ["1", "2"]],
            columnWeights: [1e12, 1.0],
            columnSizing: .measured()
        )
        let widthsB = try reversedExtreme.widths(for: eightInches)
        #expect(widthsB.count == 2)
        #expect(widthsB.allSatisfy { $0.rawValue >= 1 })
        #expect(widthsB.reduce(.zero, +) == eightInches)

        let threeColExtreme = TemplateTableContent(
            rows: [["A", "B", "C"], ["1", "2", "3"]],
            columnWeights: [1.0, 1e12, 1.0],
            columnSizing: .measured()
        )
        let widthsC = try threeColExtreme.widths(for: eightInches)
        #expect(widthsC.count == 3)
        #expect(widthsC.allSatisfy { $0.rawValue >= 1 })
        #expect(widthsC.reduce(.zero, +) == eightInches)

        // Exact boundary: 2 EMU across 2 columns gives [1 EMU, 1 EMU]; narrower throws LayoutError.
        #expect(try twoColExtreme.widths(for: EMU(2)) == [EMU(1), EMU(1)])
        #expect(throws: LayoutError.self) { _ = try twoColExtreme.widths(for: EMU(1)) }
        #expect(throws: LayoutError.self) { _ = try twoColExtreme.widths(for: .zero) }

        // Feasible .measured() planning must succeed even starting from extreme positive weights.
        let deck = try Presentation()
        let engine = TemplateLayoutEngine(presentation: deck)
        let plan = try engine.plan(
            title: "Extreme Weights",
            columns: [],
            preferredTypes: ["obj"],
            object: "tbl",
            table: twoColExtreme
        )
        let layout = try #require(plan.tableLayout)
        #expect(layout.fits)
        #expect(layout.columnWidths.allSatisfy { $0.rawValue >= 1 })
    }

    @Test func composeTablePagesRejectsStaleFittedTitleScaleOrFrame() throws {
        // 1. Mutating title font size so fitted `fontScale` changes (while raw layout `title.frame`
        //    and table geometry stay identical) must be rejected by `composeTablePages`.
        let scaleDeck = try Presentation()
        let scaleLayout = try #require(scaleDeck.layout(type: "obj"))
        let scaleTitle = try #require(
            scaleLayout.part.dom().firstChild(named: "p:cSld")?.firstChild(named: "p:spTree")?
                .children(named: "p:sp").first { shape in
                    shape.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:nvPr")?.firstChild(named: "p:ph")?[attribute: "type"] == "title"
                }
        )
        let scaleTxBody = try #require(scaleTitle.firstChild(named: "p:txBody"))
        func setTitleStyle(txBody: XML.Element, autofit: String, sz: String) {
            txBody.removeChildren(named: "a:bodyPr")
            txBody.children.insert(.element(XML.Element("a:bodyPr", children: [
                .element(XML.Element(autofit)),
            ])), at: 0)
            txBody.removeChildren(named: "a:lstStyle")
            txBody.children.insert(.element(XML.Element("a:lstStyle", children: [
                .element(XML.Element("a:lvl1pPr", children: [
                    .element(XML.Element("a:defRPr", attributes: [("sz", sz)])),
                ])),
            ])), at: 1)
        }
        setTitleStyle(txBody: scaleTxBody, autofit: "a:normAutofit", sz: "2000")
        scaleLayout.part.markDirty()

        let table = TemplateTableContent(rows: [["Metric", "Value"], ["Latency", "12ms"]])
        let longTitle = "Quarterly Platform Reliability and Throughput Performance Summary Across Regions"
        let scaleEngine = TemplateLayoutEngine(presentation: scaleDeck)
        let scalePlan = try scaleEngine.planTablePages(
            title: longTitle,
            table: table,
            layoutURI: scaleLayout.part.uri.value
        )
        let titleIdx = try #require(scalePlan.pages.first?.slide.title.index)
        let beforeFit = try #require(scalePlan.pages.first?.slide.textFits[titleIdx])
        #expect(beforeFit.fontScale == 1.0)

        // Increase title size so normAutofit shrinks fontScale while raw title.frame stays identical.
        setTitleStyle(txBody: scaleTxBody, autofit: "a:normAutofit", sz: "3600")
        scaleLayout.part.markDirty()
        let replannedScale = try scaleEngine.planTablePages(
            title: longTitle,
            table: table,
            layoutURI: scaleLayout.part.uri.value
        )
        let afterFit = try #require(replannedScale.pages.first?.slide.textFits[titleIdx])
        #expect(afterFit.fontScale < beforeFit.fontScale)
        #expect(replannedScale.pages.first?.slide.title.frame == scalePlan.pages.first?.slide.title.frame)

        let initialCount = scaleDeck.slides.count
        do {
            _ = try scaleEngine.composeTablePages(scalePlan)
            Issue.record("Expected composeTablePages to reject stale title fontScale")
        } catch let error as LayoutError {
            #expect(error.description.contains("geometry changed"))
        }
        #expect(scaleDeck.slides.count == initialCount)

        // 2. Mutating title font size without autofit so `titleFit` expands the fitted `frame`
        //    into the wider content span (while raw layout `title.frame` and `fontScale` stay identical) must also fail.
        let frameDeck = try Presentation()
        let frameLayout = try #require(frameDeck.layout(type: "obj"))
        let frameTitle = try #require(
            frameLayout.part.dom().firstChild(named: "p:cSld")?.firstChild(named: "p:spTree")?
                .children(named: "p:sp").first { shape in
                    shape.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:nvPr")?.firstChild(named: "p:ph")?[attribute: "type"] == "title"
                }
        )
        let frameTxBody = try #require(frameTitle.firstChild(named: "p:txBody"))
        frameTitle.firstChild(named: "p:spPr")?.removeChildren(named: "a:xfrm")
        frameTitle.firstChild(named: "p:spPr")?.appendElement(XML.Element("a:xfrm", children: [
            .element(XML.Element("a:off", attributes: [("x", String(EMU.points(40).rawValue)), ("y", String(EMU.points(20).rawValue))])),
            .element(XML.Element("a:ext", attributes: [("cx", String(EMU.points(180).rawValue)), ("cy", String(EMU.points(42).rawValue))])),
        ]))
        setTitleStyle(txBody: frameTxBody, autofit: "a:noAutofit", sz: "1200")
        frameLayout.part.markDirty()

        let frameEngine = TemplateLayoutEngine(presentation: frameDeck)
        let mediumTitle = String(repeating: "W ", count: 14)
        let framePlan = try frameEngine.planTablePages(
            title: mediumTitle,
            table: table,
            layoutURI: frameLayout.part.uri.value
        )
        let frameTitleIdx = try #require(framePlan.pages.first?.slide.title.index)
        let beforeFrameFit = try #require(framePlan.pages.first?.slide.textFits[frameTitleIdx])
        #expect(beforeFrameFit.frame.width == .points(180))
        #expect(beforeFrameFit.fontScale == 1.0)

        // Increase font size so narrow 180x42pt frame wraps to 2 lines (>42pt) and textFit vertically expands fitted frame.height at fontScale == 1.0.
        setTitleStyle(txBody: frameTxBody, autofit: "a:noAutofit", sz: "2400")
        frameLayout.part.markDirty()
        let replannedFrame = try frameEngine.planTablePages(
            title: mediumTitle,
            table: table,
            layoutURI: frameLayout.part.uri.value
        )
        let afterFrameFit = try #require(replannedFrame.pages.first?.slide.textFits[frameTitleIdx])
        #expect(afterFrameFit.frame.height > beforeFrameFit.frame.height)
        #expect(afterFrameFit.fontScale == beforeFrameFit.fontScale)
        #expect(replannedFrame.pages.first?.slide.title.frame == framePlan.pages.first?.slide.title.frame)

        let frameInitialCount = frameDeck.slides.count
        do {
            _ = try frameEngine.composeTablePages(framePlan)
            Issue.record("Expected composeTablePages to reject stale expanded title frame")
        } catch let error as LayoutError {
            #expect(error.description.contains("geometry changed"))
        }
        #expect(frameDeck.slides.count == frameInitialCount)
    }

    @Test func layoutPlanningPreservesDeterministicRankingAndTablePaginationAcrossManyLayouts() throws {
        // Clone multiple "obj" layouts with varying content widths (narrow, equal-width tie, wide)
        // on the first master to verify Schwartzian precomputation and single-layout planTablePages
        // preserve exact ranking, area tie-breaking, package-offset order, and table pagination selection.
        let deck = try Presentation()
        let baseObj = try #require(deck.layout(type: "obj"))
        let master = try #require(deck.slideMasters.first)
        let masterDOM = try master.part.dom()
        let sldLayoutIdLst = try #require(masterDOM.firstChild(named: "p:sldLayoutIdLst"))
        let existingIds = sldLayoutIdLst.children(named: "p:sldLayoutId").compactMap { $0[attribute: "id"].flatMap(UInt32.init) }
        var nextLayoutId = (existingIds.max() ?? 2_147_483_648) + 1
        var nextLayoutNum = deck.allLayouts.count + 1

        func addObjVariant(name: String, bodyWidthPt: Double, bodyHeightPt: Double) throws -> String {
            let uri = PackURI("/ppt/slideLayouts/slideLayout\(nextLayoutNum).xml")
            nextLayoutNum += 1
            let copy = try baseObj.part.dom().deepCopy()
            copy.firstChild(named: "p:cSld")?[attribute: "name"] = name
            if let objShape = copy.firstChild(named: "p:cSld")?.firstChild(named: "p:spTree")?
                .children(named: "p:sp").first(where: {
                    $0.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:nvPr")?.firstChild(named: "p:ph")?[attribute: "idx"] == "1"
                }) {
                objShape.firstChild(named: "p:spPr")?.removeChildren(named: "a:xfrm")
                objShape.firstChild(named: "p:spPr")?.appendElement(XML.Element("a:xfrm", children: [
                    .element(XML.Element("a:off", attributes: [("x", String(EMU.points(40).rawValue)), ("y", String(EMU.points(120).rawValue))])),
                    .element(XML.Element("a:ext", attributes: [
                        ("cx", String(EMU.points(bodyWidthPt).rawValue)),
                        ("cy", String(EMU.points(bodyHeightPt).rawValue)),
                    ])),
                ]))
            }
            let part = deck.package.addPart(uri: uri, contentType: ContentType.slideLayout, blob: Data(copy.serialized().utf8))
            part.rels.add(type: RelType.slideMaster, target: uri.relativeReference(to: master.part.uri))
            let rId = master.part.rels.add(type: RelType.slideLayout, target: master.part.uri.relativeReference(to: uri))
            sldLayoutIdLst.appendElement(XML.Element("p:sldLayoutId", attributes: [("id", String(nextLayoutId)), ("r:id", rId)]))
            nextLayoutId += 1
            master.part.markDirty()
            return uri.value
        }

        // Add narrow layouts, two equal-largest-area layouts (to test package-offset tie-break), and filler layouts.
        _ = try addObjVariant(name: "Narrow Obj A", bodyWidthPt: 300, bodyHeightPt: 250)
        _ = try addObjVariant(name: "Narrow Obj B", bodyWidthPt: 400, bodyHeightPt: 300)
        let firstWidestURI = try addObjVariant(name: "Widest Obj First", bodyWidthPt: 880, bodyHeightPt: 390)
        let secondWidestURI = try addObjVariant(name: "Widest Obj Second", bodyWidthPt: 880, bodyHeightPt: 390)
        for i in 0..<12 {
            _ = try addObjVariant(name: "Medium Obj \(i)", bodyWidthPt: 500 + Double(i * 5), bodyHeightPt: 320)
        }
        #expect(deck.allLayouts.count >= 18)

        let engine = TemplateLayoutEngine(presentation: deck)
        // Equal-rank, equal-largest-area tie breaks deterministically by earlier package offset.
        let bestPlan = try engine.plan(
            title: "Deterministic Ranking",
            columns: [[LayoutParagraph("Clear concise content")]],
            preferredTypes: ["obj"]
        )
        #expect(bestPlan.layout.part.uri.value == firstWidestURI)

        // variant: 1 deterministically picks the second equal-largest-area layout.
        let secondPlan = try engine.plan(
            title: "Deterministic Ranking",
            columns: [[LayoutParagraph("Clear concise content")]],
            preferredTypes: ["obj"],
            variant: 1
        )
        #expect(secondPlan.layout.part.uri.value == secondWidestURI)

        // planTablePages across all 18+ layouts picks the widest layout (fewest pages / lowest penalty)
        // and produces identical results to planning that single layout directly.
        let rows = [["Item", "Description"]] + (1...14).map { ["Row \($0)", "Measured table detail \($0)"] }
        let table = TemplateTableContent(rows: rows, columnSizing: .measured())
        let multiLayoutTablePlan = try engine.planTablePages(title: "Paginated Table", table: table, preferredTypes: ["obj"])
        let directTablePlan = try engine.planTablePages(
            title: "Paginated Table",
            table: table,
            preferredTypes: ["obj"],
            layoutURI: firstWidestURI
        )
        #expect(multiLayoutTablePlan.pages.first?.slide.layout.part.uri.value == firstWidestURI)
        #expect(multiLayoutTablePlan.pages.count == directTablePlan.pages.count)
        #expect(multiLayoutTablePlan.pages.map(\.bodyRows) == directTablePlan.pages.map(\.bodyRows))
    }
}
