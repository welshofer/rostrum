import Foundation

/// The deck's font registry: typeface name → parsed `FontMetrics`, consulted
/// by the design layer's builders and the SVG renderer.
///
/// Registration is **explicit only**. The library never looks in platform
/// font directories — implicit lookup would make identical code produce
/// different bytes on different machines, and determinism is a feature.
/// A deck built with an empty library behaves exactly as before the metrics
/// engine existed (the builders' calibrated estimates).
public final class FontLibrary {
    /// Distinct styles never overwrite one another.
    private var byFace: [FontFaceKey: FontMetrics] = [:]
    private var sourceData: [FontFaceKey: Data] = [:]
    private var sourceFontIndex: [FontFaceKey: Int] = [:]
    private var nextSourceID: UInt64 = 0
    private var sourceIDByFace: [FontFaceKey: UInt64] = [:]
    private var extractedSources: [UInt64: Data] = [:]
    private var extractedBytes = 0
    private var encodedSources: [UInt64: String] = [:]
    private var encodedBytes = 0
    private let encodedByteLimit = 4 * 1024 * 1024
    private let extractedByteLimit = 16 * 1024 * 1024

    var cachedExtractedSourceCountForTesting: Int { extractedSources.count }
    var cachedEncodedSourceCountForTesting: Int { encodedSources.count }
    var cachedExtractedBytesForTesting: Int { extractedBytes }
    var cachedEncodedBytesForTesting: Int { encodedBytes }

    /// Standalone `sfnt` bytes suitable for `@font-face` embedding (extracting
    /// the registered `fontIndex` when the source is a `.ttc` collection).
    func embeddableSFNTData(for face: FontFaceKey) throws -> Data? {
        guard let sourceID = sourceIDByFace[face], let data = sourceData[face] else { return nil }
        if let cached = extractedSources[sourceID] { return cached }
        let index = sourceFontIndex[face] ?? 0
        if Array(data.prefix(4)) != [0x74, 0x74, 0x63, 0x66], index == 0 {
            return data
        }
        let extracted = try FontMetrics.extractStandaloneSFNT(from: data, fontIndex: index)
        if extracted.count <= extractedByteLimit - extractedBytes {
            extractedSources[sourceID] = extracted
            extractedBytes += extracted.count
        }
        return extracted
    }

    /// Reuse immutable registered bytes across slides, with bounded retention.
    /// Registration invalidates the cache, including all aliases of a face.
    func encodedSource(for face: FontFaceKey) -> String? {
        guard let sourceID = sourceIDByFace[face] else { return nil }
        if let cached = encodedSources[sourceID] { return cached }
        guard let data = try? embeddableSFNTData(for: face) else { return nil }
        let encoded = data.base64EncodedString()
        if encoded.utf8.count <= encodedByteLimit - encodedBytes {
            encodedSources[sourceID] = encoded
            encodedBytes += encoded.utf8.count
        }
        return encoded
    }

    /// Optional host-provided glyph measurement for previews. It is never used
    /// to alter document XML or serialized bytes. Hosts must install the same
    /// adapter for deterministic previews; nil retains portable font metrics.
    public var previewAdvance: ((String, String, Double, Bool, Bool) -> Double?)?

    /// Explicit registered family to measure and draw when a requested preview
    /// family is missing. Nil retains portable estimates and viewer fallback.
    /// This is preview-only: exact lookup and serialized font names stay intact,
    /// and rendering reports the substitution as a missing-font fidelity issue.
    public var previewFallbackFamily: String?

    /// Ordered, explicitly registered families for standalone symbols missing
    /// from a preview's requested face. Empty disables symbol substitution.
    /// Text layout measures and paints the chosen face and reports substitution;
    /// document XML, authored fonts, and ordinary letters remain unchanged.
    public var previewSymbolFallbackFamilies: [String] = []

    func previewSymbolFace(for scalar: Unicode.Scalar, requested: FontFaceKey) -> FontFaceKey? {
        guard TextShaper.isStandaloneSymbol(scalar.value) else { return nil }
        for family in previewSymbolFallbackFamilies.prefix(8) {
            for face in [FontFaceKey(family: family, bold: requested.bold, italic: requested.italic), FontFaceKey(family: family)] {
                if let metrics = byFace[face], metrics.glyphID(for: scalar) != 0 { return face }
            }
        }
        return nil
    }

    public init() {}

    private static func isNonBlankFamily(_ name: String) -> Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Register a font from raw bytes under its own family names (`name`
    /// table IDs 1 and 16) plus any `aliases`. Returns the primary name it
    /// registered under. Throws when the font is unparseable, or when it has
    /// no name table and no aliases were given.
    ///
    /// Infers bold/italic from OS/2 fsSelection, falling back to head macStyle.
    /// Registering the same exact face again replaces it; other styles persist.
    @discardableResult
    public func register(_ data: Data, aliases: [String] = [], fontIndex: Int = 0) throws -> String {
        try register(PreparedFont(data: data, fontIndex: fontIndex), aliases: aliases)
    }

    /// Explicit style metadata overrides font metadata (including embedded-face tags).
    @discardableResult
    public func register(_ data: Data, face: FontFaceKey, aliases: [String] = [],
                         fontIndex: Int = 0) throws -> String {
        try register(PreparedFont(data: data, fontIndex: fontIndex), face: face, aliases: aliases)
    }

    /// Register an already parsed snapshot with the same naming, style and
    /// replacement rules as raw-byte registration. Does not reread its file.
    @discardableResult
    public func register(_ font: PreparedFont, aliases: [String] = []) throws -> String {
        let metrics = font.metrics
        return try register(metrics, data: font.data, fontIndex: font.fontIndex,
                            names: metrics.familyNames + aliases,
                            bold: metrics.isBold, italic: metrics.isItalic)
    }

    /// Register a prepared snapshot with explicit style metadata, as used by
    /// embedded-face tags. Metrics and bytes always come from the same snapshot.
    @discardableResult
    public func register(_ font: PreparedFont, face: FontFaceKey, aliases: [String] = []) throws -> String {
        guard Self.isNonBlankFamily(face.family) else {
            throw RostrumError.fontCorrupt("font has no family name; pass aliases: when registering")
        }
        return try register(font.metrics, data: font.data, fontIndex: font.fontIndex,
                            names: [face.family] + font.metrics.familyNames + aliases,
                            bold: face.bold, italic: face.italic)
    }

    /// Register a deck-embedded font under its declared `face`, adding internal
    /// `name`-table family aliases only when they do not already exist in this
    /// library so an untrusted deck cannot hijack pre-registered system or user
    /// families such as Calibri or Arial.
    @discardableResult
    func registerEmbedded(_ data: Data, face: FontFaceKey, fontIndex: Int = 0) throws -> String {
        guard Self.isNonBlankFamily(face.family) else {
            throw RostrumError.fontCorrupt("font has no family name; pass aliases: when registering")
        }
        let prepared = try PreparedFont(data: data, fontIndex: fontIndex)
        let extraAliases = prepared.metrics.familyNames.filter { alias in
            guard Self.isNonBlankFamily(alias) else { return false }
            let key = FontFaceKey(family: alias, bold: face.bold, italic: face.italic)
            return key != face && byFace[key] == nil
        }
        return try register(prepared.metrics, data: prepared.data, fontIndex: prepared.fontIndex,
                            names: [face.family] + extraAliases,
                            bold: face.bold, italic: face.italic)
    }

    private func register(_ metrics: FontMetrics, data: Data, fontIndex: Int, names: [String], bold: Bool, italic: Bool) throws -> String {
        let validNames = names.filter(Self.isNonBlankFamily)
        guard let primary = validNames.first else {
            throw RostrumError.fontCorrupt("font has no family name; pass aliases: when registering")
        }
        extractedSources.removeAll(); extractedBytes = 0
        encodedSources.removeAll(); encodedBytes = 0
        nextSourceID &+= 1
        if nextSourceID == 0 { nextSourceID = 1 }
        let sourceID = nextSourceID
        for name in validNames {
            let key = FontFaceKey(family: name, bold: bold, italic: italic)
            byFace[key] = metrics
            sourceData[key] = data
            sourceFontIndex[key] = fontIndex
            sourceIDByFace[key] = sourceID
        }
        return primary
    }

    /// Register a font file (`.ttf`, `.otf`, `.ttc`) from disk.
    @discardableResult
    public func register(contentsOf url: URL, aliases: [String] = [], fontIndex: Int = 0) throws -> String {
        try register(try Data(contentsOf: url), aliases: aliases, fontIndex: fontIndex)
    }

    /// Register every face contained in `data` (all faces of a `.ttc` TrueType
    /// collection, or face 0 of a standalone `.ttf`/`.otf`), returning each
    /// face's primary family name in collection order. Validates every face
    /// before mutating the library so a corrupt face leaves no partial state.
    @discardableResult
    public func registerAllFaces(_ data: Data, aliases: [String] = []) throws -> [String] {
        guard data.count >= 4 else {
            return [try register(data, aliases: aliases, fontIndex: 0)]
        }
        let bytes = [UInt8](data.prefix(12))
        let signature = (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16) | (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
        guard signature == 0x7474_6366 else {
            return [try register(data, aliases: aliases, fontIndex: 0)]
        }
        guard bytes.count >= 12 else {
            throw RostrumError.fontCorrupt("truncated font collection header")
        }
        let rawCount = (UInt32(bytes[8]) << 24) | (UInt32(bytes[9]) << 16) | (UInt32(bytes[10]) << 8) | UInt32(bytes[11])
        guard rawCount > 0, rawCount <= 1024, 12 + 4 * Int(rawCount) <= data.count else {
            throw RostrumError.fontCorrupt("invalid font collection face count \(rawCount)")
        }
        let faceCount = Int(rawCount)
        var preparedFaces: [PreparedFont] = []
        preparedFaces.reserveCapacity(faceCount)
        for index in 0..<faceCount {
            let prepared = try PreparedFont(data: data, fontIndex: index)
            guard (prepared.metrics.familyNames + aliases).contains(where: Self.isNonBlankFamily) else {
                throw RostrumError.fontCorrupt("font has no family name; pass aliases: when registering")
            }
            preparedFaces.append(prepared)
        }
        return try preparedFaces.map { try register($0, aliases: aliases) }
    }

    /// Register every face in a font file (`.ttf`, `.otf`, or multi-face `.ttc`) from disk.
    @discardableResult
    public func registerAllFaces(contentsOf url: URL, aliases: [String] = []) throws -> [String] {
        try registerAllFaces(try Data(contentsOf: url), aliases: aliases)
    }

    /// Family-only compatibility lookup: regular, bold, italic, then bold-italic.
    /// This fixed preference is independent of registration order.
    public func metrics(for typeface: String) -> FontMetrics? {
        for (bold, italic) in [(false, false), (true, false), (false, true), (true, true)] {
            if let metrics = metrics(for: typeface, bold: bold, italic: italic) { return metrics }
        }
        return nil
    }

    /// Exact style lookup; nil means the requested face is not registered.
    public func metrics(for typeface: String, bold: Bool, italic: Bool) -> FontMetrics? {
        metrics(for: FontFaceKey(family: typeface, bold: bold, italic: italic))
    }

    public func metrics(for face: FontFaceKey) -> FontMetrics? { byFace[face] }

    /// A registered regular face is the deterministic source for synthetic
    /// styles when the family has no requested face (for example Arial Black
    /// with a bold run). The renderer reports this substitution explicitly.
    func previewFace(for face: FontFaceKey) -> FontFaceKey? {
        if byFace[face] != nil { return face }
        let regular = FontFaceKey(family: face.family)
        if byFace[regular] != nil { return regular }
        guard let family = previewFallbackFamily else { return nil }
        let fallback = FontFaceKey(family: family, bold: face.bold, italic: face.italic)
        if byFace[fallback] != nil { return fallback }
        let fallbackRegular = FontFaceKey(family: family)
        return byFace[fallbackRegular] != nil ? fallbackRegular : nil
    }

    /// Single-lookup counterpart to `previewFace(for:)` returning the resolved
    /// `FontMetrics` directly without hashing the winning key twice.
    func previewMetrics(for face: FontFaceKey) -> FontMetrics? {
        if let exact = byFace[face] { return exact }
        if face.bold || face.italic {
            let regular = FontFaceKey(family: face.family)
            if let reg = byFace[regular] { return reg }
        }
        guard let family = previewFallbackFamily else { return nil }
        let fallback = FontFaceKey(family: family, bold: face.bold, italic: face.italic)
        if let fb = byFace[fallback] { return fb }
        if face.bold || face.italic {
            return byFace[FontFaceKey(family: family)]
        }
        return nil
    }

    /// Original explicit font bytes. Aliases share the same value; consumers
    /// must honor the font's OS/2 embedding restrictions when exporting them.
    public func data(for face: FontFaceKey) -> Data? { sourceData[face] }

    public var isEmpty: Bool { byFace.isEmpty }
}
