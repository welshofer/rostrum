import Foundation
import Observation
import LecternCore

struct LibraryStartupPaths: Sendable {
    let library: URL
    let legacy: URL?
    let diagnostics: URL
}

// The app's single source of truth (@Observable — views observe it directly, no
// ViewModels). Wired to the tested LecternCore pipeline. There is NO mock
// provider: generation requires a real key (invariant I1: key lives only in the
// Keychain). Runs off-main for catalog, PDF, network, and rendering (I6).
@MainActor
@Observable
final class AppState {
    /// The typed error behind `.failed`, so the failure screen can offer the
    /// recovery that fits instead of one button back to the form. `describe`
    /// already knows which error occurred and then flattens it to a String;
    /// this keeps the original alongside it.
    private(set) var lastFailure: LecternError?

    /// What the failure screen is reporting. A deck that would not open and a
    /// deck that could not be written need different next steps, and only the
    /// second one should ever offer to generate again.
    enum FailureSource { case generation, inspection }
    private(set) var failureSource: FailureSource = .generation

    /// The app has two errands, and the first screen is where you say which.
    ///
    /// `inspected` carries no payload: the inspection is held beside it rather
    /// than inside, because `Phase` is `Equatable` and drives a SwiftUI
    /// `.animation(value:)` that compares it on every pass. A deck's whole
    /// outline — every paragraph of every slide — is not something to compare
    /// on the render path.
    enum Phase: Equatable {
        case home
        case compose, generating
        case result(DeckResult)
        case failed(String)
        case inspecting, inspected
    }
    /// Every way out of a generation changes the phase, so holding the device
    /// awake from here cannot miss one.
    var phase: Phase = .home {
        didSet { holdDeviceAwake(phase == .generating) }
    }
    @ObservationIgnored private var letDeviceSleep: (() -> Void)?

    private func holdDeviceAwake(_ generating: Bool) {
        if generating {
            if letDeviceSleep == nil { letDeviceSleep = generationActivity.begin() }
        } else if let release = letDeviceSleep {
            letDeviceSleep = nil
            release()
        }
    }
    private(set) var recoveryURL: URL?
    private(set) var recoverySourceURL: URL?

    // MARK: Compose form
    /// The audience personas, after the neutral default. The generator receives
    /// the selected label verbatim.
    static let audiences = [
        "General", "Executives", "Investors", "Government", "Customers",
        "Colleagues", "Students & Educators", "Conference / Public",
    ]
    static let goals = ["inform", "persuade", "entertain", "inspire"]
    static let slideCounts = 3...40

    /// Never written to disk: what a deck is about can be confidential. The
    /// choices below are only how someone likes their decks, so they are.
    var prompt = ""
    var audience = "General" { didSet { preferences.set(audience, forKey: Keys.audience) } }
    var goal = "inform" { didSet { preferences.set(goal, forKey: Keys.goal) } }
    var slideCount = 12 { didSet { if remembersSlideCount { preferences.set(slideCount, forKey: Keys.slideCount) } } }
    @ObservationIgnored private var remembersSlideCount = true
    var includeNotes = true { didSet { preferences.set(includeNotes, forKey: Keys.includeNotes) } }
    let templateSelection = TemplateSelectionModel()
    private var templateImportRevision = UUID()

    /// Render diagrams (process/cycle/layers) as native PowerPoint SmartArt when
    /// on; as styled shapes when off. Default off — SmartArt is opt-in.
    private(set) var useSmartArt = false

    // MARK: Provider + model (non-secret prefs persisted; key stays in Keychain)
    private(set) var providerID: ProviderID = .openAI
    private(set) var model = TextStrength.sol.modelID
    private(set) var reasoningEffort: ReasoningEffort = .medium
    var textStrength: TextStrength { TextStrength.resolve(modelID: model) }
    private let preferences: UserDefaults
    private var keyRevision = UUID()
    private var imageKeyRevision = UUID()
    private(set) var hasKey = false
    private(set) var keyStorageUnavailable = false

    enum KeyStatus: Equatable { case unknown, validating, valid(Int), invalid(String) }
    private(set) var keyStatus: KeyStatus = .unknown

    enum ImageKeyStatus: Equatable { case unknown, validating, valid, invalid(String) }
    private(set) var imageKeyStatus: ImageKeyStatus = .unknown {
        didSet { if imageKeyStatus != .validating { settledImageKeyStatus = imageKeyStatus } }
    }
    /// The status before the check under way, to go back to when it is stopped.
    private var settledImageKeyStatus: ImageKeyStatus = .unknown

    // MARK: Optional image provider (§image grounding)
    private(set) var imageProviderID: ImageProviderID = .openAI
    private(set) var imageModel: ImageModel = .flare
    private(set) var imageQuality: ImageQuality = .auto
    private(set) var hasImageKey = false
    private(set) var imageKeyStorageUnavailable = false

    // MARK: Style catalog
    var styles: [Style] = []
    @ObservationIgnored private var styleLoadTask: Task<[Style], Never>?
    var selectedStyleSlug: String?
    var selectedTemplate: PowerPointTemplate?
    private(set) var templateLoading = false
    private(set) var templateError: String?
    var favorites: Set<String> = []
    private(set) var recents: [String] = []
    var selectedStyle: Style? { styles.first { $0.slug == selectedStyleSlug } }

    // MARK: PDF grounding (§7.4)
    private(set) var grounding: PDFGrounding.Source?
    private(set) var groundingLoading = false
    private(set) var groundingError: String?
    @ObservationIgnored private var groundingImportRevision = UUID()
    @ObservationIgnored private var groundingTask: Task<(source: PDFGrounding.Source?, problem: String), Never>?

    // MARK: Library — the decks already on disk
    private(set) var library: [DeckFile] = []
    private(set) var isRefreshingLibrary = false
    private var libraryTask: Task<Void, Never>?
    private var libraryRuns = RunGate()
    private(set) var libraryRevision = UUID()
    private var startupWork: Task<Int, Never>?
    private var publishedStartup = false
    /// Whether the library sheet is up. On `AppState` rather than local view
    /// state so the menu bar can open it from anywhere, which is the whole
    /// point of having a menu item for it.
    var isShowingLibrary = false
    /// Set once, when decks were actually relocated, so the move is not
    /// something the user has to discover. Cleared when they dismiss it.
    private(set) var migrationNotice: String?

    func dismissMigrationNotice() { migrationNotice = nil }

    /// Actual app-run demos become durable library documents. Core recipe runs
    /// remain diagnostics-only unless this app boundary explicitly requests it.
    @discardableResult
    func runLibraryDemos(_ ids: [LibraryDemoID], model: LibraryLabModel, in directory: URL? = nil) -> Task<Void, Never> {
        let parent = directory ?? (injectedDiagnosticsDirectory ?? Self.diagnosticsDirectory())
            .appendingPathComponent("Library Lab", isDirectory: true)
        return model.run(ids, in: parent, savingTo: libraryDirectory) { [weak self] _ in
            self?.refreshLibrary()
        }
    }

    @discardableResult
    func retrySavingLibraryDemo(_ result: LibraryLabResult, model: LibraryLabModel) -> Task<Void, Never> {
        model.retrySave(result, to: libraryDirectory) { [weak self] _ in
            self?.refreshLibrary()
        }
    }

    func acceptRecoveredDeck(_ result: DeckResult) {
        phase = .result(result)
        recoveryURL = result.recoveryURL; recoverySourceURL = result.url
        preferences.set(result.recoveryURL?.path, forKey: "renderRecoverySnapshot")
        preferences.set(result.url.path, forKey: "renderRecoverySource")
        refreshLibrary()
    }

    /// Import a previously saved render session without touching model settings.
    func importRenderSnapshot(_ url: URL) async throws {
        let directory = injectedDiagnosticsDirectory ?? Self.diagnosticsDirectory()
        let copied = try await Task.detached {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let saved = try RenderSnapshot.load(url)
            return try saved.save(in: directory)
        }.value
        // Someone who moved on, or chose another file, is not offered this one.
        try Task.checkCancellation()
        recoveryURL = copied; recoverySourceURL = nil
        preferences.set(copied.path, forKey: "renderRecoverySnapshot")
        preferences.removeObject(forKey: "renderRecoverySource")
    }

    /// Launch work that has no business on the launch path.
    ///
    /// Called from the first `.task`, not `init`. The migration is a directory
    /// listing and up to a few dozen renames; on the main actor during `init`
    /// that is filesystem I/O between the user and their first frame, for a
    /// job that is a no-op on every launch after the first.
    func start() async {
        // Share filesystem preparation across overlapping view tasks. Once a
        // migration has begun it finishes safely; cancellation suppresses this
        // caller's publication rather than racing another migration against it.
        let work: Task<Int, Never>
        if let existing = startupWork {
            work = existing
        } else {
            let library = injectedLibraryDirectory
            let legacy = injectedLegacyDirectory
            let diagnostics = injectedDiagnosticsDirectory
            let prepare = preparingLibrary
            let created = Task.detached(priority: .utility) {
                let paths = LibraryStartupPaths(library: library ?? Self.decksDirectory(),
                    legacy: legacy ?? Self.legacyDecksDirectory(),
                    diagnostics: diagnostics ?? Self.diagnosticsDirectory())
                return await prepare(paths)
            }
            startupWork = created
            work = created
        }
        let moved = await work.value
        guard !Task.isCancelled else { return }
        if !publishedStartup, moved > 0 {
            migrationNotice = "Moved \(moved) deck\(moved == 1 ? "" : "s") to Documents › Lectern."
        }
        publishedStartup = true
        // Rejected drafts carry the prompt and whatever was lifted from an
        // attached PDF. Useful while a failure is being looked at; a liability
        // once it is not.
        if let path = preferences.string(forKey: "renderRecoverySnapshot"), FileManager.default.fileExists(atPath: path) {
            recoveryURL = URL(fileURLWithPath: path)
            if let source = preferences.string(forKey: "renderRecoverySource"), FileManager.default.fileExists(atPath: source) {
                recoverySourceURL = URL(fileURLWithPath: source)
            }
        }
        await refreshLibraryAndWait()
    }

    /// Directory enumeration and metadata reads can block on local/cloud
    /// storage. Run them off-main; only the newest uncancelled scan publishes.
    @discardableResult
    func refreshLibrary() -> Task<Void, Never> {
        libraryTask?.cancel()
        let run = libraryRuns.begin()
        let injectedDirectory = injectedLibraryDirectory
        let read = readingLibrary
        isRefreshingLibrary = true
        let work = Task.detached(priority: .userInitiated) { [self] in
            guard !Task.isCancelled else {
                await self.finishLibraryRefresh(nil, run: run)
                return
            }
            let directory = injectedDirectory ?? Self.decksDirectory()
            let decks = await read(directory)
            await self.finishLibraryRefresh(Task.isCancelled ? nil : decks, run: run)
        }
        libraryTask = work
        return work
    }

    /// SwiftUI task cancellation also cancels its owned refresh request.
    func refreshLibraryAndWait() async {
        guard !Task.isCancelled else { return }
        let work = refreshLibrary()
        await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
    }

    private func finishLibraryRefresh(_ decks: [DeckFile]?, run: Int) {
        guard libraryRuns.isCurrent(run) else { return }
        let cancelled = libraryTask?.isCancelled ?? true
        libraryRuns.abandon()
        libraryTask = nil
        isRefreshingLibrary = false
        guard !cancelled, let decks else { return }
        var prior: [URL: DeckFile] = [:]
        for deck in library { prior[deck.url] = deck }
        var current: [URL: DeckFile] = [:]
        for deck in decks { current[deck.url] = deck }
        libraryRevision = UUID()
        library = decks
        slideCounts = slideCounts.filter { prior[$0.key] == current[$0.key] && current[$0.key] != nil }
    }

    /// Slide counts, keyed by deck. The list view shows them in a column, which
    /// needs every value up front rather than one per row as it scrolls — and
    /// reading one is now a single zip entry, so filling the whole library is
    /// cheap enough to do on a refresh.
    private(set) var slideCounts: [URL: Int] = [:]

    func loadSlideCounts() async {
        await loadSlideCounts(for: library) {
            await DeckCardIndex.shared.card(for: $0)?.slideCount
        }
    }

    /// Fan the reads out instead of awaiting them one at a time.
    ///
    /// The old serial loop paid two costs per deck: each `DeckCardIndex` read
    /// hopped off the main actor and back, and every assignment to
    /// `slideCounts` invalidated every observing card, re-rendering the whole
    /// list once per deck. Here the reads run concurrently, land in one local
    /// dictionary, and `slideCounts` is mutated a single time at the end.
    ///
    /// The concurrency ceiling that keeps a library of ninety-megabyte decks
    /// from oversubscribing the machine lives inside `DeckCardIndex`,
    /// deliberately, and is left untouched — this only stops the reads from
    /// serialising on the main actor. Decks already counted are skipped, and a
    /// `nil` reading leaves that deck without a count, exactly as before.
    ///
    /// `reading` is injected so a test can supply its own counts and observe
    /// that the reads overlap; production passes the `DeckCardIndex.shared`
    /// read. Everything captured into the group is `Sendable` — `DeckFile` is,
    /// and no `FileManager` is captured.
    func loadSlideCounts(
        for decks: [DeckFile],
        reading count: @Sendable @escaping (DeckFile) async -> Int?
    ) async {
        let revision = libraryRevision
        let pending = decks.filter { slideCounts[$0.url] == nil }
        guard !pending.isEmpty else { return }

        var counts: [URL: Int] = [:]
        await withTaskGroup(of: (URL, Int?).self) { group in
            for deck in pending {
                group.addTask { (deck.url, await count(deck)) }
            }
            for await (url, slideCount) in group {
                if let slideCount { counts[url] = slideCount }
            }
        }

        guard !Task.isCancelled, libraryRevision == revision, !counts.isEmpty else { return }
        slideCounts.merge(counts) { _, new in new }
    }

    /// The last delete that failed, for the view to show and then clear.
    var deleteProblem: String?

    func deleteFromLibrary(_ deck: DeckFile) {
        do {
            try deletingDeck(deck)
            deleteProblem = nil
        } catch {
            deleteProblem = Self.describe(error)
        }
        refreshLibrary()
    }

    /// The last rename that failed, for the view to show and then clear. A
    /// rename that silently does nothing is worse than one that explains why.
    var renameProblem: String?

    func renameInLibrary(_ deck: DeckFile, to name: String) {
        do {
            try DeckLibrary.rename(deck, to: name)
            renameProblem = nil
        } catch {
            renameProblem = Self.describe(error)
        }
        refreshLibrary()
    }

    // MARK: Generating progress
    var stage = ""
    var drafted = 0
    var total = 0
    var progressNoun = "slides"          // "slides" while drafting, "images" while illustrating
    private var task: Task<Void, Never>?
    /// Which generation the UI is currently showing. A cancelled task's
    /// continuation runs after `cancel()` returns, so every write it makes is
    /// checked against this first — see `RunGate`.
    private var runs = RunGate()

    // Explicit dependencies keep tests out of the user's preferences, keychain
    // and document library; omitted arguments preserve the app's usual behavior.
    let isTestSession: Bool
    private let credentials: CredentialStore
    private let injectedLibraryDirectory: URL?
    private let injectedLegacyDirectory: URL?
    private let injectedDiagnosticsDirectory: URL?
    private let deletingDeck: (DeckFile) throws -> Void
    private let readingLibrary: @Sendable (URL) async -> [DeckFile]
    private let preparingLibrary: @Sendable (LibraryStartupPaths) async -> Int
    private let checkingImageKey: @Sendable (ImageProviderID, String, String) async throws -> Void
    private let generationActivity: GenerationActivity
    private var libraryDirectory: URL { injectedLibraryDirectory ?? Self.decksDirectory() }
    /// Effective library directory (test-injected or production), for secondary views.
    var effectiveLibraryDirectory: URL { libraryDirectory }

    private enum Keys {
        static let provider = "providerID", model = "model", favorites = "favoriteStyles"
        static let recents = "recentStyles", imageProvider = "imageProviderID"
        static let useSmartArt = "useSmartArt"
        static let effort = "reasoningEffort", imageModel = "imageModel", imageQuality = "imageQuality"
        static let audience = "audience", goal = "goal", slideCount = "slideCount", includeNotes = "includeNotes"
    }

    /// `skipKeychain` isolates every credential operation and disables live
    /// generation. A fake store can be injected to test storage failures without
    /// accessing the user's Keychain.
    init(skipKeychain: Bool = false, defaults: UserDefaults? = nil,
         libraryDirectory: URL? = nil, credentials: CredentialStore? = nil,
         deletingDeck: @escaping (DeckFile) throws -> Void = { try DeckLibrary.delete($0) },
         legacyDirectory: URL? = nil, diagnosticsDirectory: URL? = nil,
         readingLibrary: @escaping @Sendable (URL) async -> [DeckFile] = { DeckLibrary.decks(in: $0) },
         preparingLibrary: @escaping @Sendable (LibraryStartupPaths) async -> Int = { AppState.prepareLibrary($0) },
         checkingImageKey: @escaping @Sendable (ImageProviderID, String, String) async throws -> Void = {
             try await ImageProviderFactory.validate(id: $0, apiKey: $1, model: $2)
         },
         generationActivity: GenerationActivity = .system) {
        isTestSession = skipKeychain
        self.credentials = credentials ?? (skipKeychain ? .disabled : .keychain)
        injectedLibraryDirectory = libraryDirectory
        self.deletingDeck = deletingDeck
        injectedLegacyDirectory = legacyDirectory
        injectedDiagnosticsDirectory = diagnosticsDirectory
        self.readingLibrary = readingLibrary
        self.preparingLibrary = preparingLibrary
        self.checkingImageKey = checkingImageKey
        self.generationActivity = generationActivity
        // Tests never migrate or overwrite the running app's preferences.
        let d = defaults ?? (skipKeychain
            ? UserDefaults(suiteName: "LecternTests.\(UUID().uuidString)")! : .standard)
        preferences = d
        model = TextStrength.resolve(modelID: d.string(forKey: Keys.model)).modelID
        reasoningEffort = textStrength.supported(
            ReasoningEffort(rawValue: d.string(forKey: Keys.effort) ?? "") ?? .medium)
        imageModel = ImageModel(rawValue: d.string(forKey: Keys.imageModel) ?? "") ?? .flare
        imageQuality = ImageQuality(rawValue: d.string(forKey: Keys.imageQuality) ?? "") ?? .auto
        d.set(providerID.rawValue, forKey: Keys.provider)
        d.set(model, forKey: Keys.model)
        d.set(reasoningEffort.rawValue, forKey: Keys.effort)
        d.set(imageProviderID.rawValue, forKey: Keys.imageProvider)
        d.set(imageModel.rawValue, forKey: Keys.imageModel)
        d.set(imageQuality.rawValue, forKey: Keys.imageQuality)
        favorites = Set(d.stringArray(forKey: Keys.favorites) ?? [])
        recents = d.stringArray(forKey: Keys.recents) ?? []
        useSmartArt = d.bool(forKey: Keys.useSmartArt)
        // A value this version does not offer would leave its picker blank.
        if let saved = d.string(forKey: Keys.audience), Self.audiences.contains(saved) { audience = saved }
        if let saved = d.string(forKey: Keys.goal), Self.goals.contains(saved) { goal = saved }
        if let saved = d.object(forKey: Keys.slideCount) as? Int, Self.slideCounts.contains(saved) { slideCount = saved }
        if let saved = d.object(forKey: Keys.includeNotes) as? Bool { includeNotes = saved }
        refreshKeyAvailability()
    }

    /// The test scheme changes storage/keychain dependencies, not startup
    /// behavior: it still runs the real migration, pruning and library scan.
    static func forLaunch(environment: [String: String] = ProcessInfo.processInfo.environment,
                          testRoot: URL? = nil, testDefaults: UserDefaults? = nil,
                          isTestHostBundle: Bool = AppState.testHostFlag(Bundle.main.object(forInfoDictionaryKey: "LecternTestHost"))) -> AppState {
        guard environment["LECTERN_TEST_HOST"] == "1" || isTestHostBundle else { return AppState() }
        let identity = "Lectern.HostedTests.\(UUID().uuidString)"
        let root = testRoot ?? FileManager.default.temporaryDirectory.appendingPathComponent(identity, isDirectory: true)
        let defaults = testDefaults ?? UserDefaults(suiteName: identity)!
        return AppState(skipKeychain: true, defaults: defaults,
            libraryDirectory: root.appendingPathComponent("Library", isDirectory: true),
            deletingDeck: { deck in
                guard deck.url.deletingLastPathComponent().standardizedFileURL == root.appendingPathComponent("Library", isDirectory: true).standardizedFileURL else {
                    throw CocoaError(.fileWriteNoPermission)
                }
                try FileManager.default.removeItem(at: deck.url)
            }, legacyDirectory: root.appendingPathComponent("Legacy", isDirectory: true),
            diagnosticsDirectory: root.appendingPathComponent("Diagnostics", isDirectory: true))
    }

    static func testHostFlag(_ value: Any?) -> Bool {
        if let value = value as? Bool { return value }
        return (value as? NSString)?.boolValue == true
    }

    nonisolated static func prepareLibrary(_ paths: LibraryStartupPaths) -> Int {
        let moved = paths.legacy.map { DeckStorage.migrateDecks(from: $0, to: paths.library) } ?? 0
        DeckStorage.pruneDiagnostics(in: paths.diagnostics)
        DeckStorage.PreparedDeckCopy.pruneAbandoned(in: paths.library)
        return moved
    }

    nonisolated static func legacyDecksDirectory() -> URL? {
        #if os(macOS)
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Lectern/Decks", isDirectory: true)
        #else
        return nil
        #endif
    }

    // MARK: - Styles

    func loadStyles() async {
        guard styles.isEmpty, let dir = Bundle.main.resourceURL?.appendingPathComponent("Styles") else { return }
        await loadStyles {
            (try? StyleCatalog().load(from: dir)) ?? []
        }
    }

    func loadStyles(loading load: @escaping @Sendable () async -> [Style]) async {
        guard styles.isEmpty else { return }
        let work: Task<[Style], Never>
        if let running = styleLoadTask {
            work = running
        } else {
            let created = Task.detached(priority: .utility) {
                await load()
            }
            styleLoadTask = created
            work = created
        }
        let loaded = await work.value
        if styleLoadTask == work { styleLoadTask = nil }
        guard !Task.isCancelled, styles.isEmpty else { return }
        styles = loaded
        let validSlugs = Set(loaded.map(\.slug))
        if selectedStyleSlug == nil {
            selectedStyleSlug = recents.first(where: { validSlugs.contains($0) }) ?? loaded.first?.slug
        }
    }

    func selectStyle(_ slug: String) {
        clearTemplate()
        selectedStyleSlug = slug
        recents.removeAll { $0 == slug }
        recents.insert(slug, at: 0)
        recents = Array(recents.prefix(8))
        preferences.set(recents, forKey: Keys.recents)
    }

    func isFavorite(_ slug: String) -> Bool { favorites.contains(slug) }

    func toggleFavorite(_ slug: String) {
        if favorites.contains(slug) { favorites.remove(slug) } else { favorites.insert(slug) }
        preferences.set(Array(favorites), forKey: Keys.favorites)
    }

    // MARK: - Provider / key

    func setModel(_ value: String) {
        model = TextStrength.resolve(modelID: value).modelID
        setReasoningEffort(reasoningEffort)
        preferences.set(model, forKey: Keys.model)
        keyRevision = UUID()
        keyStatus = keyStorageUnavailable ? .invalid(Self.unreadableKeyAdvice) : .unknown
    }

    func setReasoningEffort(_ value: ReasoningEffort) {
        reasoningEffort = textStrength.supported(value)
        preferences.set(reasoningEffort.rawValue, forKey: Keys.effort)
    }

    func setUseSmartArt(_ value: Bool) {
        useSmartArt = value
        preferences.set(value, forKey: Keys.useSmartArt)
    }

    /// Availability is metadata only. Access failures do not establish absence.
    func refreshKeyAvailability() {
        keyRevision = UUID()
        imageKeyRevision = UUID()
        switch credentials.presence(providerID.rawValue) {
        case .present:
            hasKey = true; keyStorageUnavailable = false
            keyStatus = .unknown
        case .missing:
            hasKey = false; keyStorageUnavailable = false
            keyStatus = .unknown
        case .unavailable:
            keyStorageUnavailable = true
            keyStatus = .invalid(Self.unreadableKeyAdvice)
        }
        switch credentials.presence("image:\(imageProviderID.rawValue)") {
        case .present:
            hasImageKey = true; imageKeyStorageUnavailable = false
            imageKeyStatus = .unknown
        case .missing:
            hasImageKey = false; imageKeyStorageUnavailable = false
            imageKeyStatus = .unknown
        case .unavailable:
            imageKeyStorageUnavailable = true
            imageKeyStatus = .invalid(Self.unreadableKeyAdvice)
        }
    }

    @discardableResult
    func saveKey(_ key: String) -> Bool {
        keyRevision = UUID()
        do {
            try credentials.save(key, providerID.rawValue)
            hasKey = true; keyStorageUnavailable = false; keyStatus = .unknown
            return true
        } catch {
            keyStatus = .invalid(Self.saveKeyFailure)
            return false
        }
    }

    @discardableResult
    func clearKey() -> Bool {
        keyRevision = UUID()
        do {
            try credentials.delete(providerID.rawValue)
            hasKey = false; keyStorageUnavailable = false; keyStatus = .unknown
            return true
        } catch {
            keyStatus = .invalid("Couldn't remove the key from Keychain. Try again when Keychain is available.")
            return false
        }
    }

    // MARK: - Image provider (optional)

    func setImageModel(_ value: ImageModel) {
        imageModel = value
        preferences.set(value.rawValue, forKey: Keys.imageModel)
        imageKeyRevision = UUID()
        imageKeyStatus = imageKeyStorageUnavailable ? .invalid(Self.unreadableKeyAdvice) : .unknown
    }

    func setImageQuality(_ value: ImageQuality) {
        imageQuality = value
        preferences.set(value.rawValue, forKey: Keys.imageQuality)
    }

    @discardableResult
    func saveImageKey(_ key: String) -> Bool {
        imageKeyRevision = UUID()
        do {
            try credentials.save(key, "image:\(imageProviderID.rawValue)")
            hasImageKey = true; imageKeyStorageUnavailable = false; imageKeyStatus = .unknown
            return true
        } catch {
            imageKeyStatus = .invalid(Self.saveKeyFailure)
            return false
        }
    }

    @discardableResult
    func clearImageKey() -> Bool {
        imageKeyRevision = UUID()
        do {
            try credentials.delete("image:\(imageProviderID.rawValue)")
            hasImageKey = false; imageKeyStorageUnavailable = false; imageKeyStatus = .unknown
            return true
        } catch {
            imageKeyStatus = .invalid("Couldn't remove the key from Keychain. Try again when Keychain is available.")
            return false
        }
    }

    nonisolated static let unreadableKeyAdvice =
        "Keychain access is unavailable. Unlock your login Keychain if needed, then retry. This does not mean your key is missing."
    static let saveKeyFailure =
        "Couldn't save the key in Keychain. Try again; Lectern did not delete any stored key."
    static let testSessionAdvice =
        "API keys and live generation are disabled in this test session."

    /// Only an explicit missing-item error establishes absence.
    static func isUnreadable(_ result: Result<String, Error>) -> Bool {
        guard case .failure(let error) = result else { return false }
        if case KeychainStore.ReadProblem.missing = error { return false }
        return true
    }

    /// Validate authentication and access to the exact image model Lectern uses.
    func validateImageKey() async {
        await validateImageKey(validating: checkingImageKey)
    }

    func validateImageKey(
        validating validate: @escaping @Sendable (ImageProviderID, String, String) async throws -> Void
    ) async {
        guard !isTestSession else { imageKeyStatus = .invalid(Self.testSessionAdvice); return }
        let revision = UUID()
        imageKeyRevision = revision
        let chosenImageModel = imageModel
        let id = imageProviderID
        let key: String
        do {
            key = try credentials.read("image:\(id.rawValue)")
        } catch KeychainStore.ReadProblem.unreadable {
            imageKeyStatus = .invalid(Self.unreadableKeyAdvice)
            imageKeyStorageUnavailable = true
            return
        } catch KeychainStore.ReadProblem.missing {
            imageKeyStatus = .invalid("No image key stored.")
            hasImageKey = false; imageKeyStorageUnavailable = false
            return
        } catch {
            imageKeyStorageUnavailable = true
            imageKeyStatus = .invalid(Self.unreadableKeyAdvice)
            return
        }
        // There is a key after all, so advice about a missing one is out of date.
        if !hasImageKey || imageKeyStorageUnavailable { imageKeyStatus = .unknown }
        hasImageKey = true; imageKeyStorageUnavailable = false
        imageKeyStatus = .validating
        do {
            try await validate(id, key, chosenImageModel.rawValue)
            try Task.checkCancellation()
            guard imageKeyRevision == revision else { return }
            imageKeyStatus = .valid
        } catch {
            guard imageKeyRevision == revision else { return }
            // Closing Settings stops the check, which says nothing about the key.
            imageKeyStatus = Task.isCancelled ? settledImageKeyStatus : .invalid(Self.describe(error))
        }
    }

    /// Check authentication and access to the selected text model without generating.
    func validateKey() async {
        await validateKey { key in
            try await OpenAIModels.list(apiKey: key)
        }
    }

    func validateKey(
        listingModels listModels: @escaping @Sendable (String) async throws -> [String]
    ) async {
        guard !isTestSession else { keyStatus = .invalid(Self.testSessionAdvice); return }
        let revision = UUID()
        keyRevision = revision
        let chosenModel = model
        // Ignore a result if the key or selected model changed during the request.
        let id = providerID
        let key: String
        do {
            key = try credentials.read(id.rawValue)
        } catch KeychainStore.ReadProblem.unreadable {
            keyStorageUnavailable = true
            keyStatus = .invalid(Self.unreadableKeyAdvice)
            return
        } catch KeychainStore.ReadProblem.missing {
            hasKey = false; keyStorageUnavailable = false
            keyStatus = .invalid("No key stored.")
            return
        } catch {
            keyStorageUnavailable = true
            keyStatus = .invalid(Self.unreadableKeyAdvice)
            return
        }
        hasKey = true; keyStorageUnavailable = false
        keyStatus = .validating
        do {
            let models = try await listModels(key)
            guard keyRevision == revision else { return }
            keyStatus = models.contains(chosenModel) ? .valid(models.count)
                : .invalid("This key cannot access \(modelLabel(chosenModel)).")
        } catch {
            guard keyRevision == revision else { return }
            keyStatus = .invalid(Self.describe(error))
        }
    }

    // MARK: - PowerPoint templates

    func attachTemplate(_ url: URL) async {
        let revision = UUID()
        templateImportRevision = revision
        templateLoading = true; templateError = nil
        await templateSelection.select(url).value
        guard templateImportRevision == revision else { return }
        defer { if templateImportRevision == revision { templateLoading = false } }
        if let error = templateSelection.problem { templateError = error; return }
        guard let selected = templateSelection.selected else { return }
        do {
            let native = try await Task.detached { try selected.nativeTemplate() }.value
            guard templateImportRevision == revision else { return }
            selectedTemplate = native
        } catch {
            guard templateImportRevision == revision else { return }
            templateError = Self.describe(error)
        }
    }

    func clearTemplate() {
        templateImportRevision = UUID()
        templateSelection.clear()
        selectedTemplate = nil; templateError = nil; templateLoading = false
    }

    // MARK: - PDF grounding

    func attachPDF(_ url: URL) async {
        await attachPDF(url) { await PDFGrounding.extract(from: $0) }
    }

    func attachPDF(
        _ url: URL,
        extracting extract: @escaping @Sendable (URL) async -> PDFGrounding.Source?
    ) async {
        let revision = UUID()
        groundingImportRevision = revision
        groundingTask?.cancel()
        groundingLoading = true
        groundingError = nil

        let worker = Task<(source: PDFGrounding.Source?, problem: String), Never> {
            let needsScope = url.startAccessingSecurityScopedResource()
            defer { if needsScope { url.stopAccessingSecurityScopedResource() } }
            if let source = await extract(url) { return (source, "") }
            // Asked here because the file cannot be read once access ends.
            return (nil, Task.isCancelled ? "" : await PDFGrounding.problem(with: url))
        }
        groundingTask = worker
        let (source, problem) = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        guard groundingImportRevision == revision else { return }
        groundingTask = nil
        if Task.isCancelled || worker.isCancelled {
            groundingLoading = false
            return
        }
        if let source {
            grounding = source
        } else {
            groundingError = "“\(url.lastPathComponent)” \(problem)"
                + (grounding.map { " Still using “\($0.name)”." } ?? "")
        }
        groundingLoading = false
    }

    func clearPDF() {
        groundingImportRevision = UUID()
        groundingTask?.cancel()
        groundingTask = nil
        grounding = nil
        groundingError = nil
        groundingLoading = false
    }

    // MARK: - Generate

    var canGenerate: Bool {
        !isTestSession && !keyStorageUnavailable && phase != .generating && !templateLoading && !templateSelection.isLoading && !groundingLoading && hasKey && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Where Settings lives on this platform, for user-facing hints.
    #if os(macOS)
    static let settingsHint = "Settings (⌘,)"
    #else
    static let settingsHint = "Settings"
    #endif

    /// - Returns: the run it started, for tests that wait for its end.
    @discardableResult
    func generate() -> Task<Void, Never>? {
        guard phase != .generating, !templateLoading && !templateSelection.isLoading, !groundingLoading else { return nil }
        lastFailure = nil
        failureSource = .generation
        guard !isTestSession else { phase = .failed(Self.testSessionAdvice); return nil }
        guard !keyStorageUnavailable else {
            lastFailure = .keyUnreadable
            phase = .failed(Self.unreadableKeyAdvice)
            return nil
        }
        guard hasKey else {
            lastFailure = .noKey
            phase = .failed("Add your \(providerID.label) API key in \(Self.settingsHint) to generate.")
            return nil
        }

        recoveryURL = nil; recoverySourceURL = nil
        preferences.removeObject(forKey: "renderRecoverySnapshot")
        preferences.removeObject(forKey: "renderRecoverySource")
        phase = .generating; stage = "Starting"; drafted = 0; total = slideCount
        let run = runs.begin()
        let request = DeckRequest(prompt: prompt, audience: audience, goal: goal,
                                  slideCount: slideCount, notes: includeNotes,
                                  groundingText: grounding?.text,
                                  styleSlug: selectedStyleSlug ?? "default")
        let template = selectedTemplate
        let designURL = template == nil ? selectedStyle?.designURL : nil
        let directory = libraryDirectory
        let diagnostics = injectedDiagnosticsDirectory ?? Self.diagnosticsDirectory()
        let keyRead = Result { try credentials.read(providerID.rawValue) }
        let id = providerID, chosenModel = model
        let chosenEffort = reasoningEffort
        let style = template == nil ? selectedStyle : nil
        let smartArt = useSmartArt
        let imageID = imageProviderID
        let chosenImageModel = imageModel, chosenImageQuality = imageQuality
        let imageRevision = imageKeyRevision
        let imageKeyRead = Result { try credentials.read("image:\(imageProviderID.rawValue)") }
        // An unreadable key is not a missing one. Treated as missing, the text
        // key fails the run as "no key" while one sits in the keychain, and the
        // image key silently drops every picture from a paid deck — which is
        // exactly what Settings promises does not happen.
        let key = try? keyRead.get()
        let imageKey = try? imageKeyRead.get()
        let unreadableKey = Self.isUnreadable(keyRead)
        let unreadableImageKey = Self.isUnreadable(imageKeyRead)

        let work = Task {
            do {
                guard !unreadableKey else { throw LecternError.keyUnreadable }
                let provider = try ProviderFactory.make(id: id, apiKey: key, model: chosenModel, effort: chosenEffort)
                // Optional imagery: only when an image key exists. Art direction
                // comes from the chosen style's design.md so images stay on-brand.
                var imageProvider: (any ImageProvider)?
                var imageStyle: String?
                var imageSkipNote: String?
                if unreadableImageKey {
                    // Silence here would drop every picture from a paid deck
                    // while an image key sits in the keychain.
                    imageSkipNote = "Images were skipped — " + Self.unreadableKeyAdvice
                }
                if let imageKey {
                    if self.runs.isCurrent(run) { self.stage = "Checking image provider" }
                    do {
                        try await self.checkingImageKey(imageID, imageKey, chosenImageModel.rawValue)
                        try Task.checkCancellation()
                        if self.imageKeyRevision == imageRevision { self.imageKeyStatus = .valid }
                        imageProvider = try ImageProviderFactory.make(id: imageID, apiKey: imageKey, model: chosenImageModel.rawValue, quality: chosenImageQuality)
                        if let style {
                            imageStyle = ImageStyleDirective.from(style: style)
                        }
                    } catch let error where Task.isCancelled || error is CancellationError {
                        // Whatever the answer was, it arrived after Cancel. A
                        // stopped run says nothing about the key.
                        throw CancellationError()
                    } catch {
                        // Images are an enhancement — "a deck is fully valid
                        // without one" — and the text run hasn't even started.
                        // An image key failing its check used to abort the
                        // whole generation; now it costs the pictures, not the
                        // deck, and says so on the result.
                        if self.imageKeyRevision == imageRevision {
                            self.imageKeyStatus = .invalid(Self.describe(error))
                        }
                        imageSkipNote = "Images were skipped — the image key failed its check: "
                            + Self.describe(error)
                    }
                }
                var result = try await DeckGenerator(provider: provider, imageProvider: imageProvider, imageStyle: imageStyle, useSmartArt: smartArt)
                    .generate(request, designURL: designURL, into: directory,
                              diagnostics: diagnostics, template: template) { [weak self] event in
                        Task { @MainActor in self?.apply(event, run: run) }
                    }
                if let imageSkipNote { result.warnings.append(imageSkipNote) }
                result.costNote = PriceTable.note(model: chosenModel, usage: result.usage,
                                                  withImages: result.imageRequests > 0)
                // Cancellation is cooperative, so all three of these can run
                // after the user has already started a replacement. Writing
                // them unconditionally is what dropped a live generation off
                // the screen.
                guard self.runs.isCurrent(run) else { return }
                self.runs.abandon()
                self.task = nil
                self.phase = .result(result)
                self.refreshLibrary()
            } catch is CancellationError {
                guard self.runs.isCurrent(run) else { return }
                self.runs.abandon()
                self.task = nil
                self.phase = .compose
            } catch {
                guard self.runs.isCurrent(run) else { return }
                self.runs.abandon()
                self.task = nil
                self.lastFailure = error as? LecternError
                self.phase = .failed(Self.describe(error))
            }
        }
        task = work
        return work
    }

    func cancel() {
        // Abandon the run before cancelling, so anything already past its last
        // cancellation check still cannot write over what replaces it.
        runs.abandon()
        task?.cancel(); task = nil; phase = .compose
    }

    /// Back to the first screen — the fork between the app's two errands.
    func goHome() {
        guard phase != .generating else { return }
        cancelInspection()
        stage = ""; drafted = 0; total = 0; lastFailure = nil
        inspection = nil
        clearExportReport()
        phase = .home
    }

    /// Shorten a deck that did not fit in one answer. This is a way to finish
    /// that deck, not a new preference, so the usual length is kept.
    func useFewerSlides() {
        remembersSlideCount = false
        slideCount = max(Self.slideCounts.lowerBound, Int(Double(slideCount) * 0.6))
        remembersSlideCount = true
        startCreate()
    }

    /// Into the compose form, keeping whatever is already typed in it.
    func startCreate() {
        guard phase != .generating else { return }
        cancelInspection()
        stage = ""; drafted = 0; total = 0; lastFailure = nil
        phase = .compose
    }

    func reset() { goHome() }

    // MARK: - Inspect

    /// The deck currently torn down. Held beside `.inspected` rather than
    /// inside it — see `Phase`.
    private(set) var inspection: DeckInspection?

    /// Whether the "choose a deck" importer is up. On `AppState` so the menu
    /// bar can start the flow from anywhere.
    var isChoosingDeckToInspect = false
    /// Whether the "choose a destination folder" importer is up.
    var isChoosingExportDestination = false

    private(set) var inspectStage = ""
    private(set) var inspectDone = 0
    private(set) var inspectTotal = 0
    private var inspectTask: Task<Void, Never>?
    private var inspectionRuns = RunGate()

    private(set) var isExporting = false
    private(set) var exportedDirectory: URL?
    private(set) var exportSummary: String?
    private(set) var exportProblem: String?
    private var exportTask: Task<Void, Never>?
    // Cancellation invalidates the UI request, but synchronous filesystem work
    // can still finish. Keep that physical tail so later exports cannot race its
    // writes, including when both source decks have the same filename.
    private var exportTail: Task<Void, Never>?
    private var exportRuns = RunGate()

    func chooseDeckToInspect() {
        guard phase != .generating else { return }
        isChoosingDeckToInspect = true
    }

    /// Inspect a deck another app handed over: Finder, the Dock or Files.
    ///
    /// - Returns: what to say when something was not opened. A generation is
    ///   paid work in flight, so a deck opened meanwhile never replaces it. The
    ///   wording holds for several files: each arrives as its own request, and
    ///   only the last message is shown.
    func open(_ url: URL) -> String? {
        guard phase != .generating else {
            return "Lectern is still writing a deck. Open files again when it finishes."
        }
        // Whatever is in front belongs to the screen this replaces. An answer
        // to an open chooser would apply to the wrong deck.
        isShowingLibrary = false
        isChoosingDeckToInspect = false
        isChoosingExportDestination = false
        let replacesUnfinished = phase == .inspecting
        inspect(deckAt: url)
        return replacesUnfinished ? "Lectern inspects one deck at a time. It is now opening “\(url.lastPathComponent)”." : nil
    }

    /// Bumped by the Export Everything… menu command. The inspector answers each
    /// bump with the same folder chooser its own button opens, so the panel
    /// stays view-owned and the menu needs no copy of it.
    private(set) var exportRequests = 0

    func requestExport() {
        guard phase == .inspected, inspection != nil, !isExporting else { return }
        exportRequests += 1
    }

    func clearExportReport() {
        exportRuns.abandon()
        exportTask?.cancel()
        exportTask = nil
        isExporting = false
        exportedDirectory = nil; exportSummary = nil; exportProblem = nil
    }

    /// Open a deck and take it apart.
    ///
    /// All of it runs off the main actor: opening a large package, walking
    /// every shape and rendering a picture of every slide is exactly the work
    /// that freezes a window if it is done where the window is drawn (I6).
    @discardableResult
    func inspect(deckAt url: URL) -> Task<Void, Never> {
        inspect(deckAt: url) { url, report in
            try DeckInspector.inspect(deckAt: url) { event in
                Task { await report(event) }
            }
        }
    }

    /// The operation and its completion handle let tests control overlapping
    /// inspections without relying on rendering speed or cooperative cancellation.
    @discardableResult
    func inspect(
        deckAt url: URL,
        inspecting operation: @escaping @Sendable (
            URL, @escaping @Sendable (DeckInspector.Event) async -> Void
        ) async throws -> DeckInspection
    ) -> Task<Void, Never> {
        guard phase != .generating else { return Task {} }
        let run = inspectionRuns.begin()
        inspectTask?.cancel()
        inspection = nil
        lastFailure = nil
        failureSource = .inspection
        clearExportReport()
        inspectStage = "Opening the deck"
        inspectDone = 0
        inspectTotal = 0
        phase = .inspecting

        // Detached *is* the task we keep, rather than a detached task inside a
        // structured one: unstructured work does not inherit cancellation, so
        // wrapping it would have left Cancel dismissing the screen while the
        // deck kept being parsed behind it.
        let work = Task.detached(priority: .userInitiated) { [self] in
            do {
                try Task.checkCancellation()
                // A file the user picked arrives security-scoped; without this
                // the read fails outside the sandbox for no visible reason.
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let result = try await operation(url) { event in
                    await self.applyInspect(event, run: run)
                }
                await MainActor.run {
                    guard self.inspectionRuns.isCurrent(run) else { return }
                    let cancelled = self.inspectTask?.isCancelled ?? true
                    self.inspectionRuns.abandon()
                    self.inspectTask = nil
                    guard !cancelled else { self.phase = .home; return }
                    // Retiring the run also rejects progress queued before
                    // completion, so publish the final progress here.
                    self.inspectStage = "Done"
                    self.inspectDone = result.slideCount
                    self.inspectTotal = result.slideCount
                    self.inspection = result
                    self.phase = .inspected
                }
            } catch is CancellationError {
                await MainActor.run {
                    // A replacement or navigation already owns the screen.
                    // Direct task cancellation still needs to retire this run.
                    guard self.inspectionRuns.isCurrent(run) else { return }
                    self.inspectionRuns.abandon()
                    self.inspectTask = nil
                    self.phase = .home
                }
            } catch {
                // Rendered here, where the error still exists: an `Error` is
                // not `Sendable`, so what crosses back is the `String`.
                let message = AppState.describe(error)
                await MainActor.run {
                    guard self.inspectionRuns.isCurrent(run) else { return }
                    let cancelled = self.inspectTask?.isCancelled ?? true
                    self.inspectionRuns.abandon()
                    self.inspectTask = nil
                    guard !cancelled else { self.phase = .home; return }
                    self.phase = .failed("Couldn't open that deck: \(message)")
                }
            }
        }
        inspectTask = work
        return work
    }

    func cancelInspection() {
        // Invalidate first: work past its last cancellation check can still
        // complete, fail, or have progress already queued on the main actor.
        inspectionRuns.abandon()
        inspectTask?.cancel()
        inspectTask = nil
        clearExportReport()
        phase = .home
    }

    private func applyInspect(_ event: DeckInspector.Event, run: Int) {
        guard inspectionRuns.isCurrent(run), inspectTask?.isCancelled == false else { return }
        switch event {
        case .opening: inspectStage = "Opening the deck"
        case .validating: inspectStage = "Checking it against the schema"
        case .extracting: inspectStage = "Reading every slide"
        case .rendering(let done, let total):
            inspectStage = "Rendering slide previews"
            inspectDone = done
            inspectTotal = total
        case .finished: inspectStage = "Done"
        }
    }

    /// Write the full teardown into a folder the user chose.
    ///
    /// Copying media out of a deck is I/O measured in megabytes, so it gets
    /// the same treatment as everything else here: off the main actor, with
    /// something on screen saying so.
    @discardableResult
    func exportInspected(into parent: URL) -> Task<Void, Never>? {
        exportInspected(into: parent) { deck, parent in
            try DeckExporter.export(deckAt: deck, into: parent)
        }
    }

    @discardableResult
    func exportInspected(into parent: URL,
        exporting operation: @escaping @Sendable (URL, URL) async throws -> DeckExporter.Outcome
    ) -> Task<Void, Never>? {
        guard phase == .inspected, let deck = inspection?.fileURL, !isExporting else { return nil }
        clearExportReport()
        let run = exportRuns.begin()
        isExporting = true

        let previous = exportTail
        let work = Task.detached(priority: .userInitiated) { [self] in
            do {
                await previous?.value
                try Task.checkCancellation()
                let scopedDeck = deck.startAccessingSecurityScopedResource()
                defer { if scopedDeck { deck.stopAccessingSecurityScopedResource() } }
                let scopedParent = parent.startAccessingSecurityScopedResource()
                defer { if scopedParent { parent.stopAccessingSecurityScopedResource() } }
                let outcome = try await operation(deck, parent)
                let summary = "\(outcome.slideCount) slide\(outcome.slideCount == 1 ? "" : "s")"
                    + " · \(outcome.assetsWritten) media file\(outcome.assetsWritten == 1 ? "" : "s")"
                    + " · \(outcome.chartsWritten) chart CSV\(outcome.chartsWritten == 1 ? "" : "s")"
                // A partial export that reports success is worse than a slow one.
                let problem = outcome.warnings.isEmpty
                    ? nil : outcome.warnings.joined(separator: "\n")
                await MainActor.run {
                    guard self.exportRuns.isCurrent(run), self.phase == .inspected,
                          self.inspection?.fileURL == deck else { return }
                    let cancelled = self.exportTask?.isCancelled ?? true
                    self.exportRuns.abandon()
                    self.exportTask = nil
                    self.isExporting = false
                    guard !cancelled else { return }
                    self.exportedDirectory = outcome.directory
                    self.exportSummary = summary
                    self.exportProblem = problem
                }
            } catch {
                let message = AppState.describe(error)
                await MainActor.run {
                    guard self.exportRuns.isCurrent(run), self.phase == .inspected,
                          self.inspection?.fileURL == deck else { return }
                    let cancelled = self.exportTask?.isCancelled ?? true
                    self.exportRuns.abandon()
                    self.exportTask = nil
                    self.isExporting = false
                    guard !cancelled else { return }
                    self.exportProblem = message
                }
            }
        }
        exportTask = work
        exportTail = work
        return work
    }

    private func apply(_ event: GenerationEvent, run: Int) {
        // Progress from a run the user already cancelled would otherwise drive
        // the stage label and the bar of the one that replaced it.
        guard runs.isCurrent(run) else { return }
        switch event {
        case .preparingSource: stage = "Reading source"
        case .outlining: stage = "Outlining"
        case .outlineReady: stage = "Outline ready"
        case .drafting(let c, let t): stage = "Writing slides"; drafted = c; total = t; progressNoun = "slides"
        case .validating: stage = "Validating"
        case .repairing: stage = "Repairing"
        case .auditing: stage = "Polishing (QA pass)"
        case .illustrating(let c, let t): stage = "Generating images"; drafted = c; total = t; progressNoun = "images"
        case .rendering: stage = "Rendering .pptx"
        case .recoveryAvailable(let url): recoveryURL = url; preferences.set(url.path, forKey: "renderRecoverySnapshot")
        case .finished(let result): stage = "Done"; recoverySourceURL = result.url; preferences.set(result.url.path, forKey: "renderRecoverySource")
        }
    }

    /// Pre-flight cost ballpark for the current model (nil if unpriced).
    var costEstimate: String? {
        guard let est = PriceTable.estimate(model: model, slideCount: slideCount,
                                            groundingChars: grounding?.text.count ?? 0,
                                            promptChars: prompt.count) else { return nil }
        return PriceTable.formatted(est)
    }

    /// Present Lectern and library errors in their own words. For Foundation
    /// errors use the localized sentence instead of the `Error Domain=…` dump.
    nonisolated static func describe(_ error: any Error) -> String {
        if let lectern = error as? LecternError { return describeLectern(lectern) }
        if let localized = (error as? LocalizedError)?.errorDescription, !localized.isEmpty {
            return localized
        }
        let isFoundationError = error is CocoaError || error is URLError || error is POSIXError
            || type(of: error as Any) is NSObject.Type
        if !isFoundationError, let readable = (error as Any) as? CustomStringConvertible {
            let text = readable.description
            if !text.isEmpty { return text }
        }
        let fallback = (error as NSError).localizedDescription
        return fallback.isEmpty ? "Something went wrong." : fallback
    }

    nonisolated private static func describeLectern(_ lectern: LecternError) -> String {
        switch lectern {
        case .noKey: return "Add an API key in Settings to begin."
        case .keyUnreadable: return Self.unreadableKeyAdvice
        case .authFailed(let p): return "That key was rejected by \(p)."
        case .rateLimited(let s): return "Rate-limited — try again in \(s)s."
        case .requestTooLarge: return "That PDF is too large for this model."
        case .responseTruncated(let slideCount):
            return "The model ran out of room before it finished all \(slideCount) slides. "
                + "Ask for fewer slides, or turn speaker notes off, and try again."
        case .networkOffline: return "No connection."
        case .schemaInvalid(let errors):
            // The reasons were always there and were thrown away, which left
            // the one failure mode a user can actually act on looking like a
            // dead end.
            let detail = errors.prefix(3).joined(separator: "\n")
            return detail.isEmpty
                ? "The model returned a deck Lectern couldn't parse."
                : "The model returned a deck Lectern couldn't parse:\n\n\(detail)"
        case .providerError(_, let m): return m
        case .renderFailed(let m): return "Couldn't write the deck: \(m)"
        case .cancelled: return "Cancelled."
        }
    }

    /// Where generated decks are written.
    ///
    /// `~/Documents/Lectern` on macOS; `Documents/Decks` on iOS, where the
    /// container's Documents is exactly what the Files app shows.
    ///
    /// A deck is the user's document, so it goes where documents go. Not the
    /// app bundle — that is code-signed and read-only, and a user's work has no
    /// business inside the program that made it. And no longer Application
    /// Support, which is for data the app owns: it sits in a Library folder
    /// Finder hides by default, so every deck saved there was one the user had
    /// to be told how to reach, and it is not where anyone looks for their own
    /// files.
    nonisolated static func decksDirectory() -> URL {
        #if os(iOS)
        // Documents, not Application Support: with UIFileSharingEnabled +
        // LSSupportsOpeningDocumentsInPlace the decks show up in the Files app,
        // which is the iOS equivalent of "Reveal in Finder".
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("Decks", isDirectory: true)
        #else
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("Lectern", isDirectory: true)
        #endif
    }

    /// Where the app's own diagnostics go — the rejected draft a failed
    /// generation leaves behind. Application Support, not the decks folder:
    /// that file is app-owned, and on iOS the decks folder is published to the
    /// Files app.
    nonisolated static func diagnosticsDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return DeckStorage.diagnosticsDirectory(appSupport: base)
    }

    #if os(macOS)
    /// Decks used to be written to `~/Library/Application Support/Lectern/Decks`.
    /// Moving where they are written does not move the ones already there, so
    /// without this a user's existing decks would simply be gone from the app's
    /// point of view.
    ///
    /// `nonisolated` and returning the count: it runs off the main actor from
    /// `start()`, and the count is what tells the user their decks moved.
    nonisolated static func migrateLegacyDecks() -> Int {
        guard let support = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask).first else { return 0 }
        return DeckStorage.migrateDecks(
            from: support.appendingPathComponent("Lectern/Decks", isDirectory: true),
            to: decksDirectory())
    }
    #endif
}
