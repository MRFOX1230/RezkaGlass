import Foundation
import AppKit
import AVFoundation
import RezkaCore

/// Быстрый генератор превью-кадров при наведении на шкалу времени (scrubbing preview):
/// - Использует самый лёгкий прямой `.mp4` из `StreamBundle` (`360p → 480p`), чтобы один короткий HTTP Range-запрос
///   отдавал ближайший keyframe за ~40–120 мс без влияния на основной поток `libmpv`.
/// - Кэширует кадры с шагом 4 секунды в `NSCache` (до 150 кадров), при повторном наведении показ мгновенный (0 мс).
public final class ScrubPreviewGenerator: @unchecked Sendable {
    public static let shared = ScrubPreviewGenerator()

    private let cache = NSCache<NSString, NSImage>()
    private let lock = NSLock()
    private var currentURL: URL?
    private var currentAsset: AVURLAsset?
    private var currentGenerator: AVAssetImageGenerator?
    private var currentHeadersSignature: String = ""

    private init() {
        cache.countLimit = 150
        cache.totalCostLimit = 24 * 1024 * 1024
    }

    public static func bucketSeconds(for time: Double) -> Int {
        max(0, Int((time / 4.0).rounded()) * 4)
    }

    /// Выбирает самый быстрый лёгкий `.mp4` для превью из текущего `StreamBundle` (приоритет — локальный файл на диске).
    public static func previewURL(from bundle: StreamBundle?, fallbackURL: URL?) -> URL? {
        if let fallbackURL, fallbackURL.isFileURL {
            return fallbackURL
        }
        if let bundle, !bundle.sources.isEmpty {
            if let localMP4 = bundle.sources.compactMap(\.mp4URL).first(where: \.isFileURL) {
                return localMP4
            }
            let lowestFirst = bundle.sources.sorted { $0.quality < $1.quality }
            for src in lowestFirst {
                if let mp4 = src.allCandidateURLs.first(where: { $0.pathExtension.lowercased() == "mp4" }) {
                    return mp4
                }
            }
            if let first = lowestFirst.first?.allCandidateURLs.first {
                return first
            }
        }
        return fallbackURL
    }

    public func cachedFrame(for url: URL, at seconds: Double) -> NSImage? {
        let bucket = Self.bucketSeconds(for: seconds)
        let key = "\(url.absoluteString)|\(bucket)" as NSString
        return cache.object(forKey: key)
    }

    public func frame(
        for url: URL,
        headers: [String: String],
        at seconds: Double
    ) async -> NSImage? {
        let bucket = Self.bucketSeconds(for: seconds)
        let key = "\(url.absoluteString)|\(bucket)" as NSString
        if let mem = cache.object(forKey: key) {
            return mem
        }

        let generator = resolveGenerator(for: url, headers: headers)
        let targetTime = CMTime(seconds: Double(bucket), preferredTimescale: 600)

        return await withCheckedContinuation { continuation in
            var resumed = false
            generator.generateCGImageAsynchronously(for: targetTime) { [weak self] cgImage, _, _ in
                guard !resumed else { return }
                resumed = true
                guard let cgImage else {
                    continuation.resume(returning: nil)
                    return
                }
                let img = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                let cost = cgImage.width * cgImage.height * 4
                self?.cache.setObject(img, forKey: key, cost: cost)
                continuation.resume(returning: img)
            }
        }
    }

    private func resolveGenerator(for url: URL, headers: [String: String]) -> AVAssetImageGenerator {
        let sig = headers.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ";")
        return lock.withLock {
            if currentURL == url && currentHeadersSignature == sig, let gen = currentGenerator {
                return gen
            }
            currentGenerator?.cancelAllCGImageGeneration()
            let options: [String: Any] = headers.isEmpty
                ? [:]
                : ["AVURLAssetHTTPHeaderFieldsKey": headers]
            let asset = AVURLAsset(url: url, options: options)
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 240, height: 135)
            // Быстрый захват ближайшего keyframe без перекодирования лишних P/B-кадров
            gen.requestedTimeToleranceBefore = CMTime(seconds: 3.0, preferredTimescale: 600)
            gen.requestedTimeToleranceAfter = CMTime(seconds: 3.0, preferredTimescale: 600)

            currentURL = url
            currentHeadersSignature = sig
            currentAsset = asset
            currentGenerator = gen
            return gen
        }
    }
}
