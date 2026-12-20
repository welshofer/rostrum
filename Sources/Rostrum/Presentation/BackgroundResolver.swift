import Foundation

/// What a slide's ground actually is, once inheritance has been followed.
///
/// PowerPoint resolves a background by walking slide → layout → master and
/// taking the first `p:bg` it finds. Almost nothing about a real deck's
/// appearance is where a naive reader looks for it: the theme's `lt1` is
/// usually the untouched Office `FFFFFF`, the slide usually carries no `p:bg`
/// at all, and the deck's actual near-black ground is sitting on a *layout*
/// as `<a:schemeClr val="tx1">` that only means near-black after the master's
/// `clrMap` has been applied to it.
///
/// So "what colour is this slide" cannot be answered by reading one element,
/// and code that tries gets white for decks that are emphatically not white.
public enum SlideBackground: Equatable, Sendable {
    /// A flat colour — the case a caller can paint with.
    case solid(Color)

    /// A gradient, reduced to its first stop. An approximation, and named as
    /// one so a caller can decide whether that is good enough.
    case gradient(Color)

    /// A picture fill. There is no single colour, and inventing one would be
    /// worse than admitting it.
    case picture

    /// Nothing anywhere in the chain sets a background.
    case none

    /// The one colour to paint with, when there is one.
    public var color: Color? {
        switch self {
        case .solid(let colour), .gradient(let colour): colour
        case .picture, .none: nil
        }
    }
}

/// The slide → layout → master walk, in one place.
///
/// Extracted so the SVG renderer and the public background API cannot drift
/// apart. They previously could not disagree only because one of them did not
/// exist; now that a caller can ask the same question the renderer asks, they
/// have to be the same code.
enum BackgroundResolver {
    /// The first background in the chain, in PowerPoint's own resolution order.
    ///
    /// `parts` is the chain, nearest first. `theme` resolves `a:schemeClr`
    /// through the master's colour map, which is what turns `tx1` into the
    /// deck's near-black rather than into a literal.
    /// Preserve the selected paint and its relationship owner for the renderer.
    /// The optional visitor sees each consulted background and any selected
    /// theme entry before placeholder substitution, with their original owners.
    static func fill(chain parts: [Part], theme: Theme,
                     inspect: ((XML.Element, Part, String) -> Void)? = nil) -> (paint: XML.Element, owner: Part)? {
        for part in parts {
            guard let bg = (try? part.dom())?.firstChild(named: "p:cSld")?.firstChild(named: "p:bg") else { continue }
            inspect?(bg, part, "/p:cSld/p:bg")
            if let pr = bg.firstChild(named: "p:bgPr") {
                // Preserve the established fallback for an invalid colour.
                if let solid = pr.firstChild(named: "a:solidFill"), colour(in: solid, theme: theme) == nil { continue }
                return (pr, part)
            }
            if let ref = bg.firstChild(named: "p:bgRef") {
                let wrapper = XML.Element("p:bgPr")
                guard let index = ref.boundedInt("idx", in: 0...Int(UInt32.max)), index != 0, index != 1000,
                      let matrix = (try? theme.part.dom())?.firstChild(named: "a:themeElements")?.firstChild(named: "a:fmtScheme") else {
                    wrapper.appendElement(XML.Element("a:noFill")); return (wrapper, part)
                }
                let name = index < 1000 ? "a:fillStyleLst" : "a:bgFillStyleLst"
                let list = matrix.firstChild(named: name)?.childElements ?? []
                let offset = index < 1000 ? index - 1 : index - 1001
                guard list.indices.contains(offset) else {
                    wrapper.appendElement(XML.Element("a:noFill")); return (wrapper, part)
                }
                inspect?(list[offset], theme.part, "/a:theme/a:themeElements/a:fmtScheme/\(name)[\(offset + 1)]")
                let paint = list[offset].deepCopy()
                // phClr substitutes the reference colour element (preserving alpha and
                // transforms on p:bgRef); transforms on the matrix phClr then apply in order.
                let refColor = ref.childElements.first(where: { DrawingColor.colorElementSet.contains($0.name) })
                if let refColor {
                    var stack = [paint]
                    while let node = stack.popLast() {
                        for child in node.childElements {
                            if child.name == "a:schemeClr", child[attribute: "val"] == "phClr" {
                                let replacement = refColor.deepCopy()
                                for transform in child.childElements {
                                    replacement.appendElement(transform.deepCopy())
                                }
                                if let position = node.children.firstIndex(where: { if case .element(let e) = $0 { return e === child }; return false }) {
                                    node.children[position] = .element(replacement)
                                }
                            } else { stack.append(child) }
                        }
                    }
                }
                wrapper.appendElement(paint)
                return (wrapper, theme.part)
            }
            // An explicit unrecognized background ends inheritance too.
            return (XML.Element("p:bgPr"), part)
        }
        return nil
    }

    static func resolve(chain parts: [Part], theme: Theme) -> SlideBackground {
        guard let (paint, _) = fill(chain: parts, theme: theme) else { return .none }
        if paint.firstChild(named: "a:blipFill") != nil { return .picture }
        if let solid = paint.firstChild(named: "a:solidFill"), let color = colour(in: solid, theme: theme) { return .solid(color) }
        if let first = paint.firstChild(named: "a:gradFill")?.firstChild(named: "a:gsLst")?.children(named: "a:gs").first,
           let color = colour(in: first, theme: theme) { return .gradient(color) }
        return .none
    }

    static func colour(in container: XML.Element, theme: Theme) -> Color? {
        DrawingColor.resolve(in: container, theme: theme)?.color
    }

}

// MARK: - The public questions

public extension Slide {
    /// The background this slide actually shows, following inheritance.
    ///
    /// Unlike `solidBackground`, which answers only "does this slide set one
    /// itself", this answers "what will the audience see" — which is the
    /// question anyone drawing a slide, or matching one, is really asking.
    ///
    /// Most decks put their look on a layout or the master, so
    /// `solidBackground` is nil for them and this is not.
    var effectiveBackground: SlideBackground {
        BackgroundResolver.resolve(chain: inheritanceParts, theme: resolvedTheme)
    }

    /// `effectiveBackground` reduced to a colour, when it is one.
    var effectiveBackgroundColor: Color? { effectiveBackground.color }

    /// Slide, then its layout, then that layout's master.
    internal var inheritanceParts: [Part] {
        var chain = [part]
        guard let layoutRel = part.rels.first(ofType: RelType.slideLayout),
              let layout = try? package.part(
                at: PackURI.resolve(target: layoutRel.target, relativeTo: part.uri.baseURI))
        else { return chain }
        chain.append(layout)

        guard let masterRel = layout.rels.first(ofType: RelType.slideMaster),
              let master = try? package.part(
                at: PackURI.resolve(target: masterRel.target, relativeTo: layout.uri.baseURI))
        else { return chain }
        chain.append(master)
        return chain
    }

    /// The theme reached through this slide's own master, falling back to the
    /// package's first theme part. Needed because `a:schemeClr` means nothing
    /// without the `clrMap` of the master it is being read under.
    internal var resolvedTheme: Theme {
        let chain = inheritanceParts
        let master = chain.count > 2 ? chain[2] : nil
        var colorMap: XML.Element?
        for part in chain.prefix(2) {
            guard let override = (try? part.dom())?.firstChild(named: "p:clrMapOvr") else { continue }
            if let explicit = override.firstChild(named: "a:overrideClrMapping") { colorMap = explicit; break }
            if override.firstChild(named: "a:masterClrMapping") != nil { break }
        }
        let themePart: Part? = {
            if let master, let rel = master.rels.first(ofType: RelType.theme) {
                return try? package.part(
                    at: PackURI.resolve(target: rel.target, relativeTo: master.uri.baseURI))
            }
            return package.parts[PackURI("/ppt/theme/theme1.xml")]
        }()
        return Theme(part: themePart ?? part, master: master, colorMap: colorMap)
    }
}

public extension SlideLayout {
    /// The background this layout paints, following inheritance to its master.
    ///
    /// The companion to `Slide.effectiveBackground`, and needed for the same
    /// reason from the other end: before binding a new slide to a layout, a
    /// caller has to know whether that layout is *representative* of the deck.
    /// Many decks paint their look on every slide while the layouts and theme
    /// stay at the Office defaults, and a slide bound to one of those comes out
    /// white in a deck that is emphatically not.
    var effectiveBackground: SlideBackground {
        BackgroundResolver.resolve(chain: inheritanceParts, theme: resolvedTheme)
    }

    var effectiveBackgroundColor: Color? { effectiveBackground.color }

    /// The layout, then its master.
    internal var inheritanceParts: [Part] {
        var chain = [part]
        if let rel = part.rels.first(ofType: RelType.slideMaster),
           let master = try? package.part(
            at: PackURI.resolve(target: rel.target, relativeTo: part.uri.baseURI)) {
            chain.append(master)
        }
        return chain
    }

    internal var resolvedTheme: Theme {
        let master = inheritanceParts.count > 1 ? inheritanceParts[1] : nil
        let colorMap = (try? part.dom())?.firstChild(named: "p:clrMapOvr")?
            .firstChild(named: "a:overrideClrMapping")
        let themePart: Part? = {
            if let master, let rel = master.rels.first(ofType: RelType.theme) {
                return try? package.part(
                    at: PackURI.resolve(target: rel.target, relativeTo: master.uri.baseURI))
            }
            return package.parts[PackURI("/ppt/theme/theme1.xml")]
        }()
        return Theme(part: themePart ?? part, master: master, colorMap: colorMap)
    }
}

public extension Presentation {
    /// The ground this deck mostly paints on.
    ///
    /// For "a new slide is being added to this deck, what should it look
    /// like?" — where there is no slide to inherit from, so the honest answer
    /// is whatever its neighbours do.
    ///
    /// The mode rather than the first slide's: a title slide is very often the
    /// one slide that breaks the pattern, and taking it would dress every added
    /// slide as a title. Nil when no colour reaches a majority, which is the
    /// deck telling you it has no single ground and that a caller should fall
    /// back to the theme.
    var prevailingBackground: Color? {
        var tally: [Color: Int] = [:]
        var counted = 0
        for index in 0..<slides.count {
            guard let slide = try? slides[index] else { continue }
            counted += 1
            if let colour = slide.effectiveBackgroundColor { tally[colour, default: 0] += 1 }
        }
        guard counted > 0, let (colour, hits) = tally.max(by: { $0.value < $1.value }),
              Double(hits) / Double(counted) > 0.5 else { return nil }
        return colour
    }
}
