import Foundation

/// Schema-ordering helpers for building OOXML element trees. When no explicit
/// successor list is given, the ordering is driven by `OOXMLSchema`, whose
/// tables `rostrum-gen` extracts mechanically from python-pptx's descriptor
/// declarations — so insertion is schema-correct without hand-maintained lists.
extension XML.Element {
    /// Insert `child` before the first existing child whose name appears in
    /// `successors` (the XSD-sequence elements that must follow it), else
    /// append. If `successors` is empty, the authoritative successor list for
    /// (this element, `child`) is looked up in the generated `OOXMLSchema`.
    /// This is how python-pptx's `insert_element_before` keeps optional
    /// children at their schema-mandated position.
    func insertChild(_ child: XML.Element, beforeAnyOf successors: [String] = []) {
        let succ = successors.isEmpty
            ? (OOXMLSchema.childSuccessors[name]?[child.name] ?? [])
            : successors
        if !succ.isEmpty, let index = children.firstIndex(where: {
            if case .element(let e) = $0 { return succ.contains(e.name) }
            return false
        }) {
            children.insert(.element(child), at: index)
        } else {
            appendElement(child)
        }
    }

    /// The get-or-add pattern for ZeroOrOne children.
    package func getOrAddChild(_ name: String, beforeAnyOf successors: [String] = []) -> XML.Element {
        if let existing = firstChild(named: name) { return existing }
        let element = XML.Element(name)
        insertChild(element, beforeAnyOf: successors)
        return element
    }

    package func removeChildren(named name: String) {
        children.removeAll {
            if case .element(let e) = $0 { return e.name == name }
            return false
        }
    }

    /// Remove a specific child element (by identity).
    func removeChild(_ element: XML.Element) {
        children.removeAll {
            if case .element(let e) = $0 { return e === element }
            return false
        }
    }

    /// Reorder the element children of an `sldIdLst`-style order-bearing list,
    /// keeping any comments or processing instructions the file carried.
    ///
    /// The elements carry the list's meaning and the caller owns their new
    /// order, so they are replaced wholesale. Insignificant whitespace text
    /// between them is still dropped — it is formatting, and the writer lays
    /// the list out itself. A comment or processing instruction is different:
    /// it is markup Rostrum does not model, which is exactly the markup the
    /// round-trip promise covers, so dropping it here would undo that promise
    /// the moment a deck's slides were reordered, removed or merged.
    ///
    /// Each carried node goes back at the index it held before, so a rebuild
    /// that does not change the element count — including a no-op reorder like
    /// `move(from: 0, to: 0)` — puts every byte back exactly where it was. When
    /// elements are removed the index is clamped to the shorter list, which is
    /// the closest thing to "where it was" that still exists.
    func replaceChildElements(with elements: [XML.Element]) {
        var carried: [(index: Int, node: XML.Node)] = []
        var slot = 0
        for child in children {
            switch child {
            case .comment, .processingInstruction:
                carried.append((slot, child))
                slot += 1
            case .element:
                slot += 1
            case .text:
                continue
            }
        }
        var rebuilt: [XML.Node] = elements.map { .element($0) }
        for (index, node) in carried {
            rebuilt.insert(node, at: Swift.min(index, rebuilt.count))
        }
        children = rebuilt
    }

    /// An integer attribute parsed from a file, or nil when it is absent,
    /// unparseable, or outside `range`.
    ///
    /// Untrusted input needs the bound, not just the parse: `Int("9223372036854775807")`
    /// succeeds, and the `max + 1` or `x + inset` that follows is an overflow
    /// trap — a crash the caller cannot catch. Bounding here fixes every
    /// consumer at once instead of at each arithmetic site.
    func boundedInt(_ attribute: String, in range: ClosedRange<Int>) -> Int? {
        guard let raw = self[attribute: attribute], let value = Int(raw),
              range.contains(value) else { return nil }
        return value
    }

    /// A coordinate or extent attribute, bounded to `OOXMLBounds.coordinate`.
    package func coordinate(_ attribute: String) -> Int? {
        boundedInt(attribute, in: OOXMLBounds.coordinate)
    }

    /// A structural copy, new nodes all the way down. `XML.Element` is a
    /// reference type, so cloning a subtree by hand is the only way to edit
    /// the copy without the edits reaching back into the original.
    package func deepCopy() -> XML.Element {
        let rootCopy = XML.Element(name, attributes: attributes)
        guard !children.isEmpty else { return rootCopy }
        var stack: [(source: XML.Element, target: XML.Element)] = [(self, rootCopy)]
        while let (source, target) = stack.popLast() {
            target.children.reserveCapacity(source.children.count)
            for node in source.children {
                switch node {
                case .text(let text):
                    target.children.append(.text(text))
                case .element(let element):
                    let childCopy = XML.Element(element.name, attributes: element.attributes)
                    target.children.append(.element(childCopy))
                    if !element.children.isEmpty {
                        stack.append((element, childCopy))
                    }
                case .comment(let body):
                    target.children.append(.comment(body))
                case .processingInstruction(let targetName, let data):
                    target.children.append(.processingInstruction(target: targetName, data: data))
                }
            }
        }
        return rootCopy
    }
}

/// Ranges the format defines, or that Rostrum imposes on file-supplied
/// numbers so that arithmetic over them cannot overflow.
///
/// These are read-side guards, not authoring validation: a value outside the
/// range means the file is wrong, and Rostrum's answer is to ignore it rather
/// than to trap on it later.
enum OOXMLBounds {
    /// `ST_SlideId` is 256..<2147483648.
    static let slideID: ClosedRange<Int> = 0...2_147_483_647
    /// `ST_DrawingElementId` is an `xsd:unsignedInt`.
    static let drawingElementID: ClosedRange<Int> = 0...Int(UInt32.max)
    /// A coordinate or extent in EMU. Far beyond any real slide (2^40 EMU is
    /// roughly a million inches), and small enough that summing a few million
    /// of them still cannot overflow `Int`.
    static let coordinate: ClosedRange<Int> = -(1 << 40)...(1 << 40)
}
