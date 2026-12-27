import Foundation

/// The click link on a shape (`p:cNvPr`) or a run (`a:rPr`).
enum ClickLink {
    /// Put `link` in place of the current one, or remove it for `nil`.
    ///
    /// The address lives in the part's relationships, not in the element, so
    /// removing the element alone leaves an address somebody deleted readable
    /// in the saved file. Its relationship goes too, unless something else on
    /// the slide still uses the same one.
    static func set(_ link: XML.Element?, on owner: XML.Element, in part: Part, beforeAnyOf successors: [String]) {
        let old = owner.children(named: "a:hlinkClick")
        guard link != nil || !old.isEmpty else { return }
        owner.removeChildren(named: "a:hlinkClick")
        if let link { owner.insertChild(link, beforeAnyOf: successors) }
        for id in Set(old.flatMap(relationshipIDs)) where isUnusedAddress(id, in: part) { part.rels.remove(rId: id) }
        part.markDirty()
    }

    /// Relationship attributes always have a prefix, though not always `r:`.
    private static func relationshipIDs(of link: XML.Element) -> [String] {
        link.attributes.filter { $0.name.hasSuffix(":id") && !$0.value.isEmpty }.map(\.value)
    }

    /// Only addresses are ever removed. A link to a slide can share the
    /// relationship its notes page needs, which nothing in the XML mentions,
    /// and a damaged file can use one id twice.
    private static func isUnusedAddress(_ id: String, in part: Part) -> Bool {
        let named = part.rels.items.filter { $0.rId == id }
        guard named.count == 1, named[0].type == RelType.hyperlink, let root = try? part.dom() else { return false }
        var stack = [root]
        while let element = stack.popLast() {
            if element.attributes.contains(where: { $0.value == id && $0.name.contains(":") }) { return false }
            stack += element.childElements
        }
        return true
    }
}
