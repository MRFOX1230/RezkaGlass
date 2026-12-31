import Foundation

/// Lightweight persisted state for a single browser-style tab.
/// Holds NO WebView or video player instance; switching tabs simply re-hydrates
/// the single shared Detail/Player container in <50ms.
public struct TabSession: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let titleId: String
    public var title: String
    public var originalTitle: String?
    public var year: Int?
    public var contentType: ContentType
    public var posterURL: URL?
    public var pageURL: URL

    public var selectedDubbingId: String?
    public var selectedDubbingName: String?
    public var selectedQuality: StreamQuality
    public var season: Int
    public var episode: Int
    public var playbackTimestamp: Double
    public var duration: Double
    public var scrollPosition: Double

    public var isPinned: Bool
    public var unreadUpdateCount: Int
    public var lastAccessedAt: Date

    public init(
        id: UUID = UUID(),
        titleId: String,
        title: String,
        originalTitle: String? = nil,
        year: Int? = nil,
        contentType: ContentType = .movie,
        posterURL: URL? = nil,
        pageURL: URL,
        selectedDubbingId: String? = nil,
        selectedDubbingName: String? = nil,
        selectedQuality: StreamQuality = .auto,
        season: Int = 1,
        episode: Int = 1,
        playbackTimestamp: Double = 0,
        duration: Double = 0,
        scrollPosition: Double = 0,
        isPinned: Bool = false,
        unreadUpdateCount: Int = 0,
        lastAccessedAt: Date = Date()
    ) {
        self.id = id
        self.titleId = titleId
        self.title = title
        self.originalTitle = originalTitle
        self.year = year
        self.contentType = contentType
        self.posterURL = posterURL
        self.pageURL = pageURL
        self.selectedDubbingId = selectedDubbingId
        self.selectedDubbingName = selectedDubbingName
        self.selectedQuality = selectedQuality
        self.season = season
        self.episode = episode
        self.playbackTimestamp = playbackTimestamp
        self.duration = duration
        self.scrollPosition = scrollPosition
        self.isPinned = isPinned
        self.unreadUpdateCount = unreadUpdateCount
        self.lastAccessedAt = lastAccessedAt
    }

    public init(from item: MediaItem, preferredQuality: StreamQuality = .auto) {
        self.init(
            titleId: item.id,
            title: item.title,
            originalTitle: item.originalTitle,
            year: item.year,
            contentType: item.contentType,
            posterURL: item.posterURL,
            pageURL: item.pageURL,
            selectedQuality: preferredQuality
        )
    }

    public var progressFraction: Double {
        guard duration > 0 else { return 0 }
        return min(max(playbackTimestamp / duration, 0), 1)
    }

    public var episodeBadge: String? {
        guard contentType.isEpisodic else { return nil }
        return "S\(season)E\(episode)"
    }
}
