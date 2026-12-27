import Foundation
import Testing
@testable import LecternCore

@Suite struct DeckSearchTests {
    private let decks = ["Q3 Revenue Review", "Résumé workshop", "Board update Q3", "ＦＹ２７ plan"].map {
        DeckFile(url: URL(fileURLWithPath: "/tmp/\($0).pptx"), name: $0, modified: .distantPast, byteCount: 1)
    }

    @Test(arguments: [
        ("", ["Q3 Revenue Review", "Résumé workshop", "Board update Q3", "ＦＹ２７ plan"]),
        ("  \n ", ["Q3 Revenue Review", "Résumé workshop", "Board update Q3", "ＦＹ２７ plan"]),
        ("review q3", ["Q3 Revenue Review"]),
        ("q3", ["Q3 Revenue Review", "Board update Q3"]),
        ("RESUME", ["Résumé workshop"]),
        ("re\u{301}sume\u{301}", ["Résumé workshop"]),
        ("fy27", ["ＦＹ２７ plan"]),
        ("q3 budget", []),
    ])
    func findsDecksByTheWordsAPersonWouldType(query: String, expected: [String]) {
        #expect(DeckSearch.matching(query, in: decks).map(\.name) == expected)
    }
}
