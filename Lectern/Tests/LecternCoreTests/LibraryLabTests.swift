import Foundation
import Testing
import Rostrum
@testable import LecternCore

@Suite("Library Lab file pipeline", .serialized)
struct LibraryLabTests {
    @Test func catalogIsCompleteAndUnambiguous() {
        let recipes = [ImportedFidelityRecipe.catalog, TextReplacementRecipe.catalog] + DrawingLabRecipes.catalog + DocumentLabRecipes.catalog + PlatformLabRecipes.catalog
        #expect(recipes.count == LibraryDemoID.allCases.count)
        #expect(Set(recipes.map(\.id)).count == recipes.count)
        #expect(LibraryLab.catalog.map(\.id) == LibraryDemoID.allCases)
        for recipe in recipes {
            #expect(!recipe.title.isEmpty && !recipe.summary.isEmpty && !recipe.operations.isEmpty)
            #expect(Set(recipe.operations).count == recipe.operations.count)
            #expect(recipe.inputs.contains(.alternative) == (recipe.alternativeLabel != nil))
        }
    }

    @Test("Every app demo saves, reopens, previews and extracts", arguments: LibraryDemoID.allCases)
    func everyDemo(_ id: LibraryDemoID) throws {
        // Opt-in artifact retention makes exactly the same test output available
        // for native PowerPoint review, without introducing a second demo path.
        let retained = ProcessInfo.processInfo.environment["LECTERN_LAB_ARTIFACTS"].map { URL(fileURLWithPath: $0) }
        let parent = retained ?? FileManager.default.temporaryDirectory.appendingPathComponent("LabTests-" + UUID().uuidString)
        defer { if retained == nil { try? FileManager.default.removeItem(at: parent) } }
        let result = try LibraryLab.run(id, in: parent)
        #expect(result.id == id)
        #expect(result.passed, "\(id): \(result.checks.filter { !$0.passed })")
        #expect(result.slideCount > 0)
        #expect(result.coverSVG?.contains("<svg") == true)
        #expect(FileManager.default.fileExists(atPath: result.markdownURL.path))
        #expect(result.artifacts.contains(result.afterURL) && result.artifacts.contains(result.reportURL))
        #expect(result.artifacts.contains(result.markdownURL))
        let report = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: result.reportURL)) as? [String: Any])
        #expect(report["recipe"] as? String == id.rawValue)
        #expect(report["operations"] as? [String] == LibraryLab.catalog.first { $0.id == id }?.operations)
        #expect((report["checks"] as? [[String: Any]])?.count == result.checks.count)
        #expect((report["findings"] as? [[String: Any]])?.count == result.findings.count)
        let reopened = try Presentation(contentsOf: result.afterURL)
        #expect(reopened.slides.count == result.slideCount)
        let svgs = try FileManager.default.contentsOfDirectory(at: result.directory.appendingPathComponent("previews"), includingPropertiesForKeys: nil)
        #expect(svgs.filter { $0.lastPathComponent.hasPrefix("slide-") }.count == result.slideCount)
        if let before = result.beforeURL { #expect(try Data(contentsOf: before) != Data(contentsOf: result.afterURL)) }
    }

    @Test func invalidInputDoesNotCreateFiles() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("InvalidLab-" + UUID().uuidString)
        for options in [LibraryLabOptions(text: " "), .init(text: String(repeating: "x", count: 241)),
                        .init(accentHex: "#12345"), .init(accentHex: "１２３４５６"),
                        .init(sampleSize: 1), .init(sampleSize: 13)] {
            #expect(throws: LibraryLabError.self) { try LibraryLab.run(.shapes, options: options, in: parent) }
            #expect(!FileManager.default.fileExists(atPath: parent.path))
        }
    }

    /// The sample text can itself be one of the placeholders it replaces.
    @Test(arguments: ["{{client}}", "{{date}}"])
    func aTemplateCanBeFilledInWithAPlaceholder(text: String) throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("FillInLab-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: parent) }
        let result = try LibraryLab.run(.textReplacement, options: .init(text: text), in: parent)
        #expect(result.passed, "\(result.checks.filter { !$0.passed })")
    }

    @Test func hiddenInputsCannotInvalidateADifferentRecipe() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("HiddenLab-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: parent) }
        let result = try LibraryLab.run(.tableStructure, options: .init(accentHex: "bad"), in: parent)
        #expect(result.passed)
        #expect(result.options.accentHex == LibraryLabOptions().accentHex)
    }

    @Test func cancellationDoesNotCreateFiles() async throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("CancelledLab-" + UUID().uuidString)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try LibraryLab.run(.tableStructure, in: parent)
        }
        do { _ = try await task.value; Issue.record("Cancelled run succeeded") }
        catch { #expect(error is CancellationError) }
        #expect(!FileManager.default.fileExists(atPath: parent.path))
    }

    @Test func repeatedRunsKeepIndependentArtifacts() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("RepeatedLab-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: parent) }
        let first = try LibraryLab.run(.tableStructure, options: .init(text: "First"), in: parent)
        let bytes = try Data(contentsOf: first.afterURL)
        let second = try LibraryLab.run(.tableStructure, options: .init(text: "Second", alternative: true), in: parent)
        #expect(first.directory != second.directory)
        #expect(first.passed && second.passed)
        #expect(try Data(contentsOf: first.afterURL) == bytes)
        #expect(try Data(contentsOf: second.afterURL) != bytes)
    }

    @Test func failedArtifactWriteRemovesOnlyItsOwnRun() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("FailedLab-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        let sentinel = parent.appendingPathComponent("keep.txt")
        try Data("existing file".utf8).write(to: sentinel)
        #expect(throws: LibraryLabError.self) {
            try LibraryLab.perform(.slides, options: .init(), in: parent) {
                LibraryLabDraft(deck: try LibraryLabSupport.deck(title: "Failed draft"), extraFiles: ["../escape": Data()])
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path) == ["keep.txt"])
        #expect(try String(contentsOf: sentinel, encoding: .utf8) == "existing file")
    }

    @Test func caseInsensitiveReservedNamesControlCharsAndMultiNotesReuse() throws {
        // 1. Control characters / newlines in options.text must fail validation without creating files.
        let invalidParent = FileManager.default.temporaryDirectory.appendingPathComponent("ControlLab-" + UUID().uuidString)
        for badText in ["Line1\nLine2", "Carriage\rReturn", "Tab\tChar", "Null\u{0000}Byte", "Del\u{007F}Char"] {
            #expect(throws: LibraryLabError.self) {
                try LibraryLab.run(.shapes, options: .init(text: badText), in: invalidParent)
            }
            #expect(!FileManager.default.fileExists(atPath: invalidParent.path))
        }

        // 2. Case-insensitive reserved names and case-colliding duplicate extra files must be rejected.
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("ReservedLab-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        for badName in ["Report.json", "PREVIEWS", "Extracted", "SLIDES.PPTX", "SLIDES-BEFORE.PPTX", "bad\nname.txt"] {
            #expect(throws: LibraryLabError.self) {
                try LibraryLab.perform(.slides, options: .init(), in: parent) {
                    let deck = try LibraryLabSupport.deck(title: "Before")
                    return LibraryLabDraft(deck: deck, before: try deck.serializedData(), extraFiles: [badName: Data("x".utf8)])
                }
            }
        }
        #expect(throws: LibraryLabError.self) {
            try LibraryLab.perform(.slides, options: .init(), in: parent) {
                LibraryLabDraft(
                    deck: try LibraryLabSupport.deck(title: "DupCase"),
                    extraFiles: ["Note.txt": Data("a".utf8), "note.txt": Data("b".utf8)]
                )
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty)

        // 3. Multi-notes deck renders all notes previews with byte-for-byte parity against DeckInspector.inspectNotesPage.
        let result = try LibraryLab.perform(.notes, options: .init(), in: parent) {
            let deck = try LibraryLabSupport.deck(title: "MultiNotes")
            try deck.slides[0].setNotes("First slide speaker note.")
            let second = try deck.bulletSlide("Second", ["Point A"])
            try second.setNotes("Second slide speaker note.")
            let third = try deck.bulletSlide("Third", ["Point B"])
            try third.setNotes("Third slide speaker note.")
            return LibraryLabDraft(deck: deck)
        }
        #expect(result.passed)
        let previewsDir = result.directory.appendingPathComponent("previews")
        for slideNumber in 1...3 {
            let rendered = try String(contentsOf: previewsDir.appendingPathComponent(String(format: "notes-%02d.svg", slideNumber)), encoding: .utf8)
            let expected = try DeckInspector.inspectNotesPage(deckAt: result.afterURL, slideNumber: slideNumber)
            #expect(rendered == expected.svg)
        }
    }

    @Test("Every demo ID has a catalog recipe and effective options")
    func everyIDHasRecipe() {
        #expect(LibraryLab.catalog.count == LibraryDemoID.allCases.count)
        for id in LibraryDemoID.allCases {
            #expect(LibraryLab.catalog.contains { $0.id == id }, "No catalog entry for \(id.rawValue)")
            #expect(LibraryLab.recipe(for: id)?.id == id)
            _ = LibraryLab.effectiveOptions(.init(), for: id)
        }
    }
}
