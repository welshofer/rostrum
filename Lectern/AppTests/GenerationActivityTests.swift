import Foundation
import Testing
import LecternCore
@testable import Lectern

@MainActor
@Suite struct GenerationActivityTests {
    @MainActor private final class Recorder {
        private(set) var begun = 0
        private(set) var ended = 0
        var held: Bool { begun == ended + 1 }
        var activity: GenerationActivity {
            GenerationActivity { self.begun += 1; return { self.ended += 1 } }
        }
    }

    /// A stored key that cannot be read gets a real run past its guards and
    /// stops it before any request is made.
    private func app(_ context: AppStateTestContext, _ recorder: Recorder) -> AppState {
        let credentials = CredentialStore(save: { _, _ in }, read: { _ in throw KeychainStore.ReadProblem.unreadable(-25308) },
                                          delete: { _ in }, presence: { _ in .present })
        return AppState(skipKeychain: false, defaults: context.defaults,
            libraryDirectory: context.libraryDirectory, credentials: credentials,
            legacyDirectory: context.libraryDirectory.appendingPathComponent("Legacy", isDirectory: true),
            diagnosticsDirectory: context.libraryDirectory.appendingPathComponent("Diagnostics", isDirectory: true),
            generationActivity: recorder.activity)
    }

    @Test func failedGenerationLetsTheDeviceSleepAgain() async throws {
        let context = try AppStateTestContext()
        defer { context.remove() }
        let recorder = Recorder(), app = app(context, recorder)
        app.generate()
        #expect(app.phase == .generating && recorder.held)
        while app.phase == .generating { await Task.yield() }
        #expect(app.lastFailure == .keyUnreadable)
        #expect(recorder.begun == 1 && recorder.ended == 1)
    }

    @Test func cancelledAndFinishedGenerationsLetTheDeviceSleepAgain() throws {
        let context = try AppStateTestContext()
        defer { context.remove() }
        let recorder = Recorder(), app = app(context, recorder)
        app.generate()
        #expect(recorder.held)
        app.cancel()
        #expect(app.phase == .compose && recorder.begun == 1 && recorder.ended == 1)

        // Success leaves the generating phase the same way every other exit does.
        app.generate()
        #expect(recorder.held)
        app.phase = .inspected
        #expect(recorder.begun == 2 && recorder.ended == 2)
        app.phase = .home
        #expect(recorder.begun == 2 && recorder.ended == 2)
        app.cancel()
    }
}
