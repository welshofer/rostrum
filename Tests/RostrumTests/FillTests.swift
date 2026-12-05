import Foundation
import Testing
@testable import Rostrum

@Suite struct FillTests {
    private var png: Data {
        var b: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        func be32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
        b += be32(13); b += Array("IHDR".utf8); b += be32(40); b += be32(30); b += [8, 6, 0, 0, 0]; b += be32(0)
        b += be32(0); b += Array("IEND".utf8); b += be32(0)
        return Data(b)
    }
    private let frame = Rect(x: .inches(1), y: .inches(1), width: .inches(4), height: .inches(3))

    private func lastSpPr(_ deck: Presentation) throws -> XML.Element {
        let tree = try deck.slides[0].part.dom()
            .firstChild(named: "p:cSld")!.firstChild(named: "p:spTree")!
        return tree.children(named: "p:sp").last!.firstChild(named: "p:spPr")!
    }

    @Test func shapeImageFillEmitsDrawingMLBlipFill() throws {
        let deck = try Presentation()
        try deck.slides[0].shapes.addShape(.rectangle, frame: frame, fill: .image(png))
        let spPr = try lastSpPr(deck)
        // The fill wrapper is a:blipFill (DrawingML), NOT p:blipFill (picture).
        let blip = try #require(spPr.firstChild(named: "a:blipFill"))
        #expect(spPr.firstChild(named: "p:blipFill") == nil)
        // r:embed resolves to a real image relationship + media part.
        let rId = try #require(blip.firstChild(named: "a:blip")?[attribute: "r:embed"])
        #expect(try deck.slides[0].part.rels.relationship(withId: rId)?.type == RelType.image)
        #expect(deck.package.parts.keys.contains { $0.value.hasPrefix("/ppt/media/") })
        // Schema order: a:blipFill precedes a:ln.
        let names = spPr.childElements.map(\.name)
        #expect(names.firstIndex(of: "a:blipFill")! < names.firstIndex(of: "a:ln")!)
    }

    @Test func stretchVsTile() throws {
        let deck = try Presentation()
        try deck.slides[0].shapes.addShape(.rectangle, frame: frame, fill: .image(png))                 // stretch
        try deck.slides[0].shapes.addShape(.rectangle, frame: frame, fill: .image(png, fit: .tile(scale: 0.5)))
        let shapes = try deck.slides[0].part.dom()
            .firstChild(named: "p:cSld")!.firstChild(named: "p:spTree")!.children(named: "p:sp")
        let stretch = shapes[shapes.count - 2].firstChild(named: "p:spPr")!.firstChild(named: "a:blipFill")!
        let tile = shapes[shapes.count - 1].firstChild(named: "p:spPr")!.firstChild(named: "a:blipFill")!
        #expect(stretch.firstChild(named: "a:stretch")?.firstChild(named: "a:fillRect") != nil)
        #expect(tile.firstChild(named: "a:tile")?[attribute: "sx"] == "50000")
    }

    @Test func slideBackgroundImage() throws {
        let deck = try Presentation()
        try deck.slides[0].setBackground(.image(png))
        let cSld = try deck.slides[0].part.dom().firstChild(named: "p:cSld")!
        // p:bg is the first child of p:cSld; a:blipFill lives in p:bgPr.
        #expect(cSld.childElements.first?.name == "p:bg")
        let bgPr = cSld.firstChild(named: "p:bg")!.firstChild(named: "p:bgPr")!
        let names = bgPr.childElements.map(\.name)
        #expect(names.firstIndex(of: "a:blipFill")! < names.firstIndex(of: "a:effectLst")!)
    }

    @Test func radialGradientEmitsPathNotLin() throws {
        let deck = try Presentation()
        try deck.slides[0].shapes.addShape(.rectangle, frame: frame,
            fill: .gradient(.radial(from: Color("FF0000"), to: Color("0000FF"))))
        let grad = try lastSpPr(deck).firstChild(named: "a:gradFill")!
        let names = grad.childElements.map(\.name)
        #expect(names == ["a:gsLst", "a:path"])
        #expect(grad.firstChild(named: "a:path")?[attribute: "path"] == "circle")
        #expect(grad.firstChild(named: "a:lin") == nil)
    }

    @Test func pictureAndFillShareOneMediaPart() throws {
        let deck = try Presentation()
        try deck.slides[0].shapes.addPicture(png, x: .inches(1), y: .inches(1))
        try deck.slides[0].shapes.addShape(.rectangle, frame: frame, fill: .image(png))
        // Same bytes → one media part, but two distinct relationships.
        let media = deck.package.parts.keys.filter { $0.value.hasPrefix("/ppt/media/") }
        #expect(media.count == 1)
        let imageRels = try deck.slides[0].part.rels.items.filter { $0.type == RelType.image }
        #expect(imageRels.count == 2)
        #expect(Set(imageRels.map(\.rId)).count == 2)
        // Content type rides on an extension Default, not a per-part Override.
        #expect(deck.package.contentTypes.overrides[media.first!] == nil)
        #expect(deck.package.contentTypes.defaults["png"] != nil)
    }

    @Test func imageFillWithoutPackageThrows() throws {
        let deck = try Presentation()
        let table = try deck.slides[0].shapes.addTable(rows: 1, columns: 1, frame: frame)
        #expect(throws: RostrumError.self) {
            let detached = TableCell(tc: try table.cell(0, 0).tc, part: table.part)
            try detached.setFill(.image(png))
        }
    }

    @Test func imageAndGradientDeckIsDeterministicAndReopens() throws {
        func build() throws -> Data {
            let deck = try Presentation()
            try deck.slides[0].setBackground(.image(png))
            try deck.slides[0].shapes.addShape(.rectangle, frame: frame, fill: .image(png, fit: .tile()))
            try deck.slides[0].shapes.addShape(.rectangle,
                frame: Rect(x: .inches(6), y: .inches(1), width: .inches(3), height: .inches(3)),
                fill: .gradient(.radial(from: Color("18A999"), to: Color("0B1D33"))))
            return try deck.serializedData()
        }
        let a = try build(), b = try build()
        #expect(a == b)                          // same input → byte-identical
        _ = try Presentation(data: a)            // reopens (inflate + CRC verify)
        _ = try ZipReader(data: a)               // valid archive
    }

    @Test func nonFiniteHugeAndNegativeFillParametersAreClampedWithoutTrapping() throws {
        // Negative / non-finite / huge alpha on solidAlpha must not trap and must emit 0...100_000.
        let negAlphaEl = Fill.solidAlpha(Color("112233"), -0.5).makeElement()
        let negAlphaVal = try #require(negAlphaEl.firstChild(named: "a:srgbClr")?.firstChild(named: "a:alpha")?[attribute: "val"].flatMap(Int.init))
        #expect((0...100_000).contains(negAlphaVal))
        #expect(negAlphaVal == 0)

        let nanAlphaEl = Fill.solidAlpha(Color("112233"), .nan).makeElement()
        #expect(nanAlphaEl.firstChild(named: "a:srgbClr")?.firstChild(named: "a:alpha") == nil)

        let infAlphaEl = Fill.solidAlpha(Color("112233"), -.infinity).makeElement()
        let infAlphaVal = try #require(infAlphaEl.firstChild(named: "a:srgbClr")?.firstChild(named: "a:alpha")?[attribute: "val"].flatMap(Int.init))
        #expect(infAlphaVal == 0)

        let hugeAlphaEl = Fill.solidAlpha(Color("112233"), 1e18).makeElement()
        #expect(hugeAlphaEl.firstChild(named: "a:srgbClr")?.firstChild(named: "a:alpha") == nil)

        // Gradient with non-finite/huge/negative stop positions, alpha, and angle must not trap
        // and must emit valid OOXML ranges: pos in 0...100_000, ang in 0..<21_600_000.
        let grad = GradientFill(stops: [
            GradientStop(position: 1e18, color: Color("FF0000"), alpha: 1e18),
            GradientStop(position: .nan, color: Color("00FF00"), alpha: .nan),
            GradientStop(position: -0.5, color: Color("0000FF"), alpha: -0.5),
            GradientStop(position: .infinity, color: Color("FFFFFF"), alpha: -.infinity),
        ], angleDegrees: -45)
        let gradEl = Fill.gradient(grad).makeElement()
        let stops = try #require(gradEl.firstChild(named: "a:gsLst")).children(named: "a:gs")
        #expect(stops.count == 4)
        let positions = try stops.map { try #require($0[attribute: "pos"].flatMap(Int.init)) }
        #expect(positions.allSatisfy { (0...100_000).contains($0) })
        #expect(positions == positions.sorted())
        let negAng = try #require(gradEl.firstChild(named: "a:lin")?[attribute: "ang"].flatMap(Int.init))
        #expect(negAng == 18_900_000)

        for badAngle in [Double.nan, .infinity, -.infinity, 1e18, 360.0] {
            let el = Fill.gradient(GradientFill(from: .black, to: .white, angleDegrees: badAngle)).makeElement()
            let ang = try #require(el.firstChild(named: "a:lin")?[attribute: "ang"].flatMap(Int.init))
            #expect((0..<21_600_000).contains(ang))
        }
    }

    @Test func failedSetFillAndSetBackgroundPreserveExistingStateAtomically() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        try slide.setBackground(.solid(Color("112233")))
        _ = try slide.shapes.addShape(.rectangle, frame: frame, fill: .solid(Color("445566")))
        let cleanData = try deck.serializedData()
        let reopened = try Presentation(data: cleanData)
        let reopenedSlide = try reopened.slides[0]
        let reopenedShape = try #require(reopenedSlide.shapes.all.last)
        let beforeXML = try reopenedSlide.part.dom().serialized()
        #expect(!reopenedSlide.part.isDirty)

        // Invalid image bytes must fail without stripping the existing shape fill or marking dirty.
        #expect(throws: Error.self) {
            try reopenedShape.setFill(.image(Data([1, 2, 3])))
        }
        #expect(!reopenedSlide.part.isDirty)
        #expect(try reopenedSlide.part.dom().serialized() == beforeXML)
        #expect(reopenedShape.element.firstChild(named: "p:spPr")?.firstChild(named: "a:solidFill") != nil)

        // Invalid image bytes must fail without stripping the existing slide background or marking dirty.
        #expect(throws: Error.self) {
            try reopenedSlide.setBackground(.image(Data([1, 2, 3])))
        }
        #expect(!reopenedSlide.part.isDirty)
        #expect(try reopenedSlide.part.dom().serialized() == beforeXML)
        #expect(reopenedSlide.solidBackground == Color("112233"))
        #expect(try reopened.serializedData() == cleanData)
    }
}
