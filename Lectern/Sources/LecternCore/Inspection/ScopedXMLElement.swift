import Rostrum

/// Read-only XML element with the namespace bindings in force at this node.
struct ScopedXMLElement {
    let element: XML.Element
    private let namespaces: [String: String]

    init(_ element: XML.Element, inherited: [String: String] = [:]) {
        self.element = element
        var scope = inherited
        for (name, value) in element.attributes {
            if name == "xmlns" { scope[""] = value }
            else if name.hasPrefix("xmlns:") { scope[String(name.dropFirst(6))] = value }
        }
        namespaces = scope
    }

    private var prefix: String {
        guard let colon = element.name.firstIndex(of: ":") else { return "" }
        return String(element.name[..<colon])
    }

    var namespace: String? { namespaces[prefix] }

    func matches(_ local: String, namespace: String) -> Bool {
        let name = element.name
        let start = name.firstIndex(of: ":").map { name.index(after: $0) } ?? name.startIndex
        return name[start...] == local && self.namespace == namespace
    }

    var children: some Sequence<ScopedXMLElement> {
        element.children.lazy.compactMap { child -> ScopedXMLElement? in
            guard case .element(let element) = child else { return nil }
            return ScopedXMLElement(element, inherited: namespaces)
        }
    }

    func children(_ local: String, namespace: String) -> [ScopedXMLElement] {
        children.filter { $0.matches(local, namespace: namespace) }
    }

    func first(_ local: String, namespace: String) -> ScopedXMLElement? {
        children.first { $0.matches(local, namespace: namespace) }
    }

    /// Count without materializing a second list. Most children reuse their
    /// parent's prefix, but a child may also rebind it or declare an alias.
    func childCount(_ local: String, namespace: String) -> Int {
        let prefix = self.prefix
        let usual = prefix.isEmpty ? local : "\(prefix):\(local)"
        let binding = prefix.isEmpty ? "xmlns" : "xmlns:\(prefix)"
        let inherited = namespaces[prefix]
        var count = 0
        for case let .element(child) in element.children {
            if child.name == usual {
                if (child[attribute: binding] ?? inherited) == namespace { count += 1 }
            } else if ScopedXMLElement(child, inherited: namespaces).matches(local, namespace: namespace) {
                count += 1
            }
        }
        return count
    }
}
