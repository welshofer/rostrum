import Foundation
import Testing
import UniformTypeIdentifiers
import Rostrum
import LecternCore
@testable import Lectern

@MainActor
@Suite struct OpenDocumentTests {
    @Test func aDeckOpenedFromElsewhereIsInspected() async throws {
        let context = try AppStateTestContext()
        defer { context.remove() }
        let deck = try Presentation()
        try deck.titleSlide("From Finder")
        let url = context.libraryDirectory.appendingPathComponent("From Finder.pptx")
        try deck.save(to: url)
        context.app.isShowingLibrary = true
        #expect(context.app.open(url) == nil)
        #expect(context.app.phase == .inspecting && !context.app.isShowingLibrary)
        let limit = ContinuousClock.now + .seconds(20)
        while context.app.phase == .inspecting, ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(10)) }
        #expect(context.app.phase == .inspected && context.app.inspection?.fileURL == url)
    }

    @Test func aDeckOpenedDuringGenerationWaitsAndSaysSo() throws {
        let context = try AppStateTestContext()
        defer { context.remove() }
        context.app.phase = .generating
        for name in ["Board review", "Sales"] {
            let message = context.app.open(URL(fileURLWithPath: "/tmp/\(name).pptx"))
            #expect(message == "Lectern is still writing a deck. Open files again when it finishes.")
        }
        #expect(context.app.phase == .generating && context.app.inspection == nil)
    }

    /// Finder sends each selected file on its own, one right after another.
    @Test func openingSeveralDecksSaysWhichOneIsShown() throws {
        let context = try AppStateTestContext()
        defer { context.remove() }
        #expect(context.app.open(URL(fileURLWithPath: "/tmp/First.pptx")) == nil)
        #expect(context.app.open(URL(fileURLWithPath: "/tmp/Second.pptx"))
            == "Lectern inspects one deck at a time. It is now opening “Second.pptx”.")
        context.app.goHome()
    }

    /// An answer to a chooser that was left open would apply to the new deck.
    @Test func openingADeckClosesWhateverWasInFront() throws {
        let context = try AppStateTestContext()
        defer { context.remove() }
        let app = context.app
        app.isShowingLibrary = true
        app.isChoosingDeckToInspect = true
        app.isChoosingExportDestination = true
        #expect(app.open(URL(fileURLWithPath: "/tmp/Other.pptx")) == nil)
        #expect(!app.isShowingLibrary && !app.isChoosingDeckToInspect && !app.isChoosingExportDestination)
        app.goHome()
    }

    /// The declaration lives in a property list the compiler never checks.
    @Test func everyTypeTheInspectorReadsIsDeclaredWithoutTakingOver() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Info.plist")
        let plist = try #require(PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any])
        let types = try #require(plist["CFBundleDocumentTypes"] as? [[String: Any]])
        #expect(Set(types.flatMap { $0["LSItemContentTypes"] as? [String] ?? [] }) == Set(ContentView.deckTypes.map(\.identifier)))
        // PowerPoint and Keynote stay the default apps.
        #expect(types.allSatisfy { $0["LSHandlerRank"] as? String == "Alternate" })
    }
}
