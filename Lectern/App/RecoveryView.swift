import SwiftUI
import LecternCore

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
    @State private var scratch: URL?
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
                        Text("\(candidate.slideCount) slides in the revised copy").font(.headline)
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
            do {
                let url = snapshotURL
                let worker = Task.detached(priority: .userInitiated) { () throws -> ([IRSlide], URL) in
                    try Task.checkCancellation()
                    let saved = try RenderSnapshot.load(url)
                    try Task.checkCancellation()
                    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                        attributes: [.posixPermissions: 0o700])
                    return (saved.deck.slides, dir)
                }
                let (savedSlides, dir) = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: {
                    worker.cancel()
                }
                guard !Task.isCancelled else {
                    Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: dir) }
                    return
                }
                slides = savedSlides
                selected = savedSlides.first?.id ?? ""
                scratch = dir
            } catch is CancellationError {
            } catch {
                problem = AppState.describe(error)
            }
        }
        .onDisappear {
            task?.cancel()
            // Cleanup is performed after the renderer exits, not while it writes.
            let running = task, directory = scratch
            Task.detached(priority: .utility) {
                await running?.value
                if let directory { try? FileManager.default.removeItem(at: directory) }
            }
        }
    }

    private func preview() {
        guard let scratch else { return }
        task?.cancel()
        candidate = nil; problem = nil; busy = true
        let id = selected, choice = variant, source = rebuildDeck ? nil : sourceURL
        task = Task {
            defer { busy = false }
            do {
                let result = try await DeckRenderer().retrySlide(snapshotURL: snapshotURL, sourceURL: source,
                    slideID: id, variant: choice, into: scratch)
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
        let destination = directory.appendingPathComponent(stem + "-" + UUID().uuidString.prefix(8) + ".pptx")
        task = Task {
            defer { busy = false }
            do {
                try Task.checkCancellation()
                let worker = Task.detached(priority: .userInitiated) { () throws -> Void in
                    try Task.checkCancellation()
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try Task.checkCancellation()
                    try FileManager.default.copyItem(at: source, to: destination)
                }
                try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: {
                    worker.cancel()
                }
                if Task.isCancelled {
                    Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: destination) }
                    return
                }
                let saved = DeckResult.savedCopy(of: candidate, at: destination)
                app.acceptRecoveredDeck(saved); dismiss()
            } catch is CancellationError {
                Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: destination) }
            } catch {
                problem = AppState.describe(error)
            }
        }
    }
}
