import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Local accepted content and assets, never credentials or the original prompt.
/// A snapshot can reproduce a render without a network request or file grants.
public struct RenderSnapshot: Codable, Sendable {
    public static let maximumSnapshotBytes = 256 * 1024 * 1024

    public var deck: DeckIR
    public var images: [String: Data]
    public var design: String?
    public var templateData: Data?
    public var templateName: String?
    public var masterID: String?
    public var notesEnabled: Bool
    public var useSmartArt: Bool

    public init(deck: DeckIR, images: [String: Data] = [:], design: String? = nil,
                template: PowerPointTemplate? = nil, notesEnabled: Bool = true, useSmartArt: Bool = false) {
        self.deck = deck; self.images = images; self.design = design
        templateData = template?.data; templateName = template?.name; masterID = template?.selectedMasterID
        self.notesEnabled = notesEnabled; self.useSmartArt = useSmartArt
    }

    public func template() throws -> PowerPointTemplate? {
        guard let templateData else { return nil }
        var value = try PowerPointTemplate(data: templateData, name: templateName ?? "Saved template")
        if let masterID {
            guard value.masters.contains(where: { $0.id == masterID }) else {
                throw DeckTemplateError.invalid("The saved snapshot references an unknown slide master.")
            }
            value.selectedMasterID = masterID
        }
        return value
    }

    public func save(in directory: URL) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("render-session-\(UUID().uuidString).json")
        let data = try JSONEncoder().encode(self)
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        let tempURL = directory.appendingPathComponent(".render-session-\(UUID().uuidString).tmp")
        let descriptor = open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.close()
        } catch {
            try? handle.close()
            try? fm.removeItem(at: tempURL)
            throw error
        }
        if rename(tempURL.path, url.path) != 0 {
            let code = errno
            try? fm.removeItem(at: tempURL)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
        #endif
        return url
    }

    public static func load(_ url: URL) throws -> RenderSnapshot {
        try load(url, maximumBytes: maximumSnapshotBytes)
    }

    static func load(_ url: URL, maximumBytes: Int) throws -> RenderSnapshot {
        try Task.checkCancellation()
        guard url.isFileURL else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        guard maximumBytes > 0 else {
            throw CocoaError(.fileReadTooLarge)
        }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if let fileSize = values.fileSize, fileSize > maximumBytes {
            throw CocoaError(.fileReadTooLarge)
        }
        let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else {
            let code = errno
            close(descriptor)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            close(descriptor)
            throw CocoaError(.fileReadCorruptFile)
        }
        if info.st_size > Int64(maximumBytes) {
            close(descriptor)
            throw CocoaError(.fileReadTooLarge)
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var data = Data()
        let limitPlusOne = maximumBytes < Int.max ? maximumBytes + 1 : Int.max
        let chunkSize = min(1_048_576, limitPlusOne)
        while data.count <= maximumBytes {
            try Task.checkCancellation()
            let remaining = limitPlusOne - data.count
            guard remaining > 0 else { break }
            guard let chunk = try handle.read(upToCount: min(chunkSize, remaining)), !chunk.isEmpty else {
                break
            }
            data.append(chunk)
        }
        guard data.count <= maximumBytes else {
            throw CocoaError(.fileReadTooLarge)
        }
        return try JSONDecoder().decode(Self.self, from: data)
    }
}
