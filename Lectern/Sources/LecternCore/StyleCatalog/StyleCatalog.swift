import Foundation

public enum StyleTheme: String, Sendable, Equatable {
    case light, dark, unknown
}

/// A bundled, read-only design style: a `design.md` (Rostrum's opaque styling
/// input) plus a rendered hero thumbnail. Metadata is parsed from the `design.md`
/// header — name, vibe/category/theme, palette swatches, and display font — so the
/// picker can render a real, on-brand card (§6.2).
public struct Style: Sendable, Identifiable, Equatable {
    public var id: String { slug }
    public var slug: String
    public var name: String
    public var vibe: String?            // Corporate / Editorial / Technical … (shown in the pill)
    public var category: String?        // enterprise / developer / finance … (a filter tag)
    public var theme: StyleTheme
    public var tags: [String]
    public var swatches: [String]       // palette hex strings, in order
    public var displayFont: String?     // first family, quotes/stack stripped
    public var thumbnailURL: URL?
    public var designURL: URL

    public init(slug: String, name: String, vibe: String? = nil, category: String? = nil,
                theme: StyleTheme = .unknown, tags: [String] = [], swatches: [String] = [],
                displayFont: String? = nil, thumbnailURL: URL? = nil, designURL: URL) {
        self.slug = slug; self.name = name; self.vibe = vibe; self.category = category
        self.theme = theme; self.tags = tags; self.swatches = swatches
        self.displayFont = displayFont; self.thumbnailURL = thumbnailURL; self.designURL = designURL
    }

    /// The pill text, e.g. "Corporate · Dark".
    public var badge: String {
        [vibe, theme == .unknown ? nil : theme.rawValue.capitalized]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

/// Loads a style catalog off-main. Supports `<root>/<slug>.md` (+ `<slug>.jpg`
/// thumbnail — Lectern's bundled layout) and `<root>/<slug>/design.md`.
public struct StyleCatalog: Sendable {
    public init() {}

    public func load(from root: URL) throws -> [Style] {
        let fm = FileManager.default
        var styles: [Style] = []
        let entries = (try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        let sorted = entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
        var candidates: [(url: URL, isDir: Bool)] = []
        candidates.reserveCapacity(sorted.count)
        var rootFiles: [String: URL] = [:]
        rootFiles.reserveCapacity(sorted.count)
        #if canImport(Darwin)
        let caseInsensitiveRoot = (try? root.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?.volumeSupportsCaseSensitiveNames != true
        var rootFilesLower: [String: URL] = [:]
        if caseInsensitiveRoot { rootFilesLower.reserveCapacity(sorted.count) }
        #endif
        for entry in sorted {
            let name = entry.lastPathComponent
            guard !name.hasPrefix(".") else { continue }
            let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            let isDir = values?.isDirectory ?? false
            candidates.append((entry, isDir))
            guard !isDir else { continue }
            if values?.isSymbolicLink == true {
                var targetIsDir: ObjCBool = false
                guard fm.fileExists(atPath: entry.path, isDirectory: &targetIsDir), !targetIsDir.boolValue else {
                    continue
                }
            }
            rootFiles[name] = entry
            #if canImport(Darwin)
            if caseInsensitiveRoot {
                let lower = name.lowercased()
                if rootFilesLower[lower] == nil { rootFilesLower[lower] = entry }
            }
            #endif
        }
        func rootThumbnail(named base: String) -> URL? {
            for ext in ["jpg", "jpeg", "png", "webp"] {
                let filename = "\(base).\(ext)"
                if let url = rootFiles[filename] { return url }
                #if canImport(Darwin)
                if caseInsensitiveRoot, let url = rootFilesLower[filename.lowercased()] { return url }
                #endif
            }
            return nil
        }
        for (entry, isDir) in candidates {
            if isDir {
                let design = entry.appendingPathComponent("design.md")
                guard fm.fileExists(atPath: design.path) else { continue }
                styles.append(parse(slug: entry.lastPathComponent, designURL: design,
                                    thumbnail: thumbnail(in: entry, named: "thumbnail")))
            } else if entry.pathExtension.lowercased() == "md",
                      entry.lastPathComponent.lowercased() != "readme.md" {
                let slug = entry.deletingPathExtension().lastPathComponent
                styles.append(parse(slug: slug, designURL: entry,
                                    thumbnail: rootThumbnail(named: slug)))
            }
        }
        return styles
    }

    private func thumbnail(in dir: URL, named base: String) -> URL? {
        let fm = FileManager.default
        for ext in ["jpg", "jpeg", "png", "webp"] {
            let url = dir.appendingPathComponent("\(base).\(ext)")
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue { return url }
        }
        return nil
    }

    // MARK: - design.md header parsing

    private static let fieldTrimSet = CharacterSet(charactersIn: " *`\t")
    private static let quoteTrimSet = CharacterSet(charactersIn: " \"'")
    private static let frontTrimSet = CharacterSet(charactersIn: "\"'")
    private static let bracketTrimSet = CharacterSet(charactersIn: "[]")

    private static func splitLines(_ raw: String) -> [Substring] {
        var lines: [Substring] = []
        let scalars = raw.unicodeScalars
        var start = scalars.startIndex
        var i = start
        while i < scalars.endIndex {
            let v = scalars[i].value
            if v == 13 || v == 10 {
                lines.append(raw[start..<i])
                let next = scalars.index(after: i)
                if v == 13 && next < scalars.endIndex && scalars[next].value == 10 {
                    i = scalars.index(after: next)
                } else {
                    i = next
                }
                start = i
            } else {
                i = scalars.index(after: i)
            }
        }
        lines.append(raw[start..<scalars.endIndex])
        return lines
    }

    private func parse(slug: String, designURL: URL, thumbnail: URL?) -> Style {
        let rawText = (try? String(contentsOf: designURL, encoding: .utf8)) ?? ""
        let lines = Self.splitLines(rawText)

        // YAML frontmatter overrides name and tags when present, while keeping
        // the body's vibe, category, theme, palette swatches, and display font.
        var frontName: String?
        var frontTags: [String]?
        var bodyStart = 0
        if let first = lines.first, first.trimmingCharacters(in: .whitespaces) == "---" {
            var candidateName: String?
            var candidateTags: [String]?
            for index in 1..<lines.count {
                let line = lines[index]
                if line.trimmingCharacters(in: .whitespaces) == "---" {
                    frontName = candidateName
                    frontTags = candidateTags
                    bodyStart = index + 1
                    break
                }
                guard let colon = line.firstIndex(of: ":") else { continue }
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if key == "name" {
                    let trimmed = value.trimmingCharacters(in: Self.frontTrimSet)
                    if !trimmed.isEmpty { candidateName = trimmed }
                } else if key == "tags" {
                    candidateTags = value.trimmingCharacters(in: Self.bracketTrimSet)
                        .split(separator: ",")
                        .map { $0.trimmingCharacters(in: Self.quoteTrimSet) }
                        .filter { !$0.isEmpty }
                }
            }
        }

        var heading: String?
        var vibe: String?
        var category: String?
        var themeRaw: String?
        var sawVibe = false
        var sawCategory = false
        var sawTheme = false
        var swatches: [String] = []
        var paletteState = 0 // 0 = before, 1 = inside, 2 = closed
        var font: String?
        var sawFont = false

        func scanSwatches(in slice: Substring) {
            guard swatches.count < 6 else { return }
            var scan = slice
            while swatches.count < 6, let hash = scan.firstIndex(of: "#") {
                let rest = scan[scan.index(after: hash)...]
                let hex = rest.prefix { $0.isHexDigit }
                if hex.count == 6 || hex.count == 3 || hex.count == 8 {
                    let value = "#" + hex.lowercased()
                    if !swatches.contains(value) { swatches.append(value) }
                }
                scan = rest
            }
        }

        for line in lines[bodyStart...] {
            if paletteState == 1 {
                if line.hasPrefix("## ") {
                    paletteState = 2
                } else {
                    scanSwatches(in: line)
                }
            } else if paletteState == 0,
                      let r = line.range(of: "## Color palette", options: .caseInsensitive) {
                paletteState = 1
                scanSwatches(in: line[r.upperBound...])
            }

            if !sawFont, let r = line.range(of: "Families:", options: .caseInsensitive) {
                sawFont = true
                font = parseDisplayFont(line[r.upperBound...])
            }

            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            if heading == nil, trimmed.hasPrefix("# ") {
                heading = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            }
            if !sawVibe, let r = trimmed.range(of: "**Vibe:**", options: .caseInsensitive) {
                sawVibe = true
                let v = trimmed[r.upperBound...].trimmingCharacters(in: Self.fieldTrimSet)
                if !v.isEmpty { vibe = v }
            }
            if !sawCategory, let r = trimmed.range(of: "**Category:**", options: .caseInsensitive) {
                sawCategory = true
                let c = trimmed[r.upperBound...].trimmingCharacters(in: Self.fieldTrimSet)
                if !c.isEmpty { category = c }
            }
            if !sawTheme, let r = trimmed.range(of: "**Theme:**", options: .caseInsensitive) {
                sawTheme = true
                let t = trimmed[r.upperBound...].trimmingCharacters(in: Self.fieldTrimSet)
                if !t.isEmpty { themeRaw = t }
            }
        }

        let name = frontName ?? heading ?? titleCase(slug)
        let theme = StyleTheme(rawValue: (themeRaw ?? "").lowercased()) ?? .unknown
        // Theme rides along in tags so light/dark are one chip-tap (or text
        // search) away, same as category and vibe.
        let bodyTags = [category, vibe, theme == .unknown ? nil : theme.rawValue]
            .compactMap { $0?.lowercased() }
        let tags = frontTags ?? bodyTags
        return Style(slug: slug, name: name, vibe: vibe, category: category, theme: theme,
                     tags: tags, swatches: swatches, displayFont: font,
                     thumbnailURL: thumbnail, designURL: designURL)
    }

    /// The first font family, unwrapping quoted CSS stacks like
    /// `"'CursorGothic', sans-serif"` → `CursorGothic`.
    private func parseDisplayFont(_ rawBody: Substring) -> String? {
        var body = rawBody
        if let dot = body.range(of: ". Weights", options: .caseInsensitive) { body = body[..<dot.lowerBound] }
        var s = body.trimmingCharacters(in: .whitespaces)
        // Peel any wrapping quote characters, then take the first family token.
        while let q = s.first, q == "\"" || q == "'" { s = String(s.dropFirst()) }
        if let i = s.firstIndex(where: { $0 == "," || $0 == "\"" || $0 == "'" || $0 == "." }) {
            s = String(s[..<i])
        }
        let name = s.trimmingCharacters(in: Self.quoteTrimSet)
        return name.isEmpty ? nil : name
    }

    private func titleCase(_ slug: String) -> String {
        slug.split(whereSeparator: { $0 == "-" || $0 == "_" })
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }
}
