import Foundation

/// One deck already on disk.
public struct DeckFile: Identifiable, Sendable, Equatable {
    public var id: URL { url }
    public var url: URL
    /// The file's name without its extension — what the user named it, not
    /// `deck-2026-07-31.pptx`.
    public var name: String
    public var modified: Date
    public var byteCount: Int

    public init(url: URL, name: String, modified: Date, byteCount: Int) {
        self.url = url; self.name = name; self.modified = modified; self.byteCount = byteCount
    }
}

/// The decks a user has already generated.
///
/// They were always on disk and the app could not see them: once you pressed
/// New, the previous deck was unreachable from inside Lectern, and every one of
/// them had cost a real API call. This is the read side of `DeckStorage` —
/// nothing here writes a deck, it only finds the ones that are there.
public enum DeckLibrary {
    /// Every deck in `directory`, newest first.
    ///
    /// Newest first because the interesting deck is almost always the last one
    /// made. Sorted by modification date with the filename as a tiebreak, so
    /// two decks written in the same second still come back in a stable order
    /// rather than whatever the filesystem felt like.
    ///
    /// A missing directory is not an error — it is what a fresh install looks
    /// like, and an empty list says that perfectly well.
    public static func decks(in directory: URL, fileManager: FileManager = .default) -> [DeckFile] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        guard let entries = try? fileManager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]) else { return [] }

        return entries.compactMap { url -> DeckFile? in
            guard isDeck(url) else { return nil }
            let values = try? url.resourceValues(forKeys: Set(keys))
            // A directory named `something.pptx` is not a deck. Nothing creates
            // one, but the listing should describe what is there rather than
            // trust the extension.
            if values?.isRegularFile == false { return nil }
            return DeckFile(url: url,
                            name: url.deletingPathExtension().lastPathComponent,
                            modified: values?.contentModificationDate ?? .distantPast,
                            byteCount: values?.fileSize ?? 0)
        }
        .sorted {
            $0.modified == $1.modified
                ? $0.name.localizedStandardCompare($1.name) == .orderedAscending
                : $0.modified > $1.modified
        }
    }

    /// Whether this file is one of the user's decks, as opposed to something
    /// the app or PowerPoint left lying beside them.
    ///
    /// Shared with `DeckStorage.migrateDecks` on purpose. What gets listed and
    /// what gets moved into someone's Documents folder have to be the same
    /// answer; two copies of this rule would eventually disagree, and the way
    /// you would find out is a `rejected-draft.json` in Documents or a deck
    /// that migrated but never appeared.
    public static func isDeck(_ url: URL) -> Bool {
        guard url.pathExtension.lowercased() == "pptx" else { return false }
        let name = url.lastPathComponent
        // Dot-hidden files (including our own `.lectern-rename-*` temp hops) and
        // PowerPoint's owner file `~$deck.pptx` carry `.pptx` but are not user decks.
        return !name.hasPrefix(".") && !name.hasPrefix("~$")
    }

    /// Move a deck to the trash where that exists, so a mis-tap is recoverable,
    /// and delete it outright where it does not (Linux, and iOS, which has no
    /// trash). Deleting someone's document should be undoable wherever the
    /// platform can manage it.
    /// Move a deck to the trash where that exists, so a mis-tap is recoverable,
    /// and delete it outright where it does not (Linux, and iOS, which has no
    /// trash). Deleting someone's document should be undoable wherever the
    /// platform can manage it.
    public static func delete(_ deck: DeckFile, fileManager: FileManager = .default) throws {
        #if os(macOS)
        try fileManager.trashItem(at: deck.url, resultingItemURL: nil)
        #else
        try fileManager.removeItem(at: deck.url)
        #endif
    }

    /// Give a deck a different name, keeping it where it is.
    ///
    /// The title a model gives a deck is not always what the user would call it,
    /// decks from before titles became file names still carry slugs like
    /// `paperbanana-automating-academic-illustration-for-ai-scientis-2`, and the
    /// library is the first thing the app shows, so the name is worth being
    /// able to fix. This renames the file rather than storing a display name
    /// beside it: the deck is the document, and it should read the same in
    /// Finder as it does here.
    ///
    /// - Returns: the deck at its new URL.
    /// - Throws: `RenameProblem` for a name that cannot be used, and whatever
    ///   the file system says for anything else. Never overwrites.
    @discardableResult
    public static func rename(_ deck: DeckFile,
                              to proposed: String,
                              fileManager: FileManager = .default) throws -> DeckFile {
        let name = sanitizedName(proposed)
        guard !name.isEmpty else { throw RenameProblem.empty }
        guard name != deck.name else { return deck }

        let destination = deck.url
            .deletingLastPathComponent()
            .appendingPathComponent(name)
            .appendingPathExtension(deck.url.pathExtension)

        // A case-only change is a move onto itself on a case-insensitive
        // volume, which `fileExists` would call a collision. Verify underlying
        // file identity so two distinct files that differ only in case on a
        // case-sensitive volume are still treated as a collision.
        let sameFile = isSameFile(deck.url, destination, fileManager: fileManager)
        if !sameFile, fileManager.fileExists(atPath: destination.path) {
            throw RenameProblem.nameTaken(name)
        }

        if sameFile {
            do {
                try fileManager.moveItem(at: deck.url, to: destination)
            } catch {
                // Some case-insensitive filesystems refuse moving a path onto a
                // case-variant of itself; bounce through a unique hidden sibling
                // and restore the original if the second step fails.
                let hop = deck.url.deletingLastPathComponent()
                    .appendingPathComponent(".lectern-rename-\(UUID().uuidString)")
                    .appendingPathExtension(deck.url.pathExtension)
                try fileManager.moveItem(at: deck.url, to: hop)
                do {
                    try fileManager.moveItem(at: hop, to: destination)
                } catch {
                    try? fileManager.moveItem(at: hop, to: deck.url)
                    throw error
                }
            }
        } else {
            try fileManager.moveItem(at: deck.url, to: destination)
        }
        return DeckFile(url: destination,
                        name: name,
                        modified: deck.modified,
                        byteCount: deck.byteCount)
    }

    private static func isSameFile(_ source: URL, _ destination: URL, fileManager: FileManager) -> Bool {
        if destination.standardizedFileURL == source.standardizedFileURL { return true }
        guard source.deletingLastPathComponent().standardizedFileURL
                == destination.deletingLastPathComponent().standardizedFileURL,
              source.lastPathComponent.caseInsensitiveCompare(destination.lastPathComponent) == .orderedSame,
              let srcAttrs = try? fileManager.attributesOfItem(atPath: source.path),
              let dstAttrs = try? fileManager.attributesOfItem(atPath: destination.path),
              let srcInode = numericAttribute(srcAttrs[.systemFileNumber]),
              let dstInode = numericAttribute(dstAttrs[.systemFileNumber]),
              let srcDev = numericAttribute(srcAttrs[.systemNumber]),
              let dstDev = numericAttribute(dstAttrs[.systemNumber]) else {
            return false
        }
        return srcInode == dstInode && srcDev == dstDev
    }

    private static func numericAttribute(_ value: Any?) -> UInt64? {
        switch value {
        case let n as NSNumber: n.uint64Value
        case let u as UInt64: u
        case let i as Int: i >= 0 ? UInt64(i) : nil
        default: nil
        }
    }

    /// Why a rename could not happen, in words a person can act on.
    public enum RenameProblem: Error, Equatable, CustomStringConvertible {
        case empty
        case nameTaken(String)

        public var description: String {
            switch self {
            case .empty: "A deck needs a name."
            case .nameTaken(let name): "There is already a deck called “\(name)”."
            }
        }
    }

    /// The file name for a deck Lectern wrote: its title, as a person would
    /// type it. Also leaves out what Windows and OneDrive refuse, because decks
    /// get shared; someone renaming their own file is not held to that.
    static func fileName(forTitle title: String) -> String {
        let words = title.replacingOccurrences(of: "_vti_", with: " vti ", options: .caseInsensitive)
            .components(separatedBy: CharacterSet(charactersIn: "\"*<>?|/:\\"))
            .joined(separator: " ")
            .split(whereSeparator: \.isWhitespace)
        let name = sanitizedName(words.joined(separator: " "))
        if name.isEmpty { return "Deck" }
        // Windows keeps these for devices, whatever follows the dot.
        let device = name.range(of: #"^(con|prn|aux|nul|(com|lpt)[0-9¹²³])(\.|$)"#, options: [.regularExpression, .caseInsensitive])
        return device == nil ? name : "Deck " + name
    }

    /// Strip what a filename cannot carry, rather than refusing the whole name.
    /// A user typing `Q3 / Q4 review` means one deck, not an error.
    ///
    /// The result must also stay visible to `isDeck`: a leading dot or `~$`
    /// (PowerPoint's lock-file prefix) would hide the renamed deck from the very
    /// list it is in, so both are stripped until nothing more comes off. The
    /// name is capped at 120 bytes of decomposed (NFD) UTF-8 — what HFS+ stores
    /// and what macOS hands back — so a long name does not fail with a raw
    /// file-system error. `prepareDeckCopy` applies the same budget again on
    /// its label.
    static func sanitizedName(_ proposed: String) -> String {
        let illegal = CharacterSet(charactersIn: "/:\\")
            .union(.controlCharacters)
        let dots = CharacterSet(charactersIn: ".")

        func visible(_ name: String) -> String {
            var current = name
            while true {
                var next = current
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: dots)
                if next.hasPrefix("~$") { next.removeFirst(2) }
                if next == current { return current }
                current = next
            }
        }

        let cleaned = visible(proposed
            .components(separatedBy: illegal)
            .joined(separator: " "))

        // Measured in decomposed (NFD) UTF-8: HFS+ stores names that way and
        // APFS on macOS hands them back that way, so "é" costs three bytes on
        // disk even when the user typed the two-byte precomposed form. A cap
        // taken on the precomposed bytes passed on Linux and overshot on a Mac.
        var capped = "", bytes = 0
        for character in cleaned {
            let cost = String(character).decomposedStringWithCanonicalMapping.utf8.count
            guard bytes + cost <= 120 else { break }
            capped.append(character)
            bytes += cost
        }
        // Truncation can leave trailing whitespace or a dot.
        return visible(capped)
    }
}
