import Foundation

public extension Presentation {
    /// Compile the selected design's shared typography/background into the
    /// native master. Palette and font scheme are written by applyDesign.
    func compileThemeMaster() throws {
        guard let master = slideMasters.first else { return }
        let s = style
        let dom = try master.part.dom()
        let common = try Slide.cSld(of: master.part)
        common[attribute: "name"] = appliedDesign?.name ?? "Lectern Theme"
        let bg = common.getOrAddChild("p:bg", beforeAnyOf: ["p:spTree"])
        let properties = XML.Element("p:bgPr")
        properties.appendElement(s.background.srgbElement().wrapped(in: "a:solidFill"))
        properties.appendElement(XML.Element("a:effectLst"))
        bg.replaceChildElements(with: [properties])
        let styles = dom.getOrAddChild("p:txStyles", beforeAnyOf: ["p:extLst"])
        let buckets: [(name: String, role: TypeRole, beforeAnyOf: [String])] = [
            ("p:titleStyle", .title, ["p:bodyStyle", "p:otherStyle", "p:extLst"]),
            ("p:bodyStyle", .body, ["p:otherStyle", "p:extLst"]),
            ("p:otherStyle", .caption, ["p:extLst"]),
        ]
        for bucket in buckets {
            let role = bucket.role
            let target = styles.getOrAddChild(bucket.name, beforeAnyOf: bucket.beforeAnyOf)
            target.children = []
            for level in 1...9 {
                let paragraph = XML.Element("a:p")
                let p = Paragraph(p: paragraph, part: master.part)
                p.addRun(""); p.apply(s.type(role))
                if role == .body { p.setBullet(); p.setIndentation(left: .points(20 * Double(level)), hanging: .points(15)) }
                else { p.setNoBullet() }
                let source = paragraph.firstChild(named: "a:pPr")!
                let properties = XML.Element("a:lvl\(level)pPr", attributes: source.attributes,
                                             children: source.childElements.map { .element($0.deepCopy()) })
                let run = paragraph.firstChild(named: "a:r")!.firstChild(named: "a:rPr")!
                let defaults = XML.Element("a:defRPr", attributes: run.attributes,
                                           children: run.childElements.map { .element($0.deepCopy()) })
                defaults.firstChild(named: "a:latin")?[attribute: "typeface"] = role == .title ? "+mj-lt" : "+mn-lt"
                properties.removeChildren(named: "a:defRPr")
                properties.insertChild(defaults, beforeAnyOf: ["a:extLst"])
                target.appendElement(properties)
            }
        }
        master.part.markDirty()
    }

    /// Publish an authored composition as a real subordinate PowerPoint layout.
    /// Text content stays on the slide; geometry, body defaults and uniform run
    /// formatting move to the layout. This is explicit authoring, never performed
    /// while opening or saving an existing document.
    @discardableResult
    func publishLayout(of slide: Slide, named name: String) throws -> SlideLayout {
        try publishLayout(of: slide, named: name, title: nil)
    }

    /// Publish a layout, and name a slide that has no title.
    ///
    /// - Parameter title: the text that names the slide, such as its quote. It
    ///   becomes the title in PowerPoint's outline and slide navigator and for
    ///   screen readers. Formatting it leaves open stays that of the master's
    ///   body text. A slide that has a title keeps it.
    @discardableResult
    func publishLayout(of slide: Slide, named name: String, title: Shape?) throws -> SlideLayout {
        guard slide.package === package, let master = slide.master else {
            throw RostrumError.packageInvalid("The slide must belong to this deck and have a master.")
        }
        // Preflight all throwing DOM reads and global ID allocation before
        // mutating the package, master relationships, or slide XML.
        let masterDOM = try master.part.dom()
        let presentationDOM = try presentationPart.dom()
        let slideCSld = try slide.cSld()
        let slideSpTree = try slide.spTree()
        var used = Set<UInt32>(
            (presentationDOM.firstChild(named: "p:sldMasterIdLst")?.childElements ?? [])
                .compactMap { UInt32($0[attribute: "id"] ?? "") }
        )
        for existingMaster in slideMasters {
            let dom = existingMaster.part === master.part ? masterDOM : (try? existingMaster.part.dom())
            for child in dom?.firstChild(named: "p:sldLayoutIdLst")?.childElements ?? [] {
                if let existingID = UInt32(child[attribute: "id"] ?? "") {
                    used.insert(existingID)
                }
            }
        }
        var id: UInt32 = 2_147_483_649
        while used.contains(id), id < UInt32.max { id += 1 }
        guard !used.contains(id) else { throw RostrumError.packageInvalid("No layout IDs available.") }

        var number = 1
        while package.hasEntryCaseInsensitive(PackURI("/ppt/slideLayouts/slideLayout\(number).xml")) { number += 1 }
        let uri = PackURI("/ppt/slideLayouts/slideLayout\(number).xml")
        let layoutPart = package.addPart(uri: uri, contentType: ContentType.slideLayout,
                                        blob: Data(MinimalTemplate.slideLayoutXML.utf8))
        let layoutDOM = try layoutPart.dom()
        layoutDOM[attribute: "type"] = slide.layout?.type ?? "cust"
        let common = try Slide.cSld(of: layoutPart)
        common[attribute: "name"] = name
        let tree = try Slide.spTree(of: layoutPart)
        func hasRelationship(_ element: XML.Element) -> Bool {
            element.attributes.contains { $0.name.hasPrefix("r:") }
                || element.childElements.contains(where: hasRelationship)
        }
        func normalizePlaceholderPrototype(_ element: XML.Element) {
            guard let nvSpPr = element.firstChild(named: "p:nvSpPr") else { return }
            let cNvSpPr = nvSpPr.getOrAddChild("p:cNvSpPr", beforeAnyOf: ["p:nvPr"])
            cNvSpPr[attribute: "txBox"] = nil
            if let locks = cNvSpPr.firstChild(named: "a:spLocks") {
                locks[attribute: "noGrp"] = "1"
            } else {
                cNvSpPr.insertChild(XML.Element("a:spLocks", attributes: [("noGrp", "1")]), beforeAnyOf: ["a:extLst"])
            }
        }
        if let background = slideCSld.firstChild(named: "p:bg"),
           background.firstChild(named: "p:bgPr")?.firstChild(named: "a:blipFill") == nil,
           !hasRelationship(background) {
            common.children.insert(.element(background.deepCopy()), at: 0)
            slideCSld.removeChild(background)
        }
        var index = 1
        var assignedTitle = false
        func isTitlePlaceholder(_ shape: Shape) -> Bool { ["title", "ctrTitle"].contains(shape.placeholder?.type ?? "") }
        let namesake = slide.shapes.all.contains(where: isTitlePlaceholder) ? nil : title?.element
        for shape in slide.shapes.all {
            if [.picture, .chart, .table, .diagram].contains(shape.kind) {
                // Native objects remain on the slide, with an empty insertion
                // placeholder in the layout for PowerPoint's New Slide command.
                let phType = shape.kind == .picture ? "pic" : (shape.kind == .chart ? "chart" : (shape.kind == .table ? "tbl" : "dgm"))
                let resolvedFrame = slide.effectiveFrame(of: shape) ?? shape.frame
                let prototype = try ShapeCollection(part: layoutPart, package: package).addTextBox(resolvedFrame)
                prototype.markAsPlaceholder(type: phType, idx: index)
                normalizePlaceholderPrototype(prototype.element)
                shape.markAsPlaceholder(type: phType, idx: index)
                index += 1
                continue
            }
            guard shape.kind == .autoShape else { continue }
            if shape.textFrame?.text.isEmpty != false {
                // Decorations without resource relationships are reusable layout
                // furniture. Resource-bearing artwork stays on its original slide.
                if !hasRelationship(shape.element) {
                    tree.appendElement(shape.element.deepCopy())
                    slideSpTree.removeChild(shape.element)
                }
                continue
            }
            guard let tx = shape.element.firstChild(named: "p:txBody"),
                  !tx.children(named: "a:p").isEmpty,
                  shape.textFrame?.text.isEmpty == false,
                  tx.children(named: "a:p").allSatisfy({ $0.children(named: "a:fld").isEmpty }) else { continue }
            let isTitle = (isTitlePlaceholder(shape) || shape.element === namesake) && !assignedTitle
            let slot: Int
            if isTitle {
                assignedTitle = true
                slot = 0
            } else {
                slot = index
                index += 1
            }
            let inheritedFrame = shape.explicitFrame == nil ? slide.effectiveFrame(of: shape) : nil
            shape.markAsPlaceholder(type: isTitle ? "title" : "body", idx: slot)
            let prototype = shape.element.deepCopy()
            normalizePlaceholderPrototype(prototype)
            if let prototypeCNvPr = prototype.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:cNvPr") {
                prototypeCNvPr[attribute: "name"] = isTitle ? "Title" : "Content \(slot)"
                prototypeCNvPr.removeChildren(named: "a:hlinkClick")
                prototypeCNvPr.removeChildren(named: "a:hlinkHover")
                prototypeCNvPr.removeChildren(named: "a:hlinkMouseOver")
            }
            if let prototypeNvPr = prototype.firstChild(named: "p:nvSpPr")?.firstChild(named: "p:nvPr") {
                prototypeNvPr.children.removeAll { node in
                    if case .element(let child) = node { return hasRelationship(child) }
                    return false
                }
            }
            if let prototypeSpPr = prototype.firstChild(named: "p:spPr") {
                prototypeSpPr.removeChildren(named: "a:blipFill")
                prototypeSpPr.firstChild(named: "a:ln")?.removeChildren(named: "a:blipFill")
                prototypeSpPr.children.removeAll { node in
                    if case .element(let child) = node { return hasRelationship(child) }
                    return false
                }
            }
            if let inheritedFrame {
                let prototypeSpPr = prototype.getOrAddChild("p:spPr", beforeAnyOf: ["p:style", "p:txBody", "p:extLst"])
                prototypeSpPr.removeChildren(named: "a:xfrm")
                let xfrm = XML.Element("a:xfrm", children: [
                    .element(XML.Element("a:off", attributes: [
                        ("x", String(inheritedFrame.x.rawValue)),
                        ("y", String(inheritedFrame.y.rawValue)),
                    ])),
                    .element(XML.Element("a:ext", attributes: [
                        ("cx", String(Swift.max(0, inheritedFrame.width.rawValue))),
                        ("cy", String(Swift.max(0, inheritedFrame.height.rawValue))),
                    ])),
                ])
                prototypeSpPr.children.insert(.element(xfrm), at: 0)
            }
            guard let prototypeText = prototype.firstChild(named: "p:txBody") else { continue }
            if let prototypeAutofit = prototypeText.firstChild(named: "a:bodyPr")?.firstChild(named: "a:normAutofit") {
                prototypeAutofit[attribute: "fontScale"] = nil
                prototypeAutofit[attribute: "lnSpcReduction"] = nil
            }
            let paragraphs = tx.children(named: "a:p")
            let runs = paragraphs.flatMap { $0.children(named: "a:r") }
            let firstProperties = runs.first?.firstChild(named: "a:rPr")
            // Only remove direct run formatting if every run agrees. Mixed
            // emphasis, hyperlinks, and relationship-bearing fills remain local
            // to their original content.
            func comparable(_ node: XML.Element?) -> String {
                guard let copy = node?.deepCopy() else { return "" }
                copy.children.removeAll { childNode in
                    guard case .element(let child) = childNode else { return false }
                    return ["a:hlinkClick", "a:hlinkMouseOver"].contains(child.name) || hasRelationship(child)
                }
                return copy.serialized()
            }
            let uniform = runs.allSatisfy { comparable($0.firstChild(named: "a:rPr")) == comparable(firstProperties) }
            // What the text that names the slide leaves open, such as a regular
            // weight, it had from body text. Titles have their own in the master.
            let styles = shape.element === namesake ? masterDOM.firstChild(named: "p:txStyles") : nil
            if shape.element === namesake {
                let properties = prototypeText.getOrAddChild("a:bodyPr", beforeAnyOf: ["a:lstStyle", "a:p"])
                if let body = Slide.existingSpTree(of: master.part)?.childElements.first(where: { Placeholders.phElement(of: $0)?[attribute: "type"] == "body" })?
                    .firstChild(named: "p:txBody")?.firstChild(named: "a:bodyPr") { properties.adopt(body, except: hasRelationship) }
                if properties[attribute: "anchor"] == nil { properties[attribute: "anchor"] = "t" }
            }
            let list = prototypeText.getOrAddChild("a:lstStyle", beforeAnyOf: ["a:p"])
            list.children.removeAll { node in
                if case .element(let child) = node { return hasRelationship(child) }
                return false
            }
            for level in 1...9 {
                let p = XML.Element("a:lvl\(level)pPr")
                if let source = paragraphs.first?.firstChild(named: "a:pPr") {
                    p.attributes = source.attributes.filter { $0.name != "lvl" }
                    p.children = source.children.compactMap { node in
                        if case .element(let child) = node {
                            return hasRelationship(child) ? nil : .element(child.deepCopy())
                        }
                        return node
                    }
                }
                if uniform, let r = firstProperties {
                    let defaults = XML.Element("a:defRPr", attributes: r.attributes)
                    for child in r.childElements
                        where !["a:hlinkClick", "a:hlinkMouseOver"].contains(child.name) && !hasRelationship(child) {
                        defaults.appendElement(child.deepCopy())
                    }
                    if let latin = defaults.firstChild(named: "a:latin") {
                        if latin[attribute: "typeface"] == style.headingFont { latin[attribute: "typeface"] = "+mj-lt" }
                        else if latin[attribute: "typeface"] == style.bodyFont { latin[attribute: "typeface"] = "+mn-lt" }
                    }
                    p.removeChildren(named: "a:defRPr")
                    p.insertChild(defaults, beforeAnyOf: ["a:extLst"])
                }
                if shape.element === namesake {
                    if let body = styles?.firstChild(named: "p:bodyStyle")?.firstChild(named: p.name) { p.adopt(body, except: hasRelationship) }
                    let titles = styles?.firstChild(named: "p:titleStyle")?.firstChild(named: p.name)?.firstChild(named: "a:defRPr")
                    let defaults = p.getOrAddChild("a:defRPr", beforeAnyOf: ["a:extLst"])
                    for (name, plain) in [("b", "0"), ("i", "0"), ("u", "none"), ("strike", "noStrike"), ("cap", "none"), ("spc", "0"), ("baseline", "0")]
                        where defaults[attribute: name] == nil && titles?[attribute: name] != nil { defaults[attribute: name] = plain }
                }
                list.removeChildren(named: p.name)
                list.insertChild(p, beforeAnyOf: ["a:extLst"])
            }
            prototypeText.removeChildren(named: "a:p")
            prototypeText.appendElement(XML.Element("a:p"))
            tree.appendElement(prototype)

            shape.element.firstChild(named: "p:spPr")?.removeChildren(named: "a:xfrm")
            // Empty bodyPr inherits margins and anchor from the layout.
            tx.firstChild(named: "a:bodyPr")?.attributes = []
            if uniform {
                for run in runs {
                    guard let r = run.firstChild(named: "a:rPr") else { continue }
                    let retained = r.childElements.filter {
                        ["a:hlinkClick", "a:hlinkMouseOver"].contains($0.name) || hasRelationship($0)
                    }.map { $0.deepCopy() }
                    r.attributes = []; r.children = retained.map { .element($0) }
                }
            }
        }
        // Match design colors back to native theme slots so changing the theme
        // in PowerPoint recolors layout furniture and inherited text together.
        func useThemeColors(_ element: XML.Element) {
            if element.name == "a:srgbClr", let value = element[attribute: "val"],
               let color = Color(validating: value),
               let slot = ThemeSlot.allCases.first(where: { master.theme?.color($0) == color }) {
                element.name = "a:schemeClr"; element[attribute: "val"] = slot.rawValue
            }
            for child in element.childElements { useThemeColors(child) }
        }
        useThemeColors(common)
        for (offset, element) in tree.childElements.filter({ $0.childElements.first?.firstChild(named: "p:cNvPr") != nil }).enumerated() {
            element.childElements.first?.firstChild(named: "p:cNvPr")?[attribute: "id"] = String(offset + 2)
        }
        layoutPart.rels.add(type: RelType.slideMaster, target: uri.relativeReference(to: master.part.uri))
        let rId = master.part.rels.add(type: RelType.slideLayout, target: master.part.uri.relativeReference(to: uri))
        let list = masterDOM.getOrAddChild("p:sldLayoutIdLst", beforeAnyOf: ["p:transition", "p:timing", "p:hf", "p:txStyles", "p:extLst"])
        list.appendElement(XML.Element("p:sldLayoutId", attributes: [("id", String(id)), ("r:id", rId)]))
        for rel in slide.part.rels.all(ofType: RelType.slideLayout) { slide.part.rels.remove(rId: rel.rId) }
        slide.part.rels.add(type: RelType.slideLayout, target: slide.part.uri.relativeReference(to: uri))
        layoutPart.markDirty(); master.part.markDirty(); slide.part.markDirty()
        return SlideLayout(part: layoutPart, package: package)
    }
}

private extension XML.Element {
    func wrapped(in name: String) -> XML.Element { XML.Element(name, children: [.element(self)]) }

    /// Take over what another text style says and this one leaves open, except
    /// for `skipped` children. A group lists children that exclude each other,
    /// and the groups are in schema order, first the paragraph's, then the run's.
    func adopt(_ other: XML.Element, except skipped: (XML.Element) -> Bool) {
        let groups: [[String]] = [
            ["a:lnSpc"], ["a:spcBef"], ["a:spcAft"], ["a:buClrTx", "a:buClr"], ["a:buSzTx", "a:buSzPct", "a:buSzPts"], ["a:buFontTx", "a:buFont"],
            ["a:buNone", "a:buAutoNum", "a:buChar", "a:buBlip"], ["a:tabLst"], ["a:defRPr"],
            ["a:ln"], Fill.choiceNames, ["a:effectLst", "a:effectDag"], ["a:highlight"], ["a:uLnTx", "a:uLn"], ["a:uFillTx", "a:uFill"],
            ["a:latin"], ["a:ea"], ["a:cs"], ["a:sym"], ["a:hlinkClick"], ["a:hlinkMouseOver"], ["a:rtl"], ["a:extLst"],
        ]
        for attribute in other.attributes where self[attribute: attribute.name] == nil {
            self[attribute: attribute.name] = attribute.value
        }
        for (index, group) in groups.enumerated() {
            guard let child = other.childElements.first(where: { group.contains($0.name) }), !skipped(child) else { continue }
            if let own = childElements.first(where: { group.contains($0.name) }) {
                if own.name == "a:defRPr" { own.adopt(child, except: skipped) }
            } else {
                insertChild(child.deepCopy(), beforeAnyOf: groups[(index + 1)...].flatMap { $0 })
            }
        }
    }
}
