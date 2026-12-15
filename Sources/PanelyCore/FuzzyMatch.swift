import Foundation

/// Subsequence matching for the command palette: every query character must appear in order.
public enum FuzzyMatch {
    /// nil when `query` does not match `text`; higher is better. Consecutive characters and
    /// matches at the start of a word score more, and shorter texts win ties.
    public static func score(_ query: String, in text: String) -> Int? {
        let q = Array(query.lowercased().filter { !$0.isWhitespace })
        guard !q.isEmpty else { return 0 }
        let t = Array(text.lowercased())
        var score = 0, qi = 0, previous = -2
        for (i, character) in t.enumerated() where qi < q.count && character == q[qi] {
            score += 1
            if i == previous + 1 { score += 4 }
            if i == 0 || !t[i - 1].isLetter && !t[i - 1].isNumber { score += 6 }
            previous = i
            qi += 1
        }
        guard qi == q.count else { return nil }
        if t.starts(with: q) { score += 20 }
        return score * 10 - min(t.count, 99)
    }

    /// Items that match, best first; items with equal scores keep their original order.
    public static func rank<T>(_ items: [T], query: String, text: (T) -> String) -> [T] {
        let scored = items.enumerated().compactMap { index, item in
            score(query, in: text(item)).map { (index, $0, item) }
        }
        return scored.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }.map { $0.2 }
    }
}
