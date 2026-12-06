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

    @Test func clearPDFAndReplacementIgnoreStaleExtractionAndGateGeneration() async throws {
        let context = try AppStateTestContext()
        defer { context.remove() }
        let app = context.app
        let first = ControlledPDFExtractor()
        let firstURL = context.libraryDirectory.appendingPathComponent("first.pdf")
        let firstSource = PDFGrounding.Source(name: "first.pdf", text: "stale text", pageCount: 1, truncated: false)

        let firstTask = Task {
            await app.attachPDF(firstURL) { _ in await first.run() }
        }
        await first.waitUntilStarted()
        #expect(app.groundingLoading)
        #expect(!app.canGenerate)
        app.phase = .compose
        app.generate()
        #expect(app.phase == .compose)

        // Clearing while extraction is in flight resets groundingLoading immediately
        // and prevents the stale extraction from repopulating grounding later.
        app.clearPDF()
        #expect(!app.groundingLoading)
        #expect(app.grounding == nil)
        await first.finish(firstSource)
        await firstTask.value
        #expect(await first.observedCancellation)
        #expect(app.grounding == nil)
        #expect(!app.groundingLoading)

        // Replacing an in-flight extraction with a newer one keeps only the newer result.
        let slow = ControlledPDFExtractor(), fast = ControlledPDFExtractor()
        let slowSource = PDFGrounding.Source(name: "slow.pdf", text: "old", pageCount: 1, truncated: false)
        let fastSource = PDFGrounding.Source(name: "fast.pdf", text: "fresh", pageCount: 2, truncated: false)
        let slowTask = Task {
            await app.attachPDF(context.libraryDirectory.appendingPathComponent("slow.pdf")) { _ in await slow.run() }
        }
        await slow.waitUntilStarted()
        let fastTask = Task {
            await app.attachPDF(context.libraryDirectory.appendingPathComponent("fast.pdf")) { _ in await fast.run() }
        }
        await fast.waitUntilStarted()
        await fast.finish(fastSource)
        await fastTask.value
        await slow.finish(slowSource)
        await slowTask.value
        #expect(app.grounding == fastSource)
        #expect(!app.groundingLoading)
    }

    @Test func deleteProblemSurfacesErrorAndEffectiveLibraryDirectoryMatchesInjection() async throws {
        let context = try AppStateTestContext()
        defer { context.remove() }
        let failingApp = AppState(
            skipKeychain: true,
            defaults: context.defaults,
            libraryDirectory: context.libraryDirectory,
            deletingDeck: { _ in throw CocoaError(.fileWriteNoPermission) }
        )
        #expect(failingApp.effectiveLibraryDirectory.standardizedFileURL == context.libraryDirectory.standardizedFileURL)
        let deck = DeckFile(
            url: context.libraryDirectory.appendingPathComponent("locked.pptx"),
            name: "locked",
            modified: Date(),
            byteCount: 16
        )
        failingApp.deleteFromLibrary(deck)
        #expect(failingApp.deleteProblem != nil)
    }

    @Test func loadStylesCoalescesConcurrentCallsAndSkipsStaleRecents() async throws {
        let context = try AppStateTestContext()
        defer { context.remove() }
        context.defaults.set(["removed-style", "sunflower"], forKey: "recentStyles")
        let app = context.makeApp()
        let loader = ControlledStyleLoader()
        let url = context.libraryDirectory.appendingPathComponent("design.md")
        let catalog = [
            Style(slug: "nordic", name: "Nordic", designURL: url),
            Style(slug: "sunflower", name: "Sunflower", designURL: url),
        ]

        let first = Task { await app.loadStyles { await loader.load() } }
        await loader.waitUntilStarted()
        let second = Task { await app.loadStyles { await loader.load() } }
        await loader.finish(catalog)
        await first.value
        await second.value

        #expect(await loader.calls == 1)
        #expect(app.selectedStyleSlug == "sunflower")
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

private actor ControlledStyleLoader {
    private var continuation: CheckedContinuation<[Style], Never>?
    private var startedWaiters: [CheckedContinuation<Void, Never>] = []
    private var started = false
    private(set) var calls = 0

    func load() async -> [Style] {
        calls += 1
        return await withCheckedContinuation { cont in
            continuation = cont
            started = true
            for waiter in startedWaiters { waiter.resume() }
            startedWaiters.removeAll()
        }
    }

    func waitUntilStarted() async {
        if started { return }
        await withCheckedContinuation { startedWaiters.append($0) }
    }

    func finish(_ styles: [Style]) {
        continuation?.resume(returning: styles)
        continuation = nil
    }
}

private actor ControlledPDFExtractor {
    private var continuation: CheckedContinuation<PDFGrounding.Source?, Never>?
    private var startedWaiters: [CheckedContinuation<Void, Never>] = []
    private var started = false
    private(set) var observedCancellation = false

    func run() async -> PDFGrounding.Source? {
        defer { observedCancellation = Task.isCancelled }
        return await withCheckedContinuation { cont in
            continuation = cont
            started = true
            for waiter in startedWaiters { waiter.resume() }
            startedWaiters.removeAll()
        }
    }

    func waitUntilStarted() async {
        if started { return }
        await withCheckedContinuation { startedWaiters.append($0) }
    }

    func finish(_ value: PDFGrounding.Source?) {
        continuation?.resume(returning: value)
        continuation = nil
    }
}
