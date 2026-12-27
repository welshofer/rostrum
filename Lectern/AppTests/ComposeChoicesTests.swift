import Foundation
import Testing
@testable import Lectern

@MainActor
@Suite struct ComposeChoicesTests {
    private func defaults() -> (UserDefaults, String) {
        let name = "LecternComposeTests.\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    @Test func choicesReturnAfterARelaunchButThePromptDoesNot() {
        let (d, name) = defaults()
        defer { d.removePersistentDomain(forName: name) }
        let app = AppState(skipKeychain: true, defaults: d)
        #expect(app.audience == "General" && app.goal == "inform" && app.slideCount == 12 && app.includeNotes)
        app.audience = "Investors"
        app.goal = "persuade"
        app.slideCount = 7
        app.includeNotes = false
        app.prompt = "Confidential merger plan"

        let relaunched = AppState(skipKeychain: true, defaults: d)
        #expect(relaunched.audience == "Investors" && relaunched.goal == "persuade")
        #expect(relaunched.slideCount == 7 && !relaunched.includeNotes)
        #expect(relaunched.prompt.isEmpty)
        #expect(!(d.persistentDomain(forName: name) ?? [:]).values.contains { "\($0)".contains("merger") })
    }

    /// Shortening one deck that did not fit is not a new preference.
    @Test func usingFewerSlidesOnceKeepsTheUsualLength() {
        let (d, name) = defaults()
        defer { d.removePersistentDomain(forName: name) }
        let app = AppState(skipKeychain: true, defaults: d)
        app.slideCount = 30
        app.useFewerSlides()
        #expect(app.slideCount == 18 && app.phase == .compose)
        #expect(AppState(skipKeychain: true, defaults: d).slideCount == 30)
        app.slideCount = 17
        #expect(AppState(skipKeychain: true, defaults: d).slideCount == 17)
    }

    @Test func valuesThisVersionDoesNotOfferFallBack() {
        let (d, name) = defaults()
        defer { d.removePersistentDomain(forName: name) }
        d.set("Astronauts", forKey: "audience")
        d.set("confuse", forKey: "goal")
        d.set(400, forKey: "slideCount")
        let app = AppState(skipKeychain: true, defaults: d)
        #expect(app.audience == "General" && app.goal == "inform" && app.slideCount == 12)
    }
}
