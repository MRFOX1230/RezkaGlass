import Foundation

/// Входной элемент истории просмотров для отбора якорных тайтлов (seeds).
public struct RecommendationSeedInput: Sendable {
    public let item: MediaItem
    public let historyIndex: Int
    public let userScore: Int?
    public let episodesWatchedHint: Int
    public let isDropped: Bool
    public let isPositiveFolder: Bool

    public init(
        item: MediaItem,
        historyIndex: Int,
        userScore: Int? = nil,
        episodesWatchedHint: Int = 1,
        isDropped: Bool = false,
        isPositiveFolder: Bool = false
    ) {
        self.item = item
        self.historyIndex = historyIndex
        self.userScore = userScore
        self.episodesWatchedHint = episodesWatchedHint
        self.isDropped = isDropped
        self.isPositiveFolder = isPositiveFolder
    }
}

/// Сырой кандидат рекомендации (IMDb / AniList / Taste Discovery).
public struct RecommendationCandidateInput: Sendable {
    public let id: String
    public let rezkaId: String?
    public let title: String
    public let year: Int?
    public let posterURL: URL?
    public let ratingValue: Double?
    public let ratingText: String?
    public let genres: [String]
    public let tags: [String]
    public let voteCount: Int?
    public let recommendationVotes: Int?
    public let contentType: ContentType?
    public let seedId: String
    public let seedTitle: String
    public let seedUserScore: Int?
    public let seedWeight: Double
    public let sourceBadge: String
    public let rezkaItem: MediaItem?
    public let imdbItem: IMDbRecommendation?

    public init(
        id: String,
        rezkaId: String? = nil,
        title: String,
        year: Int? = nil,
        posterURL: URL? = nil,
        ratingValue: Double? = nil,
        ratingText: String? = nil,
        genres: [String] = [],
        tags: [String] = [],
        voteCount: Int? = nil,
        recommendationVotes: Int? = nil,
        contentType: ContentType? = nil,
        seedId: String,
        seedTitle: String,
        seedUserScore: Int? = nil,
        seedWeight: Double = 1.0,
        sourceBadge: String,
        rezkaItem: MediaItem? = nil,
        imdbItem: IMDbRecommendation? = nil
    ) {
        self.id = id
        self.rezkaId = rezkaId
        self.title = title
        self.year = year
        self.posterURL = posterURL
        self.ratingValue = ratingValue
        self.ratingText = ratingText
        self.genres = genres
        self.tags = tags
        self.voteCount = voteCount
        self.recommendationVotes = recommendationVotes
        self.contentType = contentType
        self.seedId = seedId
        self.seedTitle = seedTitle
        self.seedUserScore = seedUserScore
        self.seedWeight = seedWeight
        self.sourceBadge = sourceBadge
        self.rezkaItem = rezkaItem
        self.imdbItem = imdbItem
    }
}

/// Выбранный якорный тайтл с рассчитанным весом.
public struct SelectedRecommendationSeed: Sendable {
    public let item: MediaItem
    public let weight: Double
    public let userScore: Int?

    public init(item: MediaItem, weight: Double, userScore: Int?) {
        self.item = item
        self.weight = weight
        self.userScore = userScore
    }
}

/// Многомерный профиль вкусов пользователя (как в Two-Stage системах YouTube / Netflix).
public struct UserTasteProfile: Sendable {
    public let genreWeights: [String: Double]
    public let contentTypeShare: [ContentType: Double]
    public let preferredYearMean: Double?
    public let watchedFranchiseKeys: Set<String>

    /// Возвращает топ любимых жанров пользователя для Taste Discovery запросов.
    public func topPreferredGenres(limit: Int = 4) -> [String] {
        genreWeights
            .filter { $0.value > 0.2 }
            .sorted { $0.value > $1.value }
            .prefix(limit)
            .map(\.key)
    }
}

/// Вектор просмотренного/оценённого тайтла для построения семантического профиля (EmbeddingGemma 2).
public struct SemanticSeedVector: Sendable {
    public let title: String
    public let weight: Double
    public let isNegative: Bool
    public let vector: [Float]

    public init(title: String, weight: Double, isNegative: Bool = false, vector: [Float]) {
        self.title = title
        self.weight = weight
        self.isNegative = isNegative
        self.vector = vector
    }
}

/// Семантический сигнал близости кандидата к профилю вкусов (вычисленный через EmbeddingGemma 2).
public struct SemanticMatchSignal: Sendable {
    public let positiveSimilarity: Double
    public let negativeSimilarity: Double
    public let closestSeedTitle: String?
    public let vector: [Float]?

    public init(
        positiveSimilarity: Double,
        negativeSimilarity: Double = 0,
        closestSeedTitle: String? = nil,
        vector: [Float]? = nil
    ) {
        self.positiveSimilarity = positiveSimilarity
        self.negativeSimilarity = negativeSimilarity
        self.closestSeedTitle = closestSeedTitle
        self.vector = vector
    }
}

/// Итоговая ранжированная рекомендация для отображения на Главной.
public struct RankedRecommendation: Identifiable, Hashable, Sendable {
    public let id: String
    public let normalizedKey: String
    public let title: String
    public let year: Int?
    public let posterURL: URL?
    public let ratingText: String?
    public let reasonText: String
    public let sourceBadge: String
    public let score: Double
    public let matchCount: Int
    public let rezkaItem: MediaItem?
    public let imdbItem: IMDbRecommendation?

    public init(
        id: String,
        normalizedKey: String,
        title: String,
        year: Int?,
        posterURL: URL?,
        ratingText: String?,
        reasonText: String,
        sourceBadge: String,
        score: Double,
        matchCount: Int,
        rezkaItem: MediaItem?,
        imdbItem: IMDbRecommendation?
    ) {
        self.id = id
        self.normalizedKey = normalizedKey
        self.title = title
        self.year = year
        self.posterURL = posterURL
        self.ratingText = ratingText
        self.reasonText = reasonText
        self.sourceBadge = sourceBadge
        self.score = score
        self.matchCount = matchCount
        self.rezkaItem = rezkaItem
        self.imdbItem = imdbItem
    }
}

/// Персональный рекомендательный движок RezkaGlass v2 (YouTube-style Two-Stage Ranker):
/// 1. Строит многомерный `UserTasteProfile` (глубина просмотра / Watch Depth, оценки 1–10, лайки/дизлайки, жанры, пропорции типов контента, любимая эпоха).
/// 2. Отбирает до 12 сильных и разнообразных якорей из 3 корзин (свежие вовлечённые фавориты + золотые хиты вкуса + ретро-якоря), отсеивая брошенные на 1-й серии и низко оценённые.
/// 3. Ранжирует кандидатов по байесовскому качеству (IMDb Weighted Rating), коллаборативному консенсусу (co-occurrence + `IMDb + AniList` + голоса сообщества) и совпадению с профилем вкусов.
/// 4. Исключает просмотренные тайтлы и их сиквелы/сезоны по корню франшизы, а итоговую выдачу собирает жадным MMR-ранжировщиком (максимальное качество + разнообразие без клонов подряд).
public enum RecommendationEngine {

    // MARK: - Нормализация названий и корня франшизы

    private static let normalizeNoiseRegex: NSRegularExpression = {
        let combined = #"(?:\[[^\]]+\]|\(\d{4}\)|\b\d+(?:st|nd|rd|th)\s+season\b|\bseason\s*\d+\b|\bpart\s*\d+\b|\bcour\s*\d+\b|\bсезон\s*\d+\b|\bтв-\d+\b|\b(?:the\s+)?final\s+season\b|\b(?:ova|ona|special|movie)\b)"#
        return try! NSRegularExpression(pattern: combined, options: [.caseInsensitive])
    }()

    private static let normalizeCache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 8192
        return cache
    }()

    public static func normalizeTitle(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        let cacheKey = raw as NSString
        if let cached = normalizeCache.object(forKey: cacheKey) {
            return cached as String
        }

        let lowered = raw.lowercased()
        let fullRange = NSRange(location: 0, length: (lowered as NSString).length)
        let stripped = normalizeNoiseRegex.stringByReplacingMatches(
            in: lowered,
            options: [],
            range: fullRange,
            withTemplate: " "
        )

        // Быстрый проход по Unicode-скалярам без повторной компиляции regex:
        // заменяет ё→е и схлопывает любую пунктуацию/пробелы в одиночный пробел.
        var out = String()
        out.reserveCapacity(stripped.count)
        var lastWasSpace = true
        for scalar in stripped.unicodeScalars {
            if scalar == "ё" {
                out.unicodeScalars.append("е")
                lastWasSpace = false
            } else if CharacterSet.alphanumerics.contains(scalar) {
                out.unicodeScalars.append(scalar)
                lastWasSpace = false
            } else if !lastWasSpace {
                out.unicodeScalars.append(" ")
                lastWasSpace = true
            }
        }
        if out.last == " " {
            out.removeLast()
        }

        normalizeCache.setObject(out as NSString, forKey: cacheKey)
        return out
    }

    /// Извлекает «корень» франшизы для дедупликации сезонов/сиквелов (например,
    /// «Mushoku Tensei: Jobless Reincarnation Season 2 Part 2» -> «mushoku tensei»).
    public static func franchiseKey(_ raw: String) -> String {
        let basePart = raw.components(separatedBy: CharacterSet(charactersIn: ":/—–")).first ?? raw
        let norm = normalizeTitle(basePart)
        let words = norm
            .split(separator: " ")
            .filter { w in
                if Int(w) != nil { return false }
                return w != "ii" && w != "iii" && w != "iv" && w != "the"
            }
        let stem = words.prefix(3).joined(separator: " ")
        return stem.isEmpty ? normalizeTitle(raw) : stem
    }

    // MARK: - 1. Построение профиля вкусов пользователя (UserTasteProfile)

    public static func buildTasteProfile(
        from historyInputs: [RecommendationSeedInput],
        dislikedGenreCounts: [String: Int] = [:]
    ) -> UserTasteProfile {
        var genreScores: [String: Double] = [:]
        var typeScores: [ContentType: Double] = [:]
        var weightedYearSum: Double = 0
        var yearWeightTotal: Double = 0
        var watchedFranchises = Set<String>()

        for input in historyInputs {
            let fKey = franchiseKey(input.item.title)
            if fKey.count >= 4 { watchedFranchises.insert(fKey) }
            if let orig = input.item.originalTitle {
                let ofKey = franchiseKey(orig)
                if ofKey.count >= 4 { watchedFranchises.insert(ofKey) }
            }

            // Отрицательный или брошенный сигнал понижает жанры
            let isNegative = input.isDropped || (input.userScore.map { $0 <= 4 } ?? false)
            let recency = exp(-Double(min(input.historyIndex, 120)) / 38.0)

            let depthMultiplier: Double = {
                if input.episodesWatchedHint >= 12 { return 2.2 }
                if input.episodesWatchedHint >= 5 { return 1.65 }
                if input.episodesWatchedHint >= 2 { return 1.25 }
                return 0.72 // 1 серия — слабый сигнал, мог просто «заглянуть»
            }()

            let ratingMultiplier: Double = {
                guard let score = input.userScore else { return 1.0 }
                switch score {
                case 9...10: return 2.4
                case 8: return 1.8
                case 7: return 1.35
                case 5...6: return 0.7
                default: return -1.6
                }
            }()

            let folderBonus: Double = input.isPositiveFolder ? 1.35 : 1.0
            let weight = isNegative
                ? -1.2 * recency
                : (0.4 + 0.6 * recency) * depthMultiplier * ratingMultiplier * folderBonus

            for g in input.item.genres {
                let key = g.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
                if !key.isEmpty {
                    genreScores[key, default: 0] += weight
                }
            }

            if weight > 0 {
                typeScores[input.item.contentType, default: 0] += weight
                if let year = input.item.year, (1950...2030).contains(year) {
                    weightedYearSum += Double(year) * weight
                    yearWeightTotal += weight
                }
            }
        }

        // Учитываем накопленные дизлайки по жанрам
        for (genre, count) in dislikedGenreCounts where count > 0 {
            let key = genre.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            genreScores[key, default: 0] -= Double(min(count, 6)) * 1.4
        }

        // Нормализуем жанры в [-1, 1] и доли типов контента в [0, 1]
        let maxAbsGenre = genreScores.values.map { abs($0) }.max() ?? 1.0
        let normalizedGenres = genreScores.mapValues { $0 / max(1.0, maxAbsGenre) }

        let totalTypeWeight = typeScores.values.reduce(0, +)
        let normalizedTypes: [ContentType: Double] = totalTypeWeight > 0
            ? typeScores.mapValues { $0 / totalTypeWeight }
            : [:]

        let meanYear = yearWeightTotal > 0 ? (weightedYearSum / yearWeightTotal) : nil

        return UserTasteProfile(
            genreWeights: normalizedGenres,
            contentTypeShare: normalizedTypes,
            preferredYearMean: meanYear,
            watchedFranchiseKeys: watchedFranchises
        )
    }

    // MARK: - 2. Умный отбор якорей (3 корзины YouTube: свежие вовлечённые + хиты вкуса + ретро)

    public static func selectSeeds(
        from inputs: [RecommendationSeedInput],
        count: Int = 12,
        deterministic: Bool = false
    ) -> [SelectedRecommendationSeed] {
        guard !inputs.isEmpty, count > 0 else { return [] }

        let eligible = inputs.filter { input in
            if input.isDropped { return false }
            if let s = input.userScore, s <= 4 { return false }
            return true
        }
        guard !eligible.isEmpty else { return [] }

        struct ScoredSeed {
            let input: RecommendationSeedInput
            let baseWeight: Double
            let recencyScore: Double
            let engagementScore: Double
            let franchise: String
        }

        let scored: [ScoredSeed] = eligible.map { input in
            // 1. Оценка пользователя (1–10)
            let scoreMult: Double = {
                guard let s = input.userScore else { return 1.0 }
                switch s {
                case 10: return 2.9
                case 9: return 2.5
                case 8: return 1.9
                case 7: return 1.35
                case 5...6: return 0.65
                default: return 0.25
                }
            }()

            // 2. Вовлечённость (YouTube Watch Time): 10+ серий > 5 серий > 2 серии >> 1 серия
            let engagement: Double = {
                if input.episodesWatchedHint >= 12 { return 2.15 }
                if input.episodesWatchedHint >= 5 { return 1.70 }
                if input.episodesWatchedHint >= 2 { return 1.30 }
                // Фильмы имеют episodesWatchedHint == 1 по умолчанию — не штрафуем фильмы так же жёстко, как сериалы на 1-й серии
                return input.item.contentType == .movie ? 1.10 : 0.68
            }()

            // 3. Свежесть в истории (экспоненциальное затухание)
            let recency = 0.35 + 1.35 * exp(-Double(min(input.historyIndex, 100)) / 24.0)
            let folderBoost: Double = input.isPositiveFolder ? 1.40 : 1.0
            let weight = scoreMult * engagement * recency * folderBoost

            return ScoredSeed(
                input: input,
                baseWeight: weight,
                recencyScore: recency * engagement * (input.isPositiveFolder ? 1.25 : 1.0),
                engagementScore: scoreMult * engagement * folderBoost,
                franchise: franchiseKey(input.item.title)
            )
        }

        var chosen: [ScoredSeed] = []
        var usedIds = Set<String>()
        var usedFranchises = Set<String>()

        func pickWeighted(from pool: [ScoredSeed], limit: Int, scoreExtractor: (ScoredSeed) -> Double) {
            var remaining = pool.filter { !usedIds.contains($0.input.item.id) && !usedFranchises.contains($0.franchise) }
            for _ in 0..<limit {
                guard !remaining.isEmpty, chosen.count < count else { break }
                let pickedIdx: Int
                if deterministic {
                    pickedIdx = remaining.indices.max(by: { scoreExtractor(remaining[$0]) < scoreExtractor(remaining[$1]) }) ?? 0
                } else {
                    // Взвешенная выборка с температурой (квадрат веса сильнее предпочитает реальных фаворитов, а не случайный шум)
                    let weights = remaining.map { pow(max(0.05, scoreExtractor($0)), 1.65) }
                    let total = weights.reduce(0, +)
                    var r = Double.random(in: 0..<max(total, 0.001))
                    var chosenI = 0
                    for (idx, w) in weights.enumerated() {
                        r -= w
                        if r <= 0 {
                            chosenI = idx
                            break
                        }
                    }
                    pickedIdx = chosenI
                }
                let picked = remaining.remove(at: pickedIdx)
                chosen.append(picked)
                usedIds.insert(picked.input.item.id)
                usedFranchises.insert(picked.franchise)
                remaining.removeAll { $0.franchise == picked.franchise }
            }
        }

        // Корзина 1 (~45%): свежие и вовлечённые фавориты из последних 35 записей истории
        let recentCount = max(1, Int(round(Double(count) * 0.45)))
        let recentPool = scored.filter { $0.input.historyIndex < 35 }
        pickWeighted(from: recentPool, limit: recentCount) { $0.recencyScore }

        // Корзина 2 (~40%): золотые хиты вкуса (лайки, 8–10, длинные просмотренные сериалы из всей истории)
        let favoritesCount = max(1, Int(round(Double(count) * 0.40)))
        pickWeighted(from: scored, limit: favoritesCount) { $0.engagementScore }

        // Корзина 3 (остаток): ретро-разнообразие из более глубокой истории
        let retroPool = scored.filter { $0.input.historyIndex >= 20 }
        pickWeighted(from: retroPool, limit: count - chosen.count) { $0.baseWeight }

        // Добираем до `count`, если история короткая
        if chosen.count < count {
            pickWeighted(from: scored, limit: count - chosen.count) { $0.baseWeight }
        }

        return chosen.map {
            SelectedRecommendationSeed(
                item: $0.input.item,
                weight: $0.baseWeight,
                userScore: $0.input.userScore
            )
        }
    }

    // MARK: - 2.5. Семантические эмбеддинги (EmbeddingGemma 2 Multi-Interest)

    /// Формирует компактное структурированное описание тайтла для EmbeddingGemma 2.
    /// Модель мультиязычна (RU + EN в одном пространстве), поэтому смешение русского названия и английских тегов работает нативно.
    public static func buildSemanticText(
        title: String,
        originalTitle: String? = nil,
        year: Int? = nil,
        contentType: ContentType? = nil,
        genres: [String] = [],
        tags: [String] = [],
        description: String? = nil
    ) -> String {
        var parts: [String] = []
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanTitle.isEmpty {
            if let orig = originalTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
               !orig.isEmpty, orig.lowercased() != cleanTitle.lowercased() {
                parts.append("\(cleanTitle) (\(orig))")
            } else {
                parts.append(cleanTitle)
            }
        }

        var meta: [String] = []
        if let ct = contentType {
            switch ct {
            case .movie: meta.append("Фильм")
            case .series: meta.append("Сериал")
            case .anime: meta.append("Аниме")
            case .cartoon: meta.append("Мультфильм")
            default: break
            }
        }
        if let year, (1920...2035).contains(year) {
            meta.append("\(year)")
        }
        if !meta.isEmpty {
            parts.append(meta.joined(separator: ", "))
        }

        let cleanGenres = genres.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if !cleanGenres.isEmpty {
            parts.append("Жанры: " + cleanGenres.prefix(6).joined(separator: ", "))
        }

        let cleanTags = tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if !cleanTags.isEmpty {
            parts.append("Темы: " + cleanTags.prefix(10).joined(separator: ", "))
        }

        if let desc = description?.trimmingCharacters(in: .whitespacesAndNewlines), !desc.isEmpty {
            let clipped = desc.count > 260 ? String(desc.prefix(260)) : desc
            parts.append(clipped)
        }

        return parts.joined(separator: ". ")
    }

    /// Косинусное сходство двух векторов (поддерживает как уже L2-нормализованные, так и произвольные векторы).
    public static func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Double {
        let count = min(a.count, b.count)
        guard count > 0 else { return 0 }
        var dot: Double = 0
        var normA: Double = 0
        var normB: Double = 0
        for i in 0..<count {
            let va = Double(a[i])
            let vb = Double(b[i])
            dot += va * vb
            normA += va * va
            normB += vb * vb
        }
        let denom = sqrt(normA) * sqrt(normB)
        guard denom > 1e-9 else { return 0 }
        return max(-1.0, min(1.0, dot / denom))
    }

    /// Вычисляет Multi-Interest семантические сигналы для всех кандидатов:
    /// - Взвешенный L2-нормализованный центроид позитивных якорей (`0.45`)
    /// - Top-3 MaxSim среди позитивных якорей (`0.55`, чтобы не размывать разные вкусы пользователя!)
    /// - Максимальное сходство с дизлайкнутыми/брошенными тайтлами (негативный щит).
    public static func computeSemanticSignals(
        candidateVectors: [String: [Float]],
        seedVectors: [SemanticSeedVector]
    ) -> [String: SemanticMatchSignal] {
        let positives = seedVectors.filter { !$0.isNegative && !$0.vector.isEmpty && $0.weight > 0 }
        let negatives = seedVectors.filter { $0.isNegative && !$0.vector.isEmpty }
        guard !positives.isEmpty, !candidateVectors.isEmpty else { return [:] }

        let dim = positives[0].vector.count
        guard dim > 0 else { return [:] }

        // Строим взвешенный L2-нормализованный центроид позитивных вкусов
        var centroid = [Double](repeating: 0, count: dim)
        for seed in positives where seed.vector.count == dim {
            let w = seed.weight
            for i in 0..<dim {
                centroid[i] += Double(seed.vector[i]) * w
            }
        }
        let cNorm = sqrt(centroid.reduce(0) { $0 + $1 * $1 })
        let centroidFloat: [Float] = cNorm > 1e-9
            ? centroid.map { Float($0 / cNorm) }
            : positives[0].vector

        // Берём до 28 наиболее весомых позитивных якорей для быстрого Multi-Interest MaxSim
        let topPositives = Array(positives.sorted { $0.weight > $1.weight }.prefix(28))

        var out: [String: SemanticMatchSignal] = [:]
        out.reserveCapacity(candidateVectors.count)

        for (normKey, vec) in candidateVectors where vec.count == dim {
            let centroidSim = cosineSimilarity(vec, centroidFloat)

            var bestSim = -1.0
            var bestTitle: String? = nil
            var simScores: [Double] = []
            simScores.reserveCapacity(topPositives.count)

            for seed in topPositives where seed.vector.count == dim {
                let s = cosineSimilarity(vec, seed.vector)
                simScores.append(s)
                if s > bestSim {
                    bestSim = s
                    bestTitle = seed.title
                }
            }

            let topK = min(3, simScores.count)
            let topKAvg: Double
            if topK > 0 {
                let sortedSims = simScores.sorted(by: >)
                topKAvg = sortedSims.prefix(topK).reduce(0, +) / Double(topK)
            } else {
                topKAvg = centroidSim
            }

            let combinedPositive = 0.45 * centroidSim + 0.55 * topKAvg

            var maxNegSim = 0.0
            for neg in negatives where neg.vector.count == dim {
                let ns = cosineSimilarity(vec, neg.vector)
                if ns > maxNegSim { maxNegSim = ns }
            }

            out[normKey] = SemanticMatchSignal(
                positiveSimilarity: combinedPositive,
                negativeSimilarity: maxNegSim,
                closestSeedTitle: bestTitle,
                vector: vec
            )
        }

        return out
    }

    // MARK: - 3. Multi-Signal Ранжирование + MMR Диверсификация

    public static func rankCandidates(
        candidates: [RecommendationCandidateInput],
        historyInputs: [RecommendationSeedInput],
        watchedIds: Set<String>,
        watchedNormalizedTitles: Set<String>,
        dismissedKeys: Set<String>,
        likedKeys: Set<String> = [],
        dislikedGenreCounts: [String: Int] = [:],
        recentlyShownKeys: Set<String>,
        discoveryPool: [MediaItem] = [],
        discoveryProbabilityPerSlot: Double = 1.0 / 50.0,
        targetCount: Int = 50,
        deterministic: Bool = false,
        semanticSignals: [String: SemanticMatchSignal] = [:]
    ) -> [RankedRecommendation] {
        let profile = buildTasteProfile(from: historyInputs, dislikedGenreCounts: dislikedGenreCounts)

        // Фильтр сквозных промо-виджетов (если один и тот же тайтл пришёл от >= 70% якорей HDRezka)
        let totalUniqueSeeds = Set(candidates.map(\.seedId)).count
        var rezkaSeedsByNorm: [String: Set<String>] = [:]
        if totalUniqueSeeds >= 4 {
            for c in candidates where c.sourceBadge == "HDRezka" {
                let norm = normalizeTitle(c.title)
                if !norm.isEmpty {
                    rezkaSeedsByNorm[norm, default: []].insert(c.seedId)
                }
            }
        }
        let siteWidePromoNorms: Set<String> = Set(
            rezkaSeedsByNorm.compactMap { (norm, seeds) in
                Double(seeds.count) / Double(max(1, totalUniqueSeeds)) >= 0.70 ? norm : nil
            }
        )

        // Группируем и сливаем дубликаты по нормализованному названию
        struct CandidateBucket {
            let normKey: String
            let franchise: String
            var primary: RecommendationCandidateInput
            var rezkaItem: MediaItem?
            var imdbItem: IMDbRecommendation?
            var seedIds: Set<String> = []
            var sources: Set<String> = []
            var totalSeedWeight: Double = 0
            var bestSeedId: String
            var bestSeedTitle: String
            var bestSeedScore: Int?
            var bestSeedWeight: Double
            var bestRating: Double?
            var bestRatingText: String?
            var maxVotes: Int = 0
            var totalRecVotes: Int = 0
            var genres: Set<String> = []
            var tags: Set<String> = []
            var contentType: ContentType?
            var isTasteDiscoveryOnly: Bool
        }

        var buckets: [String: CandidateBucket] = [:]

        for c in candidates {
            let norm = normalizeTitle(c.title)
            guard !norm.isEmpty else { continue }
            guard !siteWidePromoNorms.contains(norm) else { continue }
            if dismissedKeys.contains(norm) { continue }
            if let rId = c.rezkaId, dismissedKeys.contains("id:\(rId)") { continue }

            let isLikedRewatch = likedKeys.contains(norm) || (c.rezkaId.map { likedKeys.contains("id:\($0)") } ?? false)
            if !isLikedRewatch {
                if let rId = c.rezkaId, watchedIds.contains(rId) { continue }
                if watchedNormalizedTitles.contains(norm) { continue }

                // Исключаем сиквелы/сезоны уже просмотренных франшиз (если не лайкнуты специально для перепросмотра)
                let fKey = franchiseKey(c.title)
                if fKey.count >= 4 && profile.watchedFranchiseKeys.contains(fKey) {
                    continue
                }
            }
            let fKey = franchiseKey(c.title)

            if var b = buckets[norm] {
                if !c.seedId.hasPrefix("taste-discovery") {
                    b.isTasteDiscoveryOnly = false
                    if b.seedIds.insert(c.seedId).inserted {
                        b.totalSeedWeight += c.seedWeight
                    }
                }
                b.sources.insert(c.sourceBadge)
                if c.seedWeight > b.bestSeedWeight && !c.seedId.hasPrefix("taste-discovery") {
                    b.bestSeedWeight = c.seedWeight
                    b.bestSeedId = c.seedId
                    b.bestSeedTitle = c.seedTitle
                    b.bestSeedScore = c.seedUserScore
                }
                if b.rezkaItem == nil, let ri = c.rezkaItem { b.rezkaItem = ri }
                if b.imdbItem == nil, let ii = c.imdbItem { b.imdbItem = ii }
                if let r = c.ratingValue, (b.bestRating == nil || r > b.bestRating!) {
                    b.bestRating = r
                    b.bestRatingText = c.ratingText
                }
                if let v = c.voteCount, v > b.maxVotes { b.maxVotes = v }
                if let rv = c.recommendationVotes, rv > 0 { b.totalRecVotes += rv }
                for g in c.genres { b.genres.insert(g) }
                for t in c.tags { b.tags.insert(t) }
                if b.contentType == nil { b.contentType = c.contentType }
                if b.primary.posterURL == nil && c.posterURL != nil { b.primary = c }
                buckets[norm] = b
            } else {
                let isDiscovery = c.seedId.hasPrefix("taste-discovery")
                buckets[norm] = CandidateBucket(
                    normKey: norm,
                    franchise: fKey,
                    primary: c,
                    rezkaItem: c.rezkaItem,
                    imdbItem: c.imdbItem,
                    seedIds: isDiscovery ? [] : [c.seedId],
                    sources: [c.sourceBadge],
                    totalSeedWeight: isDiscovery ? 0.8 : c.seedWeight,
                    bestSeedId: c.seedId,
                    bestSeedTitle: c.seedTitle,
                    bestSeedScore: c.seedUserScore,
                    bestSeedWeight: isDiscovery ? 0.8 : c.seedWeight,
                    bestRating: c.ratingValue,
                    bestRatingText: c.ratingText,
                    maxVotes: c.voteCount ?? 0,
                    totalRecVotes: max(0, c.recommendationVotes ?? 0),
                    genres: Set(c.genres),
                    tags: Set(c.tags),
                    contentType: c.contentType,
                    isTasteDiscoveryOnly: isDiscovery
                )
            }
        }

        // Вычисляем базовый Multi-Signal Score для каждого уникального кандидата
        struct ScoredBucket {
            let bucket: CandidateBucket
            let baseScore: Double
            let isLikedRewatch: Bool
            let normalizedGenres: Set<String>
            let semanticSignal: SemanticMatchSignal?
            let semanticZScore: Double
        }

        // Предрасчитываем распределение семантического сходства (EmbeddingGemma 2) по текущему батчу для Z-score нормализации
        let batchSemanticValues: [Double] = buckets.keys.compactMap { semanticSignals[$0]?.positiveSimilarity }
        let semanticMean: Double
        let semanticStd: Double
        if batchSemanticValues.count >= 2 {
            let m = batchSemanticValues.reduce(0, +) / Double(batchSemanticValues.count)
            let variance = batchSemanticValues.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(batchSemanticValues.count)
            semanticMean = m
            semanticStd = max(0.04, sqrt(variance))
        } else {
            semanticMean = 0.5
            semanticStd = 0.1
        }

        let priorRating = 7.0
        let priorVotes = 8_000.0

        var scoredList: [ScoredBucket] = buckets.values.map { b in
            var score = 0.0

            // 1. Коллаборативный консенсус (YouTube Co-occurrence)
            let seedCount = b.seedIds.count
            if seedCount >= 1 {
                score += min(5.5, b.totalSeedWeight * 1.05)
                if seedCount >= 2 {
                    score += 2.6 * log2(Double(seedCount)) + Double(seedCount - 1) * 1.15
                }
            } else {
                // Taste Discovery кандидат (по профилю жанров)
                score += 1.6
            }

            // 2. Кросс-платформенный консенсус (IMDb + AniList) и голоса сообщества за рекомендацию
            if b.sources.count >= 2 {
                score += 2.1
            }
            if b.totalRecVotes > 0 {
                score += min(1.8, log10(Double(1 + b.totalRecVotes)) * 0.90)
            }

            // 3. Байесовское качество (IMDb Weighted Rating): проверенные хиты бьют случайный проходняк
            if let r = b.bestRating {
                let v = Double(max(b.maxVotes, b.sources.contains("IMDb") ? 3000 : 12000))
                let bayesian = (v / (v + priorVotes)) * r + (priorVotes / (v + priorVotes)) * priorRating
                if bayesian >= 8.2 {
                    score += 3.2
                } else if bayesian >= 7.7 {
                    score += 2.2
                } else if bayesian >= 7.2 {
                    score += 1.1
                } else if bayesian >= 6.6 {
                    score += 0.2
                } else {
                    // Жёсткий штраф проходняку с низким рейтингом (если не было мощного консенсуса)
                    score -= (seedCount >= 2 ? 1.2 : 3.8)
                }
            }

            // 4. Соответствие профилю жанров (плюс негативная обратная связь от дизлайков)
            let normGenres = Set(b.genres.map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
            if !normGenres.isEmpty {
                var positiveSum = 0.0
                var negativePenalty = 0.0
                for g in normGenres {
                    let w = profile.genreWeights[g] ?? 0
                    if w > 0 { positiveSum += w }
                    else if w < 0 { negativePenalty += abs(w) }
                }
                score += min(2.4, (positiveSum / Double(normGenres.count)) * 2.6)
                score -= min(3.5, negativePenalty * 2.2)
            }

            // 5. Соответствие доле типов контента пользователя (аниме / сериалы / фильмы)
            if let ct = b.contentType, let share = profile.contentTypeShare[ct] {
                if share >= 0.35 {
                    score += 1.2
                } else if share >= 0.15 {
                    score += 0.5
                } else if share < 0.05 && seedCount < 2 {
                    score -= 1.0
                }
            }

            // 6. Эпоха (мягкий штраф слишком старому контенту, если пользователь смотрит современное, кроме культовых 8.4+)
            if let meanYear = profile.preferredYearMean, let itemYear = b.primary.year {
                let ageGap = meanYear - Double(itemYear)
                if ageGap > 18 && (b.bestRating ?? 0) < 8.4 {
                    score -= min(2.4, (ageGap - 18) * 0.12)
                } else if abs(ageGap) <= 5 {
                    score += 0.45
                }
            }

            // 7. Постер важен для витрины
            if b.primary.posterURL == nil {
                score -= 2.0
            }

            // 8. Ротация недавно показанных
            if recentlyShownKeys.contains(b.normKey) {
                score -= 2.8
            }

            // 9. Лайкнутый тайтл — редкое дополнение для перепросмотра
            let isLikedRewatch = likedKeys.contains(b.normKey)
                || (b.rezkaItem.map { likedKeys.contains("id:\($0.id)") } ?? false)
            if isLikedRewatch {
                score -= 4.2
                if !deterministic && Double.random(in: 0..<1) < 0.72 {
                    score -= 3.5
                }
            }

            // 10. Семантическое сходство с профилем вкусов (EmbeddingGemma 2 Multi-Interest)
            let semSignal = semanticSignals[b.normKey]
            var semZ = 0.0
            if let sem = semSignal {
                if batchSemanticValues.count >= 2 {
                    semZ = (sem.positiveSimilarity - semanticMean) / semanticStd
                    score += max(-2.2, min(4.2, semZ * 1.65))
                } else {
                    // Одиночный кандидат: абсолютная шкала косинусного сходства
                    score += max(-1.5, min(3.2, (sem.positiveSimilarity - 0.52) * 8.0))
                }

                // Негативный семантический щит: если кандидат слишком похож на дизлайкнутые/брошенные тайтлы
                if sem.negativeSimilarity > 0.72 && sem.negativeSimilarity > sem.positiveSimilarity + 0.03 {
                    score -= min(3.4, (sem.negativeSimilarity - 0.70) * 14.0)
                }
            }

            // Лёгкий шум для свежести при нажатии «Обновить рекомендации»
            if !deterministic {
                score += Double.random(in: 0...0.55)
            }

            return ScoredBucket(
                bucket: b,
                baseScore: score,
                isLikedRewatch: isLikedRewatch,
                normalizedGenres: normGenres,
                semanticSignal: semSignal,
                semanticZScore: semZ
            )
        }

        // MARK: - 4. Жадный MMR-ранжировщик (максимальное качество + разнообразие выдачи)

        var selected: [ScoredBucket] = []
        var usedFranchises = Set<String>()
        var seedUsageCount: [String: Int] = [:]
        var recentGenreWindows: [Set<String>] = []
        var recentSemanticVectors: [[Float]] = []

        while selected.count < targetCount && !scoredList.isEmpty {
            var bestIdx: Int? = nil
            var bestAdjustedScore = -Double.greatestFiniteMagnitude

            for (idx, cand) in scoredList.enumerated() {
                if usedFranchises.contains(cand.bucket.franchise) { continue }

                var adjusted = cand.baseScore
                let seedUsed = seedUsageCount[cand.bucket.bestSeedId] ?? 0
                if !cand.bucket.isTasteDiscoveryOnly {
                    // В первых 20 карточках не более 3 от одного якоря; мягкий штраф за повторение того же якоря
                    if selected.count < 20 && seedUsed >= 3 {
                        adjusted -= 4.5
                    } else if seedUsed > 0 {
                        adjusted -= Double(seedUsed) * 0.95
                    }
                }

                // Векторный MMR (EmbeddingGemma 2): разводим семантически слишком близкие тайтлы в соседних слотах
                if let candVec = cand.semanticSignal?.vector, !recentSemanticVectors.isEmpty {
                    var maxRecentCos = 0.0
                    for prevVec in recentSemanticVectors.suffix(3) {
                        let cosSim = cosineSimilarity(candVec, prevVec)
                        if cosSim > maxRecentCos { maxRecentCos = cosSim }
                    }
                    if maxRecentCos >= 0.84 {
                        adjusted -= min(2.4, (maxRecentCos - 0.80) * 12.0)
                    }
                } else if !cand.normalizedGenres.isEmpty {
                    // Fallback MMR-штраф по жанрам (если эмбеддинги не активны)
                    for prevGenres in recentGenreWindows.suffix(2) where !prevGenres.isEmpty {
                        let inter = cand.normalizedGenres.intersection(prevGenres).count
                        let union = cand.normalizedGenres.union(prevGenres).count
                        if union > 0 {
                            let jaccard = Double(inter) / Double(union)
                            if jaccard >= 0.75 {
                                adjusted -= 0.75
                            }
                        }
                    }
                }

                if adjusted > bestAdjustedScore {
                    bestAdjustedScore = adjusted
                    bestIdx = idx
                }
            }

            guard let pickIdx = bestIdx else { break }
            let picked = scoredList.remove(at: pickIdx)
            selected.append(picked)
            usedFranchises.insert(picked.bucket.franchise)
            if !picked.bucket.isTasteDiscoveryOnly {
                seedUsageCount[picked.bucket.bestSeedId, default: 0] += 1
            }
            recentGenreWindows.append(picked.normalizedGenres)
            if let v = picked.semanticSignal?.vector {
                recentSemanticVectors.append(v)
            }
        }

        var ranked: [RankedRecommendation] = selected.map { s in
            let b = s.bucket
            let reason: String = {
                if s.isLikedRewatch {
                    return "Для перепросмотра"
                }
                if b.seedIds.count >= 3 {
                    return "Точное попадание · совпало по \(b.seedIds.count) тайтлам"
                }
                if s.semanticZScore >= 1.15, let closest = s.semanticSignal?.closestSeedTitle, !closest.isEmpty {
                    return "Близко по духу к «\(closest)» · AI"
                }
                if b.seedIds.count == 2 {
                    return "Совпало по 2 вашим тайтлам"
                }
                if b.isTasteDiscoveryOnly {
                    if s.semanticZScore >= 0.65 {
                        return "Попадание в ваш стиль · AI"
                    }
                    if let topG = b.genres.first {
                        return "По вашему вкусу · \(topG)"
                    }
                    return "Хит в вашем вкусе"
                }
                if let myScore = b.bestSeedScore, myScore >= 8 {
                    return "В духе «\(b.bestSeedTitle)» (\(myScore)/10)"
                }
                return "Похоже на «\(b.bestSeedTitle)»"
            }()

            let badge: String = {
                if b.sources.count >= 2 {
                    if b.sources.contains("IMDb") && b.sources.contains("AniList") {
                        return "IMDb + AniList"
                    }
                    return b.sources.sorted().joined(separator: " + ")
                }
                return b.primary.sourceBadge
            }()

            return RankedRecommendation(
                id: b.rezkaItem.map { "rezka-\($0.id)" } ?? b.primary.id,
                normalizedKey: b.normKey,
                title: b.rezkaItem?.title ?? b.primary.title,
                year: b.rezkaItem?.year ?? b.primary.year,
                posterURL: b.rezkaItem?.posterURL ?? b.primary.posterURL,
                ratingText: b.bestRatingText,
                reasonText: reason,
                sourceBadge: badge,
                score: s.baseScore,
                matchCount: b.seedIds.count,
                rezkaItem: b.rezkaItem,
                imdbItem: b.imdbItem
            )
        }

        // MARK: - 5. Редкие качественные слоты «Открытие» (1/50 на слот, только рейтинг >= 7.2)

        if !discoveryPool.isEmpty && discoveryProbabilityPerSlot > 0 {
            let usedKeys = Set(ranked.map(\.normalizedKey))
            let topUserGenres = Set(
                profile.genreWeights
                    .filter { $0.value >= 0.45 }
                    .map(\.key)
            )
            let dislikedSet = Set(dislikedGenreCounts.filter { $0.value > 0 }.map { $0.key.lowercased() })

            let noveltyCandidates: [(item: MediaItem, novelGenre: String?, quality: Double)] = discoveryPool.compactMap { item in
                let norm = normalizeTitle(item.title)
                let fKey = franchiseKey(item.title)
                guard !norm.isEmpty,
                      !watchedIds.contains(item.id),
                      !watchedNormalizedTitles.contains(norm),
                      !profile.watchedFranchiseKeys.contains(fKey),
                      !dismissedKeys.contains(norm),
                      !dismissedKeys.contains("id:\(item.id)"),
                      !likedKeys.contains(norm),
                      !usedKeys.contains(norm),
                      !usedFranchises.contains(fKey),
                      !recentlyShownKeys.contains(norm) else {
                    return nil
                }
                let itemGenresLower = item.genres.map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }
                if itemGenresLower.contains(where: { dislikedSet.contains($0) }) { return nil }
                let ratingVal = item.embeddedRatings?.kinopoisk?.value ?? item.embeddedRatings?.imdb?.value
                // В «Открытие» допускаем только реально качественные тайтлы (или без оценки, если детерминированный тест)
                if !deterministic, let rv = ratingVal, rv < 7.2 { return nil }
                let novelGenre = item.genres.first { !topUserGenres.contains($0.lowercased()) }
                let q = (ratingVal ?? 7.4) + (novelGenre != nil ? 1.0 : 0.0)
                return (item, novelGenre, q)
            }.sorted { $0.quality > $1.quality }

            let probePool = deterministic ? noveltyCandidates : Array(noveltyCandidates.prefix(15)).shuffled()
            var nextNovelIdx = 0
            let maxSlots = min(targetCount, max(ranked.count + probePool.count, 1))
            var discoveryInjections: [(slot: Int, rec: RankedRecommendation)] = []

            for slot in 0..<maxSlots {
                guard nextNovelIdx < probePool.count else { break }
                let roll = deterministic ? 0.0 : Double.random(in: 0..<1)
                if roll < discoveryProbabilityPerSlot {
                    let entry = probePool[nextNovelIdx]
                    nextNovelIdx += 1
                    let item = entry.item
                    let ratingStr: String? = {
                        if let kp = item.embeddedRatings?.kinopoisk?.formattedValue { return "КП \(kp)" }
                        if let imdb = item.embeddedRatings?.imdb?.formattedValue { return "IMDb \(imdb)" }
                        return nil
                    }()
                    let reason = entry.novelGenre.map { "Новое для вас · \($0)" } ?? "Свежее открытие"
                    let rec = RankedRecommendation(
                        id: "disc-\(item.id)",
                        normalizedKey: normalizeTitle(item.title),
                        title: item.title,
                        year: item.year,
                        posterURL: item.posterURL,
                        ratingText: ratingStr,
                        reasonText: reason,
                        sourceBadge: "Открытие",
                        score: 0.5,
                        matchCount: 0,
                        rezkaItem: item,
                        imdbItem: nil
                    )
                    discoveryInjections.append((slot: slot, rec: rec))
                }
            }

            for inj in discoveryInjections {
                let insertPos = min(inj.slot, ranked.count)
                ranked.insert(inj.rec, at: insertPos)
            }
            if ranked.count > targetCount {
                ranked = Array(ranked.prefix(targetCount))
            }
        }

        return ranked
    }
}
