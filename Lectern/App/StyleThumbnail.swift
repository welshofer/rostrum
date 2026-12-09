import SwiftUI
import LecternCore

/// The palette strip shown on every style card.
struct SwatchRow: View {
    let colors: [Color]
    var size: CGFloat = 20
    var body: some View {
        HStack(spacing: 5) {
            ForEach(Array(colors.prefix(5).enumerated()), id: \.offset) { _, c in
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(c)
                    .frame(width: size, height: size)
                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(.black.opacity(0.08)))
            }
        }
    }
}

/// A gallery card: rendered hero + name + Vibe·Theme pill + swatches (§6.2).
struct StyleCard: View {
    let style: Style
    let isSelected: Bool
    let isFavorite: Bool
    var onSelect: () -> Void
    var onFavorite: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    #if os(macOS)
    @FocusState private var favoriteFocused: Bool
    @AccessibilityFocusState private var favoriteAccessibilityFocused: Bool
    #endif

    private var cardAccessibilityLabel: String {
        style.badge.isEmpty ? style.name : "\(style.name), \(style.badge)"
    }

    private var favoriteActionLabel: String {
        isFavorite ? "Remove \(style.name) from favorites" : "Favorite \(style.name)"
    }

    #if os(macOS)
    private var favoriteHelpText: String {
        isFavorite ? "Remove from favorites" : "Add to favorites"
    }
    #endif

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 10) {
                ThumbImage(url: style.thumbnailURL, fallback: style.swatchColors)
                    .aspectRatio(16.0 / 9.0, contentMode: .fill)
                    .frame(maxWidth: .infinity)
                    .clipShape(.rect(cornerRadius: 12, style: .continuous))

                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(style.name).font(.headline).lineLimit(1)
                        Spacer(minLength: 6)
                        if !style.badge.isEmpty {
                            Text(style.badge.uppercased())
                                .font(.caption2.weight(.semibold))
                                .tracking(0.4)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .overlay(Capsule().strokeBorder(.quaternary))
                                .fixedSize()
                        }
                    }
                    SwatchRow(colors: style.swatchColors)
                }
                .padding(.horizontal, 2)
            }
            .padding(10)
            .background(.regularMaterial, in: .rect(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 2.5)
            )
            .contentShape(.rect(cornerRadius: 18))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(cardAccessibilityLabel)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction(named: favoriteActionLabel) { onFavorite() }
        .overlay(alignment: .topTrailing) {
            Button(action: onFavorite) {
                Image(systemName: isFavorite ? "heart.fill" : "heart")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(isFavorite ? .pink : .white)
                    .shadow(color: .black.opacity(0.35), radius: 2)
                    .padding(7)
                    .background(.ultraThinMaterial, in: .circle)
                    .contentShape(.circle)
                    #if os(macOS)
                    // Hover-reveal is a pointer affordance, applied inside the
                    // label so the Button itself stays in the accessibility tree
                    // and reveals when reached by keyboard or VoiceOver focus.
                    .opacity(isFavorite || hovering || favoriteFocused || favoriteAccessibilityFocused ? 1 : 0)
                    #endif
            }
            .buttonStyle(.plain)
            .accessibilityLabel(favoriteActionLabel)
            #if os(macOS)
            .help(favoriteHelpText)
            .focused($favoriteFocused)
            .accessibilityFocused($favoriteAccessibilityFocused)
            #endif
            .padding(18)
        }
        .shadow(color: .black.opacity(hovering ? 0.16 : 0), radius: 12, y: 6)
        .scaleEffect(hovering && !reduceMotion ? 1.015 : 1)
        .animation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.8), value: hovering)
        .onHover { hovering = $0 }
    }
}

/// The Compose control that shows the current style and opens the picker.
struct StyleButton: View {
    let style: Style?
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Group {
                    if let style {
                        ThumbImage(url: style.thumbnailURL, fallback: style.swatchColors)
                            .aspectRatio(16.0 / 9.0, contentMode: .fill)
                    } else {
                        Image(systemName: "paintpalette").imageScale(.large).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(.quaternary)
                    }
                }
                .frame(width: 96, height: 54)
                .clipShape(.rect(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text(style?.name ?? "Choose a style").font(.headline)
                    Text(style?.badge ?? "150 bundled designs")
                        .font(.caption).foregroundStyle(.secondary)
                    if let style { SwatchRow(colors: style.swatchColors, size: 12) }
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .padding(8)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
