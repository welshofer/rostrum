import Foundation
import Testing
@testable import Rostrum

@Suite struct TableStyleImportTests {
    func table(_ deck: Presentation) throws -> Table {
        try deck.slides[0].shapes.addTable(rows: 2, columns: 2, frame: Rect(x: .zero, y: .zero, width: .inches(2), height: .inches(2)))
    }
    func style(_ id: String, _ hex: String) throws -> XML.Element {
        try XML.parse(Data("<a:tblStyle xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" styleId=\"\(id)\" styleName=\"Review\"><a:wholeTbl><a:tcStyle><a:fill><a:solidFill><a:srgbClr val=\"\(hex)\"/></a:solidFill></a:fill></a:tcStyle></a:wholeTbl></a:tblStyle>".utf8))
    }
    @Test func importedSlideRetainsEmbeddedCustomStyle() throws {
        let source = try Presentation()
        let sourceTable = try table(source)
        try sourceTable.setStyleDefinition(style("{AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE}", "FF0000"))
        let destination = try Presentation()
        let slide = try destination.slides.import(from: source, at: 0)
        let importedTable = try #require((slide.shapes.all.first as? TableFrame)?.table)
        #expect(TableStyleResolver(table: importedTable, theme: destination.theme).hasStyleDefinition)
    }
    @Test func sameGuidCaseReplacesDefinition() throws {
        let deck = try Presentation()
        let value = try table(deck)
        try value.setStyleDefinition(style("{AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE}", "FF0000"))
        try value.setStyleDefinition(style("{aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee}", "00FF00"))
        #expect(try TableStyleResolver(table: value, theme: deck.theme).fill(row: 0, column: 0) == .solid(Color("00FF00"), alpha: 1))
    }
    @Test func aliasedRelationshipStyleRefusesAtomically() throws {
        let deck = try Presentation()
        let value = try table(deck)
        let definition = try style("{AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE}", "FF0000")
        definition[attribute: "xmlns:rel"] = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        let cellStyle = try #require(definition.firstChild(named: "a:wholeTbl")?.firstChild(named: "a:tcStyle"))
        cellStyle.removeChildren(named: "a:fill")
        cellStyle.appendElement(XML.Element("a:fill", children: [.element(XML.Element("a:blipFill", children: [.element(XML.Element("a:blip", attributes: [("rel:embed", "rIdForeign")]))]))]))
        let before = try deck.serializedData()
        #expect(throws: RostrumError.self) { try value.setStyleDefinition(definition) }
        #expect(try deck.serializedData() == before)
    }

}

extension TableStyleImportTests {
    private static let guid = "{AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE}"
    private var png: Data { Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScLbtAAAAABJRU5ErkJggg==")! }
    private func styles(_ deck: Presentation) throws -> Part {
        try deck.presentationPart.related(by: RelType.tableStyles, in: deck.package)
    }
    private func importedTable(_ slide: Slide) throws -> Table {
        try #require((slide.shapes.all.first as? TableFrame)?.table)
    }

    @Test func conflictingGuidsRemapAndRepeatedImportsReuseEquivalentDefinition() throws {
        let source = try Presentation(), destination = try Presentation()
        let original = try table(destination), incoming = try table(source)
        try original.setStyleDefinition(style(Self.guid, "00FF00"))
        try incoming.setStyleDefinition(style(Self.guid, "FF0000"))
        let sourceBytes = try source.serializedData()
        let a = try importedTable(destination.slides.import(from: source, at: 0))
        let b = try importedTable(destination.slides.import(from: source, at: 0))
        #expect(a.styleID != original.styleID)
        #expect(a.styleID == b.styleID)
        #expect(try TableStyleResolver(table: original, theme: destination.theme).fill(row: 0, column: 0) == .solid(Color("00FF00"), alpha: 1))
        #expect(try TableStyleResolver(table: a, theme: destination.theme).fill(row: 0, column: 0) == .solid(Color("FF0000"), alpha: 1))
        #expect(try TableStyleXML.definitions(in: styles(destination).dom()).count == 2)
        #expect(try source.serializedData() == sourceBytes)
        let bytes = try destination.serializedData()
        #expect(try destination.serializedData() == bytes)
        let reopened = try Presentation(data: bytes)
        #expect(try importedTable(reopened.slides[1]).styleID == a.styleID)
        let another = try Presentation()
        try table(another).setStyleDefinition(style(Self.guid, "00FF00"))
        #expect(try importedTable(another.slides.import(from: source, at: 0)).styleID == a.styleID)
    }

    /// A foreign style list uses aliases on its root and owns a real image plus
    /// an unknown extension graph. Its dependency graph includes an external
    /// hyperlink and a cycle; neither can be dropped while remapping IDs.
    private func relationshipSource(missing: Bool = false) throws -> (Presentation, Part, XML.Element) {
        let source = try Presentation()
        let table = try table(source)
        try table.setStyleDefinition(style(Self.guid, "FF0000"))
        let owner = try styles(source)
        let root = try owner.dom()
        root[attribute: "xmlns:s"] = TableStyleXML.drawing
        root[attribute: "xmlns:rel"] = TableStyleXML.relationships
        root[attribute: "xmlns:custom"] = "urn:review:style"
        root[attribute: "xmlns:mc"] = "http://schemas.openxmlformats.org/markup-compatibility/2006"
        root[attribute: "mc:Ignorable"] = "custom"
        let definition = try #require(TableStyleXML.definitions(in: root).first)
        let image = source.package.addPart(uri: PackURI("/ppt/media/style.png"), contentType: ContentType.png, blob: png)
        let imageID = owner.rels.add(type: RelType.image, target: missing ? "media/missing.png" : owner.uri.relativeReference(to: image.uri))
        let fill = try #require(definition.firstChild(named: "a:wholeTbl")?.firstChild(named: "a:tcStyle")?.firstChild(named: "a:fill"))
        fill.children = [.element(XML.Element("a:blipFill", children: [
            .element(XML.Element("a:blip", attributes: [("rel:embed", imageID)])),
            .element(XML.Element("a:stretch", children: [.element(XML.Element("a:fillRect"))]))]))]
        let extra = source.package.addPart(uri: PackURI("/ppt/custom/style-extra.xml"), contentType: "application/xml", blob: Data("<extra>opaque</extra>".utf8))
        extra.rels.add(rId: "cycle", type: "urn:cycle", target: "style-extra.xml")
        extra.rels.add(rId: "external", type: "urn:external", target: "https://example.com/style", isExternal: true)
        let extraID = owner.rels.add(type: "urn:extension", target: owner.uri.relativeReference(to: extra.uri))
        definition.appendElement(XML.Element("a:extLst", children: [.element(XML.Element("custom:data", attributes: [("rel:id", extraID), ("custom:value", "preserve")]))]))
        TableStyleXML.walk(root) { node, _ in if node.name.hasPrefix("a:") { node.name = "s:" + node.name.dropFirst(2) } }
        owner.markDirty()
        return (source, owner, definition)
    }

    @Test func relationshipBackedAliasStylesTransferThroughSlidesAndStandaloneAPI() throws {
        let (source, owner, definition) = try relationshipSource()
        let sourceBytes = try source.serializedData()
        for standalone in [false, true] {
            let destination = try Presentation()
            let imported: Table
            if standalone {
                imported = try table(destination)
                try imported.setStyleDefinition(definition, from: owner, in: source.package)
            } else { imported = try importedTable(destination.slides.import(from: source, at: 0)) }
            let target = try styles(destination)
            let root = try target.dom()
            let copied = try #require(TableStyleXML.definitions(in: root).first)
            let view = TableStyleXML.drawingView(copied, root: root)
            let imageID = try #require(view.firstChild(named: "a:wholeTbl")?.firstChild(named: "a:tcStyle")?.firstChild(named: "a:fill")?.firstChild(named: "a:blipFill")?.firstChild(named: "a:blip")?[attribute: "r:embed"])
            let imageRel = try #require(target.rels.relationship(withId: imageID))
            let media = try destination.package.part(at: PackURI.resolve(target: imageRel.target, relativeTo: target.uri.baseURI))
            #expect(media.blob == png)
            let extraRel = try #require(target.rels.items.first { $0.type == "urn:extension" })
            let extra = try destination.package.part(at: PackURI.resolve(target: extraRel.target, relativeTo: target.uri.baseURI))
            #expect(extra.blob == Data("<extra>opaque</extra>".utf8))
            #expect(extra.rels.relationship(withId: "external")?.target == "https://example.com/style")
            #expect(PackURI.resolve(target: try #require(extra.rels.relationship(withId: "cycle")?.target), relativeTo: extra.uri.baseURI) == extra.uri)
            #expect(copied[attribute: "mc:Ignorable"] == "custom")
            #expect(copied.serialized().contains("custom:value=\"preserve\""))
            #expect(copied.serialized().contains("xmlns:custom=\"urn:review:style\""))
            #expect(TableStyleResolver(table: imported, theme: destination.theme).hasStyleDefinition)
            #expect(try destination.renderSVG(slideAt: standalone ? 0 : 1).contains("data:image/png;base64,"))
            let reopened = try Presentation(data: destination.serializedData())
            #expect(try reopened.renderSVG(slideAt: standalone ? 0 : 1).contains("data:image/png;base64,"))
            // Existing relationship IDs are respected on a second import and
            // graph equivalence avoids adding another style/media dependency.
            let count = destination.package.parts.count
            if standalone { try imported.setStyleDefinition(definition, from: owner, in: source.package) }
            #expect(destination.package.parts.count == count)
            #expect(try TableStyleXML.definitions(in: styles(destination).dom()).count == 1)
        }
        #expect(try source.serializedData() == sourceBytes)
    }

    @Test func missingStyleDependencyRefusesSlideAndStandaloneTransfersAtomically() throws {
        let (source, owner, definition) = try relationshipSource(missing: true)
        let destination = try Presentation(), target = try table(destination)
        try target.setStyleDefinition(style(Self.guid, "00FF00"))
        let before = try destination.serializedData()
        #expect(throws: RostrumError.self) { try destination.slides.import(from: source, at: 0) }
        #expect(try destination.serializedData() == before)
        #expect(throws: RostrumError.self) { try target.setStyleDefinition(definition, from: owner, in: source.package) }
        #expect(try destination.serializedData() == before)
        #expect(throws: RostrumError.self) { try target.setStyleDefinition(definition, from: owner, in: destination.package) }
        #expect(try destination.serializedData() == before)
    }

    // NativeTableDefault proves that def is an insertion preference, not a
    // style applied to omitted IDs. Preserve omission as well as appearance.
    @Test func absentAppliedStyleRemainsAbsentAcrossImport() throws {
        let source = try Presentation(), destination = try Presentation()
        let incoming = try table(source)
        try incoming.setStyleDefinition(style(Self.guid, "FF0000"))
        incoming.styleID = nil
        let result = try importedTable(destination.slides.import(from: source, at: 0))
        #expect(result.styleID == nil)
        #expect(try TableStyleResolver(table: result, theme: destination.theme).fill(row: 0, column: 0) == .noFill)
    }
    @Test func identicalStyleXmlWithDifferentDependencyBytesDoesNotReuseWrongImage() throws {
        let (source, sourceOwner, sourceDefinition) = try relationshipSource()
        let (destination, _, _) = try relationshipSource()
        let differentPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAYAAACp8Z5+AAAAG0lEQVR4nGP4z8DwH4SRIJoAlA8EDA0gjCEAAE9EIeGwsrFwAAAAAElFTkSuQmCC")!
        try source.package.part(at: PackURI("/ppt/media/style.png")).replaceBlob(differentPNG)
        let target = try importedTable(destination.slides[0])
        try target.setStyleDefinition(sourceDefinition, from: sourceOwner, in: source.package)
        #expect(target.styleID != Self.guid)
        #expect(try TableStyleXML.definitions(in: styles(destination).dom()).count == 2)
        let chosen = try #require(TableStyleResolver.definition(for: target.tbl, package: destination.package).0)
        let owner = try styles(destination)
        let view = TableStyleXML.drawingView(chosen, root: try owner.dom())
        let id = try #require(view.firstChild(named: "a:wholeTbl")?.firstChild(named: "a:tcStyle")?.firstChild(named: "a:fill")?.firstChild(named: "a:blipFill")?.firstChild(named: "a:blip")?[attribute: "r:embed"])
        let rel = try #require(owner.rels.relationship(withId: id))
        #expect(try destination.package.part(at: PackURI.resolve(target: rel.target, relativeTo: owner.uri.baseURI)).blob == differentPNG)
        let idBefore = target.styleID
        try target.setStyleDefinition(sourceDefinition, from: sourceOwner, in: source.package)
        #expect(target.styleID == idBefore)
        #expect(try TableStyleXML.definitions(in: styles(destination).dom()).count == 2)
    }

    @Test func omittedTablePropertiesRemainOmittedAgainstDestinationDefault() throws {
        let source = try Presentation(), destination = try Presentation()
        let incoming = try table(source), existing = try table(destination)
        try incoming.setStyleDefinition(style(Self.guid, "FF0000"))
        try existing.setStyleDefinition(style(Self.guid, "00FF00"))
        incoming.tbl.removeChildren(named: "a:tblPr")
        incoming.part.markDirty()
        let result = try importedTable(destination.slides.import(from: source, at: 0))
        #expect(result.styleID == nil)
        #expect(result.tbl.firstChild(named: "a:tblPr") == nil)
        #expect(try TableStyleResolver(table: result, theme: destination.theme).fill(row: 0, column: 0) == .noFill)
        let reopened = try Presentation(data: destination.serializedData())
        #expect(try importedTable(reopened.slides[1]).styleID == result.styleID)
        #expect(incoming.tbl.firstChild(named: "a:tblPr") == nil)
    }

    @Test func omittedStyleDoesNotAcquireNativeInsertionDefault() throws {
        let source = try Presentation(), destination = try Presentation()
        let incoming = try table(source)
        try incoming.setStyleDefinition(style(Self.guid, "FF0000"))
        let native = "{5940675A-B579-460E-94D1-54222C63F5DA}"
        let owner = try styles(source)
        try owner.dom()[attribute: "def"] = native
        owner.markDirty()
        incoming.tbl.removeChildren(named: "a:tblPr")
        incoming.part.markDirty()
        let result = try importedTable(destination.slides.import(from: source, at: 0))
        #expect(result.styleID == nil)
        #expect(result.tbl.firstChild(named: "a:tblPr") == nil)
        #expect(try TableStyleResolver(table: result, theme: destination.theme).fill(row: 0, column: 0) == .noFill)
    }

    @Test func remappedStyleIdRetainsCommentsAndProcessingInstructions() throws {
        let source = try Presentation(), destination = try Presentation()
        let incoming = try table(source), existing = try table(destination)
        try incoming.setStyleDefinition(style(Self.guid, "FF0000"))
        try existing.setStyleDefinition(style(Self.guid, "00FF00"))
        let id = try #require(incoming.tbl.firstChild(named: "a:tblPr")?.firstChild(named: "a:tableStyleId"))
        id.children = [.comment("before"), .text(String(Self.guid.prefix(10))), .processingInstruction(target: "keep", data: "data"), .text(String(Self.guid.dropFirst(10))), .comment("after")]
        incoming.part.markDirty()
        let result = try importedTable(destination.slides.import(from: source, at: 0))
        #expect(result.styleID != Self.guid)
        let copied = try #require(result.tbl.firstChild(named: "a:tblPr")?.firstChild(named: "a:tableStyleId"))
        #expect(copied.serialized().contains("<!--before-->"))
        #expect(copied.serialized().contains("<?keep data?>"))
        #expect(copied.serialized().contains("<!--after-->"))
        #expect(copied.textContent == result.styleID)
        let reopened = try Presentation(data: destination.serializedData())
        #expect(try importedTable(reopened.slides[1]).tbl.serialized().contains("<?keep data?>"))
    }

    @Test func omittedPropertiesDoNotImportUnusedDefaultDependencies() throws {
        let (source, _, _) = try relationshipSource(missing: true)
        let incoming = try importedTable(source.slides[0])
        incoming.tbl.removeChildren(named: "a:tblPr")
        incoming.part.markDirty()
        let destination = try Presentation()
        let count = destination.slides.count
        let result = try importedTable(destination.slides.import(from: source, at: 0))
        #expect(destination.slides.count == count + 1)
        #expect(result.styleID == nil && result.tbl.firstChild(named: "a:tblPr") == nil)
        #expect(try TableStyleResolver(table: result, theme: destination.theme).fill(row: 0, column: 0) == .noFill)
        #expect(incoming.tbl.firstChild(named: "a:tblPr") == nil)
    }

    @Test func copyPreservesIntermediateAncestorNamespacesAndExpandedNeverTraps() throws {
        // 1. Intermediate wrapper between root and tblStyle defines xmlns:custom, rebinds xmlns:shared, and sets xml:lang/xml:space/mc:Ignorable.
        let doc = try XML.parse(Data("""
        <root xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"
              xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006"
              xmlns:shared="urn:outer"
              xml:lang="en-US">
          <wrapper xmlns:custom="urn:custom"
                   xmlns:shared="urn:inner"
                   xml:lang="fr-FR"
                   xml:space="preserve"
                   mc:Ignorable="custom">
            <a:tblStyle styleId="{99999999-8888-7777-6666-555555555555}" styleName="Nested" xmlns:own="urn:own">
              <a:wholeTbl><a:tcStyle><a:fill><a:solidFill><a:srgbClr val="112233"/></a:solidFill></a:fill></a:tcStyle></a:wholeTbl>
            </a:tblStyle>
          </wrapper>
        </root>
        """.utf8))
        let wrapper = try #require(doc.firstChild(named: "wrapper"))
        let definition = try #require(wrapper.firstChild(named: "a:tblStyle"))
        let copied = TableStyleXML.copy(definition, from: doc)
        #expect(copied[attribute: "xmlns:custom"] == "urn:custom", "intermediate xmlns:custom must be preserved")
        #expect(copied[attribute: "xmlns:shared"] == "urn:inner", "inner ancestor rebinding must win over outer")
        #expect(copied[attribute: "xmlns:own"] == "urn:own", "definition's own xmlns must survive")
        #expect(copied[attribute: "xml:lang"] == "fr-FR", "intermediate xml:lang must override root xml:lang")
        #expect(copied[attribute: "xml:space"] == "preserve", "intermediate xml:space must be preserved")
        #expect(copied[attribute: "mc:Ignorable"] == "custom", "intermediate mc:Ignorable must be preserved")

        // 2. Empty and colon-only names must not trap in TableStyleXML.expanded.
        #expect(TableStyleXML.expanded("", namespaces: ["a": "urn:a"]) == "{}")
        #expect(TableStyleXML.expanded(":", namespaces: ["a": "urn:a"]) == "{}")
        #expect(TableStyleXML.expanded("a:", namespaces: ["a": "urn:a"]) == "{urn:a}")
        #expect(TableStyleXML.expanded(":local", namespaces: ["": "urn:default"]) == "{urn:default}local")
        #expect(TableStyleXML.expanded(":attr", namespaces: ["": "urn:default"], attribute: true) == "{}attr")

        // 3. External tableStyles rel on destination (even after an internal one) must fail in TableStyleImport.
        let source = try Presentation(), destination = try Presentation()
        let srcTable = try table(source)
        try srcTable.setStyleDefinition(style(Self.guid, "FF0000"))
        let dstTable = try table(destination)
        try dstTable.setStyleDefinition(style("{AAAAAAAA-1111-2222-3333-444444444444}", "00FF00"))
        destination.presentationPart.rels.add(
            type: RelType.tableStyles,
            target: "https://example.invalid/tableStyles.xml",
            isExternal: true
        )
        #expect(throws: RostrumError.self) {
            _ = try destination.slides.import(from: source, at: 0)
        }
    }

    @Test func copyPreservesMarkupCompatibilityNamespaceWhenMcPrefixIsRebound() throws {
        let mcNS = TableStyleXML.markupCompatibility

        // Case A + C: mc prefix rebound on definition itself (and definition also carries urn:other mc:Ignorable).
        let reboundOnDef = try XML.parse(Data("""
        <root xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"
              xmlns:mc="\(mcNS)"
              xmlns:custom="urn:custom"
              mc:Ignorable="custom">
          <a:tblStyle styleId="{1}" xmlns:mc="urn:other" mc:Ignorable="other-val"/>
        </root>
        """.utf8))
        let defA = try #require(reboundOnDef.firstChild(named: "a:tblStyle"))
        let copyA = TableStyleXML.copy(defA, from: reboundOnDef)
        #expect(copyA[attribute: "xmlns:mc"] == "urn:other")
        #expect(copyA[attribute: "mc:Ignorable"] == "other-val")
        #expect(copyA[attribute: "xmlns:mc1"] == mcNS)
        #expect(copyA[attribute: "mc1:Ignorable"] == "custom")
        let scopeA = TableStyleXML.bindings(copyA, inheriting: TableStyleXML.defaults)
        let mcAttrsA = copyA.attributes.filter {
            TableStyleXML.expanded($0.name, namespaces: scopeA, attribute: true) == "{\(mcNS)}Ignorable"
        }
        #expect(mcAttrsA.count == 1 && mcAttrsA[0].value == "custom")

        // Case B: mc prefix rebound on an intermediate ancestor without any mc:Ignorable on definition.
        let reboundOnMid = try XML.parse(Data("""
        <root xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"
              xmlns:mc="\(mcNS)"
              xmlns:custom="urn:custom"
              mc:Ignorable="custom">
          <wrapper xmlns:mc="urn:other">
            <a:tblStyle styleId="{2}"/>
          </wrapper>
        </root>
        """.utf8))
        let midWrapper = try #require(reboundOnMid.firstChild(named: "wrapper"))
        let defB = try #require(midWrapper.firstChild(named: "a:tblStyle"))
        let copyB = TableStyleXML.copy(defB, from: reboundOnMid)
        #expect(copyB[attribute: "xmlns:mc"] == "urn:other")
        #expect(copyB[attribute: "mc:Ignorable"] == nil, "must not emit inherited mc:Ignorable under rebound urn:other prefix")
        #expect(copyB[attribute: "xmlns:mc1"] == mcNS)
        #expect(copyB[attribute: "mc1:Ignorable"] == "custom")
    }

}
