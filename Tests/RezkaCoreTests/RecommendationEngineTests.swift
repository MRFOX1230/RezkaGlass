import Foundation
import Testing
@testable import RezkaCore

@Suite("RecommendationEngine — Умные персональные рекомендации")
struct RecommendationEngineTests {

    private func makeItem(id: String, title: String, genres: [String] = ["Фэнтези"], type: ContentType = .anime) -> MediaItem {
        MediaItem(
            id: id,
            title: title,
            originalTitle: nil,
            year: 2024,
            country: "Япония",
            genres: genres,
            contentType: type,
            posterURL: URL(string: "https://example.com/\(id).jpg"),
            pageURL: URL(string: "https://hdrezka.mn/anime/\(id).html")!
        )
    }

    @Test("Отбор якорей исключает низко оценённые (≤ 4) и брошенные тайтлы и не дублирует франшизу")
    func selectSeedsFiltersLowRatedAndDeduplicatesFranchise() {
        let inputs = [
            RecommendationSeedInput(item: makeItem(id: "1", title: "Плохой тайтл"), historyIndex: 0, userScore: 3),
            RecommendationSeedInput(item: makeItem(id: "2", title: "Брошенный сериал"), historyIndex: 1, userScore: nil, isDropped: true),
            RecommendationSeedInput(item: makeItem(id: "3", title: "Монолог фармацевта [ТВ-1]"), historyIndex: 2, userScore: 9),
            RecommendationSeedInput(item: makeItem(id: "4", title: "Монолог фармацевта [ТВ-2]"), historyIndex: 3, userScore: 9),
            RecommendationSeedInput(item: makeItem(id: "5", title: "Локи"), historyIndex: 4, userScore: 8, isPositiveFolder: true),
            RecommendationSeedInput(item: makeItem(id: "6", title: "Клинок рассекающий демонов"), historyIndex: 20, userScore: 10)
        ]

        let seeds = RecommendationEngine.selectSeeds(from: inputs, count: 3)
        let seedIds = Set(seeds.map(\.item.id))

        #expect(!seedIds.contains("1"))
        #expect(!seedIds.contains("2"))
        // Не должны оба сезона «Монолога фармацевта» попасть в 3 якоря одновременно
        #expect(!(seedIds.contains("3") && seedIds.contains("4")))
        #expect(seeds.count == 3)
    }

    @Test("Консенсус между двумя якорями выводит тайтл в топ и помечает причиной")
    func consensusBoostRanksSharedRecommendationFirst() {
        let history = [
            RecommendationSeedInput(item: makeItem(id: "s1", title: "Якорь 1", genres: ["Фэнтези", "Драма"]), historyIndex: 0, userScore: 9),
            RecommendationSeedInput(item: makeItem(id: "s2", title: "Якорь 2", genres: ["Фэнтези", "Приключения"]), historyIndex: 1, userScore: 8)
        ]

        let candidates = [
            // Рекомендован только одним якорем
            RecommendationCandidateInput(
                id: "c1", rezkaId: "101", title: "Одиночный кандидат",
                ratingValue: 7.2, ratingText: "КП 7.2", genres: ["Комедия"], contentType: .anime,
                seedId: "s1", seedTitle: "Якорь 1", seedUserScore: 9, seedWeight: 2.0, sourceBadge: "HDRezka"
            ),
            // Рекомендован СРАЗУ двумя якорями + двумя источниками
            RecommendationCandidateInput(
                id: "c2a", rezkaId: "102", title: "Общий хит",
                ratingValue: 8.5, ratingText: "КП 8.5", genres: ["Фэнтези"], contentType: .anime,
                seedId: "s1", seedTitle: "Якорь 1", seedUserScore: 9, seedWeight: 2.0, sourceBadge: "HDRezka"
            ),
            RecommendationCandidateInput(
                id: "c2b", rezkaId: nil, title: "Общий хит",
                ratingValue: 8.6, ratingText: "★ 8.6", genres: ["Фэнтези"], contentType: .anime,
                seedId: "s2", seedTitle: "Якорь 2", seedUserScore: 8, seedWeight: 1.8, sourceBadge: "AniList"
            )
        ]

        let ranked = RecommendationEngine.rankCandidates(
            candidates: candidates,
            historyInputs: history,
            watchedIds: ["s1", "s2"],
            watchedNormalizedTitles: ["якорь 1", "якорь 2"],
            dismissedKeys: [],
            recentlyShownKeys: [],
            targetCount: 10,
            deterministic: true
        )

        #expect(ranked.count == 2)
        #expect(ranked.first?.title == "Общий хит")
        #expect(ranked.first?.matchCount == 2)
        #expect(ranked.first?.reasonText.contains("2") == true)
        #expect(ranked.first?.sourceBadge == "AniList + HDRezka")
    }

    @Test("Исключает уже просмотренные, дизлайкнутые и понижает недавно показанные")
    func filtersWatchedDismissedAndRotatesRecentlyShown() {
        let history = [
            RecommendationSeedInput(item: makeItem(id: "s1", title: "Якорь"), historyIndex: 0, userScore: 8)
        ]

        let candidates = [
            RecommendationCandidateInput(
                id: "watched", rezkaId: "w1", title: "Уже смотрел",
                ratingValue: 9.0, genres: ["Фэнтези"], contentType: .anime,
                seedId: "s1", seedTitle: "Якорь", seedWeight: 2.0, sourceBadge: "HDRezka"
            ),
            RecommendationCandidateInput(
                id: "dismissed", rezkaId: "d1", title: "Не интересно",
                ratingValue: 9.0, genres: ["Фэнтези"], contentType: .anime,
                seedId: "s1", seedTitle: "Якорь", seedWeight: 2.0, sourceBadge: "HDRezka"
            ),
            RecommendationCandidateInput(
                id: "recent", rezkaId: "r1", title: "Показывали недавно",
                ratingValue: 8.2, genres: ["Фэнтези"], contentType: .anime,
                seedId: "s1", seedTitle: "Якорь", seedWeight: 2.0, sourceBadge: "HDRezka"
            ),
            RecommendationCandidateInput(
                id: "fresh", rezkaId: "f1", title: "Свежая рекомендация",
                ratingValue: 8.0, genres: ["Фэнтези"], contentType: .anime,
                seedId: "s1", seedTitle: "Якорь", seedWeight: 2.0, sourceBadge: "HDRezka"
            )
        ]

        let ranked = RecommendationEngine.rankCandidates(
            candidates: candidates,
            historyInputs: history,
            watchedIds: ["s1", "w1"],
            watchedNormalizedTitles: ["якорь", "уже смотрел"],
            dismissedKeys: [RecommendationEngine.normalizeTitle("Не интересно")],
            recentlyShownKeys: [RecommendationEngine.normalizeTitle("Показывали недавно")],
            targetCount: 10,
            deterministic: true
        )

        #expect(ranked.count == 2)
        #expect(ranked.first?.title == "Свежая рекомендация")
        #expect(ranked.last?.title == "Показывали недавно")
    }

    @Test("Лайкнутый тайтл получает пониженный приоритет и помечается как «Для перепросмотра», а дизлайк скрыт навсегда")
    func likedTitleBecomesRareRewatchAndDislikedIsExcluded() {
        let history = [
            RecommendationSeedInput(item: makeItem(id: "s1", title: "Якорь"), historyIndex: 0, userScore: 8)
        ]

        let candidates = [
            RecommendationCandidateInput(
                id: "liked1", rezkaId: "l1", title: "Любимое аниме",
                ratingValue: 9.0, genres: ["Фэнтези"], contentType: .anime,
                seedId: "s1", seedTitle: "Якорь", seedWeight: 2.0, sourceBadge: "HDRezka"
            ),
            RecommendationCandidateInput(
                id: "fresh1", rezkaId: "f1", title: "Новый кандидат",
                ratingValue: 8.0, genres: ["Фэнтези"], contentType: .anime,
                seedId: "s1", seedTitle: "Якорь", seedWeight: 2.0, sourceBadge: "HDRezka"
            ),
            RecommendationCandidateInput(
                id: "disliked1", rezkaId: "d1", title: "Не понравилось",
                ratingValue: 9.5, genres: ["Фэнтези"], contentType: .anime,
                seedId: "s1", seedTitle: "Якорь", seedWeight: 2.0, sourceBadge: "HDRezka"
            )
        ]

        let ranked = RecommendationEngine.rankCandidates(
            candidates: candidates,
            historyInputs: history,
            watchedIds: ["s1", "l1"],
            watchedNormalizedTitles: ["якорь", "любимое аниме"],
            dismissedKeys: [RecommendationEngine.normalizeTitle("Не понравилось")],
            likedKeys: [RecommendationEngine.normalizeTitle("Любимое аниме")],
            recentlyShownKeys: [],
            targetCount: 10,
            deterministic: true
        )

        #expect(ranked.count == 2)
        #expect(ranked.first?.title == "Новый кандидат")
        #expect(ranked.last?.title == "Любимое аниме")
        #expect(ranked.last?.reasonText.contains("перепросмотра") == true)
    }

    @Test("Слоты «Открытие» добавляют свежие тайтлы из непривычных жанров, расширяя кругозор")
    func discoverySlotsSurfaceNovelGenres() {
        let history = [
            RecommendationSeedInput(item: makeItem(id: "s1", title: "Аниме 1", genres: ["Фэнтези"], type: .anime), historyIndex: 0, userScore: 9)
        ]

        let candidates = (1...5).map { i in
            RecommendationCandidateInput(
                id: "c\(i)", rezkaId: "c\(i)", title: "Похожее аниме \(i)",
                ratingValue: 8.0, genres: ["Фэнтези"], contentType: .anime,
                seedId: "s1", seedTitle: "Аниме 1", seedWeight: 2.0, sourceBadge: "HDRezka"
            )
        }

        let discoveryPool = [
            makeItem(id: "d1", title: "Детективный триллер", genres: ["Триллер"], type: .movie),
            makeItem(id: "d2", title: "Фантастическая драма", genres: ["Фантастика"], type: .series)
        ]

        let ranked = RecommendationEngine.rankCandidates(
            candidates: candidates,
            historyInputs: history,
            watchedIds: ["s1"],
            watchedNormalizedTitles: ["аниме 1"],
            dismissedKeys: [],
            recentlyShownKeys: [],
            discoveryPool: discoveryPool,
            discoveryProbabilityPerSlot: 1.0,
            targetCount: 6,
            deterministic: true
        )

        let discoveries = ranked.filter { $0.sourceBadge == "Открытие" }
        #expect(discoveries.count == 2)
        #expect(discoveries.allSatisfy { $0.reasonText.hasPrefix("Новое для вас") })
    }

    @Test("IMDb suggestion парсер выбирает точный tt-идентификатор по названию и году, игнорируя видеоигры")
    func imdbSuggestionResolvesExactTitleAndYear() {
        let json = """
        {
          "d": [
            { "id": "tt9999999", "l": "Loki", "qid": "videoGame", "y": 2021 },
            { "id": "tt0000111", "l": "Loki Documentary", "qid": "movie", "y": 2015 },
            { "id": "tt9140554", "l": "Loki", "qid": "tvSeries", "y": 2021 }
          ]
        }
        """
        let queries = IMDbRecommendationsService.extractCleanQueries(
            title: "Локи [ТВ-1] (2021)",
            originalTitle: "Loki / Loki Series"
        )
        #expect(queries.first == "Loki")
        let matched = IMDbRecommendationsService.parseSuggestionIMDbID(
            from: Data(json.utf8),
            targetTitles: queries,
            year: 2021
        )
        #expect(matched == "tt9140554")
    }

    @Test("YouTube-style v2: байесовский рейтинг + исключение сиквелов просмотренной франшизы + MMR")
    func bayesianQualityAndFranchiseDeduplication() {
        let history = [
            RecommendationSeedInput(
                item: makeItem(id: "s1", title: "Mushoku Tensei: Jobless Reincarnation", genres: ["Фэнтези", "Приключения"], type: .anime),
                historyIndex: 0,
                userScore: 10,
                episodesWatchedHint: 24
            )
        ]

        let candidates = [
            // Сиквел уже просмотренной франшизы — должен быть отфильтрован!
            RecommendationCandidateInput(
                id: "seq", title: "Mushoku Tensei: Jobless Reincarnation Season 2 Part 2",
                year: 2024, ratingValue: 8.6, genres: ["Фэнтези"], voteCount: 120_000,
                contentType: .anime, seedId: "s1", seedTitle: "Mushoku Tensei", seedWeight: 3.0, sourceBadge: "AniList"
            ),
            // Проверенный хит с 200k голосов и 8.4
            RecommendationCandidateInput(
                id: "hit", title: "Frieren: Beyond Journey's End",
                year: 2023, ratingValue: 8.4, genres: ["Фэнтези", "Приключения"], voteCount: 200_000, recommendationVotes: 180,
                contentType: .anime, seedId: "s1", seedTitle: "Mushoku Tensei", seedWeight: 3.0, sourceBadge: "IMDb"
            ),
            // Малоизвестный проходняк с низким рейтингом 5.8
            RecommendationCandidateInput(
                id: "weak", title: "Random Weak Isekai",
                year: 2023, ratingValue: 5.8, genres: ["Фэнтези"], voteCount: 500,
                contentType: .anime, seedId: "s1", seedTitle: "Mushoku Tensei", seedWeight: 3.0, sourceBadge: "AniList"
            )
        ]

        let ranked = RecommendationEngine.rankCandidates(
            candidates: candidates,
            historyInputs: history,
            watchedIds: ["s1"],
            watchedNormalizedTitles: [RecommendationEngine.normalizeTitle("Mushoku Tensei: Jobless Reincarnation")],
            dismissedKeys: [],
            recentlyShownKeys: [],
            targetCount: 10,
            deterministic: true
        )

        #expect(!ranked.contains(where: { $0.title.contains("Mushoku Tensei") }))
        #expect(ranked.first?.title == "Frieren: Beyond Journey's End")
    }
}
