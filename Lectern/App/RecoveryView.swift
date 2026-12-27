import SwiftUI
import LecternCore

/// A private folder for layout previews that lasts as long as the recovery
/// screen. Tied to that screen's lifetime because `onDisappear` also runs when
/// a slide is shown larger over it, while a preview is still waiting to be saved.
final class RecoveryScratch: Sendable {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    deinit {
        let url = url
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: url) }
    }
}

/// Preview a local recomposition before saving a new document. No model request.
struct RecoveryView: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    let snapshotURL: URL
    let sourceURL: URL?
    @State private var slides: [IRSlide] = []
    @State private var selected = ""
    @State private var variant = 1
    @State private var candidate: DeckResult?
    @State private var problem: String?
    @State private var busy = false
    @State private var task: Task<Void, Never>?
    @State private var scratch: RecoveryScratch?
    @State private var rebuildDeck = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(sourceURL == nil ? "Recover saved content" : "Recompose a slide").font(.title2.bold())
                    Text("Uses your saved text, images and design. No generation cost. Your original deck stays intact.")
                        .foregroundStyle(.secondary)
                    if sourceURL != nil {
                        Toggle("Rebuild the entire deck from saved content", isOn: $rebuildDeck)
                            .disabled(busy)
                            .onChange(of: rebuildDeck) { candidate = nil; problem = nil }
                        Text(rebuildDeck
                             ? "Creates a new deck and allows the page count to change. Edits and review comments added after generation are kept only in your original file."
                             : "Changes the selected slide and its continuation pages. Other slides, notes and review comments are preserved.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Picker("Slide", selection: $selected) {
                        ForEach(slides) { Text($0.title ?? $0.id).tag($0.id) }
                    }.disabled(busy).onChange(of: selected) { candidate = nil }
                    Picker("Layout", selection: $variant) {
                        Text("Best fit").tag(0)
                        Text("Alternative 1").tag(1)
                        Text("Alternative 2").tag(2)
                    }.disabled(busy).onChange(of: variant) { candidate = nil }
                    Text("Some templates have only one compatible layout. Preview is approximate; check the saved deck in PowerPoint.")
                        .font(.caption).foregroundStyle(.secondary)
                    if busy { ProgressView("Composing saved content…") }
                    if let candidate {
                        Text("\(candidate.slideCount.counted("slide")) in the revised copy").font(.headline)
                        if !candidate.previewWarnings.isEmpty {
                            PreviewFindingsView(groups: candidate.previewFindingGroups)
                        }
                        if !candidate.warnings.isEmpty {
                            DisclosureGroup("Layout adjustments (\(candidate.warnings.count))") {
                                ForEach(Array(candidate.warnings.enumerated()), id: \.offset) { _, warning in
                                    Text(warning).font(.caption)
                                }
                            }
                        }
                        SlideContactSheet(records: candidate.previewRecords, total: candidate.slideCount)
                            .frame(minHeight: 280)
                            // Covering this screen would cancel a save in progress.
                            .disabled(busy)
                    }
                    if let problem {
                        Label {
                            Text(problem).foregroundStyle(.secondary).textSelection(.enabled)
                        } icon: {
                            Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
            }
            Divider()
            HStack {
                Button("Cancel") { task?.cancel(); dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Preview Layout") { preview() }.disabled(busy || selected.isEmpty)
                Button("Save Revised Copy") { save() }.disabled(busy || candidate == nil)
                    .buttonStyle(.glassProminent)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
        #if os(macOS)
        .frame(minWidth: 580, minHeight: 380)
        #endif
        .task {
            // Runs again when a slide shown larger is closed.
            guard scratch == nil else { return }
            do {
                let url = snapshotURL
                let worker = Task.detached(priority: .userInitiated) { () throws -> ([IRSlide], RecoveryScratch) in
                    try Task.checkCancellation()
                    let saved = try RenderSnapshot.load(url)
                    try Task.checkCancellation()
                    return (saved.deck.slides, try RecoveryScratch())
                }
                let (savedSlides, folder) = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: {
                    worker.cancel()
                }
                guard !Task.isCancelled else { return }
                slides = savedSlides
                selected = savedSlides.first?.id ?? ""
                scratch = folder
            } catch is CancellationError {
            } catch {
                problem = AppState.describe(error)
            }
        }
        .onDisappear { task?.cancel() }
    }

    private func preview() {
        guard let scratch else { return }
        task?.cancel()
        candidate = nil; problem = nil; busy = true
        let id = selected, choice = variant, source = rebuildDeck ? nil : sourceURL
        task = Task {
            defer { busy = false }
            do {
                // A folder of its own, or the second preview would be numbered
                // and the saved copy would inherit that number.
                // Holding `scratch` keeps the folder until the renderer is done.
                let result = try await DeckRenderer().retrySlide(snapshotURL: snapshotURL, sourceURL: source,
                    slideID: id, variant: choice, into: scratch.url.appendingPathComponent(UUID().uuidString))
                try Task.checkCancellation()
                candidate = result
            } catch is CancellationError { }
            catch { problem = AppState.describe(error) }
        }
    }

    private func save() {
        guard let candidate else { return }
        task?.cancel()
        busy = true
        problem = nil
        let directory = app.effectiveLibraryDirectory
        let source = candidate.url
        let stem = source.deletingPathExtension().lastPathComponent
        task = Task {
            defer { busy = false }
            do {
                try Task.checkCancellation()
                // Copies and looks for a free name off the main thread.
                let copy = try await Task.detached(priority: .userInitiated) {
                    try DeckStorage.prepareDeckCopy(from: source, title: stem, into: directory)
                }.value
                // Nothing is listed until the commit, so a cancelled save only
                // leaves a hidden file to remove.
                defer { copy.discard() }
                try Task.checkCancellation()
                let saved = DeckResult.savedCopy(of: candidate, at: try copy.commit())
                app.acceptRecoveredDeck(saved); dismiss()
            } catch is CancellationError {
            } catch {
                problem = AppState.describe(error)
            }
        }
    }
}
