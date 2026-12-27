import Foundation

/// Partitions ordered content using the caller's real layout measurement. It
/// never discards items or substitutes smaller text to satisfy a page count.
public enum MeasuredPaginator {
    /// `fits` should be deterministic and monotonic with prefix length. Each
    /// accepted prefix is checked; items are never reordered or discarded.
    public static func pages<Item>(_ items: [Item], fits: ([Item]) throws -> Bool) throws -> [[Item]] {
        guard !items.isEmpty else { return [] }
        func checkedFit(_ prefix: [Item]) throws -> Bool {
            try Task.checkCancellation()
            let result = try fits(prefix)
            try Task.checkCancellation()
            return result
        }
        // Keep the single-call path when everything fits. After this failure,
        // find the first boundary once, then seed probes with the preceding
        // page's size instead of repeatedly measuring every remaining suffix.
        if try checkedFit(items) { return [items] }
        var pages: [[Item]] = [], start = 0
        while start < items.count {
            // The first whole-input probe already failed. Later pages have no
            // known upper failure, so allow their complete remaining prefix.
            var high = items.count - start - (start == 0 ? 1 : 0)
            var accepted = 0
            if let previous = pages.last {
                var probe = min(previous.count, high)
                while probe <= high {
                    if try checkedFit(Array(items[start..<(start + probe)])) {
                        accepted = probe
                        if probe == high { break }
                        probe += min(probe, high - probe)
                    } else { high = probe - 1; break }
                }
            } else if high > 4 {
                // Page-0 exponential galloping avoids measuring oversized mid-list prefixes.
                var probe = 1
                while probe <= high {
                    if try checkedFit(Array(items[start..<(start + probe)])) {
                        accepted = probe
                        if probe == high { break }
                        probe += min(probe, high - probe)
                    } else { high = probe - 1; break }
                }
            }
            // Only the interval between the last accepted prefix and the
            // first rejected probe needs binary refinement.
            while accepted < high {
                let low = accepted + 1
                let count = low + (high - low) / 2
                if try checkedFit(Array(items[start..<(start + count)])) { accepted = count }
                else { high = count - 1 }
            }
            guard accepted > 0 else {
                throw LayoutError.cannotFit("A single content item exceeds the readable page area.")
            }
            pages.append(Array(items[start..<(start + accepted)]))
            start += accepted
        }
        return pages
    }

    /// Split an oversized paragraph at word boundaries, and a word that is too
    /// long for a whole page between two characters. Each returned string is an
    /// exact substring; joining the chunks reproduces the original text.
    public static func text(_ text: String, fits: (String) throws -> Bool) throws -> [String] {
        func checkedFit(_ slice: String) throws -> Bool {
            try Task.checkCancellation()
            let result = try fits(slice)
            try Task.checkCancellation()
            return result
        }
        if try checkedFit(text) { return [text] }
        var ends: [String.Index] = []
        var tokenStart = text.startIndex, index = tokenStart
        while index < text.endIndex {
            let next = text.index(after: index)
            if text[index].isWhitespace && (next == text.endIndex || !text[next].isWhitespace) {
                ends.append(next)
                tokenStart = next
            }
            index = next
        }
        if tokenStart < text.endIndex { ends.append(text.endIndex) }
        guard !ends.isEmpty else { return [] }
        var chunks: [String] = []
        var start = 0
        var chunkStart = text.startIndex
        var previousCount: Int?
        while start < ends.count {
            var high = ends.count - start - (chunkStart == text.startIndex ? 1 : 0)
            var accepted = 0
            if let previous = previousCount {
                var probe = min(previous, high)
                while probe <= high {
                    if try checkedFit(String(text[chunkStart..<ends[start + probe - 1]])) {
                        accepted = probe
                        if probe == high { break }
                        probe += min(probe, high - probe)
                    } else { high = probe - 1; break }
                }
            } else if high > 4 {
                var probe = 1
                while probe <= high {
                    if try checkedFit(String(text[chunkStart..<ends[start + probe - 1]])) {
                        accepted = probe
                        if probe == high { break }
                        probe += min(probe, high - probe)
                    } else { high = probe - 1; break }
                }
            }
            while accepted < high {
                let low = accepted + 1
                let count = low + (high - low) / 2
                if try checkedFit(String(text[chunkStart..<ends[start + count - 1]])) { accepted = count }
                else { high = count - 1 }
            }
            if accepted == 0 {
                // One word fills the page: a long address, or a paragraph of
                // Japanese or Chinese, which has no spaces. Each page starts
                // the search at the size of the one before it.
                var word = text[chunkStart..<ends[start]]
                var remaining = word.count, size = 1
                while true {
                    var fitting = 0, limit = remaining, probe = min(size, remaining)
                    while probe > fitting {
                        if try checkedFit(String(word.prefix(probe))) { fitting = probe } else { limit = probe - 1; break }
                        probe = min(2 * probe, limit)
                    }
                    while fitting < limit {
                        let count = fitting + (limit - fitting + 1) / 2
                        if try checkedFit(String(word.prefix(count))) { fitting = count } else { limit = count - 1 }
                    }
                    guard fitting > 0 else {
                        throw LayoutError.cannotFit("A single content item exceeds the readable page area.")
                    }
                    if fitting == remaining { break }   // The rest can share its page with the next words.
                    let full = word.index(word.startIndex, offsetBy: fitting)
                    // The marks that end a sentence or a quotation stay behind their word.
                    var end = full
                    while end > word.index(after: word.startIndex), word[end].isPunctuation { end = word.index(before: end) }
                    if word[end].isPunctuation { end = full }
                    chunks.append(String(word[..<end]))
                    remaining -= word.distance(from: word.startIndex, to: end)
                    word = word[end...]
                    size = fitting
                }
                chunkStart = word.startIndex
                previousCount = 1
                continue
            }
            let chunkEnd = ends[start + accepted - 1]
            chunks.append(String(text[chunkStart..<chunkEnd]))
            chunkStart = chunkEnd
            previousCount = accepted
            start += accepted
        }
        return chunks
    }
}
