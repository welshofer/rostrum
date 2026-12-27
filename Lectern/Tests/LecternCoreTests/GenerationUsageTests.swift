import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import LecternCore

@Suite struct GenerationUsageTests {
    private static let deck = #"{"irVersion":"lectern.deck/1","meta":{"title":"Usage"},"slides":[{"id":"a","layout":"title","title":"Usage"},{"id":"b","layout":"bullets","title":"One","body":{"bullets":[{"text":"First"},{"text":"Second"}]}}]}"#

    private static let quoted = String(decoding: try! JSONEncoder().encode(deck), as: UTF8.self)

    private actor Replies {
        private var remaining: [String]
        init(_ replies: [String]) { remaining = replies }
        func next() -> String { remaining.removeFirst() }
    }

    private func generate(_ failure: FixtureProvider.Failure = .none, revised: String? = nil, json: String = deck,
                          quality: Bool = true, images: (any ImageProvider)? = nil,
                          with provider: (any LLMProvider)? = nil) async throws -> DeckResult {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Usage-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let provider = provider ?? FixtureProvider(validJSON: json, revisedJSON: revised, failure: failure)
        return try await DeckGenerator(provider: provider, imageProvider: images, quality: quality)
            .generate(DeckRequest(prompt: "Usage", slideCount: 2, notes: false), designURL: nil,
                      into: folder.appendingPathComponent("Decks"),
                      diagnostics: folder.appendingPathComponent("Diagnostics")) { _ in }
    }

    @Test func everyBilledRequestCountsIncludingRepairAndPolish() async throws {
        #expect(try await generate(quality: false).usage == Usage(inputTokens: 1_200, outputTokens: 800))
        #expect(try await generate().usage == Usage(inputTokens: 2_400, outputTokens: 1_600))
        let repaired = try await generate(.invalidJSONOnce)
        #expect(repaired.usage == Usage(inputTokens: 3_600, outputTokens: 2_400))
        #expect(PriceTable.note(model: "gpt-6.2-sol", usage: repaired.usage, withImages: true)
            == "Writing this deck cost about $0.03. Images are billed separately.")
        #expect(DeckResult.savedCopy(of: repaired, at: repaired.url).usage == repaired.usage)
    }

    /// A polish pass that comes back unusable was still billed.
    @Test func aRejectedPolishStillCounts() async throws {
        #expect(try await generate(revised: "{ not a deck").usage == Usage(inputTokens: 2_400, outputTokens: 1_600))
    }

    /// A reply cut off at its token limit is the most expensive one there is.
    @Test func aTruncatedPolishStillCounts() async throws {
        let replies = Replies([
            #"{"status":"completed","output":[{"type":"function_call","name":"emit_deck","status":"completed","arguments":\#(Self.quoted)}],"usage":{"input_tokens":5000,"output_tokens":1000}}"#,
            #"{"status":"incomplete","incomplete_details":{"reason":"max_output_tokens"},"output":[],"usage":{"input_tokens":5000,"output_tokens":24576}}"#,
        ])
        let provider = OpenAIProvider(apiKey: "test-key", model: "gpt-6.2-sol", effort: .low) { request in
            (Data(await replies.next().utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let result = try await generate(with: provider)
        #expect(result.usage == Usage(inputTokens: 10_000, outputTokens: 25_576))
        #expect(PriceTable.note(model: "gpt-6.2-sol", usage: result.usage, withImages: false) == "Writing this deck cost about $0.28.")
    }

    /// An image key alone is not an image request: this deck asks for none.
    @Test func imagesAreOnlyMentionedWhenSomeWereRequested() async throws {
        struct Pictures: ImageProvider {
            let id = ImageProviderID.openAI
            func image(prompt: String, style: String?, aspect: ImageAspect, role: ImageRole) async throws -> Data { Data() }
        }
        #expect(try await generate(images: Pictures()).imageRequests == 0)
        let pictured = Self.deck.replacingOccurrences(of: #""layout":"bullets""#,
            with: #""layout":"bullets","image":{"prompt":"A harbor"}"#)
        #expect(try await generate(json: pictured, images: Pictures()).imageRequests == 1)
    }

    @Test func everyOfferedModelIsPricedAndReportedNumbersCannotCrash() throws {
        for strength in TextStrength.allCases {
            #expect(PriceTable.note(model: strength.modelID, usage: Usage(inputTokens: 1, outputTokens: 1), withImages: false)
                == "Writing this deck cost less than $0.01.")
            // Reasoning cannot be predicted, so there is still no figure up front.
            #expect(PriceTable.estimate(model: strength.modelID, slideCount: 10) == nil)
        }
        #expect(PriceTable.note(model: "gpt-6.2-sol", usage: Usage(), withImages: true) == nil)
        #expect(PriceTable.note(model: "someone-elses-model", usage: Usage(inputTokens: 9, outputTokens: 9), withImages: true) == nil)
        #expect(Usage(inputTokens: .max, outputTokens: -5) + Usage(inputTokens: 1, outputTokens: 3)
            == Usage(inputTokens: .max, outputTokens: 3))
    }
}
