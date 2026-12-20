import Foundation
import Testing
@testable import Rostrum

@Suite struct TemplateAuthoringTests {
    @Test(arguments: ["\n", "\r", "\r\n"])
    func templateLineEndingsBecomeSingleSoftBreaks(ending: String) throws {
        let deck = try Presentation()
        let slide = try deck.slides.add(clonedFrom: #require(deck.layout(type: "obj")))
        try slide.fillPlaceholder(index: 1, paragraphs: [("First" + ending + "Second", 0)])
        let paragraph = try #require(slide.placeholder(idx: 1)?.textFrame?.paragraphs.first)
        #expect(paragraph.p.children(named: "a:br").count == 1)
        #expect(paragraph.plainText == "First\nSecond")
    }

    @Test func legacyMasterWithoutTitleStyleUsesNative44PointFallbackWithoutMutation() throws {
        let deck = try Presentation()
        deck.theme.majorFont = "DejaVu Sans"
        let layout = try #require(deck.layout(type: "obj"))
        let master = try #require(layout.master)
        try master.part.dom().removeChildren(named: "p:txStyles")
        master.part.markDirty()
        let slide = try deck.slides.add(clonedFrom: layout)
        try slide.fillPlaceholder(index: 0, paragraphs: [("Tables use native cell geometry", 0)])
        let title = try #require(slide.title)
        let body = try #require(title.element.firstChild(named: "p:txBody"))
        let before = try deck.serializedData()
        let geometry = RichTextLayout(textBody: body, width: 860, height: 80,
            theme: slide.master?.theme,
            inheritedStyles: RichTextLayout.inheritedStyles(for: title.element, owner: slide.part, package: deck.package))
        #expect(geometry.lines.flatMap(\.spans).allSatisfy { $0.run.fontSize == 44 && $0.run.fontFamily == "DejaVu Sans" })
        #expect(layout.textDefaults(for: 0).paragraph.firstChild(named: "a:defRPr")?[attribute: "sz"] == "4400")
        #expect(try deck.serializedData() == before)
    }

    @Test func newMasterDeclaresTheSizesPowerPointAndThePlannerMustUse() throws {
        let deck = try Presentation()
        let layout = try #require(deck.layout(type: "obj"))
        let title = layout.textDefaults(for: 0).paragraph.firstChild(named: "a:defRPr")
        let body = layout.textDefaults(for: 1).paragraph.firstChild(named: "a:defRPr")
        #expect(title?[attribute: "sz"] == "4400")
        #expect(title?[attribute: "kern"] == "0")
        #expect(title?.firstChild(named: "a:latin")?[attribute: "typeface"] == "+mj-lt")
        #expect(body?[attribute: "sz"] == "1800")
        let reopened = try Presentation(data: deck.serializedData())
        #expect(try reopened.validate().isEmpty)
        #expect(reopened.layout(type: "obj")?.textDefaults(for: 0).paragraph.serialized()
            == layout.textDefaults(for: 0).paragraph.serialized())
    }

    @Test func explicitParagraphsContainNativeSoftBreaksAndReadBackTheirWords() throws {
        let deck = try Presentation()
        let slide = try deck.slides.add(clonedFrom: #require(deck.layout(type: "obj")))
        let words = "Alpha\t12.5\nBeta\t38.0\n\nGamma\t7.25\n"
        try slide.fillPlaceholder(index: 1, paragraphs: [(words, 0), ("Indented line retained", 1)])
        let frame = try #require(slide.placeholder(idx: 1)?.textFrame)
        #expect(frame.paragraphs.count == 2)
        #expect(frame.paragraphs[0].p.children(named: "a:br").count == 4)
        #expect(frame.paragraphs[0].runs.allSatisfy { !$0.text.contains("\n") })
        #expect(frame.text == words + "\nIndented line retained")
        let reopened = try Presentation(data: deck.serializedData())
        #expect(try reopened.slides[1].placeholder(idx: 1)?.textFrame?.text == frame.text)
        #expect(try reopened.validate().isEmpty)
    }

    @Test func textFrameReadIncludesFieldsAndBreaksWithoutChangingImportedXML() throws {
        let deck = try Presentation()
        let part = try deck.slides[0].part
        let body = try XML.parse(Data("<p:txBody><a:bodyPr/><a:lstStyle/><a:p><a:r><a:t>Slide </a:t></a:r><a:fld id=\"field\" type=\"slidenum\"><a:t>7</a:t></a:fld><a:br/><a:r><a:t>Notes</a:t></a:r></a:p></p:txBody>".utf8))
        let before = body.serialized()
        #expect(TextFrame(txBody: body, part: part).text == "Slide 7\nNotes")
        #expect(body.serialized() == before)
    }

    @Test func instantiationKeepsMasterLayoutAndThemeBytes() throws {
        let template = try Presentation()
        template.documentKind = .template
        _ = try template.bulletSlide("Starter content to remove", ["Private example"])
        let bytes = try template.serializedData()
        let deck = try Presentation.fromTemplate(data: bytes)
        #expect(deck.slides.count == 0)
        #expect(deck.documentKind == .presentation)
        let before = try ZipReader(data: bytes)
        let after = try ZipReader(data: deck.serializedData())
        for name in before.entryNames where name.hasPrefix("ppt/slideMasters/") || name.hasPrefix("ppt/slideLayouts/") || name.hasPrefix("ppt/theme/") {
            #expect(try before.data(forEntry: name) == after.data(forEntry: name), "Changed \(name)")
        }
        #expect(try Presentation(data: bytes).slides.count == 2)
    }

    @Test func starterRemovalPreservesListMarkupAndUnrelatedRelationships() throws {
        let source = try Presentation()
        source.documentKind = .template
        let first = try source.slides[0]
        try first.setNotes("Shared starter notes")
        let notes = try first.part.related(by: RelType.notesSlide, in: source.package)
        let other = try source.slides.add()
        other.part.rels.add(type: RelType.notesSlide, target: other.part.uri.relativeReference(to: notes.uri))
        try other.addComment("Starter review", author: "Reviewer")
        try source.setSections([("Starter", 0)])
        let main = source.presentationPart
        let list = try #require(try main.dom().firstChild(named: "p:sldIdLst"))
        list.children.insert(.comment("keep"), at: 1)
        list.children.append(.processingInstruction(target: "order", data: "retained"))
        main.markDirty()
        let extra = source.package.addPart(uri: PackURI("/ppt/other.bin"),
                                           contentType: "application/octet-stream", blob: Data([1, 2, 3]))
        main.rels.add(type: "urn:other", target: "other.bin")
        let expected = main.rels.items.filter { $0.type != RelType.slide }
        let deck = try Presentation.fromTemplate(data: source.serializedData())
        #expect(deck.slides.count == 0)
        #expect(deck.sections.count == 0)
        #expect(deck.presentationPart.rels.items == expected)
        #expect(deck.package.parts[notes.uri] == nil)
        #expect(!deck.package.parts.values.contains { $0.contentType == ModernComments.commentsContentType })
        try deck.slides.add()
        let saved = try deck.serializedData()
        let reopened = try Presentation(data: saved)
        let order = try #require(try reopened.presentationPart.dom().firstChild(named: "p:sldIdLst"))
        #expect(order.serialized().contains("<!--keep--><?order retained?>"))
        #expect(try reopened.slides[0].notesText == "")
        #expect(try reopened.package.part(at: extra.uri).decodedData() == extra.decodedData())
        #expect(try reopened.serializedData() == saved)
    }

    @Test(arguments: ["duplicate relationship", "shared part", "missing relationship"])
    func templateExtractionRefusesAmbiguousOrUnresolvedStarters(kind: String) throws {
        let deck = try Presentation()
        deck.documentKind = .template
        try deck.slides.add()
        let main = deck.presentationPart
        let entries = try #require(try main.dom().firstChild(named: "p:sldIdLst")).childElements
        let firstID = try #require(entries[0][attribute: "r:id"])
        switch kind {
        case "duplicate relationship":
            main.rels.add(rId: firstID, type: "urn:other", target: "other.bin", isExternal: true)
        case "shared part":
            entries[1][attribute: "r:id"] = main.rels.add(type: RelType.slide, target: "SLIDES/slide%31.xml")
        default: entries[1][attribute: "r:id"] = "missing"
        }
        main.markDirty()
        let bytes = try deck.serializedData()
        #expect(throws: RostrumError.self) { _ = try Presentation.fromTemplate(data: bytes) }
        #expect(try Presentation(data: bytes).serializedData() == bytes)
    }

    @Test func publishedLayoutHasNoSlideTextAndGeometryReallyInherits() throws {
        let deck = try Presentation()
        try deck.compileThemeMaster()
        let slide = try deck.bulletSlide("Specific confidential title", ["Specific confidential content"])
        let titleFrame = try #require(slide.title?.frame)
        let layout = try deck.publishLayout(of: slide, named: "Content")
        #expect(!(try layout.part.dom()).serialized().contains("confidential"))
        #expect(slide.title?.explicitFrame == nil)
        #expect(slide.effectiveFrame(of: try #require(slide.title)) == titleFrame)
        let newSlide = try deck.slides.add(clonedFrom: layout)
        #expect(newSlide.placeholders.count == 2)
        try newSlide.fillPlaceholder(index: 0, paragraphs: [("New title", 0)])
        let reopened = try Presentation(data: deck.serializedData())
        try reopened.validateTemplateBindings()
        #expect(try reopened.slides[2].title?.textFrame?.text == "New title")
        #expect(try reopened.validate().isEmpty)
        let ids = try layout.part.dom().firstChild(named: "p:cSld")?.firstChild(named: "p:spTree")?.childElements.compactMap {
            $0.childElements.first?.firstChild(named: "p:cNvPr")?[attribute: "id"]
        } ?? []
        #expect(ids.count == Set(ids).count)
    }

    @Test func publishedStatTilesSuppressInheritedBodyBullets() throws {
        let deck = try Presentation()
        try deck.compileThemeMaster()
        let slide = try deck.metricsSlide("Measured values", metrics: [(value: "13", label: "Canonical arcs"), (value: "100", label: "Samples per arc")])
        try deck.publishLayout(of: slide, named: "Metrics")
        let reopened = try Presentation(data: deck.serializedData())
        let result = try reopened.slides[1]
        let tiles = result.shapes.all.filter { $0.textFrame?.text.hasPrefix("13\n") == true || $0.textFrame?.text.hasPrefix("100\n") == true }
        #expect(tiles.count == 2)
        for tile in tiles {
            for paragraph in tile.element.firstChild(named: "p:txBody")!.children(named: "a:p") {
                #expect(paragraph.firstChild(named: "a:pPr")?.firstChild(named: "a:buNone") != nil)
                #expect(paragraph.firstChild(named: "a:pPr")?[attribute: "marL"] == "0")
                #expect(paragraph.firstChild(named: "a:pPr")?[attribute: "indent"] == "0")
            }
        }
        #expect(try reopened.validate().isEmpty)
    }

    @Test func placeholderOnChartRetainsBinding() throws {
        let deck = try Presentation()
        let layout = try #require(deck.layout(type: "obj"))
        let slide = try deck.slides.add(clonedFrom: layout)
        let slot = try #require(slide.placeholder(idx: 1))
        let chart = try slide.shapes.addChart(.barClustered, data: ChartData(categories: ["A"], series: [.init(name: "Values", values: [2])]), frame: try #require(slide.effectiveFrame(of: slot)))
        try slide.replacePlaceholder(index: 1, with: chart)
        #expect(slide.placeholder(idx: 1)?.kind == .chart)
        #expect(slide.placeholders.count == 2)
    }

    @Test func instantiationRejectsPresentationMasqueradingAsTemplate() throws {
        #expect(throws: RostrumError.self) { _ = try Presentation.fromTemplate(data: Presentation().serializedData()) }
    }
}
