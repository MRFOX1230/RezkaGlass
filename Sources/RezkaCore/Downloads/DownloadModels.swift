import Foundation

/// Запись об одной скачанной серии (или фильме) на диске.
public struct DownloadedEpisodeRecord: Identifiable, Codable, Hashable, Sendable {
    public let id: String               // "\(titleId)|\(dubbingId)|s\(season)e\(episode)"
    public let titleId: String
    public let season: Int
    public let episode: Int
    public let episodeTitle: String?
    public let dubbingId: String
    public let dubbingName: String
    public let quality: StreamQuality
    public let localFilePath: String
    public let subtitleLocalPaths: [DownloadedSubtitleRecord]
    public let fileSizeBytes: Int64
    public let downloadedAt: Date

    public init(
        id: String? = nil,
        titleId: String,
        season: Int,
        episode: Int,
        episodeTitle: String? = nil,
        dubbingId: String,
        dubbingName: String,
        quality: StreamQuality,
        localFilePath: String,
        subtitleLocalPaths: [DownloadedSubtitleRecord] = [],
        fileSizeBytes: Int64 = 0,
        downloadedAt: Date = Date()
    ) {
        self.id = id ?? Self.makeKey(titleId: titleId, dubbingId: dubbingId, season: season, episode: episode)
        self.titleId = titleId
        self.season = season
        self.episode = episode
        self.episodeTitle = episodeTitle
        self.dubbingId = dubbingId
        self.dubbingName = dubbingName
        self.quality = quality
        self.localFilePath = localFilePath
        self.subtitleLocalPaths = subtitleLocalPaths
        self.fileSizeBytes = fileSizeBytes
        self.downloadedAt = downloadedAt
    }

    public static func makeKey(titleId: String, dubbingId: String, season: Int, episode: Int) -> String {
        "\(titleId)|\(dubbingId)|s\(season)e\(episode)"
    }

    public var localFileURL: URL {
        URL(fileURLWithPath: localFilePath)
    }

    public var fileExistsOnDisk: Bool {
        FileManager.default.fileExists(atPath: localFilePath)
    }
}

public struct DownloadedSubtitleRecord: Codable, Hashable, Sendable {
    public let language: String
    public let localFilePath: String

    public init(language: String, localFilePath: String) {
        self.language = language
        self.localFilePath = localFilePath
    }

    public func toSubtitleTrack() -> SubtitleTrack {
        SubtitleTrack(language: language, url: URL(fileURLWithPath: localFilePath))
    }
}

/// Полный офлайн-снимок страницы тайтла + список скачанных серий/озвучек.
/// При открытии из раздела «Загрузки» страница рендерится 100% локально:
/// показываются только скачанные озвучки, без рекомендаций и комментариев, и без сетевых запросов.
public struct OfflineTitleRecord: Identifiable, Codable, Hashable, Sendable {
    public let id: String               // titleId
    public var detailSnapshot: MediaDetail
    public var localPosterPath: String?
    public var episodes: [DownloadedEpisodeRecord]
    public var updatedAt: Date

    public init(
        id: String,
        detailSnapshot: MediaDetail,
        localPosterPath: String? = nil,
        episodes: [DownloadedEpisodeRecord] = [],
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.detailSnapshot = detailSnapshot
        self.localPosterPath = localPosterPath
        self.episodes = episodes
        self.updatedAt = updatedAt
    }

    public var totalBytes: Int64 {
        episodes.reduce(0) { $0 + $1.fileSizeBytes }
    }

    public var posterDisplayURL: URL? {
        if let localPosterPath, FileManager.default.fileExists(atPath: localPosterPath) {
            return URL(fileURLWithPath: localPosterPath)
        }
        return detailSnapshot.item.posterURL
    }

    public var downloadedDubbingIds: Set<String> {
        Set(episodes.map(\.dubbingId))
    }

    public var uniqueEpisodeCount: Int {
        var pairs = Set<String>()
        for ep in episodes {
            pairs.insert("\(ep.season)|\(ep.episode)")
        }
        return pairs.count
    }

    public var downloadedDubbingNames: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for ep in episodes {
            if seen.insert(ep.dubbingName).inserted {
                result.append(ep.dubbingName)
            }
        }
        return result
    }

    /// Строит `MediaDetail` строго для офлайн-режима:
    /// - только скачанные озвучки;
    /// - только скачанные сезоны/серии;
    /// - пустые рекомендации и комментарии;
    /// - локальный постер (если загружен).
    public func toOfflineMediaDetail(preferredDubbingId: String? = nil) -> MediaDetail {
        let validEpisodes = episodes.filter(\.fileExistsOnDisk)
        let dubIds = Set(validEpisodes.map(\.dubbingId))

        var offlineDubs = detailSnapshot.dubbings.filter { dubIds.contains($0.id) }
        if offlineDubs.isEmpty {
            var seen = Set<String>()
            for ep in validEpisodes where seen.insert(ep.dubbingId).inserted {
                offlineDubs.append(DubbingTrack(id: ep.dubbingId, name: ep.dubbingName))
            }
        }

        let activeDubId: String? = {
            if let pref = preferredDubbingId, offlineDubs.contains(where: { $0.id == pref }) {
                return pref
            }
            return offlineDubs.first?.id
        }()

        let episodesForDub = activeDubId.map { dId in
            let filtered = validEpisodes.filter { $0.dubbingId == dId }
            return filtered.isEmpty ? validEpisodes : filtered
        } ?? validEpisodes

        var seasonsMap: [Int: [EpisodeInfo]] = [:]
        for ep in episodesForDub {
            let label = ep.episodeTitle ?? "Серия \(ep.episode)"
            if !(seasonsMap[ep.season]?.contains(where: { $0.episode == ep.episode }) ?? false) {
                seasonsMap[ep.season, default: []].append(
                    EpisodeInfo(season: ep.season, episode: ep.episode, title: label)
                )
            }
        }
        let offlineSeasons: [SeasonInfo] = detailSnapshot.isSeriesPlayer
            ? seasonsMap.keys.sorted().map { sNum in
                SeasonInfo(number: sNum, episodes: (seasonsMap[sNum] ?? []).sorted { $0.episode < $1.episode })
            }
            : []

        let offlineItem = MediaItem(
            id: detailSnapshot.item.id,
            title: detailSnapshot.item.title,
            originalTitle: detailSnapshot.item.originalTitle,
            year: detailSnapshot.item.year,
            country: detailSnapshot.item.country,
            genres: detailSnapshot.item.genres,
            contentType: detailSnapshot.item.contentType,
            posterURL: posterDisplayURL,
            pageURL: detailSnapshot.item.pageURL,
            statusBadge: detailSnapshot.item.statusBadge,
            embeddedRatings: detailSnapshot.item.embeddedRatings
        )

        return MediaDetail(
            item: offlineItem,
            description: detailSnapshot.description,
            releaseDateText: detailSnapshot.releaseDateText,
            durationText: detailSnapshot.durationText,
            qualityBadge: validEpisodes.first?.quality.rawValue ?? detailSnapshot.qualityBadge,
            ageRating: detailSnapshot.ageRating,
            statusText: detailSnapshot.statusText,
            slogan: detailSnapshot.slogan,
            director: detailSnapshot.director,
            cast: detailSnapshot.cast,
            dubbings: offlineDubs,
            activeDubbingId: activeDubId,
            isSeriesPlayer: detailSnapshot.isSeriesPlayer,
            favsToken: nil,
            seasons: offlineSeasons,
            releasedEpisodes: detailSnapshot.releasedEpisodes,
            recommendations: [],
            reviews: [],
            isBookmarked: detailSnapshot.isBookmarked,
            initialStream: nil,
            siteRating: detailSnapshot.siteRating,
            dubPopularity: nil,
            franchise: nil,
            rankedLists: detailSnapshot.rankedLists,
            collectionNames: detailSnapshot.collectionNames,
            hasTrailer: false,
            bookmarkFolders: [],
            bookmarkedFolderIds: [],
            commentsTotalCount: 0,
            isPremiumAccountDetected: detailSnapshot.isPremiumAccountDetected,
            imdbId: detailSnapshot.imdbId
        )
    }

    /// Находит скачанную серию:
    /// - Если передан конкретный `dubbingId`, ищет СТРОГО эту озвучку (возвращает `nil`, если именно эта озвучка ещё не скачана —
    ///   это позволяет скачивать одни и те же серии в любом количестве разных озвучек).
    /// - Если `dubbingId == nil`, возвращает любую доступную скачанную озвучку данной серии.
    public func findDownloadedEpisode(season: Int, episode: Int, dubbingId: String?) -> DownloadedEpisodeRecord? {
        if let dubbingId {
            return episodes.first(where: {
                $0.season == season && $0.episode == episode && $0.dubbingId == dubbingId && $0.fileExistsOnDisk
            })
        }
        return episodes.first(where: {
            $0.season == season && $0.episode == episode && $0.fileExistsOnDisk
        })
    }
}

/// Элемент очереди загрузок (активная или ожидающая серия/фильм).
public struct DownloadJob: Identifiable, Hashable, Sendable {
    public enum Status: Hashable, Sendable {
        case queued
        case resolving
        case downloading
        case completed
        case failed(String)
        case cancelled
    }

    public let id: String               // DownloadedEpisodeRecord.makeKey(...)
    public let titleId: String
    public let title: String
    public let isSeries: Bool
    public let season: Int
    public let episode: Int
    public let episodeTitle: String?
    public let dubbingId: String
    public let dubbingName: String
    public let quality: StreamQuality
    public let posterURL: URL?
    public var status: Status
    public var progress: Double         // 0.0 ... 1.0
    public var bytesDownloaded: Int64
    public var totalBytes: Int64

    public init(
        titleId: String,
        title: String,
        isSeries: Bool,
        season: Int,
        episode: Int,
        episodeTitle: String? = nil,
        dubbingId: String,
        dubbingName: String,
        quality: StreamQuality,
        posterURL: URL? = nil,
        status: Status = .queued,
        progress: Double = 0,
        bytesDownloaded: Int64 = 0,
        totalBytes: Int64 = 0
    ) {
        self.id = DownloadedEpisodeRecord.makeKey(titleId: titleId, dubbingId: dubbingId, season: season, episode: episode)
        self.titleId = titleId
        self.title = title
        self.isSeries = isSeries
        self.season = season
        self.episode = episode
        self.episodeTitle = episodeTitle
        self.dubbingId = dubbingId
        self.dubbingName = dubbingName
        self.quality = quality
        self.posterURL = posterURL
        self.status = status
        self.progress = progress
        self.bytesDownloaded = bytesDownloaded
        self.totalBytes = totalBytes
    }
}

/// Атомарное хранилище индекса скачанных тайтлов — отдельно для каждой папки загрузок (`<папка>/.rezkaglass_index.json`),
/// с мягкой миграцией старого глобального индекса `~/Library/Application Support/RezkaGlass/downloads_index.json`.
public enum OfflineDownloadsStore {
    public static var legacyGlobalIndexURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport.appendingPathComponent("RezkaGlass/downloads_index.json")
    }

    public static func indexURL(in directory: URL) -> URL {
        directory.appendingPathComponent(".rezkaglass_index.json")
    }

    /// Очищает имя файла или папки от недопустимых символов файловой системы macOS / exFAT / APFS.
    public static func sanitizeFileName(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleaned = raw.components(separatedBy: invalid).joined(separator: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Озвучка" : String(cleaned.prefix(80))
    }

    /// Формирует имя подпапки озвучки внутри папки тайтла (`<Папка тайтла>/<Папка озвучки>/...`).
    /// Если у тайтла есть две разные озвучки с одинаковым названием, но разными `dubbingId`, добавляет ` [id]`.
    public static func dubbingFolderName(
        dubbingName: String,
        dubbingId: String,
        existingEpisodes: [DownloadedEpisodeRecord] = [],
        allDubbings: [DubbingTrack] = []
    ) -> String {
        let baseName = sanitizeFileName(dubbingName.isEmpty ? "Основная озвучка" : dubbingName)
        let hasCollisionInDetail = allDubbings.contains {
            $0.id != dubbingId && sanitizeFileName($0.name).caseInsensitiveCompare(baseName) == .orderedSame
        }
        let hasCollisionInEpisodes = existingEpisodes.contains {
            $0.dubbingId != dubbingId && sanitizeFileName($0.dubbingName).caseInsensitiveCompare(baseName) == .orderedSame
        }
        if hasCollisionInDetail || hasCollisionInEpisodes {
            let safeId = sanitizeFileName(dubbingId)
            return "\(baseName) [\(safeId)]"
        }
        return baseName
    }

    public static func load(in directory: URL) -> [OfflineTitleRecord] {
        let dirPath = directory.standardizedFileURL.path
        let perFolderURL = indexURL(in: directory)
        if let data = try? Data(contentsOf: perFolderURL),
           let records = try? JSONDecoder().decode([OfflineTitleRecord].self, from: data) {
            let (migrated, didMigrate) = migrateFlatEpisodesToDubbingFolders(records, inDirectory: directory)
            let filtered = filterExisting(migrated, inDirectoryPath: dirPath)
            if didMigrate {
                save(filtered, in: directory)
            }
            return filtered
        }
        // Мягкая миграция из старого глобального индекса: берём только те записи, чьи файлы реально лежат в `directory`
        if let legacyData = try? Data(contentsOf: legacyGlobalIndexURL),
           let legacyRecords = try? JSONDecoder().decode([OfflineTitleRecord].self, from: legacyData) {
            let matching = filterExisting(legacyRecords, inDirectoryPath: dirPath)
            let (migrated, _) = migrateFlatEpisodesToDubbingFolders(matching, inDirectory: directory)
            let filtered = filterExisting(migrated, inDirectoryPath: dirPath)
            if !filtered.isEmpty {
                save(filtered, in: directory)
            }
            return filtered
        }
        return []
    }

    /// Автоматически раскладывает ранее скачанные файлы из плоской папки `<Тайтл>/<Серия.mp4>`
    /// по подпапкам озвучек `<Тайтл>/<Озвучка>/<Серия.mp4>` за O(1) rename на том же томе без повторного скачивания.
    private static func migrateFlatEpisodesToDubbingFolders(
        _ records: [OfflineTitleRecord],
        inDirectory directory: URL
    ) -> ([OfflineTitleRecord], Bool) {
        let rootStdPath = directory.standardizedFileURL.path
        let fm = FileManager.default
        var didChangeAny = false
        var updatedRecords: [OfflineTitleRecord] = []
        updatedRecords.reserveCapacity(records.count)

        for var rec in records {
            var updatedEpisodes: [DownloadedEpisodeRecord] = []
            updatedEpisodes.reserveCapacity(rec.episodes.count)

            for ep in rec.episodes {
                let epURL = URL(fileURLWithPath: ep.localFilePath).standardizedFileURL
                let parentDir = epURL.deletingLastPathComponent()
                let grandParentPath = parentDir.deletingLastPathComponent().standardizedFileURL.path

                // Если родитель файла лежит прямо в корневой папке загрузок, значит файл лежит плоско в `<Тайтл>/`
                guard grandParentPath == rootStdPath, fm.fileExists(atPath: epURL.path) else {
                    updatedEpisodes.append(ep)
                    continue
                }

                let dubFolder = dubbingFolderName(
                    dubbingName: ep.dubbingName,
                    dubbingId: ep.dubbingId,
                    existingEpisodes: rec.episodes,
                    allDubbings: rec.detailSnapshot.dubbings
                )
                let dubDir = parentDir.appendingPathComponent(dubFolder, isDirectory: true)
                do {
                    try fm.createDirectory(at: dubDir, withIntermediateDirectories: true)
                    let destEpURL = dubDir.appendingPathComponent(epURL.lastPathComponent)
                    if destEpURL.standardizedFileURL.path != epURL.path {
                        if !fm.fileExists(atPath: destEpURL.path) {
                            try fm.moveItem(at: epURL, to: destEpURL)
                        }
                        var migratedSubs: [DownloadedSubtitleRecord] = []
                        for sub in ep.subtitleLocalPaths {
                            let subURL = URL(fileURLWithPath: sub.localFilePath).standardizedFileURL
                            if subURL.deletingLastPathComponent().standardizedFileURL.path == parentDir.standardizedFileURL.path,
                               fm.fileExists(atPath: subURL.path) {
                                let destSubURL = dubDir.appendingPathComponent(subURL.lastPathComponent)
                                if !fm.fileExists(atPath: destSubURL.path) {
                                    try? fm.moveItem(at: subURL, to: destSubURL)
                                }
                                let finalSubPath = fm.fileExists(atPath: destSubURL.path) ? destSubURL.path : sub.localFilePath
                                migratedSubs.append(DownloadedSubtitleRecord(language: sub.language, localFilePath: finalSubPath))
                            } else {
                                migratedSubs.append(sub)
                            }
                        }
                        let migratedEp = DownloadedEpisodeRecord(
                            id: ep.id,
                            titleId: ep.titleId,
                            season: ep.season,
                            episode: ep.episode,
                            episodeTitle: ep.episodeTitle,
                            dubbingId: ep.dubbingId,
                            dubbingName: ep.dubbingName,
                            quality: ep.quality,
                            localFilePath: destEpURL.path,
                            subtitleLocalPaths: migratedSubs,
                            fileSizeBytes: ep.fileSizeBytes,
                            downloadedAt: ep.downloadedAt
                        )
                        updatedEpisodes.append(migratedEp)
                        didChangeAny = true
                    } else {
                        updatedEpisodes.append(ep)
                    }
                } catch {
                    updatedEpisodes.append(ep)
                }
            }

            rec.episodes = updatedEpisodes
            updatedRecords.append(rec)
        }

        return (updatedRecords, didChangeAny)
    }

    public static func save(_ records: [OfflineTitleRecord], in directory: URL) {
        let url = indexURL(in: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        if let data = try? encoder.encode(records) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private static func filterExisting(_ records: [OfflineTitleRecord], inDirectoryPath dirPath: String) -> [OfflineTitleRecord] {
        let normalizedDir = dirPath.hasSuffix("/") ? dirPath : (dirPath + "/")
        return records.compactMap { rec in
            let validEpisodes = rec.episodes.filter { ep in
                let epPath = URL(fileURLWithPath: ep.localFilePath).standardizedFileURL.path
                return epPath.hasPrefix(normalizedDir) && ep.fileExistsOnDisk
            }
            guard !validEpisodes.isEmpty else { return nil }
            var copy = rec
            copy.episodes = validEpisodes
            if let poster = copy.localPosterPath {
                let pPath = URL(fileURLWithPath: poster).standardizedFileURL.path
                if !pPath.hasPrefix(normalizedDir) || !FileManager.default.fileExists(atPath: pPath) {
                    copy.localPosterPath = nil
                }
            }
            return copy
        }
    }
}
