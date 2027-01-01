import Foundation
import RezkaCore

/// Снимок уже скачанных серий одного тайтла для O(1)-проверок в сетке серий без дисковых `stat` на главном потоке.
/// - При передаче конкретного `dubbingId` проверяет СТРОГО эту озвучку (разрешая скачивать ту же серию в других озвучках).
/// - При `dubbingId == nil` проверяет наличие серии хотя бы в одной скачанной озвучке (например, для графика выхода серий).
public struct DownloadedEpisodeAvailability: Sendable {
    public static let empty = DownloadedEpisodeAvailability(exactKeys: [], seasonEpisodeKeys: [])

    private let exactKeys: Set<String>
    private let seasonEpisodeKeys: Set<String>

    fileprivate init(exactKeys: Set<String>, seasonEpisodeKeys: Set<String>) {
        self.exactKeys = exactKeys
        self.seasonEpisodeKeys = seasonEpisodeKeys
    }

    public func isDownloaded(season: Int, episode: Int, dubbingId: String? = nil) -> Bool {
        if let dubbingId {
            return exactKeys.contains("\(dubbingId)|s\(season)e\(episode)")
        }
        return seasonEpisodeKeys.contains("\(season)|\(episode)")
    }
}

/// Безопасный последовательный менеджер скачивания одиночных серий/фильмов для офлайн-просмотра:
/// - Строго 1 загрузка одновременно (без массового скачивания сезонов).
/// - Переиспользует уже открытый `StreamBundle` без повторного запроса к `/ajax/get_cdn_series/`.
/// - Выдерживает паузу 4.5с между запросами к зеркалу HDRezka и мгновенно останавливает очередь при 403/429/антиботе.
/// - Сохраняет полный офлайн-снимок страницы (`OfflineTitleRecord`), постер и субтитры на диск.
@MainActor
public final class DownloadManager: NSObject, ObservableObject {
    @Published public private(set) var offlineTitles: [OfflineTitleRecord] = []
    @Published public private(set) var jobs: [DownloadJob] = []
    @Published public private(set) var lastErrorBanner: String?

    private struct QueuedRequest {
        let job: DownloadJob
        let detail: MediaDetail
        let dubTrack: DubbingTrack?
        let preResolvedBundle: StreamBundle?
        let preferredCDNHost: String?
    }

    private var pendingQueue: [QueuedRequest] = []
    private var activeJobId: String?
    private var activeDownloadTask: URLSessionDownloadTask?
    private var activeDownloadContinuation: CheckedContinuation<URL, Error>?
    private var activeDownloadTempURL: URL?
    private var isProcessingQueue = false
    private var lastMirrorResolveAt: Date = .distantPast
    private var lastProgressEmitAt: CFAbsoluteTime = 0
    /// O(1) RAM-кэш проверенных на диске `DownloadedEpisodeRecord.id`, чтобы рендеринг и скролл страниц
    /// никогда не вызывали синхронный `stat()` на внешнем USB-накопителе на `@MainActor`.
    private var verifiedEpisodeIds: Set<String> = []

    private lazy var downloadSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.httpMaximumConnectionsPerHost = 1
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 3600
        return URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }()

    public var resolveDownloadDirectory: () -> URL = { AppConfig.defaultDownloadsDirectoryURL }
    public var catalogClientProvider: (() -> CatalogClient)?

    public override init() {
        super.init()
        reloadForCurrentDirectory()
    }

    /// Перезагружает список установленных офлайн-тайтлов для текущей выбранной папки загрузок.
    public func reloadForCurrentDirectory() {
        let dir = resolveDownloadDirectory()
        let loaded = OfflineDownloadsStore.load(in: dir)
        self.offlineTitles = loaded
        var ids = Set<String>()
        for rec in loaded {
            for ep in rec.episodes {
                ids.insert(ep.id)
            }
        }
        self.verifiedEpisodeIds = ids
    }

    public var activeDownloadCount: Int {
        jobs.filter {
            switch $0.status {
            case .queued, .resolving, .downloading: return true
            default: return false
            }
        }.count
    }

    public func isEpisodeDownloaded(titleId: String, season: Int, episode: Int, dubbingId: String? = nil) -> Bool {
        guard let rec = offlineTitles.first(where: { $0.id == titleId }) else { return false }
        if let dubbingId {
            return rec.episodes.contains {
                $0.season == season && $0.episode == episode && $0.dubbingId == dubbingId && verifiedEpisodeIds.contains($0.id)
            }
        }
        return rec.episodes.contains {
            $0.season == season && $0.episode == episode && verifiedEpisodeIds.contains($0.id)
        }
    }

    /// Возвращает согласованный снимок скачанных серий тайтла за O(1) из RAM (0 дисковых `stat` на Main Thread).
    public func downloadedEpisodeSnapshot(for titleId: String) -> DownloadedEpisodeAvailability {
        guard let rec = offlineTitles.first(where: { $0.id == titleId }) else { return .empty }
        var exactKeys = Set<String>()
        var seasonEpisodeKeys = Set<String>()
        exactKeys.reserveCapacity(rec.episodes.count)
        seasonEpisodeKeys.reserveCapacity(rec.episodes.count)
        for ep in rec.episodes where verifiedEpisodeIds.contains(ep.id) {
            exactKeys.insert("\(ep.dubbingId)|s\(ep.season)e\(ep.episode)")
            seasonEpisodeKeys.insert("\(ep.season)|\(ep.episode)")
        }
        return DownloadedEpisodeAvailability(exactKeys: exactKeys, seasonEpisodeKeys: seasonEpisodeKeys)
    }

    public func activeJob(for titleId: String, season: Int, episode: Int, dubbingId: String? = nil) -> DownloadJob? {
        jobs.first { job in
            guard job.titleId == titleId, job.season == season, job.episode == episode else { return false }
            if let dubbingId, job.dubbingId != dubbingId { return false }
            switch job.status {
            case .queued, .resolving, .downloading: return true
            default: return false
            }
        }
    }

    public func jobsForTitle(_ titleId: String) -> [DownloadJob] {
        jobs.filter { job in
            guard job.titleId == titleId else { return false }
            switch job.status {
            case .queued, .resolving, .downloading, .failed: return true
            default: return false
            }
        }
    }

    public func remainingEpisodesCount(for titleId: String, dubbingId: String? = nil) -> Int {
        jobs.filter { job in
            guard job.titleId == titleId else { return false }
            if let dubbingId, job.dubbingId != dubbingId { return false }
            switch job.status {
            case .queued, .resolving, .downloading: return true
            default: return false
            }
        }.count
    }

    public func offlineRecord(for titleId: String) -> OfflineTitleRecord? {
        offlineTitles.first(where: { $0.id == titleId })
    }

    /// Обновляет метаданные офлайн-снимка, когда пользователь открывает страницу этого тайтла онлайн.
    public func syncOnlineDetailMetadata(_ detail: MediaDetail) {
        guard let idx = offlineTitles.firstIndex(where: { $0.id == detail.item.id }) else { return }
        offlineTitles[idx].detailSnapshot = detail
        offlineTitles[idx].updatedAt = Date()
        OfflineDownloadsStore.save(offlineTitles, in: resolveDownloadDirectory())
    }

    /// Ставит в очередь скачивание ОДНОЙ серии или фильма.
    public func enqueueSingleDownload(
        detail: MediaDetail,
        season: Int,
        episode: Int,
        episodeTitle: String?,
        dubbingId: String,
        dubbingName: String,
        dubTrack: DubbingTrack?,
        quality: StreamQuality,
        preResolvedBundle: StreamBundle?,
        preferredCDNHost: String?
    ) {
        let key = DownloadedEpisodeRecord.makeKey(titleId: detail.item.id, dubbingId: dubbingId, season: season, episode: episode)
        if isEpisodeDownloaded(titleId: detail.item.id, season: season, episode: episode, dubbingId: dubbingId) {
            return
        }
        if jobs.contains(where: { job in
            guard job.id == key else { return false }
            switch job.status {
            case .queued, .resolving, .downloading: return true
            default: return false
            }
        }) {
            return
        }

        lastErrorBanner = nil
        let job = DownloadJob(
            titleId: detail.item.id,
            title: detail.item.title,
            isSeries: detail.isSeriesPlayer,
            season: season,
            episode: episode,
            episodeTitle: episodeTitle,
            dubbingId: dubbingId,
            dubbingName: dubbingName,
            quality: quality,
            posterURL: detail.item.posterURL,
            status: .queued
        )

        jobs.removeAll { $0.id == key }
        jobs.append(job)
        pendingQueue.append(QueuedRequest(
            job: job,
            detail: detail,
            dubTrack: dubTrack,
            preResolvedBundle: preResolvedBundle,
            preferredCDNHost: preferredCDNHost
        ))

        if !isProcessingQueue {
            Task { await processQueueLoop() }
        }
    }

    public func cancelJob(id: String) {
        pendingQueue.removeAll { $0.job.id == id }
        if activeJobId == id {
            activeDownloadTask?.cancel()
            activeDownloadTask = nil
        }
        jobs.removeAll { $0.id == id }
    }

    public func cancelAllJobs(for titleId: String) {
        pendingQueue.removeAll { $0.job.titleId == titleId }
        if let activeId = activeJobId, jobs.first(where: { $0.id == activeId })?.titleId == titleId {
            activeDownloadTask?.cancel()
            activeDownloadTask = nil
        }
        jobs.removeAll { $0.titleId == titleId }
    }

    public func deleteEpisode(_ episode: DownloadedEpisodeRecord) {
        let fm = FileManager.default
        let titleFolder = folderURL(for: episode.titleId)
        try? fm.removeItem(atPath: episode.localFilePath)
        for sub in episode.subtitleLocalPaths {
            try? fm.removeItem(atPath: sub.localFilePath)
        }
        verifiedEpisodeIds.remove(episode.id)

        guard let idx = offlineTitles.firstIndex(where: { $0.id == episode.titleId }) else { return }
        offlineTitles[idx].episodes.removeAll { $0.id == episode.id }

        let epParentDir = URL(fileURLWithPath: episode.localFilePath).deletingLastPathComponent().standardizedFileURL
        // Если в подпапке озвучки больше не осталось серий — аккуратно удаляем пустую папку озвучки
        if let titleFolder,
           epParentDir.path != titleFolder.standardizedFileURL.path,
           !offlineTitles[idx].episodes.contains(where: {
               URL(fileURLWithPath: $0.localFilePath).deletingLastPathComponent().standardizedFileURL.path == epParentDir.path
           }) {
            Self.removeDirectoryIfEffectivelyEmpty(epParentDir)
        }

        if offlineTitles[idx].episodes.isEmpty {
            if let poster = offlineTitles[idx].localPosterPath {
                try? fm.removeItem(atPath: poster)
            }
            if let titleFolder {
                try? fm.removeItem(at: titleFolder)
            } else {
                try? fm.removeItem(at: epParentDir)
            }
            offlineTitles.remove(at: idx)
        }
        OfflineDownloadsStore.save(offlineTitles, in: resolveDownloadDirectory())
    }

    public func deleteTitle(titleId: String) {
        cancelAllJobs(for: titleId)
        let titleFolder = folderURL(for: titleId)
        guard let idx = offlineTitles.firstIndex(where: { $0.id == titleId }) else { return }
        let rec = offlineTitles[idx]
        var folders = Set<URL>()
        for ep in rec.episodes {
            verifiedEpisodeIds.remove(ep.id)
            try? FileManager.default.removeItem(atPath: ep.localFilePath)
            for sub in ep.subtitleLocalPaths {
                try? FileManager.default.removeItem(atPath: sub.localFilePath)
            }
            folders.insert(URL(fileURLWithPath: ep.localFilePath).deletingLastPathComponent())
        }
        if let poster = rec.localPosterPath {
            try? FileManager.default.removeItem(atPath: poster)
        }
        for f in folders {
            try? FileManager.default.removeItem(at: f)
        }
        if let titleFolder {
            try? FileManager.default.removeItem(at: titleFolder)
        }
        offlineTitles.remove(at: idx)
        OfflineDownloadsStore.save(offlineTitles, in: resolveDownloadDirectory())
    }

    /// Возвращает корневую папку самого тайтла (`<Папка загрузок>/<Тайтл [id]>`), внутри которой лежат папки озвучек.
    public func folderURL(for titleId: String) -> URL? {
        guard let rec = offlineTitles.first(where: { $0.id == titleId }) else { return nil }
        let rootStdPath = resolveDownloadDirectory().standardizedFileURL.path

        if let poster = rec.localPosterPath {
            let posterDir = URL(fileURLWithPath: poster).deletingLastPathComponent().standardizedFileURL
            if FileManager.default.fileExists(atPath: posterDir.path) {
                return posterDir
            }
        }

        if let ep = rec.episodes.first {
            var candidate = URL(fileURLWithPath: ep.localFilePath).standardizedFileURL.deletingLastPathComponent()
            for _ in 0..<4 {
                let parentPath = candidate.deletingLastPathComponent().standardizedFileURL.path
                if parentPath == rootStdPath || parentPath == "/" || parentPath == candidate.path {
                    return candidate
                }
                candidate = candidate.deletingLastPathComponent()
            }
            return URL(fileURLWithPath: ep.localFilePath).deletingLastPathComponent()
        }
        return nil
    }

    private static func removeDirectoryIfEffectivelyEmpty(_ dir: URL) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
        let meaningful = items.filter { $0 != ".DS_Store" }
        if meaningful.isEmpty {
            try? fm.removeItem(at: dir)
        }
    }

    // MARK: - Последовательный цикл очереди (строго 1 загрузка одновременно)

    private func processQueueLoop() async {
        guard !isProcessingQueue else { return }
        isProcessingQueue = true
        defer {
            isProcessingQueue = false
            activeJobId = nil
        }

        while !pendingQueue.isEmpty {
            let req = pendingQueue.removeFirst()
            let jobId = req.job.id
            activeJobId = jobId
            updateJob(id: jobId) { $0.status = .resolving }

            do {
                guard let client = catalogClientProvider?() else {
                    throw CatalogClientError.networkFailure("Клиент каталога недоступен")
                }

                // 1. Получаем StreamBundle: переиспользуем уже открытый поток или делаем 1 вежливый запрос с паузой ≥ 4.5с
                let bundle: StreamBundle
                if let cached = req.preResolvedBundle, !cached.sources.isEmpty {
                    bundle = cached
                } else {
                    let elapsed = Date().timeIntervalSince(lastMirrorResolveAt)
                    if elapsed < 4.5 {
                        let waitSec = 4.5 - elapsed
                        try? await Task.sleep(nanoseconds: UInt64(waitSec * 1_000_000_000))
                    }
                    lastMirrorResolveAt = Date()
                    let fetched = try await client.fetchStreamWithSeasons(
                        titleId: req.detail.item.id,
                        translatorId: req.job.dubbingId,
                        dubbing: req.dubTrack,
                        isSeries: req.detail.isSeriesPlayer,
                        season: req.job.season,
                        episode: req.job.episode,
                        favs: req.detail.favsToken,
                        refererPageURL: req.detail.item.pageURL
                    )
                    bundle = fetched.bundle
                }

                // 2. Выбираем прямой .mp4 URL (предпочитаем выбранное качество, затем ближайшее доступное .mp4)
                guard let (resolvedQuality, mp4URL) = Self.pickMP4URL(
                    from: bundle,
                    requestedQuality: req.job.quality,
                    preferredHost: req.preferredCDNHost
                ) else {
                    throw CatalogClientError.streamUnavailable("Для этой озвучки не найден прямой MP4-поток для скачивания")
                }

                // 3. Подготавливаем структуру папок: <Папка загрузок>/<Тайтл [id]>/<Озвучка>/<Серия.mp4>
                let rootDir = resolveDownloadDirectory()
                let titleFolderName = Self.sanitizeFileName("\(req.detail.item.title) [\(req.detail.item.id)]")
                let titleDir = rootDir.appendingPathComponent(titleFolderName, isDirectory: true)
                let existingEpisodes = offlineTitles.first(where: { $0.id == req.detail.item.id })?.episodes ?? []
                let dubFolderName = OfflineDownloadsStore.dubbingFolderName(
                    dubbingName: req.job.dubbingName,
                    dubbingId: req.job.dubbingId,
                    existingEpisodes: existingEpisodes,
                    allDubbings: req.detail.dubbings
                )
                let dubDir = titleDir.appendingPathComponent(dubFolderName, isDirectory: true)
                try FileManager.default.createDirectory(at: dubDir, withIntermediateDirectories: true)

                let (ua, referer, _, _) = await client.playbackHTTPHeaders()
                let pageReferer = req.detail.item.pageURL.absoluteString.isEmpty ? referer : req.detail.item.pageURL.absoluteString

                // 4. Загружаем видеофайл с живым прогрессом
                updateJob(id: jobId) { $0.status = .downloading }
                let downloadedTempURL = try await downloadFile(
                    from: mp4URL,
                    userAgent: ua,
                    referer: pageReferer
                )

                let epPrefix = req.detail.isSeriesPlayer
                    ? String(format: "S%02dE%02d", req.job.season, req.job.episode)
                    : Self.sanitizeFileName(req.detail.item.title)
                let qualClean = Self.sanitizeFileName(resolvedQuality.rawValue)
                let destFileName = "\(epPrefix) [\(qualClean)].mp4"
                let destURL = dubDir.appendingPathComponent(destFileName)
                if FileManager.default.fileExists(atPath: destURL.path) {
                    try? FileManager.default.removeItem(at: destURL)
                }
                try FileManager.default.moveItem(at: downloadedTempURL, to: destURL)

                let fileSize = (try? FileManager.default.attributesOfItem(atPath: destURL.path)[.size] as? Int64) ?? 0

                // 5. Сохраняем общий постер в папку тайтла, а субтитры — в подпапку конкретной озвучки
                let posterPath = await saveOfflinePosterIfNeeded(
                    posterURL: req.detail.item.posterURL,
                    in: titleDir,
                    userAgent: ua,
                    referer: pageReferer
                )
                let savedSubs = await saveOfflineSubtitles(
                    tracks: bundle.subtitles,
                    prefix: epPrefix,
                    in: dubDir,
                    userAgent: ua,
                    referer: pageReferer
                )

                // 6. Записываем в индекс офлайн-тайтлов
                let epRecord = DownloadedEpisodeRecord(
                    id: jobId,
                    titleId: req.detail.item.id,
                    season: req.job.season,
                    episode: req.job.episode,
                    episodeTitle: req.job.episodeTitle,
                    dubbingId: req.job.dubbingId,
                    dubbingName: req.job.dubbingName,
                    quality: resolvedQuality,
                    localFilePath: destURL.path,
                    subtitleLocalPaths: savedSubs,
                    fileSizeBytes: fileSize,
                    downloadedAt: Date()
                )
                upsertOfflineRecord(detail: req.detail, posterPath: posterPath, episode: epRecord)

                jobs.removeAll { $0.id == jobId }
            } catch is CancellationError {
                jobs.removeAll { $0.id == jobId }
            } catch let urlErr as URLError where urlErr.code == .cancelled {
                jobs.removeAll { $0.id == jobId }
            } catch let clientErr as CatalogClientError {
                if case .antiBotChallenge = clientErr {
                    // Автоматическая остановка всей очереди при любом предупреждении/403/429 от HDRezka
                    lastErrorBanner = "Очередь загрузок остановлена для защиты аккаунта (требуется проверка зеркала)."
                    pendingQueue.removeAll()
                    updateJob(id: jobId) { $0.status = .failed(clientErr.localizedDescription) }
                    break
                } else {
                    lastErrorBanner = clientErr.localizedDescription
                    updateJob(id: jobId) { $0.status = .failed(clientErr.localizedDescription) }
                }
            } catch {
                lastErrorBanner = "Ошибка скачивания: \(error.localizedDescription)"
                updateJob(id: jobId) { $0.status = .failed(error.localizedDescription) }
            }
        }
    }

    private func upsertOfflineRecord(detail: MediaDetail, posterPath: String?, episode: DownloadedEpisodeRecord) {
        verifiedEpisodeIds.insert(episode.id)
        if let idx = offlineTitles.firstIndex(where: { $0.id == detail.item.id }) {
            offlineTitles[idx].detailSnapshot = detail
            if let posterPath { offlineTitles[idx].localPosterPath = posterPath }
            offlineTitles[idx].episodes.removeAll { $0.id == episode.id }
            offlineTitles[idx].episodes.append(episode)
            offlineTitles[idx].episodes.sort {
                if $0.season != $1.season { return $0.season < $1.season }
                if $0.episode != $1.episode { return $0.episode < $1.episode }
                return $0.dubbingName < $1.dubbingName
            }
            offlineTitles[idx].updatedAt = Date()
        } else {
            let rec = OfflineTitleRecord(
                id: detail.item.id,
                detailSnapshot: detail,
                localPosterPath: posterPath,
                episodes: [episode],
                updatedAt: Date()
            )
            offlineTitles.insert(rec, at: 0)
        }
        OfflineDownloadsStore.save(offlineTitles, in: resolveDownloadDirectory())
    }

    private func updateJob(id: String, mutate: (inout DownloadJob) -> Void) {
        guard let idx = jobs.firstIndex(where: { $0.id == id }) else { return }
        mutate(&jobs[idx])
    }

    private func downloadFile(from url: URL, userAgent: String, referer: String) async throws -> URL {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(referer, forHTTPHeaderField: "Referer")

        return try await withCheckedThrowingContinuation { continuation in
            self.activeDownloadContinuation = continuation
            self.activeDownloadTempURL = nil
            let task = self.downloadSession.downloadTask(with: request)
            self.activeDownloadTask = task
            task.resume()
        }
    }

    private func saveOfflinePosterIfNeeded(posterURL: URL?, in dir: URL, userAgent: String, referer: String) async -> String? {
        let dest = dir.appendingPathComponent("poster.jpg")
        if FileManager.default.fileExists(atPath: dest.path) {
            return dest.path
        }
        guard let posterURL else { return nil }
        var req = URLRequest(url: posterURL, timeoutInterval: 15)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if posterURL.host?.lowercased().contains("rezka") == true {
            req.setValue(referer, forHTTPHeaderField: "Referer")
        }
        if let (data, resp) = try? await URLSession.shared.data(for: req),
           let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
           !data.isEmpty {
            try? data.write(to: dest, options: .atomic)
            return dest.path
        }
        return nil
    }

    private func saveOfflineSubtitles(
        tracks: [SubtitleTrack],
        prefix: String,
        in dir: URL,
        userAgent: String,
        referer: String
    ) async -> [DownloadedSubtitleRecord] {
        var saved: [DownloadedSubtitleRecord] = []
        for (idx, track) in tracks.prefix(6).enumerated() {
            var req = URLRequest(url: track.url, timeoutInterval: 15)
            req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            req.setValue(referer, forHTTPHeaderField: "Referer")
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
               !data.isEmpty {
                let ext = track.url.pathExtension.isEmpty ? "vtt" : track.url.pathExtension
                let safeLang = Self.sanitizeFileName(track.language)
                let fileURL = dir.appendingPathComponent("\(prefix)_sub\(idx)_\(safeLang).\(ext)")
                try? data.write(to: fileURL, options: .atomic)
                saved.append(DownloadedSubtitleRecord(language: track.language, localFilePath: fileURL.path))
            }
        }
        return saved
    }

    private static func pickMP4URL(
        from bundle: StreamBundle,
        requestedQuality: StreamQuality,
        preferredHost: String?
    ) -> (StreamQuality, URL)? {
        let sorted = bundle.sources.sorted { $0.quality > $1.quality }
        let ordered: [StreamSource] = {
            if requestedQuality == .auto {
                return sorted
            }
            let exact = sorted.filter { $0.quality == requestedQuality }
            let lower = sorted.filter { $0.quality < requestedQuality }
            let higher = sorted.filter { $0.quality > requestedQuality }.reversed()
            return exact + lower + higher
        }()

        for src in ordered {
            let candidates = src.allCandidateURLs
            if let host = preferredHost?.lowercased(),
               let match = candidates.first(where: { $0.pathExtension.lowercased() == "mp4" && $0.host?.lowercased() == host }) {
                return (src.quality, match)
            }
            if let anyMP4 = candidates.first(where: { $0.pathExtension.lowercased() == "mp4" }) {
                return (src.quality, anyMP4)
            }
        }
        return nil
    }

    private static func sanitizeFileName(_ raw: String) -> String {
        let cleaned = OfflineDownloadsStore.sanitizeFileName(raw)
        return cleaned == "Озвучка" ? "video" : cleaned
    }
}

extension DownloadManager: URLSessionDownloadDelegate {
    nonisolated public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let now = CFAbsoluteTimeGetCurrent()
        Task { @MainActor [weak self] in
            guard let self, let jobId = self.activeJobId else { return }
            if now - self.lastProgressEmitAt < 0.12 && totalBytesWritten < totalBytesExpectedToWrite {
                return
            }
            self.lastProgressEmitAt = now
            let fraction: Double = totalBytesExpectedToWrite > 0
                ? min(1.0, max(0.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
                : 0
            self.updateJob(id: jobId) { job in
                job.status = .downloading
                job.bytesDownloaded = totalBytesWritten
                job.totalBytes = max(0, totalBytesExpectedToWrite)
                job.progress = fraction
            }
        }
    }

    nonisolated public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        // Копируем во временный файл синхронно ДО возврата из делегата (иначе URLSession удалит location!)
        let tmpCopy = FileManager.default.temporaryDirectory
            .appendingPathComponent("rezkaglass_dl_\(UUID().uuidString).mp4")
        let moveError: Error?
        do {
            try FileManager.default.copyItem(at: location, to: tmpCopy)
            moveError = nil
        } catch {
            moveError = error
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            if let moveError {
                self.activeDownloadTempURL = nil
                if let cont = self.activeDownloadContinuation {
                    self.activeDownloadContinuation = nil
                    cont.resume(throwing: moveError)
                }
            } else {
                self.activeDownloadTempURL = tmpCopy
            }
        }
    }

    nonisolated public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        let statusCode = (task.response as? HTTPURLResponse)?.statusCode
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.activeDownloadTask = nil
            guard let cont = self.activeDownloadContinuation else { return }
            self.activeDownloadContinuation = nil

            if let error {
                if let tmp = self.activeDownloadTempURL {
                    try? FileManager.default.removeItem(at: tmp)
                    self.activeDownloadTempURL = nil
                }
                cont.resume(throwing: error)
                return
            }
            if let statusCode, statusCode == 403 || statusCode == 429 {
                if let tmp = self.activeDownloadTempURL {
                    try? FileManager.default.removeItem(at: tmp)
                    self.activeDownloadTempURL = nil
                }
                cont.resume(throwing: CatalogClientError.antiBotChallenge(url: task.originalRequest?.url ?? URL(string: "https://rezka.ag")!))
                return
            }
            if let statusCode, !(200..<300).contains(statusCode) {
                if let tmp = self.activeDownloadTempURL {
                    try? FileManager.default.removeItem(at: tmp)
                    self.activeDownloadTempURL = nil
                }
                cont.resume(throwing: CatalogClientError.httpStatus(statusCode))
                return
            }
            if let tmp = self.activeDownloadTempURL {
                self.activeDownloadTempURL = nil
                cont.resume(returning: tmp)
            } else {
                cont.resume(throwing: CatalogClientError.networkFailure("Файл загрузки не найден"))
            }
        }
    }
}
