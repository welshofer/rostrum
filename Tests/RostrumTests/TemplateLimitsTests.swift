import Foundation
import Testing
@testable import Rostrum

@Suite("Presentation.fromTemplate ZIP limits enforcement")
struct TemplateLimitsTests {

    @Test func fromTemplateRejectsArchivesExceedingLimits() throws {
        let source = try Presentation()
        source.documentKind = .template
        let potx = try source.serializedData()

        // A tight limit smaller than the uncompressed template must reject before inflating.
        #expect {
            _ = try Presentation.fromTemplate(data: potx, limits: ZipReader.Limits(totalUncompressedBytes: 64))
        } throws: { error in
            guard case RostrumError.readBudgetExceeded = error else { return false }
            return true
        }

        // Default / generous limits still succeed cleanly.
        let loaded = try Presentation.fromTemplate(data: potx, limits: ZipReader.Limits(totalUncompressedBytes: 10 * 1024 * 1024))
        #expect(loaded.documentKind == .presentation)
        #expect(!loaded.allLayouts.isEmpty)
    }
}
