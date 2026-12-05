import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// OpenAI model access checks without a generation request.
public enum OpenAIModels {
    private static let endpoint = URL(string: "https://api.openai.com/v1/models")!

    /// GET /v1/models. Returns the model identifiers available to this key.
    /// - Throws: `.noKey`, `.authFailed`, `.rateLimited`, `.networkOffline`, or
    ///   `.providerError` — the same taxonomy the UI already renders.
    public static func list(apiKey: String, session: URLSession = ProviderNetworking.session) async throws -> [String] {
        try await list(apiKey: apiKey, send: { request in try await session.data(for: request) })
    }

    /// Test seam, matching the providers: exercises the real retry and
    /// response handling without a key or a network.
    static func list(apiKey: String,
                     wait: @escaping @Sendable (Int) async throws -> Void = { try await HTTPRetry.wait(seconds: $0) },
                     send: HTTPRequestSender) async throws -> [String] {
        let key = try HTTPRetry.normalizedAPIKey(apiKey)
        var req = URLRequest(url: endpoint, timeoutInterval: 30)
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")              // never logged (I1)

        // Retried on the shared schedule. This was the one network call in the
        // target that HTTPRetry did not reach, which meant a dropped
        // connection made a perfectly good key report as broken — from the
        // button whose entire job is answering that question.
        var attempt = 0
        while true {
            try Task.checkCancellation()
            let data: Data, response: URLResponse
            do {
                (data, response) = try await send(req)
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch let error as URLError where error.code == .notConnectedToInternet {
                throw LecternError.networkOffline
            } catch let error as URLError where HTTPRetry.isRetriable(error)
                        && attempt + 1 < HTTPRetry.maxAttempts {
                try await wait(HTTPRetry.backoff(attempt: attempt, retryAfter: nil))
                attempt += 1
                continue
            } catch let error as URLError {
                throw LecternError.providerError(status: 0, message: error.localizedDescription)
            }

            guard let http = response as? HTTPURLResponse else {
                throw LecternError.providerError(status: 0, message: "no response")
            }
            switch http.statusCode {
            case 200:
                guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let items = obj["data"] as? [[String: Any]] else {
                    throw LecternError.providerError(status: 200, message: "OpenAI returned an unexpected models response")
                }
                return items.compactMap { $0["id"] as? String }
            case 401, 403:
                throw LecternError.authFailed(provider: "OpenAI")
            case 429 where HTTPRetry.openAIInsufficientQuotaMessage(in: data) != nil:
                throw LecternError.providerError(
                    status: 429,
                    message: HTTPRetry.openAIInsufficientQuotaMessage(in: data) ?? "OpenAI API quota exceeded")
            case let status where HTTPRetry.isRetriable(status: status):
                let retryAfter = HTTPRetry.retryAfterSeconds(http)
                if attempt + 1 < HTTPRetry.maxAttempts {
                    try await wait(HTTPRetry.backoff(attempt: attempt, retryAfter: retryAfter))
                    attempt += 1
                    continue
                }
                if status == 429 {
                    throw LecternError.rateLimited(
                        afterSeconds: retryAfter ?? HTTPRetry.backoff(attempt: attempt, retryAfter: nil))
                }
                throw LecternError.providerError(status: status, message: "couldn't list models")
            default:
                throw LecternError.providerError(status: http.statusCode, message: "couldn't list models")
            }
        }
    }
}
