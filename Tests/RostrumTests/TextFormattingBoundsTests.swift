import Foundation
import Testing
@testable import Rostrum

@Suite struct TextFormattingBoundsTests {
    private func newBox() throws -> (Presentation, TextFrame) {
        let deck = try Presentation()
        let box = try deck.slides[0].shapes.addTextBox(
            Rect(x: .inches(1), y: .inches(1), width: .inches(8), height: .inches(4)))
        return (deck, box.textFrame!)
    }

    @Test func spacingAndRunColorClearSiblingChoiceElements() throws {
        let (_, tf) = try newBox()
        tf.clear()
        let p = tf.addParagraph()
        let run = p.addRun("hello")

        // Seed imported-deck <xs:choice> siblings that differ from what setters write:
        // a:spcPct inside a:spcBef/a:spcAft, a:spcPts inside a:lnSpc, and a:noFill/a:gradFill on a:rPr.
        let pPr = p.p.getOrAddChild("a:pPr", beforeAnyOf: ["a:r", "a:endParaRPr", "a:extLst"])
        let spcBef = pPr.getOrAddChild("a:spcBef")
        spcBef.appendElement(XML.Element("a:spcPct", attributes: [("val", "100000")]))
        let spcAft = pPr.getOrAddChild("a:spcAft")
        spcAft.appendElement(XML.Element("a:spcPct", attributes: [("val", "100000")]))
        let lnSpc = pPr.getOrAddChild("a:lnSpc")
        lnSpc.appendElement(XML.Element("a:spcPts", attributes: [("val", "1200")]))

        let rPr = run.r.getOrAddChild("a:rPr", beforeAnyOf: ["a:t"])
        rPr.appendElement(XML.Element("a:noFill"))

        p.setSpacing(beforePoints: 6, afterPoints: 8)
        p.setLineSpacing(1.25)
        run.color = Color("112233")

        #expect(pPr.firstChild(named: "a:spcBef")?.childElements.map(\.name) == ["a:spcPts"])
        #expect(pPr.firstChild(named: "a:spcAft")?.childElements.map(\.name) == ["a:spcPts"])
        #expect(pPr.firstChild(named: "a:lnSpc")?.childElements.map(\.name) == ["a:spcPct"])
        let runFills = rPr.childElements.map(\.name).filter { Fill.choiceNames.contains($0) }
        #expect(runFills == ["a:solidFill"])

        // Setting color = nil should also clear non-solid fills (e.g. a:gradFill).
        rPr.appendElement(XML.Element("a:gradFill"))
        run.color = nil
        let remainingFills = rPr.childElements.map(\.name).filter { Fill.choiceNames.contains($0) }
        #expect(remainingFills.isEmpty)
    }

    @Test func nonFiniteAndExtremeTextFormattingValuesDoNotTrap() throws {
        let (deck, tf) = try newBox()
        tf.clear()
        let p = tf.addParagraph()
        let run = p.addRun("bounded")

        // Baseline valid values must survive non-finite writes unchanged.
        p.setSpacing(beforePoints: 6, afterPoints: 12)
        p.setLineSpacing(1.2)
        run.fontSize = 18
        run.letterSpacing = -1.5
        run.baselinePercent = 25

        for nonFinite in [Double.nan, .infinity, -.infinity] {
            p.setSpacing(beforePoints: nonFinite, afterPoints: nonFinite)
            p.setLineSpacing(nonFinite)
            run.fontSize = nonFinite
            run.letterSpacing = nonFinite
            run.baselinePercent = nonFinite
        }

        let pPr = try #require(p.p.firstChild(named: "a:pPr"))
        #expect(pPr.firstChild(named: "a:spcBef")?.firstChild(named: "a:spcPts")?[attribute: "val"] == "600")
        #expect(pPr.firstChild(named: "a:spcAft")?.firstChild(named: "a:spcPts")?[attribute: "val"] == "1200")
        #expect(pPr.firstChild(named: "a:lnSpc")?.firstChild(named: "a:spcPct")?[attribute: "val"] == "120000")
        #expect(run.fontSize == 18)
        #expect(run.letterSpacing == -1.5)
        #expect(run.baselinePercent == 25)

        // Finite out-of-range values clamp to ECMA-376 DrawingML bounds without trapping.
        p.setSpacing(beforePoints: -10, afterPoints: 1e18)
        p.setLineSpacing(1e18)
        run.fontSize = 1e18
        run.letterSpacing = -1e18
        run.baselinePercent = 1e18
        #expect(pPr.firstChild(named: "a:spcBef")?.firstChild(named: "a:spcPts")?[attribute: "val"] == "0")
        #expect(pPr.firstChild(named: "a:spcAft")?.firstChild(named: "a:spcPts")?[attribute: "val"] == "158400")
        #expect(pPr.firstChild(named: "a:lnSpc")?.firstChild(named: "a:spcPct")?[attribute: "val"] == "13200000")
        #expect(run.fontSize == 4000)
        #expect(run.letterSpacing == -4000)
        #expect(run.baselinePercent == 100)

        p.setLineSpacing(-5)
        run.fontSize = 0.1
        run.letterSpacing = 1e18
        run.baselinePercent = -1e18
        #expect(pPr.firstChild(named: "a:lnSpc")?.firstChild(named: "a:spcPct")?[attribute: "val"] == "0")
        #expect(run.fontSize == 1)
        #expect(run.letterSpacing == 4000)
        #expect(run.baselinePercent == -100)

        // HeadersFooters.addFieldBox with non-finite and extreme caption sizes.
        let nanStyle = deck.style.with(.caption) { $0.sizePt = .nan }
        try deck.showSlideNumbers(style: nanStyle)
        let hugeStyle = deck.style.with(.caption) { $0.sizePt = 1e18 }
        try deck.showDate(style: hugeStyle)
        let dom = try deck.slides[0].part.dom()
        func fields(in e: XML.Element) -> [XML.Element] {
            (e.name == "a:fld" ? [e] : []) + e.childElements.flatMap(fields(in:))
        }
        let allFields = fields(in: dom)
        let numField = try #require(allFields.first { $0[attribute: "type"] == "slidenum" })
        let dateField = try #require(allFields.first { $0[attribute: "type"] == "datetime" })
        #expect(numField.firstChild(named: "a:rPr")?[attribute: "sz"] == "1100")
        #expect(dateField.firstChild(named: "a:rPr")?[attribute: "sz"] == "400000")
        #expect(try deck.validate().isEmpty)
    }
}
