import Foundation

public struct SeriesUpdateItem: Identifiable, Codable, Hashable, Sendable {
    public let id: String               // composite titleId + season + episode + dubbing
    public let titleId: String
    public let title: String
    public let pageURL: URL
    public let seasonNumber: Int
    public let episodeLabel: String     // e.g. "5 серия" or "5-6 серии"
    public let dubbingName: String?
    public let dateGroup: String        // e.g. "Сегодня", "Вчера", "25 декабря 2026"
    public var isSeen: Bool
    public let isPersonalServerUpdate: Bool

    public init(
        id: String? = nil,
        titleId: String,
        title: String,
        pageURL: URL,
        seasonNumber: Int,
        episodeLabel: String,
        dubbingName: String? = nil,
        dateGroup: String = "Today",
        isSeen: Bool = false,
        isPersonalServerUpdate: Bool = false
    ) {
        self.id = id ?? "\(titleId)-s\(seasonNumber)-\(episodeLabel)-\(dubbingName ?? "default")"
        self.titleId = titleId
        self.title = title
        self.pageURL = pageURL
        self.seasonNumber = seasonNumber
        self.episodeLabel = episodeLabel
        self.dubbingName = dubbingName
        self.dateGroup = dateGroup
        self.isSeen = isSeen
        self.isPersonalServerUpdate = isPersonalServerUpdate
    }
}
