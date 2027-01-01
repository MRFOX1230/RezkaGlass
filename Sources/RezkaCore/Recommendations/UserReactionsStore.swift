import Foundation

/// Сохранённый тайтл с реакцией пользователя (лайк / дизлайк), независимый от пересборки `.app` и `UserDefaults`.
public struct StoredReactionTitle: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let normalizedKey: String
    public let title: String
    public let year: Int?
    public let posterURL: URL?
    public let genres: [String]
    public let rezkaItem: MediaItem?
    public let imdbItem: IMDbRecommendation?
    public let updatedAt: Date

    public init(
        id: String,
        normalizedKey: String,
        title: String,
        year: Int? = nil,
        posterURL: URL? = nil,
        genres: [String] = [],
        rezkaItem: MediaItem? = nil,
        imdbItem: IMDbRecommendation? = nil,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.normalizedKey = normalizedKey
        self.title = title
        self.year = year
        self.posterURL = posterURL
        self.genres = genres
        self.rezkaItem = rezkaItem
        self.imdbItem = imdbItem
        self.updatedAt = updatedAt
    }

    public static func from(mediaItem: MediaItem) -> StoredReactionTitle {
        StoredReactionTitle(
            id: "rezka-\(mediaItem.id)",
            normalizedKey: RecommendationEngine.normalizeTitle(mediaItem.title),
            title: mediaItem.title,
            year: mediaItem.year,
            posterURL: mediaItem.posterURL,
            genres: mediaItem.genres,
            rezkaItem: mediaItem,
            imdbItem: nil
        )
    }

    public static func from(recommendation rec: RankedRecommendation) -> StoredReactionTitle {
        StoredReactionTitle(
            id: rec.rezkaItem.map { "rezka-\($0.id)" } ?? rec.id,
            normalizedKey: rec.normalizedKey,
            title: rec.title,
            year: rec.year,
            posterURL: rec.posterURL,
            genres: rec.rezkaItem?.genres ?? [],
            rezkaItem: rec.rezkaItem,
            imdbItem: rec.imdbItem
        )
    }
}

public struct UserReactionsSnapshot: Codable, Sendable {
    public var likedItems: [StoredReactionTitle]
    public var dislikedItems: [StoredReactionTitle]
    public var likedKeys: [String]
    public var dislikedKeys: [String]
    public var userVotedScores: [String: Int]
    public var dislikedGenreCounts: [String: Int]

    public init(
        likedItems: [StoredReactionTitle] = [],
        dislikedItems: [StoredReactionTitle] = [],
        likedKeys: [String] = [],
        dislikedKeys: [String] = [],
        userVotedScores: [String: Int] = [:],
        dislikedGenreCounts: [String: Int] = [:]
    ) {
        self.likedItems = likedItems
        self.dislikedItems = dislikedItems
        self.likedKeys = likedKeys
        self.dislikedKeys = dislikedKeys
        self.userVotedScores = userVotedScores
        self.dislikedGenreCounts = dislikedGenreCounts
    }

    /// Аккуратно объединяет текущие локальные реакции с импортированными из резервной копии,
    /// сохраняя более свежие записи и не теряя уже поставленные оценки.
    public func merged(with incoming: UserReactionsSnapshot) -> UserReactionsSnapshot {
        func mergeItems(_ base: [StoredReactionTitle], _ extra: [StoredReactionTitle]) -> [StoredReactionTitle] {
            var byKey: [String: StoredReactionTitle] = [:]
            for item in base {
                byKey[item.normalizedKey] = item
            }
            for item in extra {
                if let existing = byKey[item.normalizedKey] {
                    if item.updatedAt >= existing.updatedAt {
                        byKey[item.normalizedKey] = item
                    }
                } else {
                    byKey[item.normalizedKey] = item
                }
            }
            return byKey.values.sorted { $0.updatedAt > $1.updatedAt }
        }

        let mergedLiked = mergeItems(likedItems, incoming.likedItems)
        let mergedDisliked = mergeItems(dislikedItems, incoming.dislikedItems)

        var mergedLikedKeys = Set(likedKeys).union(incoming.likedKeys)
        for item in mergedLiked { mergedLikedKeys.insert(item.normalizedKey) }

        var mergedDislikedKeys = Set(dislikedKeys).union(incoming.dislikedKeys)
        for item in mergedDisliked { mergedDislikedKeys.insert(item.normalizedKey) }
        // Если тайтл одновременно в обоих списках, оставляем в лайках только если его нет в дизлайках свежее
        let dislikedByKey = Dictionary(uniqueKeysWithValues: mergedDisliked.map { ($0.normalizedKey, $0.updatedAt) })
        let likedByKey = Dictionary(uniqueKeysWithValues: mergedLiked.map { ($0.normalizedKey, $0.updatedAt) })
        for key in mergedLikedKeys.intersection(mergedDislikedKeys) {
            let lDate = likedByKey[key] ?? .distantPast
            let dDate = dislikedByKey[key] ?? .distantPast
            if dDate > lDate {
                mergedLikedKeys.remove(key)
            } else {
                mergedDislikedKeys.remove(key)
            }
        }

        var mergedScores = userVotedScores
        for (titleId, score) in incoming.userVotedScores where (1...10).contains(score) {
            mergedScores[titleId] = score
        }

        var mergedGenres = dislikedGenreCounts
        for (genre, count) in incoming.dislikedGenreCounts {
            mergedGenres[genre] = max(mergedGenres[genre] ?? 0, count)
        }

        return UserReactionsSnapshot(
            likedItems: mergedLiked.filter { mergedLikedKeys.contains($0.normalizedKey) },
            dislikedItems: mergedDisliked.filter { mergedDislikedKeys.contains($0.normalizedKey) },
            likedKeys: Array(mergedLikedKeys).sorted(),
            dislikedKeys: Array(mergedDislikedKeys).sorted(),
            userVotedScores: mergedScores,
            dislikedGenreCounts: mergedGenres
        )
    }
}

/// Атомарное файловое хранилище реакций (лайки, дизлайки, личные оценки 1–10) в `~/Library/Application Support/RezkaGlass/reactions.json`.
/// Гарантирует 100% сохранность при пересборке `.app`, переподписи и принудительном завершении (`pkill`).
public enum UserReactionsStore {
    public static var fileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = appSupport.appendingPathComponent("RezkaGlass", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("reactions.json")
    }

    public static func load() -> UserReactionsSnapshot? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(UserReactionsSnapshot.self, from: data)
    }

    public static func save(_ snapshot: UserReactionsSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    public static func exportData(_ snapshot: UserReactionsSnapshot) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(snapshot)
    }

    public static func decode(from data: Data) throws -> UserReactionsSnapshot {
        try JSONDecoder().decode(UserReactionsSnapshot.self, from: data)
    }
}
