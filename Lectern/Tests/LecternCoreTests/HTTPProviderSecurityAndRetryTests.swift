import Foundation
import Testing
@testable import LecternCore

@Suite("HTTP provider API-key sanitization and retry deadline alignment")
struct HTTPProviderSecurityAndRetryTests {

    @Test func factoriesRejectControlCharactersInAPIKeys() async throws {
        let badKeys = [
            "sk-valid\r\nX-Injected: evil",
            "sk-valid\nBearer other",
            "sk-valid\rX-Evil",
            "sk-valid\u{0000}tail",
            "sk-valid\tmore",
            "sk-valid\u{007F}",
            "sk-valid\u{2028}line-sep",
        ]
        for key in badKeys {
            #expect {
                _ = try HTTPRetry.normalizedAPIKey(key)
            } throws: { error in
                guard case LecternError.providerError(status: 0, _) = error else { return false }
                return true
            }
            #expect {
                _ = try ProviderFactory.make(id: .openAI, apiKey: key, model: TextStrength.sol.modelID)
            } throws: { error in
                guard case LecternError.providerError(status: 0, _) = error else { return false }
                return true
            }
            #expect {
                _ = try ImageProviderFactory.make(id: .openAI, apiKey: key)
            } throws: { error in
                guard case LecternError.providerError(status: 0, _) = error else { return false }
                return true
            }
            await #expect {
                try await ImageProviderFactory.validate(id: .openAI, apiKey: key)
            } throws: { error in
                guard case LecternError.providerError(status: 0, _) = error else { return false }
                return true
            }
        }

        // Valid keys with surrounding whitespace/newlines still normalize cleanly.
        #expect(try HTTPRetry.normalizedAPIKey("  sk-clean-key\r\n") == "sk-clean-key")
        #expect(throws: LecternError.noKey) {
            _ = try HTTPRetry.normalizedAPIKey(nil)
        }
        _ = try ProviderFactory.make(id: .openAI, apiKey: "  sk-clean-key\n", model: TextStrength.sol.modelID)
        _ = try ImageProviderFactory.make(id: .openAI, apiKey: "\tsk-clean-image-key \r\n")
        #expect(throws: LecternError.noKey) {
            _ = try ProviderFactory.make(id: .openAI, apiKey: "   \n\t ", model: TextStrength.sol.modelID)
        }
    }

    @Test func hasTimeToRetryMatchesTimeoutOneSecondFloor() {
        let start = Date(timeIntervalSince1970: 1_000)
        let deadline: TimeInterval = 60

        // After sleeping nextWait = 4s from t = 55.5s, only 0.5s remains (< 1s timeout floor).
        let nowHalfSecondLeft = start.addingTimeInterval(55.5)
        #expect(HTTPRetry.timeout(startedAt: start, cap: deadline, deadline: deadline, now: nowHalfSecondLeft.addingTimeInterval(4)) == nil)
        #expect(!HTTPRetry.hasTimeToRetry(startedAt: start, nextWait: 4, deadline: deadline, now: nowHalfSecondLeft))

        // Exactly 1.0s remaining after nextWait (t = 55.0s + 4s = 59.0s -> remaining == 1.0) also cannot start.
        let nowOneSecondLeft = start.addingTimeInterval(55.0)
        #expect(HTTPRetry.timeout(startedAt: start, cap: deadline, deadline: deadline, now: nowOneSecondLeft.addingTimeInterval(4)) == nil)
        #expect(!HTTPRetry.hasTimeToRetry(startedAt: start, nextWait: 4, deadline: deadline, now: nowOneSecondLeft))

        // 1.5s remaining after nextWait (t = 54.5s + 4s = 58.5s -> remaining == 1.5 > 1) CAN retry.
        let nowEnoughLeft = start.addingTimeInterval(54.5)
        #expect(HTTPRetry.timeout(startedAt: start, cap: deadline, deadline: deadline, now: nowEnoughLeft.addingTimeInterval(4)) != nil)
        #expect(HTTPRetry.hasTimeToRetry(startedAt: start, nextWait: 4, deadline: deadline, now: nowEnoughLeft))

        // Negative nextWait is clamped to 0 and cannot extend the deadline.
        let nowPastFloor = start.addingTimeInterval(59.2)
        #expect(!HTTPRetry.hasTimeToRetry(startedAt: start, nextWait: -10, deadline: deadline, now: nowPastFloor))
    }

    @Test func isOpenAIRequestTooLargeClassifies413And400Codes() {
        #expect(HTTPRetry.isOpenAIRequestTooLarge(status: 413, data: Data()))

        let ctxExceeded = Data(#"{"error":{"code":"context_length_exceeded","message":"too many tokens"}}"#.utf8)
        #expect(HTTPRetry.isOpenAIRequestTooLarge(status: 400, data: ctxExceeded))

        let strTooLong = Data(#"{"error":{"code":"string_above_max_length","message":"prompt too long"}}"#.utf8)
        #expect(HTTPRetry.isOpenAIRequestTooLarge(status: 400, data: strTooLong))

        let other400 = Data(#"{"error":{"code":"invalid_request_error","message":"bad param"}}"#.utf8)
        #expect(!HTTPRetry.isOpenAIRequestTooLarge(status: 400, data: other400))
        #expect(!HTTPRetry.isOpenAIRequestTooLarge(status: 400, data: Data("not json".utf8)))
        #expect(!HTTPRetry.isOpenAIRequestTooLarge(status: 500, data: ctxExceeded))
    }
}
