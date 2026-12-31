import Foundation

public struct RatingScore: Codable, Hashable, Sendable {
    public let value: Double
    public let votes: Int?

    public init(value: Double, votes: Int? = nil) {
        self.value = value
        self.votes = votes
    }

    public var formattedValue: String {
        String(format: "%.1f", value)
    }

    public var formattedVotes: String? {
        guard let votes else { return nil }
        if votes >= 1_000_000 {
            return String(format: "%.1fM", Double(votes) / 1_000_000.0)
        } else if votes >= 1_000 {
            return String(format: "%.0fK", Double(votes) / 1_000.0)
        }
        return "\(votes)"
    }
}

public struct RatingPair: Codable, Hashable, Sendable {
    public let kinopoisk: RatingScore?
    public let imdb: RatingScore?
    public let fetchedAt: Date
    public let source: String

    public init(
        kinopoisk: RatingScore? = nil,
        imdb: RatingScore? = nil,
        fetchedAt: Date = Date(),
        source: String = "hdrezka"
    ) {
        self.kinopoisk = kinopoisk
        self.imdb = imdb
        self.fetchedAt = fetchedAt
        self.source = source
    }

    public var isEmpty: Bool {
        kinopoisk == nil && imdb == nil
    }
}

public struct RatingQuery: Hashable, Sendable {
    public let titleId: String
    public let title: String
    public let originalTitle: String?
    public let year: Int?

    public init(titleId: String, title: String, originalTitle: String? = nil, year: Int? = nil) {
        self.titleId = titleId
        self.title = title
        self.originalTitle = originalTitle
        self.year = year
    }

    public var cacheKey: String {
        let normTitle = (originalTitle ?? title)
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(titleId)|\(normTitle)|\(year.map(String.init) ?? "0")"
    }
}
