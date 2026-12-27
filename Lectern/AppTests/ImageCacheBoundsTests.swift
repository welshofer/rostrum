import SwiftUI
import Testing
@testable import Lectern

/// The two image caches — `DeckThumbnailStore` and `SlideRasterizer` — used to
/// be dictionaries with no eviction, so both grew for the life of the process.
/// These tests pin the structural fix: each cache has a hard entry cap it never
/// exceeds, the least-recently-used entry is the one dropped, and the warm-path
/// read a view makes in `body` is still synchronous.
@Suite struct ImageCacheBoundsTests {

    // MARK: - The bounded LRU cache itself

    /// Inserting past the cap never grows the cache beyond it, and the entries
    /// left standing are the most recently inserted.
    @Test func boundedCacheNeverExceedsItsCapacity() {
        var cache = BoundedCache<String, Int>(capacity: 3)
        for index in 0..<10 {
            cache.insert(index, forKey: "k\(index)")
            #expect(cache.count <= 3)
        }
        #expect(cache.count == 3)
        // The three most recently inserted survive; everything older is gone.
        #expect(cache.value(forKey: "k9") == 9)
        #expect(cache.value(forKey: "k8") == 8)
        #expect(cache.value(forKey: "k7") == 7)
        #expect(cache.value(forKey: "k0") == nil)
        #expect(cache.value(forKey: "k6") == nil)
    }

    /// A read counts as a use: the entry that was touched most recently survives
    /// the next insert, and the genuinely least-recently-used one is evicted.
    @Test func boundedCacheEvictsLeastRecentlyUsed() {
        var cache = BoundedCache<String, Int>(capacity: 3)
        cache.insert(1, forKey: "a")
        cache.insert(2, forKey: "b")
        cache.insert(3, forKey: "c")

        // Touch "a" so "b" is now the least-recently-used entry.
        #expect(cache.value(forKey: "a") == 1)

        // Inserting a fourth entry must evict "b", not the freshly-used "a".
        cache.insert(4, forKey: "d")

        #expect(cache.count == 3)
        #expect(cache.value(forKey: "b") == nil)   // evicted: least-recently-used
        #expect(cache.value(forKey: "a") == 1)     // survived: recently used
        #expect(cache.value(forKey: "c") == 3)     // survived
        #expect(cache.value(forKey: "d") == 4)     // survived: just inserted
    }

    /// Re-inserting a live key replaces it in place — the count does not grow,
    /// and the key is refreshed as most-recently-used rather than duplicated.
    @Test func boundedCacheReplacesExistingKeyInPlace() {
        var cache = BoundedCache<String, Int>(capacity: 2)
        cache.insert(1, forKey: "a")
        cache.insert(2, forKey: "b")
        cache.insert(99, forKey: "a")   // replace + promote "a"
        #expect(cache.count == 2)
        #expect(cache.value(forKey: "a") == 99)

        // "a" is now most-recently-used, so the next insert evicts "b".
        cache.insert(3, forKey: "c")
        #expect(cache.count == 2)
        #expect(cache.value(forKey: "b") == nil)
        #expect(cache.value(forKey: "a") == 99)
        #expect(cache.value(forKey: "c") == 3)
    }

    // MARK: - DeckThumbnailStore

    private static func deck() throws -> (url: URL, version: Date) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Cover-\(UUID().uuidString).pptx")
        try Data("deck".utf8).write(to: url)
        return (url, try #require(url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate))
    }

    /// Quick Look can fail while its Office renderer starts and succeed right after.
    @MainActor
    @Test func aCoverThatFailsAtFirstIsAskedForAgain() async throws {
        let deck = try Self.deck()
        defer { try? FileManager.default.removeItem(at: deck.url) }
        for succeedsOn in 1...4 {
            var attempts = 0
            let store = DeckThumbnailStore(capacity: 2, retryDelays: [.milliseconds(1), .milliseconds(1)]) { _, _, _ in
                attempts += 1
                return attempts == succeedsOn ? Image(systemName: "star") : nil
            }
            let image = await store.cover(url: deck.url, version: deck.version, key: "deck", width: 340, scale: 2)
            #expect((image != nil) == (succeedsOn <= 3))
            #expect(attempts == min(succeedsOn, 3) && store.cacheCount == (image == nil ? 0 : 1))
        }
    }

    @MainActor
    @Test func aCoverNobodyIsWaitingForIsNotAskedForAgain() async throws {
        let deck = try Self.deck()
        defer { try? FileManager.default.removeItem(at: deck.url) }
        var attempts = 0
        let store = DeckThumbnailStore(capacity: 2, retryDelays: [.seconds(60)]) { _, _, _ in attempts += 1; return nil }
        let caller = Task { await store.cover(url: deck.url, version: deck.version, key: "deck", width: 340, scale: 2) }
        while attempts == 0 { await Task.yield() }
        caller.cancel()
        #expect(await caller.value == nil && attempts == 1)
    }

    /// The key names one version of a file, so its picture must be of that one.
    @MainActor
    @Test(arguments: [true, false])
    func aFileThatWasReplacedOrDeletedMeanwhileHasNoCover(replaced: Bool) async throws {
        let deck = try Self.deck()
        defer { try? FileManager.default.removeItem(at: deck.url) }
        var attempts = 0
        let store = DeckThumbnailStore(capacity: 2, retryDelays: [.milliseconds(1), .milliseconds(1)]) { url, _, _ in
            attempts += 1
            guard replaced else { try? FileManager.default.removeItem(at: url); return nil }
            try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: url.path)
            return Image(systemName: "star")
        }
        #expect(await store.cover(url: deck.url, version: deck.version, key: "deck", width: 340, scale: 2) == nil)
        #expect(attempts == 1 && store.cacheCount == 0)
    }

    @MainActor
    @Test func thumbnailStoreStaysWithinItsCap() {
        let store = DeckThumbnailStore(capacity: 3)
        for index in 0..<8 {
            store.remember(Image(systemName: "\(index).circle"), forKey: "deck-\(index)")
            #expect(store.cacheCount <= 3)
        }
        #expect(store.cacheCount == 3)
        #expect(store.cached("deck-0") == nil)   // long since evicted
        #expect(store.cached("deck-7") != nil)   // most recent survives
    }

    @MainActor
    @Test func thumbnailStoreEvictsLeastRecentlyUsed() {
        let store = DeckThumbnailStore(capacity: 3)
        store.remember(Image(systemName: "a.circle"), forKey: "a")
        store.remember(Image(systemName: "b.circle"), forKey: "b")
        store.remember(Image(systemName: "c.circle"), forKey: "c")

        // Draw "a" again — the grid reading a visible card keeps it hot.
        #expect(store.cached("a") != nil)

        store.remember(Image(systemName: "d.circle"), forKey: "d")

        #expect(store.cacheCount == 3)
        #expect(store.cached("b") == nil)   // least-recently-used, evicted
        #expect(store.cached("a") != nil)   // recently drawn, survived
        #expect(store.cached("c") != nil)
        #expect(store.cached("d") != nil)
    }

    /// The behaviour that removed the scroll stutter: `cached(_:)` is a plain,
    /// synchronous read. This test is deliberately *not* `async` — it calls
    /// `cached(_:)` with no `await`, so it would fail to compile if that read
    /// ever became asynchronous.
    @MainActor
    @Test func thumbnailStoreCachedReturnsSynchronously() {
        let store = DeckThumbnailStore(capacity: 4)
        let key = DeckThumbnailStore.key(
            url: URL(fileURLWithPath: "/decks/hello.pptx"),
            version: Date(timeIntervalSince1970: 0),
            width: 320)
        store.remember(Image(systemName: "photo"), forKey: key)
        #expect(store.cached(key) != nil)
    }

    @MainActor
    @Test func thumbnailStoreKeyDistinguishesDisplayScale() {
        let url = URL(fileURLWithPath: "/decks/hello.pptx")
        let version = Date(timeIntervalSince1970: 42)
        let defaultScale = DeckThumbnailStore.key(url: url, version: version, width: 320)
        let scale1x = DeckThumbnailStore.key(url: url, version: version, width: 320, scale: 1)
        let scale2x = DeckThumbnailStore.key(url: url, version: version, width: 320, scale: 2)
        let scale3x = DeckThumbnailStore.key(url: url, version: version, width: 320, scale: 3)

        #expect(defaultScale == scale1x)
        #expect(scale1x != scale2x)
        #expect(scale2x != scale3x)
    }

    @MainActor
    @Test func deckThumbnailStoreReturnsNilWithoutCachingMissingFile() async {
        let store = DeckThumbnailStore(capacity: 2)
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("lectern-missing-\(UUID().uuidString).pptx")
        let key = DeckThumbnailStore.key(url: missing, version: .distantPast, width: 64)
        let image = await store.thumbnail(url: missing, key: key, width: 64, scale: 1)
        #expect(image == nil)
        #expect(store.cached(key) == nil)
        #expect(store.cacheCount == 0)
    }

    // MARK: - StyleThumbnailStore

    @MainActor
    @Test func styleThumbnailStoreStaysWithinItsCap() {
        let store = StyleThumbnailStore(capacity: 3)
        for index in 0..<8 {
            store.remember(Image(systemName: "\(index).circle"), forKey: "style-\(index)")
            #expect(store.cacheCount <= 3)
        }
        #expect(store.cacheCount == 3)
        #expect(store.cached("style-0") == nil)
        #expect(store.cached("style-7") != nil)
    }

    @MainActor
    @Test func styleThumbnailStoreEvictsLeastRecentlyUsed() {
        let store = StyleThumbnailStore(capacity: 3)
        store.remember(Image(systemName: "a.circle"), forKey: "a")
        store.remember(Image(systemName: "b.circle"), forKey: "b")
        store.remember(Image(systemName: "c.circle"), forKey: "c")

        #expect(store.cached("a") != nil)
        store.remember(Image(systemName: "d.circle"), forKey: "d")

        #expect(store.cacheCount == 3)
        #expect(store.cached("b") == nil)
        #expect(store.cached("a") != nil)
        #expect(store.cached("c") != nil)
        #expect(store.cached("d") != nil)
    }

    @MainActor
    @Test func styleThumbnailStoreCachedReturnsSynchronouslyAndKeyTracksMaxPixel() {
        #expect(StyleThumbnailStore.defaultCapacity == 180)
        let store = StyleThumbnailStore(capacity: 4)
        let url = URL(fileURLWithPath: "/styles/minimal.jpg")
        let key640 = StyleThumbnailStore.key(url: url, maxPixel: 640)
        let key320 = StyleThumbnailStore.key(url: url, maxPixel: 320)
        #expect(key640 != key320)
        store.remember(Image(systemName: "photo"), forKey: key640)
        #expect(store.cached(key640) != nil)
        #expect(store.cached(key320) == nil)
    }

    @MainActor
    @Test func styleThumbnailStoreReturnsNilWithoutCachingMissingFile() async {
        let store = StyleThumbnailStore(capacity: 2)
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("lectern-missing-style-\(UUID().uuidString).jpg")
        let image = await store.thumbnail(url: missing, maxPixel: 640)
        #expect(image == nil)
        #expect(store.cacheCount == 0)
    }

    // MARK: - SlideRasterizer (macOS only — the rasteriser does not exist on iOS)

    #if os(macOS)
    @MainActor
    @Test func rasterizerStaysWithinItsCap() {
        let rasterizer = SlideRasterizer(capacity: 3)
        for index in 0..<8 {
            rasterizer.remember(Image(systemName: "\(index).square"), forKey: .init(svg: "slide-\(index)", width: 1, height: 1))
            #expect(rasterizer.cacheCount <= 3)
        }
        #expect(rasterizer.cacheCount == 3)
        #expect(rasterizer.cached(.init(svg: "slide-0", width: 1, height: 1)) == nil)
        #expect(rasterizer.cached(.init(svg: "slide-7", width: 1, height: 1)) != nil)
    }

    @MainActor
    @Test func rasterizerEvictsLeastRecentlyUsed() {
        let rasterizer = SlideRasterizer(capacity: 3)
        rasterizer.remember(Image(systemName: "a.square"), forKey: .init(svg: "a", width: 1, height: 1))
        rasterizer.remember(Image(systemName: "b.square"), forKey: .init(svg: "b", width: 1, height: 1))
        rasterizer.remember(Image(systemName: "c.square"), forKey: .init(svg: "c", width: 1, height: 1))

        #expect(rasterizer.cached(.init(svg: "a", width: 1, height: 1)) != nil)   // touch "a"

        rasterizer.remember(Image(systemName: "d.square"), forKey: .init(svg: "d", width: 1, height: 1))

        #expect(rasterizer.cacheCount == 3)
        #expect(rasterizer.cached(.init(svg: "b", width: 1, height: 1)) == nil)   // least-recently-used, evicted
        #expect(rasterizer.cached(.init(svg: "a", width: 1, height: 1)) != nil)   // recently used, survived
        #expect(rasterizer.cached(.init(svg: "c", width: 1, height: 1)) != nil)
        #expect(rasterizer.cached(.init(svg: "d", width: 1, height: 1)) != nil)
    }
    #endif
}
