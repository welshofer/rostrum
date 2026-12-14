import Foundation
import Testing
import Rostrum
@testable import LecternCore

@Suite("LecternCore Inspection & InstalledFonts fidelity and perf")
struct InspectionAndFontsFidelityPerfTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-inspect-loop68-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func declaredFontsFindsBulletSymbolAndStrictDrawingMLFaces() throws {
        let xml = try XML.parse(Data("""
        <p:sld xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"
               xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"
               xmlns:sa="http://purl.oclc.org/ooxml/drawingml/main">
          <p:cSld><p:spTree>
            <p:sp><p:txBody>
              <a:p>
                <a:pPr><a:buFont typeface="Wingdings"/></a:pPr>
                <a:r><a:rPr><a:latin typeface="Primary Sans"/><a:sym typeface="Symbol"/></a:rPr><a:t>Item</a:t></a:r>
              </a:p>
              <sa:p>
                <sa:r><sa:rPr><sa:latin typeface="Strict Sans"/><sa:buFont typeface="Strict Bullets"/></sa:rPr><sa:t>Strict</sa:t></sa:r>
              </sa:p>
            </p:txBody></p:sp>
          </p:spTree></p:cSld>
        </p:sld>
        """.utf8))
        let fonts = DeckDetailExtractor.declaredFonts(in: xml)
        #expect(fonts.contains("Primary Sans"))
        #expect(fonts.contains("Wingdings"))
        #expect(fonts.contains("Symbol"))
        #expect(fonts.contains("Strict Sans"))
        #expect(fonts.contains("Strict Bullets"))
    }

    @Test func inspectionFontsCoversPresentationDefaultsTableStylesExtendedChartsAndSmartArt() throws {
        let deck = try Presentation()
        // 1. presentation.xml defaultTextStyle font
        let main = try deck.package.mainDocumentPart()
        try main.dom().appendElement(try XML.parse(Data("""
        <p:defaultTextStyle xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"
                            xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
          <a:lvl1pPr><a:defRPr><a:latin typeface="PresDefaultFace"/></a:defRPr></a:lvl1pPr>
        </p:defaultTextStyle>
        """.utf8)))
        main.markDirty()

        // 2. tableStyles.xml font
        _ = deck.package.addPart(
            uri: PackURI("/ppt/tableStyles.xml"),
            contentType: ContentType.tableStyles,
            blob: Data("""
            <a:tblStyleLst xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" def="{00000000-0000-0000-0000-000000000000}">
              <a:tblStyle styleId="{1}" styleName="S"><a:wholeTbl><a:tcTxStyle><a:font><a:latin typeface="TableStyleFace"/></a:font></a:tcTxStyle></a:wholeTbl></a:tblStyle>
            </a:tblStyleLst>
            """.utf8)
        )

        // 3. chartEx font
        _ = deck.package.addPart(
            uri: PackURI("/ppt/charts/chartEx1.xml"),
            contentType: ContentType.extendedChart,
            blob: Data("""
            <cx:chartSpace xmlns:cx="http://schemas.microsoft.com/office/drawing/2014/chartex"
                           xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
              <cx:txPr><a:bodyPr/><a:lstStyle/><a:p><a:pPr><a:defRPr><a:latin typeface="ChartExFace"/></a:defRPr></a:pPr></a:p></cx:txPr>
            </cx:chartSpace>
            """.utf8)
        )

        // 4. SmartArt diagramDrawing font
        _ = deck.package.addPart(
            uri: PackURI("/ppt/diagrams/drawing1.xml"),
            contentType: "application/vnd.ms-office.drawingml.diagramDrawing+xml",
            blob: Data("""
            <dsp:drawing xmlns:dsp="http://schemas.microsoft.com/office/drawing/2008/diagram"
                         xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
              <dsp:spTree><dsp:sp><dsp:txBody><a:p><a:r><a:rPr><a:latin typeface="SmartArtFace"/></a:rPr><a:t>Node</a:t></a:r></a:p></dsp:txBody></dsp:sp></dsp:spTree>
            </dsp:drawing>
            """.utf8)
        )

        let families = try InspectionFonts.families(in: deck, explicit: [])
        #expect(families.contains("PresDefaultFace"))
        #expect(families.contains("TableStyleFace"))
        #expect(families.contains("ChartExFace"))
        #expect(families.contains("SmartArtFace"))
    }

    @Test func deckInspectionCountsChartsByContentTypeIgnoringPowerPointStyleAndColorParts() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let deck = try Presentation()
        _ = try deck.slides[0].shapes.addChart(
            .barClustered,
            data: ChartData(categories: ["A", "B"], series: [.init(name: "S", values: [1, 2])]),
            frame: Rect(x: .inches(1), y: .inches(1), width: .inches(5), height: .inches(3))
        )
        // PowerPoint writes companion style1.xml and colors1.xml parts inside /ppt/charts/ for every chart.
        _ = deck.package.addPart(
            uri: PackURI("/ppt/charts/style1.xml"),
            contentType: "application/vnd.ms-office.chartstyle+xml",
            blob: Data("<cs:chartStyle xmlns:cs=\"http://schemas.microsoft.com/office/drawing/2012/chartStyle\" id=\"201\"/>".utf8)
        )
        _ = deck.package.addPart(
            uri: PackURI("/ppt/charts/colors1.xml"),
            contentType: "application/vnd.ms-office.chartcolorstyle+xml",
            blob: Data("<cs:colorStyle xmlns:cs=\"http://schemas.microsoft.com/office/drawing/2012/chartStyle\" meth=\"cycle\" id=\"10\"/>".utf8)
        )
        // Also add a chartEx part at a custom path to ensure content-type counting catches it.
        _ = deck.package.addPart(
            uri: PackURI("/ppt/customCharts/chartEx1.xml"),
            contentType: ContentType.extendedChart,
            blob: Data("<cx:chartSpace xmlns:cx=\"http://schemas.microsoft.com/office/drawing/2014/chartex\"/>".utf8)
        )
        let url = dir.appendingPathComponent("powerpoint-charts.pptx")
        try deck.save(to: url)

        let inspection = try DeckInspector.inspect(deckAt: url, renderPreviews: false)
        #expect(inspection.chartCount == 2, "Expected 1 chart + 1 chartEx (ignoring style1.xml and colors1.xml), got \(inspection.chartCount)")
        #expect(inspection.masterCount == 1)
    }

    @Test func notesPageInspectionUsesOnAccessValidationAndSkipsCorruptUntouchedMedia() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let deck = try Presentation()
        try deck.slides[0].setNotes("Slide 1 speaker notes")
        _ = try deck.slides.add()
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScLbtAAAAABJRU5ErkJggg=="))
        _ = try deck.slides[1].shapes.addPicture(png, frame: Rect(x: .inches(1), y: .inches(1), width: .inches(1), height: .inches(1)))
        let raw = try deck.serializedData()
        // Corrupt the CRC-32 of slide 2's untouched media entry inside the ZIP local header & central directory.
        // Eager validation rejects opening the deck; .onAccess succeeds when inspecting slide 1's notes page.
        var mutated = Data(raw)
        let marker = Data("ppt/media/image1.png".utf8)
        let positions: [Int] = {
            var found: [Int] = []
            var start = mutated.startIndex
            while let range = mutated.range(of: marker, in: start..<mutated.endIndex) {
                found.append(range.lowerBound)
                start = range.upperBound
            }
            return found
        }()
        #expect(positions.count == 2)
        // Local header filename starts at localHeader + 30, CRC is at localHeader + 14.
        let localCRC = positions[0] - 30 + 14
        // Central directory filename starts at cdHeader + 46, CRC is at cdHeader + 16.
        let cdCRC = positions[1] - 46 + 16
        mutated[localCRC] ^= 0xFF
        mutated[cdCRC] ^= 0xFF

        let url = dir.appendingPathComponent("lazy-notes.pptx")
        try mutated.write(to: url)

        let notes = try DeckInspector.inspectNotesPage(deckAt: url, slideNumber: 1)
        #expect(notes.slideNumber == 1)
        #expect(notes.svg.contains("Slide 1 speaker notes"))
    }
}
