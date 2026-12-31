import Foundation
import Testing
@testable import RezkaCore

private actor MockRemoteFetcher: RatingRemoteFetching {
    private(set) var fetchCount = 0
    let response: RatingPair?

    init(response: RatingPair?) {
        self.response = response
    }

    func fetchRating(for query: RatingQuery, config: RatingsConfig) async -> RatingPair? {
        fetchCount += 1
        return response
    }
}

@Suite("Ratings SQLite Cache & Service")
struct RatingsCacheTests {
    @Test("Stores, retrieves, and expires ratings by TTL in SQLite")
    func sqliteCacheStorePutGetAndTTLExpiration() async throws {
        let store = try RatingsCacheStore(inMemory: true, ttlSeconds: 60)
        let now = Date()
        let pair = RatingPair(
            kinopoisk: RatingScore(value: 8.4, votes: 120_000),
            imdb: RatingScore(value: 8.6, votes: 310_000),
            fetchedAt: now,
            source: "test"
        )

        await store.put(pair, for: "70421|dune: part two|2024")
        let hit = await store.get(for: "70421|dune: part two|2024", now: now.addingTimeInterval(30))
        #expect(hit != nil)
        #expect(hit?.kinopoisk?.value == 8.4)
        #expect(hit?.imdb?.votes == 310_000)

        let expired = await store.get(for: "70421|dune: part two|2024", now: now.addingTimeInterval(120))
        #expect(expired == nil)
        let remaining = await store.count()
        #expect(remaining == 0)
    }

    @Test("RatingsService serves subsequent lookups from cache without refetching")
    func ratingsServiceCachesRemoteResultWithoutRefetching() async throws {
        let cache = try RatingsCacheStore(inMemory: true, ttlSeconds: 3600)
        let mock = MockRemoteFetcher(
            response: RatingPair(
                kinopoisk: RatingScore(value: 8.1, votes: 50_000),
                imdb: RatingScore(value: 8.5, votes: 95_000),
                source: "mock"
            )
        )
        let service = RatingsService(config: RatingsConfig(enabled: true), cache: cache, remoteFetcher: mock)
        let query = RatingQuery(titleId: "123", title: "Сёгун", originalTitle: "Shogun", year: 2024)

        let first = await service.rating(for: query)
        let second = await service.rating(for: query)

        #expect(first?.imdb?.value == 8.5)
        #expect(second?.kinopoisk?.value == 8.1)
        let calls = await mock.fetchCount
        #expect(calls == 1)
    }
}
