import Foundation

extension ContentType {
    public static let chart = "application/vnd.openxmlformats-officedocument.drawingml.chart+xml"
    public static let xlsx = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
}

extension RelType {
    public static let chart = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/chart"
    /// A fully-fledged OPC package embedded as a part (the chart workbook).
    public static let package = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/package"
}

extension ChartWorkbook {
    /// Install the workbook first: both chart formats refer to it as rId1.
    static func attach(_ bytes: Data, to chart: Part, in package: OPCPackage, startingAt number: Int) {
        var index = number
        var uri = PackURI("/ppt/embeddings/Microsoft_Excel_Sheet\(index).xlsx")
        while package.isPartNameReserved(uri) {
            index += 1
            uri = PackURI("/ppt/embeddings/Microsoft_Excel_Sheet\(index).xlsx")
        }
        let workbook = package.addPart(uri: uri, contentType: ContentType.xlsx, blob: bytes)
        package.registerContentType(for: workbook, preferredDefault: ContentType.xlsx)
        chart.rels.add(type: RelType.package, target: chart.uri.relativeReference(to: uri))
    }
}

extension ShapeCollection {
    /// Add a native chart. `colors` (optional) styles series — for pie/doughnut,
    /// the slices — with explicit brand colors; otherwise theme accents apply.
    /// `options` control the title, legend, data labels, and value axis.
    @discardableResult
    public func addChart(
        _ kind: ChartKind, data: ChartData, frame: Rect,
        colors: [Color]? = nil, options: ChartOptions = ChartOptions()
    ) throws -> Shape {
        try data.requireFiniteValues()
        try options.requireFiniteAxes()
        // The workbook first: it throws for data no chart can hold, such as no
        // series at all, which the chart XML below takes for granted.
        let workbook = try ChartWorkbook.make(data: data)
        return try embedChart(
            chart: ChartXML.chartSpace(kind: kind, data: data, colors: colors, options: options),
            workbook: workbook, frame: frame)
    }

    /// Add a combo chart: several plot groups sharing one category axis, with
    /// an optional secondary value axis on the right.
    ///
    /// Series are numbered globally in group order, which is also their column
    /// order in the embedded workbook — so a combo Rostrum wrote reads back
    /// through `chart.series` in the order it was described, and `replaceData`
    /// updates every group.
    ///
    /// - Throws: `ChartAuthoringProblem` when the combo cannot be expressed —
    ///   a group kind with no shared category axis, no primary group, or two
    ///   bar groups on one axis pair (PowerPoint would merge them into a single
    ///   cluster, drawing something other than what was asked for). Nothing is
    ///   written in that case.
    @discardableResult
    public func addComboChart(
        _ data: ComboChartData, frame: Rect, options: ChartOptions = ChartOptions()
    ) throws -> Shape {
        if let problem = data.authoringProblem() { throw problem }
        try data.requireCompleteGroups()
        try data.flattened.requireFiniteValues()
        try options.requireFiniteAxes()
        let workbook = try ChartWorkbook.make(data: data.flattened)
        return try embedChart(
            chart: ChartXML.comboChartSpace(data: data, options: options),
            workbook: workbook, frame: frame)
    }

    /// Add an XY scatter chart.
    @discardableResult
    public func addScatterChart(
        _ data: XYChartData, frame: Rect,
        colors: [Color]? = nil, options: ChartOptions = ChartOptions()
    ) throws -> Shape {
        try data.requireFiniteValues()
        try options.requireFiniteAxes()
        let workbook = try ChartWorkbook.makeXY(data: data)
        return try embedChart(
            chart: ChartXML.scatterChartSpace(data: data, colors: colors, options: options),
            workbook: workbook, frame: frame)
    }

    /// Add an XY chart whose third dimension controls bubble area or width
    /// according to `BubbleChartData.sizeMode`.
    @discardableResult
    public func addBubbleChart(
        _ data: BubbleChartData, frame: Rect,
        colors: [Color]? = nil, options: ChartOptions = ChartOptions()
    ) throws -> Shape {
        try data.requireFiniteValues()
        try options.requireFiniteAxes()
        let workbook = try ChartWorkbook.makeBubble(data: data)
        return try embedChart(
            chart: ChartXML.bubbleChartSpace(data: data, colors: colors, options: options),
            workbook: workbook, frame: frame)
    }

    /// Shared plumbing: register the chart part + embedded workbook and drop a
    /// graphic frame referencing them.
    private func embedChart(chart: Data, workbook: Data, frame: Rect) throws -> Shape {
        guard let package else {
            throw RostrumError.packageInvalid("this shape collection has no package attached")
        }

        // Preflight slide DOM, shape ID, and target container before mutating the package.
        let id = try Slide.nextShapeID(of: part)
        let container = try mutableContainer()

        // Package-wide numbering for chart and workbook parts.
        var n = 1
        while package.isPartNameReserved(PackURI("/ppt/charts/chart\(n).xml")) { n += 1 }
        let chartURI = PackURI("/ppt/charts/chart\(n).xml")

        let chartPart = package.addPart(
            uri: chartURI, contentType: ContentType.chart, blob: chart)
        ChartWorkbook.attach(workbook, to: chartPart, in: package, startingAt: n)

        // Slide-scope relationship for the graphicFrame's c:chart reference.
        let rId = part.rels.add(
            type: RelType.chart,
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
            ("uri", ChartXML.nsC),
        ])
        graphicData.appendElement(XML.Element("c:chart", attributes: [
            ("xmlns:c", ChartXML.nsC), ("r:id", rId),
        ]))
        graphic.appendElement(graphicData)
        graphicFrame.appendElement(graphic)

        container.insertChild(graphicFrame, beforeAnyOf: ["p:extLst"])
        part.markDirty()
        return Shape(element: graphicFrame, part: part)
    }
}
