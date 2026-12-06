import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Validated dimensions shared by preview records, layout, and rasterization.
public struct SlidePreviewGeometry: Sendable, Equatable {
    public let width: Double
    public let height: Double
    public var aspectRatio: Double { width / height }
    public static let widescreen = SlidePreviewGeometry(width: 16, height: 9)

    public init(width: Double, height: Double) {
        if width.isFinite, height.isFinite, width > 0, height > 0,
           (width / height).isFinite, width / height > 0 {
            self.width = width
            self.height = height
        } else {
            self.width = 16
            self.height = 9
        }
    }

    public init(svg: String) {
        let reader = SVGRootSizeReader()
        // Only the root is needed; embedded image payloads need not be copied or parsed.
        let parser = XMLParser(data: Self.rootHeaderData(from: svg))
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        _ = parser.parse()
        self = reader.geometry ?? .widescreen
    }

    private static func rootHeaderData(from svg: String, limit: Int = 65_536) -> Data {
        let utf8 = svg.utf8
        guard utf8.count > limit else { return Data(utf8) }
        var end = utf8.index(utf8.startIndex, offsetBy: limit)
        while end > utf8.startIndex && end.samePosition(in: svg.unicodeScalars) == nil {
            end = utf8.index(before: end)
        }
        return Data(utf8[..<end])
    }

    /// Bound bitmap allocation while preserving the original ratio.
    public func fitted(toWidth requested: Double, maximumDimension: Double = 4096) -> Self {
        let limit = maximumDimension.isFinite && maximumDimension >= 1 ? maximumDimension : 4096
        var width = min(max(1, requested.isFinite ? requested : 640), limit)
        var height = width / aspectRatio
        if height > limit {
            height = limit
            width = height * aspectRatio
        }
        return Self(width: min(max(1, width), limit), height: min(max(1, height), limit))
    }
}

private final class SVGRootSizeReader: NSObject, XMLParserDelegate {
    var geometry: SlidePreviewGeometry?

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        defer { parser.abortParsing() }
        let isSVG: Bool
        if name == "svg" {
            isSVG = true
        } else if let colon = name.lastIndex(of: ":"), colon > name.startIndex {
            isSVG = name[name.index(after: colon)...] == "svg"
        } else {
            isSVG = false
        }
        guard isSVG else { return }
        if let viewBox = attributes["viewBox"] {
            let fields = viewBox.split { $0.isWhitespace || $0 == "," }
            let values = fields.compactMap { Double($0) }
            if fields.count == 4, values.count == 4, values.allSatisfy(\.isFinite), values[2] > 0, values[3] > 0 {
                geometry = SlidePreviewGeometry(width: values[2], height: values[3])
                return
            }
        }
        func pixels(_ value: String?) -> Double? {
            guard let value else { return nil }
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let numberPart: Substring
            let scale: Double
            if text.count >= 2 {
                let unitStart = text.index(text.endIndex, offsetBy: -2)
                switch text[unitStart...].lowercased() {
                case "px": numberPart = text[..<unitStart]; scale = 1.0
                case "in": numberPart = text[..<unitStart]; scale = 96.0
                case "pt": numberPart = text[..<unitStart]; scale = 96.0 / 72.0
                case "pc": numberPart = text[..<unitStart]; scale = 96.0 / 6.0
                case "cm": numberPart = text[..<unitStart]; scale = 96.0 / 2.54
                case "mm": numberPart = text[..<unitStart]; scale = 96.0 / 25.4
                default: numberPart = text[...]; scale = 1.0
                }
            } else {
                numberPart = text[...]
                scale = 1.0
            }
            guard let parsed = Double(numberPart), parsed.isFinite, parsed > 0 else { return nil }
            let scaled = parsed * scale
            return scaled.isFinite && scaled > 0 ? scaled : nil
        }
        if let width = pixels(attributes["width"]), let height = pixels(attributes["height"]) {
            geometry = SlidePreviewGeometry(width: width, height: height)
        }
    }
}
