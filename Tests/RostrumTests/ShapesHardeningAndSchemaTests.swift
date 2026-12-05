import Foundation
import Testing
@testable import Rostrum

@Suite("Shapes numeric hardening, schema ordering, and EG_EffectProperties choice")
struct ShapesHardeningAndSchemaTests {
    private func childNames(_ element: XML.Element) -> [String] {
        element.childElements.map(\.name)
    }

    @Test func shapeFrameSetFillSetLineAndEnableSoftShadowPreserveSchemaOrderAndChoice() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]

        // 1. Group frame setter keeps a:off and a:ext before a:chOff/a:chExt and clamps negative extents.
        let group = try slide.shapes.addGroup(
            Rect(x: .inches(1), y: .inches(1), width: .inches(4), height: .inches(3))
        )
        let grpXfrm = try #require(ShapeTransform.element(of: group.element))
        grpXfrm.removeChildren(named: "a:off")
        grpXfrm.removeChildren(named: "a:ext")
        group.frame = Rect(x: EMU(50), y: EMU(60), width: EMU(-200), height: EMU(-300))
        #expect(childNames(grpXfrm) == ["a:off", "a:ext", "a:chOff", "a:chExt"])
        #expect(grpXfrm.firstChild(named: "a:ext")?[attribute: "cx"] == "0")
        #expect(grpXfrm.firstChild(named: "a:ext")?[attribute: "cy"] == "0")

        // 2. Group setFill creates p:grpSpPr before child shapes and inserts fill before a:effectDag/a:scene3d.
        let groupNoPr = try slide.shapes.addGroup(
            Rect(x: .inches(1), y: .inches(1), width: .inches(3), height: .inches(2))
        )
        _ = try groupNoPr.contents.addShape(
            .rectangle,
            frame: Rect(x: .inches(1), y: .inches(1), width: .inches(1), height: .inches(1)),
            fill: .none
        )
        groupNoPr.element.removeChildren(named: "p:grpSpPr")
        try groupNoPr.setFill(.solid(Color("112233")))
        #expect(childNames(groupNoPr.element) == ["p:nvGrpSpPr", "p:grpSpPr", "p:sp"])

        // 3. setFill, setLine, and enableSoftShadow respect a:effectDag and a:scene3d order + EG_EffectProperties choice.
        let shape = try slide.shapes.addShape(
            .rectangle,
            frame: Rect(x: .inches(2), y: .inches(2), width: .inches(2), height: .inches(1)),
            fill: .none
        )
        let spPr = try #require(shape.element.firstChild(named: "p:spPr"))
        spPr.removeChildren(named: "a:solidFill")
        spPr.removeChildren(named: "a:noFill")
        spPr.removeChildren(named: "a:ln")
        spPr.appendElement(XML.Element("a:effectDag"))
        spPr.appendElement(XML.Element("a:scene3d"))

        try shape.setFill(.solid(Color("AABBCC")))
        shape.setLine(Line(color: Color("000000"), width: .points(1)))
        #expect(childNames(spPr) == ["a:xfrm", "a:prstGeom", "a:solidFill", "a:ln", "a:effectDag", "a:scene3d"])

        // enableSoftShadow must remove a:effectDag (xsd:choice exclusivity) and place a:effectLst before a:scene3d.
        shape.enableSoftShadow()
        #expect(spPr.firstChild(named: "a:effectDag") == nil)
        #expect(childNames(spPr) == ["a:xfrm", "a:prstGeom", "a:solidFill", "a:ln", "a:effectLst", "a:scene3d"])
    }

    @Test func rotationRoundedRectAndConnectorGuardNonFiniteAndExtremeValuesWithoutTrapping() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        let shape = try slide.shapes.addShape(
            .rectangle,
            frame: Rect(x: .inches(1), y: .inches(1), width: .inches(2), height: .inches(1)),
            fill: .none
        )

        // Normal rotation values preserve exact behavior.
        shape.rotation = 45
        #expect(shape.rotation == 45)
        shape.rotation = -30
        #expect(shape.rotation == -30)
        shape.rotation = 0
        #expect(ShapeTransform.element(of: shape.element)?[attribute: "rot"] == nil)

        // Non-finite and extreme finite rotations must not trap.
        shape.rotation = .nan
        #expect(shape.rotation == 0)
        shape.rotation = .infinity
        #expect(shape.rotation == 0)
        shape.rotation = -.infinity
        #expect(shape.rotation == 0)
        shape.rotation = 1e20
        #expect(shape.rotation.isFinite)
        shape.rotation = -1e20
        #expect(shape.rotation.isFinite)
        shape.rotation = .greatestFiniteMagnitude
        #expect(shape.rotation.isFinite)

        // Extreme cornerRadius in addRoundedRectangle must clamp to 50_000 (or 0 for negative) without trapping.
        let hugeRadius = try slide.shapes.addRoundedRectangle(
            Rect(x: .inches(1), y: .inches(1), width: EMU(100), height: EMU(100)),
            cornerRadius: EMU(Int.max),
            fill: .none
        )
        #expect(hugeRadius.adjustment("adj") == 50_000)

        let negativeRadius = try slide.shapes.addRoundedRectangle(
            Rect(x: .inches(1), y: .inches(1), width: EMU(100), height: EMU(100)),
            cornerRadius: EMU(Int.min),
            fill: .none
        )
        #expect(negativeRadius.adjustment("adj") == 0)

        // Extreme connector endpoints must not trap on signed Int subtraction overflow.
        let extremeConnector = try slide.shapes.addConnector(
            .straight,
            from: (x: EMU(Int.min), y: EMU(Int.min)),
            to: (x: EMU(Int.max), y: EMU(Int.max))
        )
        let cxnExt = try #require(ShapeTransform.element(of: extremeConnector.element)?.firstChild(named: "a:ext"))
        #expect((cxnExt[attribute: "cx"].flatMap(Int.init) ?? -1) >= 0)
        #expect((cxnExt[attribute: "cy"].flatMap(Int.init) ?? -1) >= 0)
    }
}
