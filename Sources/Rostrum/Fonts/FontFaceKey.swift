import Foundation

/// A case-insensitive family and an explicit style. No platform substitution.
public struct FontFaceKey: Hashable, Sendable {
    public let family: String
    public let bold: Bool
    public let italic: Bool

    public init(family: String, bold: Bool = false, italic: Bool = false) {
        self.family = Self.asciiOrUnicodeLowercased(family)
        self.bold = bold
        self.italic = italic
    }

    private static func asciiOrUnicodeLowercased(_ text: String) -> String {
        var hasUpperASCII = false
        for byte in text.utf8 {
            if byte >= 0x80 { return text.lowercased() }
            if byte >= 65 && byte <= 90 { hasUpperASCII = true }
        }
        guard hasUpperASCII else { return text }
        var bytes = Array(text.utf8)
        for i in bytes.indices where bytes[i] >= 65 && bytes[i] <= 90 {
            bytes[i] &+= 32
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
