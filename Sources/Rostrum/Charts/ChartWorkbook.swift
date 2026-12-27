import Foundation

/// Builds the embedded "Edit Data" workbook for a chart — a complete xlsx
/// (itself an OPC zip, written with our own ZipWriter) replicating the
/// 10-part structure python-pptx/xlsxwriter produces. Charts render from the
/// XML caches; this workbook only feeds PowerPoint's data editor, but if
/// `c:externalData` references it, it must be a valid xlsx or PowerPoint
/// shows the repair dialog.
enum ChartWorkbook {
    private static let contentTypesPayload = ZipWriter.prepare(data: Data(contentTypesXML.utf8), compress: true)
    private static let relsPayload = ZipWriter.prepare(data: Data(relsXML.utf8), compress: true)
    private static let workbookPayload = ZipWriter.prepare(data: Data(workbookXML.utf8), compress: true)
    private static let workbookRelsPayload = ZipWriter.prepare(data: Data(workbookRelsXML.utf8), compress: true)
    private static let stylesPayload = ZipWriter.prepare(data: Data(stylesXML.utf8), compress: true)
    private static let themePayload = ZipWriter.prepare(data: Data(themeXML.utf8), compress: true)
    private static let corePayload = ZipWriter.prepare(data: Data(coreXML.utf8), compress: true)
    private static let appPayload = ZipWriter.prepare(data: Data(appXML.utf8), compress: true)

    private static func buildPackage(sheet: Data, sharedStrings: Data) throws -> Data {
        var zip = ZipWriter()
        zip.addFile(name: "[Content_Types].xml", payload: contentTypesPayload)
        zip.addFile(name: "_rels/.rels", payload: relsPayload)
        zip.addFile(name: "xl/workbook.xml", payload: workbookPayload)
        zip.addFile(name: "xl/_rels/workbook.xml.rels", payload: workbookRelsPayload)
        zip.addFile(name: "xl/worksheets/sheet1.xml", data: sheet)
        zip.addFile(name: "xl/sharedStrings.xml", data: sharedStrings)
        zip.addFile(name: "xl/styles.xml", payload: stylesPayload)
        zip.addFile(name: "xl/theme/theme1.xml", payload: themePayload)
        zip.addFile(name: "docProps/core.xml", payload: corePayload)
        zip.addFile(name: "docProps/app.xml", payload: appPayload)
        return try zip.finalize()
    }

    /// Layout: categories in A2:A(n+1); series k name in row 1 of column
    /// B+k; values beneath. Must agree with the c:f formulas in ChartXML.
    static func make(data: ChartData) throws -> Data {
        guard !data.categories.isEmpty else {
            throw RostrumError.packageInvalid("chart workbook requires at least one category")
        }
        guard !data.series.isEmpty, data.series.count <= 255 else {
            throw RostrumError.packageInvalid("chart workbook requires 1...255 series")
        }
        for series in data.series where series.values.count != data.categories.count {
            throw RostrumError.packageInvalid(
                "series \"\(series.name)\" has \(series.values.count) values for \(data.categories.count) categories")
        }
        try data.requireFiniteValues()
        return try buildPackage(sheet: Data(sheetXML(data).utf8), sharedStrings: sharedStringsXML(data))
    }

    /// The Edit-Data workbook for a scatter chart: per series i, x-values in
    /// column `seriesColumn(2i)`, y-values (with the series name in row 1) in
    /// column `seriesColumn(2i+1)` — matching the c:f formulas in ChartXML.
    static func makeXY(data: XYChartData) throws -> Data {
        guard !data.series.isEmpty, data.series.count <= 255 else {
            throw RostrumError.packageInvalid("XY chart workbook requires 1...255 series")
        }
        try data.requireFiniteValues()
        return try buildPackage(sheet: Data(sheetXMLXY(data).utf8), sharedStrings: sharedStringsXMLXY(data))
    }

    static func makeBubble(data: BubbleChartData) throws -> Data {
        guard !data.series.isEmpty, data.series.count <= 255 else {
            throw RostrumError.packageInvalid("bubble chart workbook requires 1...255 series")
        }
        try data.requireFiniteValues()
        return try buildPackage(sheet: Data(sheetXMLBubble(data).utf8), sharedStrings: sharedStringsXMLBubble(data))
    }

    private static func sharedStringsXMLBubble(_ data: BubbleChartData) -> Data {
        sharedStringsXMLData(data.series.map(\.name))
    }

    /// Three columns per series (x, y, size); the name sits above the y
    /// column, matching the formulas `ChartXML.bubbleSeries` writes.
    private static func sheetXMLBubble(_ data: BubbleChartData) -> String {
        let maxN = data.series.map(\.points.count).max() ?? 0
        let seriesCount = data.series.count
        let columns = (0..<(seriesCount * 3)).map(seriesColumn)
        let lastCol = columns[seriesCount * 3 - 1]
        var rows = "<row r=\"1\">"
        for k in 0..<seriesCount {
            rows += "<c r=\"\(columns[3 * k + 1])1\" t=\"s\"><v>\(k)</v></c>"
        }
        rows += "</row>"
        for i in 0..<maxN {
            let r = i + 2
            rows += "<row r=\"\(r)\">"
            for (k, series) in data.series.enumerated() where i < series.points.count {
                let point = series.points[i]
                rows += "<c r=\"\(columns[3 * k])\(r)\"><v>\(chartNumber(point.x))</v></c>"
                rows += "<c r=\"\(columns[3 * k + 1])\(r)\"><v>\(chartNumber(point.y))</v></c>"
                rows += "<c r=\"\(columns[3 * k + 2])\(r)\"><v>\(chartNumber(point.size))</v></c>"
            }
            rows += "</row>"
        }
        return """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><dimension ref="A1:\(lastCol)\(maxN + 1)"/><sheetViews><sheetView tabSelected="1" workbookViewId="0"/></sheetViews><sheetFormatPr defaultRowHeight="15"/><sheetData>\(rows)</sheetData><pageMargins left="0.7" right="0.7" top="0.75" bottom="0.75" header="0.3" footer="0.3"/></worksheet>
            """
    }

    private static func sharedStringsXMLXY(_ data: XYChartData) -> Data {
        sharedStringsXMLData(data.series.map(\.name))
    }

    private static func sheetXMLXY(_ data: XYChartData) -> String {
        let maxN = data.series.map(\.points.count).max() ?? 0
        let seriesCount = data.series.count
        let columns = (0..<(seriesCount * 2)).map(seriesColumn)
        let lastCol = columns[seriesCount * 2 - 1]
        // Row 1: each series name in its y column (shared-string index = series index).
        var rows = "<row r=\"1\">"
        for k in 0..<seriesCount {
            rows += "<c r=\"\(columns[2 * k + 1])1\" t=\"s\"><v>\(k)</v></c>"
        }
        rows += "</row>"
        for i in 0..<maxN {
            let r = i + 2
            rows += "<row r=\"\(r)\">"
            for (k, series) in data.series.enumerated() where i < series.points.count {
                rows += "<c r=\"\(columns[2 * k])\(r)\"><v>\(chartNumber(series.points[i].x))</v></c>"
                rows += "<c r=\"\(columns[2 * k + 1])\(r)\"><v>\(chartNumber(series.points[i].y))</v></c>"
            }
            rows += "</row>"
        }
        return """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><dimension ref="A1:\(lastCol)\(maxN + 1)"/><sheetViews><sheetView tabSelected="1" workbookViewId="0"/></sheetViews><sheetFormatPr defaultRowHeight="15"/><sheetData>\(rows)</sheetData><pageMargins left="0.7" right="0.7" top="0.75" bottom="0.75" header="0.3" footer="0.3"/></worksheet>
            """
    }

    /// Shared-string order: categories first (row order), then series names.
    private static func sharedStringsXML(_ data: ChartData) -> Data {
        sharedStringsXMLData(data.categories + data.series.map(\.name))
    }

    private static func sharedStringsXMLData(_ strings: [String]) -> Data {
        let sst = XML.Element("sst", attributes: [
            ("xmlns", "http://schemas.openxmlformats.org/spreadsheetml/2006/main"),
            ("count", String(strings.count)),
            ("uniqueCount", String(strings.count)),
        ])
        for value in strings {
            let cleaned = SpreadsheetText.escape(String(value.unicodeScalars.filter { XML.isXMLChar($0.value) }))
            let needsPreserve = cleaned.first?.isWhitespace == true || cleaned.last?.isWhitespace == true
            let t = XML.Element("t", attributes: needsPreserve ? [("xml:space", "preserve")] : [],
                                children: cleaned.isEmpty ? [] : [.text(cleaned)])
            sst.appendElement(XML.Element("si", children: [.element(t)]))
        }
        return XML.document(sst)
    }

    private static func sheetXML(_ data: ChartData) -> String {
        let n = data.categories.count
        let seriesCount = data.series.count
        let columns = (0..<seriesCount).map(seriesColumn)
        let lastCol = columns[seriesCount - 1]
        let span = "1:\(seriesCount + 1)"
        var rows = ""
        rows.reserveCapacity((n + 1) * (64 + seriesCount * 36))
        // Row 1: series names (shared-string indices n, n+1, …).
        rows += "<row r=\"1\" spans=\"\(span)\">"
        for k in 0..<seriesCount {
            rows += "<c r=\"\(columns[k])1\" t=\"s\"><v>\(n + k)</v></c>"
        }
        rows += "</row>"
        // Data rows: category (shared-string index i) + values.
        for i in 0..<n {
            let r = i + 2
            rows += "<row r=\"\(r)\" spans=\"\(span)\"><c r=\"A\(r)\" s=\"1\" t=\"s\"><v>\(i)</v></c>"
            for (k, series) in data.series.enumerated() {
                if let value = series.values[i] {
                    rows += "<c r=\"\(columns[k])\(r)\" s=\"1\"><v>\(chartNumber(value))</v></c>"
                }
            }
            rows += "</row>"
        }
        return """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><dimension ref="A1:\(lastCol)\(n + 1)"/><sheetViews><sheetView tabSelected="1" workbookViewId="0"/></sheetViews><sheetFormatPr defaultRowHeight="15"/><cols><col min="1" max="1" width="10.7109375" customWidth="1"/></cols><sheetData>\(rows)</sheetData><pageMargins left="0.7" right="0.7" top="0.75" bottom="0.75" header="0.3" footer="0.3"/></worksheet>
            """
    }

    // MARK: - Static parts (verbatim xlsxwriter output)

    private static let contentTypesXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/docProps/app.xml" ContentType="application/vnd.openxmlformats-officedocument.extended-properties+xml"/><Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/><Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/><Override PartName="/xl/theme/theme1.xml" ContentType="application/vnd.openxmlformats-officedocument.theme+xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/><Override PartName="/xl/sharedStrings.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml"/></Types>
        """

    private static let relsXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/><Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/extended-properties" Target="docProps/app.xml"/></Relationships>
        """

    private static let workbookXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><fileVersion appName="xl" lastEdited="4" lowestEdited="4" rupBuild="4505"/><workbookPr defaultThemeVersion="124226"/><bookViews><workbookView xWindow="240" yWindow="15" windowWidth="16095" windowHeight="9660"/></bookViews><sheets><sheet name="Sheet1" sheetId="1" r:id="rId1"/></sheets><calcPr calcId="124519" fullCalcOnLoad="1"/></workbook>
        """

    private static let workbookRelsXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme" Target="theme/theme1.xml"/><Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/><Relationship Id="rId4" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/sharedStrings" Target="sharedStrings.xml"/></Relationships>
        """

    private static let stylesXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><fonts count="1"><font><sz val="11"/><color theme="1"/><name val="Calibri"/><family val="2"/><scheme val="minor"/></font></fonts><fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills><borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="2"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/></cellXfs><cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles><dxfs count="0"/><tableStyles count="0" defaultTableStyle="TableStyleMedium9" defaultPivotStyle="PivotStyleLight16"/></styleSheet>
        """

    /// The xlsxwriter Office theme — Excel-flavored, distinct from the deck's.
    private static let themeXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" name="Office Theme"><a:themeElements><a:clrScheme name="Office"><a:dk1><a:sysClr val="windowText" lastClr="000000"/></a:dk1><a:lt1><a:sysClr val="window" lastClr="FFFFFF"/></a:lt1><a:dk2><a:srgbClr val="1F497D"/></a:dk2><a:lt2><a:srgbClr val="EEECE1"/></a:lt2><a:accent1><a:srgbClr val="4F81BD"/></a:accent1><a:accent2><a:srgbClr val="C0504D"/></a:accent2><a:accent3><a:srgbClr val="9BBB59"/></a:accent3><a:accent4><a:srgbClr val="8064A2"/></a:accent4><a:accent5><a:srgbClr val="4BACC6"/></a:accent5><a:accent6><a:srgbClr val="F79646"/></a:accent6><a:hlink><a:srgbClr val="0000FF"/></a:hlink><a:folHlink><a:srgbClr val="800080"/></a:folHlink></a:clrScheme><a:fontScheme name="Office"><a:majorFont><a:latin typeface="Cambria"/><a:ea typeface=""/><a:cs typeface=""/></a:majorFont><a:minorFont><a:latin typeface="Calibri"/><a:ea typeface=""/><a:cs typeface=""/></a:minorFont></a:fontScheme><a:fmtScheme name="Office"><a:fillStyleLst><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:gradFill rotWithShape="1"><a:gsLst><a:gs pos="0"><a:schemeClr val="phClr"><a:tint val="50000"/><a:satMod val="300000"/></a:schemeClr></a:gs><a:gs pos="35000"><a:schemeClr val="phClr"><a:tint val="37000"/><a:satMod val="300000"/></a:schemeClr></a:gs><a:gs pos="100000"><a:schemeClr val="phClr"><a:tint val="15000"/><a:satMod val="350000"/></a:schemeClr></a:gs></a:gsLst><a:lin ang="16200000" scaled="1"/></a:gradFill><a:gradFill rotWithShape="1"><a:gsLst><a:gs pos="0"><a:schemeClr val="phClr"><a:shade val="51000"/><a:satMod val="130000"/></a:schemeClr></a:gs><a:gs pos="80000"><a:schemeClr val="phClr"><a:shade val="93000"/><a:satMod val="130000"/></a:schemeClr></a:gs><a:gs pos="100000"><a:schemeClr val="phClr"><a:shade val="94000"/><a:satMod val="135000"/></a:schemeClr></a:gs></a:gsLst><a:lin ang="16200000" scaled="0"/></a:gradFill></a:fillStyleLst><a:lnStyleLst><a:ln w="9525" cap="flat" cmpd="sng" algn="ctr"><a:solidFill><a:schemeClr val="phClr"><a:shade val="95000"/><a:satMod val="105000"/></a:schemeClr></a:solidFill><a:prstDash val="solid"/></a:ln><a:ln w="25400" cap="flat" cmpd="sng" algn="ctr"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:prstDash val="solid"/></a:ln><a:ln w="38100" cap="flat" cmpd="sng" algn="ctr"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:prstDash val="solid"/></a:ln></a:lnStyleLst><a:effectStyleLst><a:effectStyle><a:effectLst><a:outerShdw blurRad="40000" dist="20000" dir="5400000" rotWithShape="0"><a:srgbClr val="000000"><a:alpha val="38000"/></a:srgbClr></a:outerShdw></a:effectLst></a:effectStyle><a:effectStyle><a:effectLst><a:outerShdw blurRad="40000" dist="23000" dir="5400000" rotWithShape="0"><a:srgbClr val="000000"><a:alpha val="35000"/></a:srgbClr></a:outerShdw></a:effectLst></a:effectStyle><a:effectStyle><a:effectLst><a:outerShdw blurRad="40000" dist="23000" dir="5400000" rotWithShape="0"><a:srgbClr val="000000"><a:alpha val="35000"/></a:srgbClr></a:outerShdw></a:effectLst><a:scene3d><a:camera prst="orthographicFront"><a:rot lat="0" lon="0" rev="0"/></a:camera><a:lightRig rig="threePt" dir="t"><a:rot lat="0" lon="0" rev="1200000"/></a:lightRig></a:scene3d><a:sp3d><a:bevelT w="63500" h="25400"/></a:sp3d></a:effectStyle></a:effectStyleLst><a:bgFillStyleLst><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:gradFill rotWithShape="1"><a:gsLst><a:gs pos="0"><a:schemeClr val="phClr"><a:tint val="40000"/><a:satMod val="350000"/></a:schemeClr></a:gs><a:gs pos="40000"><a:schemeClr val="phClr"><a:tint val="45000"/><a:shade val="99000"/><a:satMod val="350000"/></a:schemeClr></a:gs><a:gs pos="100000"><a:schemeClr val="phClr"><a:shade val="20000"/><a:satMod val="255000"/></a:schemeClr></a:gs></a:gsLst><a:path path="circle"><a:fillToRect l="50000" t="-80000" r="50000" b="180000"/></a:path></a:gradFill><a:gradFill rotWithShape="1"><a:gsLst><a:gs pos="0"><a:schemeClr val="phClr"><a:tint val="80000"/><a:satMod val="300000"/></a:schemeClr></a:gs><a:gs pos="100000"><a:schemeClr val="phClr"><a:shade val="30000"/><a:satMod val="200000"/></a:schemeClr></a:gs></a:gsLst><a:path path="circle"><a:fillToRect l="50000" t="50000" r="50000" b="50000"/></a:path></a:gradFill></a:bgFillStyleLst></a:fmtScheme></a:themeElements><a:objectDefaults/><a:extraClrSchemeLst/></a:theme>
        """

    private static let coreXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:dcterms="http://purl.org/dc/terms/" xmlns:dcmitype="http://purl.org/dc/dcmitype/" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"><dc:creator></dc:creator><cp:lastModifiedBy></cp:lastModifiedBy><dcterms:created xsi:type="dcterms:W3CDTF">2026-01-01T00:00:00Z</dcterms:created><dcterms:modified xsi:type="dcterms:W3CDTF">2026-01-01T00:00:00Z</dcterms:modified></cp:coreProperties>
        """

    private static let appXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Properties xmlns="http://schemas.openxmlformats.org/officeDocument/2006/extended-properties" xmlns:vt="http://schemas.openxmlformats.org/officeDocument/2006/docPropsVTypes"><Application>Microsoft Excel</Application><DocSecurity>0</DocSecurity><ScaleCrop>false</ScaleCrop><HeadingPairs><vt:vector size="2" baseType="variant"><vt:variant><vt:lpstr>Worksheets</vt:lpstr></vt:variant><vt:variant><vt:i4>1</vt:i4></vt:variant></vt:vector></HeadingPairs><TitlesOfParts><vt:vector size="1" baseType="lpstr"><vt:lpstr>Sheet1</vt:lpstr></vt:vector></TitlesOfParts><Company></Company><LinksUpToDate>false</LinksUpToDate><SharedDoc>false</SharedDoc><HyperlinksChanged>false</HyperlinksChanged><AppVersion>12.0000</AppVersion></Properties>
        """
}

/// Excel spells a character XML cannot carry as `_xHHHH_` inside a cell's text
/// (`ST_Xstring`). A label that happens to look like that has to spell out its
/// own underscore, or Edit Data shows "A" where the slide shows "_x0041_".
enum SpreadsheetText {
    static func escape(_ text: String) -> String {
        let source = Array(text.utf16)
        var units: [UInt16] = []
        for index in source.indices {
            units.append(source[index])
            if code(in: source, at: index) != nil { units += "x005F_".utf16 }
        }
        return String(decoding: units, as: UTF16.self)
    }

    static func unescape(_ text: String) -> String { unescape([text]) }

    /// The text of a cell whose words are split into differently formatted
    /// runs. An escape never spans two of them, but the two halves of one
    /// character can, so they are joined before they become a `String`.
    static func unescape(_ runs: [String]) -> String {
        guard runs.contains(where: { $0.utf8.contains(0x5F) }) else { return runs.joined() }
        var units: [UInt16] = []
        for run in runs {
            let source = Array(run.utf16)
            var index = 0
            while index < source.count {
                if let unit = code(in: source, at: index) {
                    units.append(unit)
                    index += 7
                } else {
                    units.append(source[index])
                    index += 1
                }
            }
        }
        return String(decoding: units, as: UTF16.self)
    }

    /// The UTF-16 unit that `_xHHHH_` at `index` stands for, if one is there.
    private static func code(in units: [UInt16], at index: Int) -> UInt16? {
        guard index + 6 < units.count, units[index] == 0x5F, units[index + 1] == 0x78,
              units[index + 6] == 0x5F else { return nil }
        var value: UInt16 = 0
        for unit in units[(index + 2)..<(index + 6)] {
            guard let byte = UInt8(exactly: unit), let digit = Character(UnicodeScalar(byte)).hexDigitValue else { return nil }
            value = value << 4 | UInt16(digit)
        }
        return value
    }
}
