import Foundation
import Rostrum
#if canImport(CoreText)
import CoreText
#endif

/// Platform lookup belongs to Lectern, not Rostrum's deterministic registry.
/// A session validates the actual file's family and style before registration.
/// It never registers CoreText's fallback or a synthesized bold/italic face.
enum InstalledFonts {
    struct RegistrationReport: Equatable {
        var missing: [String] = []
        var approximations: [String] = []
    }

    static let styles: [(bold: Bool, italic: Bool)] = [(false, false), (true, false), (false, true), (true, true)]

    /// Exact family matching for imported decks. Existing registered faces,
    /// including embedded faces, take priority over machine-installed fonts.
    static func register(in presentation: Presentation, families: [String]) -> [String] {
        Session().register(in: presentation, families: families).missing
    }

    /// Only generation retains the older design-name foundry suffix fallback.
    /// Each alias is explicitly reported; inspection never opts into it.
    static func registerForGeneration(in presentation: Presentation, families: [String]) -> RegistrationReport {
        Session().register(in: presentation, families: families, allowFoundryAliases: true)
    }

    static func label(_ face: FontFaceKey) -> String {
        face.family + (face.bold ? " Bold" : "") + (face.italic ? " Italic" : "")
            + (!face.bold && !face.italic ? " Regular" : "")
    }

    struct Candidate {
        let url: URL
        let postScriptName: String?
        init(url: URL, postScriptName: String? = nil) { self.url = url; self.postScriptName = postScriptName }
    }

    final class Session {
        struct Limits {
            var files = 128
            var bytes = 128 * 1024 * 1024
            var bytesPerFile = 32 * 1024 * 1024
            var faces = 256
            var lookups = 1024
        }
        private final class FaceEntry {
            let index: Int
            let metadata: FaceMetadata
            private var cachedFont: PreparedFont?
            private var failed = false

            init(index: Int, metadata: FaceMetadata) {
                self.index = index
                self.metadata = metadata
            }

            func preparedFont(from data: Data) -> PreparedFont? {
                if let cachedFont { return cachedFont }
                if failed { return nil }
                if let built = try? PreparedFont(data: data, fontIndex: index) {
                    cachedFont = built
                    return built
                }
                failed = true
                return nil
            }
        }
        private struct ParsedFile {
            let data: Data
            let faces: [FaceEntry]
        }
        private let candidates: ((FontFaceKey) -> [Candidate])?
        private let directories: [URL]
        private let limits: Limits
        private var listings: [URL: [(url: URL, stem: String)]] = [:]
        private var parsedFiles: [URL: ParsedFile] = [:]
        private var rejected = Set<URL>()
        private var attemptedFiles = 0
        private var bytesRead = 0
        private var parsedFaces = 0
        private var lookupCount = 0

        /// Injectable paths exercise refusals without relying on installed fonts.
        init(candidates: ((FontFaceKey) -> [Candidate])? = nil,
             officeDirectories: [URL] = InstalledFonts.officeDirectories, limits: Limits = Limits()) {
            self.candidates = candidates; directories = officeDirectories; self.limits = limits
        }

        func register(in presentation: Presentation, families: [String],
                      allowFoundryAliases: Bool = false) -> RegistrationReport {
            var report = RegistrationReport()
            var owned: [FontFaceKey: (data: Data, index: Int)] = [:]
            let names = Set(families.filter { !$0.isEmpty }.map { $0.lowercased() }).sorted()
            for name in names {
                for style in InstalledFonts.styles {
                    let requested = FontFaceKey(family: name, bold: style.bold, italic: style.italic)
                    guard presentation.fonts.metrics(for: requested) == nil else { continue }
                    var registered = false
                    let families = allowFoundryAliases ? InstalledFonts.familyCandidates(for: name) : [name]
                    for family in families {
                        let face = FontFaceKey(family: family, bold: style.bold, italic: style.italic)
                        for candidate in candidateFiles(for: face) {
                            guard let file = parsed(candidate.url) else { continue }
                            var matchedFont: PreparedFont?
                            for entry in file.faces {
                                let meta = entry.metadata
                                guard meta.isBold == face.bold, meta.isItalic == face.italic,
                                      InstalledFonts.matchesStandardStyle(meta.styles, face: face),
                                      (candidate.postScriptName.map { meta.postScriptNames.contains($0) } ?? true),
                                      meta.familyNames.contains(where: { $0.caseInsensitiveCompare(face.family) == .orderedSame }),
                                      let font = entry.preparedFont(from: file.data),
                                      font.metrics.isBold == face.bold, font.metrics.isItalic == face.italic,
                                      font.metrics.familyNames.contains(where: { $0.caseInsensitiveCompare(face.family) == .orderedSame })
                                else { continue }
                                matchedFont = font
                                break
                            }
                            guard let font = matchedFont else { continue }
                            // FontLibrary also installs the file's secondary names.
                            // Do not overwrite an embedded face through such an alias.
                            let keys = (font.metrics.familyNames + [requested.family]).map {
                                FontFaceKey(family: $0, bold: face.bold, italic: face.italic)
                            }
                            guard keys.allSatisfy({ key in
                                presentation.fonts.metrics(for: key) == nil
                                    || (owned[key]?.data == file.data && owned[key]?.index == font.fontIndex)
                            }), (try? presentation.fonts.register(font, aliases: [requested.family])) != nil else { continue }
                            for key in keys { owned[key] = (file.data, font.fontIndex) }
                            registered = true
                            if family != name {
                                report.approximations.append("Font substitution: \(InstalledFonts.label(requested)) uses \(InstalledFonts.label(face)); the requested family is unavailable.")
                            }
                            break
                        }
                        if registered { break }
                    }
                    if !registered { report.missing.append(InstalledFonts.label(requested)) }
                }
            }
            report.missing.sort(); report.approximations.sort()
            return report
        }

        private func candidateFiles(for face: FontFaceKey) -> [Candidate] {
            guard lookupCount < limits.lookups else { return [] }
            lookupCount += 1
            if let candidates { return Array(candidates(face).prefix(128)) }
            var result = InstalledFonts.systemFile(for: face).map { [$0] } ?? []
            let stem = InstalledFonts.normalizedStem(face.family)
            guard !stem.isEmpty else { return result }
            for directory in directories {
                if listings[directory] == nil {
                    var files: [URL] = []
                    if let enumeration = FileManager.default.enumerator(at: directory,
                        includingPropertiesForKeys: nil, options: [.skipsSubdirectoryDescendants, .skipsHiddenFiles]) {
                        for _ in 0..<4096 {
                            guard let file = enumeration.nextObject() as? URL else { break }
                            if ["ttf", "otf", "ttc"].contains(file.pathExtension.lowercased()) { files.append(file) }
                        }
                    }
                    listings[directory] = files.sorted { $0.path < $1.path }.map {
                        (url: $0, stem: InstalledFonts.normalizedStem($0.deletingPathExtension().lastPathComponent))
                    }
                }
                let matched = listings[directory, default: []].compactMap { item -> (rank: Int, url: URL)? in
                    if item.stem == stem { return (0, item.url) }
                    if item.stem.hasPrefix(stem) { return (1, item.url) }
                    return nil
                }.sorted { a, b in
                    a.rank == b.rank ? a.url.path < b.url.path : a.rank < b.rank
                }
                result.append(contentsOf: matched.prefix(8).map { Candidate(url: $0.url) })
            }
            return result
        }

        private func parsed(_ source: URL) -> ParsedFile? {
            let url = source.standardizedFileURL
            if let cached = parsedFiles[url] { return cached }
            guard !rejected.contains(url), attemptedFiles < limits.files else { return nil }
            attemptedFiles += 1
            rejected.insert(url)
            let available = min(limits.bytesPerFile, limits.bytes - bytesRead)
            guard available > 0, let properties = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  properties.isRegularFile == true, let size = properties.fileSize, size > 0, size <= available,
                  let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            guard let data = try? handle.read(upToCount: available + 1), !data.isEmpty, data.count <= available else { return nil }
            bytesRead += data.count
            var faces: [FaceEntry] = []
            let totalFaces = InstalledFonts.faceCount(in: data)
            for index in 0..<totalFaces where parsedFaces < limits.faces {
                guard let metadata = InstalledFonts.faceMetadata(in: data, fontIndex: index),
                      metadata.hasValidHeader else { continue }
                parsedFaces += 1
                faces.append(FaceEntry(index: index, metadata: metadata))
            }
            guard !faces.isEmpty else { return nil }
            let file = ParsedFile(data: data, faces: faces)
            parsedFiles[url] = file
            return file
        }

        func firstFile(named name: String, system: Bool) -> URL? {
            for family in InstalledFonts.familyCandidates(for: name) {
                let face = FontFaceKey(family: family)
                let urls = system ? InstalledFonts.systemFile(for: face).map { [$0] } ?? [] : candidateFiles(for: face)
                for candidate in urls {
                    guard let file = parsed(candidate.url) else { continue }
                    if file.faces.contains(where: { entry in
                        !entry.metadata.isBold && !entry.metadata.isItalic
                            && entry.metadata.familyNames.contains { $0.caseInsensitiveCompare(family) == .orderedSame }
                            && entry.preparedFont(from: file.data).map { font in
                                !font.metrics.isBold && !font.metrics.isItalic
                                    && font.metrics.familyNames.contains { $0.caseInsensitiveCompare(family) == .orderedSame }
                            } == true
                    }) {
                        return candidate.url
                    }
                }
            }
            return nil
        }
    }

    private struct FaceMetadata {
        let hasValidHeader: Bool
        let isBold: Bool
        let isItalic: Bool
        let familyNames: [String]
        let postScriptNames: [String]
        let styles: [String]
    }

    private static func normalizedStem(_ value: String) -> String {
        value.lowercased().filter { !$0.isWhitespace && $0 != "-" && $0 != "_" }
    }

    private static func systemFile(for face: FontFaceKey) -> Candidate? {
        #if canImport(CoreText)
        let mask: CTFontSymbolicTraits = [.traitBold, .traitItalic]
        var traits: CTFontSymbolicTraits = []
        if face.bold { traits.insert(.traitBold) }
        if face.italic { traits.insert(.traitItalic) }
        let found = FontLookup.oneAtATime {
            CTFontCreateCopyWithSymbolicTraits(CTFontCreateWithName(face.family as CFString, 12, nil), 12, nil, traits, mask)
        }
        guard let font = found,
              (CTFontCopyFamilyName(font) as String).caseInsensitiveCompare(face.family) == .orderedSame else { return nil }
        guard let url = CTFontCopyAttribute(font, kCTFontURLAttribute) as? URL else { return nil }
        return Candidate(url: url, postScriptName: CTFontCopyPostScriptName(font) as String)
        #else
        return nil
        #endif
    }

    /// A bold flag also occurs on Black/ExtraBold. Only explicit standard
    /// subfamilies qualify, even with a resolved CoreText identity: registration
    /// also installs the typographic family alias, so a legacy Light/Regular
    /// family must not become the broader typographic family's Regular face.
    private static func matchesStandardStyle(_ names: [String], face: FontFaceKey) -> Bool {
        let accepted: Set<String>
        switch (face.bold, face.italic) {
        case (false, false): accepted = ["regular", "normal", "roman", "book"]
        case (true, false): accepted = ["bold"]
        case (false, true): accepted = ["italic", "oblique"]
        case (true, true): accepted = ["bolditalic", "boldoblique"]
        }
        return names.contains { accepted.contains($0.lowercased().filter { !$0.isWhitespace && $0 != "-" }) }
    }

    /// PostScript identity disambiguates faces in collections when Light/Book/
    /// Regular share family names and the same bold/italic bits. Offsets and
    /// record counts remain bounded independently of CoreText's descriptor.
    static func postScriptNames(in data: Data, fontIndex: Int) -> [String] {
        faceMetadata(in: data, fontIndex: fontIndex)?.postScriptNames ?? []
    }

    static func faceCount(in data: Data) -> Int {
        guard data.starts(with: [0x74, 0x74, 0x63, 0x66]) else { return data.isEmpty ? 0 : 1 }
        guard data.count >= 12 else { return 0 }
        let base = data.startIndex + 8
        let count = (UInt32(data[base]) << 24)
            | (UInt32(data[base + 1]) << 16)
            | (UInt32(data[base + 2]) << 8)
            | UInt32(data[base + 3])
        return min(Int(min(count, 64)), (data.count - 12) / 4)
    }

    private static func isValidPostScriptName(_ value: String) -> Bool {
        // OpenType recommends a 127-character maximum; name ID 6 uses printable
        // ASCII except [](){}<>/%. Bound decoding before allocating each string.
        // https://learn.microsoft.com/en-us/typography/opentype/spec/name
        value.utf8.count <= 127 && value.utf8.allSatisfy { byte in
            byte >= 33 && byte <= 126 && ![91, 93, 40, 41, 123, 125, 60, 62, 47, 37].contains(byte)
        }
    }

    /// Single-pass zero-copy reader for SFNT `head`, `OS/2`, and `name` metadata
    /// (family IDs 1/16, subfamily IDs 17/2, and PostScript ID 6) so non-matching
    /// faces in font collections avoid full `PreparedFont` parsing.
    private static func faceMetadata(in data: Data, fontIndex: Int) -> FaceMetadata? {
        let startOffset = data.startIndex
        func u16(_ p: Int) -> Int? {
            guard p >= 0, p <= data.count - 2 else { return nil }
            let i = startOffset + p
            return Int(data[i]) << 8 | Int(data[i + 1])
        }
        func u32(_ p: Int) -> Int? {
            guard let high = u16(p), let low = u16(p + 2) else { return nil }
            return Int(exactly: (UInt32(high) << 16) | UInt32(low))
        }
        let base: Int
        if data.starts(with: [0x74, 0x74, 0x63, 0x66]) {
            guard let count = u32(8), fontIndex >= 0, fontIndex < min(count, 64),
                  let offset = u32(12 + fontIndex * 4) else { return nil }
            base = offset
        } else {
            guard fontIndex == 0 else { return nil }
            base = 0
        }
        guard base >= 0, base <= data.count - 12, let numTables = u16(base + 4), numTables <= 4096 else { return nil }

        var headTable: (offset: Int, length: Int)?
        var os2Table: (offset: Int, length: Int)?
        var nameTable: (offset: Int, length: Int)?
        for index in 0..<numTables {
            let tableOffset = 12 + index * 16
            guard tableOffset <= data.count - base, data.count - base - tableOffset >= 16 else { return nil }
            let record = base + tableOffset
            let tagStart = startOffset + record
            let b0 = data[tagStart], b1 = data[tagStart + 1], b2 = data[tagStart + 2], b3 = data[tagStart + 3]
            if b0 == 0x68 && b1 == 0x65 && b2 == 0x61 && b3 == 0x64 { // "head"
                if headTable == nil, let offset = u32(record + 8), let length = u32(record + 12),
                   offset <= data.count, length <= data.count - offset {
                    headTable = (offset, length)
                }
            } else if b0 == 0x4F && b1 == 0x53 && b2 == 0x2F && b3 == 0x32 { // "OS/2"
                if os2Table == nil, let offset = u32(record + 8), let length = u32(record + 12),
                   offset <= data.count, length <= data.count - offset {
                    os2Table = (offset, length)
                }
            } else if b0 == 0x6E && b1 == 0x61 && b2 == 0x6D && b3 == 0x65 { // "name"
                if nameTable == nil, let offset = u32(record + 8), let length = u32(record + 12),
                   offset <= data.count, length <= data.count - offset {
                    nameTable = (offset, length)
                }
            }
        }

        var hasValidHeader = false
        var isBold = false
        var isItalic = false
        if let head = headTable, head.length >= 54,
           let upem = u16(head.offset + 18), (16...16384).contains(upem) {
            hasValidHeader = true
            if let os2 = os2Table, os2.length >= 64,
               let os2Version = u16(os2.offset), let selection = u16(os2.offset + 62) {
                isBold = selection & 0x20 != 0
                isItalic = os2Version >= 4 ? (selection & 0x201 != 0) : (selection & 0x001 != 0)
            } else if let style = u16(head.offset + 44) {
                isBold = style & 1 != 0
                isItalic = style & 2 != 0
            }
        }

        var familyNames: [String] = []
        var seenFamily: Set<String> = []
        var postScriptNames: [String] = []
        var preferredStyles: [String] = []
        var legacyStyles: [String] = []

        if let name = nameTable, name.length >= 6,
           let records = u16(name.offset + 2), records <= 4096, records <= (name.length - 6) / 12,
           let storage = u16(name.offset + 4), storage <= name.length {
            for n in 0..<records {
                let p = name.offset + 6 + n * 12
                guard let nameID = u16(p + 6),
                      nameID == 1 || nameID == 2 || nameID == 6 || nameID == 16 || nameID == 17,
                      let platform = u16(p), let encodingID = u16(p + 2),
                      let bytes = u16(p + 8), bytes <= (nameID == 6 ? 254 : 1024),
                      let start = u16(p + 10),
                      start <= name.length - storage, bytes <= name.length - storage - start else { continue }
                let begin = name.offset + storage + start
                let slice = data[(startOffset + begin)..<(startOffset + begin + bytes)]
                let encoding: String.Encoding
                if platform == 0 || platform == 3 { encoding = .utf16BigEndian }
                else if platform == 1 && encodingID == 0 { encoding = .macOSRoman }
                else if platform == 1 && (nameID == 1 || nameID == 16) && slice.allSatisfy({ $0 <= 0x7F }) { encoding = .ascii }
                else { continue }
                guard let decoded = String(data: slice, encoding: encoding), !decoded.isEmpty else { continue }
                switch nameID {
                case 6:
                    if postScriptNames.count < 32, isValidPostScriptName(decoded), !postScriptNames.contains(decoded) {
                        postScriptNames.append(decoded)
                    }
                case 17:
                    if preferredStyles.count < 32, !preferredStyles.contains(decoded) {
                        preferredStyles.append(decoded)
                    }
                case 2:
                    if legacyStyles.count < 32, !legacyStyles.contains(decoded) {
                        legacyStyles.append(decoded)
                    }
                case 1, 16:
                    if seenFamily.insert(decoded).inserted {
                        familyNames.append(decoded)
                    }
                default:
                    break
                }
            }
        }

        let styles = preferredStyles.isEmpty ? legacyStyles : preferredStyles
        return FaceMetadata(hasValidHeader: hasValidHeader, isBold: isBold, isItalic: isItalic,
                            familyNames: familyNames, postScriptNames: postScriptNames, styles: styles)
    }

    static func familyCandidates(for name: String) -> [String] {
        var candidates = [name], parts = name.split(separator: " ").map(String.init)
        while parts.count > 1, foundrySuffixes.contains(parts[parts.count - 1].uppercased()) {
            parts.removeLast(); candidates.append(parts.joined(separator: " "))
        }
        return candidates
    }

    private static let foundrySuffixes: Set<String> = ["LT", "MT", "ITC", "BT", "EF", "URW", "PS", "PT", "STD", "PRO", "COM", "W1G", "TT"]
    static var officeDirectories: [URL] {
        #if os(macOS)
        return ["/Applications/Microsoft PowerPoint.app/Contents/Resources/DFonts",
                "/Applications/Microsoft Word.app/Contents/Resources/DFonts",
                "/Applications/Microsoft Excel.app/Contents/Resources/DFonts", "/Library/Fonts/Microsoft"].map { URL(fileURLWithPath: $0) }
        #else
        return []
        #endif
    }
}
