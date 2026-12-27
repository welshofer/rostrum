import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import QuickLook
#endif
import LecternCore

/// Which set of decks the detail column is showing.
enum LibrarySection: Hashable, CaseIterable {
    case recent, all, lab

    var title: String {
        switch self {
        case .recent: "Recent"
        case .all: "All Decks"
        case .lab: "Library Lab"
        }
    }

    var heading: String {
        switch self {
        case .recent: "Recent Decks"
        case .all: "All Decks"
        case .lab: "Library Lab"
        }
    }

    var symbol: String {
        switch self {
        case .recent: "clock"
        case .all: "folder"
        case .lab: "testtube.2"
        }
    }
}

// MARK: - Sidebar

/// The app's identity, its two verbs, and where the decks are.
///
/// The verbs sit above the navigation rather than inside it because they are
/// actions, not places: pressing New Deck does not select anything.
private struct RecoverySheetTarget: Identifiable {
    let id = UUID()
    let snapshotURL: URL
    let sourceURL: URL?
}

struct LibrarySidebar: View {
    @State private var recoveryTarget: RecoverySheetTarget?
    @State private var importingRecovery = false
    @State private var recoveryError: String?
    @State private var recoveryImport: Task<Void, Never>?
    @Environment(AppState.self) private var app
    @Binding var section: LibrarySection
    /// False where the sidebar covers the library. The list ignores a tap on
    /// the row it already has selected, so on a phone that row would be dead.
    var showsSelection = true
    var onChoose: () -> Void = {}
    var onSettings: () -> Void

    /// `List(selection:)` takes an optional on iOS and a plain value on macOS.
    /// One optional-backed proxy lets both platforms share the same list, and
    /// a deselect (which only iOS can produce) keeps the current section
    /// rather than emptying the detail column.
    ///
    /// Nothing is selected while a task covers the library: the highlight would
    /// name something that is not on screen.
    private var selectionProxy: Binding<LibrarySection?> {
        Binding(get: { showsSelection && app.phase == .home ? section : nil },
                set: { newValue in
                    guard let newValue else { return }
                    section = newValue
                    onChoose()
                })
    }

    var body: some View {
        @Bindable var app = app
        VStack(alignment: .leading, spacing: 0) {
            Label {
                Text("Lectern").font(.title2.weight(.semibold))
            } icon: {
                Image(systemName: "rectangle.on.rectangle.angled")
                    .font(.title2).foregroundStyle(.tint)
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 22)

            GlassEffectContainer(spacing: 4) {
                VStack(spacing: 10) {
                    SidebarAction(title: "New Deck", systemImage: "sparkles", prominent: true) {
                        app.startCreate()
                    }
                    SidebarAction(title: "Inspect Deck…", systemImage: "doc.viewfinder") {
                        app.chooseDeckToInspect()
                    }
                    SidebarAction(title: "Recover Saved Content…", systemImage: "doc.badge.clock") {
                        importingRecovery = true
                    }
                    if let snapshot = app.recoveryURL {
                        SidebarAction(title: "Last Saved Content…", systemImage: "arrow.counterclockwise") {
                            recoveryTarget = RecoverySheetTarget(snapshotURL: snapshot,
                                                                 sourceURL: app.recoverySourceURL)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)

            Divider().padding(.horizontal, 20).padding(.vertical, 18)

            List(selection: selectionProxy) {
                ForEach(LibrarySection.allCases, id: \.self) { item in
                    Label {
                        HStack {
                            Text(item.title)
                            if item == .all, !app.library.isEmpty {
                                Spacer()
                                Text("\(app.library.count)")
                                    .font(.callout.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } icon: {
                        Image(systemName: item.symbol)
                    }
                    .tag(item)
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            // Choosing a section leaves the task on screen, which would stop an
            // export and cannot interrupt a deck being written.
            .disabled(app.phase == .generating || app.isExporting)

            Divider().padding(.horizontal, 20).padding(.bottom, 12)

            // `SettingsLink` is the only supported way to open the Settings
            // scene — the old `showSettingsWindow:` selector is private and has
            // been renamed at least once between releases.
            #if os(macOS)
            SettingsLink {
                SidebarActionLabel(title: "Settings", systemImage: "gearshape")
            }
            .modifier(SidebarActionChrome(prominent: false))
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
            #else
            SidebarAction(title: "Settings", systemImage: "gearshape", action: onSettings)
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            #endif
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .sheet(item: $recoveryTarget) { target in
            RecoveryView(snapshotURL: target.snapshotURL, sourceURL: target.sourceURL)
        }
        // The sidebar outlives the library it belongs to, so a deck opened from
        // Finder or Files would otherwise appear behind these.
        .onChange(of: app.phase) { _, phase in
            guard phase != .home else { return }
            recoveryImport?.cancel()
            recoveryTarget = nil; importingRecovery = false; recoveryError = nil
        }
        .fileImporter(isPresented: $importingRecovery, allowedContentTypes: [.json]) { result in
            recoveryError = FileImportOutcome.handle(result) { url in
                recoveryImport?.cancel()
                recoveryImport = Task {
                    do {
                        try await app.importRenderSnapshot(url)
                        if let snapshot = app.recoveryURL {
                            recoveryTarget = RecoverySheetTarget(snapshotURL: snapshot,
                                                                 sourceURL: app.recoverySourceURL)
                        }
                    } catch {
                        if !Task.isCancelled { recoveryError = AppState.describe(error) }
                    }
                }
            }
        }
        .alert("Couldn’t recover saved content", isPresented: Binding(get: { recoveryError != nil }, set: { if !$0 { recoveryError = nil } })) {
            Button("OK") { recoveryError = nil }
        } message: { Text(recoveryError ?? "") }
    }
}

/// The contents of a sidebar button, without the button.
///
/// Split out so a `Button` and a `SettingsLink` — which cannot be a Button —
/// look identical rather than nearly identical.
private struct SidebarActionLabel: View {
    let title: String
    let systemImage: String
    var prominent = false

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(.body.weight(prominent ? .semibold : .regular))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 9)
            .padding(.horizontal, 12)
            .contentShape(.rect)
    }
}

/// The surface a sidebar action sits on.
private struct SidebarActionChrome: ViewModifier {
    let prominent: Bool

    func body(content: Content) -> some View {
        content
            .buttonStyle(.plain)
            // System Liquid Glass, matching the `.glass` buttons elsewhere;
            // the prominent verb keeps a light accent tint on the glass.
            .glassEffect(prominent ? .regular.tint(Color.accentColor.opacity(0.18)).interactive()
                                   : .regular.interactive(),
                         in: .rect(cornerRadius: 10, style: .continuous))
            .foregroundStyle(prominent ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
    }
}

/// A full-width sidebar button. Bordered rather than plain so the two verbs
/// read as things you press, next to a list of things you go to.
private struct SidebarAction: View {
    let title: String
    let systemImage: String
    var prominent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            SidebarActionLabel(title: title, systemImage: systemImage, prominent: prominent)
        }
        .modifier(SidebarActionChrome(prominent: prominent))
    }
}

// MARK: - Grid

/// The decks themselves.
struct DeckGridView: View {
    @Environment(AppState.self) private var app
    let section: LibrarySection
    @Binding var query: String
    let layout: LibraryLayout
    /// Fixed, and decided by the window rather than by this column's width —
    /// see `ContentView.deckColumnCount`. Flexible columns then let the cards
    /// resize with the sidebar instead of being re-dealt into new slots.
    let columnCount: Int
    /// Opens Settings where there is no Settings scene (iOS); macOS uses
    /// `SettingsLink` and never calls it.
    var onSettings: () -> Void
    @State private var renaming: DeckFile?
    @State private var draftName = ""
    @State private var pendingDelete: DeckFile?

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 22, alignment: .top),
              count: max(1, columnCount))
    }

    private var isSearching: Bool { !query.allSatisfy(\.isWhitespace) }

    /// Recent is a short list to look at, not a place to search within: a query
    /// typed there still finds every deck, instead of claiming an older one
    /// does not exist.
    private var decks: [DeckFile] {
        if !isSearching, section == .recent { return Array(app.library.prefix(12)) }
        return DeckSearch.matching(query, in: app.library)
    }

    var body: some View {
        Group {
            if layout == .list && !decks.isEmpty {
                VStack(alignment: .leading, spacing: 26) {
                    header
                        .padding(.horizontal, 32)
                        .padding(.top, 20)
                    DeckListView(decks: decks) { deck in
                        renaming = deck
                        draftName = deck.name
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 26) {
                        header
                        if decks.isEmpty {
                            empty
                        } else {
                            LazyVGrid(columns: columns, alignment: .leading, spacing: 30) {
                                ForEach(decks) { deck in
                                    DeckCardView(deck: deck,
                                                 onRename: {
                                                     renaming = deck
                                                     draftName = deck.name
                                                 },
                                                 onDelete: {
                                                     pendingDelete = DeckDeletionRequest.requesting(deck)
                                                 })
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 32)
                    .padding(.top, 20)
                    .padding(.bottom, 36)
                }
            }
        }
        .task { await app.refreshLibraryAndWait() }
        // The list shows slide count as a sortable column, so it needs every
        // value rather than one per visible row. Cheap now that a count is one
        // zip entry, and cached after the first pass.
        .task(id: "\(layout.rawValue)-\(app.libraryRevision)") {
            if layout == .list { await app.loadSlideCounts() }
        }
        // A deck is the output of a paid model call, so removing one asks
        // first — owned by the grid rather than each card so LazyVGrid cell
        // recycling never drops the confirmation dialog.
        .confirmationDialog(
            pendingDelete.map { "Delete “\($0.name)”?" } ?? "",
            isPresented: Binding(get: { pendingDelete != nil },
                                 set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                pendingDelete = DeckDeletionRequest.confirming(pendingDelete, in: app)
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: {
            Text(DeckDeletionRequest.explanation)
        }
        .alert("Rename deck",
               isPresented: Binding(get: { renaming != nil },
                                    set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $draftName)
            Button("Rename") {
                if let deck = renaming { app.renameInLibrary(deck, to: draftName) }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        } message: {
            Text("The file is renamed too, so it reads the same in Finder.")
        }
        .alert("Couldn't rename that deck",
               isPresented: Binding(get: { app.renameProblem != nil },
                                    set: { if !$0 { app.renameProblem = nil } })) {
            Button("OK", role: .cancel) { app.renameProblem = nil }
        } message: {
            Text(app.renameProblem ?? "")
        }
        .alert("Couldn't delete that deck",
               isPresented: Binding(get: { app.deleteProblem != nil && !app.isShowingLibrary },
                                    set: { if !$0 && !app.isShowingLibrary { app.deleteProblem = nil } })) {
            Button("OK", role: .cancel) { app.deleteProblem = nil }
        } message: {
            Text(app.deleteProblem ?? "")
        }
    }

    private var header: some View {
        // The hint goes first when it does not fit whole, as on a phone.
        ViewThatFits(in: .horizontal) {
            header(hint: true)
            header(hint: false)
        }
    }

    private func header(hint: Bool) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(isSearching ? "Search Results" : section.heading)
                .font(.system(.largeTitle, design: .default, weight: .bold))
                .lineLimit(1).minimumScaleFactor(0.6)
            Spacer(minLength: 16)
            if hint {
                Text("Start with a new deck")
                    .font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Button("Create") { app.startCreate() }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .fixedSize()
        }
    }

    @ViewBuilder private var empty: some View {
        if isSearching {
            ContentUnavailableView.search(text: query)
                .frame(maxWidth: .infinity, minHeight: 320)
        } else if app.isTestSession || app.keyStorageUnavailable {
            ContentUnavailableView {
                Label(app.isTestSession ? "Lectern test session" : "Keychain access unavailable",
                      systemImage: app.isTestSession ? "testtube.2" : "lock")
            } description: {
                Text(app.isTestSession ? AppState.testSessionAdvice : AppState.unreadableKeyAdvice)
            } actions: {
                if !app.isTestSession {
                    Button("Retry Keychain") { app.refreshKeyAvailability() }
                        .buttonStyle(.glassProminent)
                }
                Button("Inspect a deck") { app.chooseDeckToInspect() }
                    .buttonStyle(.glass)
            }
            .frame(maxWidth: .infinity, minHeight: 320)
        } else if !app.hasKey {
            // First run. Create needs a key and will fail on the first press
            // without one, and nothing used to say so — while Inspect works
            // perfectly well with no key at all.
            ContentUnavailableView {
                Label("Welcome to Lectern", systemImage: "sparkles")
            } description: {
                Text("Describe a deck and Lectern writes the .pptx. "
                     + "That needs an API key — or open a deck you already have, "
                     + "which needs nothing.")
            } actions: {
                VStack(spacing: 10) {
                    #if os(macOS)
                    SettingsLink { Text("Add an API key") }
                        .buttonStyle(.glassProminent)
                    #else
                    Button("Add an API key") { onSettings() }
                        .buttonStyle(.glassProminent)
                    #endif
                    Button("Inspect a deck instead") { app.chooseDeckToInspect() }
                        .buttonStyle(.glass)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 320)
        } else {
            ContentUnavailableView {
                Label("No decks yet", systemImage: "rectangle.stack")
            } description: {
                Text("Decks you make are saved to your Lectern folder and appear here.")
            } actions: {
                Button("New Deck") { app.startCreate() }.buttonStyle(.glassProminent)
            }
            .frame(maxWidth: .infinity, minHeight: 320)
        }
    }
}

// MARK: - Deletion

/// The two things "Delete…" goes through in the redesigned library: asking,
/// then (only once the user confirms) acting. Shared by `DeckGridView`'s,
/// `DeckListView`'s, and `DeckLibrarySheet`'s confirmation dialogs so the rule
/// — nothing is deleted before the second step — has one implementation, and is
/// directly testable without hosting the SwiftUI view that owns the `@State`
/// gating it (`@State` only takes effect once a view is installed in a live
/// hierarchy, which a bare unit test cannot arrange).
enum DeckDeletionRequest {
    /// What "Delete…" always does: hand the deck to the pending slot. It is
    /// never the thing that deletes.
    static func requesting(_ deck: DeckFile) -> DeckFile? { deck }

    /// What the confirmation dialog's own "Delete" button does: perform the
    /// deletion and clear the pending slot.
    @MainActor
    static func confirming(_ pending: DeckFile?, in app: AppState) -> DeckFile? {
        if let pending { app.deleteFromLibrary(pending) }
        return nil
    }

    /// Matches `DeckLibrarySheet`'s wording: the delete is recoverable
    /// wherever the platform has a Trash, and plainly irreversible where it
    /// does not.
    static var explanation: String {
        #if os(macOS)
        "It moves to the Trash, so you can put it back."
        #else
        "This can't be undone."
        #endif
    }
}

// MARK: - One card

/// A deck as a cover, a name and two facts.
///
/// The cover is drawn from the deck's own theme rather than rasterized from its
/// first slide: a real render costs a WebKit snapshot per card, and the thing
/// that makes a deck recognisable at this size is its colour and its title, not
/// its layout.
struct DeckCardView: View {
    @Environment(AppState.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let deck: DeckFile
    /// Renaming and deletion confirmations are presented by the grid, not the
    /// card: alerts and dialogs owned by a cell inside a LazyVGrid go away with
    /// the cell when it scrolls.
    var onRename: () -> Void = {}
    var onDelete: () -> Void = {}

    @State private var loadedCard: (deck: DeckFile, card: DeckCard)?
    @State private var hovering = false

    private var card: DeckCard? {
        guard let loadedCard, loadedCard.deck == deck else { return nil }
        return loadedCard.card
    }

    var body: some View {
        // A real Button, not a tap gesture wearing `.isButton`: the trait made
        // it *look* activatable to VoiceOver and to the keyboard while only a
        // mouse could actually open it. A Button gets press, focus, keyboard
        // activation and the trait for free, and they agree with each other.
        Button {
            app.inspect(deckAt: deck.url)
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                DeckThumbnail(url: deck.url,
                              fallbackTitle: deck.name,
                              version: deck.modified,
                              width: 340)
                    .frame(maxWidth: .infinity)
                    // Slides are 16:9, so the card is too — a deck's own
                    // picture arrives uncropped rather than trimmed to a nicer
                    // rectangle.
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(.primary.opacity(0.10))
                    }
                    .shadow(color: .black.opacity(hovering ? 0.18 : 0.10),
                            radius: hovering ? 14 : 6, y: hovering ? 7 : 3)
                    .scaleEffect(hovering && !reduceMotion ? 1.015 : 1)

                VStack(alignment: .leading, spacing: 3) {
                    Text(deck.name)
                        .font(.body.weight(.semibold))
                        .lineLimit(1).truncationMode(.middle)
                    Text("Modified \(deck.modified.formatted(date: .abbreviated, time: .omitted))")
                        .font(.callout).foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(card.map { "\($0.slideCount) slide\($0.slideCount == 1 ? "" : "s")" }
                         ?? deck.byteCount.formattedByteCount)
                        .font(.callout).foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .contentTransition(.opacity)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: hovering)
        .accessibilityLabel(accessibilityText)
        .accessibilityHint("Opens this deck in the inspector")
        .contextMenu { menu }
        .task(id: deck) {
            let target = deck
            let fetched = await DeckCardIndex.shared.card(for: target)
            guard !Task.isCancelled else { return }
            loadedCard = fetched.map { (deck: target, card: $0) }
        }
    }

    private var accessibilityText: String {
        var parts = [deck.name,
                     "modified \(deck.modified.formatted(date: .abbreviated, time: .omitted))"]
        if let card { parts.append(card.slideCount.counted("slide")) }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder private var menu: some View {
        Button("Inspect") { app.inspect(deckAt: deck.url) }
        Button("Rename…") { onRename() }
        #if os(macOS)
        Button("Open in PowerPoint") { NSWorkspace.shared.open(deck.url) }
        Button("Reveal in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([deck.url])
        }
        #endif
        ShareLink(item: deck.url)
        Divider()
        Button("Delete…", role: .destructive) { onDelete() }
    }
}

private extension Int {
    var formattedByteCount: String {
        ByteCountFormatter.string(fromByteCount: Int64(self), countStyle: .file)
    }
}
