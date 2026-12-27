#if canImport(CoreText)
import Foundation
import Rostrum
import RostrumLayout
import Testing
@testable import LecternCore

@Suite struct FontLookupTests {
    /// Without `FontLookup` this never returns when it is the first thing a
    /// process does (`swift test --filter FontLookupTests`).
    @Test func manyFirstLookupsAtOnceAllFinish() async throws {
        let families = ["Aptos", "Inter", "Avenir Next", "Georgia", "Segoe UI", "Calibri", "Helvetica Neue", "Nunito Sans", "Verdana"]
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<ProcessInfo.processInfo.activeProcessorCount * 4 {
                group.addTask {
                    let family = families[index % families.count]
                    Self.mustReturn {
                        switch index % 3 {
                        case 0:
                            _ = InstalledFonts.Session().firstFile(named: family, system: true)
                        case 1:
                            let library = FontLibrary()
                            PreviewFontMeasurement.install(on: library)
                            _ = library.previewAdvance?("Text", family, 12, index.isMultiple(of: 2), false)
                        default:
                            _ = TemplateRendering.measurer?(TextMeasureRequest(text: "Text", font: family, size: 12, bold: false, tracking: 0, width: 200))
                        }
                    }
                }
            }
        }
    }

    /// Lookups that wait for each other also stop every other test, so name the
    /// cause instead of letting the whole run time out. Only the lookup itself
    /// is timed: on a busy machine a task can wait minutes for its turn.
    private static func mustReturn(_ lookup: () -> Void) {
        let returned = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            if returned.wait(timeout: .now() + 120) == .timedOut { fatalError("Font lookups are waiting for each other") }
        }
        lookup()
        returned.signal()
    }
}
#endif
