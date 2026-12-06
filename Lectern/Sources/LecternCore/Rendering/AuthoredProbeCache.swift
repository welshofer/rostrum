import Foundation

/// Decisions for one authored pagination operation. The renderer owns the
/// presentation, fonts, styles and measurement policy throughout that operation;
/// none may change while this scratch cache is alive. Never retain it on an actor
/// or use it for an imported template or a later render.
final class AuthoredProbeCache {
    enum Outcome {
        case fits(usage: Double?)
        case rejected(String)
    }

    private struct Key: Hashable {
        // Data equality preserves the exact Unicode sequence. Swift String/IR
        // equality alone would conflate canonically equivalent source text.
        let input: Data
        let hasImage: Bool
    }
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()
    private let cache = CostLimitedCache<Key, Outcome>(capacity: 64, costLimit: 262_144)
    var retainedBytes: Int { cache.totalCost }
    var count: Int { cache.count }

    func evaluate(_ input: IRSlide, hasImage: Bool, needsUsage: Bool,
                  create: () throws -> Outcome) throws -> Outcome {
        try Task.checkCancellation()
        // Some programmatic IR carries unused, non-JSON numeric fields (for
        // example a chart payload on a bullet slide). Key construction must
        // never reject content the ordinary renderer would accept.
        guard let data = try? encoder.encode(input) else {
            let result = try create()
            try Task.checkCancellation()
            return result
        }
        let key = Key(input: data, hasImage: hasImage)
        if let cached = cache.value(forKey: key) {
            switch cached {
            case .rejected: return cached
            case .fits(let usage) where !needsUsage || usage != nil: return cached
            default: break
            }
        }
        let result = try create()
        try Task.checkCancellation()
        // Retain no slide/XML objects. Large bodies bypass the cache, and older
        // entries evict LRU within strict count and byte limits so later slides
        // in a large deck still reuse pagination probes without growing unbounded.
        if key.input.count <= 65_536, result.messageBytes <= 262_144 - key.input.count {
            cache.insert(result, forKey: key, cost: key.input.count + result.messageBytes)
        }
        return result
    }
}

private extension AuthoredProbeCache.Outcome {
    var messageBytes: Int {
        if case .rejected(let message) = self { return message.utf8.count }
        return 0
    }
}
