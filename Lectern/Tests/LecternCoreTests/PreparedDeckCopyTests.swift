import Foundation
import Testing
import Rostrum
@testable import LecternCore

@Suite struct PreparedDeckCopyTests {
    private func fixture() throws -> (root: URL, source: URL, library: URL, bytes: Data) {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("PreparedDeck-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let bytes = try Presentation().serializedData(), source = root.appendingPathComponent("original.pptx")
        try bytes.write(to: source)
        return (root, source, root.appendingPathComponent("Library"), bytes)
    }
    @Test func preparedCopyIsHiddenThenListedAndReopensWithExactBytes() throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        let copy = try DeckStorage.prepareDeckCopy(from: f.source, title: "Cell appearance", into: f.library)
        defer { copy.discard() }
        #expect(DeckLibrary.decks(in: f.library).isEmpty)
        let saved = try copy.commit()
        #expect(saved.lastPathComponent == "Cell appearance.pptx")
        #expect(DeckLibrary.decks(in: f.library).map { $0.url.resolvingSymlinksInPath() } == [saved.resolvingSymlinksInPath()])
        #expect(try Data(contentsOf: saved) == f.bytes)
        #expect(throws: (any Error).self) { try copy.commit() }
        #expect(DeckLibrary.decks(in: f.library).count == 1)
        #expect(try Data(contentsOf: f.source) == f.bytes)
        #expect(try Presentation(contentsOf: saved).serializedData() == f.bytes)
    }
    @Test func repeatedSavesAreNumberedAndNeverReplaceAnEarlierDeck() throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        // Two copies are staged before either is saved, as two runs that finish
        // together would be: choosing the name while staging would collide.
        let first = try DeckStorage.prepareDeckCopy(from: f.source, title: "Same demo", into: f.library)
        let second = try DeckStorage.prepareDeckCopy(from: f.source, title: "Same demo", into: f.library)
        let saved = try first.commit()
        let userEdited = Data("existing user edit".utf8)
        try userEdited.write(to: saved)
        let third = try DeckStorage.prepareDeckCopy(from: f.source, title: "Same demo", into: f.library)
        let later = try [second.commit(), third.commit()]
        #expect(([saved] + later).map(\.lastPathComponent) == ["Same demo.pptx", "Same demo 2.pptx", "Same demo 3.pptx"])
        #expect(try Data(contentsOf: saved) == userEdited)
        for url in later { #expect(try Data(contentsOf: url) == f.bytes) }
        #expect(DeckLibrary.decks(in: f.library).count == 3)

        // A deleted deck leaves a gap that both of these saw. The one that
        // finds it filled goes past the numbers already in use.
        try FileManager.default.removeItem(at: saved)
        let gap = try [1, 2].map { _ in try DeckStorage.prepareDeckCopy(from: f.source, title: "same demo", into: f.library) }
        #expect(try gap.map { try $0.commit().lastPathComponent } == ["same demo.pptx", "same demo 4.pptx"])
    }

    /// Checking for a name and then renaming lets two saves land on one file.
    @Test func savesAtTheSameMomentEachKeepTheirOwnFile() async throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        for round in 0..<20 {
            let library = f.root.appendingPathComponent("Round \(round)")
            let copies = try (0..<8).map { _ in try DeckStorage.prepareDeckCopy(from: f.source, title: "Rush", into: library) }
            let saved = try await withThrowingTaskGroup(of: URL.self) { group in
                for copy in copies { group.addTask { try copy.commit() } }
                return try await group.reduce(into: Set<String>()) { $0.insert($1.lastPathComponent) }
            }
            #expect(saved.count == 8 && DeckLibrary.decks(in: library).count == 8)
        }
    }

    /// Anything with the name counts as taken, even a link to nowhere.
    @Test func aBrokenLinkWithTheNameIsLeftAlone() throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        let staged = try DeckStorage.prepareDeckCopy(from: f.source, title: "Linked", into: f.library)
        let link = f.library.appendingPathComponent("Linked.pptx")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: f.root.appendingPathComponent("gone.pptx"))
        #expect(try staged.commit().lastPathComponent == "Linked 2.pptx")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == f.root.appendingPathComponent("gone.pptx").path)
        #expect(try DeckStorage.prepareDeckCopy(from: f.source, title: "Linked", into: f.library).commit().lastPathComponent == "Linked 3.pptx")
    }
    @Test func discardAndCopyFailureLeaveNoListedOrTemporaryDecks() throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        let prepared = try DeckStorage.prepareDeckCopy(from: f.source, title: "Cancelled", into: f.library)
        prepared.discard()
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.library.path).isEmpty)
        #expect(throws: (any Error).self) {
            try DeckStorage.prepareDeckCopy(from: f.root.appendingPathComponent("missing.pptx"), title: "Missing", into: f.library)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.library.path).isEmpty)
        #expect(try Data(contentsOf: f.source) == f.bytes)
    }
    @Test func unsafeAndLongTitlesStayInsideTheLibraryAndVisible() throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        for title in ["../folder:bad\\name", String(repeating: "🎨", count: 150), "..."] {
            let pending = try DeckStorage.prepareDeckCopy(from: f.source, title: title, into: f.library)
            let url = try pending.commit()
            // Foundation may retain different directory hints (and trailing
            // slashes) on Linux; containment concerns the filesystem path.
            #expect(url.deletingLastPathComponent().standardizedFileURL.path == f.library.standardizedFileURL.path)
            #expect(!url.lastPathComponent.hasPrefix(".") && url.lastPathComponent.utf8.count < 255)
            #expect(try Data(contentsOf: url) == f.bytes)
        }
        #expect(DeckLibrary.decks(in: f.library).count == 3)
    }
    @Test func pruneAbandonedRemovesOnlyStalePendingFiles() throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        let manager = FileManager.default, now = Date().addingTimeInterval(2 * 86_400)
        try manager.createDirectory(at: f.library, withIntermediateDirectories: true)
        let stale = f.library.appendingPathComponent(".library-demo-\(UUID().uuidString).pending")
        let fresh = f.library.appendingPathComponent(".library-demo-\(UUID().uuidString).pending")
        let deck = f.library.appendingPathComponent("keep.pptx")
        let other = f.library.appendingPathComponent(".library-demo-not-ours.pending")
        for url in [stale, fresh, deck, other] { try Data("x".utf8).write(to: url) }
        let old = now.addingTimeInterval(-2 * 86_400)
        for url in [stale, deck, other] { try manager.setAttributes([.modificationDate: old], ofItemAtPath: url.path) }
        try manager.setAttributes([.modificationDate: now], ofItemAtPath: fresh.path)
        #expect(DeckStorage.PreparedDeckCopy.pruneAbandoned(in: f.library, now: now) == 1)
        #expect(!manager.fileExists(atPath: stale.path))
        #expect(manager.fileExists(atPath: fresh.path))
        #expect(manager.fileExists(atPath: deck.path))
        #expect(manager.fileExists(atPath: other.path))
        #expect(DeckStorage.PreparedDeckCopy.pruneAbandoned(in: f.library, now: now) == 0)
    }
    @Test func pruningCannotRemoveAFreshlyPreparedCopyOfAnOldFile() throws {
        let f = try fixture(); defer { try? FileManager.default.removeItem(at: f.root) }
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 0)],
                                              ofItemAtPath: f.source.path)
        let copy = try DeckStorage.prepareDeckCopy(from: f.source, title: "Kept", into: f.library)
        #expect(DeckStorage.PreparedDeckCopy.pruneAbandoned(in: f.library) == 0)
        #expect(try Data(contentsOf: copy.commit()) == f.bytes)
    }
    @Test func pruneAbandonedOnMissingDirectoryReturnsZero() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("Missing-" + UUID().uuidString)
        #expect(DeckStorage.PreparedDeckCopy.pruneAbandoned(in: missing) == 0)
    }
}
