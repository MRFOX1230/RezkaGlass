import Foundation

public struct WatchProgressRecord: Identifiable, Codable, Hashable, Sendable {
    public var id: String {
        "\(titleId)|s\(season)e\(episode)|\(dubbingId ?? "default")"
    }

    public let titleId: String
    public let title: String
    public let originalTitle: String?
    public let contentType: ContentType
    public var posterURL: URL?
    public let pageURL: URL
    public let season: Int
    public let episode: Int
    public let dubbingId: String?
    public let dubbingName: String?
    public var positionSeconds: Double
    public var durationSeconds: Double
    public var updatedAt: Date

    public init(
        titleId: String,
        title: String,
        originalTitle: String? = nil,
        contentType: ContentType = .movie,
        posterURL: URL? = nil,
        pageURL: URL,
        season: Int = 1,
        episode: Int = 1,
        dubbingId: String? = nil,
        dubbingName: String? = nil,
        positionSeconds: Double,
        durationSeconds: Double,
        updatedAt: Date = Date()
    ) {
        self.titleId = titleId
        self.title = title
        self.originalTitle = originalTitle
        self.contentType = contentType
        self.posterURL = posterURL
        self.pageURL = pageURL
        self.season = season
        self.episode = episode
        self.dubbingId = dubbingId
        self.dubbingName = dubbingName
        self.positionSeconds = max(0, positionSeconds)
        self.durationSeconds = max(0, durationSeconds)
        self.updatedAt = updatedAt
    }

    public var progressFraction: Double {
        guard durationSeconds > 0 else { return 0 }
        return min(max(positionSeconds / durationSeconds, 0), 1)
    }

    /// Completed when >= 92% watched or fewer than 45 seconds remain (on titles > 2 min).
    public var isCompleted: Bool {
        guard durationSeconds > 120 else { return progressFraction >= 0.95 }
        return progressFraction >= 0.92 || (durationSeconds - positionSeconds) <= 45
    }

    /// Computes resume position with configurable safety rollback (e.g. -5 seconds).
    public func resumePosition(rollbackSeconds: Double) -> Double {
        guard !isCompleted else { return 0 }
        return max(0, positionSeconds - max(0, rollbackSeconds))
    }

    public func toMediaItem() -> MediaItem {
        MediaItem(
            id: titleId,
            title: title,
            originalTitle: originalTitle,
            contentType: contentType,
            posterURL: posterURL,
            pageURL: pageURL,
            statusBadge: contentType.isEpisodic ? "С\(season) · Сер. \(episode)" : nil
        )
    }
}

public struct PendingProgressSyncItem: Identifiable, Codable, Hashable, Sendable {
    public var id: String {
        "\(titleId)|s\(season)e\(episode)|\(dubbingId ?? "default")"
    }
    public let titleId: String
    public let season: Int
    public let episode: Int
    public let dubbingId: String?
    public let positionSeconds: Double
    public let durationSeconds: Double
    public let queuedAt: Date

    public init(
        titleId: String,
        season: Int,
        episode: Int,
        dubbingId: String?,
        positionSeconds: Double,
        durationSeconds: Double,
        queuedAt: Date = Date()
    ) {
        self.titleId = titleId
        self.season = season
        self.episode = episode
        self.dubbingId = dubbingId
        self.positionSeconds = positionSeconds
        self.durationSeconds = durationSeconds
        self.queuedAt = queuedAt
    }
}

/// Scoped `(account, mirror)` progress store with:
/// - Exact `(titleId, season, episode, dubbingId)` tracking
/// - Resume rollback (e.g. -5s)
/// - Auto-hide completed items on the «Продолжить просмотр» shelf
/// - Deduplicated offline sync queue that flushes when network returns
public actor WatchProgressStore {
    private var scope: AccountMirrorScope
    private let baseDirectory: URL?
    private var records: [String: WatchProgressRecord] = [:]
    private var pendingSyncQueue: [String: PendingProgressSyncItem] = [:]

    public init(scope: AccountMirrorScope, baseDirectory: URL? = nil) {
        self.scope = scope
        self.baseDirectory = baseDirectory
        let (loadedRecords, loadedQueue) = Self.loadFromDisk(scope: scope, baseDirectory: baseDirectory)
        self.records = loadedRecords
        self.pendingSyncQueue = loadedQueue
    }

    public func switchScope(_ newScope: AccountMirrorScope) {
        guard newScope != scope else { return }
        scope = newScope
        let (loadedRecords, loadedQueue) = Self.loadFromDisk(scope: newScope, baseDirectory: baseDirectory)
        self.records = loadedRecords
        self.pendingSyncQueue = loadedQueue
    }

    public func currentScope() -> AccountMirrorScope {
        scope
    }

    public func saveProgress(_ record: WatchProgressRecord, enqueueRemoteSync: Bool = true) {
        records[record.id] = record
        if enqueueRemoteSync {
            let syncItem = PendingProgressSyncItem(
                titleId: record.titleId,
                season: record.season,
                episode: record.episode,
                dubbingId: record.dubbingId,
                positionSeconds: record.positionSeconds,
                durationSeconds: record.durationSeconds,
                queuedAt: record.updatedAt
            )
            // Deduplicate by composite key — latest timestamp always wins
            if let existing = pendingSyncQueue[syncItem.id] {
                if syncItem.queuedAt >= existing.queuedAt {
                    pendingSyncQueue[syncItem.id] = syncItem
                }
            } else {
                pendingSyncQueue[syncItem.id] = syncItem
            }
        }
        persist()
    }

    public func record(titleId: String, season: Int = 1, episode: Int = 1, dubbingId: String? = nil) -> WatchProgressRecord? {
        let key = "\(titleId)|s\(season)e\(episode)|\(dubbingId ?? "default")"
        if let exact = records[key] {
            return exact
        }
        // Fallback to latest record for the same title+season+episode across dubbings
        return records.values
            .filter { $0.titleId == titleId && $0.season == season && $0.episode == episode }
            .sorted { $0.updatedAt > $1.updatedAt }
            .first
    }

    public func latestRecord(forTitleId titleId: String) -> WatchProgressRecord? {
        records.values
            .filter { $0.titleId == titleId }
            .sorted { $0.updatedAt > $1.updatedAt }
            .first
    }

    /// Returns items for the «Продолжить просмотр» shelf (latest entry per title),
    /// automatically hiding completed titles when `autoHideCompleted` is enabled.
    public func continueWatchingItems(autoHideCompleted: Bool = true) -> [WatchProgressRecord] {
        var latestPerTitle: [String: WatchProgressRecord] = [:]
        for record in records.values {
            if let existing = latestPerTitle[record.titleId] {
                if record.updatedAt > existing.updatedAt {
                    latestPerTitle[record.titleId] = record
                }
            } else {
                latestPerTitle[record.titleId] = record
            }
        }

        return latestPerTitle.values
            .filter { record in
                guard record.positionSeconds > 5 else { return false }
                if autoHideCompleted && record.isCompleted {
                    return false
                }
                return true
            }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    public func allHistoryItems() -> [WatchProgressRecord] {
        records.values.sorted { $0.updatedAt > $1.updatedAt }
    }

    public func removeProgress(id: String) {
        records.removeValue(forKey: id)
        pendingSyncQueue.removeValue(forKey: id)
        persist()
    }

    /// Удаляет весь прогресс тайтла (все серии/озвучки) вместе с очередью синхронизации.
    @discardableResult
    public func removeProgressForTitle(titleId: String) -> Int {
        let recordKeys = records.values.filter { $0.titleId == titleId }.map(\.id)
        let queueKeys = pendingSyncQueue.values.filter { $0.titleId == titleId }.map(\.id)
        guard !recordKeys.isEmpty || !queueKeys.isEmpty else { return 0 }
        for key in recordKeys { records.removeValue(forKey: key) }
        for key in queueKeys { pendingSyncQueue.removeValue(forKey: key) }
        persist()
        return recordKeys.count
    }

    /// Заменяет локальные (файловые) постеры записей на удалённые URL по `titleId`.
    /// Нужно после удаления офлайн-версии, когда локальный файл постера исчез с диска.
    /// Записи без известного удалённого URL не трогаем, чтобы постер можно было восстановить позже.
    /// Возвращает количество обновлённых записей.
    @discardableResult
    public func replaceFilePosters(remoteByTitleId: [String: URL]) -> Int {
        var changed = 0
        for (key, var record) in records {
            guard let poster = record.posterURL, poster.isFileURL else { continue }
            guard !FileManager.default.fileExists(atPath: poster.path) else { continue }
            guard let replacement = remoteByTitleId[record.titleId], !replacement.isFileURL else { continue }
            record.posterURL = replacement
            records[key] = record
            changed += 1
        }
        if changed > 0 {
            persist()
        }
        return changed
    }

    public func pendingSyncItems() -> [PendingProgressSyncItem] {
        pendingSyncQueue.values.sorted { $0.queuedAt < $1.queuedAt }
    }

    /// Attempts to flush queued offline progress updates using the provided uploader.
    /// Items that fail remain queued for the next retry without losing data.
    @discardableResult
    public func flushPendingSync(
        using uploader: @Sendable (PendingProgressSyncItem) async throws -> Void
    ) async -> Int {
        let snapshot = pendingSyncItems()
        var syncedCount = 0
        for item in snapshot {
            do {
                try await uploader(item)
                // Only remove if no newer update overwrote this key while uploading
                if let current = pendingSyncQueue[item.id], current.queuedAt <= item.queuedAt {
                    pendingSyncQueue.removeValue(forKey: item.id)
                }
                syncedCount += 1
            } catch {
                // Keep remaining items queued until network recovers
                break
            }
        }
        if syncedCount > 0 {
            persist()
        }
        return syncedCount
    }

    // MARK: - Persistence

    private struct PersistedBlob: Codable {
        let records: [WatchProgressRecord]
        let pendingQueue: [PendingProgressSyncItem]
    }

    private func persist() {
        let dir = scope.storageDirectoryURL(baseDirectory: baseDirectory)
        let file = dir.appendingPathComponent("watch_progress.json")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let blob = PersistedBlob(
                records: Array(records.values),
                pendingQueue: Array(pendingSyncQueue.values)
            )
            let data = try JSONEncoder().encode(blob)
            try data.write(to: file, options: .atomic)
        } catch {
            // Non-fatal persistence error
        }
    }

    private static func loadFromDisk(
        scope: AccountMirrorScope,
        baseDirectory: URL?
    ) -> ([String: WatchProgressRecord], [String: PendingProgressSyncItem]) {
        let file = scope.storageDirectoryURL(baseDirectory: baseDirectory)
            .appendingPathComponent("watch_progress.json")
        guard let data = try? Data(contentsOf: file),
              let blob = try? JSONDecoder().decode(PersistedBlob.self, from: data) else {
            return ([:], [:])
        }
        let recMap = Dictionary(uniqueKeysWithValues: blob.records.map { ($0.id, $0) })
        let queueMap = Dictionary(uniqueKeysWithValues: blob.pendingQueue.map { ($0.id, $0) })
        return (recMap, queueMap)
    }
}
