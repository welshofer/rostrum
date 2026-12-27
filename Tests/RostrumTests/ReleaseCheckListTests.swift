import Foundation
import Testing

@Suite struct ReleaseCheckListTests {
    /// SwiftPM only warns when a listed source is missing, so a moved or renamed
    /// file would otherwise drop out of the optimized run without a failure.
    @Test func everyFileListedForReleaseChecksExists() throws {
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let manifest = try String(contentsOf: tests.appendingPathComponent("../../Package.swift"), encoding: .utf8)
        let mode = try #require(manifest.range(of: "environment[\"ROSTRUM_RELEASE_CHECKS\"]"))
        let files = manifest[mode.upperBound...].split(separator: "\"").map(String.init)
            .filter { $0.hasSuffix(".swift") }
        #expect(files.count >= 8)
        for file in files {
            #expect(FileManager.default.fileExists(atPath: tests.appendingPathComponent(file).path), "\(file)")
        }
    }
}
