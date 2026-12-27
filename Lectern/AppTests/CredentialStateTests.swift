import Foundation
import Testing
import LecternCore
@testable import Lectern

/// No test uses the real Keychain or a live provider. Failures and presence are
/// supplied through the same dependency used by all AppState credential paths.
@MainActor
@Suite struct CredentialStateTests {
    @Test func userFacingErrorsKeepProviderAndRenameExplanations() {
        let message = "Access was denied for this model.\nVerify your organization and retry."
        #expect(AppState.describe(LecternError.providerError(status: 401, message: message)) == message)
        let refusal = DeckLibrary.RenameProblem.nameTaken("Q3 review")
        #expect(AppState.describe(refusal) == refusal.description)
    }

    @Test func foundationAndUnwordedErrorsHaveReadableFallbacks() {
        let error = CocoaError(.fileWriteNoPermission)
        #expect(AppState.describe(error) == error.localizedDescription)
        struct Unworded: Error {}
        #expect(!AppState.describe(Unworded()).isEmpty)
    }

    @Test func failedReplacementAndRemovalKeepKnownStoredKeys() throws {
        let context = try AppStateTestContext()
        defer { context.remove() }
        let fake = FakeCredentials()
        fake.values = ["openAI": "old-text-fixture", "image:openAI": "old-image-fixture"]
        let app = AppState(skipKeychain: true, defaults: context.defaults, credentials: fake.store)
        #expect(app.hasKey && app.hasImageKey)
        fake.failWrites = true
        #expect(!app.saveKey("replacement-fixture"))
        #expect(!app.saveImageKey("replacement-image-fixture"))
        #expect(app.hasKey && app.hasImageKey)
        #expect(app.keyStatus == .invalid(AppState.saveKeyFailure))
        #expect(app.imageKeyStatus == .invalid(AppState.saveKeyFailure))
        #expect(!app.clearKey() && !app.clearImageKey())
        #expect(app.hasKey && app.hasImageKey)
        #expect(fake.values == ["openAI": "old-text-fixture", "image:openAI": "old-image-fixture"])
        #expect(fake.reads == 0)
    }

    @Test func successfulWritesAndRemovalsKeepProviderNamespacesSeparate() throws {
        let context = try AppStateTestContext()
        defer { context.remove() }
        let fake = FakeCredentials()
        let app = AppState(skipKeychain: true, defaults: context.defaults, credentials: fake.store)
        #expect(app.saveKey("text-fixture"))
        #expect(app.saveImageKey("image-fixture"))
        #expect(app.hasKey && app.hasImageKey)
        #expect(fake.values == ["openAI": "text-fixture", "image:openAI": "image-fixture"])
        #expect(app.clearKey())
        #expect(!app.hasKey && app.hasImageKey)
        #expect(fake.values == ["image:openAI": "image-fixture"])
        #expect(app.clearImageKey())
        #expect(!app.hasImageKey && fake.values.isEmpty)
        #expect(fake.reads == 0)
    }

    private func appWithKeys(_ context: AppStateTestContext, checking: @escaping @Sendable () async throws -> Void) -> AppState {
        let fake = FakeCredentials()
        fake.values = ["openAI": "text-fixture", "image:openAI": "image-fixture"]
        return AppState(skipKeychain: false, defaults: context.defaults,
            libraryDirectory: context.libraryDirectory, credentials: fake.store,
            legacyDirectory: context.libraryDirectory.appendingPathComponent("Legacy", isDirectory: true),
            diagnosticsDirectory: context.libraryDirectory.appendingPathComponent("Diagnostics", isDirectory: true),
            checkingImageKey: { _, _, _ in try await checking() })
    }

    /// Cancel during "Checking image provider" used to leave a working key
    /// marked as failed in Settings, whichever way the check then ended.
    @Test(arguments: ["accepted", "refused", "stopped"])
    func cancellingWhileTheImageKeyIsCheckedKeepsItsStatus(answer: String) async throws {
        let context = try AppStateTestContext()
        defer { context.remove() }
        let (checking, started) = AsyncStream.makeStream(of: Void.self)
        let app = appWithKeys(context) {
            started.yield()
            try? await Task.sleep(for: .seconds(60))   // until Cancel
            if answer == "refused" { throw LecternError.authFailed(provider: "OpenAI") }
            if answer == "stopped" { throw CancellationError() }
        }
        app.prompt = "Anything"
        let run = try #require(app.generate())
        for await _ in checking { break }
        app.cancel()
        await run.value
        #expect(app.phase == .compose && app.imageKeyStatus == .unknown)
    }

    /// Settings checks the key when it opens and stops when it closes.
    @Test func closingSettingsDuringACheckKeepsTheLastAnswer() async throws {
        let context = try AppStateTestContext()
        defer { context.remove() }
        let app = appWithKeys(context) {}
        /// Close Settings during its check, and only then let the answer in.
        func openAndClose(answer: Result<Void, Error>) async {
            let service = ControlledImageValidation()
            let check = Task { await app.validateImageKey { _, _, _ in try await service.run() } }
            await service.waitUntilStarted()
            #expect(app.imageKeyStatus == .validating)
            check.cancel()
            await service.finish(answer)
            await check.value
        }
        await openAndClose(answer: .success(()))
        #expect(app.imageKeyStatus == .unknown)
        await app.validateImageKey()
        #expect(app.imageKeyStatus == .valid)
        await openAndClose(answer: .failure(LecternError.authFailed(provider: "OpenAI")))
        #expect(app.imageKeyStatus == .valid)

        // The Validate button's check outlives Settings, which can then be
        // opened and closed again.
        let button = ControlledImageValidation()
        let manual = Task { await app.validateImageKey { _, _, _ in try await button.run() } }
        await button.waitUntilStarted()
        await openAndClose(answer: .failure(CancellationError()))
        #expect(app.imageKeyStatus == .valid)
        await button.finish(.success(()))
        await manual.value
        #expect(app.imageKeyStatus == .valid)
    }

    @Test func unavailablePresenceDoesNotBecomeMissingAndCanBeRetried() throws {
        let context = try AppStateTestContext()
        defer { context.remove() }
        let fake = FakeCredentials()
        fake.presenceOverride = .unavailable(-25308)
        let app = AppState(skipKeychain: true, defaults: context.defaults, credentials: fake.store)
        #expect(app.keyStorageUnavailable && app.imageKeyStorageUnavailable)
        #expect(app.keyStatus == .invalid(AppState.unreadableKeyAdvice))
        #expect(app.imageKeyStatus == .invalid(AppState.unreadableKeyAdvice))
        fake.values["openAI"] = "text-fixture"
        fake.presenceOverride = nil
        app.refreshKeyAvailability()
        #expect(app.hasKey && !app.hasImageKey)
        #expect(!app.keyStorageUnavailable && !app.imageKeyStorageUnavailable)
        fake.presenceOverride = .unavailable(-25293)
        app.refreshKeyAvailability()
        #expect(app.hasKey && app.keyStorageUnavailable)
        #expect(fake.reads == 0)
    }

    @Test func isolatedSessionRejectsAllCredentialActionsAndGeneration() async throws {
        let context = try AppStateTestContext()
        defer { context.remove() }
        let app = context.app
        #expect(app.isTestSession)
        #expect(!app.saveKey("not-a-real-key"))
        #expect(!app.saveImageKey("not-a-real-key"))
        #expect(!app.clearKey() && !app.clearImageKey())
        await app.validateKey()
        await app.validateImageKey()
        #expect(app.keyStatus == .invalid(AppState.testSessionAdvice))
        #expect(app.imageKeyStatus == .invalid(AppState.testSessionAdvice))
        app.prompt = "test session must not generate"
        #expect(!app.canGenerate)
        app.generate()
        #expect(app.phase == .failed(AppState.testSessionAdvice))
        #expect(!app.hasKey && !app.hasImageKey)
        #expect(try FileManager.default.contentsOfDirectory(atPath: context.libraryDirectory.path).isEmpty)
    }

    @Test func isolatedSessionCannotReadInjectedCredentialsForLiveRequests() async throws {
        let context = try AppStateTestContext()
        defer { context.remove() }
        let fake = FakeCredentials()
        fake.values = ["openAI": "fixture", "image:openAI": "fixture"]
        let app = AppState(skipKeychain: true, defaults: context.defaults, credentials: fake.store)
        await app.validateKey()
        await app.validateImageKey()
        app.generate()
        #expect(fake.reads == 0)
        #expect(app.phase == .failed(AppState.testSessionAdvice))
    }

    @Test func onlyExplicitMissingReadIsClassifiedAsAbsent() {
        #expect(!AppState.isUnreadable(.success("fixture")))
        #expect(!AppState.isUnreadable(.failure(KeychainStore.ReadProblem.missing)))
        #expect(AppState.isUnreadable(.failure(KeychainStore.ReadProblem.unreadable(-25308))))
        #expect(AppState.isUnreadable(.failure(CredentialStore.IsolationError.disabled)))
    }

    @Test func duplicateGenerateDoesNotInterruptAnActiveRun() throws {
        let context = try AppStateTestContext()
        defer { context.remove() }
        context.app.phase = .generating
        context.app.generate()
        #expect(context.app.phase == .generating)
    }

    @Test func dedicatedTestHostIsIsolatedWithoutSchemeEnvironment() throws {
        let context = try AppStateTestContext()
        defer { context.remove() }
        let app = AppState.forLaunch(environment: [:], testRoot: context.libraryDirectory,
            testDefaults: context.defaults, isTestHostBundle: true)
        #expect(app.isTestSession && !app.saveKey("fixture") && !app.saveImageKey("fixture"))
        #expect(AppState.testHostFlag(true) && AppState.testHostFlag("YES"))
        #expect(!AppState.testHostFlag(false) && !AppState.testHostFlag("NO"))
        #expect(!AppState.testHostFlag(nil))
    }

    @Test func overlappingKeyValidationsIgnoreStaleCompletions() async throws {
        let context = try AppStateTestContext()
        defer { context.remove() }
        let fake = FakeCredentials()
        fake.values = ["openAI": "fixture-text-key", "image:openAI": "fixture-image-key"]
        // All dependencies (defaults, library, credentials) are injected; no real Keychain is touched.
        let app = AppState(
            skipKeychain: false,
            defaults: context.defaults,
            libraryDirectory: context.libraryDirectory,
            credentials: fake.store
        )
        let firstText = ControlledModelList(), secondText = ControlledModelList()
        let firstTask = Task { await app.validateKey { _ in try await firstText.run() } }
        await firstText.waitUntilStarted()
        let secondTask = Task { await app.validateKey { _ in try await secondText.run() } }
        await secondText.waitUntilStarted()
        await secondText.finish(.success([app.model, "other-model"]))
        await secondTask.value
        #expect(app.keyStatus == .valid(2))
        // Older validation failing later must NOT clobber the newer valid status.
        await firstText.finish(.failure(LecternError.authFailed(provider: "OpenAI")))
        await firstTask.value
        #expect(app.keyStatus == .valid(2))

        let firstImg = ControlledImageValidation(), secondImg = ControlledImageValidation()
        let firstImgTask = Task { await app.validateImageKey { _, _, _ in try await firstImg.run() } }
        await firstImg.waitUntilStarted()
        let secondImgTask = Task { await app.validateImageKey { _, _, _ in try await secondImg.run() } }
        await secondImg.waitUntilStarted()
        await secondImg.finish(.success(()))
        await secondImgTask.value
        #expect(app.imageKeyStatus == .valid)
        await firstImg.finish(.failure(LecternError.authFailed(provider: "OpenAI")))
        await firstImgTask.value
        #expect(app.imageKeyStatus == .valid)
    }
}

private actor ControlledModelList {
    private var continuation: CheckedContinuation<[String], Error>?
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var started = false

    func run() async throws -> [String] {
        try await withCheckedThrowingContinuation { cont in
            continuation = cont
            started = true
            for w in waiters { w.resume() }
            waiters.removeAll()
        }
    }

    func waitUntilStarted() async {
        if started { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func finish(_ result: Result<[String], Error>) {
        continuation?.resume(with: result)
        continuation = nil
    }
}

private actor ControlledImageValidation {
    private var continuation: CheckedContinuation<Void, Error>?
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var started = false

    func run() async throws {
        try await withCheckedThrowingContinuation { cont in
            continuation = cont
            started = true
            for w in waiters { w.resume() }
            waiters.removeAll()
        }
    }

    func waitUntilStarted() async {
        if started { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func finish(_ result: Result<Void, Error>) {
        continuation?.resume(with: result)
        continuation = nil
    }
}

@MainActor
private final class FakeCredentials {
    var values: [String: String] = [:]
    var reads = 0
    var failWrites = false
    var presenceOverride: KeychainStore.Presence?

    var store: CredentialStore {
        CredentialStore(save: { [self] key, account in
            if failWrites { throw CredentialStore.IsolationError.disabled }
            values[account] = key
        }, read: { [self] account in
            reads += 1
            guard let value = values[account] else { throw KeychainStore.ReadProblem.missing }
            return value
        }, delete: { [self] account in
            if failWrites { throw CredentialStore.IsolationError.disabled }
            values[account] = nil
        }, presence: { [self] account in
            presenceOverride ?? (values[account] == nil ? .missing : .present)
        })
    }
}
