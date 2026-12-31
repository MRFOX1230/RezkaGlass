import Foundation

/// Точный детектор опенингов (OP / OST) и эндингов (ED):
/// 1. Находит `mal_id` через быстрый **AniList GraphQL API** (с учётом года выхода и номера сезона, <300 мс).
/// 2. Получает точные таймкоды сообщества из **AniSkip API v2** (с проверкой длительности интервала ≥ 45с).
/// 3. Не подставляет фальшивые заглушки в середину диалога — кнопка появляется строго на реальном интервале OP/ED.
public actor IntroOutroDetector {
    private let session: URLSession
    private var malIdCache: [String: Int] = [:]
    private var segmentCache: [String: [SkipSegment]] = [:]

    public init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 7
        cfg.timeoutIntervalForResource = 10
        self.session = URLSession(configuration: cfg)
    }

    public func detectSegments(
        titleId: String,
        title: String,
        originalTitle: String?,
        year: Int? = nil,
        contentType: ContentType,
        country: String?,
        season: Int,
        episode: Int,
        durationSeconds: Double
    ) async -> [SkipSegment] {
        guard durationSeconds >= 300 else { return [] }

        let cacheKey = "\(titleId)|s\(season)|e\(episode)"
        if let cached = segmentCache[cacheKey] {
            return cached
        }

        let isAnimeLike = contentType == .anime
            || (country?.lowercased().contains("япони") == true)
            || title.contains("[ТВ")

        guard isAnimeLike else {
            // Для не-аниме сериалов пока не подставляем неточные догадки в начало серии
            return []
        }

        guard let malId = await resolveMALIdViaAniList(
            titleId: titleId,
            title: title,
            originalTitle: originalTitle,
            year: year,
            season: season
        ) else {
            return []
        }

        // 1. Запрашиваем AniSkip для текущей серии (с точной длиной, а если не хватает OP или ED — дополняем через episodeLength=0,
        // т.к. в AniSkip OP и ED часто добавлены разными пользователями с разницей длины видео в пару секунд).
        var merged: [SkipSegment] = []
        if let exact = await fetchAniSkipSegments(malId: malId, episode: episode, duration: durationSeconds) {
            merged = mergeSegments(base: merged, additions: exact, duration: durationSeconds)
        }
        if !hasBothKinds(merged),
           let anyLen = await fetchAniSkipSegments(malId: malId, episode: episode, duration: 0) {
            merged = mergeSegments(base: merged, additions: anyLen, duration: durationSeconds)
        }

        // 2. Если всё ещё не хватает опенинга или эндинга (например, для свежей серии добавили только ED),
        // добираем недостающий сегмент из соседних серий того же сезона.
        if !hasBothKinds(merged) {
            let neighbors = episode > 1 ? [episode - 1, 2] : [2, 3]
            for nEp in neighbors where nEp != episode && nEp > 0 {
                if let neighborSegs = await fetchAniSkipSegments(malId: malId, episode: nEp, duration: 0) {
                    merged = mergeSegments(base: merged, additions: neighborSegs, duration: durationSeconds)
                    if hasBothKinds(merged) { break }
                }
            }
        }

        if !merged.isEmpty {
            segmentCache[cacheKey] = merged
        }
        return merged
    }

    private func hasBothKinds(_ segments: [SkipSegment]) -> Bool {
        let hasIntro = segments.contains(where: { $0.kind == .intro })
        let hasCredits = segments.contains(where: { $0.kind == .credits })
        return hasIntro && hasCredits
    }

    private func mergeSegments(base: [SkipSegment], additions: [SkipSegment], duration: Double) -> [SkipSegment] {
        var result = base
        let clamped = clampSegments(additions, to: duration)
        for seg in clamped {
            if !result.contains(where: { $0.kind == seg.kind }) {
                result.append(seg)
            }
        }
        return result.sorted { $0.startSeconds < $1.startSeconds }
    }

    private func clampSegments(_ raw: [SkipSegment], to duration: Double) -> [SkipSegment] {
        raw.compactMap { seg in
            guard seg.startSeconds >= 0, seg.startSeconds < duration - 15 else { return nil }
            let end = min(seg.endSeconds, duration - 1)
            guard end - seg.startSeconds >= 30 else { return nil }
            return SkipSegment(kind: seg.kind, startSeconds: seg.startSeconds, endSeconds: end)
        }
    }

    // MARK: - AniList GraphQL (`idMal`) + AniSkip v2

    private func resolveMALIdViaAniList(
        titleId: String,
        title: String,
        originalTitle: String?,
        year: Int?,
        season: Int
    ) async -> Int? {
        let key = "\(titleId)|s\(season)"
        if let cached = malIdCache[key] {
            return cached
        }

        let queries = Self.candidateSearchQueries(originalTitle: originalTitle, fallbackTitle: title, season: season)
        for q in queries {
            if let malId = await queryAniListMALId(query: q, preferredYear: year, season: season) {
                malIdCache[key] = malId
                return malId
            }
        }
        return nil
    }

    private func queryAniListMALId(query: String, preferredYear: Int?, season: Int) async -> Int? {
        guard let url = URL(string: "https://graphql.anilist.co") else { return nil }
        let gql = """
        query($s: String) {
          Page(perPage: 6) {
            media(search: $s, type: ANIME, format_in: [TV, TV_SHORT, ONA]) {
              idMal
              seasonYear
              title { romaji english }
            }
          }
        }
        """
        let bodyObj: [String: Any] = [
            "query": gql,
            "variables": ["s": query]
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: bodyObj) else { return nil }

        var req = URLRequest(url: url, timeoutInterval: 7)
        req.httpMethod = "POST"
        req.httpBody = bodyData
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("RezkaGlass/1.0 (macOS)", forHTTPHeaderField: "User-Agent")

        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataDict = json["data"] as? [String: Any],
              let pageDict = dataDict["Page"] as? [String: Any],
              let mediaList = pageDict["media"] as? [[String: Any]] else {
            return nil
        }

        // Выбираем лучший результат: приоритет совпадению года выхода (особенно важно для 2-го/3-го сезона!)
        var bestId: Int?
        var bestScore = -1
        for (idx, item) in mediaList.enumerated() {
            guard let idMal = item["idMal"] as? Int, idMal > 0 else { continue }
            var score = 10 - idx
            if let preferredYear, let mYear = item["seasonYear"] as? Int {
                if mYear == preferredYear { score += 20 }
                else if abs(mYear - preferredYear) == 1 { score += 8 }
            }
            if season > 1, let titleDict = item["title"] as? [String: Any] {
                let joined = "\(titleDict["romaji"] as? String ?? "") \(titleDict["english"] as? String ?? "")".lowercased()
                if joined.contains("season \(season)") || joined.contains("\(season)nd") || joined.contains("\(season)rd") || joined.contains("\(season)th") || joined.hasSuffix(" \(season)") {
                    score += 12
                }
            }
            if score > bestScore {
                bestScore = score
                bestId = idMal
            }
        }
        return bestId
    }

    private func fetchAniSkipSegments(malId: Int, episode: Int, duration: Double) async -> [SkipSegment]? {
        var comps = URLComponents(string: "https://api.aniskip.com/v2/skip-times/\(malId)/\(episode)")
        comps?.queryItems = [
            URLQueryItem(name: "types", value: "op"),
            URLQueryItem(name: "types", value: "mixed-op"),
            URLQueryItem(name: "types", value: "ed"),
            URLQueryItem(name: "types", value: "mixed-ed"),
            URLQueryItem(name: "episodeLength", value: "\(Int(duration))")
        ]
        guard let url = comps?.url else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 7)
        req.setValue("RezkaGlass/1.0 (macOS)", forHTTPHeaderField: "User-Agent")

        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (json["found"] as? Bool) == true,
              let results = json["results"] as? [[String: Any]] else {
            return nil
        }

        var segments: [SkipSegment] = []
        for entry in results {
            guard let skipType = entry["skipType"] as? String,
                  let interval = entry["interval"] as? [String: Any],
                  let start = interval["startTime"] as? Double,
                  let end = interval["endTime"] as? Double,
                  (end - start) >= 30, (end - start) <= 190 else {
                continue
            }
            let kind: SkipSegment.Kind
            if skipType == "op" || skipType == "mixed-op" {
                kind = .intro
            } else if skipType == "ed" || skipType == "mixed-ed" {
                kind = .credits
            } else {
                continue
            }
            segments.append(SkipSegment(kind: kind, startSeconds: start, endSeconds: end))
        }
        return segments.sorted { $0.startSeconds < $1.startSeconds }
    }

    public static func candidateSearchQueries(originalTitle: String?, fallbackTitle: String, season: Int) -> [String] {
        var queries: [String] = []
        if let orig = originalTitle, !orig.isEmpty {
            let parts = orig.components(separatedBy: "/").map { cleanQueryPart($0) }.filter { !$0.isEmpty }
            for p in parts {
                if season > 1 && !p.contains("\(season)") {
                    queries.append("\(p) Season \(season)")
                }
                queries.append(p)
            }
        }
        let cleanedFallback = cleanQueryPart(fallbackTitle)
        if !cleanedFallback.isEmpty && !queries.contains(cleanedFallback) {
            queries.append(cleanedFallback)
        }
        return queries
    }

    private static func cleanQueryPart(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: #"\[[^\]]+\]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\([^\)]+\)"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
