import Foundation

/// Finding a deck by the words a person remembers, in any order.
public enum DeckSearch {
    /// Decks whose names contain every word of `query`, in their original order.
    /// Case, accents and full-width forms do not matter: "resume" finds "Résumé".
    /// An empty query matches everything.
    public static func matching(_ query: String, in decks: [DeckFile]) -> [DeckFile] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return decks }
        return decks.filter { deck in
            words.allSatisfy {
                deck.name.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil
            }
        }
    }
}
