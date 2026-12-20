import Foundation
import Testing
@testable import Rostrum

@Suite("Slides, templates, published layouts, and slide masters fidelity")
struct SlidesTemplatesAndLayoutsFidelityTests {

    // MARK: - Slides read-only DOM purity, M1.12 URI allocation & sections

    @Test func readOnlySlidesAPIsDoNotInjectSldIdLstOnZeroSlideTemplate() throws {
        let template = try Presentation()
        template.documentKind = .template
        try template.slides.remove(at: 0)
        try template.presentationPart.dom().removeChildren(named: "p:sldIdLst")
        template.presentationPart.markDirty()
        let bytes = try template.serializedData()

        let reopened = try Presentation(data: bytes)
        #expect(reopened.slides.count == 0)
        #expect(Array(reopened.slides).isEmpty)
        #expect(throws: RostrumError.self) { _ = try reopened.slides.slide(at: 0) }
        #expect(throws: RostrumError.self) { try reopened.slides.remove(at: 0) }
        #expect(throws: RostrumError.self) { try reopened.slides.move(from: 0, to: 0) }
        #expect(try reopened.presentationPart.dom().firstChild(named: "p:sldIdLst") == nil)
        #expect(!reopened.presentationPart.isDirty)
        #expect(try reopened.serializedData() == bytes)
    }

    @Test(arguments: ["alias", "default", "rebound", "duplicate", "relationship"])
    func sectionlessEditsRefuseAnUnsafeSlideList(kind: String) throws {
        let source = try Presentation()
        try source.slides.add()
        source.documentKind = .template
        let root = try source.presentationPart.dom()
        let list = try #require(root.firstChild(named: "p:sldIdLst"))
        switch kind {
        case "alias":
            root[attribute: "xmlns:pres"] = MinimalTemplate.nsP
            list.name = "pres:sldIdLst"
        case "default":
            list.name = "sldIdLst"
            list[attribute: "xmlns"] = MinimalTemplate.nsP
        case "rebound": list[attribute: "xmlns:p"] = "urn:foreign"
        case "duplicate": root.appendElement(list.deepCopy())
        default:
            list[attribute: "xmlns:r"] = "urn:foreign"
            for entry in list.childElements { entry[attribute: "xmlns:r"] = MinimalTemplate.nsR }
        }
        source.presentationPart.markDirty()
        let bytes = try source.serializedData()
        var edits: [(Presentation) throws -> Void] = [
            { _ = try $0.slides.add() },
            { _ = try $0.slides.import(from: Presentation(), at: 0) },
            { _ = try $0.slides.importAll(from: Presentation()) },
            { _ = try $0.slides.duplicate(at: 0) },
        ]
        if kind != "relationship" {
            edits.append { try $0.slides.move(from: 0, to: 1) }
            edits.append { try $0.slides.remove(at: 0) }
            #expect(throws: RostrumError.self) { _ = try Presentation.fromTemplate(data: bytes) }
        }
        for edit in edits {
            let deck = try Presentation(data: bytes)
            let dom = try deck.presentationPart.dom()
            let markup = dom.serialized()
            let relationships = deck.presentationPart.rels.items
            #expect(throws: RostrumError.self) { try edit(deck) }
            #expect(!deck.presentationPart.isDirty)
            #expect(dom.serialized() == markup)
            #expect(deck.presentationPart.rels.items == relationships)
            #expect(try deck.serializedData() == bytes)
        }
    }

    @Test func unrelatedListLookalikesDoNotBlockTheFirstSlide() throws {
        let deck = try Presentation()
        try deck.slides.remove(at: 0)
        let root = try deck.presentationPart.dom()
        root.removeChildren(named: "p:sldIdLst")
        let other = XML.Element("x:sldIdLst", attributes: [("xmlns:x", "urn:foreign")],
                                children: [.comment("keep")])
        root.appendElement(other)
        deck.presentationPart.markDirty()
        try deck.slides.add()
        let reopened = try Presentation(data: deck.serializedData())
        #expect(reopened.slides.count == 1)
        #expect(try reopened.presentationPart.dom().firstChild(named: "x:sldIdLst")?.serialized() == other.serialized())
    }

    @Test func nextSlideURIAvoidsCaseAndUntypedCollisionsAndReusesRemovedSlots() throws {
        let deck = try Presentation()
        // Plant an uppercase slide part at SLIDE2.XML.
        _ = deck.package.addPart(
            uri: PackURI("/ppt/slides/SLIDE2.XML"),
            contentType: ContentType.slide,
            blob: Data(MinimalTemplate.slideXML.utf8)
        )
        let added1 = try deck.slides.add()
        #expect(added1.part.uri == PackURI("/ppt/slides/slide3.xml"))

        // Remove slide3.xml and verify the lowest free slot (slide3.xml, not slide4.xml) is reused.
        try deck.slides.remove(at: 1)
        let added2 = try deck.slides.add()
        #expect(added2.part.uri == PackURI("/ppt/slides/slide3.xml"))

        // Inject an untyped ZIP entry at ppt/slides/slide4.xml so it collides case-insensitively.
        let rawBytes = try deck.serializedData()
        let reader = try ZipReader(data: rawBytes)
        var writer = ZipWriter()
        for name in reader.entryNames {
            try writer.addFile(name: name, data: reader.data(forEntry: name))
        }
        writer.addFile(name: "ppt/slides/slide4.xml", data: Data("<p:sld/>".utf8))
        let reopened = try Presentation(data: try writer.finalize())
        let added3 = try reopened.slides.add()
        #expect(added3.part.uri == PackURI("/ppt/slides/slide5.xml"))
    }

    @Test func slidesOperationsPreserveSectionsWhenPresentAndWorkWithoutSections() throws {
        let plain = try Presentation()
        _ = try plain.slides.add()
        _ = try plain.slides.add()
        let dup = try plain.slides.duplicate(at: 1)
        #expect(plain.slides.count == 4)
        #expect(dup.part.uri == PackURI("/ppt/slides/slide4.xml"))
        try plain.slides.move(from: 3, to: 0)
        try plain.slides.remove(at: 2)
        #expect(plain.slides.count == 3)
        #expect(try plain.validate().isEmpty)

        let sectioned = try Presentation()
        _ = try sectioned.slides.add()
        _ = try sectioned.slides.add()
        _ = try sectioned.sections.add("Intro", startingAtSlide: 0)
        _ = try sectioned.sections.add("Body", startingAtSlide: 1)
        _ = try sectioned.slides.add()
        _ = try sectioned.slides.duplicate(at: 1)
        try sectioned.slides.move(from: 3, to: 1)
        try sectioned.slides.remove(at: 0)
        #expect(sectioned.slides.count == 4)
        #expect(try sectioned.sections.map(\.slideCount).reduce(0, +) == 4)
        #expect(try sectioned.validate().isEmpty)
    }

    // MARK: - Slide.nextShapeID & Presentation.repairDirtyEmptyTextBodies

    @Test func nextShapeIDAndEmptyTextBodyRepairHandleNestedGroupsOLEAndTables() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        let group = try slide.shapes.addGroup(Rect(x: .inches(1), y: .inches(1), width: .inches(4), height: .inches(3)))
        let inner = try slide.shapes.addTextBox(Rect(x: .inches(0), y: .inches(0), width: .inches(2), height: .inches(1)))
        inner.textFrame?.clear()
        try slide.spTree().removeChild(inner.element)
        group.element.appendElement(inner.element)

        // Plant a high shape ID inside an OLE fallback picture under a:graphicData.
        let oleFrame = try XML.parse(Data("""
            <p:graphicFrame xmlns:p="\(MinimalTemplate.nsP)" xmlns:a="\(MinimalTemplate.nsA)" xmlns:r="\(MinimalTemplate.nsR)">
              <p:nvGraphicFramePr><p:cNvPr id="50" name="OLE"/><p:cNvGraphicFramePr/><p:nvPr/></p:nvGraphicFramePr>
              <p:xfrm><a:off x="0" y="0"/><a:ext cx="1000000" cy="1000000"/></p:xfrm>
              <a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/presentationml/2006/ole">
                <p:oleObj><p:pic><p:nvPicPr><p:cNvPr id="500" name="Embedded Pic"/><p:cNvPicPr/><p:nvPr/></p:nvPicPr></p:pic></p:oleObj>
              </a:graphicData></a:graphic>
            </p:graphicFrame>
            """.utf8))
        try slide.spTree().appendElement(oleFrame)

        let table = try slide.shapes.addTable(rows: 2, columns: 2, frame: Rect(x: .inches(1), y: .inches(4), width: .inches(4), height: .inches(2)))
        try table.cell(0, 0).textFrame.clear()

        // Table shape must have received id 501 (not colliding with OLE nested id 500).
        #expect(try Slide.nextShapeID(of: slide.part) == 502)

        let saved = try deck.serializedData()
        let reopened = try Presentation(data: saved)
        let reopenedSlide = try reopened.slides[0]
        let reopenedTable = try #require((reopenedSlide.shapes.all.first { $0.kind == .table } as? TableFrame)?.table)
        let cellTxBody = try #require(reopenedTable.cell(0, 0).tc.firstChild(named: "a:txBody"))
        #expect(cellTxBody.firstChild(named: "a:bodyPr") != nil)
        #expect(!cellTxBody.children(named: "a:p").isEmpty)
        let reopenedGroup = try #require(reopenedSlide.shapes.all.first { $0.kind == .group } as? GroupShape)
        let innerTxBody = try #require(reopenedGroup.shapes.first?.element.firstChild(named: "p:txBody"))
        #expect(innerTxBody.firstChild(named: "a:bodyPr") != nil)
        #expect(!innerTxBody.children(named: "a:p").isEmpty)
    }

    // MARK: - PublishedLayouts XSD ordering, URI M1.12, p:bg rels, idx uniqueness, frames, locks & autofit

    @Test func compileThemeMasterOrdersTxStylesBeforeExtLst() throws {
        let deck = try Presentation()
        let master = try #require(deck.slideMasters.first)
        let dom = try master.part.dom()
        dom.removeChildren(named: "p:txStyles")
        let styles = XML.Element("p:txStyles")
        styles.appendElement(XML.Element("p:otherStyle"))
        let extLst = XML.Element("p:extLst")
        extLst.appendElement(XML.Element("p:ext", attributes: [("uri", "{11111111-1111-1111-1111-111111111111}")]))
        styles.appendElement(extLst)
        dom.insertChild(styles, beforeAnyOf: ["p:extLst"])
        master.part.markDirty()

        try deck.compileThemeMaster()
        let names = try #require(master.part.dom().firstChild(named: "p:txStyles")).childElements.map(\.name)
        #expect(names == ["p:titleStyle", "p:bodyStyle", "p:otherStyle", "p:extLst"])
    }

    @Test func publishLayoutAvoidsM112LayoutURICollision() throws {
        let deck = try Presentation()
        var nextNum = 1
        while deck.package.parts[PackURI("/ppt/slideLayouts/slideLayout\(nextNum).xml")] != nil { nextNum += 1 }
        _ = deck.package.addPart(
            uri: PackURI("/ppt/slideLayouts/SLIDELAYOUT\(nextNum).XML"),
            contentType: ContentType.slideLayout,
            blob: Data(MinimalTemplate.slideLayoutXML.utf8)
        )
        let slide = try deck.slides[0]
        try slide.shapes.addTextBox(Rect(x: .inches(1), y: .inches(1), width: .inches(5), height: .inches(1))).textFrame?.text = "Hello"
        let layout = try deck.publishLayout(of: slide, named: "CaseSafe")
        #expect(layout.part.uri == PackURI("/ppt/slideLayouts/slideLayout\(nextNum + 1).xml"))
    }

    @Test func publishLayoutKeepsRelationshipBearingBackgroundOnSlide() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]
        try slide.shapes.addTextBox(Rect(x: .inches(1), y: .inches(1), width: .inches(5), height: .inches(1))).textFrame?.text = "Slide"
        let relBg = try XML.parse(Data("""
            <p:bg xmlns:p="\(MinimalTemplate.nsP)" xmlns:a="\(MinimalTemplate.nsA)" xmlns:r="\(MinimalTemplate.nsR)">
              <p:bgPr>
                <a:solidFill><a:srgbClr val="FFFFFF"/></a:solidFill>
                <a:extLst><a:ext uri="{99999999-9999-9999-9999-999999999999}"><x:ref xmlns:x="urn:x" r:id="rId99"/></a:ext></a:extLst>
              </p:bgPr>
            </p:bg>
            """.utf8))
        let cSld = try slide.cSld()
        cSld.removeChildren(named: "p:bg")
        cSld.children.insert(.element(relBg), at: 0)
        slide.part.markDirty()

        let layout = try deck.publishLayout(of: slide, named: "RelBg")
        #expect(try Slide.cSld(of: layout.part).firstChild(named: "p:bg") == nil)
        #expect(try slide.cSld().firstChild(named: "p:bg") != nil)
    }

    @Test func publishLayoutPreventsDuplicateTitleIdxNormalizesLocksAutofitAndLstStyleOrder() throws {
        let deck = try Presentation()
        let slide = try deck.slides[0]

        let title1 = try slide.shapes.addTextBox(Rect(x: .inches(1), y: .inches(0.5), width: .inches(8), height: .inches(1)))
        title1.markAsPlaceholder(type: "title", idx: 0)
        title1.textFrame?.text = "First Title"
        // Add shrunk normAutofit and a:lstStyle with a:extLst to verify cleanup & XSD order.
        let bodyPr1 = try #require(title1.element.firstChild(named: "p:txBody")?.firstChild(named: "a:bodyPr"))
        bodyPr1.removeChildren(named: "a:normAutofit")
        bodyPr1.removeChildren(named: "a:noAutofit")
        bodyPr1.removeChildren(named: "a:spAutoFit")
        bodyPr1.appendElement(XML.Element("a:normAutofit", attributes: [("fontScale", "72500"), ("lnSpcReduction", "20000")]))
        let lstStyle1 = try #require(title1.element.firstChild(named: "p:txBody")?.firstChild(named: "a:lstStyle"))
        let lstExt = XML.Element("a:extLst")
        lstExt.appendElement(XML.Element("a:ext", attributes: [("uri", "{22222222-2222-2222-2222-222222222222}")]))
        lstStyle1.appendElement(lstExt)

        let title2 = try slide.shapes.addTextBox(Rect(x: .inches(1), y: .inches(2), width: .inches(8), height: .inches(1)))
        title2.markAsPlaceholder(type: "ctrTitle", idx: 0)
        title2.textFrame?.text = "Second Title"

        _ = try slide.shapes.addTable(rows: 2, columns: 2, frame: Rect(x: .inches(1), y: .inches(3.5), width: .inches(6), height: .inches(2)))

        let layout = try deck.publishLayout(of: slide, named: "MultiTitleAndTable")
        let layoutTree = try Slide.spTree(of: layout.part)
        let layoutShapes = layoutTree.children(named: "p:sp")
        #expect(layoutShapes.count == 3)

        var seenIndices: Set<Int> = []
        for sp in layoutShapes {
            let ph = try #require(sp.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:nvPr")?.firstChild(named: "p:ph"))
            let idx = ph[attribute: "idx"].flatMap(Int.init) ?? 0
            #expect(seenIndices.insert(idx).inserted, "Duplicate placeholder idx \(idx)")

            let cNvSpPr = try #require(sp.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:cNvSpPr"))
            #expect(cNvSpPr[attribute: "txBox"] == nil, "Layout placeholder must not keep txBox=1")
            #expect(cNvSpPr.firstChild(named: "a:spLocks")?[attribute: "noGrp"] == "1")
        }

        let firstProto = layoutShapes[0]
        let protoAutofit = try #require(firstProto.firstChild(named: "p:txBody")?.firstChild(named: "a:bodyPr")?.firstChild(named: "a:normAutofit"))
        #expect(protoAutofit[attribute: "fontScale"] == nil)
        #expect(protoAutofit[attribute: "lnSpcReduction"] == nil)

        let protoLstNames = try #require(firstProto.firstChild(named: "p:txBody")?.firstChild(named: "a:lstStyle")).childElements.map(\.name)
        let extIndex = try #require(protoLstNames.firstIndex(of: "a:extLst"))
        for lvl in 1...9 {
            let lvlIndex = try #require(protoLstNames.firstIndex(of: "a:lvl\(lvl)pPr"))
            #expect(lvlIndex < extIndex, "Expected a:lvl\(lvl)pPr before a:extLst, got \(protoLstNames)")
        }
        #expect(try deck.validate().isEmpty)
    }

    @Test func publishLayoutMaterializesInheritedEffectiveFrameOntoPrototype() throws {
        let deck = try Presentation()
        let titleLayout = try #require(deck.layout(type: "title"))
        let slide = try deck.slides.add(clonedFrom: titleLayout)
        try slide.fillPlaceholder(index: 0, paragraphs: [("Inherited Position Title", 0)])
        let titleShape = try #require(slide.title)
        #expect(titleShape.explicitFrame == nil)
        let expectedFrame = try #require(slide.effectiveFrame(of: titleShape))

        let published = try deck.publishLayout(of: slide, named: "MaterializedFrame")
        let reopenedTitle = try #require(slide.title)
        #expect(reopenedTitle.explicitFrame == nil)
        #expect(slide.effectiveFrame(of: reopenedTitle) == expectedFrame)

        let protoSp = try #require(try Slide.spTree(of: published.part).children(named: "p:sp").first)
        let protoSpPr = try #require(protoSp.firstChild(named: "p:spPr"))
        #expect(protoSpPr.childElements.first?.name == "a:xfrm")
        #expect(try deck.validate().isEmpty)
    }

    // MARK: - TemplateAuthoring & SlideMasters

    @Test func fromTemplateResolvesMixedCaseTargetsAndDropsEmptyAliasedSectionExtLst() throws {
        let template = try Presentation()
        template.documentKind = .template
        // Add an aliased section extension with no other extensions.
        let presDOM = try template.presentationPart.dom()
        let aliasedExtLst = try XML.parse(Data("""
            <ns0:extLst xmlns:ns0="\(MinimalTemplate.nsP)">
              <ns0:ext uri="\(SectionExt.uri)"><p14:sectionLst xmlns:p14="http://schemas.microsoft.com/office/powerpoint/2010/main"/></ns0:ext>
            </ns0:extLst>
            """.utf8))
        presDOM.appendElement(aliasedExtLst)
        template.presentationPart.markDirty()

        // Rename slideLayout1.xml in the ZIP to mixed case SlideLayout1.XML while keeping master rel lowercase.
        let bytes = try template.serializedData()
        let reader = try ZipReader(data: bytes)
        var writer = ZipWriter()
        for name in reader.entryNames {
            if name == "ppt/slideLayouts/slideLayout1.xml" {
                try writer.addFile(name: "ppt/slideLayouts/SlideLayout1.XML", data: reader.data(forEntry: name))
            } else if name == "[Content_Types].xml" {
                let ct = String(decoding: try reader.data(forEntry: name), as: UTF8.self)
                    .replacingOccurrences(of: "/ppt/slideLayouts/slideLayout1.xml", with: "/ppt/slideLayouts/SlideLayout1.XML")
                writer.addFile(name: name, data: Data(ct.utf8))
            } else {
                try writer.addFile(name: name, data: reader.data(forEntry: name))
            }
        }
        let mixedCaseTemplateBytes = try writer.finalize()

        let deck = try Presentation.fromTemplate(data: mixedCaseTemplateBytes)
        #expect(deck.slides.count == 0)
        #expect(deck.documentKind == .presentation)
        #expect(deck.allLayouts.count >= 4)
        let extLists = try deck.presentationPart.dom().childElements.filter {
            $0.name == "extLst" || $0.name.hasSuffix(":extLst")
        }
        #expect(extLists.isEmpty, "Empty aliased extLst should be dropped after stripping sections")
    }

    @Test func replaceVisualContentsMergesDestCommentsAndSourceNonCommentExtensions() throws {
        let deck = try Presentation()
        let dest = try deck.slides[0]
        let source = try deck.slides.add()

        try dest.setNotes("Dest notes")
        try dest.addComment("Dest modern comment", author: "Alice")
        let destCommentRel = try #require(dest.part.rels.first(ofType: ModernComments.commentsRelType))

        let customRelType = "http://example.com/relationships/customMergedExt"
        let customTarget = "https://example.com/merged-ext"
        source.part.rels.add(rId: destCommentRel.rId, type: customRelType, target: customTarget, isExternal: true)
        try source.addComment("Source transient comment", author: "Bob")
        let sourceExtLst = try #require(source.part.dom().firstChild(named: "p:extLst"))
        let customExt = XML.Element("p:ext", attributes: [("uri", "{AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE}")])
        customExt.appendElement(XML.Element("x:visualExt", attributes: [("xmlns:x", "http://example.com/x"), ("r:id", destCommentRel.rId)]))
        sourceExtLst.appendElement(customExt)
        source.part.markDirty()

        try dest.replaceVisualContents(with: source)

        #expect(dest.notesText == "Dest notes")
        #expect(dest.comments.map(\.text) == ["Dest modern comment"])
        let destExtLst = try #require(dest.part.dom().firstChild(named: "p:extLst"))
        let exts = destExtLst.children(named: "p:ext")
        #expect(exts.count == 2)
        let preservedCustom = try #require(exts.first { $0[attribute: "uri"] == "{AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE}" })
        let customRef = try #require(preservedCustom.firstChild(named: "x:visualExt")?[attribute: "r:id"])
        let resolvedCustom = try #require(dest.part.rels.relationship(withId: customRef))
        #expect(resolvedCustom.type == customRelType)
        #expect(resolvedCustom.target == customTarget)
    }

    @Test func slideMastersAndLayoutsValidateElementNameRelTypeAndInternalTarget() throws {
        let deck = try Presentation()
        let master = try #require(deck.slideMasters.first)
        let originalLayoutCount = master.layouts.count
        let originalMasterCount = deck.slideMasters.count

        // Inject invalid entries into master's p:sldLayoutIdLst.
        let layoutList = try #require(master.part.dom().firstChild(named: "p:sldLayoutIdLst"))
        let themeRel = try #require(master.part.rels.first(ofType: RelType.theme))
        let extLayoutRId = master.part.rels.add(type: RelType.slideLayout, target: "https://example.com/layout.xml", isExternal: true)
        let firstLayoutRId = try #require(master.part.rels.first(ofType: RelType.slideLayout)?.rId)
        layoutList.appendElement(XML.Element("p:extLst", attributes: [("r:id", firstLayoutRId)]))
        layoutList.appendElement(XML.Element("p:sldLayoutId", attributes: [("id", "2147483700"), ("r:id", themeRel.rId)]))
        layoutList.appendElement(XML.Element("p:sldLayoutId", attributes: [("id", "2147483701"), ("r:id", extLayoutRId)]))
        master.part.markDirty()

        // Inject invalid entries into presentation's p:sldMasterIdLst.
        let masterList = try #require(deck.presentationPart.dom().firstChild(named: "p:sldMasterIdLst"))
        let slideRel = try #require(deck.presentationPart.rels.first(ofType: RelType.slide))
        let extMasterRId = deck.presentationPart.rels.add(type: RelType.slideMaster, target: "https://example.com/master.xml", isExternal: true)
        let firstMasterRId = try #require(deck.presentationPart.rels.first(ofType: RelType.slideMaster)?.rId)
        masterList.appendElement(XML.Element("p:extLst", attributes: [("r:id", firstMasterRId)]))
        masterList.appendElement(XML.Element("p:sldMasterId", attributes: [("id", "2147483702"), ("r:id", slideRel.rId)]))
        masterList.appendElement(XML.Element("p:sldMasterId", attributes: [("id", "2147483703"), ("r:id", extMasterRId)]))
        deck.presentationPart.markDirty()

        #expect(master.layouts.count == originalLayoutCount)
        #expect(deck.slideMasters.count == originalMasterCount)
    }

    @Test func layoutPlaceholdersStopAtFirstMatchingMasterPlaceholderEvenWhenFrameless() throws {
        let deck = try Presentation()
        let layout = try #require(deck.layout(type: "obj"))
        let master = try #require(layout.master)
        let masterTree = try Slide.spTree(of: master.part)
        // Prepend a frameless body placeholder ahead of the existing framed body placeholder.
        let framelessBody = try XML.parse(Data("""
            <p:sp xmlns:p="\(MinimalTemplate.nsP)" xmlns:a="\(MinimalTemplate.nsA)">
              <p:nvSpPr><p:cNvPr id="900" name="Frameless Body"/><p:cNvSpPr><a:spLocks noGrp="1"/></p:cNvSpPr><p:nvPr><p:ph type="body" idx="99"/></p:nvPr></p:nvSpPr>
              <p:spPr/>
              <p:txBody><a:bodyPr/><a:lstStyle/><a:p/></p:txBody>
            </p:sp>
            """.utf8))
        masterTree.children.insert(.element(framelessBody), at: 2)
        master.part.markDirty()

        let bodySlot = try #require(layout.placeholders.first { $0.index == 1 })
        #expect(bodySlot.frame == nil, "Must stop at first matching master placeholder rather than falling through to a later framed one")
    }

    @Test func replaceVisualContentsPreservesConflictingAndDefaultNamespacesOnMergedExtensions() throws {
        let deck = try Presentation()
        let dest = try deck.slides[0]
        let source = try deck.slides.add()

        let destRoot = try dest.part.dom()
        destRoot[attribute: "xmlns:ns1"] = "urn:dest-root-ns1"
        let destExtLst = XML.Element("p:extLst", attributes: [("xmlns:x", "urn:dest-ext-x"), ("xmlns", "urn:dest-default")])
        let destExt = XML.Element("p:ext", attributes: [("uri", "{11111111-1111-1111-1111-111111111111}")])
        destExt.appendElement(XML.Element("x:destNode"))
        destExtLst.appendElement(destExt)
        destRoot.appendElement(destExtLst)
        dest.part.markDirty()

        let sourceRoot = try source.part.dom()
        sourceRoot[attribute: "xmlns:x"] = "urn:source-root-x"
        let sourceExtLst = XML.Element("p:extLst", attributes: [("xmlns:ns1", "urn:source-ext-ns1")])
        let sourceExt = XML.Element("p:ext", attributes: [("uri", "{22222222-2222-2222-2222-222222222222}")])
        sourceExt.appendElement(XML.Element("x:srcNode"))
        sourceExt.appendElement(XML.Element("ns1:reboundNode"))
        sourceExtLst.appendElement(sourceExt)
        sourceRoot.appendElement(sourceExtLst)
        source.part.markDirty()

        try dest.replaceVisualContents(with: source)

        let mergedExtLst = try #require(try dest.part.dom().firstChild(named: "p:extLst"))
        #expect(mergedExtLst[attribute: "xmlns:x"] == "urn:dest-ext-x")
        #expect(mergedExtLst[attribute: "xmlns"] == "urn:dest-default")
        let mergedSourceExt = try #require(mergedExtLst.children(named: "p:ext").first {
            $0[attribute: "uri"] == "{22222222-2222-2222-2222-222222222222}"
        })
        #expect(mergedSourceExt[attribute: "xmlns:x"] == "urn:source-root-x")
        #expect(mergedSourceExt[attribute: "xmlns:ns1"] == "urn:source-ext-ns1")
        #expect(mergedSourceExt[attribute: "xmlns"] == "")
    }

    @Test func slidesNegativeIndicesThrowCleanlyWithoutMutatingDOM() throws {
        let deck = try Presentation()
        #expect(throws: RostrumError.self) { _ = try deck.slides.slide(at: -1) }
        #expect(throws: RostrumError.self) { try deck.slides.remove(at: -1) }
        #expect(throws: RostrumError.self) { try deck.slides.move(from: -1, to: 0) }
        #expect(throws: RostrumError.self) { try deck.slides.move(from: 0, to: -1) }
        #expect(deck.slides.count == 1)
    }
}
