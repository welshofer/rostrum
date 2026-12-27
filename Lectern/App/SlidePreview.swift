import SwiftUI
import WebKit
import LecternCore

/// One slide, as Rostrum rendered it.
///
/// The SVG comes from `Presentation.renderSVG(slideAt:)` run on the deck that
/// was actually written — same theme resolution, same placeholder inheritance,
/// same text. Drawing a preview from the `DeckIR` instead would be a second
/// implementation of layout, free to disagree with the file the user opens.
///
/// It is a preview, not a proof. Where the paragraph's typeface is registered
/// the renderer measures real advance widths and breaks lines exactly as the
/// builders did; where it isn't — a face the design names that this machine
/// doesn't have — line breaks come from a character-width estimate and can
/// fall in different places than PowerPoint puts them. `unmeasuredFonts` on
/// the result says which faces those were.
///
/// SwiftUI has no SVG view, and neither `NSImage` nor `UIImage` will load one,
/// so this is a `WKWebView` showing the markup inline: `loadHTMLString` with a
/// nil base URL, a navigation delegate and the shared preview content policy.
struct SlidePreview {
    let svg: String

    /// The SVG carries the slide's own background and aspect ratio (an explicit
    /// `viewBox`), so the wrapper only has to stop the web view adding chrome,
    /// margins or a scrollbar around it. A full-viewport SVG uses its viewBox
    /// to contain the slide even in a differently proportioned app panel.
    /// The CSP is the document's own promise not to fetch beyond inline,
    /// `data:` and the font scheme (see PreviewContentRules).
    var document: String {
        """
        <!doctype html><html><head><meta charset="utf-8">
        \(PreviewPolicy.contentSecurityPolicyMeta)
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
          html, body { margin: 0; padding: 0; width: 100%; height: 100%; background: transparent; overflow: hidden; }
          body > svg { display: block; width: 100%; height: 100%; }
        </style></head><body>\(svg)</body></html>
        """
    }

    /// Remembers what was last loaded. SwiftUI calls `update…` on every
    /// invalidation, and reloading identical markup would flash the slide.
    /// Also the navigation gatekeeper: a preview shows exactly one document,
    /// loaded by `loadHTMLString`, and nothing in it may navigate anywhere.
    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        var loaded: String?

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            // `loadHTMLString(_, baseURL: nil)` loads as about:blank; that
            // initial load is the only navigation a preview is allowed (font
            // loads are subresources and never come through here). Shared
            // with the offscreen rasterizer so the two cannot drift.
            decisionHandler(PreviewPolicy.allows(navigationAction.request.url) ? .allow : .cancel)
        }
    }

    // `@MainActor` explicitly: this lives in the struct body, outside the
    // representable extensions that inherit the protocol's isolation, and the
    // NSObject-backed Coordinator's init is main-actor-isolated.
    @MainActor func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor fileprivate func makeWebView(_ coordinator: Coordinator) -> WKWebView {
        // The SVG is model-derived — a deck drafted from the user's own PDF —
        // and SVG legitimately carries <script>, <foreignObject> and event
        // attributes. `loadHTMLString(_, baseURL: nil)` already denies any
        // network or file origin; turning script execution off closes the
        // scriptable half. A preview is a picture, not a program.
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        // And the block-all rule list, when it has compiled (see
        // PreviewContentRules for the layers and their ordering); the
        // navigation gate and the document's CSP hold until then.
        PreviewContentRules.attach(to: config)
        #if os(macOS)
        let view = PassiveWebView(frame: .zero, configuration: config)
        #else
        let view = WKWebView(frame: .zero, configuration: config)
        #endif
        view.navigationDelegate = coordinator
        #if os(iOS)
        view.scrollView.isScrollEnabled = false
        view.isOpaque = false
        view.backgroundColor = .clear
        #endif
        return view
    }

    @MainActor fileprivate func load(into view: WKWebView, _ coordinator: Coordinator) {
        guard coordinator.loaded != svg else { return }
        coordinator.loaded = svg
        view.loadHTMLString(document, baseURL: nil)
    }
}

#if os(macOS)
/// A preview that declines to scroll, and declines to be clicked into.
///
/// The iOS side says this with `scrollView.isScrollEnabled = false`. AppKit has
/// no such switch: a `WKWebView` handles the scroll wheel itself, so a grid of
/// them turns every tile into a dead patch where the enclosing `ScrollView`
/// stops receiving the gesture — the contact sheet stutters exactly where the
/// pictures are. Declining the event lets it reach the scroll view underneath.
///
/// These are pictures. Nothing in them is meant to be interacted with, so
/// nothing is lost by not handling the event.
final class PassiveWebView: WKWebView {
    override func scrollWheel(with event: NSEvent) {
        nextResponder?.scrollWheel(with: event)
    }

    /// Keeps the tile from stealing first responder on a click, which would
    /// otherwise put a focus ring inside a thumbnail.
    override var acceptsFirstResponder: Bool { false }
}
#endif

#if os(macOS)
extension SlidePreview: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView { makeWebView(context.coordinator) }
    func updateNSView(_ view: WKWebView, context: Context) {
        load(into: view, context.coordinator)
    }
}
#else
extension SlidePreview: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView { makeWebView(context.coordinator) }
    func updateUIView(_ view: WKWebView, context: Context) {
        load(into: view, context.coordinator)
    }
}
#endif

/// The contact sheet for a finished deck: every slide, in order, three across
/// and scrolling down — the sheet a designer lays out to read a deck's rhythm
/// rather than its words. Choosing a slide opens it at reading size.
struct SlideContactSheet: View {
    let records: [SlidePreviewRecord]
    let total: Int
    let scrolls: Bool
    @State private var viewing: SlideViewerPosition?

    init(records: [SlidePreviewRecord], total: Int, scrolls: Bool = true) {
        self.records = records
        self.total = total
        self.scrolls = scrolls
    }

    init(previews: [String], titles: [String] = [], slideNumbers: [Int] = [], slideCount: Int? = nil, scrolls: Bool = true) {
        records = previews.enumerated().map { index, svg in
            SlidePreviewRecord(number: slideNumbers.indices.contains(index) ? slideNumbers[index] : index + 1,
                               title: titles.indices.contains(index) ? titles[index] : "",
                               svg: svg)
        }
        total = slideCount ?? previews.count
        self.scrolls = scrolls
    }

    /// Fixed at three so the grid reads as a contact sheet at any window size;
    /// the tiles resize, the column count does not.
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: 3)

    private var grid: some View {
        LazyVGrid(columns: columns, spacing: 14) {
            ForEach(records) { record in
                Button { viewing = SlideViewerPosition(records: records, opening: record.number) } label: {
                    SlideTile(content: record.content)
                        // On iOS the tile is a live web view and would keep the tap.
                        .allowsHitTesting(false)
                        .aspectRatio(record.geometry.aspectRatio, contentMode: .fit)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(.primary.opacity(0.12)))
                        .overlay(alignment: .bottomTrailing) {
                            Text("\(record.number)")
                                .font(.caption2.monospacedDigit())
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(.thinMaterial, in: Capsule())
                                .padding(5)
                        }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(record.accessibilityLabel(total: total))
                .accessibilityHint("Opens a larger view")
                .help("View this slide larger")
            }
        }
        .sheet(item: $viewing) { SlideViewer(position: $0, total: total) }
        // Another window can replace the deck this one is showing.
        .onChange(of: records) { viewing = nil }
    }

    var body: some View {
        if scrolls {
            ScrollView {
                grid
                    .padding(.horizontal, 24)
                    .padding(.vertical, 16)
            }
        } else {
            grid
        }
    }
}

/// The filmstrip under a finished deck: every slide, in order, at a glance.
struct SlideFilmstrip: View {
    let records: [SlidePreviewRecord]
    let total: Int

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 12) {
                ForEach(records) { record in
                    SlideTile(content: record.content)
                        .frame(width: 135 * record.geometry.aspectRatio, height: 135)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(.primary.opacity(0.12)))
                        .overlay(alignment: .bottomTrailing) {
                            Text("\(record.number)")
                                .font(.caption2.monospacedDigit())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.thinMaterial, in: Capsule())
                                .padding(6)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(record.accessibilityLabel(total: total))
                }
            }
            .padding(.horizontal, 2)
            .padding(.vertical, 4)
        }
        .frame(height: 152)
    }
}

func slideLabel(_ index: Int, of count: Int, titles: [String], slideNumbers: [Int] = []) -> String {
    let number = slideNumbers.indices.contains(index) ? slideNumbers[index] : index + 1
    let base = "Slide \(number) of \(count)"
    guard titles.indices.contains(index), !titles[index].isEmpty else { return base }
    return "\(base): \(titles[index])"
}
