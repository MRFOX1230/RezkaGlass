import Foundation

public enum ContentType: String, Codable, CaseIterable, Sendable {
    case movie = "films"
    case series = "series"
    case cartoon = "cartoons"
    case anime = "animation"

    public var displayName: String {
        switch self {
        case .movie: return "Фильмы"
        case .series: return "Сериалы"
        case .cartoon: return "Мультфильмы"
        case .anime: return "Аниме"
        }
    }

    public var isEpisodic: Bool {
        self == .series || self == .anime
    }

    public static func from(urlPath: String, categoryText: String? = nil) -> ContentType {
        let lower = (urlPath + " " + (categoryText ?? "")).lowercased()
        if lower.contains("/animation/") || lower.contains("аниме") || lower.contains("anime") {
            return .anime
        }
        if lower.contains("/cartoons/") || lower.contains("мульт") {
            return .cartoon
        }
        if lower.contains("/series/") || lower.contains("сериал") {
            return .series
        }
        return .movie
    }
}

public enum StreamQuality: String, Codable, CaseIterable, Identifiable, Comparable, Sendable {
    case auto = "Авто"
    case q2160pUltra = "4K Ultra"
    case q2160p = "4K"
    case q1440p = "2K"
    case q1080pUltra = "1080p Ultra"
    case q1080p = "1080p"
    case q720p = "720p"
    case q480p = "480p"
    case q360p = "360p"

    public var id: String { rawValue }

    public var isPremiumTier: Bool {
        switch self {
        case .q2160pUltra, .q2160p, .q1440p, .q1080pUltra:
            return true
        default:
            return false
        }
    }

    public var rank: Int {
        switch self {
        case .auto: return 100
        case .q2160pUltra: return 8
        case .q2160p: return 7
        case .q1440p: return 6
        case .q1080pUltra: return 5
        case .q1080p: return 4
        case .q720p: return 3
        case .q480p: return 2
        case .q360p: return 1
        }
    }

    public static func < (lhs: StreamQuality, rhs: StreamQuality) -> Bool {
        lhs.rank < rhs.rank
    }

    public static func parse(_ label: String) -> StreamQuality {
        let strippedHTML = label.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
        let cleaned = strippedHTML
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        if (cleaned.contains("2160") || cleaned.contains("4k") || cleaned.contains("uhd")) && cleaned.contains("ultra") {
            return .q2160pUltra
        }
        if cleaned.contains("2160") || cleaned.contains("4k") || cleaned.contains("uhd") {
            return .q2160p
        }
        if cleaned.contains("1440") || cleaned.contains("2k") || cleaned.contains("qhd") {
            return .q1440p
        }
        if cleaned.contains("1080") && cleaned.contains("ultra") {
            return .q1080pUltra
        }
        if cleaned.contains("1080") { return .q1080p }
        if cleaned.contains("720") { return .q720p }
        if cleaned.contains("480") { return .q480p }
        if cleaned.contains("360") { return .q360p }
        return .auto
    }
}

public struct DubbingTrack: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let isPremium: Bool
    public let isOriginal: Bool
    public let isCamrip: Bool
    public let isAds: Bool
    public let isDirector: Bool

    public init(
        id: String,
        name: String,
        isPremium: Bool = false,
        isOriginal: Bool = false,
        isCamrip: Bool = false,
        isAds: Bool = false,
        isDirector: Bool = false
    ) {
        self.id = id
        self.name = name
        self.isPremium = isPremium
        self.isOriginal = isOriginal
        self.isCamrip = isCamrip
        self.isAds = isAds
        self.isDirector = isDirector
    }
}

public struct SubtitleTrack: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let language: String
    public let url: URL

    public init(id: String? = nil, language: String, url: URL) {
        self.id = id ?? "\(language)-\(url.absoluteString)"
        self.language = language
        self.url = url
    }
}

public struct SkipSegment: Identifiable, Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case intro
        case credits

        public var buttonTitle: String {
            switch self {
            case .intro: return "Пропустить заставку"
            case .credits: return "Пропустить титры"
            }
        }
    }

    public var id: String { "\(kind.rawValue)-\(Int(startSeconds))-\(Int(endSeconds))" }
    public let kind: Kind
    public let startSeconds: Double
    public let endSeconds: Double

    public init(kind: Kind, startSeconds: Double, endSeconds: Double) {
        self.kind = kind
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
    }

    public func contains(_ time: Double) -> Bool {
        time >= startSeconds && time < endSeconds - 1.0
    }
}

public struct StreamSource: Codable, Hashable, Sendable {
    public let quality: StreamQuality
    public let hlsURLs: [URL]
    public let mp4URLs: [URL]

    public var hlsURL: URL? { hlsURLs.first }
    public var mp4URL: URL? { mp4URLs.first }

    /// All candidate CDN URLs for this exact quality (MP4 progressive mirrors first, then HLS mirrors).
    public var allCandidateURLs: [URL] {
        var seen = Set<URL>()
        var result: [URL] = []
        for url in mp4URLs + hlsURLs where !seen.contains(url) {
            seen.insert(url)
            result.append(url)
        }
        return result
    }

    public var preferredURL: URL? {
        allCandidateURLs.first
    }

    public func preferredURL(preferringHost preferredHost: String?, avoiding failedURLs: Set<URL> = []) -> URL? {
        let available = allCandidateURLs.filter { !failedURLs.contains($0) }
        if let preferredHost, !preferredHost.isEmpty {
            // Prefer MP4 on the known-healthy CDN host first, then HLS on that host
            if let mp4Match = mp4URLs.first(where: { !failedURLs.contains($0) && $0.host?.lowercased() == preferredHost.lowercased() }) {
                return mp4Match
            }
            if let anyMatch = available.first(where: { $0.host?.lowercased() == preferredHost.lowercased() }) {
                return anyMatch
            }
        }
        return available.first ?? allCandidateURLs.first
    }

    public init(quality: StreamQuality, hlsURLs: [URL], mp4URLs: [URL]) {
        self.quality = quality
        self.hlsURLs = hlsURLs
        self.mp4URLs = mp4URLs
    }

    public init(quality: StreamQuality, hlsURL: URL?, mp4URL: URL?) {
        self.quality = quality
        self.hlsURLs = hlsURL.map { [$0] } ?? []
        self.mp4URLs = mp4URL.map { [$0] } ?? []
    }
}

public struct StreamBundle: Codable, Hashable, Sendable {
    public let sources: [StreamSource]
    public let subtitles: [SubtitleTrack]
    public let defaultSubtitleLanguage: String?
    public let skipSegments: [SkipSegment]

    public init(
        sources: [StreamSource],
        subtitles: [SubtitleTrack] = [],
        defaultSubtitleLanguage: String? = nil,
        skipSegments: [SkipSegment] = []
    ) {
        // Deduplicate by quality while keeping valid URLs sorted highest-to-lowest
        var seen = Set<StreamQuality>()
        var uniqueSources: [StreamSource] = []
        for src in sources.sorted(by: { $0.quality > $1.quality }) where src.preferredURL != nil && src.quality != .auto {
            if !seen.contains(src.quality) {
                seen.insert(src.quality)
                uniqueSources.append(src)
            }
        }
        self.sources = uniqueSources
        self.subtitles = subtitles
        self.defaultSubtitleLanguage = defaultSubtitleLanguage
        self.skipSegments = skipSegments
    }

    /// Returns only `.auto` plus the real qualities actually present in this stream payload
    /// (e.g. never offers `4K` when the real maximum is `1080p Ultra`).
    public var availableQualities: [StreamQuality] {
        guard !sources.isEmpty else { return [.auto] }
        return [.auto] + sources.map(\.quality)
    }

    /// Maximum real resolution available in this stream bundle.
    public var maxAvailableQuality: StreamQuality? {
        sources.first?.quality
    }

    /// Clamps a requested quality to an actually available quality in this bundle.
    public func effectiveQuality(for preferred: StreamQuality) -> StreamQuality {
        if preferred == .auto {
            return .auto
        }
        return resolveSource(for: preferred)?.quality ?? .auto
    }

    public func resolveSource(for preferred: StreamQuality) -> StreamSource? {
        if preferred == .auto {
            return sources.first(where: { $0.preferredURL != nil })
        }
        if let exact = sources.first(where: { $0.quality == preferred && $0.preferredURL != nil }) {
            return exact
        }
        if let lower = sources.first(where: { $0.quality < preferred && $0.preferredURL != nil }) {
            return lower
        }
        return sources.first(where: { $0.preferredURL != nil })
    }

    public func resolveURL(
        for preferred: StreamQuality,
        preferringHost preferredHost: String? = nil,
        avoiding failedURLs: Set<URL> = []
    ) -> (StreamQuality, URL)? {
        guard let source = resolveSource(for: preferred),
              let url = source.preferredURL(preferringHost: preferredHost, avoiding: failedURLs) else {
            return nil
        }
        return (source.quality, url)
    }

    /// Returns the next backup CDN mirror URL for the **exact same quality** (e.g. `stream.voidboost.one`
    /// when `voidviral.org` resets TLS), NEVER silently downgrading `1080p Ultra` / `4K` to `720p`!
    public func fallbackURL(
        for preferred: StreamQuality,
        preferringHost preferredHost: String? = nil,
        avoiding failedURLs: Set<URL>
    ) -> URL? {
        guard let source = resolveSource(for: preferred) else { return nil }
        let remaining = source.allCandidateURLs.filter { !failedURLs.contains($0) }
        if let preferredHost,
           let hostMatch = remaining.first(where: { $0.host?.lowercased() == preferredHost.lowercased() }) {
            return hostMatch
        }
        return remaining.first
    }

    public func fallbackURL(for preferred: StreamQuality, after failedURL: URL) -> URL? {
        fallbackURL(for: preferred, preferringHost: nil, avoiding: [failedURL])
    }
}

public struct EpisodeInfo: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "s\(season)e\(episode)" }
    public let season: Int
    public let episode: Int
    public let title: String

    public init(season: Int, episode: Int, title: String? = nil) {
        self.season = season
        self.episode = episode
        self.title = title ?? "Серия \(episode)"
    }
}

public struct SeasonInfo: Identifiable, Codable, Hashable, Sendable {
    public var id: Int { number }
    public let number: Int
    public let episodes: [EpisodeInfo]

    public init(number: Int, episodes: [EpisodeInfo]) {
        self.number = number
        self.episodes = episodes
    }
}

/// Строка таблицы графика выхода серий на странице сериала.
public struct ReleasedEpisodeRow: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "row-s\(season)e\(episode)" }
    public let season: Int
    public let episode: Int
    public let title: String
    public let originalTitle: String?
    public let releaseDateText: String
    public let isReleased: Bool
    public let scheduleWatchId: String?
    public var isWatchedOnServer: Bool

    public init(
        season: Int,
        episode: Int,
        title: String,
        originalTitle: String? = nil,
        releaseDateText: String = "",
        isReleased: Bool = true,
        scheduleWatchId: String? = nil,
        isWatchedOnServer: Bool = false
    ) {
        self.season = season
        self.episode = episode
        self.title = title
        self.originalTitle = originalTitle
        self.releaseDateText = releaseDateText
        self.isReleased = isReleased
        self.scheduleWatchId = scheduleWatchId
        self.isWatchedOnServer = isWatchedOnServer
    }
}

/// Запись истории просмотров с серверов HDRezka (`/continue/` — блок `b-videosaves`).
public struct ServerWatchHistoryEntry: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let item: MediaItem
    public let watchedInfo: String
    public let dubbingName: String?
    public let watchDateText: String
    public let season: Int?
    public let episode: Int?
    public let removeSaveId: String?
    public let newEpisodesCount: Int
    public let newEpisodesText: String?

    public init(
        id: String,
        item: MediaItem,
        watchedInfo: String,
        dubbingName: String? = nil,
        watchDateText: String = "",
        season: Int? = nil,
        episode: Int? = nil,
        removeSaveId: String? = nil,
        newEpisodesCount: Int = 0,
        newEpisodesText: String? = nil
    ) {
        self.id = id
        self.item = item
        self.watchedInfo = watchedInfo
        self.dubbingName = dubbingName
        self.watchDateText = watchDateText
        self.season = season
        self.episode = episode
        self.removeSaveId = removeSaveId
        self.newEpisodesCount = newEpisodesCount
        self.newEpisodesText = newEpisodesText
    }
}

/// Сегмент текста отзыва (обычный текст либо скрытый спойлер `.text_spoiler`).
public struct ReviewTextPart: Codable, Hashable, Sendable {
    public let text: String
    public let isSpoiler: Bool

    public init(text: String, isSpoiler: Bool = false) {
        self.text = text
        self.isSpoiler = isSpoiler
    }
}

/// Отзыв / комментарий зрителя на странице тайтла (с поддержкой спойлеров, лайков и вложенности).
public struct TitleReview: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let author: String
    public let dateText: String
    public let text: String
    public let parts: [ReviewTextPart]
    public var likesCount: Int
    public var isLiked: Bool
    public let canLike: Bool
    public let depth: Int
    public let summary: String?
    public let scoreText: String?

    public var hasSpoiler: Bool {
        parts.contains(where: \.isSpoiler)
    }

    public init(
        id: String,
        author: String,
        dateText: String,
        text: String,
        parts: [ReviewTextPart]? = nil,
        likesCount: Int = 0,
        isLiked: Bool = false,
        canLike: Bool = false,
        depth: Int = 0,
        summary: String? = nil,
        scoreText: String? = nil
    ) {
        self.id = id
        self.author = author
        self.dateText = dateText
        self.text = text
        self.parts = parts ?? [ReviewTextPart(text: text, isSpoiler: false)]
        self.likesCount = likesCount
        self.isLiked = isLiked
        self.canLike = canLike
        self.depth = depth
        self.summary = summary
        self.scoreText = scoreText
    }
}

/// Папка закладок пользователя на HDRezka (`/favorites/` — «Смотрю», «Буду смотреть», «Просмотрено» и др.).
public struct BookmarkFolder: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var count: Int?

    public init(id: String, name: String, count: Int? = nil) {
        self.id = id
        self.name = name
        self.count = count
    }
}

/// 10-звёздочный пользовательский рейтинг самого сайта HDRezka (`.b-post__rating`).
public struct SiteRatingInfo: Codable, Hashable, Sendable {
    public var value: Double
    public var votes: Int
    public var canVote: Bool

    public init(value: Double, votes: Int, canVote: Bool = false) {
        self.value = value
        self.votes = votes
        self.canVote = canVote
    }
}

/// Строка популярности озвучки из подсказки «Не можешь выбрать озвучку?» (`.b-rgstats__help`).
public struct DubPopularityEntry: Identifiable, Codable, Hashable, Sendable {
    public var id: String { name }
    public let name: String
    public let percent: Double

    public init(name: String, percent: Double) {
        self.name = name
        self.percent = percent
    }
}

/// Таблица популярности озвучек у зрителей HDRezka.
public struct DubPopularityInfo: Codable, Hashable, Sendable {
    public let title: String
    public let entries: [DubPopularityEntry]
    public let note: String

    public init(title: String = "Популярность озвучек", entries: [DubPopularityEntry], note: String = "") {
        self.title = title
        self.entries = entries
        self.note = note
    }
}

/// Часть франшизы в таблице «Все части франшизы» (`.b-post__partcontent_item`).
public struct FranchisePart: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let number: String
    public let title: String
    public let year: String
    public let rating: String?
    public let pageURL: URL?
    public let isCurrent: Bool

    public init(
        id: String? = nil,
        number: String,
        title: String,
        year: String,
        rating: String? = nil,
        pageURL: URL? = nil,
        isCurrent: Bool = false
    ) {
        self.id = id ?? "\(number)-\(title)-\(year)"
        self.number = number
        self.title = title
        self.year = year
        self.rating = rating
        self.pageURL = pageURL
        self.isCurrent = isCurrent
    }
}

/// Все части франшизы тайтла.
public struct FranchiseInfo: Codable, Hashable, Sendable {
    public let title: String
    public let parts: [FranchisePart]

    public init(title: String = "Все части франшизы", parts: [FranchisePart]) {
        self.title = title
        self.parts = parts
    }
}

/// Участие тайтла в топах сайта («Входит в списки: Лучшие фильмы 2024 (3 место)»).
public struct RankedListBadge: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(title)-\(place ?? 0)" }
    public let title: String
    public let place: Int?

    public init(title: String, place: Int? = nil) {
        self.title = title
        self.place = place
    }
}

/// Быстрая карточка предпросмотра тайтла (`engine/ajax/quick_content.php`).
public struct QuickPreviewInfo: Codable, Hashable, Sendable {
    public let title: String
    public let ratingText: String?
    public let description: String
    public let genres: [String]
    public let kpScore: String?
    public let imdbScore: String?

    public init(
        title: String,
        ratingText: String? = nil,
        description: String,
        genres: [String] = [],
        kpScore: String? = nil,
        imdbScore: String? = nil
    ) {
        self.title = title
        self.ratingText = ratingText
        self.description = description
        self.genres = genres
        self.kpScore = kpScore
        self.imdbScore = imdbScore
    }
}

/// Рекомендация с сайта IMDb («More like this»), открываемая через поиск на HDRezka.
public struct IMDbRecommendation: Identifiable, Codable, Hashable, Sendable {
    public let id: String          // e.g. "tt14115938" или "al-154587"
    public let title: String
    public let originalTitle: String?
    public let year: Int?
    public let rating: Double?
    public let posterURL: URL?
    public let voteCount: Int?
    public let recommendationVotes: Int?
    public let genres: [String]
    public let tags: [String]
    public let contentTypeHint: ContentType?

    public init(
        id: String,
        title: String,
        originalTitle: String? = nil,
        year: Int? = nil,
        rating: Double? = nil,
        posterURL: URL? = nil,
        voteCount: Int? = nil,
        recommendationVotes: Int? = nil,
        genres: [String] = [],
        tags: [String] = [],
        contentTypeHint: ContentType? = nil
    ) {
        self.id = id
        self.title = title
        self.originalTitle = originalTitle
        self.year = year
        self.rating = rating
        self.posterURL = posterURL
        self.voteCount = voteCount
        self.recommendationVotes = recommendationVotes
        self.genres = genres
        self.tags = tags
        self.contentTypeHint = contentTypeHint
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, originalTitle, year, rating, posterURL
        case voteCount, recommendationVotes, genres, tags, contentTypeHint
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.title = try c.decode(String.self, forKey: .title)
        self.originalTitle = try c.decodeIfPresent(String.self, forKey: .originalTitle)
        self.year = try c.decodeIfPresent(Int.self, forKey: .year)
        self.rating = try c.decodeIfPresent(Double.self, forKey: .rating)
        self.posterURL = try c.decodeIfPresent(URL.self, forKey: .posterURL)
        self.voteCount = try c.decodeIfPresent(Int.self, forKey: .voteCount)
        self.recommendationVotes = try c.decodeIfPresent(Int.self, forKey: .recommendationVotes)
        self.genres = (try? c.decode([String].self, forKey: .genres)) ?? []
        self.tags = (try? c.decode([String].self, forKey: .tags)) ?? []
        self.contentTypeHint = try? c.decodeIfPresent(ContentType.self, forKey: .contentTypeHint)
    }
}

public struct MediaItem: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let originalTitle: String?
    public let year: Int?
    public let country: String?
    public let genres: [String]
    public let contentType: ContentType
    public let posterURL: URL?
    public let pageURL: URL
    public let statusBadge: String?
    public let embeddedRatings: RatingPair?

    public init(
        id: String,
        title: String,
        originalTitle: String? = nil,
        year: Int? = nil,
        country: String? = nil,
        genres: [String] = [],
        contentType: ContentType = .movie,
        posterURL: URL? = nil,
        pageURL: URL,
        statusBadge: String? = nil,
        embeddedRatings: RatingPair? = nil
    ) {
        self.id = id
        self.title = title
        self.originalTitle = originalTitle
        self.year = year
        self.country = country
        self.genres = genres
        self.contentType = contentType
        self.posterURL = posterURL
        self.pageURL = pageURL
        self.statusBadge = statusBadge
        self.embeddedRatings = embeddedRatings
    }
}

/// Кликабельная персона (актёр / режиссёр) со страницы тайтла HDRezka.
public struct PersonCredit: Identifiable, Codable, Hashable, Sendable {
    public enum Role: String, Codable, Hashable, Sendable {
        case director = "Режиссёр"
        case actor = "Актёр"
    }

    public let id: String
    public let name: String
    public let role: Role
    public let pageURL: URL
    public let photoURL: URL?

    public init(id: String, name: String, role: Role, pageURL: URL, photoURL: URL? = nil) {
        self.id = id
        self.name = name
        self.role = role
        self.pageURL = pageURL
        self.photoURL = photoURL
    }
}

/// Профиль актёра / режиссёра со страницы `/person/...` HDRezka вместе со списком его тайтлов.
public struct PersonProfile: Hashable, Sendable {
    public let name: String
    public let originalName: String?
    public let photoURL: URL?
    public let careerText: String?
    public let birthDateText: String?
    public let pageURL: URL
    public let filmography: [MediaItem]

    public init(
        name: String,
        originalName: String? = nil,
        photoURL: URL? = nil,
        careerText: String? = nil,
        birthDateText: String? = nil,
        pageURL: URL,
        filmography: [MediaItem] = []
    ) {
        self.name = name
        self.originalName = originalName
        self.photoURL = photoURL
        self.careerText = careerText
        self.birthDateText = birthDateText
        self.pageURL = pageURL
        self.filmography = filmography
    }
}

public struct MediaDetail: Codable, Hashable, Sendable {
    public let item: MediaItem
    public let description: String
    public let releaseDateText: String?
    public let durationText: String?
    public let qualityBadge: String?
    public let ageRating: String?
    public let statusText: String?
    public let slogan: String?
    public let director: String?
    public let cast: [String]
    public let persons: [PersonCredit]
    public let dubbings: [DubbingTrack]
    public let activeDubbingId: String?
    public let isSeriesPlayer: Bool
    public let favsToken: String?
    public var seasons: [SeasonInfo]
    public var releasedEpisodes: [ReleasedEpisodeRow]
    public let recommendations: [MediaItem]
    public var reviews: [TitleReview]
    public var isBookmarked: Bool
    public let initialStream: StreamBundle?
    public let initialStreamSeason: Int?
    public let initialStreamEpisode: Int?
    public var siteRating: SiteRatingInfo?
    public let dubPopularity: DubPopularityInfo?
    public let franchise: FranchiseInfo?
    public let rankedLists: [RankedListBadge]
    public let collectionNames: [String]
    public let hasTrailer: Bool
    public var bookmarkFolders: [BookmarkFolder]
    public var bookmarkedFolderIds: Set<String>
    public let commentsTotalCount: Int
    public let isPremiumAccountDetected: Bool
    public let imdbId: String?
    public let kinopoiskId: Int?
    /// Точные slug-идентификаторы жанров со страницы HDRezka (ключ: название жанра в нижнем регистре, значение: slug из URL, напр. `"comedy"`).
    public let genreSlugs: [String: String]?

    public init(
        item: MediaItem,
        description: String,
        releaseDateText: String? = nil,
        durationText: String? = nil,
        qualityBadge: String? = nil,
        ageRating: String? = nil,
        statusText: String? = nil,
        slogan: String? = nil,
        director: String? = nil,
        cast: [String] = [],
        persons: [PersonCredit] = [],
        dubbings: [DubbingTrack] = [],
        activeDubbingId: String? = nil,
        isSeriesPlayer: Bool? = nil,
        favsToken: String? = nil,
        seasons: [SeasonInfo] = [],
        releasedEpisodes: [ReleasedEpisodeRow] = [],
        recommendations: [MediaItem] = [],
        reviews: [TitleReview] = [],
        isBookmarked: Bool = false,
        initialStream: StreamBundle? = nil,
        initialStreamSeason: Int? = nil,
        initialStreamEpisode: Int? = nil,
        siteRating: SiteRatingInfo? = nil,
        dubPopularity: DubPopularityInfo? = nil,
        franchise: FranchiseInfo? = nil,
        rankedLists: [RankedListBadge] = [],
        collectionNames: [String] = [],
        hasTrailer: Bool = false,
        bookmarkFolders: [BookmarkFolder] = [],
        bookmarkedFolderIds: Set<String> = [],
        commentsTotalCount: Int? = nil,
        isPremiumAccountDetected: Bool = false,
        imdbId: String? = nil,
        kinopoiskId: Int? = nil,
        genreSlugs: [String: String]? = nil
    ) {
        self.item = item
        self.description = description
        self.releaseDateText = releaseDateText
        self.durationText = durationText
        self.qualityBadge = qualityBadge
        self.ageRating = ageRating
        self.statusText = statusText
        self.slogan = slogan
        self.director = director
        self.cast = cast
        self.persons = persons
        self.dubbings = dubbings
        self.activeDubbingId = activeDubbingId ?? dubbings.first?.id
        self.isSeriesPlayer = isSeriesPlayer ?? (!seasons.isEmpty || item.contentType.isEpisodic)
        self.favsToken = favsToken
        self.seasons = seasons
        self.releasedEpisodes = releasedEpisodes
        self.recommendations = recommendations
        self.reviews = reviews
        self.isBookmarked = isBookmarked || !bookmarkedFolderIds.isEmpty
        self.initialStream = initialStream
        self.initialStreamSeason = initialStreamSeason
        self.initialStreamEpisode = initialStreamEpisode
        self.siteRating = siteRating
        self.dubPopularity = dubPopularity
        self.franchise = franchise
        self.rankedLists = rankedLists
        self.collectionNames = collectionNames
        self.hasTrailer = hasTrailer
        self.bookmarkFolders = bookmarkFolders
        self.bookmarkedFolderIds = bookmarkedFolderIds
        self.commentsTotalCount = commentsTotalCount ?? reviews.count
        self.isPremiumAccountDetected = isPremiumAccountDetected
        self.imdbId = imdbId
        self.kinopoiskId = kinopoiskId
        self.genreSlugs = genreSlugs
    }

    /// На странице тайтла на зеркале вообще нет плеера: нет ни озвучек, ни активного переводчика,
    /// ни встроенного потока, ни сезонов/вышедших серий.
    public var hasNoOnlineVideo: Bool {
        initialStream == nil
            && dubbings.isEmpty
            && activeDubbingId == nil
            && seasons.isEmpty
            && releasedEpisodes.isEmpty
    }

    /// Тайтл ещё не вышел в прокат/эфир: зеркало держит страницу-анонс без плеера и потоков.
    /// Такое состояние показываем пользователю спокойной карточкой «релиз ещё не состоялся», а не ошибкой загрузки.
    public var isUnreleased: Bool {
        // Если на странице уже есть озвучки, сезоны или встроенный поток — тайтл точно доступен к просмотру.
        guard hasNoOnlineVideo else { return false }

        let markers = [
            "анонс",
            "скоро",
            "ожидается",
            "ожидание",
            "не вышел",
            "ещё не",
            "еще не",
            "выйдет",
            "появится",
            "состоится премьера",
            "tba",
            "to be announced"
        ]
        let texts = [statusText, releaseDateText, item.statusBadge].compactMap { $0?.lowercased() }
        if texts.contains(where: { text in markers.contains { text.contains($0) } }) {
            return true
        }
        // На страницах-анонсах HDRezka часто вообще нет текста статуса и даты выхода,
        // а год релиза — текущий, будущий или конец прошлого года (релиз ещё не добрался до онлайн-проката).
        let currentYear = Calendar.current.component(.year, from: Date())
        if let year = item.year {
            return year >= currentYear - 1
        }
        return true
    }

    public func nextEpisode(afterSeason season: Int, episode: Int) -> EpisodeInfo? {
        guard let seasonIndex = seasons.firstIndex(where: { $0.number == season }) else {
            return nil
        }
        let currentSeason = seasons[seasonIndex]
        if let epIndex = currentSeason.episodes.firstIndex(where: { $0.episode == episode }),
           epIndex + 1 < currentSeason.episodes.count {
            return currentSeason.episodes[epIndex + 1]
        }
        if seasonIndex + 1 < seasons.count {
            return seasons[seasonIndex + 1].episodes.first
        }
        return nil
    }

    public func previousEpisode(beforeSeason season: Int, episode: Int) -> EpisodeInfo? {
        guard let seasonIndex = seasons.firstIndex(where: { $0.number == season }) else {
            return nil
        }
        let currentSeason = seasons[seasonIndex]
        if let epIndex = currentSeason.episodes.firstIndex(where: { $0.episode == episode }),
           epIndex > 0 {
            return currentSeason.episodes[epIndex - 1]
        }
        if seasonIndex > 0 {
            return seasons[seasonIndex - 1].episodes.last
        }
        return nil
    }

    /// Возвращает осмысленное название серии, если оно задано в расписании или списке серий
    /// (игнорируя шаблонные «Серия N» / «Episode N»).
    public func episodeDisplayName(season: Int, episode: Int) -> String? {
        let genericRu = "серия \(episode)"
        let genericEn = "episode \(episode)"
        func meaningful(_ raw: String?) -> String? {
            guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty else {
                return nil
            }
            let lower = trimmed.lowercased()
            if lower == genericRu || lower == genericEn {
                return nil
            }
            return trimmed
        }

        if let row = releasedEpisodes.first(where: { $0.season == season && $0.episode == episode }) {
            if let ru = meaningful(row.title) { return ru }
            if let orig = meaningful(row.originalTitle) { return orig }
        }
        if let ep = seasons.first(where: { $0.number == season })?.episodes.first(where: { $0.episode == episode }),
           let title = meaningful(ep.title) {
            return title
        }
        return nil
    }
}

public struct CatalogFilter: Hashable, Sendable {
    public var contentType: ContentType?
    public var genre: String?
    public var year: Int?
    public var country: String?
    public var sort: CatalogSort
    public var page: Int

    public init(
        contentType: ContentType? = nil,
        genre: String? = nil,
        year: Int? = nil,
        country: String? = nil,
        sort: CatalogSort = .popular,
        page: Int = 1
    ) {
        self.contentType = contentType
        self.genre = genre
        self.year = year
        self.country = country
        self.sort = sort
        self.page = page
    }
}

public enum CatalogSort: String, Codable, CaseIterable, Identifiable, Sendable {
    case popular = "popular"
    case watching = "watching"
    case last = "last"
    case soon = "soon"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .popular: return "Популярное"
        case .watching: return "Сейчас смотрят"
        case .last: return "Новинки"
        case .soon: return "Анонсы"
        }
    }
}

public struct GenreOption: Identifiable, Hashable, Sendable {
    public var id: String { slug }
    public let slug: String
    public let title: String

    public init(slug: String, title: String) {
        self.slug = slug
        self.title = title
    }

    public static let filmGenres: [GenreOption] = [
        GenreOption(slug: "", title: "Все жанры"),
        GenreOption(slug: "action", title: "Боевики"),
        GenreOption(slug: "comedy", title: "Комедии"),
        GenreOption(slug: "drama", title: "Драмы"),
        GenreOption(slug: "fiction", title: "Фантастика"),
        GenreOption(slug: "fantasy", title: "Фэнтези"),
        GenreOption(slug: "thriller", title: "Триллеры"),
        GenreOption(slug: "adventures", title: "Приключения"),
        GenreOption(slug: "detective", title: "Детективы"),
        GenreOption(slug: "horror", title: "Ужасы"),
        GenreOption(slug: "melodrama", title: "Мелодрамы"),
        GenreOption(slug: "crime", title: "Криминал"),
        GenreOption(slug: "family", title: "Семейные"),
        GenreOption(slug: "military", title: "Военные"),
        GenreOption(slug: "historical", title: "Исторические"),
        GenreOption(slug: "biographical", title: "Биографические"),
        GenreOption(slug: "sport", title: "Спортивные"),
        GenreOption(slug: "western", title: "Вестерны"),
        GenreOption(slug: "musical", title: "Мюзиклы"),
        GenreOption(slug: "documentary", title: "Документальные"),
        GenreOption(slug: "arthouse", title: "Арт-хаус"),
        GenreOption(slug: "kids", title: "Детские"),
        GenreOption(slug: "short", title: "Короткометражные"),
        GenreOption(slug: "cognitive", title: "Познавательные"),
        GenreOption(slug: "travel", title: "Путешествия"),
        GenreOption(slug: "standup", title: "Стендап"),
        GenreOption(slug: "concert", title: "Концерт"),
        GenreOption(slug: "theatre", title: "Театр"),
        GenreOption(slug: "erotic", title: "Эротика"),
        GenreOption(slug: "russian", title: "Русские"),
        GenreOption(slug: "ukrainian", title: "Украинские"),
        GenreOption(slug: "foreign", title: "Зарубежные")
    ]

    public static let seriesGenres: [GenreOption] = [
        GenreOption(slug: "", title: "Все жанры"),
        GenreOption(slug: "drama", title: "Драмы"),
        GenreOption(slug: "comedy", title: "Комедии"),
        GenreOption(slug: "thriller", title: "Триллеры"),
        GenreOption(slug: "detective", title: "Детективы"),
        GenreOption(slug: "crime", title: "Криминал"),
        GenreOption(slug: "fiction", title: "Фантастика"),
        GenreOption(slug: "fantasy", title: "Фэнтези"),
        GenreOption(slug: "action", title: "Боевики"),
        GenreOption(slug: "adventures", title: "Приключения"),
        GenreOption(slug: "melodrama", title: "Мелодрамы"),
        GenreOption(slug: "horror", title: "Ужасы"),
        GenreOption(slug: "family", title: "Семейные"),
        GenreOption(slug: "military", title: "Военные"),
        GenreOption(slug: "historical", title: "Исторические"),
        GenreOption(slug: "biographical", title: "Биографические"),
        GenreOption(slug: "sport", title: "Спортивные"),
        GenreOption(slug: "western", title: "Вестерны"),
        GenreOption(slug: "documentary", title: "Документальные"),
        GenreOption(slug: "musical", title: "Музыкальные"),
        GenreOption(slug: "arthouse", title: "Арт-хаус"),
        GenreOption(slug: "realtv", title: "Реальное ТВ"),
        GenreOption(slug: "telecasts", title: "Телепередачи"),
        GenreOption(slug: "standup", title: "Стендап"),
        GenreOption(slug: "erotic", title: "Эротика"),
        GenreOption(slug: "russian", title: "Русские"),
        GenreOption(slug: "ukrainian", title: "Украинские"),
        GenreOption(slug: "foreign", title: "Зарубежные")
    ]

    public static let cartoonGenres: [GenreOption] = [
        GenreOption(slug: "", title: "Все жанры"),
        GenreOption(slug: "comedy", title: "Комедии"),
        GenreOption(slug: "adventures", title: "Приключения"),
        GenreOption(slug: "fantasy", title: "Фэнтези"),
        GenreOption(slug: "fiction", title: "Фантастика"),
        GenreOption(slug: "family", title: "Семейные"),
        GenreOption(slug: "kids", title: "Детские"),
        GenreOption(slug: "fairytale", title: "Сказки"),
        GenreOption(slug: "action", title: "Боевики"),
        GenreOption(slug: "drama", title: "Драмы"),
        GenreOption(slug: "melodrama", title: "Мелодрамы"),
        GenreOption(slug: "detective", title: "Детективы"),
        GenreOption(slug: "thriller", title: "Триллеры"),
        GenreOption(slug: "horror", title: "Ужасы"),
        GenreOption(slug: "crime", title: "Криминал"),
        GenreOption(slug: "musical", title: "Мюзиклы"),
        GenreOption(slug: "sport", title: "Спортивные"),
        GenreOption(slug: "historical", title: "Исторические"),
        GenreOption(slug: "biographical", title: "Биографические"),
        GenreOption(slug: "military", title: "Военные"),
        GenreOption(slug: "western", title: "Вестерны"),
        GenreOption(slug: "documentary", title: "Документальные"),
        GenreOption(slug: "cognitive", title: "Познавательные"),
        GenreOption(slug: "arthouse", title: "Арт-хаус"),
        GenreOption(slug: "anime", title: "Аниме"),
        GenreOption(slug: "adult", title: "Для взрослых"),
        GenreOption(slug: "erotic", title: "Эротика"),
        GenreOption(slug: "multseries", title: "Мультсериалы"),
        GenreOption(slug: "full-length", title: "Полнометражные"),
        GenreOption(slug: "short", title: "Короткометражные"),
        GenreOption(slug: "soyzmyltfilm", title: "Советские"),
        GenreOption(slug: "russian", title: "Русские"),
        GenreOption(slug: "ukrainian", title: "Украинские"),
        GenreOption(slug: "foreign", title: "Зарубежные")
    ]

    public static let animeGenres: [GenreOption] = [
        GenreOption(slug: "", title: "Все жанры"),
        GenreOption(slug: "comedy", title: "Комедии"),
        GenreOption(slug: "fantasy", title: "Фэнтези"),
        GenreOption(slug: "adventures", title: "Приключения"),
        GenreOption(slug: "action", title: "Боевики"),
        GenreOption(slug: "romance", title: "Романтические"),
        GenreOption(slug: "drama", title: "Драмы"),
        GenreOption(slug: "fiction", title: "Фантастика"),
        GenreOption(slug: "everyday", title: "Повседневность"),
        GenreOption(slug: "school", title: "Школа"),
        GenreOption(slug: "shounen", title: "Сёнэн"),
        GenreOption(slug: "shoujo", title: "Сёдзё"),
        GenreOption(slug: "ecchi", title: "Этти"),
        GenreOption(slug: "mystery", title: "Мистические"),
        GenreOption(slug: "thriller", title: "Триллеры"),
        GenreOption(slug: "detective", title: "Детективы"),
        GenreOption(slug: "horror", title: "Ужасы"),
        GenreOption(slug: "fighting", title: "Боевые искусства"),
        GenreOption(slug: "samurai", title: "Самурайский боевик"),
        GenreOption(slug: "mecha", title: "Меха"),
        GenreOption(slug: "mahoushoujo", title: "Махо-сёдзё"),
        GenreOption(slug: "parody", title: "Пародия"),
        GenreOption(slug: "sport", title: "Спортивные"),
        GenreOption(slug: "historical", title: "Исторические"),
        GenreOption(slug: "military", title: "Военные"),
        GenreOption(slug: "musical", title: "Музыкальные"),
        GenreOption(slug: "fairytale", title: "Сказки"),
        GenreOption(slug: "kids", title: "Детские"),
        GenreOption(slug: "kodomo", title: "Кодомо"),
        GenreOption(slug: "educational", title: "Образовательные"),
        GenreOption(slug: "shoujoai", title: "Сёдзё-ай"),
        GenreOption(slug: "shounenai", title: "Сёнэн-ай"),
        GenreOption(slug: "erotic", title: "Эротика")
    ]

    public static let allRussian: [GenreOption] = {
        var result: [GenreOption] = []
        var seen = Set<String>()
        for list in [filmGenres, animeGenres, seriesGenres, cartoonGenres] {
            for opt in list where seen.insert(opt.slug).inserted {
                result.append(opt)
            }
        }
        return result
    }()

    /// Возвращает точный список жанров HDRezka для выбранной категории (или объединённый для «Главной»).
    public static func options(for contentType: ContentType?) -> [GenreOption] {
        switch contentType {
        case .movie: return filmGenres
        case .series: return seriesGenres
        case .cartoon: return cartoonGenres
        case .anime: return animeGenres
        case nil: return allRussian
        }
    }

    /// Преобразует русское название жанра со страницы тайтла в точный URL-slug каталога HDRezka.
    public static func resolveSlug(forRussianTitle title: String, contentType: ContentType? = nil) -> String? {
        let normalized = title
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "ё", with: "е")

        switch normalized {
        case "комедия", "комедии": return "comedy"
        case "фантастика": return "fiction"
        case "боевик", "боевики": return "action"
        case "драма", "драмы": return "drama"
        case "триллер", "триллеры": return "thriller"
        case "фэнтези": return "fantasy"
        case "приключения", "приключение": return "adventures"
        case "детектив", "детективы": return "detective"
        case "ужасы", "ужас": return "horror"
        case "мелодрама", "мелодрамы":
            return contentType == .anime ? "romance" : "melodrama"
        case "романтика", "романтический", "романтические":
            return contentType == .anime ? "romance" : "melodrama"
        case "повседневность": return "everyday"
        case "школа": return "school"
        case "боевые искусства": return "fighting"
        case "сенэн", "сенен": return "shounen"
        case "седзе": return "shoujo"
        case "седзе-ай": return "shoujoai"
        case "сенэн-ай", "сенен-ай": return "shounenai"
        case "этти": return "ecchi"
        case "меха": return "mecha"
        case "мистика", "мистический", "мистические": return "mystery"
        case "исторический", "исторические", "история": return "historical"
        case "биография", "биографический", "биографические": return "biographical"
        case "криминал", "криминальный", "криминальные": return "crime"
        case "семейный", "семейные": return "family"
        case "спорт", "спортивный", "спортивные": return "sport"
        case "военный", "военные": return "military"
        case "мюзикл", "мюзиклы", "музыкальный", "музыкальные", "музыка": return "musical"
        case "вестерн", "вестерны": return "western"
        case "документальный", "документальные": return "documentary"
        case "короткометражка", "короткометражки", "короткометражный", "короткометражные": return "short"
        case "полнометражный", "полнометражные": return "full-length"
        case "мультсериал", "мультсериалы": return "multseries"
        case "познавательный", "познавательные": return "cognitive"
        case "арт-хаус", "артхаус": return "arthouse"
        case "эротика", "эротический", "эротические": return "erotic"
        case "детский", "детские": return "kids"
        case "сказка", "сказки": return "fairytale"
        case "для взрослых": return "adult"
        case "самурайский боевик", "самураи": return "samurai"
        case "пародия", "пародии": return "parody"
        case "махо-седзе": return "mahoushoujo"
        case "кодомо": return "kodomo"
        case "зарубежный", "зарубежные": return "foreign"
        case "русский", "русские": return "russian"
        case "советский", "советские": return "soyzmyltfilm"
        case "украинский", "украинские": return "ukrainian"
        case "образовательный", "образовательные": return "educational"
        case "путешествия": return "travel"
        case "театр": return "theatre"
        case "концерт", "концерты": return "concert"
        case "стендап": return "standup"
        case "реальное тв": return "realtv"
        case "телепередачи": return "telecasts"
        default:
            return nil
        }
    }

    public static func displayTitle(forSlug slug: String, contentType: ContentType? = nil) -> String? {
        if let match = options(for: contentType).first(where: { $0.slug == slug }) {
            return match.title
        }
        return allRussian.first(where: { $0.slug == slug })?.title
    }

    /// Если пользователь выбрал на «Главной» (`contentType == nil`) специфический жанр,
    /// который на HDRezka существует только в одной категории (напр. `ecchi` → Аниме, `realtv` → Сериалы),
    /// автоматически подсказывает нужную категорию, чтобы не получить 404.
    public static func inferredContentType(forSlug slug: String) -> ContentType? {
        guard !slug.isEmpty else { return nil }
        let matches: [ContentType] = [
            filmGenres.contains(where: { $0.slug == slug }) ? .movie : nil,
            seriesGenres.contains(where: { $0.slug == slug }) ? .series : nil,
            cartoonGenres.contains(where: { $0.slug == slug }) ? .cartoon : nil,
            animeGenres.contains(where: { $0.slug == slug }) ? .anime : nil
        ].compactMap { $0 }
        return matches.count == 1 ? matches[0] : nil
    }
}

public struct CollectionItem: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let title: String
    public let url: URL
    public let coverURL: URL?
    public let count: Int?

    public init(
        id: String,
        title: String,
        url: URL,
        coverURL: URL? = nil,
        count: Int? = nil
    ) {
        self.id = id
        self.title = title
        self.url = url
        self.coverURL = coverURL
        self.count = count
    }
}
