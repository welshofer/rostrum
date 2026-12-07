import SwiftUI
import ImageIO
import LecternCore

extension Color {
    /// Parse a `#rgb` / `#rrggbb` / `#rrggbbaa` hex string.
    init?(hex: String) {
        let s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).lowercased()
        guard let v = UInt64(s, radix: 16) else { return nil }
        let r, g, b, a: Double
        switch s.count {
        case 3: r = Double((v >> 8) & 0xf) / 15; g = Double((v >> 4) & 0xf) / 15; b = Double(v & 0xf) / 15; a = 1
        case 6: r = Double((v >> 16) & 0xff) / 255; g = Double((v >> 8) & 0xff) / 255; b = Double(v & 0xff) / 255; a = 1
        case 8: r = Double((v >> 24) & 0xff) / 255; g = Double((v >> 16) & 0xff) / 255; b = Double((v >> 8) & 0xff) / 255; a = Double(v & 0xff) / 255
        default: return nil
        }
        self = Color(.sRGB, red: r, green: g, blue: b, opacity: a)
    }
}

extension Style {
    var swatchColors: [Color] { swatches.compactMap { Color(hex: $0) } }
}

extension ProviderID {
    /// Human label (`.capitalized` mangles "openAI").
    var label: String {
        switch self {
        case .anthropic: "Anthropic"
        case .openAI: "OpenAI"
        case .gemini: "Gemini"
        case .custom: "Custom"
        }
    }
}

/// A concise label for a model id, e.g. `claude-opus-5` → "Opus 5",
/// `claude-haiku-4-5-20251001` → "Haiku 4.5".
func modelLabel(_ id: String) -> String {
    if let strength = TextStrength.allCases.first(where: { $0.modelID == id }) {
        return strength.rawValue.capitalized
    }
    var s = id
    if s.hasPrefix("claude-") { s.removeFirst("claude-".count) }
    if let r = s.range(of: #"-\d{6,8}$"#, options: .regularExpression) { s.removeSubrange(r) }  // drop date stamp
    var name: [String] = [], nums: [String] = []
    for part in s.split(separator: "-") {
        if part.allSatisfy(\.isNumber) { nums.append(String(part)) }
        else { name.append(part.prefix(1).uppercased() + part.dropFirst()) }
    }
    return [name.joined(separator: " "), nums.joined(separator: ".")].filter { !$0.isEmpty }.joined(separator: " ")
}

/// Bounded LRU cache for bundled style hero thumbnails, with in-flight
/// coalescing so reopening or scrolling the 150-style picker never re-decodes
/// hero JPGs from disk.
@MainActor
final class StyleThumbnailStore {
    static let shared = StyleThumbnailStore()

    /// Fits the bundled style catalog (~150 designs) with headroom while keeping
    /// decoded hero bitmaps strictly bounded.
    static let defaultCapacity = 180

    private var images: BoundedCache<String, Image>
    private var inFlight: [String: Task<Image?, Never>] = [:]

    init(capacity: Int = StyleThumbnailStore.defaultCapacity) {
        images = BoundedCache(capacity: capacity)
    }

    /// Synchronous warm-path read so `ThumbImage.body` draws cached cards on
    /// frame 0 without hopping through the concurrency runtime.
    func cached(_ key: String) -> Image? { images.value(forKey: key) }

    var cacheCount: Int { images.count }

    static func key(url: URL, maxPixel: CGFloat) -> String {
        let pixels = maxPixel.isFinite && maxPixel > 0 ? Int(maxPixel.rounded()) : 0
        return "\(url.path)|\(pixels)"
    }

    func remember(_ image: Image, forKey key: String) {
        images.insert(image, forKey: key)
    }

    func thumbnail(url: URL, maxPixel: CGFloat) async -> Image? {
        guard !Task.isCancelled else { return nil }
        let key = Self.key(url: url, maxPixel: maxPixel)
        if let hit = cached(key) { return hit }
        if let running = inFlight[key] { return await running.value }

        let px = maxPixel
        let task = Task.detached(priority: .utility) { () -> Image? in
            guard !Task.isCancelled else { return nil }
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: px,
                kCGImageSourceCreateThumbnailWithTransform: true,
            ]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
            return Image(decorative: cg, scale: 1)
        }
        inFlight[key] = task
        defer { inFlight[key] = nil }
        let image = await task.value
        if let image { remember(image, forKey: key) }
        return image
    }
}

/// Loads a downsampled thumbnail off-main via ImageIO — so a 150-card grid of
/// full-res hero JPGs stays smooth (I6). Falls back to a palette-tinted panel.
struct ThumbImage: View {
    let url: URL?
    var maxPixel: CGFloat = 640
    var fallback: [Color] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var loaded: (key: String, image: Image)?

    private var cacheKey: String? {
        url.map { StyleThumbnailStore.key(url: $0, maxPixel: maxPixel) }
    }

    private var image: Image? {
        guard let cacheKey else { return nil }
        if let loaded, loaded.key == cacheKey { return loaded.image }
        return StyleThumbnailStore.shared.cached(cacheKey)
    }

    var body: some View {
        ZStack {
            if let image {
                image.resizable().aspectRatio(contentMode: .fill)
            } else {
                LinearGradient(colors: fallback.isEmpty ? [.gray.opacity(0.3), .gray.opacity(0.15)] : fallback,
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
        .task(id: cacheKey) { await load() }
    }

    private func load() async {
        guard let url, let requestKey = cacheKey else {
            loaded = nil
            return
        }
        guard StyleThumbnailStore.shared.cached(requestKey) == nil else { return }
        let fetched = await StyleThumbnailStore.shared.thumbnail(url: url, maxPixel: maxPixel)
        guard !Task.isCancelled else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
            loaded = fetched.map { (key: requestKey, image: $0) }
        }
    }
}
