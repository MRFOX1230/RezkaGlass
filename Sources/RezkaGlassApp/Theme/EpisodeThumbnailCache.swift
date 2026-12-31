import Foundation
import AppKit
import AVFoundation
import CryptoKit

/// Двухуровневый кэш миниатюр серий (`16:9`, кадр на ~30% длительности видео):
/// - Хранит готовые JPEG в `Library/Caches/RezkaGlass/EpisodeThumbs` и в `NSCache`.
/// - Ограничивает параллелизм (до 3 одновременных извлечений), чтобы не перегружать CDN и сеть.
/// - Использует HTTP range-запрос одного ключевого кадра через `AVAssetImageGenerator` — быстро и без влияния на `libmpv`.
public final class EpisodeThumbnailCache: @unchecked Sendable {
    public static let shared = EpisodeThumbnailCache()

    private let memoryCache = NSCache<NSString, NSImage>()
    private let diskDirectory: URL
    private let lock = NSLock()
    private var inFlight: [String: Task<NSImage?, Never>] = [:]
    /// Строго 1 извлечение миниатюры одновременно с вежливой паузой,
    /// чтобы открытие панели серий никогда не создавало пачку параллельных запросов к `/ajax/get_cdn_series/`.
    private let semaphore = AsyncConcurrencyLimiter(limit: 1)

    private init() {
        memoryCache.countLimit = 180
        memoryCache.totalCostLimit = 36 * 1024 * 1024
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        self.diskDirectory = caches.appendingPathComponent("RezkaGlass/EpisodeThumbs", isDirectory: true)
        try? FileManager.default.createDirectory(at: diskDirectory, withIntermediateDirectories: true)
    }

    public func cacheKey(titleId: String, season: Int, episode: Int) -> String {
        "\(titleId)_s\(season)_e\(episode)"
    }

    public func cachedThumbnail(titleId: String, season: Int, episode: Int) -> NSImage? {
        let key = cacheKey(titleId: titleId, season: season, episode: episode) as NSString
        return memoryCache.object(forKey: key)
    }

    public func thumbnail(
        titleId: String,
        season: Int,
        episode: Int,
        approxDurationSeconds: Double = 0,
        resolveStream: @escaping @Sendable () async -> (url: URL, headers: [String: String])?
    ) async -> NSImage? {
        let keyStr = cacheKey(titleId: titleId, season: season, episode: episode)
        let nsKey = keyStr as NSString

        if let mem = memoryCache.object(forKey: nsKey) {
            return mem
        }

        let existing: Task<NSImage?, Never>? = lock.withLock { inFlight[keyStr] }
        if let existing {
            return await existing.value
        }

        let task = Task.detached(priority: .utility) { [weak self] () -> NSImage? in
            guard let self else { return nil }
            defer {
                self.lock.withLock {
                    _ = self.inFlight.removeValue(forKey: keyStr)
                }
            }

            let fileURL = self.diskFileURL(forKey: keyStr)
            if let data = try? Data(contentsOf: fileURL), let img = NSImage(data: data) {
                self.memoryCache.setObject(img, forKey: nsKey, cost: data.count)
                return img
            }

            await self.semaphore.acquire()
            defer {
                Task {
                    try? await Task.sleep(nanoseconds: 850_000_000)
                    await self.semaphore.release()
                }
            }

            if Task.isCancelled { return nil }
            guard let resolved = await resolveStream() else { return nil }
            if Task.isCancelled { return nil }

            var options: [String: Any] = [:]
            if !resolved.headers.isEmpty {
                options["AVURLAssetHTTPHeaderFieldsKey"] = resolved.headers
            }
            let asset = AVURLAsset(url: resolved.url, options: options)

            var durationSeconds: Double = approxDurationSeconds
            if durationSeconds <= 30 {
                if let loadedDur = try? await asset.load(.duration) {
                    let secs = CMTimeGetSeconds(loadedDur)
                    if secs.isFinite && secs > 10 {
                        durationSeconds = secs
                    }
                }
            }
            let targetSec = durationSeconds > 10 ? (durationSeconds * 0.30) : 240.0
            let targetTime = CMTime(seconds: targetSec, preferredTimescale: 600)

            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 240, height: 135)
            // Максимальный допуск берёт ближайший ключевой кадр за 1 range-запрос без декодирования всей GOP
            generator.requestedTimeToleranceBefore = CMTime(seconds: 60, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 60, preferredTimescale: 600)

            guard let cgFrame = try? await generator.image(at: targetTime).image else {
                return nil
            }

            let nsImage = NSImage(cgImage: cgFrame, size: NSSize(width: cgFrame.width, height: cgFrame.height))
            let rep = NSBitmapImageRep(cgImage: cgFrame)
            if let jpegData = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.70]) {
                try? jpegData.write(to: fileURL, options: .atomic)
                self.memoryCache.setObject(nsImage, forKey: nsKey, cost: jpegData.count)
            } else {
                self.memoryCache.setObject(nsImage, forKey: nsKey, cost: cgFrame.width * cgFrame.height * 4)
            }
            return nsImage
        }

        lock.withLock {
            inFlight[keyStr] = task
        }
        return await task.value
    }

    private func diskFileURL(forKey key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return diskDirectory.appendingPathComponent(hex + ".jpg")
    }
}

private actor AsyncConcurrencyLimiter {
    private var available: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) {
        self.available = max(1, limit)
    }

    func acquire() async {
        if available > 0 {
            available -= 1
            return
        }
        await withCheckedContinuation { cont in
            waiters.append(cont)
        }
    }

    func release() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            available += 1
        }
    }
}
