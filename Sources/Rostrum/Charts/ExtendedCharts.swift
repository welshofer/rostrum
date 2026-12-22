import Foundation

extension ContentType {
    public static let extendedChart = "application/vnd.ms-office.chartex+xml"
}

extension RelType {
    public static let extendedChart = "http://schemas.microsoft.com/office/2014/relationships/chartEx"
}

/// Office 2016+ chart kinds. Histograms use the binned `clusteredColumn` layout.
public enum ExtendedChartKind: String, Sendable, CaseIterable, Equatable {
    case waterfall
    case funnel
    case treemap
    case sunburst
    case histogram
    case boxWhisker
}

/// An Office 2016+ extended chart (`cx:chartSpace`, namespace
/// `http://schemas.microsoft.com/office/drawing/2014/chartex`).
public final class ExtendedChart {
    public static let namespace = "http://schemas.microsoft.com/office/drawing/2014/chartex"

    /// The chart part (`/ppt/charts/chartExN.xml`).
    public let part: Part
    let package: OPCPackage

    init(part: Part, package: OPCPackage) {
        self.part = part
        self.package = package
    }

    var root: XML.Element? { try? part.dom() }

    private var chartElement: XML.Element? {
        root?.firstChild(named: "cx:chart")
    }

    private var plotAreaRegion: XML.Element? {
        let plotArea = chartElement?.firstChild(named: "cx:plotArea")
        return plotArea?.firstChild(named: "cx:plotAreaRegion") ?? plotArea
    }

    var seriesElements: [XML.Element] {
        plotAreaRegion?.children(named: "cx:series") ?? []
    }

    var firstSeriesElement: XML.Element? { plotAreaRegion?.firstChild(named: "cx:series") }

    var dataElements: [XML.Element] {
        root?.firstChild(named: "cx:chartData")?.children(named: "cx:data") ?? []
    }

    /// Raw `layoutId` attribute on the first `cx:series` (e.g. `"waterfall"`, `"funnel"`, `"treemap"`).
    public var rawLayoutId: String? {
        firstSeriesElement?[attribute: "layoutId"]
    }

    /// The semantic chart kind, including histograms saved by earlier Rostrum versions.
    public var kind: ExtendedChartKind? {
        guard let series = firstSeriesElement, let layout = series[attribute: "layoutId"] else { return nil }
        if layout == "clusteredColumn",
           series.firstChild(named: "cx:layoutPr")?.firstChild(named: "cx:binning") != nil {
            return .histogram
        }
        return ExtendedChartKind(rawValue: layout)
    }

    private static func readRichText(_ rich: XML.Element) -> String {
        rich.children(named: "a:p")
            .map { paragraph in
                paragraph.childElements.compactMap { child -> String? in
                    switch child.name {
                    case "a:r", "a:fld": return child.firstChild(named: "a:t")?.textContent ?? ""
                    case "a:br": return "\n"
                    default: return nil
                    }
                }.joined()
            }
            .joined(separator: "\n")
    }

    /// The chart's title, if present (`cx:chart/cx:title`).
    public var title: String? {
        guard let titleEl = chartElement?.firstChild(named: "cx:title") else { return nil }
        if let tx = titleEl.firstChild(named: "cx:tx") {
            if let v = tx.firstChild(named: "cx:txData")?.firstChild(named: "cx:v")?.textContent, !v.isEmpty {
                return v
            }
            if let rich = tx.firstChild(named: "cx:rich") ?? tx.firstChild(named: "a:rich") {
                let text = Self.readRichText(rich)
                if !text.isEmpty { return text }
            }
        }
        return nil
    }

    /// Subtotal point indices declared on a waterfall chart (`cx:layoutPr/cx:subtotals/cx:idx@val`).
    public var subtotalIndices: [Int] {
        guard let subtotals = firstSeriesElement?
            .firstChild(named: "cx:layoutPr")?
            .firstChild(named: "cx:subtotals") else { return [] }
        return subtotals.children(named: "cx:idx").compactMap { $0[attribute: "val"].flatMap(Int.init) }
    }

    /// Categories from `cx:chartData/cx:data/cx:strDim`, preferring series-mapped `cx:data` elements.
    public var categories: [String] { readCategories(limit: .max) }

    func readCategories(limit: Int) -> [String] {
        let dataById = dataByIdMap
        let datas = dataElements
        var candidates: [XML.Element] = []
        var seen: Set<ObjectIdentifier> = []
        for (index, ser) in seriesElements.enumerated() {
            let dataId = ser.firstChild(named: "cx:dataId")?[attribute: "val"]
            if let el = dataId.flatMap({ dataById[$0] }) ?? (index < datas.count ? datas[index] : nil),
               seen.insert(ObjectIdentifier(el)).inserted {
                candidates.append(el)
            }
        }
        for el in datas where seen.insert(ObjectIdentifier(el)).inserted {
            candidates.append(el)
        }
        for dataEl in candidates {
            guard let strDim = dataEl.firstChild(named: "cx:strDim") else { continue }
            let pts = Self.readStringDimension(strDim, limit: limit)
            if !pts.isEmpty { return pts }
        }
        return []
    }

    private var dataByIdMap: [String: XML.Element] {
        var map: [String: XML.Element] = [:]
        for el in dataElements {
            if let id = el[attribute: "id"], map[id] == nil {
                map[id] = el
            }
        }
        return map
    }

    /// Series values from `cx:series` paired with `cx:chartData/cx:data/cx:numDim`.
    public var series: [ChartData.Series] { readSeries(seriesLimit: .max, pointLimit: .max) }

    func readSeries(seriesLimit: Int, pointLimit: Int) -> [ChartData.Series] {
        let dataById = dataByIdMap
        let datas = dataElements
        return seriesElements.prefix(max(0, seriesLimit)).enumerated().map { index, ser in
            let tx = ser.firstChild(named: "cx:tx")
            let name: String
            if let v = tx?.firstChild(named: "cx:txData")?.firstChild(named: "cx:v")?.textContent {
                name = v
            } else if let v = tx?.firstChild(named: "cx:v")?.textContent {
                name = v
            } else if let rich = tx?.firstChild(named: "cx:rich") ?? tx?.firstChild(named: "a:rich") {
                name = Self.readRichText(rich)
            } else {
                name = ""
            }
            let dataId = ser.firstChild(named: "cx:dataId")?[attribute: "val"]
            let dataEl = dataId.flatMap { dataById[$0] } ?? (index < datas.count ? datas[index] : nil)
            let values: [Double?]
            if let numDim = dataEl?.firstChild(named: "cx:numDim") {
                values = Self.readNumberDimension(numDim, limit: pointLimit)
            } else {
                values = []
            }
            return ChartData.Series(name: name, values: values)
        }
    }

    /// Plotted `ChartData` when categories and series align.
    public var data: ChartData? {
        let cats = categories
        let sers = series
        guard !cats.isEmpty, !sers.isEmpty,
              sers.count <= 255,
              sers.allSatisfy({ $0.values.count == cats.count }) else { return nil }
        return ChartData(categories: cats, series: sers)
    }

    /// Embedded workbook part, when present (`cx:chartData/cx:externalData@r:id`).
    public var workbookPart: Part? {
        guard let rId = root?.firstChild(named: "cx:chartData")?
            .firstChild(named: "cx:externalData")?[attribute: "r:id"],
              let rel = part.rels.relationship(withId: rId), !rel.isExternal else { return nil }
        return try? package.part(at: PackURI.resolve(target: rel.target, relativeTo: part.uri.baseURI))
    }

    /// Check whether `formula` uses `Sheet1!$<COL>$2:$<COL>$<N>` (or `'Sheet1'!$...`)
    /// layout so `ChartWorkbook.make` can safely rewrite the embedded workbook.
    private static func isCanonicalSheet1Range(_ formula: String, columnRequirement: String? = nil) -> Bool {
        var normalized = formula.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.hasPrefix("("), normalized.hasSuffix(")"), normalized.count >= 2 {
            normalized = String(normalized.dropFirst().dropLast())
        }
        if normalized.hasPrefix("'Sheet1'!$") {
            normalized = "Sheet1!$" + normalized.dropFirst("'Sheet1'!$".count)
        }
        guard normalized.hasPrefix("Sheet1!$") else { return false }
        let rest = normalized.dropFirst("Sheet1!$".count)
        let halves = rest.split(separator: ":", omittingEmptySubsequences: false)
        guard halves.count == 2 else { return false }
        let start = halves[0] // <COL>$2
        let end = halves[1]   // $<COL>$<ROW>
        guard let startDollar = start.firstIndex(of: "$"),
              start[start.index(after: startDollar)...] == "2" else { return false }
        let col = String(start[..<startDollar])
        guard !col.isEmpty, col.utf8.allSatisfy({ $0 >= 0x41 && $0 <= 0x5A }) else { return false }
        if let columnRequirement, col != columnRequirement { return false }
        guard end.hasPrefix("$\(col)$") else { return false }
        let endRow = end.dropFirst(col.count + 2)
        guard let rowVal = Int(endRow), rowVal >= 2 else { return false }
        return true
    }

    /// Check whether `formula` uses `Sheet1!$<COL>$1` (or `'Sheet1'!$<COL>$1`)
    /// single-cell header layout matching `ChartWorkbook.make`.
    private static func isCanonicalSheet1HeaderCell(_ formula: String) -> Bool {
        var normalized = formula.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.hasPrefix("("), normalized.hasSuffix(")"), normalized.count >= 2 {
            normalized = String(normalized.dropFirst().dropLast())
        }
        if normalized.hasPrefix("'Sheet1'!$") {
            normalized = "Sheet1!$" + normalized.dropFirst("'Sheet1'!$".count)
        }
        guard normalized.hasPrefix("Sheet1!$") else { return false }
        let rest = normalized.dropFirst("Sheet1!$".count)
        guard let dollar = rest.firstIndex(of: "$"),
              rest[rest.index(after: dollar)...] == "1" else { return false }
        let col = String(rest[..<dollar])
        return !col.isEmpty && col.utf8.allSatisfy { $0 >= 0x41 && $0 <= 0x5A }
    }

    private struct ReplacementPlan {
        let seriesElements: [XML.Element]
        let dataElements: [XML.Element]
        let resolvedTargets: [XML.Element]
        let usedTargets: Set<ObjectIdentifier>
        let usedDataIds: Set<String>
        let workbook: Part?
    }

    private func preflightReplacement(_ newData: ChartData) -> Result<ReplacementPlan, Chart.ReplacementProblem> {
        let sers = seriesElements
        let datas = dataElements
        guard !sers.isEmpty else {
            return .failure(.noSeries)
        }
        guard sers.count == newData.series.count else {
            return .failure(.seriesCountMismatch(chart: sers.count, replacement: newData.series.count))
        }
        guard !newData.categories.isEmpty else {
            return .failure(.categoryCountMismatch(chart: categories.count, replacement: 0))
        }
        for (index, entry) in newData.series.enumerated() where entry.values.count != newData.categories.count {
            return .failure(.seriesValueCountMismatch(
                index: index,
                chart: newData.categories.count,
                replacement: entry.values.count
            ))
        }

        let dataById = dataByIdMap
        var resolvedTargets: [XML.Element] = []
        resolvedTargets.reserveCapacity(sers.count)
        var usedTargets: Set<ObjectIdentifier> = []
        var usedDataIds: Set<String> = []
        let workbook = workbookPart
        let hasWorkbook = workbook != nil

        for (index, ser) in sers.enumerated() {
            if hasWorkbook,
               let txF = ser.firstChild(named: "cx:tx")?
                .firstChild(named: "cx:txData")?
                .firstChild(named: "cx:f")?.textContent,
               !txF.isEmpty,
               !Self.isCanonicalSheet1HeaderCell(txF) {
                return .failure(.workbookLayoutNotRecognized(formula: txF))
            }
            let target: XML.Element?
            if let dataId = ser.firstChild(named: "cx:dataId")?[attribute: "val"] {
                target = dataById[dataId]
            } else {
                target = index < datas.count ? datas[index] : nil
            }
            guard let dataEl = target else {
                return .failure(.seriesNotWritable(index: index, missing: "cx:data"))
            }
            guard usedTargets.insert(ObjectIdentifier(dataEl)).inserted else {
                return .failure(.seriesNotWritable(index: index, missing: "unique cx:data"))
            }
            if let id = dataEl[attribute: "id"] {
                usedDataIds.insert(id)
            }
            if let strDim = dataEl.firstChild(named: "cx:strDim") {
                if strDim.children(named: "cx:lvl").count > 1 {
                    return .failure(.categoryEncodingUnsupported(index: index))
                }
                if hasWorkbook,
                   let strF = strDim.firstChild(named: "cx:f")?.textContent,
                   !strF.isEmpty,
                   !Self.isCanonicalSheet1Range(strF, columnRequirement: "A") {
                    return .failure(.workbookLayoutNotRecognized(formula: strF))
                }
            }
            guard let numDim = dataEl.firstChild(named: "cx:numDim") else {
                return .failure(.seriesNotWritable(index: index, missing: "cx:numDim"))
            }
            if numDim.children(named: "cx:lvl").count > 1 {
                return .failure(.seriesNotWritable(index: index, missing: "single-level cx:numDim"))
            }
            if hasWorkbook,
               let numF = numDim.firstChild(named: "cx:f")?.textContent,
               !numF.isEmpty,
               !Self.isCanonicalSheet1Range(numF) {
                return .failure(.workbookLayoutNotRecognized(formula: numF))
            }
            resolvedTargets.append(dataEl)
        }

        // Also validate any unreferenced extra cx:data elements carrying cx:strDim
        // before mutating so fallback category dimensions never bypass preflight.
        for extra in datas where !usedTargets.contains(ObjectIdentifier(extra)) {
            if let id = extra[attribute: "id"], usedDataIds.contains(id) { continue }
            if let strDim = extra.firstChild(named: "cx:strDim") {
                if strDim.children(named: "cx:lvl").count > 1 {
                    return .failure(.categoryEncodingUnsupported(index: 0))
                }
                if hasWorkbook,
                   let strF = strDim.firstChild(named: "cx:f")?.textContent,
                   !strF.isEmpty,
                   !Self.isCanonicalSheet1Range(strF, columnRequirement: "A") {
                    return .failure(.workbookLayoutNotRecognized(formula: strF))
                }
            }
        }

        return .success(ReplacementPlan(
            seriesElements: sers,
            dataElements: datas,
            resolvedTargets: resolvedTargets,
            usedTargets: usedTargets,
            usedDataIds: usedDataIds,
            workbook: workbook
        ))
    }

    /// Check whether `newData` can replace this extended chart's data in place
    /// without breaking its structure or embedded workbook layout.
    /// Returns `nil` when the replacement fits.
    public func replacementProblem(for newData: ChartData) -> Chart.ReplacementProblem? {
        switch preflightReplacement(newData) {
        case .success:
            return nil
        case .failure(let problem):
            return problem
        }
    }

    /// Replace data in place across `cx:chartData` and the embedded workbook.
    public func replaceData(_ newData: ChartData) throws {
        try newData.requireFiniteValues()
        let plan = try preflightReplacement(newData).get()
        let sers = plan.seriesElements
        let datas = plan.dataElements
        let resolvedTargets = plan.resolvedTargets
        let usedTargets = plan.usedTargets
        let usedDataIds = plan.usedDataIds
        let workbook = plan.workbook
        let hasWorkbook = workbook != nil

        // Build the replacement workbook bytes BEFORE mutating the XML DOM so a
        // workbook generation error (e.g. >255 series) never leaves partial edits.
        let newWorkbookBytes = try workbook != nil ? ChartWorkbook.make(data: newData) : nil

        let lastRow = newData.categories.count + 1
        // Remove unreferenced duplicate-id cx:data shadows so stale copies never linger.
        if let chartDataEl = root?.firstChild(named: "cx:chartData") {
            for extra in datas where !usedTargets.contains(ObjectIdentifier(extra)) {
                if let id = extra[attribute: "id"], usedDataIds.contains(id) {
                    chartDataEl.removeChild(extra)
                } else if let strDim = extra.firstChild(named: "cx:strDim") {
                    if let f = strDim.firstChild(named: "cx:f"), !f.textContent.isEmpty,
                       hasWorkbook || Self.isCanonicalSheet1Range(f.textContent, columnRequirement: "A") {
                        f.children = [.text("Sheet1!$A$2:$A$\(lastRow)")]
                    }
                    Self.writeStringDimension(newData.categories, into: strDim)
                }
            }
        }
        for (index, ser) in sers.enumerated() {
            let entry = newData.series[index]
            let col = seriesColumn(index)
            if let tx = ser.firstChild(named: "cx:tx") {
                tx.removeChildren(named: "cx:rich")
                tx.removeChildren(named: "a:rich")
                let txData = tx.getOrAddChild("cx:txData")
                if let f = txData.firstChild(named: "cx:f"), !f.textContent.isEmpty,
                   hasWorkbook || Self.isCanonicalSheet1HeaderCell(f.textContent) {
                    f.children = [.text("Sheet1!$\(col)$1")]
                }
                let v = txData.getOrAddChild("cx:v")
                v.children = [.text(entry.name)]
            }
            let dataEl = resolvedTargets[index]
            if let strDim = dataEl.firstChild(named: "cx:strDim") {
                if let f = strDim.firstChild(named: "cx:f"), !f.textContent.isEmpty,
                   hasWorkbook || Self.isCanonicalSheet1Range(f.textContent, columnRequirement: "A") {
                    f.children = [.text("Sheet1!$A$2:$A$\(lastRow)")]
                }
                Self.writeStringDimension(newData.categories, into: strDim)
            }
            if let numDim = dataEl.firstChild(named: "cx:numDim") {
                if let f = numDim.firstChild(named: "cx:f"), !f.textContent.isEmpty,
                   hasWorkbook || Self.isCanonicalSheet1Range(f.textContent) {
                    f.children = [.text("Sheet1!$\(col)$2:$\(col)$\(lastRow)")]
                }
                Self.writeNumberDimension(entry.values, into: numDim)
            }
            if let layoutPr = ser.firstChild(named: "cx:layoutPr"),
               let subtotals = layoutPr.firstChild(named: "cx:subtotals") {
                let validCount = newData.categories.count
                for idxNode in subtotals.children(named: "cx:idx") {
                    guard let idxVal = idxNode[attribute: "val"].flatMap(Int.init),
                          idxVal >= 0, idxVal < validCount else {
                        subtotals.removeChild(idxNode)
                        continue
                    }
                }
                if subtotals.children(named: "cx:idx").isEmpty {
                    layoutPr.removeChild(subtotals)
                    if layoutPr.childElements.isEmpty {
                        ser.removeChild(layoutPr)
                    }
                }
            }
        }
        part.markDirty()
        if let workbook, let newWorkbookBytes {
            workbook.replaceBlob(newWorkbookBytes)
        }
    }

    private static let pointLimit = 100_000

    private static func readStringDimension(_ dim: XML.Element, limit: Int) -> [String] {
        guard let lvl = dim.firstChild(named: "cx:lvl") else { return [] }
        return readPoints(in: lvl, limit: limit).map { $0 ?? "" }
    }

    private static func readNumberDimension(_ dim: XML.Element, limit: Int) -> [Double?] {
        guard let lvl = dim.firstChild(named: "cx:lvl") else { return [] }
        return readPoints(in: lvl, limit: limit).map { raw in
            guard let value = raw.flatMap(Double.init), value.isFinite else { return nil }
            return value
        }
    }

    private static func readPoints(in lvl: XML.Element, limit: Int) -> [String?] {
        let count: Int
        if let declared = lvl[attribute: "ptCount"].flatMap(Int.init) {
            count = declared
        } else {
            var highest = -1
            for case let .element(pt) in lvl.children where pt.name == "cx:pt" {
                if let index = pt[attribute: "idx"].flatMap(Int.init) { highest = max(highest, index) }
            }
            guard highest < pointLimit else { return [] }
            count = highest + 1
        }
        // Validate the complete source before bounding storage by point index.
        // Later XML children may supply or replace an earlier slot.
        guard count > 0, count <= pointLimit, limit > 0 else { return [] }
        var values = [String?](repeating: nil, count: min(count, limit))
        for case let .element(pt) in lvl.children where pt.name == "cx:pt" {
            guard let idx = pt[attribute: "idx"].flatMap(Int.init),
                  values.indices.contains(idx) else { continue }
            values[idx] = pt.firstChild(named: "cx:v")?.textContent ?? pt.textContent
        }
        return values
    }

    private static func writeStringDimension(_ strings: [String], into dim: XML.Element) {
        let lvl = dim.getOrAddChild("cx:lvl")
        lvl[attribute: "ptCount"] = String(strings.count)
        lvl.removeChildren(named: "cx:pt")
        for (idx, text) in strings.enumerated() {
            lvl.appendElement(XML.Element("cx:pt", attributes: [("idx", String(idx))], children: [.text(text)]))
        }
    }

    private static func writeNumberDimension(_ numbers: [Double?], into dim: XML.Element) {
        let lvl = dim.getOrAddChild("cx:lvl")
        lvl[attribute: "ptCount"] = String(numbers.count)
        lvl.removeChildren(named: "cx:pt")
        for (idx, value) in numbers.enumerated() {
            guard let value else { continue }
            lvl.appendElement(XML.Element("cx:pt", attributes: [("idx", String(idx))], children: [.text(chartNumber(value))]))
        }
    }

    static func makeChartSpaceXML(
        kind: ExtendedChartKind,
        data: ChartData,
        colors: [Color]?,
        title: String?,
        subtotals: [Int]
    ) -> Data {
        let root = XML.Element("cx:chartSpace", attributes: [
            ("xmlns:cx", namespace),
            ("xmlns:a", "http://schemas.openxmlformats.org/drawingml/2006/main"),
            ("xmlns:r", "http://schemas.openxmlformats.org/officeDocument/2006/relationships"),
        ])

        let chartData = XML.Element("cx:chartData")
        chartData.appendElement(XML.Element("cx:externalData", attributes: [("r:id", "rId1")]))

        let lastRow = data.categories.count + 1
        for (seriesIndex, series) in data.series.enumerated() {
            let col = seriesColumn(seriesIndex)
            let dataEl = XML.Element("cx:data", attributes: [("id", String(seriesIndex))])

            let strDim = XML.Element("cx:strDim", attributes: [("type", "cat")])
            strDim.appendElement(XML.Element("cx:f", children: [.text("Sheet1!$A$2:$A$\(lastRow)")]))
            let strLvl = XML.Element("cx:lvl", attributes: [("ptCount", String(data.categories.count))])
            for (idx, cat) in data.categories.enumerated() {
                strLvl.appendElement(XML.Element("cx:pt", attributes: [("idx", String(idx))], children: [.text(cat)]))
            }
            strDim.appendElement(strLvl)
            dataEl.appendElement(strDim)

            let numDimType = (kind == .treemap || kind == .sunburst) ? "size" : "val"
            let numDim = XML.Element("cx:numDim", attributes: [("type", numDimType)])
            numDim.appendElement(XML.Element("cx:f", children: [.text("Sheet1!$\(col)$2:$\(col)$\(lastRow)")]))
            let numLvl = XML.Element("cx:lvl", attributes: [("ptCount", String(series.values.count))])
            for (idx, val) in series.values.enumerated() {
                guard let val else { continue }
                numLvl.appendElement(XML.Element("cx:pt", attributes: [("idx", String(idx))], children: [.text(chartNumber(val))]))
            }
            numDim.appendElement(numLvl)
            dataEl.appendElement(numDim)

            chartData.appendElement(dataEl)
        }
        root.appendElement(chartData)

        let chart = XML.Element("cx:chart")
        if let title, !title.isEmpty {
            let titleEl = XML.Element("cx:title")
            let tx = XML.Element("cx:tx")
            let txData = XML.Element("cx:txData")
            txData.appendElement(XML.Element("cx:v", children: [.text(title)]))
            tx.appendElement(txData)
            titleEl.appendElement(tx)
            chart.appendElement(titleEl)
        }

        let plotArea = XML.Element("cx:plotArea")
        let region = XML.Element("cx:plotAreaRegion")
        let layout = kind == .histogram ? "clusteredColumn" : kind.rawValue
        for (seriesIndex, series) in data.series.enumerated() {
            let ser = XML.Element("cx:series", attributes: [("layoutId", layout)])
            let tx = XML.Element("cx:tx")
            let txData = XML.Element("cx:txData")
            txData.appendElement(XML.Element("cx:v", children: [.text(series.name)]))
            tx.appendElement(txData)
            ser.appendElement(tx)

            if let colors, !colors.isEmpty {
                let color = colors[seriesIndex % colors.count]
                let spPr = XML.Element("cx:spPr")
                let solid = XML.Element("a:solidFill")
                solid.appendElement(color.srgbElement())
                spPr.appendElement(solid)
                ser.appendElement(spPr)
            }

            ser.appendElement(XML.Element("cx:dataId", attributes: [("val", String(seriesIndex))]))
            if kind == .histogram {
                ser.appendElement(XML.Element("cx:layoutPr", children: [
                    .element(XML.Element("cx:binning", attributes: [("intervalClosed", "r")]))
                ]))
            } else if kind == .waterfall, !subtotals.isEmpty {
                let layoutPr = XML.Element("cx:layoutPr")
                let subs = XML.Element("cx:subtotals")
                for idx in subtotals {
                    subs.appendElement(XML.Element("cx:idx", attributes: [("val", String(idx))]))
                }
                layoutPr.appendElement(subs)
                ser.appendElement(layoutPr)
            }
            region.appendElement(ser)
        }
        plotArea.appendElement(region)
        chart.appendElement(plotArea)
        root.appendElement(chart)

        return XML.document(root)
    }
}

public extension GraphicFrame {
    /// The relationship id of an Office 2016+ extended chart (`cx:chart@r:id`), when present.
    var extendedChartRelationshipID: String? {
        graphicData?.firstChild(named: "cx:chart")?[attribute: "r:id"]
    }

    /// The package part of an Office 2016+ extended chart (`cx:chartSpace`), when present.
    var extendedChartPart: Part? {
        guard let rId = extendedChartRelationshipID,
              let rel = part.rels.relationship(withId: rId),
              !rel.isExternal,
              let package else { return nil }
        let uri = PackURI.resolve(target: rel.target, relativeTo: part.uri.baseURI)
        return try? package.part(at: uri)
    }

    /// The Office 2016+ extended chart (`cx:chartSpace`) hosted by this graphic frame, when present.
    var extendedChart: ExtendedChart? {
        guard let chartPart = extendedChartPart, let package else { return nil }
        return ExtendedChart(part: chartPart, package: package)
    }
}

public extension Slide {
    /// Every Office 2016+ extended chart (`cx:chartSpace`) on this slide, including
    /// charts inside groups and PowerPoint `mc:AlternateContent` wrappers.
    var extendedCharts: [ExtendedChart] {
        guard let spTree = try? part.dom()
            .firstChild(named: "p:cSld")?
            .firstChild(named: "p:spTree") else { return [] }
        var result: [ExtendedChart] = []
        Self.collectExtendedCharts(in: spTree, part: part, package: package, depth: 0, into: &result)
        return result
    }

    private static func collectExtendedCharts(
        in container: XML.Element,
        part: Part,
        package: OPCPackage,
        depth: Int,
        into result: inout [ExtendedChart]
    ) {
        guard depth < 64 else { return }
        for node in container.children {
            guard case .element(let child) = node else { continue }
            switch child.name {
            case "p:graphicFrame":
                if let chart = GraphicFrame(element: child, part: part, package: package).extendedChart {
                    result.append(chart)
                }
            case "p:grpSp":
                collectExtendedCharts(in: child, part: part, package: package, depth: depth + 1, into: &result)
            case "mc:AlternateContent":
                var matchedChoice = false
                for branchNode in child.children {
                    guard case .element(let branch) = branchNode, branch.name == "mc:Choice" else { continue }
                    let before = result.count
                    collectExtendedCharts(in: branch, part: part, package: package, depth: depth + 1, into: &result)
                    if result.count > before {
                        matchedChoice = true
                        break
                    }
                }
                if !matchedChoice, let fallback = child.firstChild(named: "mc:Fallback") {
                    collectExtendedCharts(in: fallback, part: part, package: package, depth: depth + 1, into: &result)
                }
            default:
                break
            }
        }
    }
}

public extension Presentation {
    /// Every Office 2016+ extended chart (`cx:chartSpace`) in the presentation.
    var extendedCharts: [ExtendedChart] {
        slides.flatMap(\.extendedCharts)
    }
}

/// PowerPoint requires both parts even for an otherwise unstyled ChartEx.
/// Share immutable bytes, not parts: each chart owns its editable styles.
private enum ExtendedChartStyle {
    static let styleRel = "http://schemas.microsoft.com/office/2011/relationships/chartStyle"
    static let colorsRel = "http://schemas.microsoft.com/office/2011/relationships/chartColorStyle"
    private static let namespaces: [(name: String, value: String)] = [
        ("xmlns:cs", "http://schemas.microsoft.com/office/drawing/2012/chartStyle"),
        ("xmlns:a", "http://schemas.openxmlformats.org/drawingml/2006/main")
    ]

    static let style: Data = {
        let root = XML.Element("cs:chartStyle", attributes: namespaces + [("id", "201")])
        // MS-ODRAWXML CT_ChartStyle is an ordered sequence, not a sparse map.
        for name in [
            "cs:axisTitle", "cs:categoryAxis", "cs:chartArea", "cs:dataLabel", "cs:dataLabelCallout",
            "cs:dataPoint", "cs:dataPoint3D", "cs:dataPointLine", "cs:dataPointMarker", "cs:dataPointWireframe",
            "cs:dataTable", "cs:downBar", "cs:dropLine", "cs:errorBar", "cs:floor", "cs:gridlineMajor",
            "cs:gridlineMinor", "cs:hiLoLine", "cs:leaderLine", "cs:legend", "cs:plotArea", "cs:plotArea3D",
            "cs:seriesAxis", "cs:seriesLine", "cs:title", "cs:trendline", "cs:trendlineLabel", "cs:upBar",
            "cs:valueAxis", "cs:wall"
        ] {
            let entry = XML.Element(name)
            let filled = ["cs:dataPoint", "cs:dataPoint3D", "cs:dataPointMarker"].contains(name)
            entry.appendElement(XML.Element("cs:lnRef", attributes: [("idx", "0")]))
            entry.appendElement(XML.Element("cs:fillRef", attributes: [("idx", filled ? "1" : "0")],
                children: [.element(XML.Element("cs:styleClr", attributes: [("val", "auto")]))]))
            entry.appendElement(XML.Element("cs:effectRef", attributes: [("idx", "0")]))
            entry.appendElement(XML.Element("cs:fontRef", attributes: [("idx", "minor")],
                children: [.element(XML.Element("a:schemeClr", attributes: [("val", "tx1")]))]))
            root.appendElement(entry)
        }
        return XML.document(root)
    }()

    static let colors: Data = {
        let root = XML.Element("cs:colorStyle", attributes: namespaces + [("meth", "cycle"), ("id", "10")])
        for index in 1...6 {
            root.appendElement(XML.Element("a:schemeClr", attributes: [("val", "accent\(index)")]))
        }
        root.appendElement(XML.Element("cs:variation"))
        return XML.document(root)
    }()
}

extension ShapeCollection {
    /// Add an Office 2016+ extended chart (`waterfall`, `funnel`, `treemap`, `sunburst`, `histogram`, `boxWhisker`).
    @discardableResult
    public func addExtendedChart(
        _ kind: ExtendedChartKind,
        data: ChartData,
        frame: Rect,
        colors: [Color]? = nil,
        title: String? = nil,
        subtotals: [Int] = []
    ) throws -> GraphicFrame {
        try data.requireFiniteValues()
        if kind == .waterfall {
            for idx in subtotals where idx < 0 || idx >= data.categories.count {
                throw RostrumError.packageInvalid(
                    "waterfall subtotal index \(idx) is out of range 0..<\(data.categories.count)")
            }
        }
        guard let package else {
            throw RostrumError.packageInvalid("this shape collection has no package attached")
        }

        let orphanStreams = Set(package.orphanRelationshipStreams.map { OPCPackage.asciiLowercased($0.name) })
        func occupied(_ uri: PackURI) -> Bool {
            package.hasEntryCaseInsensitive(uri) || orphanStreams.contains(OPCPackage.asciiLowercased(uri.relsURI.memberName))
        }
        var n = 1
        while occupied(PackURI("/ppt/charts/chartEx\(n).xml")) { n += 1 }
        let chartURI = PackURI("/ppt/charts/chartEx\(n).xml")
        var wbIndex = n
        while occupied(PackURI("/ppt/embeddings/Microsoft_Excel_Sheet\(wbIndex).xlsx")) { wbIndex += 1 }
        let workbookURI = PackURI("/ppt/embeddings/Microsoft_Excel_Sheet\(wbIndex).xlsx")
        var styleIndex = n
        while occupied(PackURI("/ppt/charts/style\(styleIndex).xml")) ||
              occupied(PackURI("/ppt/charts/colors\(styleIndex).xml")) { styleIndex += 1 }
        let styleURI = PackURI("/ppt/charts/style\(styleIndex).xml")
        let colorsURI = PackURI("/ppt/charts/colors\(styleIndex).xml")

        let chartBytes = ExtendedChart.makeChartSpaceXML(
            kind: kind, data: data, colors: colors, title: title, subtotals: subtotals)
        let workbookBytes = try ChartWorkbook.make(data: data)

        // Preflight slide DOM, shape ID, and target container before mutating the package.
        let id = try Slide.nextShapeID(of: part)
        let container = try mutableContainer()

        let chartPart = package.addPart(
            uri: chartURI, contentType: ContentType.extendedChart, blob: chartBytes)
        package.contentTypes.setDefault(extension: "xlsx", contentType: ContentType.xlsx)
        package.addPart(uri: workbookURI, contentType: ContentType.xlsx, blob: workbookBytes)
        package.contentTypes.removeOverride(partName: workbookURI)
        chartPart.rels.add(
            type: RelType.package,
            target: chartURI.relativeReference(to: workbookURI))
        package.addPart(uri: styleURI, contentType: "application/vnd.ms-office.chartstyle+xml", blob: ExtendedChartStyle.style)
        package.addPart(uri: colorsURI, contentType: "application/vnd.ms-office.chartcolorstyle+xml", blob: ExtendedChartStyle.colors)
        chartPart.rels.add(type: ExtendedChartStyle.styleRel, target: chartURI.relativeReference(to: styleURI))
        chartPart.rels.add(type: ExtendedChartStyle.colorsRel, target: chartURI.relativeReference(to: colorsURI))

        let rId = part.rels.add(
            type: RelType.extendedChart,
            target: part.uri.relativeReference(to: chartURI))

        let graphicFrame = XML.Element("p:graphicFrame")
        let nvPr = XML.Element("p:nvGraphicFramePr")
        nvPr.appendElement(XML.Element("p:cNvPr", attributes: [
            ("id", String(id)), ("name", "Chart \(id)"),
        ]))
        let cNv = XML.Element("p:cNvGraphicFramePr")
        cNv.appendElement(XML.Element("a:graphicFrameLocks", attributes: [("noGrp", "1")]))
        nvPr.appendElement(cNv)
        nvPr.appendElement(XML.Element("p:nvPr"))
        graphicFrame.appendElement(nvPr)

        let xfrm = XML.Element("p:xfrm")
        xfrm.appendElement(XML.Element("a:off", attributes: [
            ("x", String(frame.x.rawValue)), ("y", String(frame.y.rawValue)),
        ]))
        xfrm.appendElement(XML.Element("a:ext", attributes: [
            ("cx", String(frame.width.rawValue)), ("cy", String(frame.height.rawValue)),
        ]))
        graphicFrame.appendElement(xfrm)

        let graphic = XML.Element("a:graphic")
        let graphicData = XML.Element("a:graphicData", attributes: [
            ("uri", ExtendedChart.namespace),
        ])
        graphicData.appendElement(XML.Element("cx:chart", attributes: [
            ("xmlns:cx", ExtendedChart.namespace),
            ("xmlns:r", "http://schemas.openxmlformats.org/officeDocument/2006/relationships"),
            ("r:id", rId),
        ]))
        graphic.appendElement(graphicData)
        graphicFrame.appendElement(graphic)

        container.insertChild(graphicFrame, beforeAnyOf: ["p:extLst"])
        part.markDirty()
        return GraphicFrame(element: graphicFrame, part: part, package: package)
    }
}
