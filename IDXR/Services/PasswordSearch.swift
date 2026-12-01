import Foundation

struct PasswordMatch: Identifiable, Equatable {
    var id: UUID { item.id }
    var item: PasswordItem
    var groupID: UUID
    var groupName: String
    var score: Int
}

enum PasswordSearch {
    /// Rank entries by how close the query is to the label, username, or group.
    /// Substring and word-prefix hits outrank in-order fuzzy matches.
    static func rank(query: String, groups: [PasswordGroup]) -> [PasswordMatch] {
        let tokens = query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        guard !tokens.isEmpty else { return [] }

        var matches: [PasswordMatch] = []
        for group in groups {
            for item in group.items {
                let fields = [item.label, item.username, group.name]
                var total = 0
                var matchedAll = true
                for token in tokens {
                    let best = fields.map { score(field: $0, query: token) }.max() ?? 0
                    if best == 0 {
                        matchedAll = false
                        break
                    }
                    total += best
                }
                if matchedAll {
                    matches.append(PasswordMatch(
                        item: item,
                        groupID: group.id,
                        groupName: group.name,
                        score: total
                    ))
                }
            }
        }

        return matches.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.item.updatedAt != rhs.item.updatedAt { return lhs.item.updatedAt > rhs.item.updatedAt }
            return lhs.item.label.localizedCaseInsensitiveCompare(rhs.item.label) == .orderedAscending
        }
    }

    private static func score(field raw: String, query: String) -> Int {
        let field = raw.lowercased()
        guard !field.isEmpty, !query.isEmpty else { return 0 }
        if field == query { return 4000 }
        if let range = field.range(of: query) {
            let index = field.distance(from: field.startIndex, to: range.lowerBound)
            let atBoundary = isWordBoundary(field, index: index)
            return (atBoundary ? 2500 : 1800) - min(index, 700)
        }
        return fuzzy(field, query: query)
    }

    private static func isWordBoundary(_ field: String, index: Int) -> Bool {
        guard index > 0 else { return true }
        let previous = field[field.index(field.startIndex, offsetBy: index - 1)]
        return !previous.isLetter && !previous.isNumber
    }

    /// Every query character must appear in order. Wider gaps score lower.
    private static func fuzzy(_ field: String, query: String) -> Int {
        var cursor = field.startIndex
        var gaps = 0
        var first = 0
        var started = false
        for character in query {
            guard let found = field[cursor...].firstIndex(of: character) else { return 0 }
            if !started {
                first = field.distance(from: field.startIndex, to: found)
                started = true
            } else {
                gaps += field.distance(from: cursor, to: found)
            }
            cursor = field.index(after: found)
        }
        let score = 500 - gaps * 12 - first
        return score > 0 ? score : 1
    }
}
