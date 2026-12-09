import Foundation

/// Published per-model rates in USD per **1M tokens** (§10.3). These are
/// *approximate defaults* for showing the user a ballpark cost — providers change
/// pricing, so they're kept in one obvious place and the UI always labels the
/// figure "estimated". `Decimal` (not `Double`) so cents don't drift.
public struct ModelPrice: Sendable, Equatable {
    public var inputPerMTok: Decimal
    public var outputPerMTok: Decimal
    public init(inputPerMTok: Decimal, outputPerMTok: Decimal) {
        self.inputPerMTok = inputPerMTok; self.outputPerMTok = outputPerMTok
    }
}

/// Turns token usage into a cost estimate. Pure and UI-free, so it's unit-tested
/// without a network or a keychain.
public enum PriceTable {
    /// Approximate list rates (USD / 1M tokens). Edit here when pricing changes;
    /// unknown models simply yield no estimate rather than a wrong one.
    public static let defaults: [String: ModelPrice] = [
        "claude-opus-5":    ModelPrice(inputPerMTok: 15, outputPerMTok: 75),
        "claude-sonnet-5":  ModelPrice(inputPerMTok: 3,  outputPerMTok: 15),
        "claude-haiku-4-5": ModelPrice(inputPerMTok: 1,  outputPerMTok: 5),
    ]

    public static func price(for model: String) -> ModelPrice? { defaults[model] }

    /// The most paid image calls one generation may make, as a multiple of the
    /// requested slide count. Every image brief is a user-billed API call, and
    /// the model (which a source document can steer) decides how many it
    /// writes. 1.25 sits just above the validator's ±20 % slide-count
    /// tolerance: a deck the validator accepts without a warning, with an
    /// image on every slide, always fits the budget.
    public static let imageCallBudgetFactor = 1.25

    /// The image-call ceiling for a request of `slideCount` slides (at least one).
    public static func imageCallBudget(slideCount: Int) -> Int {
        guard slideCount > 0 else { return 1 }
        return Int(exactly: (Double(slideCount) * imageCallBudgetFactor).rounded(.up)) ?? .max
    }

    /// Exact cost of a completed run from its reported `Usage`. `nil` for an
    /// unpriced model — the caller shows nothing rather than a fabricated number.
    public static func cost(model: String, usage: Usage) -> Decimal? {
        guard let p = price(for: model) else { return nil }
        let input = Decimal(max(0, usage.inputTokens)) * p.inputPerMTok
        let output = Decimal(max(0, usage.outputTokens)) * p.outputPerMTok
        return (input + output) / 1_000_000
    }

    /// A rough *pre-flight* estimate from deck size, before any real usage
    /// exists: a fixed system overhead, the user's own prompt and grounding at
    /// ~4 chars/token on the input side, and ~180 output tokens per slide —
    /// PER PIPELINE CALL. The default pipeline drafts and then QA-revises, and
    /// the revision re-sends the whole draft as input, so an estimate that
    /// modelled one call under-read real spend by ~2.5–3× exactly when the
    /// user pasted a long brief. Still a ballpark (repair rounds and images
    /// are not counted), but no longer a systematic one.
    public static func estimate(model: String, slideCount: Int, groundingChars: Int = 0,
                                promptChars: Int = 0, qualityPass: Bool = true) -> Decimal? {
        guard let p = price(for: model) else { return nil }
        let safeGrounding = max(0, groundingChars)
        let safePrompt = max(0, promptChars)
        let charTokens = (safeGrounding / 4) + (safePrompt / 4) + ((safeGrounding % 4 + safePrompt % 4) / 4)
        let draftInput = Decimal(700) + Decimal(charTokens)
        let deckOutput = Decimal(max(1, slideCount)) * 180
        var inputTokens = draftInput
        var outputTokens = deckOutput
        if qualityPass {
            // The editor gets the instructions plus the entire draft back as
            // input, and returns a revised deck of about the same size.
            inputTokens += draftInput + deckOutput
            outputTokens += deckOutput
        }
        let input = inputTokens * p.inputPerMTok
        let output = outputTokens * p.outputPerMTok
        return (input + output) / 1_000_000
    }

    /// Format a cost as USD for display, e.g. `$0.04` — or `<$0.01` for a tiny but
    /// non-zero amount so it never reads as free.
    public static func formatted(_ cost: Decimal) -> String {
        if cost.isNaN || cost <= 0 { return "$0.00" }
        if cost < 0.01 { return "<$0.01" }
        let rounded = (cost as NSDecimalNumber).doubleValue
        guard rounded.isFinite else { return "$0.00" }
        return String(format: "$%.2f", rounded)
    }
}
