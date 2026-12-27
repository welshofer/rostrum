import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public extension DeckStorage {
    /// A finished deck that is not listed until its owner accepts the operation.
    /// Prepare off-main, then commit only after checking the current run token.
    /// Discard abandoned work; neither operation changes the source document.
    struct PreparedDeckCopy: Sendable {
        private let staged: URL
        private let directory: URL
        private let name: String

        fileprivate init(staged: URL, directory: URL, name: String) {
            self.staged = staged; self.directory = directory; self.name = name
        }

        private static func fileName(_ name: String, _ number: Int) -> String {
            (number == 1 ? name : "\(name) \(number)") + ".pptx"
        }

        /// Lists the folder once, however many copies it already holds. Ignores
        /// case: iOS tells `Review` and `review` apart, a Mac or OneDrive does not.
        private static func freeNumber(for name: String, in directory: URL, from start: Int) -> Int {
            let entries = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
            let taken = Set(entries.map { $0.lowercased() })
            var number = start
            while taken.contains(fileName(name, number).lowercased()) { number += 1 }
            return number
        }

        /// List the deck under the first free name: `Title`, then `Title 2`.
        ///
        /// The name is settled here rather than while copying, because another
        /// save can finish in between.
        @discardableResult
        public func commit() throws -> URL {
            // One save at a time finds a name and takes it.
            Self.naming.lock(); defer { Self.naming.unlock() }
            var number = 1
            while true {
                number = Self.freeNumber(for: name, in: directory, from: number)
                let destination = directory.appendingPathComponent(Self.fileName(name, number))
                if try Self.publish(staged, as: destination) { return destination }
                number += 1   // another program took it in the meantime
            }
        }

        private static let naming = NSLock()

        /// Give the finished file its name in one step that fails when the name
        /// is taken. FileManager looks first and renames second, so a deck saved
        /// in between would be silently replaced.
        ///
        /// - Returns: false when something with that name already exists.
        private static func publish(_ staged: URL, as destination: URL) throws -> Bool {
            func attempt(_ operation: (UnsafePointer<CChar>, UnsafePointer<CChar>) -> Int32) -> Int32 {
                staged.withUnsafeFileSystemRepresentation { from in
                    destination.withUnsafeFileSystemRepresentation { to in
                        guard let from, let to else { return EINVAL }
                        return operation(from, to) == 0 ? 0 : errno
                    }
                }
            }
            var code = ENOTSUP
            #if canImport(Darwin)
            code = attempt { renamex_np($0, $1, UInt32(RENAME_EXCL)) }
            #endif
            if code == ENOTSUP {
                // A new hard link never replaces anything either.
                code = attempt { link($0, $1) }
                if code == 0 {
                    // If this fails, what is left is hidden and pruned later.
                    try? FileManager.default.removeItem(at: staged)
                } else if [ENOTSUP, EOPNOTSUPP, EPERM, ENOSYS].contains(code) {
                    // exFAT drives have neither.
                    do { try FileManager.default.moveItem(at: staged, to: destination); code = 0 }
                    catch CocoaError.fileWriteFileExists { code = EEXIST }
                }
            }
            if code == 0 || code == EEXIST { return code == 0 }
            throw CocoaError(code == EACCES ? .fileWriteNoPermission : .fileWriteUnknown, userInfo: [
                NSFilePathErrorKey: destination.path,
                NSUnderlyingErrorKey: POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO),
            ])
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
    static func prepareDeckCopy(from source: URL, title: String, into directory: URL) throws -> PreparedDeckCopy {
        let sanitized = DeckLibrary.sanitizedName(title)
        var label = ""
        for character in sanitized {
            guard label.utf8.count + String(character).utf8.count <= 120 else { break }
            label.append(character)
        }
        return try prepareDeck(named: label.isEmpty ? "Library Demo" : label, in: directory) {
            try FileManager.default.copyItem(at: source, to: $0)
        }
    }

    /// Write a deck to a hidden temporary file in the folder it belongs in.
    /// `name` must already be fit for a file: see `DeckLibrary.fileName`.
    internal static func prepareDeck(named name: String, in directory: URL, write: (URL) throws -> Void) throws -> PreparedDeckCopy {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let staged = directory.appendingPathComponent(".library-demo-" + UUID().uuidString + ".pending")
        do {
            try write(staged)
            return PreparedDeckCopy(staged: staged, directory: directory, name: name)
        } catch {
            try? manager.removeItem(at: staged)
            throw error
        }
    }
}
