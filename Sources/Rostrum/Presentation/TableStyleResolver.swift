import Foundation

/// Resolves style regions and explicit cell formatting without modifying XML.
/// Construct a fresh resolver for each operation so theme/style edits are live.
public struct TableStyleResolver {
    let table: Table
    let theme: Theme
    let grid: TableGridSnapshot
    let definition: XML.Element?
    let stylePart: Part?
    private let enabledFlags: Set<String>
    private let defaultsMissingCustomBorders: Bool

    public init(table: Table, theme: Theme) {
        self.table = table; self.theme = theme
        grid = TableGridSnapshot(table.tbl)
        let flags = table.tbl.firstChild(named: "a:tblPr")
        enabledFlags = Set(["rtl", "firstRow", "lastRow", "firstCol", "lastCol", "bandRow", "bandCol"].filter { name in
            flags.map { TableMergeTopology.flag($0, name) } ?? false
        })
        let found = Self.definition(for: table.tbl, package: table.package)
        definition = found.0.map { TableStyleXML.drawingView($0, root: found.1.flatMap { try? $0.dom() }) }; stylePart = found.1
        defaultsMissingCustomBorders = found.0 != nil
            && (found.1 != nil || flags?.firstChild(named: "a:tableStyle") != nil)
    }

    /// One live cell-fitting operation needs text regions and root cell attributes,
    /// not paint/border properties or a materialized array for every table cell.
    /// Identity lookup remains row-major and operation-local, including aliases.
    static func fittingStyle(for cell: XML.Element, in table: Table,
                             theme: Theme) -> (properties: XML.Element, text: XML.Element)? {
        let properties = table.tbl.firstChild(named: "a:tblPr")
        let flags = Set(["rtl", "firstRow", "lastRow", "firstCol", "lastCol", "bandRow", "bandCol"].filter { name in
            properties.map { TableMergeTopology.flag($0, name) } ?? false
        })
        let found = definition(for: table.tbl, package: table.package, fittingOnly: true)
        let definition = found.0.map { TableStyleXML.drawingView($0, root: found.1.flatMap { try? $0.dom() }) }
        var rowCount = 0
        var position: (row: Int, column: Int)?
        for node in table.tbl.children {
            guard case .element(let row) = node, row.name == "a:tr" else { continue }
            if position == nil {
                var column = 0
                for child in row.children {
                    guard case .element(let candidate) = child, candidate.name == "a:tc" else { continue }
                    if candidate === cell { position = (rowCount, column); break }
                    column += 1
                }
            }
            rowCount += 1
        }
        guard let position else { return nil }
        var columnCount = 0
        for node in table.tbl.firstChild(named: "a:tblGrid")?.children ?? [] {
            if case .element(let column) = node, column.name == "a:gridCol" { columnCount += 1 }
        }
        let text = XML.Element("a:defRPr")
        for name in regionNames(row: position.row, column: position.column,
                                rowCount: rowCount, columnCount: columnCount, flags: flags) {
            if let style = definition?.firstChild(named: "a:" + name)?.firstChild(named: "a:tcTxStyle") {
                mergeText(style, into: text, theme: theme)
            }
        }
        resolveColors(in: text, theme: theme)
        let direct = XML.Element("a:tcPr")
        // Match applyingCell's ordered overlay, including duplicate attributes.
        for attribute in cell.firstChild(named: "a:tcPr")?.attributes ?? [] {
            direct[attribute: attribute.name] = attribute.value
        }
        return (direct, text)
    }

    /// True when an inline, package-owned or recognized native style is resolved.
    public var hasStyleDefinition: Bool { definition != nil }

    public func fill(row: Int, column: Int) throws -> ReadFill? {
        _ = try grid.cell(row, column)
        return ReadFill(container: effective(row: row, column: column).properties)
    }

    public func border(_ edge: TableCellBorder, row: Int, column: Int) throws -> ReadLine? {
        _ = try grid.cell(row, column)
        return effective(row: row, column: column).properties.firstChild(named: edge.rawValue).map(ReadLine.init(element:))
    }

    func background() -> (properties: XML.Element, owner: Part) {
        let properties = XML.Element("a:tcPr")
        var owner = stylePart ?? table.part
        if let background = definition?.firstChild(named: "a:tblBg") {
            if let fill = background.firstChild(named: "a:fill")?.childElements.first {
                setFill(fill, on: properties)
            } else if let fill = referenceFill(background) {
                setFill(fill, on: properties); owner = theme.part
            }
        }
        if let direct = table.tbl.firstChild(named: "a:tblPr")?.childElements.first(where: { Fill.choiceNames.contains($0.name) }) {
            setFill(direct, on: properties); owner = table.part
        }
        resolveColors(in: properties)
        return (properties, owner)
    }

    /// Fill-only, operation-local selection for asset inventory. Reuse region
    /// winners without constructing borders, text or effective cell properties.
    struct ImageFillSession {
        struct Selection {
            let fill: XML.Element?
            let owner: Part
            let namespaces: [String: String]?
            init(fill: XML.Element?, owner: Part, namespaces: [String: String]? = nil) {
                self.fill = fill; self.owner = owner; self.namespaces = namespaces
            }
        }
        let resolver: TableStyleResolver
        private var selections: [Int: Selection] = [:]
        private let namespaces: [String: String]
        init(_ resolver: TableStyleResolver, namespaces: [String: String]) {
            self.resolver = resolver; self.namespaces = namespaces
        }

        mutating func selected(row: Int, column: Int) -> Selection {
            let rowScope = TableStyleXML.bindings(resolver.grid.rows[row], inheriting: namespaces)
            let cell = resolver.grid.cells[row][column]
            let cellScope = TableStyleXML.bindings(cell, inheriting: rowScope)
            if let properties = cell.childElements.first(where: { TableStyleXML.isDrawing($0, "tcPr", namespaces: cellScope) }) {
                let scope = TableStyleXML.bindings(properties, inheriting: cellScope)
                if let direct = properties.childElements.last(where: { child in
                    Fill.choiceNames.contains { TableStyleXML.isDrawing(child, String($0.dropFirst(2)), namespaces: scope) }
                }) {
                    return Selection(fill: direct, owner: resolver.table.part, namespaces: scope)
                }
            }
            func category(_ index: Int, _ count: Int) -> Int {
                (index == 0 ? 1 : 0) | (index == count - 1 ? 2 : 0)
                    | (index == 1 ? 4 : 0) | (index == count - 2 ? 8 : 0) | ((index & 1) << 4)
            }
            let key = category(row, resolver.grid.rows.count) | (category(column, resolver.grid.columns.count) << 5)
            if let previous = selections[key] { return previous }
            var chosen = Selection(fill: nil, owner: resolver.stylePart ?? resolver.table.part)
            for name in resolver.regionNames(row: row, column: column) {
                guard let style = resolver.definition?.firstChild(named: "a:" + name)?.firstChild(named: "a:tcStyle") else { continue }
                if let fill = style.firstChild(named: "a:fill")?.childElements.first {
                    chosen = Selection(fill: fill, owner: resolver.stylePart ?? resolver.table.part)
                } else if let selected = referenceFill(style) {
                    chosen = selected
                }
            }
            selections[key] = chosen
            return chosen
        }
        private func referenceFill(_ style: XML.Element) -> Selection? {
            guard let reference = style.firstChild(named: "a:fillRef"),
                  let index = reference[attribute: "idx"].flatMap(Int.init) else { return nil }
            if index == 0 || index == 1000 {
                return Selection(fill: nil, owner: resolver.theme.part)
            }
            guard let selected = OutlineImageFills.themeSelection(index: index, theme: resolver.theme) else { return nil }
            return Selection(fill: selected.element, owner: resolver.theme.part, namespaces: selected.namespaces)
        }
    }

    /// A bounded approximation of a table-background outer shadow. The source
    /// XML stays untouched; unsupported effect chains retain omission reports.
    struct BackgroundShadow {
        let color: Color
        let alpha: Double
        let blurRadius: Double
        let dx: Double
        let dy: Double
        let fromTheme: Bool
    }

    func backgroundShadow() -> BackgroundShadow? {
        guard let background = definition?.firstChild(named: "a:tblBg") else { return nil }
        let effect: XML.Element
        let fromTheme: Bool
        if let direct = background.firstChild(named: "a:effect") {
            effect = direct; fromTheme = false
        } else {
            guard let reference = background.firstChild(named: "a:effectRef"),
                  let index = reference[attribute: "idx"].flatMap(Int.init), index > 0,
                  let definitions = try? theme.part.dom().firstChild(named: "a:themeElements")?
                    .firstChild(named: "a:fmtScheme")?.firstChild(named: "a:effectStyleLst")?.childElements,
                  definitions.indices.contains(index - 1) else { return nil }
            effect = definitions[index - 1].deepCopy(); fromTheme = true
            replacePlaceholderColors(effect, reference: reference)
        }
        guard effect.childElements.count == 1,
              let list = effect.firstChild(named: "a:effectLst"), list.childElements.count == 1,
              let shadow = list.firstChild(named: "a:outerShdw") else { return nil }
        // Scaling, skew and multi-effect composition need independent geometry
        // evidence. With unit scale and zero skew the alignment origin cancels.
        let allowed: Set<String> = ["blurRad", "dist", "dir", "sx", "sy", "kx", "ky", "algn", "rotWithShape"]
        guard shadow.attributes.allSatisfy({ allowed.contains($0.name) || $0.name == "xmlns" || $0.name.hasPrefix("xmlns:") }),
              ["sx", "sy"].allSatisfy({ shadow[attribute: $0] == nil || ["100000", "100%"].contains(shadow[attribute: $0]!) }),
              ["kx", "ky"].allSatisfy({ shadow[attribute: $0] == nil || shadow[attribute: $0] == "0" }) else { return nil }
        func nonnegative(_ name: String) -> Int? {
            guard shadow[attribute: name] != nil else { return 0 }
            guard let value = shadow.coordinate(name), value >= 0 else { return nil }
            return value
        }
        guard let blur = nonnegative("blurRad"), let distance = nonnegative("dist"),
              let direction = shadow[attribute: "dir"] == nil ? 0 : shadow.boundedInt("dir", in: 0...21_599_999),
              let color = DrawingColor.resolve(in: shadow, theme: theme) else { return nil }
        let angle = Double(direction) / 60_000 * .pi / 180
        return BackgroundShadow(color: color.color, alpha: color.alpha, blurRadius: Double(blur),
            dx: cos(angle) * Double(distance), dy: sin(angle) * Double(distance), fromTheme: fromTheme)
    }

    struct Effective {
        let properties: XML.Element
        let text: XML.Element
        let fillOwner: Part
    }

    private func regionNames(row: Int, column: Int) -> [String] {
        Self.regionNames(row: row, column: column, rowCount: grid.rows.count,
                         columnCount: grid.columns.count, flags: enabledFlags)
    }

    private static func regionNames(row: Int, column: Int, rowCount: Int,
                                    columnCount: Int, flags: Set<String>) -> [String] {
        func enabled(_ flag: String) -> Bool { flags.contains(flag) }
        let lastRow = rowCount - 1, lastColumn = columnCount - 1
        let firstR = enabled("firstRow"), lastR = enabled("lastRow")
        let firstC = enabled("firstCol"), lastC = enabled("lastCol")
        var regions = ["wholeTbl"]
        // Banding excludes the explicitly styled first/last edge. Row regions
        // override column regions; edge regions then override banding.
        if enabled("bandCol"), !(firstC && column == 0), !(lastC && column == lastColumn) {
            regions.append((column - (firstC ? 1 : 0)) % 2 == 0 ? "band1V" : "band2V")
        }
        if enabled("bandRow"), !(firstR && row == 0), !(lastR && row == lastRow) {
            regions.append((row - (firstR ? 1 : 0)) % 2 == 0 ? "band1H" : "band2H")
        }
        if lastC && column == lastColumn { regions.append("lastCol") }
        if firstC && column == 0 { regions.append("firstCol") }
        if lastR && row == lastRow { regions.append("lastRow") }
        if lastR && lastC && row == lastRow && column == lastColumn { regions.append("seCell") }
        if lastR && firstC && row == lastRow && column == 0 { regions.append("swCell") }
        if firstR && row == 0 { regions.append("firstRow") }
        if firstR && lastC && row == 0 && column == lastColumn { regions.append("neCell") }
        if firstR && firstC && row == 0 && column == 0 { regions.append("nwCell") }
        return regions
    }

    /// A detached view of regions enabled for this grid, used by preview
    /// diagnostics. Edge and parity samples cover every region without a full
    /// cell traversal. Disabled regions remain preserved in the source style.
    func activeDefinition() -> XML.Element? {
        guard let definition else { return nil }
        let copy = definition.deepCopy()
        func samples(_ count: Int) -> [Int] {
            Array(Set([0, 1, 2, count - 2, count - 1].filter { $0 >= 0 && $0 < count })).sorted()
        }
        var active: Set<String> = ["a:tblBg"]
        for row in samples(grid.rows.count) {
            for column in samples(grid.columns.count) {
                active.formUnion(regionNames(row: row, column: column).map { "a:" + $0 })
            }
        }
        copy.children = copy.children.filter { child in
            guard case .element(let element) = child else { return true }
            return active.contains(element.name)
        }
        return copy
    }

    /// Diagnostic views retain the owning theme part for relationship lookup.
    /// The source style and its direct resources keep their own owner.
    func themeReferences(in active: XML.Element) -> [(root: XML.Element, path: String, backgroundEffect: Bool)] {
        guard let scheme = try? theme.part.dom().firstChild(named: "a:themeElements")?.firstChild(named: "a:fmtScheme") else { return [] }
        var result: [(XML.Element, String, Bool)] = []
        var pending = [active]
        while let node = pending.popLast() {
            pending.append(contentsOf: node.childElements.reversed())
            for (name, list) in [("a:fillRef", "a:fillStyleLst"), ("a:lnRef", "a:lnStyleLst"), ("a:effectRef", "a:effectStyleLst")] {
                guard let reference = node.firstChild(named: name),
                      let index = reference[attribute: "idx"].flatMap(Int.init), index > 0,
                      !(name == "a:fillRef" && index == 1000) else { continue }
                let actualList = name == "a:fillRef" && index >= 1001 ? "a:bgFillStyleLst" : list
                let offset = actualList == "a:bgFillStyleLst" ? index - 1001 : index - 1
                guard let definitions = scheme.firstChild(named: actualList)?.childElements,
                      definitions.indices.contains(offset) else { continue }
                let copy = definitions[offset].deepCopy()
                replacePlaceholderColors(copy, reference: reference)
                let occurrence = definitions.prefix(offset + 1).filter { $0.name == copy.name }.count
                result.append((copy, "/a:theme/a:themeElements/a:fmtScheme/\(actualList)/\(copy.name)[\(occurrence)]",
                    name == "a:effectRef" && node === active.firstChild(named: "a:tblBg")))
            }
        }
        return result
    }

    func effective(row: Int, column: Int) -> Effective {
        let base = styleProperties(row: row, column: column)
        let direct = (grid.cells.indices.contains(row) && grid.cells[row].indices.contains(column))
            ? grid.cells[row][column].firstChild(named: "a:tcPr") : nil
        return applyingCell(direct: direct, to: base)
    }

    private func styleProperties(row: Int, column: Int) -> Effective {
        let properties = XML.Element("a:tcPr"), text = XML.Element("a:defRPr")
        var fillOwner = stylePart ?? table.part
        var borderRanks: [String: Int] = [:]
        // An active but unresolved wrapper is not an absent declaration. Keep
        // its previous behavior rather than supplying an invented black edge.
        var declaredBorders = Set<String>()
        func rank(_ name: String) -> Int {
            switch name {
            case "wholeTbl": 0
            case "band1V", "band2V": 1
            case "band1H", "band2H": 2
            case "lastCol": 3
            case "firstCol": 4
            case "lastRow": 5
            case "seCell": 6
            case "swCell": 7
            case "firstRow": 8
            case "neCell": 9
            case "nwCell": 10
            default: 10
            }
        }
        func contains(_ name: String, row: Int, column: Int) -> Bool {
            grid.cells.indices.contains(row) && grid.cells[row].indices.contains(column)
                && regionNames(row: row, column: column).contains(name)
        }
        func wrapper(_ borders: XML.Element, region name: String,
                     row: Int, column: Int, edge: TableCellBorder) -> XML.Element? {
            let part: String
            switch edge {
            case .left: part = contains(name, row: row, column: column - 1) ? "insideV" : "left"
            case .right: part = contains(name, row: row, column: column + 1) ? "insideV" : "right"
            case .top: part = contains(name, row: row - 1, column: column) ? "insideH" : "top"
            case .bottom: part = contains(name, row: row + 1, column: column) ? "insideH" : "bottom"
            case .diagonalDown: part = "tl2br"
            case .diagonalUp: part = "tr2bl"
            }
            return borders.firstChild(named: "a:\(part)")
        }
        for name in regionNames(row: row, column: column) {
            guard let region = definition?.firstChild(named: "a:\(name)") else { continue }
            if let style = region.firstChild(named: "a:tcStyle") {
                if let fill = style.firstChild(named: "a:fill")?.childElements.first {
                    setFill(fill, on: properties); fillOwner = stylePart ?? table.part
                } else if let fill = referenceFill(style) {
                    setFill(fill, on: properties); fillOwner = theme.part
                }
                if let borders = style.firstChild(named: "a:tcBdr") {
                    for edge in TableCellBorder.allCases {
                        guard let wrapper = wrapper(borders, region: name, row: row, column: column, edge: edge) else { continue }
                        if defaultsMissingCustomBorders { declaredBorders.insert(edge.rawValue) }
                        guard let line = wrapper.firstChild(named: "a:ln") ?? referenceLine(wrapper) else { continue }
                        let copy = line.deepCopy(); copy.name = edge.rawValue
                        properties.removeChildren(named: edge.rawValue); properties.appendElement(copy)
                        borderRanks[edge.rawValue] = rank(name)
                    }
                }
            }
            if let tx = region.firstChild(named: "a:tcTxStyle") { mergeText(tx, into: text) }
        }
        // A style region owns both sides of its boundary. Office's native
        // lastRow/top separator therefore styles the preceding row's
        // bottom edge too. Propagate style-only values before the donor
        // cell's direct overlay; the neighboring direct edge is not used.
        for (neighborRow, neighborColumn, edge, opposite) in [
            (row - 1, column, TableCellBorder.top, TableCellBorder.bottom),
            (row + 1, column, .bottom, .top),
            (row, column - 1, .left, .right),
            (row, column + 1, .right, .left)
        ] where grid.cells.indices.contains(neighborRow)
            && grid.cells[neighborRow].indices.contains(neighborColumn) {
            for name in regionNames(row: neighborRow, column: neighborColumn) {
                guard rank(name) > (borderRanks[edge.rawValue] ?? -1),
                      let borders = definition?.firstChild(named: "a:\(name)")?
                        .firstChild(named: "a:tcStyle")?.firstChild(named: "a:tcBdr") else { continue }
                guard let wrapper = wrapper(borders, region: name, row: neighborRow, column: neighborColumn, edge: opposite) else { continue }
                if defaultsMissingCustomBorders { declaredBorders.insert(edge.rawValue) }
                guard let line = wrapper.firstChild(named: "a:ln") ?? referenceLine(wrapper) else { continue }
                let copy = line.deepCopy(); copy.name = edge.rawValue
                properties.removeChildren(named: edge.rawValue); properties.appendElement(copy)
                borderRanks[edge.rawValue] = rank(name)
            }
        }
        if defaultsMissingCustomBorders {
            // Native package/inline custom styles retain the black 1 pt grid
            // only where no applicable edge was declared. Present empty lines,
            // noFill and unresolved references must not acquire default paint.
            for edge in [TableCellBorder.left, .right, .top, .bottom]
                where !declaredBorders.contains(edge.rawValue)
                    && properties.firstChild(named: edge.rawValue) == nil {
                properties.appendElement(XML.Element(edge.rawValue, attributes: [("w", "12700")], children: [
                    .element(XML.Element("a:solidFill", children: [
                        .element(XML.Element("a:srgbClr", attributes: [("val", "000000")]))
                    ]))
                ]))
            }
        }
        return Effective(properties: properties, text: text, fillOwner: fillOwner)
    }

    private static let fillChoiceNameSet = Set(Fill.choiceNames)

    private static func hasChildElement(_ element: XML.Element) -> Bool {
        for child in element.children {
            if case .element = child { return true }
        }
        return false
    }

    private static func needsColorResolution(_ element: XML.Element, depth: Int = 0) -> Bool {
        if element.name == "a:srgbClr" {
            return hasChildElement(element)
        }
        if DrawingColor.colorElementSet.contains(element.name) {
            return true
        }
        guard depth < 8 else { return true }
        for child in element.children {
            if case .element(let sub) = child, needsColorResolution(sub, depth: depth + 1) {
                return true
            }
        }
        return false
    }

    private static func removeFillChildren(from element: XML.Element) {
        element.children.removeAll {
            if case .element(let child) = $0 { return fillChoiceNameSet.contains(child.name) }
            return false
        }
    }

    private func applyingCell(direct: XML.Element?, to base: Effective,
                              resolvedBase: Bool = false, readOnlyDirect: Bool = false) -> Effective {
        let properties = base.properties, text = base.text
        var fillOwner = base.fillOwner
        if let direct {
            for attribute in direct.attributes { properties[attribute: attribute.name] = attribute.value }
            for node in direct.children {
                guard case .element(let child) = node else { continue }
                let overlay: XML.Element
                if resolvedBase && readOnlyDirect && !Self.needsColorResolution(child) {
                    overlay = child
                } else {
                    let copy = child.deepCopy()
                    if resolvedBase { resolveColors(in: copy) }
                    overlay = copy
                }
                if Self.fillChoiceNameSet.contains(child.name) {
                    Self.removeFillChildren(from: properties)
                    properties.appendElement(overlay); fillOwner = table.part
                } else {
                    properties.removeChildren(named: child.name); properties.appendElement(overlay)
                }
            }
        }
        if !resolvedBase {
            resolveColors(in: properties)
            resolveColors(in: text)
        }
        return Effective(properties: properties, text: text, fillOwner: fillOwner)
    }

    /// Bulk fitting uses the same text projection as single-cell fitting, with
    /// one indexed grid and bounded region reuse. Paint and borders are irrelevant
    /// to text geometry and can be expensive to materialize on small tables.
    struct FittingSession {
        private struct Template {
            let text: XML.Element
            let bytes: Data
        }
        let grid: TableGridSnapshot
        private let theme: Theme
        private let definition: XML.Element?
        private let flags: Set<String>
        private var templates: [[String]: Template] = [:]
        private var remainingCost = 262_144

        init(table: Table, theme: Theme) {
            grid = TableGridSnapshot(table.tbl)
            self.theme = theme
            let properties = table.tbl.firstChild(named: "a:tblPr")
            flags = Set(["rtl", "firstRow", "lastRow", "firstCol", "lastCol", "bandRow", "bandCol"].filter { name in
                properties.map { TableMergeTopology.flag($0, name) } ?? false
            })
            let found = TableStyleResolver.definition(for: table.tbl, package: table.package, fittingOnly: true)
            definition = found.0.map { TableStyleXML.drawingView($0, root: found.1.flatMap { try? $0.dom() }) }
        }

        mutating func effective(row: Int, column: Int, styleRow: Int? = nil,
                                styleRowCount: Int? = nil) -> (properties: XML.Element, text: XML.Element, textBytes: Data) {
            let regions = TableStyleResolver.regionNames(row: styleRow ?? row, column: column,
                rowCount: styleRowCount ?? grid.rows.count, columnCount: grid.columns.count, flags: flags)
            let template: Template
            if let cached = templates[regions] { template = cached }
            else {
                let text = XML.Element("a:defRPr")
                for name in regions {
                    if let style = definition?.firstChild(named: "a:" + name)?.firstChild(named: "a:tcTxStyle") {
                        TableStyleResolver.mergeText(style, into: text, theme: theme)
                    }
                }
                TableStyleResolver.resolveColors(in: text, theme: theme)
                // These resolved nodes are immutable for this fitting operation.
                // Keep their exact bytes beside them rather than serializing the
                // same region style for every cell and pagination position.
                template = Template(text: text, bytes: Data(text.serialized().utf8))
                if templates.count < 64,
                   let cost = RenderSession.cost(of: [text], limit: remainingCost - template.bytes.count) {
                    templates[regions] = template; remainingCost -= cost + template.bytes.count
                }
            }
            let properties = XML.Element("a:tcPr")
            for attribute in grid.cells[row][column].firstChild(named: "a:tcPr")?.attributes ?? [] {
                properties[attribute: attribute.name] = attribute.value
            }
            return (properties, template.text, template.bytes)
        }
    }

    /// A single synchronous table render may reuse style-only templates. Public
    /// resolution remains uncached because callers can edit exposed XML/themes.
    /// Entries are read-only to the renderer and expire at the end of renderTable.
    struct RenderSession {
        private let resolver: TableStyleResolver
        private var templates: [Int: Effective] = [:]
        private var sharedBorders = Set<ObjectIdentifier>()
        private var remainingCost = 1_048_576

        init(_ resolver: TableStyleResolver) { self.resolver = resolver }

        /// Only admitted template descendants have the stable read-only lifetime
        /// needed by the renderer's decoded-paint reuse. Direct overlays bypass it.
        func ownsSharedBorder(_ line: XML.Element) -> Bool {
            sharedBorders.contains(ObjectIdentifier(line))
        }

        mutating func effective(row: Int, column: Int) -> Effective {
            // Region membership and whole-table edge selection depend only on
            // first/last/adjacent position and parity: at most 6 x 6 variants, regardless
            // of table size. Flags, theme and style are constant in this session.
            func category(_ index: Int, _ count: Int) -> Int {
                (index == 0 ? 1 : 0) | (index == count - 1 ? 2 : 0)
                    | (index == 1 ? 4 : 0) | (index == count - 2 ? 8 : 0) | ((index & 1) << 4)
            }
            let key = category(row, resolver.grid.rows.count) | (category(column, resolver.grid.columns.count) << 5)
            let base: Effective
            if let cached = templates[key] { base = cached }
            else {
                base = resolver.styleProperties(row: row, column: column)
                resolver.resolveColors(in: base.properties)
                resolver.resolveColors(in: base.text)
                // Bound estimated retained nodes/strings as well as the variant count.
                // A large custom style still renders normally without caching.
                let borders = TableCellBorder.allCases.compactMap { base.properties.firstChild(named: $0.rawValue) }
                // Reserve an estimated 512 bytes per border for identity sets,
                // retained decoded entries and their bounded CSS/pattern strings.
                // At most 36 templates x 6 borders can be admitted per render.
                let paintCost = borders.count * 512
                if let cost = Self.cost(of: [base.properties, base.text], limit: remainingCost - paintCost) {
                    templates[key] = base; remainingCost -= cost + paintCost
                    for border in borders { sharedBorders.insert(ObjectIdentifier(border)) }
                }
            }
            if let direct = resolver.grid.cells[row][column].firstChild(named: "a:tcPr"),
               !direct.attributes.isEmpty || TableStyleResolver.hasChildElement(direct) {
                // Overlay only replaces root attributes/children. Direct children
                // without theme/transform colors are reused read-only; others are
                // copied and resolved separately so cached/DOM subtrees stay intact.
                return resolver.applyingCell(direct: direct,
                    to: Effective(properties: XML.Element(base.properties.name,
                        attributes: base.properties.attributes, children: base.properties.children),
                        text: base.text, fillOwner: base.fillOwner),
                    resolvedBase: true, readOnlyDirect: true)
            }
            return base
        }

        fileprivate static func cost(of roots: [XML.Element], limit: Int) -> Int? {
            var pending = roots, total = 0
            while let node = pending.popLast() {
                total += 128 + node.name.utf8.count
                for attribute in node.attributes { total += 64 + attribute.name.utf8.count + attribute.value.utf8.count }
                // Serialized non-element content is uncommon in style templates;
                // count it too without constructing a second full XML string.
                for child in node.children {
                    total += 32
                    switch child {
                    case .element(let element): pending.append(element)
                    case .text(let value), .comment(let value): total += value.utf8.count
                    case .processingInstruction(let target, let data): total += 64 + target.utf8.count + (data?.utf8.count ?? 0)
                    }
                }
                if total > limit { return nil }
            }
            return total
        }
    }

    private func setFill(_ fill: XML.Element, on properties: XML.Element) {
        Self.removeFillChildren(from: properties)
        properties.appendElement(fill.deepCopy())
    }

    private func mergeText(_ source: XML.Element, into target: XML.Element) {
        Self.mergeText(source, into: target, theme: theme)
    }

    private static func firstColorChild(in element: XML.Element) -> XML.Element? {
        for child in element.children {
            if case .element(let node) = child, DrawingColor.colorElementSet.contains(node.name) {
                return node
            }
        }
        return nil
    }

    private static func mergeText(_ source: XML.Element, into target: XML.Element, theme: Theme) {
        for name in ["b", "i"] {
            if let value = source[attribute: name], value != "def" { target[attribute: name] = value == "on" ? "1" : value == "off" ? "0" : value }
        }
        let font = source.firstChild(named: "a:font")
        let fontRef = font == nil ? source.firstChild(named: "a:fontRef") : nil
        if let color = firstColorChild(in: source) ?? fontRef.flatMap(firstColorChild(in:)) {
            let fill = XML.Element("a:solidFill", children: [.element(color.deepCopy())])
            target.removeChildren(named: "a:solidFill"); target.appendElement(fill)
        }
        if let font {
            for child in font.childElements { target.removeChildren(named: child.name); target.appendElement(child.deepCopy()) }
        } else if let fontRef, let index = fontRef[attribute: "idx"] {
            let name: String?
            switch index {
            case "major": name = theme.majorFont
            case "minor": name = theme.minorFont
            default: name = nil
            }
            if let name { target.removeChildren(named: "a:latin"); target.appendElement(XML.Element("a:latin", attributes: [("typeface", name)])) }
        }
    }

    private func referenceFill(_ style: XML.Element) -> XML.Element? {
        guard let reference = style.firstChild(named: "a:fillRef"),
              let index = reference[attribute: "idx"].flatMap(Int.init) else { return nil }
        if index == 0 || index == 1000 { return XML.Element("a:noFill") }
        guard index > 0,
              let scheme = try? theme.part.dom().firstChild(named: "a:themeElements")?.firstChild(named: "a:fmtScheme") else { return nil }
        let fills = scheme.firstChild(named: index >= 1001 ? "a:bgFillStyleLst" : "a:fillStyleLst")?.childElements ?? []
        let offset = index >= 1001 ? index - 1001 : index - 1
        guard fills.indices.contains(offset) else { return nil }
        let copy = fills[offset].deepCopy(); replacePlaceholderColors(copy, reference: reference)
        return copy
    }

    private func referenceLine(_ wrapper: XML.Element) -> XML.Element? {
        guard let reference = wrapper.firstChild(named: "a:lnRef"),
              let index = reference[attribute: "idx"].flatMap(Int.init) else { return nil }
        if index == 0 {
            return XML.Element("a:ln", children: [.element(XML.Element("a:noFill"))])
        }
        guard index > 0,
              let scheme = try? theme.part.dom().firstChild(named: "a:themeElements")?.firstChild(named: "a:fmtScheme") else { return nil }
        let lines = scheme.firstChild(named: "a:lnStyleLst")?.childElements ?? []
        guard lines.indices.contains(index - 1) else { return nil }
        let copy = lines[index - 1].deepCopy(); replacePlaceholderColors(copy, reference: reference)
        return copy
    }

    private func replacePlaceholderColors(_ root: XML.Element, reference: XML.Element) {
        guard let color = reference.childElements.first(where: { $0.name.hasSuffix("Clr") }) else { return }
        var stack = [root]
        while let node = stack.popLast() {
            if node.name == "a:schemeClr", node[attribute: "val"] == "phClr" {
                let transforms = node.children
                node.name = color.name; node.attributes = color.attributes
                node.children = color.deepCopy().children + transforms
            }
            for child in node.children {
                if case .element(let element) = child { stack.append(element) }
            }
        }
    }

    private func resolveColors(in root: XML.Element) {
        Self.resolveColors(in: root, theme: theme)
    }

    private static func resolveColors(in root: XML.Element, theme: Theme) {
        var stack = [root]
        while let node = stack.popLast() {
            if node.name == "a:srgbClr", !hasChildElement(node) { continue }
            guard DrawingColor.colorElementSet.contains(node.name) else {
                for child in node.children {
                    if case .element(let element) = child { stack.append(element) }
                }
                continue
            }
            let result = DrawingColor.resolve(colorNode: node, theme: theme)
            if let resolved = result?.color {
                node.name = "a:srgbClr"; node.attributes = [("val", resolved.hex)]
                node.children = node.children.filter { if case .element = $0 { return false }; return true }
                if let alpha = result?.alpha, alpha < 1 {
                    node.appendElement(XML.Element("a:alpha", attributes: [("val", String(Int((alpha * 100_000).rounded())))]))
                }
            } else {
                for child in node.children {
                    if case .element(let element) = child { stack.append(element) }
                }
            }
        }
    }

    static func definition(for table: XML.Element, package: OPCPackage?,
                           fittingOnly: Bool = false) -> (XML.Element?, Part?) {
        let properties = table.firstChild(named: "a:tblPr")
        if let inline = properties?.firstChild(named: "a:tableStyle") { return (inline, nil) }
        // tblStyleLst@def is an insertion preference, not an applied style.
        // Native absent-ID tables use the transparent grid, before direct cells.
        guard let desired = properties?.firstChild(named: "a:tableStyleId")?.textContent else {
            let plain = BuiltInTableStyle.noStyleTableGrid
            return (fittingOnly ? plain.textDefinition() : plain.definition(), nil)
        }
        if let package, let presentation = try? package.mainDocumentPart(),
           let styles = try? presentation.related(by: RelType.tableStyles, in: package), let root = try? styles.dom() {
            if let definition = TableStyleXML.definitions(in: root).first(where: { $0[attribute: "styleId"]?.lowercased() == desired.lowercased() }) { return (definition, styles) }
        }
        if let package {
            for part in package.parts.values.sorted(by: { $0.uri.value < $1.uri.value }) where part.contentType == ContentType.tableStyles {
                if let root = try? part.dom(), let definition = TableStyleXML.definitions(in: root).first(where: { $0[attribute: "styleId"]?.lowercased() == desired.lowercased() }) { return (definition, part) }
            }
        }
        let builtIn = BuiltInTableStyle(id: desired)
        return (fittingOnly ? builtIn?.textDefinition() : builtIn?.definition(), nil)
    }
}
