import Foundation
import Testing
@testable import Rostrum
@testable import RostrumLayout

@Suite struct TemplatePlaceholderCollisionTests {
    private func registerDejaVu(in deck: Presentation) throws {
        let fonts = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("RostrumTests/Fixtures/NativeGlyphPlacement/eligibility/fonts")
        for name in ["DejaVuSans", "DejaVuSans-Bold"] {
            try deck.fonts.register(contentsOf: fonts.appendingPathComponent(name + ".ttf"))
        }
    }

    @Test func collidingZeroIndexPlaceholderIsExcludedAndNeverDeletesSlideTitle() throws {
        let deck = try Presentation()
        try registerDejaVu(in: deck)
        let layout = try #require(deck.layout(type: "obj"))
        let spTree = try Slide.spTree(of: layout.part)

        // Force the content placeholder to omit idx (index == 0), colliding with title (index == 0).
        let contentShape = try #require(spTree.children(named: "p:sp").first { shape in
            let ph = shape.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:nvPr")?.firstChild(named: "p:ph")
            return ph != nil && ph?[attribute: "type"] != "title" && ph?[attribute: "type"] != "ctrTitle"
        })
        let contentPh = try #require(contentShape.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:nvPr")?.firstChild(named: "p:ph"))
        contentPh[attribute: "type"] = "pic"
        contentPh.attributes.removeAll { $0.name == "idx" }
        layout.part.markDirty()

        let engine = TemplateLayoutEngine(presentation: deck)

        // 1. A picture placeholder with omitted idx (0) colliding with title (0) must NOT be selected as pictureSlot;
        //    otherwise replacing pictureSlot deletes the slide title.
        let picPlan = try engine.plan(
            title: "Hero Title",
            columns: [],
            preferredTypes: ["obj"],
            picture: true,
            layoutURI: layout.part.uri.value
        )
        #expect(picPlan.title.index == 0)
        #expect(picPlan.pictureSlot == nil)

        // 2. A colliding idx==0 obj placeholder is skipped in favor of a distinct idx==2 obj placeholder,
        //    so table composition keeps the slide title intact alongside the table.
        contentPh[attribute: "type"] = "obj"
        let cleanCopy = contentShape.deepCopy()
        cleanCopy.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:cNvPr")?[attribute: "id"] = "99"
        cleanCopy.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:nvPr")?.firstChild(named: "p:ph")?[attribute: "idx"] = "2"
        spTree.insertChild(cleanCopy, beforeAnyOf: ["p:extLst"])
        layout.part.markDirty()

        let table = TemplateTableContent(rows: [["Metric", "Value"], ["ARR", "10M"]])
        let tablePlan = try engine.plan(
            title: "Quarterly Results",
            columns: [],
            preferredTypes: ["obj"],
            object: "tbl",
            layoutURI: layout.part.uri.value,
            table: table
        )
        #expect(tablePlan.title.index == 0)
        #expect(tablePlan.objectSlot?.index == 2)

        let slide = try engine.compose(tablePlan, title: "Quarterly Results", columns: [])
        #expect(slide.title?.textFrame?.text == "Quarterly Results")
        #expect(slide.shapes.all.contains { $0.kind == .table })

        // 3. Duplicate non-zero body placeholder indices are deduplicated so a 2-column plan
        //    picks distinct indices [2, 3] instead of colliding on [2, 2].
        let dupTwo = cleanCopy.deepCopy()
        dupTwo.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:cNvPr")?[attribute: "id"] = "100"
        // Give cleanCopy (idx 2) left half, dupTwo (also idx 2) right half, and cleanThree (idx 3) right half.
        func setFrame(_ el: XML.Element, x: Int, cx: Int) {
            let spPr = el.getOrAddChild("p:spPr", beforeAnyOf: ["p:style", "p:txBody", "p:extLst"])
            spPr.removeChildren(named: "a:xfrm")
            let xfrm = XML.Element("a:xfrm", children: [
                .element(XML.Element("a:off", attributes: [("x", String(x)), ("y", "1600200")])),
                .element(XML.Element("a:ext", attributes: [("cx", String(cx)), ("cy", "4500000")])),
            ])
            spPr.insertChild(xfrm, beforeAnyOf: ["a:custGeom", "a:prstGeom", "a:noFill", "a:solidFill", "a:ln", "a:extLst"])
        }
        setFrame(cleanCopy, x: 457_200, cx: 5_000_000)
        setFrame(dupTwo, x: 6_000_000, cx: 5_000_000)
        let cleanThree = dupTwo.deepCopy()
        cleanThree.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:cNvPr")?[attribute: "id"] = "101"
        cleanThree.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:nvPr")?.firstChild(named: "p:ph")?[attribute: "idx"] = "3"
        spTree.insertChild(dupTwo, beforeAnyOf: ["p:extLst"])
        spTree.insertChild(cleanThree, beforeAnyOf: ["p:extLst"])
        layout.part.markDirty()

        let twoColPlan = try engine.plan(
            title: "Two Columns",
            columns: [[LayoutParagraph("Left")], [LayoutParagraph("Right")]],
            preferredTypes: ["twoObj", "obj"],
            layoutURI: layout.part.uri.value
        )
        #expect(twoColPlan.textSlots.map(\.index) == [2, 3])
        let twoColSlide = try engine.compose(twoColPlan, title: "Two Columns",
            columns: [[LayoutParagraph("Left")], [LayoutParagraph("Right")]])
        #expect(twoColSlide.title?.textFrame?.text == "Two Columns")
        #expect(twoColSlide.placeholder(idx: 2)?.textFrame?.text == "Left")
        #expect(twoColSlide.placeholder(idx: 3)?.textFrame?.text == "Right")
    }
}
