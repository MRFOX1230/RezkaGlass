import Foundation

public enum IMDbRecommendationsFetchResult: Sendable {
    case loaded([IMDbRecommendation])
    case requiresVerification(URL)
    case unavailable
}

private struct CachedIMDbRecsEntry: Codable, Sendable {
    let items: [IMDbRecommendation]
    let cachedAt: Date
}

private struct CachedIMDbIDEntry: Codable, Sendable {
    let imdbId: String?
    let cachedAt: Date
}

/// Загружает блок «More like this» напрямую с IMDb по `imdbId` (`tt...`) с 14-дневным дисковым кэшем,
/// резолвингом `imdbId` через публичный API `v3.sg.media-imdb.com` (без обращения к HDRezka и без WAF)
/// и поддержкой сохранённой пользовательской сессии IMDb (если IMDb требует проверку AWS WAF).
public actor IMDbRecommendationsService {
    private let credentialStore: CredentialStoring
    private var memoryCache: [String: [IMDbRecommendation]] = [:]
    private var diskRecsCache: [String: CachedIMDbRecsEntry] = [:]
    private var diskIdCache: [String: CachedIMDbIDEntry] = [:]
    private var hasLoadedDiskCaches = false

    private static let cookieAccountKey = "rezka.imdb.cookies"
    private static let uaAccountKey = "rezka.imdb.ua"
    private static let cacheTTL: TimeInterval = 14 * 24 * 3600

    public init(credentialStore: CredentialStoring = KeychainStore.shared) {
        self.credentialStore = credentialStore
    }

    public func hasSavedIMDbSession() -> Bool {
        guard let cookie = try? credentialStore.load(account: Self.cookieAccountKey) else { return false }
        return !cookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func saveIMDbSession(cookieHeader: String, userAgent: String?) {
        let cleaned = cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.isEmpty {
            try? credentialStore.save(value: cleaned, account: Self.cookieAccountKey)
        }
        if let ua = userAgent?.trimmingCharacters(in: .whitespacesAndNewlines), !ua.isEmpty {
            try? credentialStore.save(value: ua, account: Self.uaAccountKey)
        }
        memoryCache.removeAll()
    }

    /// Находит `imdbId` (`tt...`) по названию и году через официальный публичный поиск подсказок IMDb
    /// (`v3.sg.media-imdb.com`) — не требует cookies/WAF и делает 0 запросов к серверам HDRezka.
    public func resolveIMDbID(title: String, originalTitle: String?, year: Int?) async -> String? {
        loadDiskCachesIfNeeded()

        let queries = Self.extractCleanQueries(title: title, originalTitle: originalTitle)
        guard !queries.isEmpty else { return nil }

        let cacheKey = "\(queries[0].lowercased())|\(year.map(String.init) ?? "")"
        if let entry = diskIdCache[cacheKey], Date().timeIntervalSince(entry.cachedAt) < Self.cacheTTL {
            return entry.imdbId
        }

        for query in queries.prefix(2) {
            guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                  let url = URL(string: "https://v3.sg.media-imdb.com/suggestion/x/\(encoded).json") else {
                continue
            }
            var request = URLRequest(url: url, timeoutInterval: 8)
            request.httpMethod = "GET"
            request.setValue("application/json", forHTTPHeaderField: "Accept")

            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode) else {
                continue
            }

            if let matchedId = Self.parseSuggestionIMDbID(from: data, targetTitles: queries, year: year) {
                diskIdCache[cacheKey] = CachedIMDbIDEntry(imdbId: matchedId, cachedAt: Date())
                saveDiskIdCache()
                return matchedId
            }
        }

        diskIdCache[cacheKey] = CachedIMDbIDEntry(imdbId: nil, cachedAt: Date())
        saveDiskIdCache()
        return nil
    }

    public func fetchRecommendations(imdbId: String) async -> IMDbRecommendationsFetchResult {
        loadDiskCachesIfNeeded()
        if let cached = memoryCache[imdbId], !cached.isEmpty {
            return .loaded(cached)
        }
        if let disk = diskRecsCache[imdbId],
           !disk.items.isEmpty,
           Date().timeIntervalSince(disk.cachedAt) < Self.cacheTTL {
            memoryCache[imdbId] = disk.items
            return .loaded(disk.items)
        }
        guard let pageURL = URL(string: "https://www.imdb.com/title/\(imdbId)/") else {
            return .unavailable
        }

        var request = URLRequest(url: pageURL, timeoutInterval: 12)
        request.httpMethod = "GET"
        let ua = (try? credentialStore.load(account: Self.uaAccountKey))
            ?? "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_6) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        request.setValue(ua, forHTTPHeaderField: "User-Agent")
        request.setValue("ru-RU,ru;q=0.9,en-US;q=0.8", forHTTPHeaderField: "Accept-Language")
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        if let cookie = try? credentialStore.load(account: Self.cookieAccountKey), !cookie.isEmpty {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .unavailable
            }
            if http.statusCode == 202 || http.statusCode == 403 || http.value(forHTTPHeaderField: "x-amzn-waf-action") != nil {
                return .requiresVerification(pageURL)
            }
            let html = String(data: data, encoding: .utf8) ?? ""
            let parsed = Self.parseMoreLikeThis(fromHTML: html)
            if !parsed.isEmpty {
                memoryCache[imdbId] = parsed
                diskRecsCache[imdbId] = CachedIMDbRecsEntry(items: parsed, cachedAt: Date())
                saveDiskRecsCache()
                return .loaded(parsed)
            }
            if !html.contains("__NEXT_DATA__") {
                return .requiresVerification(pageURL)
            }
            return .unavailable
        } catch {
            return .unavailable
        }
    }

    /// Быстрые рекомендации для аниме через публичный AniList GraphQL API (без авторизации и WAF).
    public func fetchAniListRecommendations(title: String, originalTitle: String?) async -> [IMDbRecommendation] {
        let queries = Self.extractCleanQueries(title: title, originalTitle: originalTitle)
        guard !queries.isEmpty, let endpoint = URL(string: "https://graphql.anilist.co") else {
            return []
        }

        let gql = """
        query ($search: String) {
          Media(search: $search, type: ANIME) {
            recommendations(perPage: 18, sort: RATING_DESC) {
              nodes {
                rating
                mediaRecommendation {
                  id
                  title { romaji english }
                  seasonYear
                  averageScore
                  popularity
                  genres
                  tags { name rank }
                  coverImage { large }
                }
              }
            }
          }
        }
        """

        for q in queries.prefix(3) {
            let cacheKey = "anilist:v2:\(q.lowercased())"
            if let cached = memoryCache[cacheKey], !cached.isEmpty {
                return cached
            }
            var req = URLRequest(url: endpoint, timeoutInterval: 8)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            let body: [String: Any] = ["query": gql, "variables": ["search": q]]
            guard let bodyData = try? JSONSerialization.data(withJSONObject: body) else { continue }
            req.httpBody = bodyData

            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  let http = resp as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let dataObj = root["data"] as? [String: Any],
                  let media = dataObj["Media"] as? [String: Any],
                  let recs = media["recommendations"] as? [String: Any],
                  let nodes = recs["nodes"] as? [[String: Any]] else {
                continue
            }

            var items: [IMDbRecommendation] = []
            var seen = Set<String>()
            for node in nodes {
                let recVotes = (node["rating"] as? Int) ?? 0
                // Отсекаем рекомендации с отрицательным рейтингом сообщества
                guard recVotes >= 0 else { continue }
                guard let rec = node["mediaRecommendation"] as? [String: Any],
                      let idInt = rec["id"] as? Int else { continue }
                let idStr = "al-\(idInt)"
                guard !seen.contains(idStr) else { continue }
                let titleObj = rec["title"] as? [String: Any]
                let english = (titleObj?["english"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let romaji = (titleObj?["romaji"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let primary = (english?.isEmpty == false ? english : romaji) ?? ""
                guard !primary.isEmpty else { continue }
                seen.insert(idStr)

                let year = rec["seasonYear"] as? Int
                let score = (rec["averageScore"] as? Int).map { Double($0) / 10.0 }
                let popularity = rec["popularity"] as? Int
                let rawGenres = (rec["genres"] as? [String]) ?? []
                let mappedGenres = rawGenres.map(Self.mapAniListGenreToRussian)
                let rawTags = (rec["tags"] as? [[String: Any]] ?? [])
                    .filter { (($0["rank"] as? Int) ?? 0) >= 65 }
                    .compactMap { $0["name"] as? String }
                    .prefix(5)
                let imgStr = (rec["coverImage"] as? [String: Any])?["large"] as? String
                items.append(IMDbRecommendation(
                    id: idStr,
                    title: primary,
                    originalTitle: (romaji?.isEmpty == false && romaji != primary) ? romaji : nil,
                    year: year,
                    rating: score,
                    posterURL: imgStr.flatMap { URL(string: $0) },
                    voteCount: popularity,
                    recommendationVotes: recVotes,
                    genres: mappedGenres,
                    tags: Array(rawTags),
                    contentTypeHint: .anime
                ))
            }
            if !items.isEmpty {
                memoryCache[cacheKey] = items
                return items
            }
        }
        return []
    }

    /// Подбирает высокорейтинговые аниме-хиты по профилю любимых жанров пользователя через AniList GraphQL
    /// (аналог YouTube «Taste Profile Discovery», 0 запросов к HDRezka).
    public func fetchAniListTasteDiscovery(
        preferredRussianGenres: [String],
        excludedRussianGenres: [String] = [],
        minScore: Int = 74
    ) async -> [IMDbRecommendation] {
        guard let endpoint = URL(string: "https://graphql.anilist.co") else { return [] }
        let aniGenres = preferredRussianGenres
            .compactMap(Self.mapRussianGenreToAniList)
            .prefix(3)
        let excludedAni = excludedRussianGenres.compactMap(Self.mapRussianGenreToAniList)
        guard !aniGenres.isEmpty else { return [] }

        let cacheKey = "anilist:discover:\(aniGenres.joined(separator: ","))|\(excludedAni.joined(separator: ","))"
        if let cached = memoryCache[cacheKey], !cached.isEmpty {
            return cached
        }

        let gql = """
        query ($genres: [String], $notGenres: [String], $minScore: Int) {
          Page(page: 1, perPage: 22) {
            media(
              type: ANIME,
              genre_in: $genres,
              genre_not_in: $notGenres,
              averageScore_greater: $minScore,
              popularity_greater: 15000,
              sort: [SCORE_DESC, POPULARITY_DESC]
            ) {
              id
              title { romaji english }
              seasonYear
              averageScore
              popularity
              genres
              tags { name rank }
              coverImage { large }
            }
          }
        }
        """

        var vars: [String: Any] = [
            "genres": Array(aniGenres),
            "minScore": minScore
        ]
        if !excludedAni.isEmpty {
            vars["notGenres"] = excludedAni
        }

        var req = URLRequest(url: endpoint, timeoutInterval: 8)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let bodyData = try? JSONSerialization.data(withJSONObject: ["query": gql, "variables": vars]) else {
            return []
        }
        req.httpBody = bodyData

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataObj = root["data"] as? [String: Any],
              let page = dataObj["Page"] as? [String: Any],
              let mediaList = page["media"] as? [[String: Any]] else {
            return []
        }

        var items: [IMDbRecommendation] = []
        for rec in mediaList {
            guard let idInt = rec["id"] as? Int else { continue }
            let titleObj = rec["title"] as? [String: Any]
            let english = (titleObj?["english"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let romaji = (titleObj?["romaji"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let primary = (english?.isEmpty == false ? english : romaji) ?? ""
            guard !primary.isEmpty else { continue }

            let year = rec["seasonYear"] as? Int
            let score = (rec["averageScore"] as? Int).map { Double($0) / 10.0 }
            let popularity = rec["popularity"] as? Int
            let rawGenres = (rec["genres"] as? [String]) ?? []
            let mappedGenres = rawGenres.map(Self.mapAniListGenreToRussian)
            let rawTags = (rec["tags"] as? [[String: Any]] ?? [])
                .filter { (($0["rank"] as? Int) ?? 0) >= 65 }
                .compactMap { $0["name"] as? String }
                .prefix(5)
            let imgStr = (rec["coverImage"] as? [String: Any])?["large"] as? String
            items.append(IMDbRecommendation(
                id: "al-\(idInt)",
                title: primary,
                originalTitle: (romaji?.isEmpty == false && romaji != primary) ? romaji : nil,
                year: year,
                rating: score,
                posterURL: imgStr.flatMap { URL(string: $0) },
                voteCount: popularity,
                recommendationVotes: 15,
                genres: mappedGenres,
                tags: Array(rawTags),
                contentTypeHint: .anime
            ))
        }
        if !items.isEmpty {
            memoryCache[cacheKey] = items
        }
        return items
    }

    private static func mapAniListGenreToRussian(_ g: String) -> String {
        switch g.lowercased() {
        case "action": return "Боевики"
        case "adventure": return "Приключения"
        case "comedy": return "Комедии"
        case "drama": return "Драмы"
        case "fantasy": return "Фэнтези"
        case "horror": return "Ужасы"
        case "mystery": return "Детективы"
        case "psychological": return "Психологические"
        case "romance": return "Мелодрамы"
        case "sci-fi": return "Фантастика"
        case "slice of life": return "Повседневность"
        case "sports": return "Спортивные"
        case "supernatural": return "Мистика"
        case "thriller": return "Триллеры"
        default: return g
        }
    }

    private static func mapRussianGenreToAniList(_ g: String) -> String? {
        let lower = g.lowercased()
        if lower.contains("фэнтез") { return "Fantasy" }
        if lower.contains("боевик") || lower.contains("экш") { return "Action" }
        if lower.contains("приключ") { return "Adventure" }
        if lower.contains("комед") { return "Comedy" }
        if lower.contains("драм") { return "Drama" }
        if lower.contains("фантаст") { return "Sci-Fi" }
        if lower.contains("триллер") { return "Thriller" }
        if lower.contains("детектив") { return "Mystery" }
        if lower.contains("ужас") { return "Horror" }
        if lower.contains("мистик") || lower.contains("сверхъест") { return "Supernatural" }
        if lower.contains("психолог") { return "Psychological" }
        if lower.contains("романт") || lower.contains("мелодрам") { return "Romance" }
        if lower.contains("спорт") { return "Sports" }
        if lower.contains("повседневн") { return "Slice of Life" }
        return nil
    }

    // MARK: - Парсеры

    /// Извлекает очищенные варианты названия (оригинальное в приоритете, без `[ТВ-1]` и лишних скобок).
    public static func extractCleanQueries(title: String, originalTitle: String?) -> [String] {
        let rawCandidates = [originalTitle, title]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var queries: [String] = []
        for raw in rawCandidates {
            let parts = raw.components(separatedBy: "/").map {
                $0.replacingOccurrences(of: #"\[[^\]]+\]"#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: #"\(\d{4}\)"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }.filter { $0.count >= 2 }
            for p in parts where !queries.contains(where: { $0.caseInsensitiveCompare(p) == .orderedSame }) {
                queries.append(p)
            }
        }
        return queries
    }

    /// Парсит ответ `https://v3.sg.media-imdb.com/suggestion/x/<query>.json` и выбирает лучший `tt...` тайтл.
    public static func parseSuggestionIMDbID(from data: Data, targetTitles: [String], year: Int?) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["d"] as? [[String: Any]] else {
            return nil
        }

        let normalizedTargets = targetTitles.map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }
        var bestId: String?
        var bestScore = Int.min

        for (index, item) in list.enumerated() {
            guard let id = item["id"] as? String, id.hasPrefix("tt") else { continue }
            let qid = (item["qid"] as? String)?.lowercased() ?? ""
            // Отсекаем видеоигры и подкасты
            if qid == "videogame" || qid == "podcastseries" || qid == "podcastepisode" { continue }

            let label = (item["l"] as? String ?? "").lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !label.isEmpty else { continue }

            var score = max(0, 20 - index * 3)
            for target in normalizedTargets {
                if label == target {
                    score += 100
                } else if label.contains(target) || target.contains(label) {
                    score += 50
                }
            }
            if let year, let itemYear = item["y"] as? Int {
                let diff = abs(itemYear - year)
                if diff == 0 { score += 45 }
                else if diff == 1 { score += 25 }
                else if diff >= 5 { score -= 25 }
            }
            if score > bestScore {
                bestScore = score
                bestId = id
            }
        }
        return bestScore > 0 ? bestId : nil
    }

    /// Парсит `moreLikeThisTitles.edges` из JSON `<script id="__NEXT_DATA__">` страницы IMDb.
    public static func parseMoreLikeThis(fromHTML html: String) -> [IMDbRecommendation] {
        guard let startMarker = html.range(of: #"<script id="__NEXT_DATA__" type="application/json">"#),
              let endMarker = html[startMarker.upperBound...].range(of: "</script>") else {
            return []
        }
        let jsonStr = String(html[startMarker.upperBound..<endMarker.lowerBound])
        guard let data = jsonStr.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let props = root["props"] as? [String: Any],
              let pageProps = props["pageProps"] as? [String: Any],
              let mainColumn = pageProps["mainColumnData"] as? [String: Any],
              let mlt = mainColumn["moreLikeThisTitles"] as? [String: Any],
              let edges = mlt["edges"] as? [[String: Any]] else {
            return []
        }

        var results: [IMDbRecommendation] = []
        var seen = Set<String>()

        for edge in edges {
            guard let node = edge["node"] as? [String: Any],
                  let id = node["id"] as? String,
                  !seen.contains(id) else {
                continue
            }
            let titleText = (node["titleText"] as? [String: Any])?["text"] as? String ?? ""
            let origText = (node["originalTitleText"] as? [String: Any])?["text"] as? String
            let finalTitle = titleText.isEmpty ? (origText ?? "") : titleText
            guard !finalTitle.isEmpty else { continue }
            seen.insert(id)

            let year = (node["releaseYear"] as? [String: Any])?["year"] as? Int
            let ratingsSummary = node["ratingsSummary"] as? [String: Any]
            let rating = ratingsSummary?["aggregateRating"] as? Double
            let voteCount = ratingsSummary?["voteCount"] as? Int
            let titleTypeId = ((node["titleType"] as? [String: Any])?["id"] as? String)?.lowercased() ?? ""
            let typeHint: ContentType? = {
                if titleTypeId.contains("series") || titleTypeId.contains("mini") { return .series }
                if titleTypeId == "movie" || titleTypeId == "tvmovie" { return .movie }
                return nil
            }()
            let imgRaw = (node["primaryImage"] as? [String: Any])?["url"] as? String
            // Оптимизируем размер Amazon/IMDb постера для быстрой загрузки (`_V1_UX360_.jpg`)
            let posterURL: URL? = imgRaw.flatMap { raw in
                if raw.contains("._V1_.") {
                    return URL(string: raw.replacingOccurrences(of: "._V1_.", with: "._V1_QL75_UX360_."))
                }
                return URL(string: raw)
            }

            results.append(IMDbRecommendation(
                id: id,
                title: finalTitle,
                originalTitle: (origText?.isEmpty == false && origText != finalTitle) ? origText : nil,
                year: year,
                rating: rating,
                posterURL: posterURL,
                voteCount: voteCount,
                contentTypeHint: typeHint
            ))
        }
        return results
    }

    // MARK: - Дисковый кэш IMDb

    private static var cacheDir: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = appSupport.appendingPathComponent("RezkaGlass", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func loadDiskCachesIfNeeded() {
        guard !hasLoadedDiskCaches else { return }
        hasLoadedDiskCaches = true
        let recsURL = Self.cacheDir.appendingPathComponent("imdb_recs_cache.json")
        if let data = try? Data(contentsOf: recsURL),
           let decoded = try? JSONDecoder().decode([String: CachedIMDbRecsEntry].self, from: data) {
            diskRecsCache = decoded
        }
        let idURL = Self.cacheDir.appendingPathComponent("imdb_id_cache.json")
        if let data = try? Data(contentsOf: idURL),
           let decoded = try? JSONDecoder().decode([String: CachedIMDbIDEntry].self, from: data) {
            diskIdCache = decoded
        }
    }

    private func saveDiskRecsCache() {
        let trimmed: [String: CachedIMDbRecsEntry]
        if diskRecsCache.count > 200 {
            let keys = diskRecsCache.sorted { $0.value.cachedAt > $1.value.cachedAt }.prefix(200).map(\.key)
            trimmed = diskRecsCache.filter { keys.contains($0.key) }
        } else {
            trimmed = diskRecsCache
        }
        let url = Self.cacheDir.appendingPathComponent("imdb_recs_cache.json")
        if let data = try? JSONEncoder().encode(trimmed) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func saveDiskIdCache() {
        let trimmed: [String: CachedIMDbIDEntry]
        if diskIdCache.count > 400 {
            let keys = diskIdCache.sorted { $0.value.cachedAt > $1.value.cachedAt }.prefix(400).map(\.key)
            trimmed = diskIdCache.filter { keys.contains($0.key) }
        } else {
            trimmed = diskIdCache
        }
        let url = Self.cacheDir.appendingPathComponent("imdb_id_cache.json")
        if let data = try? JSONEncoder().encode(trimmed) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
