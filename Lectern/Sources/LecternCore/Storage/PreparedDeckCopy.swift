import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public extension DeckStorage {
    /// A copied deck that is not listed until its owner accepts the operation.
    /// Prepare off-main, then commit only after checking the current run token.
    /// Discard abandoned work; neither operation changes the source document.
    struct PreparedDeckCopy: Sendable {
        private let staged: URL
        public let destination: URL

        fileprivate init(staged: URL, destination: URL) {
            self.staged = staged; self.destination = destination
        }

        /// FileManager's move refuses an existing destination. Prior decks are
        /// never replaced, even if another writer wins an unlikely UUID collision.
        @discardableResult
        public func commit() throws -> URL {
            try FileManager.default.moveItem(at: staged, to: destination)
            return destination
        }

        public func discard() { try? FileManager.default.removeItem(at: staged) }

        /// Remove staging files a crash or force-quit left behind. Only regular
        /// `.library-demo-<UUID>.pending` files older than `age` are touched.
        /// Check inode change time as well as modification time: a newly staged
        /// copy can inherit an old deck's modification date.
        ///
        /// - Returns: how many files were removed.
        @discardableResult
        public static func pruneAbandoned(in directory: URL, olderThan age: TimeInterval = 86_400,
                                          now: Date = Date(), fileManager: FileManager = .default) -> Int {
            guard let entries = try? fileManager.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [],
                options: [.skipsSubdirectoryDescendants]) else { return 0 }
            var removed = 0
            for url in entries {
                let name = url.lastPathComponent
                let prefix = ".library-demo-", suffix = ".pending"
                guard name.hasPrefix(prefix), name.hasSuffix(suffix),
                      UUID(uuidString: String(name.dropFirst(prefix.count).dropLast(suffix.count))) != nil
                else { continue }
                var info = stat()
                guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { continue }
                #if canImport(Darwin)
                let newest = max(info.st_mtimespec.tv_sec, info.st_ctimespec.tv_sec)
                #else
                let newest = max(info.st_mtim.tv_sec, info.st_ctim.tv_sec)
                #endif
                guard now.timeIntervalSince1970 - Double(newest) > age else { continue }
                if (try? fileManager.removeItem(at: url)) != nil { removed += 1 }
            }
            return removed
        }
    }

    /// Copy original bytes to a hidden temporary file in the destination volume.
    /// A completed file becomes visible through a final non-overwriting rename.
    static func prepareDeckCopy(from source: URL, title: String, into directory: URL,
                                now: Date = Date(), identifier: UUID = UUID()) throws -> PreparedDeckCopy {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let sanitized = DeckLibrary.sanitizedName(title)
        var label = ""
        for character in sanitized {
            guard label.utf8.count + String(character).utf8.count <= 120 else { break }
            label.append(character)
        }
        if label.isEmpty { label = "Library Demo" }
        let suffix = timestamp(now) + "-" + identifier.uuidString
        let destination = directory.appendingPathComponent(label + "-" + suffix).appendingPathExtension("pptx")
        let staged = directory.appendingPathComponent(".library-demo-" + UUID().uuidString + ".pending")
        do {
            try manager.copyItem(at: source, to: staged)
            return PreparedDeckCopy(staged: staged, destination: destination)
        } catch {
            try? manager.removeItem(at: staged)
            throw error
        }
    }
}
