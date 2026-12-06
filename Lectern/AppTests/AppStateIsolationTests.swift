import Foundation
import Testing
import LecternCore
@testable import Lectern

@MainActor
@Suite struct AppStateIsolationTests {
    @Test func preferencesRemainInTheirInjectedDomainAcrossRelaunch() throws {
        let left = try AppStateTestContext(), right = try AppStateTestContext()
        defer { left.remove(); right.remove() }
        let keys = ["providerID", "model", "imageProviderID", "favoriteStyles", "recentStyles", "useSmartArt"]
        let standardBefore = snapshot(UserDefaults.standard, keys: keys)
        let rightBefore = snapshot(right.defaults, keys: keys)
        let app = left.app
        app.setModel(TextStrength.luna.modelID)
        app.selectStyle("first")
        app.selectStyle("second")
        app.toggleFavorite("second")
        app.setUseSmartArt(true)

        #expect(left.defaults.string(forKey: "providerID") == "openAI")
        #expect(left.defaults.string(forKey: "model") == TextStrength.luna.modelID)
        #expect(left.defaults.stringArray(forKey: "recentStyles") == ["second", "first"])
        #expect(left.defaults.stringArray(forKey: "favoriteStyles") == ["second"])
        #expect(left.defaults.bool(forKey: "useSmartArt"))
        let relaunched = left.makeApp()
        #expect(relaunched.providerID == .openAI && relaunched.model == TextStrength.luna.modelID)
        #expect(relaunched.imageProviderID == .openAI)
        #expect(relaunched.recents == ["second", "first"] && relaunched.favorites == ["second"])
        #expect(relaunched.useSmartArt)
        #expect(!app.hasKey && !app.hasImageKey && !relaunched.hasKey && !relaunched.hasImageKey)
        #expect(snapshot(right.defaults, keys: keys) == rightBefore)
        #expect(snapshot(UserDefaults.standard, keys: keys) == standardBefore)
    }

    @Test func libraryRefreshRenameAndDeleteUseOnlyTheInjectedLibrary() async throws {
        let left = try AppStateTestContext(), right = try AppStateTestContext()
        defer { left.remove(); right.remove() }
        let leftURL = left.libraryDirectory.appendingPathComponent("left.pptx")
        let rightURL = right.libraryDirectory.appendingPathComponent("right.pptx")
        try Data("left fixture".utf8).write(to: leftURL)
        try Data("right fixture".utf8).write(to: rightURL)
        await left.app.refreshLibrary().value
        await right.app.refreshLibrary().value
        #expect(left.app.library.map(\.url.standardizedFileURL) == [leftURL.standardizedFileURL])
        #expect(right.app.library.map(\.url.standardizedFileURL) == [rightURL.standardizedFileURL])
        let deck = try #require(left.app.library.first)
        left.app.renameInLibrary(deck, to: "renamed")
        await left.app.refreshLibrary().value
        #expect(left.app.renameProblem == nil)
        let renamed = try #require(left.app.library.first)
        #expect(renamed.url.standardizedFileURL == left.libraryDirectory.appendingPathComponent("renamed.pptx").standardizedFileURL)
        #expect(!FileManager.default.fileExists(atPath: leftURL.path))
        left.app.deleteFromLibrary(renamed)
        await left.app.refreshLibrary().value
        #expect(left.app.library.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: renamed.url.path))
        #expect(try Data(contentsOf: rightURL) == Data("right fixture".utf8))
        #expect(right.app.library.map(\.url.standardizedFileURL) == [rightURL.standardizedFileURL])
    }

    @Test func navigationAndInspectionAreIgnoredWhileGenerating() async throws {
        let context = try AppStateTestContext()
        defer { context.remove() }
        let app = context.app
        let probe = InvocationProbe()
        app.phase = .generating

        app.goHome()
        #expect(app.phase == .generating)

        app.startCreate()
        #expect(app.phase == .generating)

        app.chooseDeckToInspect()
        #expect(!app.isChoosingDeckToInspect)

        let task = app.inspect(deckAt: context.libraryDirectory.appendingPathComponent("blocked.pptx")) { _, _ in
            await probe.mark()
            throw CancellationError()
        }
        await task.value
        #expect(app.phase == .generating)
        #expect(await !probe.called)
    }

    private func snapshot(_ defaults: UserDefaults, keys: [String]) -> NSDictionary {
        var values: [String: Any] = [:]
        for key in keys { values[key] = defaults.object(forKey: key) ?? NSNull() }
        return values as NSDictionary
    }
}

private actor InvocationProbe {
    private(set) var called = false
    func mark() { called = true }
}
