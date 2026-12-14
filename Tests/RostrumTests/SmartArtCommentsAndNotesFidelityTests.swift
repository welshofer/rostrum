import Foundation
import Testing
@testable import Rostrum

@Suite struct SmartArtCommentsAndNotesFidelityTests {

    // MARK: - SmartArt MS-ODRAWXML Fidelity

    @Test func smartArtDataModelExtUsesStandardDSPURIAndMinVer() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        let frame = Rect(x: .inches(0.5), y: .inches(1), width: .inches(8), height: .inches(4))

        try slide.shapes.addSmartArt(items: ["Plan", "Build", "Ship"], frame: frame, layout: .process, includeDrawing: true)
        try slide.shapes.addSmartArt(
            nodes: [SmartArt.Node("CEO", children: [SmartArt.Node("VP Eng"), SmartArt.Node("VP Sales")])],
            frame: frame, includeDrawing: true)

        for index in [1, 2] {
            let dataPart = try deck.package.part(at: PackURI("/ppt/diagrams/data\(index).xml"))
            let xml = String(decoding: dataPart.blob, as: UTF8.self)
            #expect(!xml.contains("{C1C4B2C5-EE94-4FBA-B6DD-F449D9B2D5BA}"),
                    "data\(index).xml must not use non-standard extension URI")
            let dom = try dataPart.dom()
            let ext = try #require(dom.firstChild(named: "dgm:extLst")?.firstChild(named: "a:ext"))
            #expect(ext[attribute: "uri"] == SmartArt.nsDSP)
            let dataModelExt = try #require(ext.firstChild(named: "dsp:dataModelExt"))
            #expect(dataModelExt[attribute: "minVer"] == MinimalTemplate.nsA)
            #expect(dataModelExt[attribute: "relId"]?.isEmpty == false)
        }
    }

    @Test func smartArtCachedDrawingsUseSchemaValidDspSpAndStrictRenderCleanly() throws {
        let deck = try Presentation()
        let frame = Rect(x: .inches(0.5), y: .inches(1), width: .inches(8.5), height: .inches(4.5))

        // Slide 0: Process (straightConnector1 + triangle tailEnd)
        let s0 = try deck.slides[0]
        try s0.shapes.addSmartArt(items: ["Discover", "Design", "Deliver"], frame: frame, layout: .process, includeDrawing: true)

        // Slide 1: Cycle 3 items (curved cubic-bezier connector + triangle tailEnd)
        let s1 = try deck.slides.add()
        try s1.shapes.addSmartArt(items: ["Build", "Measure", "Learn"], frame: frame, layout: .cycle, includeDrawing: true)

        // Slide 2: Cycle 2 items (vertical alignment where dx == 0)
        let s2 = try deck.slides.add()
        try s2.shapes.addSmartArt(items: ["Input", "Output"], frame: frame, layout: .cycle, includeDrawing: true)

        // Slide 3: Hierarchy (bentConnector3)
        let s3 = try deck.slides.add()
        try s3.shapes.addSmartArt(
            nodes: [SmartArt.Node("Root", children: [
                SmartArt.Node("Left", children: [SmartArt.Node("Leaf")]),
                SmartArt.Node("Right"),
            ])],
            frame: frame, includeDrawing: true)

        for drawingIdx in 1...4 {
            let drawingPart = try deck.package.part(at: PackURI("/ppt/diagrams/drawing\(drawingIdx).xml"))
            let raw = String(decoding: drawingPart.blob, as: UTF8.self)
            #expect(!raw.contains("dsp:cxnSp"), "drawing\(drawingIdx).xml must not contain schema-illegal dsp:cxnSp")
            #expect(!raw.contains("dsp:nvCxnSpPr"), "drawing\(drawingIdx).xml must not contain dsp:nvCxnSpPr")
            #expect(!raw.contains("dsp:cNvCxnSpPr"), "drawing\(drawingIdx).xml must not contain dsp:cNvCxnSpPr")

            let tree = try #require(try drawingPart.dom().firstChild(named: "dsp:spTree"))
            let connectors = tree.children(named: "dsp:sp").filter {
                ($0.firstChild(named: "dsp:nvSpPr")?.firstChild(named: "dsp:cNvPr")?[attribute: "name"] ?? "")
                    .hasPrefix("Connector ")
            }
            #expect(!connectors.isEmpty, "drawing\(drawingIdx).xml must emit connector dsp:sp elements")
        }

        // SVG rendering must produce zero geometry/omitted-shape/border issues and render connectors + arrowheads.
        for slideIdx in 0..<4 {
            let rendered = try deck.renderSVGReportingProblems(slideAt: slideIdx, strictRendering: false)
            let drawingIssues = rendered.problems.fidelityIssues.filter {
                $0.code == .unsupportedGeometry || $0.code == .omittedShape || $0.code == .unsupportedBorder
            }
            #expect(drawingIssues.isEmpty, "slide \(slideIdx) had drawing fidelity issues: \(drawingIssues)")
            #expect(rendered.svg.contains("data-rostrum-diagram=\"cached\""))
            if slideIdx == 0 {
                #expect(rendered.svg.contains("<line ") && rendered.svg.contains("marker-end="))
            } else if slideIdx == 1 || slideIdx == 2 {
                #expect(rendered.svg.contains("C") && rendered.svg.contains("marker-end="))
            } else {
                #expect(rendered.svg.contains("<path "))
            }
        }
    }

    @Test func smartArtExtractsExplicitNodeAndAssistantPointsAndIgnoresStructuralPoints() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        try slide.shapes.addSmartArt(items: ["Placeholder"], frame: Rect(x: .zero, y: .zero, width: .inches(6), height: .inches(4)))

        // Replace data1.xml with a PowerPoint-style org chart using explicit type="node" and type="asst"
        // alongside non-content structural points (doc, parTrans, sibTrans, pres) that even carry text.
        let dataPart = try deck.package.part(at: PackURI("/ppt/diagrams/data1.xml"))
        let orgChartXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <dgm:dataModel xmlns:dgm="\(SmartArt.nsDGM)" xmlns:a="\(MinimalTemplate.nsA)">
          <dgm:ptLst>
            <dgm:pt modelId="1" type="doc"><dgm:t><a:bodyPr/><a:lstStyle/><a:p><a:r><a:t>DocIgnore</a:t></a:r></a:p></dgm:t></dgm:pt>
            <dgm:pt modelId="2" type="node"><dgm:t><a:bodyPr/><a:lstStyle/><a:p><a:r><a:t>CEO</a:t></a:r></a:p></dgm:t></dgm:pt>
            <dgm:pt modelId="3" type="asst"><dgm:t><a:bodyPr/><a:lstStyle/><a:p><a:r><a:t>Chief of Staff</a:t></a:r></a:p></dgm:t></dgm:pt>
            <dgm:pt modelId="4"><dgm:t><a:bodyPr/><a:lstStyle/><a:p><a:r><a:t>VP Engineering</a:t></a:r></a:p></dgm:t></dgm:pt>
            <dgm:pt modelId="5" type="parTrans"><dgm:t><a:bodyPr/><a:lstStyle/><a:p><a:r><a:t>ParTransIgnore</a:t></a:r></a:p></dgm:t></dgm:pt>
            <dgm:pt modelId="6" type="sibTrans"><dgm:t><a:bodyPr/><a:lstStyle/><a:p><a:r><a:t>SibTransIgnore</a:t></a:r></a:p></dgm:t></dgm:pt>
            <dgm:pt modelId="7" type="pres"><dgm:t><a:bodyPr/><a:lstStyle/><a:p><a:r><a:t>PresIgnore</a:t></a:r></a:p></dgm:t></dgm:pt>
          </dgm:ptLst>
          <dgm:cxnLst>
            <dgm:cxn modelId="10" srcId="1" destId="2" srcOrd="0" destOrd="0"/>
            <dgm:cxn modelId="11" srcId="2" destId="3" srcOrd="0" destOrd="0"/>
            <dgm:cxn modelId="12" srcId="2" destId="4" srcOrd="1" destOrd="0"/>
          </dgm:cxnLst>
          <dgm:bg/>
          <dgm:whole/>
        </dgm:dataModel>
        """
        dataPart.replaceBlob(Data(orgChartXML.utf8))

        #expect(slide.smartArtTexts == [["CEO", "Chief of Staff", "VP Engineering"]])
        #expect(slide.smartArtTrees == [[
            SmartArt.Node("CEO", children: [
                SmartArt.Node("Chief of Staff"),
                SmartArt.Node("VP Engineering"),
            ])
        ]])

        // Also verify fallback flat extraction path when no doc/parOf roots exist.
        let flatXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <dgm:dataModel xmlns:dgm="\(SmartArt.nsDGM)" xmlns:a="\(MinimalTemplate.nsA)">
          <dgm:ptLst>
            <dgm:pt modelId="2" type="node"><dgm:t><a:bodyPr/><a:lstStyle/><a:p><a:r><a:t>Alpha</a:t></a:r></a:p></dgm:t></dgm:pt>
            <dgm:pt modelId="3" type="asst"><dgm:t><a:bodyPr/><a:lstStyle/><a:p><a:r><a:t>Beta</a:t></a:r></a:p></dgm:t></dgm:pt>
            <dgm:pt modelId="4" type="pres"><dgm:t><a:bodyPr/><a:lstStyle/><a:p><a:r><a:t>Ignored</a:t></a:r></a:p></dgm:t></dgm:pt>
          </dgm:ptLst>
          <dgm:cxnLst/>
          <dgm:bg/>
          <dgm:whole/>
        </dgm:dataModel>
        """
        dataPart.replaceBlob(Data(flatXML.utf8))
        #expect(slide.smartArtTrees == [[SmartArt.Node("Alpha"), SmartArt.Node("Beta")]])
    }

    // MARK: - LegacyComments Performance & Correctness

    @Test func legacyCommentsKeepExistingAuthorsDOMHotAndFormatValidTimestamps() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]

        let first = try slide.addLegacyComment("First note", author: "Ada Lovelace", initials: "AL")
        let authorsPart = try LegacyComments.authorPart(in: deck.package)
        let domAfterFirst = try authorsPart.dom()

        let second = try slide.addLegacyComment("Second note", author: "Ada Lovelace", initials: "AL")
        let third = try slide.addLegacyComment("Third note", author: "Grace Hopper", initials: "GH")
        let domAfterThird = try authorsPart.dom()

        // Existing commentAuthors.xml DOM must stay hot rather than being invalidated via replaceBlob.
        #expect(domAfterFirst === domAfterThird)
        #expect(first.id == "1")
        #expect(second.id == "2")
        #expect(third.id == "1")
        #expect(slide.legacyComments.map(\.text) == ["First note", "Second note", "Third note"])

        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for comment in slide.legacyComments {
            let ts = try #require(comment.createdTimestamp)
            #expect(ts.count == 24 && ts.hasSuffix("Z"))
            #expect(parser.date(from: ts) != nil)
        }

        // Verify zero-formatter iso8601UTC matches ISO8601DateFormatter on edge dates.
        let edgeDates: [(Date, String)] = [
            (Date(timeIntervalSince1970: 0), "1970-01-01T00:00:00.000Z"),
            (Date(timeIntervalSince1970: -0.5), "1969-12-31T23:59:59.500Z"),
            (Date(timeIntervalSince1970: 951_868_800.001), "2000-03-01T00:00:00.001Z"),
            (Date(timeIntervalSince1970: 1_709_251_199.999), "2024-02-29T23:59:59.999Z"),
        ]
        for (date, expected) in edgeDates {
            #expect(LegacyComments.iso8601UTC(date) == expected)
            #expect(parser.string(from: date) == expected)
        }

        // Round-trip through save to verify dirty authorsPart flushes properly.
        let reopened = try Presentation(data: try deck.serializedData())
        let rtComments = try reopened.slides[0].legacyComments
        #expect(rtComments.map(\.text) == ["First note", "Second note", "Third note"])
        #expect(rtComments.map(\.authorName) == ["Ada Lovelace", "Ada Lovelace", "Grace Hopper"])
        let rtAuthorsRoot = try LegacyComments.authorPart(in: reopened.package).dom()
        let adaRecord = try #require(LegacyComments.elements(rtAuthorsRoot, named: "cmAuthor").first { $0[attribute: "name"] == "Ada Lovelace" })
        #expect(adaRecord[attribute: "lastIdx"] == "2")

        // Also test edit, reposition, delete, and post-delete guard.
        try second.setText("Edited second")
        try second.setPosition(x: .inches(2), y: .inches(3))
        #expect(second.text == "Edited second")
        #expect(second.position?.x == .inches(2) && second.position?.y == .inches(3))
        try second.delete()
        #expect(slide.legacyComments.map(\.text) == ["First note", "Third note"])
        #expect(throws: RostrumError.self) { try second.setText("After delete") }
        #expect(throws: RostrumError.self) { try second.setPosition(x: .zero, y: .zero) }
        #expect(throws: RostrumError.self) { try second.delete() }
    }

    @Test func legacyCommentsIgnoresNestedNonDirectCmElements() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        _ = try slide.addLegacyComment("Direct", author: "Reviewer")

        let rel = try #require(slide.part.rels.first(ofType: LegacyComments.commentsRelType))
        let commentsPart = try deck.package.part(at: PackURI.resolve(target: rel.target, relativeTo: slide.part.uri.baseURI))
        let root = try commentsPart.dom()
        let extLst = XML.Element("p:extLst", children: [
            .element(XML.Element("p:ext", attributes: [("uri", "{00000000-0000-0000-0000-000000000001}")], children: [
                .element(XML.Element("p:cm", attributes: [("authorId", "0"), ("idx", "99")], children: [
                    .element(XML.Element("p:text", children: [.text("NestedIgnore")]))
                ]))
            ]))
        ])
        root.appendElement(extLst)

        #expect(slide.legacyComments.map(\.text) == ["Direct"])
    }

    // MARK: - NotesPageRenderer Registration & Canonicalization

    @Test func notesMasterRegistrationHandlesAliasedAndDefaultNamespacesWithoutCloningPresentation() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        try slide.setNotes("Speaker note for registration check")

        let notesRel = try #require(slide.part.rels.first(ofType: RelType.notesSlide))
        let notesPart = try deck.package.part(at: PackURI.resolve(target: notesRel.target, relativeTo: slide.part.uri.baseURI))
        let masterRel = try #require(notesPart.rels.first(ofType: RelType.notesMaster))
        let masterPart = try deck.package.part(at: PackURI.resolve(target: masterRel.target, relativeTo: notesPart.uri.baseURI))

        // 1. Canonical presentation.xml -> registered and notes render includes text without unregistered warning.
        #expect(try NotesPageRenderContext.isNotesMasterRegistered(
            masterPart, in: deck.presentationPart, package: deck.package) == true)
        let baselineResult = try deck.renderNotesSVGReportingProblems(slideAt: 0)
        #expect(!baselineResult.problems.fidelityIssues.contains { $0.message.contains("not registered") })
        #expect(baselineResult.svg.contains("Speaker note for registration check"))

        // 2. Aliased prefixes (ns0: + rel:) -> still recognized as registered.
        let presRel = try #require(deck.presentationPart.rels.first(ofType: RelType.notesMaster))
        let originalPresXML = try XML.document(deck.presentationPart.dom())
        let slideRel = try #require(deck.presentationPart.rels.first(ofType: RelType.slide))
        let aliasedPres = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <ns0:presentation xmlns:ns0="\(MinimalTemplate.nsP)" xmlns:rel="\(MinimalTemplate.nsR)">
          <ns0:sldMasterIdLst/>
          <ns0:notesMasterIdLst><ns0:notesMasterId rel:id="\(presRel.rId)"/></ns0:notesMasterIdLst>
          <ns0:sldIdLst><ns0:sldId id="256" rel:id="\(slideRel.rId)"/></ns0:sldIdLst>
          <ns0:sldSz cx="9144000" cy="6858000"/>
          <ns0:notesSz cx="6858000" cy="9144000"/>
        </ns0:presentation>
        """
        deck.presentationPart.replaceBlob(Data(aliasedPres.utf8))
        #expect(try NotesPageRenderContext.isNotesMasterRegistered(
            masterPart, in: deck.presentationPart, package: deck.package) == true)

        // 3. Default PML namespace + prefixed rel -> recognized as registered.
        let defaultNSPres = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <presentation xmlns="\(MinimalTemplate.nsP)" xmlns:r="\(MinimalTemplate.nsR)">
          <notesMasterIdLst><notesMasterId r:id="\(presRel.rId)"/></notesMasterIdLst>
          <sldIdLst><sldId id="256" r:id="\(slideRel.rId)"/></sldIdLst>
          <sldSz cx="9144000" cy="6858000"/>
          <notesSz cx="6858000" cy="9144000"/>
        </presentation>
        """
        deck.presentationPart.replaceBlob(Data(defaultNSPres.utf8))
        #expect(try NotesPageRenderContext.isNotesMasterRegistered(
            masterPart, in: deck.presentationPart, package: deck.package) == true)

        // 4. Foreign namespace lookalike -> NOT recognized as registered.
        let foreignPres = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <p:presentation xmlns:p="\(MinimalTemplate.nsP)" xmlns:r="\(MinimalTemplate.nsR)">
          <f:notesMasterIdLst xmlns:f="urn:foreign"><f:notesMasterId r:id="\(presRel.rId)"/></f:notesMasterIdLst>
          <p:sldIdLst><p:sldId id="256" r:id="\(slideRel.rId)"/></p:sldIdLst>
          <p:sldSz cx="9144000" cy="6858000"/>
          <p:notesSz cx="6858000" cy="9144000"/>
        </p:presentation>
        """
        deck.presentationPart.replaceBlob(Data(foreignPres.utf8))
        #expect(try NotesPageRenderContext.isNotesMasterRegistered(
            masterPart, in: deck.presentationPart, package: deck.package) == false)
        let foreignResult = try deck.renderNotesSVGReportingProblems(slideAt: 0)
        #expect(foreignResult.problems.fidelityIssues.contains { $0.message.contains("not registered") })

        // Restore and verify clean round-trip.
        deck.presentationPart.replaceBlob(originalPresXML)
        #expect(try NotesPageRenderContext.isNotesMasterRegistered(
            masterPart, in: deck.presentationPart, package: deck.package) == true)
    }
}
