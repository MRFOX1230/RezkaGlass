import Foundation
import AVFoundation
import TinyASR

/// Локальный офлайн-движок голосового поиска на базе **Telegram TinyASR** (`en-ru-uk`, INT4 Zipformer + Silero VAD).
/// - Работает 100% на устройстве (Apple Silicon ~120× realtime, аудио никуда не отправляется).
/// - Компактная модель (~38 МБ) поставляется прямо внутри приложения (`Contents/Resources/Models/TinyASR`),
///   поэтому голосовой поиск работает сразу, без доустановки (сетевой fallback оставлен на случай отсутствия ресурсов).
/// - Захватывает микрофон через `AVAudioEngine`, конвертирует в 16 kHz mono Float32 и стримит текст в реальном времени.
@MainActor
public final class TinyASRVoiceSearchService: ObservableObject {
    public enum VoiceState: Equatable {
        case idle
        case downloadingModel(progress: Double, stage: String)
        case loadingModel
        case listening(partialText: String, level: Float)
        case finalizing
        case error(String)

        public var isListening: Bool {
            if case .listening = self { return true }
            return false
        }

        public var isBusy: Bool {
            switch self {
            case .downloadingModel, .loadingModel, .listening, .finalizing:
                return true
            case .idle, .error:
                return false
            }
        }
    }

    @Published public private(set) var state: VoiceState = .idle

    private static let modelPackName = "en-ru-uk"
    private static let hfBase = "https://huggingface.co/TelegramMessenger/TinyASR/resolve/0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239/models"
    private static let ghMirrorBase = "https://github.com/NousResearch/hermes-asr/releases/download/models-0b8ad96c"

    private final class WorkerState: @unchecked Sendable {
        var activeRecognizer: TinyASR.StreamingRecognizer?
        var committedWords: [TinyASR.Word] = []
        var openWords: [TinyASR.Word] = []
        var pendingSamples: [Float] = []

        func reset(recognizer: TinyASR.StreamingRecognizer? = nil) {
            activeRecognizer = recognizer
            committedWords = []
            openWords = []
            pendingSamples = []
        }

        @discardableResult
        func applyEvents(_ events: [TinyASR.RecognitionEvent]) -> Bool {
            var eouTriggered = false
            for event in events {
                switch event.type {
                case "commit":
                    if let words = event.words {
                        committedWords.append(contentsOf: words)
                    }
                    openWords = []
                case "replace":
                    if let words = event.words {
                        committedWords = words
                    }
                    openWords = []
                case "partial":
                    openWords = (event.open ?? []) + (event.tail ?? [])
                case "eou":
                    if let p = event.p, p >= 0.78 {
                        eouTriggered = true
                    }
                default:
                    break
                }
            }
            return eouTriggered
        }

        var renderedText: String {
            TinyASR.Word.render(committedWords + openWords)
        }
    }

    private let workQueue = DispatchQueue(label: "com.rezkaglass.tinyasr.worker", qos: .userInitiated)
    private let worker = WorkerState()
    private var loadedModel: TinyASR.Model?
    private var audioEngine: AVAudioEngine?
    private var setupTask: Task<Void, Never>?
    private var silenceTimer: Task<Void, Never>?
    private var onTranscriptCallback: ((String, Bool) -> Void)?

    private var lastSpeechActivityAt: Date = Date()
    private var hasHeardAnyWords: Bool = false

    public init() {}

    /// Каталог со встроенными моделями TinyASR внутри `.app` (если ресурсы на месте).
    private static var bundledModelsDirectory: URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let resourceURL = Bundle.main.resourceURL {
            candidates.append(resourceURL.appendingPathComponent("Models/TinyASR", isDirectory: true))
        }
        candidates.append(Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Models/TinyASR", isDirectory: true))
        for dir in candidates {
            let asr = dir.appendingPathComponent("\(modelPackName).tzf")
            let vad = dir.appendingPathComponent("silero_vad.onnx")
            if fm.fileExists(atPath: asr.path), fm.fileExists(atPath: vad.path) {
                return dir
            }
        }
        return nil
    }

    public static var modelsDirectory: URL {
        if let bundled = bundledModelsDirectory {
            return bundled
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = appSupport.appendingPathComponent("RezkaGlass/TinyASR", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static var asrModelURL: URL {
        modelsDirectory.appendingPathComponent("\(modelPackName).tzf")
    }

    private static var vadModelURL: URL {
        modelsDirectory.appendingPathComponent("silero_vad.onnx")
    }

    public var isModelDownloaded: Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: Self.asrModelURL.path)
            && fm.fileExists(atPath: Self.vadModelURL.path)
    }

    /// Переключает голосовой поиск: запускает (при необходимости скачав модель) или завершает запись.
    public func toggleListening(onTranscript: @escaping (String, Bool) -> Void) {
        switch state {
        case .listening:
            stopListening(commitFinal: true)
        case .downloadingModel, .loadingModel, .finalizing:
            cancel()
        case .idle, .error:
            startListening(onTranscript: onTranscript)
        }
    }

    public func cancel() {
        setupTask?.cancel()
        setupTask = nil
        stopAudioCaptureOnly()
        silenceTimer?.cancel()
        silenceTimer = nil
        let worker = self.worker
        workQueue.async {
            worker.reset()
        }
        onTranscriptCallback = nil
        state = .idle
    }

    private func startListening(onTranscript: @escaping (String, Bool) -> Void) {
        self.onTranscriptCallback = onTranscript
        setupTask?.cancel()
        setupTask = Task { @MainActor [weak self] in
            guard let self else { return }

            // 1. Запрашиваем разрешение на микрофон
            let granted = await self.requestMicrophonePermission()
            guard !Task.isCancelled else { return }
            guard granted else {
                self.state = .error("Нет доступа к микрофону. Разрешите доступ в Системных настройках → Конфиденциальность → Микрофон.")
                return
            }

            // 2. Модель TinyASR уже встроена в приложение; скачиваем только если встроенных ресурсов нет
            if !self.isModelDownloaded {
                do {
                    try await self.downloadModelsIfNeeded()
                } catch {
                    guard !Task.isCancelled else { return }
                    self.state = .error("Не удалось скачать модель TinyASR: \(error.localizedDescription)")
                    return
                }
            }
            guard !Task.isCancelled else { return }

            // 3. Загружаем модель в память (один раз на сессию)
            let model: TinyASR.Model
            if let existing = self.loadedModel {
                model = existing
            } else {
                self.state = .loadingModel
                do {
                    let asrURL = Self.asrModelURL
                    let vadURL = Self.vadModelURL
                    let loaded = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<TinyASR.Model, Error>) in
                        self.workQueue.async {
                            do {
                                let m = try TinyASR.Model(asrURL: asrURL, vadURL: vadURL, threads: 4)
                                cont.resume(returning: m)
                            } catch {
                                cont.resume(throwing: error)
                            }
                        }
                    }
                    guard !Task.isCancelled else { return }
                    self.loadedModel = loaded
                    model = loaded
                } catch {
                    guard !Task.isCancelled else { return }
                    self.state = .error("Ошибка инициализации TinyASR: \(error.localizedDescription)")
                    return
                }
            }

            // 4. Создаём потоковую сессию и запускаем захват микрофона
            do {
                let recognizer = try model.makeStreamingRecognizer(language: "ru", beamWidth: 4, lowCPU: false)
                let worker = self.worker
                self.workQueue.async {
                    worker.reset(recognizer: recognizer)
                }
                self.lastSpeechActivityAt = Date()
                self.hasHeardAnyWords = false
                try self.startAudioEngine()
                self.state = .listening(partialText: "", level: 0)
                self.startSilenceWatchdog()
            } catch {
                self.stopAudioCaptureOnly()
                self.state = .error("Не удалось запустить микрофон: \(error.localizedDescription)")
            }
        }
    }

    public func stopListening(commitFinal: Bool = true) {
        silenceTimer?.cancel()
        silenceTimer = nil
        stopAudioCaptureOnly()

        let worker = self.worker
        guard commitFinal else {
            workQueue.async {
                worker.reset()
            }
            onTranscriptCallback = nil
            state = .idle
            return
        }

        state = .finalizing
        let callback = onTranscriptCallback
        onTranscriptCallback = nil

        workQueue.async { [weak self] in
            if let recognizer = worker.activeRecognizer {
                if !worker.pendingSamples.isEmpty {
                    let tail = worker.pendingSamples
                    worker.pendingSamples = []
                    if let tailEvents = try? recognizer.push(tail) {
                        worker.applyEvents(tailEvents)
                    }
                }
                if let finalEvents = try? recognizer.finish() {
                    worker.applyEvents(finalEvents)
                }
            }
            let rawFinal = Self.cleanSearchTranscript(worker.renderedText)
            worker.reset()

            Task { @MainActor [weak self] in
                self?.state = .idle
                if !rawFinal.isEmpty {
                    callback?(rawFinal, true)
                }
            }
        }
    }

    // MARK: - Захват микрофона (AVAudioEngine → 16 kHz mono Float32)

    private func startAudioEngine() throws {
        stopAudioCaptureOnly()
        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw NSError(domain: "TinyASRVoiceSearch", code: 1, userInfo: [NSLocalizedDescriptionKey: "Микрофон недоступен."])
        }

        guard let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw NSError(domain: "TinyASRVoiceSearch", code: 2, userInfo: [NSLocalizedDescriptionKey: "Не удалось настроить аудиоконвертер 16 кГц."])
        }

        let ratio = 16_000.0 / inputFormat.sampleRate
        inputNode.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { [weak self] buffer, _ in
            guard let self else { return }
            let outCapacity = AVAudioFrameCount(max(512, Int(ceil(Double(buffer.frameLength) * ratio)) + 64))
            guard let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity) else { return }

            var didProvideInput = false
            var convError: NSError?
            let status = converter.convert(to: converted, error: &convError) { _, outStatus in
                if didProvideInput {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                didProvideInput = true
                outStatus.pointee = .haveData
                return buffer
            }
            guard status != .error, convError == nil,
                  let channelData = converted.floatChannelData?[0] else { return }

            let count = Int(converted.frameLength)
            guard count > 0 else { return }

            var samples = [Float](repeating: 0, count: count)
            var sumSq: Float = 0
            for i in 0..<count {
                let raw = channelData[i]
                let clamped: Float = raw.isFinite ? min(1.0, max(-1.0, raw)) : 0
                samples[i] = clamped
                sumSq += clamped * clamped
            }
            let rms = sqrt(sumSq / Float(count))
            let normalizedLevel = min(1.0, max(0.0, rms * 6.5))

            self.enqueueSamples(samples, level: normalizedLevel)
        }

        engine.prepare()
        try engine.start()
        self.audioEngine = engine
    }

    private func stopAudioCaptureOnly() {
        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        audioEngine = nil
    }

    nonisolated private func enqueueSamples(_ samples: [Float], level: Float) {
        let worker = self.worker
        workQueue.async { [weak self] in
            guard let recognizer = worker.activeRecognizer else { return }
            worker.pendingSamples.append(contentsOf: samples)

            // 320 мс чанки (5120 сэмплов при 16 кГц) — оптимальный шаг для TinyASR Zipformer
            let chunkSize = 5120
            var shouldStopEOU = false
            var updatedText: String?

            while worker.pendingSamples.count >= chunkSize {
                let chunk = Array(worker.pendingSamples.prefix(chunkSize))
                worker.pendingSamples.removeFirst(chunkSize)
                if let events = try? recognizer.push(chunk) {
                    if worker.applyEvents(events) {
                        shouldStopEOU = true
                    }
                    updatedText = Self.cleanSearchTranscript(worker.renderedText)
                }
            }

            let textToReport = updatedText
            Task { @MainActor [weak self] in
                guard let self, case .listening(let prevText, _) = self.state else { return }
                let display = textToReport ?? prevText
                if display != prevText && !display.isEmpty {
                    self.hasHeardAnyWords = true
                    self.lastSpeechActivityAt = Date()
                    self.onTranscriptCallback?(display, false)
                } else if level > 0.14 {
                    self.lastSpeechActivityAt = Date()
                }
                self.state = .listening(partialText: display, level: level)

                if shouldStopEOU && self.hasHeardAnyWords {
                    self.stopListening(commitFinal: true)
                }
            }
        }
    }

    private func startSilenceWatchdog() {
        silenceTimer?.cancel()
        silenceTimer = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self, case .listening = self.state else { break }
                let silence = Date().timeIntervalSince(self.lastSpeechActivityAt)
                if self.hasHeardAnyWords && silence >= 1.7 {
                    self.stopListening(commitFinal: true)
                    break
                }
                if !self.hasHeardAnyWords && silence >= 7.0 {
                    self.stopListening(commitFinal: false)
                    break
                }
            }
        }
    }

    // MARK: - Загрузка моделей TinyASR (~36 МБ, однократно)

    private func downloadModelsIfNeeded() async throws {
        let files: [(name: String, dest: URL, weight: Double, baseOffset: Double)] = [
            ("silero_vad.onnx", Self.vadModelURL, 0.08, 0.0),
            ("\(Self.modelPackName).tzf", Self.asrModelURL, 0.92, 0.08)
        ]

        for entry in files {
            if FileManager.default.fileExists(atPath: entry.dest.path) {
                continue
            }
            let candidates = [
                URL(string: "\(Self.hfBase)/\(entry.name).gz")!,
                URL(string: "\(Self.ghMirrorBase)/\(entry.name).gz")!
            ]

            var lastError: Error?
            var downloaded = false

            for url in candidates {
                do {
                    try await downloadAndGunzip(
                        from: url,
                        to: entry.dest,
                        stage: entry.name == "silero_vad.onnx" ? "VAD" : "TinyASR (RU/EN)",
                        progressBase: entry.baseOffset,
                        progressWeight: entry.weight
                    )
                    downloaded = true
                    break
                } catch {
                    if Task.isCancelled { throw CancellationError() }
                    lastError = error
                }
            }

            if !downloaded {
                throw lastError ?? NSError(domain: "TinyASRVoiceSearch", code: 3, userInfo: [NSLocalizedDescriptionKey: "Не удалось загрузить \(entry.name)"])
            }
        }
    }

    private func downloadAndGunzip(
        from url: URL,
        to destination: URL,
        stage: String,
        progressBase: Double,
        progressWeight: Double
    ) async throws {
        state = .downloadingModel(progress: progressBase, stage: stage)

        let tmpGz = destination.deletingLastPathComponent().appendingPathComponent(".\(destination.lastPathComponent).gz.tmp")
        let tmpOut = destination.deletingLastPathComponent().appendingPathComponent(".\(destination.lastPathComponent).tmp")
        try? FileManager.default.removeItem(at: tmpGz)
        try? FileManager.default.removeItem(at: tmpOut)

        // Используем нативный URLSessionDownloadTask (полная скорость канала, 0 нагрузки на MainActor)
        let downloadedTempURL = try await FastFileDownloader.download(from: url) { [weak self] frac in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.state = .downloadingModel(
                    progress: progressBase + frac * progressWeight * 0.92,
                    stage: stage
                )
            }
        }

        if Task.isCancelled {
            try? FileManager.default.removeItem(at: downloadedTempURL)
            throw CancellationError()
        }

        try? FileManager.default.removeItem(at: tmpGz)
        try FileManager.default.moveItem(at: downloadedTempURL, to: tmpGz)

        state = .downloadingModel(progress: progressBase + progressWeight * 0.96, stage: "Распаковка \(stage)…")

        // Потоковая распаковка через системный /usr/bin/gzip (~0.2 с на Apple Silicon)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
                proc.arguments = ["-dc", tmpGz.path]
                FileManager.default.createFile(atPath: tmpOut.path, contents: nil)
                guard let outHandle = try? FileHandle(forWritingTo: tmpOut) else {
                    cont.resume(throwing: NSError(domain: "TinyASRVoiceSearch", code: 5, userInfo: [NSLocalizedDescriptionKey: "Не удалось создать файл модели"]))
                    return
                }
                proc.standardOutput = outHandle
                do {
                    try proc.run()
                    proc.waitUntilExit()
                    try? outHandle.close()
                    try? FileManager.default.removeItem(at: tmpGz)
                    if proc.terminationStatus == 0 {
                        try? FileManager.default.removeItem(at: destination)
                        try FileManager.default.moveItem(at: tmpOut, to: destination)
                        cont.resume()
                    } else {
                        try? FileManager.default.removeItem(at: tmpOut)
                        cont.resume(throwing: NSError(domain: "TinyASRVoiceSearch", code: 6, userInfo: [NSLocalizedDescriptionKey: "Ошибка распаковки gzip"]))
                    }
                } catch {
                    try? outHandle.close()
                    try? FileManager.default.removeItem(at: tmpGz)
                    try? FileManager.default.removeItem(at: tmpOut)
                    cont.resume(throwing: error)
                }
            }
        }
    }

    private func requestMicrophonePermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { cont in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    cont.resume(returning: granted)
                }
            }
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    nonisolated private static func cleanSearchTranscript(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Убираем финальную точку/вопросительный знак для чистого поискового запроса
        return trimmed.trimmingCharacters(in: CharacterSet(charactersIn: ".,!?;:"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Быстрый загрузчик файлов через `URLSessionDownloadTask` (нативная скорость сети, без побайтового async-цикла на MainActor).
final class FastFileDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private var continuation: CheckedContinuation<URL, Error>?
    private var onProgress: (@Sendable (Double) -> Void)?
    private var lastReportAt: CFAbsoluteTime = 0
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var completed = false
    private let lock = NSLock()

    static func download(from url: URL, onProgress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let loader = FastFileDownloader()
        loader.onProgress = onProgress

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                loader.lock.lock()
                loader.continuation = cont
                let cfg = URLSessionConfiguration.default
                cfg.timeoutIntervalForRequest = 30
                cfg.timeoutIntervalForResource = 300
                let s = URLSession(configuration: cfg, delegate: loader, delegateQueue: nil)
                loader.session = s
                let t = s.downloadTask(with: url)
                loader.task = t
                loader.lock.unlock()
                t.resume()
            }
        } onCancel: {
            loader.cancel()
        }
    }

    private func cancel() {
        lock.lock()
        let t = task
        let s = session
        lock.unlock()
        t?.cancel()
        s?.invalidateAndCancel()
    }

    private func finish(with result: Result<URL, Error>) {
        lock.lock()
        guard !completed else {
            lock.unlock()
            return
        }
        completed = true
        let cont = continuation
        continuation = nil
        let s = session
        session = nil
        task = nil
        lock.unlock()

        s?.finishTasksAndInvalidate()
        switch result {
        case .success(let url): cont?.resume(returning: url)
        case .failure(let err): cont?.resume(throwing: err)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let now = CFAbsoluteTimeGetCurrent()
        if now - lastReportAt >= 0.08 || totalBytesWritten == totalBytesExpectedToWrite {
            lastReportAt = now
            let frac = min(1.0, max(0.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
            onProgress?(frac)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            finish(with: .failure(NSError(domain: "TinyASRVoiceSearch", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"])))
            return
        }
        // Переносим из временного пути URLSession до возврата из делегата (иначе система его сразу удалит!)
        let stableTemp = FileManager.default.temporaryDirectory.appendingPathComponent("tinyasr-\(UUID().uuidString).gz")
        do {
            try FileManager.default.moveItem(at: location, to: stableTemp)
            finish(with: .success(stableTemp))
        } catch {
            finish(with: .failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(with: .failure(error))
        }
    }
}
