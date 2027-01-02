import CryptoKit
import Foundation
import GemmaEmbed
import RezkaCore

/// Локальный нейросетевой сервис семантических эмбеддингов на базе Google EmbeddingGemma 2 (Metal GPU, Apple Silicon).
/// - Модель `embeddinggemma-2-Q8_0.gguf` (~310 МБ) поставляется прямо внутри приложения (`Contents/Resources/Models`).
/// - Персистентный кэш 256-мерных Matryoshka-векторов на диске (повторные запросы = 0 мс).
/// - Автоматическая выгрузка весов из VRAM/RAM через 60 с простоя, чтобы не отнимать память у libmpv.
@MainActor
public final class SemanticEmbeddingService: ObservableObject {

    public enum State: Equatable {
        case notDownloaded
        case downloading(progress: Double)
        case loadingModel
        case ready(cachedCount: Int)
        case embedding(done: Int, total: Int)
        case error(String)

        public var isBusy: Bool {
            switch self {
            case .downloading, .loadingModel, .embedding: return true
            default: return false
            }
        }
    }

    @Published public private(set) var state: State = .notDownloaded
    @Published public private(set) var isModelDownloaded: Bool = false
    @Published public private(set) var cachedVectorCount: Int = 0
    @Published public private(set) var modelFileSizeMB: Int = 0

    private static let modelURL = URL(string: "https://huggingface.co/ggml-org/embeddinggemma-2-GGUF/resolve/main/embeddinggemma-2-Q8_0.gguf")!
    private static let embeddingDimensions = 256
    private static let maxCachedVectors = 8_000
    private static let idleUnloadSeconds: UInt64 = 60

    private let storageDir: URL
    private let modelFileURL: URL
    private let isBundledModel: Bool
    private let cacheFileURL: URL

    private var loadedModel: EmbeddingModel?
    private var downloadTask: Task<Void, Never>?
    private var idleUnloadTask: Task<Void, Never>?
    private var vectorCache: [String: [Float]] = [:]
    private var cacheLoaded: Bool = false
    private let cacheIOQueue = DispatchQueue(label: "com.rezkaglass.gemmaembed.cache", qos: .utility)

    public init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = appSupport.appendingPathComponent("RezkaGlass/EmbeddingGemma2", isDirectory: true)
        self.storageDir = dir
        let legacyModelURL = dir.appendingPathComponent("embeddinggemma-2-Q8_0.gguf")
        if let bundled = Self.bundledModelURL() {
            self.modelFileURL = bundled
            self.isBundledModel = true
        } else {
            self.modelFileURL = legacyModelURL
            self.isBundledModel = false
        }
        self.cacheFileURL = dir.appendingPathComponent("vectors_256d_v1.json")

        refreshLocalStatus()
        loadCacheInBackground()
    }

    /// Ищет веса модели во встроенных ресурсах приложения (`Contents/Resources/Models/EmbeddingGemma2`).
    private static func bundledModelURL() -> URL? {
        let fm = FileManager.default
        let candidates: [URL?] = [
            Bundle.main.url(
                forResource: "embeddinggemma-2-Q8_0",
                withExtension: "gguf",
                subdirectory: "Models/EmbeddingGemma2"
            ),
            Bundle.main.url(forResource: "embeddinggemma-2-Q8_0", withExtension: "gguf")
        ]
        for case let url? in candidates where fm.fileExists(atPath: url.path) {
            return url
        }
        return nil
    }

    public func refreshLocalStatus() {
        if let attrs = try? FileManager.default.attributesOfItem(atPath: modelFileURL.path),
           let size = attrs[.size] as? NSNumber,
           size.int64Value > 250_000_000 {
            isModelDownloaded = true
            modelFileSizeMB = Int((Double(size.int64Value) / 1_048_576.0).rounded())
            if !state.isBusy {
                state = .ready(cachedCount: cachedVectorCount)
            }
        } else {
            isModelDownloaded = false
            modelFileSizeMB = 0
            if !state.isBusy {
                state = .notDownloaded
            }
        }
    }

    /// Запасной путь загрузки `embeddinggemma-2-Q8_0.gguf`, если модель почему-то отсутствует во встроенных ресурсах.
    public func downloadModel(onComplete: (() -> Void)? = nil) {
        guard !state.isBusy else { return }
        if isModelDownloaded {
            state = .ready(cachedCount: cachedVectorCount)
            onComplete?()
            return
        }

        downloadTask?.cancel()
        downloadTask = Task { [weak self] in
            guard let self else { return }
            do {
                try FileManager.default.createDirectory(at: self.storageDir, withIntermediateDirectories: true)
                self.state = .downloading(progress: 0)

                let tmpURL = try await FastFileDownloader.download(from: Self.modelURL) { [weak self] frac in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if case .downloading = self.state {
                            self.state = .downloading(progress: frac)
                        }
                    }
                }

                if Task.isCancelled {
                    try? FileManager.default.removeItem(at: tmpURL)
                    self.state = .notDownloaded
                    return
                }

                let dest = self.modelFileURL
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.moveItem(at: tmpURL, to: dest)

                self.refreshLocalStatus()
                self.state = .ready(cachedCount: self.cachedVectorCount)
                onComplete?()
            } catch is CancellationError {
                self.state = self.isModelDownloaded ? .ready(cachedCount: self.cachedVectorCount) : .notDownloaded
            } catch {
                self.state = .error("Ошибка загрузки модели: \(error.localizedDescription)")
            }
        }
    }

    public func cancelDownload() {
        downloadTask?.cancel()
        downloadTask = nil
        if !isModelDownloaded {
            state = .notDownloaded
        } else {
            state = .ready(cachedCount: cachedVectorCount)
        }
    }

    /// Удаляет веса модели и очищает векторный кэш.
    public func deleteModelAndCache() {
        downloadTask?.cancel()
        downloadTask = nil
        idleUnloadTask?.cancel()
        idleUnloadTask = nil
        loadedModel = nil
        vectorCache.removeAll()
        cachedVectorCount = 0
        if !isBundledModel {
            try? FileManager.default.removeItem(at: modelFileURL)
        }
        try? FileManager.default.removeItem(at: cacheFileURL)
        refreshLocalStatus()
    }

    /// Выгружает модель из VRAM/RAM (кэш векторов на диске сохраняется).
    public func unloadModelFromMemory() {
        idleUnloadTask?.cancel()
        idleUnloadTask = nil
        loadedModel = nil
    }

    /// Вычисляет 256-мерные L2-нормализованные векторы для словаря `(key, text)`.
    /// Уже посчитанные тексты берутся мгновенно из кэша; новые прогоняются одним GPU-батчем на Metal.
    public func embedTexts(_ items: [(key: String, text: String)]) async -> [String: [Float]] {
        guard isModelDownloaded, !items.isEmpty else { return [:] }

        await ensureCacheLoaded()

        var result: [String: [Float]] = [:]
        result.reserveCapacity(items.count)

        var missing: [(key: String, hash: String, text: String)] = []
        var seenMissingHashes = Set<String>()

        for item in items {
            let trimmed = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let h = Self.hashText(trimmed)
            if let cached = vectorCache[h], cached.count == Self.embeddingDimensions {
                result[item.key] = cached
            } else {
                if seenMissingHashes.insert(h).inserted {
                    missing.append((item.key, h, trimmed))
                } else {
                    missing.append((item.key, h, trimmed))
                }
            }
        }

        guard !missing.isEmpty else {
            return result
        }

        // Уникальные тексты для GPU-батча
        var uniqueOrder: [(hash: String, text: String)] = []
        var uniqueSet = Set<String>()
        for m in missing where uniqueSet.insert(m.hash).inserted {
            uniqueOrder.append((m.hash, m.text))
        }

        do {
            let model = try await loadOrGetModel()
            let total = uniqueOrder.count
            state = .embedding(done: 0, total: total)

            let options = EmbedOptions(
                task: .similarity,
                maxTokens: 256,
                dimensions: Self.embeddingDimensions,
                normalise: true
            )

            let textsToEmbed = uniqueOrder.map(\.text)
            let embeddings = try await model.embed(textsToEmbed, options: options) { [weak self] progress in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if case .embedding = self.state {
                        self.state = .embedding(done: progress.completedTexts, total: progress.totalTexts)
                    }
                }
            }

            for (idx, emb) in embeddings.enumerated() where idx < uniqueOrder.count {
                let h = uniqueOrder[idx].hash
                vectorCache[h] = emb.vector
            }

            for m in missing {
                if let vec = vectorCache[m.hash] {
                    result[m.key] = vec
                }
            }

            // Ограничиваем размер кэша
            if vectorCache.count > Self.maxCachedVectors {
                let excess = vectorCache.count - Self.maxCachedVectors
                for k in vectorCache.keys.prefix(excess) {
                    vectorCache.removeValue(forKey: k)
                }
            }

            cachedVectorCount = vectorCache.count
            saveCacheInBackground()
            state = .ready(cachedCount: cachedVectorCount)
            scheduleIdleUnload()
        } catch is CancellationError {
            state = .ready(cachedCount: cachedVectorCount)
        } catch {
            state = .error("Ошибка EmbeddingGemma 2: \(error.localizedDescription)")
        }

        return result
    }

    // MARK: - Private

    private func loadOrGetModel() async throws -> EmbeddingModel {
        idleUnloadTask?.cancel()
        idleUnloadTask = nil
        if let loadedModel {
            return loadedModel
        }
        state = .loadingModel
        let model = try await EmbeddingModel.load(
            from: modelFileURL,
            options: LoadOptions(autotune: false, computeFileHash: false)
        )
        self.loadedModel = model
        return model
    }

    private func scheduleIdleUnload() {
        idleUnloadTask?.cancel()
        idleUnloadTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.idleUnloadSeconds * 1_000_000_000)
            guard !Task.isCancelled else { return }
            self?.loadedModel = nil
        }
    }

    private func loadCacheInBackground() {
        let url = cacheFileURL
        cacheIOQueue.async { [weak self] in
            let loaded: [String: [Float]]
            if let data = try? Data(contentsOf: url),
               let decoded = try? JSONDecoder().decode([String: [Float]].self, from: data) {
                loaded = decoded
            } else {
                loaded = [:]
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if !self.cacheLoaded {
                    self.vectorCache = loaded
                    self.cacheLoaded = true
                    self.cachedVectorCount = loaded.count
                    if self.isModelDownloaded && !self.state.isBusy {
                        self.state = .ready(cachedCount: loaded.count)
                    }
                }
            }
        }
    }

    private func ensureCacheLoaded() async {
        if cacheLoaded { return }
        let url = cacheFileURL
        let loaded: [String: [Float]] = await withCheckedContinuation { cont in
            cacheIOQueue.async {
                if let data = try? Data(contentsOf: url),
                   let decoded = try? JSONDecoder().decode([String: [Float]].self, from: data) {
                    cont.resume(returning: decoded)
                } else {
                    cont.resume(returning: [:])
                }
            }
        }
        if !cacheLoaded {
            vectorCache = loaded
            cacheLoaded = true
            cachedVectorCount = loaded.count
        }
    }

    private func saveCacheInBackground() {
        let snapshot = vectorCache
        let url = cacheFileURL
        let dir = storageDir
        cacheIOQueue.async {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    private static func hashText(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}
