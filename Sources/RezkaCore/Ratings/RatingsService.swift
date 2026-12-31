import Foundation

public protocol RatingRemoteFetching: Sendable {
    func fetchRating(for query: RatingQuery, config: RatingsConfig) async -> RatingPair?
}

public struct DefaultRatingRemoteFetcher: RatingRemoteFetching {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func fetchRating(for query: RatingQuery, config: RatingsConfig) async -> RatingPair? {
        var kpScore: RatingScore?
        var imdbScore: RatingScore?
        var sources: [String] = []

        // 1. Kinopoisk Unofficial API (if API key configured)
        if !config.kinopoiskUnofficialAPIKey.isEmpty {
            if let result = await fetchFromKinopoiskUnofficial(query: query, apiKey: config.kinopoiskUnofficialAPIKey) {
                kpScore = result.kinopoisk
                imdbScore = imdbScore ?? result.imdb
                sources.append("kp-api")
            }
        }

        // 2. OMDb API for IMDb rating (if API key configured and still missing IMDb)
        if imdbScore == nil, !config.omdbAPIKey.isEmpty {
            if let score = await fetchFromOMDb(query: query, apiKey: config.omdbAPIKey) {
                imdbScore = score
                sources.append("omdb")
            }
        }

        guard kpScore != nil || imdbScore != nil else {
            return nil
        }
        return RatingPair(
            kinopoisk: kpScore,
            imdb: imdbScore,
            fetchedAt: Date(),
            source: sources.joined(separator: "+")
        )
    }

    private func fetchFromKinopoiskUnofficial(query: RatingQuery, apiKey: String) async -> RatingPair? {
        let keyword = (query.originalTitle ?? query.title)
            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query.title
        guard let url = URL(string: "https://kinopoiskapiunofficial.tech/api/v2.2/films?keyword=\(keyword)") else {
            return nil
        }

        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue(apiKey, forHTTPHeaderField: "X-API-KEY")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["items"] as? [[String: Any]] else {
            return nil
        }

        // Match closest by year if available
        let matched = items.first { item in
            guard let targetYear = query.year, let itemYear = item["year"] as? Int else { return true }
            return abs(itemYear - targetYear) <= 1
        } ?? items.first

        guard let matched else { return nil }
        let kpVal = matched["ratingKinopoisk"] as? Double
        let imdbVal = matched["ratingImdb"] as? Double
        let kpVotes = matched["ratingKinopoiskVoteCount"] as? Int
        let imdbVotes = matched["ratingImdbVoteCount"] as? Int

        guard kpVal != nil || imdbVal != nil else { return nil }
        return RatingPair(
            kinopoisk: kpVal.map { RatingScore(value: $0, votes: kpVotes) },
            imdb: imdbVal.map { RatingScore(value: $0, votes: imdbVotes) },
            fetchedAt: Date(),
            source: "kp-api"
        )
    }

    private func fetchFromOMDb(query: RatingQuery, apiKey: String) async -> RatingScore? {
        var components = URLComponents(string: "https://www.omdbapi.com/")
        var items = [
            URLQueryItem(name: "apikey", value: apiKey),
            URLQueryItem(name: "t", value: query.originalTitle ?? query.title)
        ]
        if let year = query.year {
            items.append(URLQueryItem(name: "y", value: "\(year)"))
        }
        components?.queryItems = items
        guard let url = components?.url else { return nil }

        guard let (data, response) = try? await session.data(from: url),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ratingStr = json["imdbRating"] as? String,
              let ratingVal = Double(ratingStr) else {
            return nil
        }

        let votesStr = (json["imdbVotes"] as? String)?.replacingOccurrences(of: ",", with: "")
        let votes = votesStr.flatMap(Int.init)
        return RatingScore(value: ratingVal, votes: votes)
    }
}

/// Non-blocking background enrichment service for Kinopoisk & IMDb ratings
/// backed by SQLite3 TTL cache and in-flight request deduplication.
public actor RatingsService {
    private var config: RatingsConfig
    private let cache: RatingsCacheStore
    private let remoteFetcher: RatingRemoteFetching
    private var inFlight: [String: Task<RatingPair?, Never>] = [:]

    public init(
        config: RatingsConfig = RatingsConfig(),
        cache: RatingsCacheStore? = nil,
        remoteFetcher: RatingRemoteFetching = DefaultRatingRemoteFetcher()
    ) {
        self.config = config
        if let cache {
            self.cache = cache
        } else {
            self.cache = (try? RatingsCacheStore(ttlHours: config.cacheTTLHours))
                ?? (try! RatingsCacheStore(inMemory: true))
        }
        self.remoteFetcher = remoteFetcher
    }

    public func updateConfig(_ newConfig: RatingsConfig) {
        self.config = newConfig
    }

    /// Stores ratings already scraped from an HDRezka page so future catalog cards
    /// resolve instantly from local SQLite without hitting external APIs.
    public func ingestEmbeddedRating(_ rating: RatingPair, for item: MediaItem) async {
        guard !rating.isEmpty else { return }
        let query = RatingQuery(
            titleId: item.id,
            title: item.title,
            originalTitle: item.originalTitle,
            year: item.year
        )
        await cache.put(rating, for: query.cacheKey)
    }

    public func rating(for item: MediaItem) async -> RatingPair? {
        if let embedded = item.embeddedRatings, !embedded.isEmpty {
            await ingestEmbeddedRating(embedded, for: item)
            return embedded
        }
        let query = RatingQuery(
            titleId: item.id,
            title: item.title,
            originalTitle: item.originalTitle,
            year: item.year
        )
        return await rating(for: query)
    }

    public func rating(for query: RatingQuery) async -> RatingPair? {
        guard config.enabled else { return nil }
        let key = query.cacheKey

        if let cached = await cache.get(for: key) {
            return cached
        }

        if let existingTask = inFlight[key] {
            return await existingTask.value
        }

        let currentConfig = config
        let fetcher = remoteFetcher
        let cacheStore = cache

        let task = Task<RatingPair?, Never> {
            let fetched = await fetcher.fetchRating(for: query, config: currentConfig)
            if let fetched, !fetched.isEmpty {
                await cacheStore.put(fetched, for: key)
            }
            return fetched
        }

        inFlight[key] = task
        let result = await task.value
        inFlight.removeValue(forKey: key)
        return result
    }

    /// Enriches a batch of catalog items concurrently (bounded by `maxConcurrentRequests`)
    /// without blocking the UI thread.
    public func enrichBatch(_ items: [MediaItem]) async -> [String: RatingPair] {
        guard config.enabled, !items.isEmpty else { return [:] }
        var output: [String: RatingPair] = [:]
        let maxConcurrency = max(1, config.maxConcurrentRequests)

        await withTaskGroup(of: (String, RatingPair?).self) { group in
            var iterator = items.makeIterator()
            for _ in 0..<min(maxConcurrency, items.count) {
                if let item = iterator.next() {
                    group.addTask { (item.id, await self.rating(for: item)) }
                }
            }

            while let (id, rating) = await group.next() {
                if let rating {
                    output[id] = rating
                }
                if let nextItem = iterator.next() {
                    group.addTask { (nextItem.id, await self.rating(for: nextItem)) }
                }
            }
        }
        return output
    }
}
