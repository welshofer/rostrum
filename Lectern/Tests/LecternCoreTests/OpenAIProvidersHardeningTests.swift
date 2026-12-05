import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import LecternCore

@Suite("OpenAI HTTP providers hardening (keys, cancellation, errors, JSON 200, validate retries)")
struct OpenAIProvidersHardeningTests {
    private static func http(_ url: String, status: Int, headers: [String: String]? = nil) -> HTTPURLResponse {
        HTTPURLResponse(url: URL(string: url)!, statusCode: status, httpVersion: nil, headerFields: headers)!
    }

    private static let okDeckBody = Data(
        #"{"status":"completed","output":[{"type":"function_call","name":"emit_deck","status":"completed","arguments":"{\"meta\":{\"title\":\"T\"},\"slides\":[]}"}]}"#.utf8
    )

    @Test func directProvidersRejectControlCharsAndTrimPaddingInKeys() async throws {
        let badKey = "sk-test\r\nX-Injected: yes"
        let paddedKey = "  sk-trimmed-key\r\n"

        // OpenAIProvider.draft & revise reject CR/LF keys without sending.
        let textCalls = AttemptCounter()
        let badText = OpenAIProvider(apiKey: badKey, wait: { _ in }, send: { _ in
            _ = textCalls.next()
            return (Self.okDeckBody, Self.http("https://api.openai.com/v1/responses", status: 200))
        })
        await #expect {
            _ = try await badText.draft(DeckRequest(prompt: "x"), repairing: nil) { _ in }
        } throws: { error in
            guard case LecternError.providerError(status: 0, _) = error else { return false }
            return true
        }
        await #expect {
            _ = try await badText.revise(DeckRequest(prompt: "x"), deckJSON: "{}") { _ in }
        } throws: { error in
            guard case LecternError.providerError(status: 0, _) = error else { return false }
            return true
        }
        #expect(textCalls.count == 0)

        // OpenAIProvider trims surrounding whitespace/newlines in Authorization header.
        let seenText = SentRequest()
        let goodText = OpenAIProvider(apiKey: paddedKey, wait: { _ in }, send: { req in
            seenText.record(req)
            return (Self.okDeckBody, Self.http("https://api.openai.com/v1/responses", status: 200))
        })
        _ = try await goodText.draft(DeckRequest(prompt: "x"), repairing: nil) { _ in }
        #expect(seenText.value?.value(forHTTPHeaderField: "Authorization") == "Bearer sk-trimmed-key")

        // OpenAIModels.list rejects CR/LF keys and trims padded keys.
        let modelCalls = AttemptCounter()
        await #expect {
            _ = try await OpenAIModels.list(apiKey: badKey, send: { _ in
                _ = modelCalls.next()
                return (Data(#"{"data":[]}"#.utf8), Self.http("https://api.openai.com/v1/models", status: 200))
            })
        } throws: { error in
            guard case LecternError.providerError(status: 0, _) = error else { return false }
            return true
        }
        #expect(modelCalls.count == 0)

        let seenModels = SentRequest()
        _ = try await OpenAIModels.list(apiKey: paddedKey, send: { req in
            seenModels.record(req)
            return (Data(#"{"data":[{"id":"gpt-6.1-sol"}]}"#.utf8), Self.http("https://api.openai.com/v1/models", status: 200))
        })
        #expect(seenModels.value?.value(forHTTPHeaderField: "Authorization") == "Bearer sk-trimmed-key")

        // OpenAIImageProvider.validate & image reject CR/LF keys and trim padded keys.
        let imageCalls = AttemptCounter()
        let badImage = OpenAIImageProvider(apiKey: badKey, wait: { _ in }, send: { _ in
            _ = imageCalls.next()
            return (Data(#"{"id":"gpt-image-1"}"#.utf8), Self.http("https://api.openai.com/v1/models/gpt-image-1", status: 200))
        })
        await #expect {
            try await badImage.validate()
        } throws: { error in
            guard case LecternError.providerError(status: 0, _) = error else { return false }
            return true
        }
        await #expect {
            _ = try await badImage.image(prompt: "bridge", style: nil, aspect: .wide, role: .background)
        } throws: { error in
            guard case LecternError.providerError(status: 0, _) = error else { return false }
            return true
        }
        #expect(imageCalls.count == 0)

        let seenImage = SentRequest()
        let goodImage = OpenAIImageProvider(apiKey: paddedKey, wait: { _ in }, send: { req in
            seenImage.record(req)
            return (Data(#"{"data":[{"b64_json":"aW1hZ2U="}]}"#.utf8), Self.http(req.url!.absoluteString, status: 200))
        })
        try await goodImage.validate()
        #expect(seenImage.value?.value(forHTTPHeaderField: "Authorization") == "Bearer sk-trimmed-key")
        _ = try await goodImage.image(prompt: "bridge", style: nil, aspect: .wide, role: .background)
        #expect(seenImage.value?.value(forHTTPHeaderField: "Authorization") == "Bearer sk-trimmed-key")
    }

    @Test func urlCancelledMapsToCancellationErrorAndNonRetriableURLErrorWraps() async {
        // OpenAIProvider
        let textCancel = OpenAIProvider(apiKey: "sk-ok", wait: { _ in }, send: { _ in throw URLError(.cancelled) })
        await #expect(throws: CancellationError.self) {
            _ = try await textCancel.draft(DeckRequest(prompt: "x"), repairing: nil) { _ in }
        }
        let textNet = OpenAIProvider(apiKey: "sk-ok", wait: { _ in }, send: { _ in throw URLError(.cannotLoadFromNetwork) })
        await #expect {
            _ = try await textNet.draft(DeckRequest(prompt: "x"), repairing: nil) { _ in }
        } throws: { error in
            guard case LecternError.providerError(status: 0, _) = error else { return false }
            return true
        }

        // OpenAIModels
        await #expect(throws: CancellationError.self) {
            _ = try await OpenAIModels.list(apiKey: "sk-ok", send: { _ in throw URLError(.cancelled) })
        }
        await #expect {
            _ = try await OpenAIModels.list(apiKey: "sk-ok", send: { _ in throw URLError(.cannotLoadFromNetwork) })
        } throws: { error in
            guard case LecternError.providerError(status: 0, _) = error else { return false }
            return true
        }

        // OpenAIImageProvider.image & validate
        let imgCancel = OpenAIImageProvider(apiKey: "sk-ok", wait: { _ in }, send: { _ in throw URLError(.cancelled) })
        await #expect(throws: CancellationError.self) {
            _ = try await imgCancel.image(prompt: "x", style: nil, aspect: .wide, role: .background)
        }
        await #expect(throws: CancellationError.self) {
            try await imgCancel.validate()
        }
        let imgNet = OpenAIImageProvider(apiKey: "sk-ok", wait: { _ in }, send: { _ in throw URLError(.cannotLoadFromNetwork) })
        await #expect {
            _ = try await imgNet.image(prompt: "x", style: nil, aspect: .wide, role: .background)
        } throws: { error in
            guard case LecternError.providerError(status: 0, _) = error else { return false }
            return true
        }
        await #expect {
            try await imgNet.validate()
        } throws: { error in
            guard case LecternError.providerError(status: 0, _) = error else { return false }
            return true
        }
        let imgTimeout = OpenAIImageProvider(apiKey: "sk-ok", wait: { _ in }, send: { _ in throw URLError(.timedOut) })
        await #expect {
            try await imgTimeout.validate()
        } throws: { error in
            guard case LecternError.providerError(status: 0, _) = error else { return false }
            return true
        }

        // OpenAIModels.list exhausted retriable URLError uses injected wait and wraps cleanly.
        let modelTimeoutAttempts = AttemptCounter()
        let modelTimeoutWaits = AttemptCounter()
        await #expect {
            _ = try await OpenAIModels.list(
                apiKey: "sk-ok",
                wait: { _ in _ = modelTimeoutWaits.next() },
                send: { _ in
                    _ = modelTimeoutAttempts.next()
                    throw URLError(.timedOut)
                }
            )
        } throws: { error in
            guard case LecternError.providerError(status: 0, _) = error else { return false }
            return true
        }
        #expect(modelTimeoutAttempts.count == HTTPRetry.maxAttempts)
        #expect(modelTimeoutWaits.count == HTTPRetry.maxAttempts - 1)
    }

    @Test func payloadTooLargeAndContextLengthExceededMapToRequestTooLarge() async {
        let ctxBody = Data(#"{"error":{"code":"context_length_exceeded","message":"context too large"}}"#.utf8)
        let strBody = Data(#"{"error":{"code":"string_above_max_length","message":"prompt too long"}}"#.utf8)

        let text413 = OpenAIProvider(apiKey: "sk-ok", wait: { _ in }, send: { _ in
            (Data(), Self.http("https://api.openai.com/v1/responses", status: 413))
        })
        await #expect(throws: LecternError.requestTooLarge) {
            _ = try await text413.draft(DeckRequest(prompt: "x"), repairing: nil) { _ in }
        }

        let textCtx = OpenAIProvider(apiKey: "sk-ok", wait: { _ in }, send: { _ in
            (ctxBody, Self.http("https://api.openai.com/v1/responses", status: 400))
        })
        await #expect(throws: LecternError.requestTooLarge) {
            _ = try await textCtx.draft(DeckRequest(prompt: "x"), repairing: nil) { _ in }
        }

        let img413 = OpenAIImageProvider(apiKey: "sk-ok", wait: { _ in }, send: { _ in
            (Data(), Self.http("https://api.openai.com/v1/images/generations", status: 413))
        })
        await #expect(throws: LecternError.requestTooLarge) {
            _ = try await img413.image(prompt: "x", style: nil, aspect: .wide, role: .background)
        }

        let imgStr = OpenAIImageProvider(apiKey: "sk-ok", wait: { _ in }, send: { _ in
            (strBody, Self.http("https://api.openai.com/v1/images/generations", status: 400))
        })
        await #expect(throws: LecternError.requestTooLarge) {
            _ = try await imgStr.image(prompt: "x", style: nil, aspect: .wide, role: .background)
        }
    }

    @Test func captivePortalHTML200IsRejectedByModelsListAndImageValidate() async {
        let html = Data("<html><body>Captive portal login</body></html>".utf8)

        await #expect {
            _ = try await OpenAIModels.list(apiKey: "sk-ok", send: { _ in
                (html, Self.http("https://api.openai.com/v1/models", status: 200))
            })
        } throws: { error in
            guard case LecternError.providerError(status: 200, _) = error else { return false }
            return true
        }

        await #expect {
            _ = try await OpenAIModels.list(apiKey: "sk-ok", send: { _ in
                (Data("{}".utf8), Self.http("https://api.openai.com/v1/models", status: 200))
            })
        } throws: { error in
            guard case LecternError.providerError(status: 200, _) = error else { return false }
            return true
        }

        let imgHTML = OpenAIImageProvider(apiKey: "sk-ok", wait: { _ in }, send: { _ in
            (html, Self.http("https://api.openai.com/v1/models/gpt-image-1", status: 200))
        })
        await #expect {
            try await imgHTML.validate()
        } throws: { error in
            guard case LecternError.providerError(status: 200, _) = error else { return false }
            return true
        }
    }

    @Test func imageValidateRetriesTransient503And429WithDurationRetryAfter() async throws {
        // 503 -> 200
        let attempts503 = AttemptCounter()
        let waits503 = AttemptCounter()
        let provider503 = OpenAIImageProvider(
            apiKey: "sk-ok",
            wait: { seconds in
                #expect(seconds == 2)
                _ = waits503.next()
            },
            send: { req in
                if attempts503.next() == 1 {
                    return (Data(), Self.http(req.url!.absoluteString, status: 503))
                }
                return (Data(#"{"id":"gpt-image-1"}"#.utf8), Self.http(req.url!.absoluteString, status: 200))
            }
        )
        try await provider503.validate()
        #expect(attempts503.count == 2)
        #expect(waits503.count == 1)

        // 429 with "2s" Retry-After -> 200
        let attempts429 = AttemptCounter()
        let waits429 = AttemptCounter()
        let provider429 = OpenAIImageProvider(
            apiKey: "sk-ok",
            wait: { seconds in
                #expect(seconds == 2)
                _ = waits429.next()
            },
            send: { req in
                if attempts429.next() == 1 {
                    return (Data(), Self.http(req.url!.absoluteString, status: 429, headers: ["Retry-After": "2s"]))
                }
                return (Data(#"{"id":"gpt-image-1"}"#.utf8), Self.http(req.url!.absoluteString, status: 200))
            }
        )
        try await provider429.validate()
        #expect(attempts429.count == 2)
        #expect(waits429.count == 1)

        // Exhausted 429 with "3s" Retry-After -> .rateLimited(afterSeconds: 3)
        let exhaustedAttempts = AttemptCounter()
        let exhaustedWaits = AttemptCounter()
        let exhausted = OpenAIImageProvider(
            apiKey: "sk-ok",
            wait: { seconds in
                #expect(seconds == 3)
                _ = exhaustedWaits.next()
            },
            send: { req in
                _ = exhaustedAttempts.next()
                return (Data(), Self.http(req.url!.absoluteString, status: 429, headers: ["Retry-After": "3s"]))
            }
        )
        await #expect(throws: LecternError.rateLimited(afterSeconds: 3)) {
            try await exhausted.validate()
        }
        #expect(exhaustedAttempts.count == HTTPRetry.maxAttempts)
        #expect(exhaustedWaits.count == HTTPRetry.maxAttempts - 1)
    }
}
