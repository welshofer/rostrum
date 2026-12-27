import SwiftUI
import LecternCore

/// Where the viewer is in the deck. Kept apart from the view so order, slide
/// numbers and the two ends can be tested without a window.
struct SlideViewerPosition: Equatable, Identifiable {
    let records: [SlidePreviewRecord]
    private(set) var index: Int

    /// Opens on a slide's own number, which is not its place in `records` when
    /// a deck's previews start partway through.
    init?(records: [SlidePreviewRecord], opening number: Int) {
        guard let index = records.firstIndex(where: { $0.number == number }) else { return nil }
        self.records = records
        self.index = index
    }

    var id: Int { records[index].number }
    var record: SlidePreviewRecord { records[index] }
    var isFirst: Bool { index == 0 }
    var isLast: Bool { index == records.count - 1 }

    /// Stops at both ends, as a slide show does, rather than wrapping around.
    mutating func move(by offset: Int) {
        index = min(max(index + offset, 0), records.count - 1)
    }
}

/// One slide at reading size, with the rest of the deck an arrow key away.
///
/// Drawn live rather than enlarged from the thumbnail: the preview is vector
/// artwork, so text stays sharp at any size.
struct SlideViewer: View {
    let total: Int
    @State private var position: SlideViewerPosition
    @Environment(\.dismiss) private var dismiss

    init(position: SlideViewerPosition, total: Int) {
        self.total = total
        _position = State(initialValue: position)
    }

    /// The largest slide that fits in four fifths of a screen, plus the margin
    /// and the bar below it. Reading size depends on the display, not on a
    /// number that is small on one and too tall for another.
    static func idealSize(aspectRatio: CGFloat, screen: CGSize) -> CGSize {
        let available = CGSize(width: screen.width * 0.8 - 40, height: screen.height * 0.8 - 100)
        let width = min(available.width, available.height * aspectRatio)
        return CGSize(width: max(width + 40, minimumSize.width),
                      height: max(width / aspectRatio + 100, minimumSize.height))
    }

    static let minimumSize = CGSize(width: 560, height: 420)

    #if os(macOS)
    private var idealSize: CGSize {
        Self.idealSize(aspectRatio: position.record.geometry.aspectRatio,
                       screen: NSScreen.main?.visibleFrame.size ?? CGSize(width: 1440, height: 900))
    }
    #endif

    var body: some View {
        let record = position.record
        VStack(spacing: 0) {
            SlidePreview(svg: record.displaySVG)
                .aspectRatio(record.geometry.aspectRatio, contentMode: .fit)
                .overlay { Rectangle().strokeBorder(.primary.opacity(0.12)) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(record.accessibilityLabel(total: total))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(20)
            Divider()
            HStack(spacing: 12) {
                // Shortcuts on real buttons, not key handlers on the slide: they
                // work wherever keyboard focus is, and show up in accessibility.
                Button { position.move(by: -1) } label: { Image(systemName: "chevron.left") }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                    .disabled(position.isFirst)
                    .accessibilityLabel("Previous slide")
                    .help("Previous slide (←)")
                Button { position.move(by: 1) } label: { Image(systemName: "chevron.right") }
                    .keyboardShortcut(.rightArrow, modifiers: [])
                    .disabled(position.isLast)
                    .accessibilityLabel("Next slide")
                    .help("Next slide (→)")
                VStack(alignment: .leading, spacing: 2) {
                    Text("Slide \(record.number) of \(total)").font(.callout.weight(.semibold)).monospacedDigit()
                    if !record.title.isEmpty {
                        Text(record.title).font(.callout).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.tail)
                    }
                }
                .accessibilityHidden(true)   // the slide itself already says both
                Spacer(minLength: 12)
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.glassProminent)
            }
            .buttonStyle(.glass)
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
        #if os(macOS)
        .frame(minWidth: Self.minimumSize.width, idealWidth: idealSize.width,
               minHeight: Self.minimumSize.height, idealHeight: idealSize.height)
        // A sheet is otherwise as wide as a form, whatever its content asks for.
        .presentationSizing(.fitted)
        #endif
    }
}
