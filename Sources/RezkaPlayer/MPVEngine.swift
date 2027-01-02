import Foundation
import Combine
import QuartzCore
import AppKit
import OpenGL.GL3
import CMPVBridge
import RezkaCore

public struct PlayerTelemetry: Equatable, Sendable {
    public var fps: Double = 0
    public var estimatedOutputFPS: Double = 0
    public var droppedFrames: Int = 0
    public var cacheDurationSeconds: Double = 0
    public var hwdecState: String = "videotoolbox"
    public var videoOutput: String = "libmpv-gl"
    public var activePreset: UpscalePreset = .simple2x
    public var interpolation: InterpolationMode = .off
    public var estimatedGPULoadPercent: Int = 0
    public var thermalState: String = "Норма"
    public var videoResolution: String = "—"
    public var videoBitrateMbps: Double = 0
    public var activeCDNHost: String = "—"

    public init() {}
}

public struct StreamLoadFailureEvent: Equatable, Sendable {
    public let id: UUID
    public let streamURL: URL?
    public let mpvError: String

    public init(id: UUID = UUID(), streamURL: URL?, mpvError: String) {
        self.id = id
        self.streamURL = streamURL
        self.mpvError = mpvError
    }
}

private final class RenderCallbackGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isScheduled = false

    func trySchedule() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if isScheduled {
            return false
        }
        isScheduled = true
        return true
    }

    func markCompleted() {
        lock.lock()
        isScheduled = false
        lock.unlock()
    }
}

private let gRenderGate = RenderCallbackGate()

private func mpvRenderUpdateTrampoline(_ ctx: UnsafeMutableRawPointer?) {
    guard gRenderGate.trySchedule() else { return }
    DispatchQueue.main.async {
        gRenderGate.markCompleted()
        MPVEngine.shared.handleRenderUpdateOnMain()
    }
}

private final class EventLoopStopGate: @unchecked Sendable {
    private let lock = NSLock()
    private var stoppedHandles = Set<UInt>()

    func markStopping(_ rawHandle: UInt) {
        lock.lock()
        stoppedHandles.insert(rawHandle)
        lock.unlock()
    }

    func isStopping(_ rawHandle: UInt) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return stoppedHandles.contains(rawHandle)
    }

    func clear(_ rawHandle: UInt) {
        lock.lock()
        stoppedHandles.remove(rawHandle)
        lock.unlock()
    }
}

/// Изолированная модель высокочастотной шкалы времени (`currentTime` / `duration`):
/// тики воспроизведения обновляют только полосу прогресса и таймкоды, НЕ вызывая `MPVEngine.objectWillChange`
/// и не пересобирая весь 1400-строчный `PlayerOverlayView`, поповеры и оверлеи страницы тайтла.
@MainActor
public final class MPVTimelineState: ObservableObject {
    @Published public internal(set) var currentTime: Double = 0
    @Published public internal(set) var duration: Double = 0

    public init() {}
}

/// Изолированная модель телеметрии и диагностических логов `libmpv`:
/// секундные замеры FPS/битрейта/температуры обновляют только открытую карточку статистики и настройки,
/// не дёргая основной HUD и дерево представлений окна.
@MainActor
public final class MPVMetricsState: ObservableObject {
    @Published public internal(set) var telemetry: PlayerTelemetry = PlayerTelemetry()
    @Published public internal(set) var diagnosticLogs: [String] = []

    public init() {}
}

/// Единый переиспользуемый движок `libmpv` для Apple Silicon:
/// - Рендер видео через официальный `mpv_render_context` (`vo=libmpv` + OpenGL 3.2 Core + `CAOpenGLLayer`)
///   с zero-copy аппаратным декодированием `hwdec=videotoolbox` через `IOSurface`.
/// - 100% асинхронные мутации свойств и шейдеров (`mpv_set_property_async` / `mpv_command_async`) —
///   полное отсутствие блокировок `@MainActor` при переключении апскейлеров (`Simple 2x` / `Anime 4K`).
/// - Автоматическая гибернация GPU/VRAM при простое (`stopForIdle`): освобождает сотни МБ `rgba16f` FBO и `IOSurface`,
///   сохраняя 120 Гц плавность интерфейса во всех вкладках до, во время и после просмотра видео.
@MainActor
public final class MPVEngine: ObservableObject {
    public static let shared = MPVEngine()

    public let timeline = MPVTimelineState()
    public let metrics = MPVMetricsState()

    @Published public private(set) var isLibMPVAvailable: Bool = false
    @Published public private(set) var libMPVStatusMessage: String = ""
    @Published public private(set) var lastStreamError: String?
    @Published public private(set) var lastFailureEvent: StreamLoadFailureEvent?

    public var diagnosticLogs: [String] {
        get { metrics.diagnosticLogs }
        set { metrics.diagnosticLogs = newValue }
    }

    @Published public private(set) var isPlaying: Bool = false
    @Published public private(set) var isBuffering: Bool = false
    @Published public private(set) var isAwaitingNewVideoFrame: Bool = false

    public var currentTime: Double {
        get { timeline.currentTime }
        set {
            if abs(timeline.currentTime - newValue) >= 0.001 {
                timeline.currentTime = newValue
            }
        }
    }

    public var duration: Double {
        get { timeline.duration }
        set {
            if abs(timeline.duration - newValue) >= 0.001 {
                timeline.duration = newValue
            }
        }
    }

    public var currentTimePublisher: Published<Double>.Publisher { timeline.$currentTime }
    public var durationPublisher: Published<Double>.Publisher { timeline.$duration }

    @Published public private(set) var playbackSpeed: Double = 1.0
    @Published public private(set) var isHoldSpeedActive: Bool = false
    @Published public private(set) var volume: Double = 100
    @Published public private(set) var isMuted: Bool = false
    @Published public private(set) var subtitlesEnabled: Bool = true
    @Published public private(set) var subtitleScale: Double = 1.0
    @Published public private(set) var subtitlePosition: Int = 95
    @Published public private(set) var availableSubtitles: [SubtitleTrack] = []
    @Published public private(set) var activeSubtitleURL: URL?
    private var pendingSubtitles: [SubtitleTrack] = []
    @Published public private(set) var activePreset: UpscalePreset = .simple2x
    @Published public private(set) var isUpscalerBypassedForHighRes: Bool = false
    @Published public private(set) var activeInterpolation: InterpolationMode = .off

    /// Реально активный в libmpv пресет апскейла (`.off`, если видео >= 1440p / 2K / 4K).
    public var effectivePreset: UpscalePreset {
        isUpscalerBypassedForHighRes ? .off : activePreset
    }
    @Published public private(set) var videoSharpness: Double = 0.0
    @Published public private(set) var videoSaturation: Double = 0.0

    public var telemetry: PlayerTelemetry {
        get { metrics.telemetry }
        set {
            if metrics.telemetry != newValue {
                metrics.telemetry = newValue
            }
        }
    }

    @Published public var governorToastMessage: String?
    @Published public private(set) var playbackFinishedEventCount: Int = 0

    // Sleep timer
    @Published public private(set) var sleepTimerRemainingMinutes: Int?
    private var sleepTimerTask: Task<Void, Never>?

    // Hold-to-2x speed restoration state
    private var preHoldSpeed: Double = 1.0

    // Single shared mpv + OpenGL render context across all tabs
    private var mpv: OpaquePointer?
    public private(set) var renderContext: OpaquePointer?
    public private(set) var sharedPixelFormat: CGLPixelFormatObj?
    public private(set) var sharedGLContext: CGLContextObj?
    weak var activeGLLayer: MPVOpenGLLayer?

    private let eventQueue = DispatchQueue(label: "com.rezkaglass.mpv.events", qos: .userInteractive)
    private let eventLoopStopGate = EventLoopStopGate()
    private var isEventLoopRunning = false
    private var idleReleaseTask: Task<Void, Never>?
    private var shadersClearedForIdle = false
    private var telemetryTimer: Timer?
    private var config: PlayerConfig = PlayerConfig()
    private let pipeline = VideoEnhancementPipeline()
    private let governor = PerformanceGovernor()

    private struct PendingLoadRequest {
        let url: URL
        let startTime: Double
        let subtitles: [SubtitleTrack]
        let autoPlay: Bool
        let userAgent: String?
        let referer: String?
        let cookieHeader: String?
    }
    private var pendingLoad: PendingLoadRequest?
    @Published public private(set) var currentStreamURL: URL?
    public private(set) var currentStreamHeaders: [String: String] = [:]

    private enum PropID: UInt64 {
        case timePos = 1
        case duration = 2
        case pause = 3
        case speed = 4
        case volume = 5
        case mute = 6
        case pausedForCache = 7
        case fps = 8
        case estimatedVFFPS = 9
        case droppedFrames = 10
        case hwdecCurrent = 11
        case cacheDuration = 12
        case videoWidth = 13
        case videoHeight = 14
        case videoBitrate = 15
        case eofReached = 16
    }

    private var didReportEOFForCurrentStream: Bool = false

    private var lastVideoWidth: Int64 = 0
    private var lastVideoHeight: Int64 = 0
    private var governorTickCounter: Int = 0
    private final class AtomicFrameCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count: Int = 0

        func increment() {
            lock.lock()
            count += 1
            lock.unlock()
        }

        func consume() -> Int {
            lock.lock()
            let val = count
            count = 0
            lock.unlock()
            return val
        }
    }

    private let frameCounter = AtomicFrameCounter()
    internal var debugRenderUpdateFrameCount: Int = 0
    private var lastRenderFPSMeasurementTime: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    public private(set) var targetDisplayFPS: Double = 60.0

    nonisolated internal func recordDrawnFrame() {
        frameCounter.increment()
    }

    private func consumeDrawnFrames() -> Int {
        frameCounter.consume()
    }

    private static let logDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    /// Потокобезопасный буфер для высокочастотных свойств mpv (`time-pos`, `video-bitrate`, `fps`, `cache`),
    /// чтобы не будить `@MainActor` и не инвалидировать SwiftUI 60 раз в секунду.
    private final class PropertyThrottleState: @unchecked Sendable {
        private let lock = NSLock()
        private var lastDispatchedTime: Double = -1
        private var pendingFPS: Double?
        private var pendingEstimatedVFFPS: Double?
        private var pendingCacheDuration: Double?
        private var pendingVideoBitrateMbps: Double?
        private var pendingDroppedFrames: Int?
        private var pendingVideoWidth: Int64?
        private var pendingVideoHeight: Int64?
        private var pendingHwdec: String?
        private var hasTelemetryUpdates = false

        func shouldDispatchTimePos(_ val: Double) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if lastDispatchedTime < 0 || abs(val - lastDispatchedTime) >= 0.25 {
                lastDispatchedTime = val
                return true
            }
            return false
        }

        func resetTimePos(_ val: Double) {
            lock.lock()
            lastDispatchedTime = val
            lock.unlock()
        }

        func resetVideoDimensions() {
            lock.lock()
            pendingVideoWidth = nil
            pendingVideoHeight = nil
            lock.unlock()
        }

        func recordTelemetry(
            fps: Double? = nil,
            estimatedVFFPS: Double? = nil,
            cacheDuration: Double? = nil,
            videoBitrateMbps: Double? = nil,
            droppedFrames: Int? = nil,
            videoWidth: Int64? = nil,
            videoHeight: Int64? = nil,
            hwdec: String? = nil
        ) {
            lock.lock()
            if let fps { pendingFPS = fps }
            if let estimatedVFFPS { pendingEstimatedVFFPS = estimatedVFFPS }
            if let cacheDuration { pendingCacheDuration = cacheDuration }
            if let videoBitrateMbps { pendingVideoBitrateMbps = videoBitrateMbps }
            if let droppedFrames { pendingDroppedFrames = droppedFrames }
            if let videoWidth { pendingVideoWidth = videoWidth }
            if let videoHeight { pendingVideoHeight = videoHeight }
            if let hwdec { pendingHwdec = hwdec }
            hasTelemetryUpdates = true
            lock.unlock()
        }

        func drainTelemetry(into telemetry: inout PlayerTelemetry, width: inout Int64, height: inout Int64) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard hasTelemetryUpdates else { return false }
            hasTelemetryUpdates = false

            if let v = pendingFPS { telemetry.fps = v; pendingFPS = nil }
            if let v = pendingEstimatedVFFPS { telemetry.estimatedOutputFPS = v; pendingEstimatedVFFPS = nil }
            if let v = pendingCacheDuration { telemetry.cacheDurationSeconds = v; pendingCacheDuration = nil }
            if let v = pendingVideoBitrateMbps { telemetry.videoBitrateMbps = v; pendingVideoBitrateMbps = nil }
            if let v = pendingDroppedFrames { telemetry.droppedFrames = v; pendingDroppedFrames = nil }
            if let v = pendingHwdec { telemetry.hwdecState = v; pendingHwdec = nil }
            if let w = pendingVideoWidth { width = w; pendingVideoWidth = nil }
            if let h = pendingVideoHeight { height = h; pendingVideoHeight = nil }
            if width > 0 && height > 0 {
                telemetry.videoResolution = "\(width)×\(height)"
            }
            return true
        }
    }

    private let throttleState = PropertyThrottleState()

    private init() {
        loadLibraryIfNeeded(customPath: nil)
    }

    public var hasRenderContext: Bool {
        renderContext != nil && sharedGLContext != nil
    }

    public func log(_ message: String) {
        let line = "[\(Self.logDateFormatter.string(from: Date()))] \(message)"
        diagnosticLogs.append(line)
        if diagnosticLogs.count > 120 {
            diagnosticLogs.removeFirst(diagnosticLogs.count - 120)
        }
        print("[RezkaGlass/MPV] \(message)")
    }

    public func clearLogs() {
        diagnosticLogs.removeAll()
    }

    public func clearStreamError() {
        lastStreamError = nil
        lastFailureEvent = nil
    }

    public func configure(playerConfig: PlayerConfig, enhancementConfig: EnhancementConfig) {
        self.config = playerConfig
        self.governor.isEnabled = enhancementConfig.governorEnabled
        self.governor.maxDroppedFramesPerWindow = enhancementConfig.maxDroppedFramesPerWindow
        self.videoSharpness = min(max(enhancementConfig.videoSharpness, 0.0), 1.5)
        self.videoSaturation = min(max(enhancementConfig.videoSaturation, -50.0), 50.0)
        loadLibraryIfNeeded(customPath: playerConfig.customLibMPVPath)
        if mpv != nil {
            setPropertyAsync("demuxer-max-bytes", string: "\(max(16, playerConfig.bufferSizeMiB))MiB")
            setPropertyAsync("volume-max", string: "\(playerConfig.volumeBoostMaxPercent)")
            setPropertyAsync("sharpen", double: videoSharpness)
            setPropertyAsync("saturation", double: videoSaturation)
        }
    }

    private func loadLibraryIfNeeded(customPath: String?) {
        let pathArg = (customPath?.isEmpty == false) ? customPath : nil
        let loaded: Bool
        if let pathArg {
            loaded = pathArg.withCString { rezka_mpv_load($0) }
        } else {
            loaded = rezka_mpv_load(nil)
        }
        isLibMPVAvailable = loaded
        if loaded {
            let loadedPath = rezka_mpv_loaded_path().map { String(cString: $0) } ?? "libmpv"
            libMPVStatusMessage = "libmpv загружен (\(loadedPath))"
            log(libMPVStatusMessage)
        } else {
            libMPVStatusMessage = "libmpv не найден. Установите через `brew install mpv`."
            log("libmpv отсутствует: \(rezka_mpv_last_error().map { String(cString: $0) } ?? "not found")")
        }
    }

    // MARK: - Single Shared OpenGL + mpv_render_context Initialization

    private func opticalFlowMode(for interpolation: InterpolationMode) -> OpticalFlowOutputMode {
        switch interpolation {
        case .off: return .off
        case .oversample: return .double2x
        case .mitchell: return .displayRate
        }
    }

    public func attachLayer(_ layer: MPVOpenGLLayer) {
        idleReleaseTask?.cancel()
        idleReleaseTask = nil
        ensureInitialized()
        let wantsAsyncDisplayLink = (activeInterpolation != .off && isPlaying)
        let flowMode = opticalFlowMode(for: activeInterpolation)
        let isAlreadyAttached = (activeGLLayer === layer
            && layer.renderContext == renderContext
            && layer.sharedGLContext == sharedGLContext)

        if isAlreadyAttached {
            layer.setOpticalFlowMode(flowMode)
            if layer.isAsynchronous != wantsAsyncDisplayLink {
                layer.isAsynchronous = wantsAsyncDisplayLink
            }
            layer.setDisplayLinkPlaying(isPlaying)
            syncLayerTiming()
            return
        }

        if let prevLayer = activeGLLayer, prevLayer !== layer {
            prevLayer.isAsynchronous = false
            prevLayer.setDisplayLinkPlaying(false)
            prevLayer.setOpticalFlowMode(.off)
            prevLayer.teardownFrameGenResources()
            // Отвязываем старый слой от общего render context под CGL-локом: его CA-поток
            // может находиться внутри `draw(inCGLContext:)` и не должен продолжать mpv_render_*
            // вызовы параллельно с новым слоем. Два рендерщика на одном `mpv_render_context`
            // ломают внутреннее состояние VO libmpv — источник «сплошных синих» кадров.
            if let glCtx = sharedGLContext {
                CGLLockContext(glCtx)
                prevLayer.renderContext = nil
                prevLayer.sharedGLContext = nil
                CGLUnlockContext(glCtx)
            } else {
                prevLayer.renderContext = nil
                prevLayer.sharedGLContext = nil
            }
            prevLayer.sharedPixelFormat = nil
        }

        layer.sharedPixelFormat = sharedPixelFormat
        layer.sharedGLContext = sharedGLContext
        layer.renderContext = renderContext
        layer.setBlankFrame(currentStreamURL == nil || isAwaitingNewVideoFrame)
        layer.setOpticalFlowMode(flowMode)
        layer.onFrameDrawn = { [weak self] in
            self?.recordDrawnFrame()
        }
        layer.onRenderDrawFailure = { [weak self] status, count in
            Task { @MainActor [weak self] in
                self?.log("mpv_render_draw_gl: ошибка \(status) (\(count) подряд)")
            }
        }
        self.activeGLLayer = layer
        syncLayerTiming()

        // Гарантированный запуск CVDisplayLink у CAOpenGLLayer при активном Optical Flow
        layer.setDisplayLinkPlaying(isPlaying)
        if wantsAsyncDisplayLink {
            layer.isAsynchronous = false
            layer.isAsynchronous = true
        } else {
            layer.isAsynchronous = false
            layer.setNeedsDisplay()
        }
    }

    public func detachLayer(_ layer: MPVOpenGLLayer) {
        layer.isAsynchronous = false
        layer.setDisplayLinkPlaying(false)
        layer.setOpticalFlowMode(.off)
        layer.teardownFrameGenResources()
        // Снимаем привязку к mpv_render_context под CGL-локом — см. комментарий в `attachLayer`.
        if let glCtx = sharedGLContext {
            CGLLockContext(glCtx)
            layer.renderContext = nil
            layer.sharedGLContext = nil
            CGLUnlockContext(glCtx)
        } else {
            layer.renderContext = nil
            layer.sharedGLContext = nil
        }
        layer.sharedPixelFormat = nil
        if activeGLLayer === layer {
            activeGLLayer = nil
        }
        // Представление плеера покинуто окно. Если поток не загружен — надёжно перевооружаем гибернацию:
        // хвостовой `layout()`/`updateNSView` уходящего представления мог отменить предыдущую задачу
        // освобождения внутри `attachLayer` (`idleReleaseTask?.cancel()`), из-за чего libmpv + GL-контексты
        // бесконечно держали бы сотни МБ IOSurface/FBO/декодированных кадров после просмотра.
        if currentStreamURL == nil && !isPlaying && pendingLoad == nil {
            scheduleIdleEngineRelease()
        }
    }

    /// Принудительно перезапускает `CVDisplayLink` / перерисовку у текущего видеослоя.
    /// Нужен после смены окна (переход миниатюра ↔ Fullscreen/PiP), когда CoreAnimation мог не стартовать
    /// `isAsynchronous = true` на слое, подключённом до завершения анимации показа окна (`alphaValue == 0`).
    public func kickActiveLayerDisplay() {
        guard let layer = activeGLLayer else { return }
        let wantsAsync = (activeInterpolation != .off && isPlaying)
        layer.setBlankFrame(currentStreamURL == nil || isAwaitingNewVideoFrame)
        layer.setOpticalFlowMode(opticalFlowMode(for: activeInterpolation))
        layer.setDisplayLinkPlaying(isPlaying)
        syncLayerTiming()
        if wantsAsync {
            layer.isAsynchronous = false
            layer.isAsynchronous = true
        } else {
            layer.isAsynchronous = false
            layer.setNeedsDisplay()
        }
    }

    /// Быстрый (<3 мс) снимок текущего кадра видео через общий OpenGL-контекст (640×360),
    /// чтобы при переключении вкладок сразу показывать точный последний кадр без чёрного экрана.
    public func captureCurrentFrameSnapshot() -> NSImage? {
        guard currentStreamURL != nil,
              !isAwaitingNewVideoFrame,
              let rCtx = renderContext,
              let glCtx = sharedGLContext else {
            return nil
        }

        let width: Int32 = 640
        let height: Int32 = 360
        let byteCount = Int(width * height * 4)
        var pixels = [UInt8](repeating: 0, count: byteCount)

        CGLLockContext(glCtx)
        CGLSetCurrentContext(glCtx)

        var prevFBO: GLint = 0
        glGetIntegerv(GLenum(GL_FRAMEBUFFER_BINDING), &prevFBO)

        var fbo: GLuint = 0
        var tex: GLuint = 0
        glGenTextures(1, &tex)
        glBindTexture(GLenum(GL_TEXTURE_2D), tex)
        glTexParameteri(GLenum(GL_TEXTURE_2D), GLenum(GL_TEXTURE_MIN_FILTER), GL_LINEAR)
        glTexParameteri(GLenum(GL_TEXTURE_2D), GLenum(GL_TEXTURE_MAG_FILTER), GL_LINEAR)
        glTexImage2D(GLenum(GL_TEXTURE_2D), 0, GL_RGBA8, width, height, 0, GLenum(GL_RGBA), GLenum(GL_UNSIGNED_BYTE), nil)

        glGenFramebuffers(1, &fbo)
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), fbo)
        glFramebufferTexture2D(GLenum(GL_FRAMEBUFFER), GLenum(GL_COLOR_ATTACHMENT0), GLenum(GL_TEXTURE_2D), tex, 0)

        let complete = (glCheckFramebufferStatus(GLenum(GL_FRAMEBUFFER)) == GLenum(GL_FRAMEBUFFER_COMPLETE))
        if complete {
            glViewport(0, 0, width, height)
            glClearColor(0, 0, 0, 1)
            glClear(GLbitfield(GL_COLOR_BUFFER_BIT))
            _ = rezka_mpv_render_draw_gl(rCtx, Int32(fbo), width, height)
            glBindFramebuffer(GLenum(GL_FRAMEBUFFER), fbo)
            glReadPixels(0, 0, width, height, GLenum(GL_RGBA), GLenum(GL_UNSIGNED_BYTE), &pixels)
        }

        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), GLuint(prevFBO))
        if fbo != 0 { glDeleteFramebuffers(1, &fbo) }
        if tex != 0 { glDeleteTextures(1, &tex) }
        CGLUnlockContext(glCtx)

        guard complete else { return nil }

        // Проверяем, что кадр не полностью чёрный (например, если файл ещё не декодировал картинку)
        var nonBlack = 0
        for i in stride(from: 0, to: byteCount, by: 64) {
            if Int(pixels[i]) + Int(pixels[i + 1]) + Int(pixels[i + 2]) > 24 {
                nonBlack += 1
                if nonBlack > 20 { break }
            }
        }
        guard nonBlack > 20 else { return nil }

        // OpenGL glReadPixels отдаёт строки снизу вверх — переворачиваем в нормальный порядок сверху вниз
        let rowBytes = Int(width * 4)
        var flipped = [UInt8](repeating: 0, count: byteCount)
        for y in 0..<Int(height) {
            let srcOffset = (Int(height) - 1 - y) * rowBytes
            let dstOffset = y * rowBytes
            flipped.replaceSubrange(dstOffset..<(dstOffset + rowBytes), with: pixels[srcOffset..<(srcOffset + rowBytes)])
        }

        let data = Data(flipped)
        guard let provider = CGDataProvider(data: data as CFData),
              let cgImage = CGImage(
                width: Int(width),
                height: Int(height),
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: rowBytes,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
              ) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: Int(width), height: Int(height)))
    }

    public func prepareForTabSwitch(targetTime: Double, targetDuration: Double, stopCurrent: Bool) {
        currentStreamURL = nil
        isAwaitingNewVideoFrame = true
        pendingSubtitles = []
        availableSubtitles = []
        activeSubtitleURL = nil
        lastStreamError = nil
        lastFailureEvent = nil
        isPlaying = false
        isBuffering = false
        currentTime = max(0, targetTime)
        duration = max(0, targetDuration)
        throttleState.resetTimePos(currentTime)
        if mpv != nil {
            setPropertyAsync("pause", flag: true)
            if stopCurrent {
                runCommand(["stop"])
            }
        }
        activeGLLayer?.setBlankFrame(true)
        activeGLLayer?.resetOpticalFlowHistory()
        syncLayerDisplayLinkState()
        if let layer = activeGLLayer, layer.bounds.width > 1, layer.bounds.height > 1 {
            layer.setNeedsDisplay()
        }
    }

    public func stopPlayback() {
        prepareForTabSwitch(targetTime: 0, targetDuration: 0, stopCurrent: true)
    }

    private func syncLayerDisplayLinkState() {
        guard let layer = activeGLLayer else { return }
        let wantsAsync = (activeInterpolation != .off && isPlaying)
        layer.setOpticalFlowMode(opticalFlowMode(for: activeInterpolation))
        layer.setDisplayLinkPlaying(isPlaying)
        if layer.isAsynchronous != wantsAsync {
            layer.isAsynchronous = wantsAsync
        }
        if !wantsAsync {
            layer.setNeedsDisplay()
        }
    }

    @discardableResult
    public func ensureInitialized() -> Bool {
        idleReleaseTask?.cancel()
        idleReleaseTask = nil
        if mpv != nil && renderContext != nil {
            return true
        }
        guard isLibMPVAvailable else { return false }

        // 1. Create shared CGL OpenGL 3.2 Core context (backed by Apple Metal + IOSurface zero-copy VideoToolbox)
        if sharedGLContext == nil {
            var pix: CGLPixelFormatObj?
            var npix: GLint = 0
            let coreAttrs: [CGLPixelFormatAttribute] = [
                kCGLPFAOpenGLProfile, CGLPixelFormatAttribute(kCGLOGLPVersion_3_2_Core.rawValue),
                kCGLPFAAccelerated,
                kCGLPFADoubleBuffer,
                CGLPixelFormatAttribute(0)
            ]
            var err = CGLChoosePixelFormat(coreAttrs, &pix, &npix)
            if err != kCGLNoError || pix == nil {
                let fallbackAttrs: [CGLPixelFormatAttribute] = [
                    kCGLPFADoubleBuffer,
                    CGLPixelFormatAttribute(0)
                ]
                err = CGLChoosePixelFormat(fallbackAttrs, &pix, &npix)
            }
            guard err == kCGLNoError, let validPix = pix else {
                libMPVStatusMessage = "Не удалось создать CGLPixelFormat (\(err.rawValue))."
                log(libMPVStatusMessage)
                return false
            }

            var glCtx: CGLContextObj?
            let ctxErr = CGLCreateContext(validPix, nil, &glCtx)
            guard ctxErr == kCGLNoError, let validCtx = glCtx else {
                CGLReleasePixelFormat(validPix)
                libMPVStatusMessage = "Не удалось создать CGLContext (\(ctxErr.rawValue))."
                log(libMPVStatusMessage)
                return false
            }

            var swapInterval: GLint = 1
            CGLSetParameter(validCtx, kCGLCPSwapInterval, &swapInterval)
            self.sharedPixelFormat = validPix
            self.sharedGLContext = validCtx
        }

        guard let glCtx = sharedGLContext else { return false }

        // 2. Create & initialize single mpv core with vo=libmpv + hwdec=videotoolbox
        guard let handle = rezka_mpv_create() else {
            libMPVStatusMessage = "Не удалось создать контекст mpv."
            log(libMPVStatusMessage)
            return false
        }

        rezka_mpv_set_option_string(handle, "vo", "libmpv")
        rezka_mpv_set_option_string(handle, "hwdec", config.hardwareDecoding)
        rezka_mpv_set_option_string(handle, "hwdec-codecs", "all")
        // 16-bit half-float FBO обязателен для CNN-шейдеров (Anime4K v4, FSRCNNX) — без него отрицательные
        // активации и промежуточные тензоры обрезаются 8-битной точностью.
        rezka_mpv_set_option_string(handle, "fbo-format", "rgba16f")
        rezka_mpv_set_option_string(handle, "gpu-shader-cache", "yes")
        if let cachesURL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let shaderCacheDir = cachesURL.appendingPathComponent("RezkaGlass/ShaderCache", isDirectory: true)
            try? FileManager.default.createDirectory(at: shaderCacheDir, withIntermediateDirectories: true)
            rezka_mpv_set_option_string(handle, "gpu-shader-cache-dir", shaderCacheDir.path)
        }
        rezka_mpv_set_option_string(handle, "sigmoid-upscaling", "yes")
        rezka_mpv_set_option_string(handle, "correct-downscaling", "yes")
        rezka_mpv_set_option_string(handle, "linear-downscaling", "yes")
        rezka_mpv_set_option_string(handle, "video-timing-offset", "0.05")
        rezka_mpv_set_option_string(handle, "interpolation-preserve", "yes")
        rezka_mpv_set_option_string(handle, "ytdl", "no")
        rezka_mpv_set_option_string(handle, "tls-verify", "no")
        rezka_mpv_set_option_string(handle, "network-timeout", "20")
        rezka_mpv_set_option_string(handle, "keep-open", "yes")
        rezka_mpv_set_option_string(handle, "idle", "yes")
        rezka_mpv_set_option_string(handle, "osc", "no")
        rezka_mpv_set_option_string(handle, "osd-bar", "no")
        rezka_mpv_set_option_string(handle, "input-default-bindings", "no")
        rezka_mpv_set_option_string(handle, "input-vo-keyboard", "no")
        rezka_mpv_set_option_string(handle, "cache", "yes")
        rezka_mpv_set_option_string(handle, "demuxer-max-bytes", "\(max(16, config.bufferSizeMiB))MiB")
        rezka_mpv_set_option_string(handle, "demuxer-max-back-bytes", "32MiB")
        rezka_mpv_set_option_string(handle, "volume-max", "\(config.volumeBoostMaxPercent)")
        rezka_mpv_set_option_string(handle, "sub-auto", "fuzzy")
        rezka_mpv_set_option_string(handle, "sub-font", "SF Pro Display")
        rezka_mpv_set_option_string(handle, "sub-font-size", "42")
        rezka_mpv_set_option_string(handle, "sub-pos", "\(subtitlePosition)")

        _ = rezka_mpv_request_log_messages(handle, "warn")

        let initStatus = rezka_mpv_initialize(handle)
        guard initStatus >= 0 else {
            let err = String(cString: rezka_mpv_error_string(initStatus))
            libMPVStatusMessage = "Ошибка mpv_initialize: \(err)"
            log(libMPVStatusMessage)
            rezka_mpv_terminate_destroy(handle)
            return false
        }

        // 3. Create mpv_render_context bound to our shared CGLContextObj
        CGLLockContext(glCtx)
        CGLSetCurrentContext(glCtx)
        var rCtx: OpaquePointer?
        let renderStatus = rezka_mpv_render_create_gl(handle, &rCtx)
        CGLUnlockContext(glCtx)

        guard renderStatus >= 0, let validRenderCtx = rCtx else {
            let err = String(cString: rezka_mpv_error_string(renderStatus))
            libMPVStatusMessage = "Ошибка создания mpv_render_context: \(err)"
            log(libMPVStatusMessage)
            rezka_mpv_terminate_destroy(handle)
            return false
        }

        self.mpv = handle
        self.renderContext = validRenderCtx
        self.telemetry.videoOutput = "libmpv-gl (Metal/IOSurface)"
        self.libMPVStatusMessage = "Готов (libmpv-gl · \(config.hardwareDecoding))"
        log("libmpv + mpv_render_context (OpenGL 3.2 Core / IOSurface VideoToolbox) успешно запущены")

        rezka_mpv_render_set_update_callback(validRenderCtx, mpvRenderUpdateTrampoline, nil)

        observeCoreProperties()
        applyEnhancement(preset: activePreset, interpolation: activeInterpolation)
        startEventLoop()
        startGovernorTimer()

        if let pending = pendingLoad {
            pendingLoad = nil
            loadStream(
                url: pending.url,
                startTime: pending.startTime,
                subtitles: pending.subtitles,
                autoPlay: pending.autoPlay,
                userAgent: pending.userAgent,
                referer: pending.referer,
                cookieHeader: pending.cookieHeader
            )
        }
        return true
    }

    public var suppressOffscreenFrameSkip: Bool = false

    fileprivate func handleRenderUpdateOnMain() {
        guard let rCtx = renderContext, let glCtx = sharedGLContext else { return }

        // Когда активна GPU-интерполяция и слой привязан в режиме `isAsynchronous = true`,
        // `CAOpenGLLayer` сам вызывает `mpv_render_context_update` + `draw` + `report_swap` по аппаратному vsync (60/120 Гц).
        if let layer = activeGLLayer, layer.isAsynchronous, isPlaying, layer.bounds.width > 1, layer.bounds.height > 1 {
            return
        }

        CGLLockContext(glCtx)
        CGLSetCurrentContext(glCtx)
        let flags = rezka_mpv_render_update(rCtx)
        CGLUnlockContext(glCtx)

        guard (flags & UInt64(REZKA_MPV_RENDER_UPDATE_FRAME)) != 0 else { return }
        debugRenderUpdateFrameCount += 1

        if let layer = activeGLLayer, layer.bounds.width > 1, layer.bounds.height > 1 {
            if currentStreamURL != nil && !isAwaitingNewVideoFrame {
                layer.setBlankFrame(false)
            }
            layer.display()
        } else if !suppressOffscreenFrameSkip {
            // Drain offscreen frames cleanly so VO queue & audio never stall while in Catalog/History
            CGLLockContext(glCtx)
            CGLSetCurrentContext(glCtx)
            _ = rezka_mpv_render_skip(rCtx)
            rezka_mpv_render_report_swap(rCtx)
            CGLUnlockContext(glCtx)
        }
    }

    /// Вызывается из `MPVOpenGLLayer.draw(inCGLContext:)` для отрисовки текущего кадра в FBO слоя.
    public func drawFrameInCurrentGLContext(fbo: Int32, width: Int32, height: Int32) {
        guard let rCtx = renderContext, width > 0, height > 0 else { return }
        _ = rezka_mpv_render_draw_gl(rCtx, fbo, width, height)
        glFlush()
        rezka_mpv_render_report_swap(rCtx)
    }

    private func observeCoreProperties() {
        guard let mpv else { return }
        rezka_mpv_observe_property(mpv, PropID.timePos.rawValue, "time-pos", MPV_FORMAT_DOUBLE)
        rezka_mpv_observe_property(mpv, PropID.duration.rawValue, "duration", MPV_FORMAT_DOUBLE)
        rezka_mpv_observe_property(mpv, PropID.pause.rawValue, "pause", MPV_FORMAT_FLAG)
        rezka_mpv_observe_property(mpv, PropID.speed.rawValue, "speed", MPV_FORMAT_DOUBLE)
        rezka_mpv_observe_property(mpv, PropID.volume.rawValue, "volume", MPV_FORMAT_DOUBLE)
        rezka_mpv_observe_property(mpv, PropID.mute.rawValue, "mute", MPV_FORMAT_FLAG)
        rezka_mpv_observe_property(mpv, PropID.pausedForCache.rawValue, "paused-for-cache", MPV_FORMAT_FLAG)
        rezka_mpv_observe_property(mpv, PropID.fps.rawValue, "container-fps", MPV_FORMAT_DOUBLE)
        rezka_mpv_observe_property(mpv, PropID.estimatedVFFPS.rawValue, "estimated-vf-fps", MPV_FORMAT_DOUBLE)
        rezka_mpv_observe_property(mpv, PropID.droppedFrames.rawValue, "frame-drop-count", MPV_FORMAT_INT64)
        rezka_mpv_observe_property(mpv, PropID.hwdecCurrent.rawValue, "hwdec-current", MPV_FORMAT_STRING)
        rezka_mpv_observe_property(mpv, PropID.cacheDuration.rawValue, "demuxer-cache-duration", MPV_FORMAT_DOUBLE)
        rezka_mpv_observe_property(mpv, PropID.videoWidth.rawValue, "width", MPV_FORMAT_INT64)
        rezka_mpv_observe_property(mpv, PropID.videoHeight.rawValue, "height", MPV_FORMAT_INT64)
        rezka_mpv_observe_property(mpv, PropID.videoBitrate.rawValue, "video-bitrate", MPV_FORMAT_DOUBLE)
        rezka_mpv_observe_property(mpv, PropID.eofReached.rawValue, "eof-reached", MPV_FORMAT_FLAG)
    }

    // MARK: - Non-Blocking Async Property Helpers (Zero Main-Thread Locks)

    private func setPropertyAsync(_ name: String, string value: String) {
        guard let mpv else { return }
        _ = rezka_mpv_set_property_string_async(mpv, 0, name, value)
    }

    private func setPropertyAsync(_ name: String, double value: Double) {
        guard let mpv else { return }
        var val = value
        _ = rezka_mpv_set_property_async(mpv, 0, name, MPV_FORMAT_DOUBLE, &val)
    }

    private func setPropertyAsync(_ name: String, int64 value: Int64) {
        guard let mpv else { return }
        var val = value
        _ = rezka_mpv_set_property_async(mpv, 0, name, MPV_FORMAT_INT64, &val)
    }

    private func setPropertyAsync(_ name: String, flag value: Bool) {
        guard let mpv else { return }
        var f: Int32 = value ? 1 : 0
        _ = rezka_mpv_set_property_async(mpv, 0, name, MPV_FORMAT_FLAG, &f)
    }

    // MARK: - Playback Commands

    public func loadStream(
        url: URL,
        startTime: Double = 0,
        subtitles: [SubtitleTrack] = [],
        autoPlay: Bool = true,
        userAgent: String? = nil,
        referer: String? = nil,
        cookieHeader: String? = nil
    ) {
        idleReleaseTask?.cancel()
        idleReleaseTask = nil
        self.currentStreamURL = url
        self.didReportEOFForCurrentStream = false
        self.isAwaitingNewVideoFrame = true
        if telemetryTimer == nil && mpv != nil {
            startGovernorTimer()
        }
        self.activeGLLayer?.setBlankFrame(true)
        if let layer = activeGLLayer, layer.bounds.width > 1, layer.bounds.height > 1 {
            layer.setNeedsDisplay()
        }
        var hdrs: [String: String] = [:]
        if let ua = userAgent, !ua.isEmpty { hdrs["User-Agent"] = ua }
        if let ref = referer, !ref.isEmpty { hdrs["Referer"] = ref }
        if let cookie = cookieHeader, !cookie.isEmpty { hdrs["Cookie"] = cookie }
        self.currentStreamHeaders = hdrs
        var nextTel = self.telemetry
        nextTel.activeCDNHost = url.host ?? "—"
        nextTel.videoBitrateMbps = 0
        nextTel.videoResolution = "—"
        self.telemetry = nextTel
        self.lastVideoWidth = 0
        self.lastVideoHeight = 0
        self.throttleState.resetVideoDimensions()
        if self.isUpscalerBypassedForHighRes || self.shadersClearedForIdle {
            self.isUpscalerBypassedForHighRes = false
            self.shadersClearedForIdle = false
            self.applyEffectiveEnhancementToMPV()
        }
        self.lastStreamError = nil
        self.lastFailureEvent = nil
        self.currentTime = startTime
        self.throttleState.resetTimePos(startTime)
        self.governor.reset()

        if mpv == nil {
            _ = ensureInitialized()
        }

        guard mpv != nil else {
            self.pendingLoad = PendingLoadRequest(
                url: url,
                startTime: startTime,
                subtitles: subtitles,
                autoPlay: autoPlay,
                userAgent: userAgent,
                referer: referer,
                cookieHeader: cookieHeader
            )
            log("Поток отложен до инициализации libmpv: \(url.lastPathComponent)")
            return
        }

        if let ua = userAgent, !ua.isEmpty {
            setPropertyAsync("user-agent", string: ua)
        }
        if let ref = referer, !ref.isEmpty {
            setPropertyAsync("referrer", string: ref)
        }
        if let cookie = cookieHeader?.replacingOccurrences(of: ",", with: "%2C").trimmingCharacters(in: .whitespacesAndNewlines),
           !cookie.isEmpty {
            setPropertyAsync("http-header-fields", string: "Cookie: \(cookie)")
        } else {
            setPropertyAsync("http-header-fields", string: "")
        }

        let urlStr = url.absoluteString
        // Set pause state & start offset BEFORE loadfile:
        // 1) avoids any audio blip when opening a page with `autoPlay == false`
        // 2) uses top-level `--start` property + 3-arg `loadfile <url> replace`, compatible with mpv 0.42+ (where arg #3 is integer `index`)
        self.isPlaying = autoPlay
        self.syncLayerDisplayLinkState()
        setPropertyAsync("pause", flag: !autoPlay)
        setPropertyAsync("start", string: startTime > 0.5 ? String(format: "+%.2f", startTime) : "none")

        log("Загрузка потока: \(url.host ?? "cdn")/\(url.lastPathComponent) (старт \(Int(startTime))с, автостарт: \(autoPlay ? "да" : "нет"), cookies: \((cookieHeader?.isEmpty == false) ? "да" : "нет"), субтитры: \(subtitles.count))")

        // Внешние субтитры нельзя добавлять до `MPV_EVENT_FILE_LOADED` — иначе mpv их сбрасывает при открытии нового файла.
        self.pendingSubtitles = subtitles
        self.availableSubtitles = subtitles
        self.activeSubtitleURL = nil

        runCommand(["loadfile", urlStr, "replace"])
        setPropertyAsync("pause", flag: !autoPlay)
    }

    private func attachPendingSubtitlesIfNeeded() {
        guard !pendingSubtitles.isEmpty, mpv != nil else { return }
        let tracks = pendingSubtitles
        pendingSubtitles = []

        // Выбираем русский трек по умолчанию (если есть), иначе первый доступный
        let preferredIdx = tracks.firstIndex(where: {
            let l = $0.language.lowercased()
            return l.contains("рус") || l.contains("rus") || l == "ru"
        }) ?? 0

        for (idx, sub) in tracks.enumerated() {
            let flag = (idx == preferredIdx && subtitlesEnabled) ? "select" : "auto"
            runCommand(["sub-add", sub.url.absoluteString, flag, sub.language])
        }
        if subtitlesEnabled {
            activeSubtitleURL = tracks[preferredIdx].url
            setPropertyAsync("sub-visibility", flag: true)
            setPropertyAsync("sub-scale", double: subtitleScale)
            setPropertyAsync("sub-pos", int64: Int64(subtitlePosition))
        }
        log("Подключены субтитры (\(tracks.count)): активны «\(tracks[preferredIdx].language)»")
    }

    public func selectSubtitleTrack(_ track: SubtitleTrack?) {
        guard let track else {
            subtitlesEnabled = false
            activeSubtitleURL = nil
            setPropertyAsync("sub-visibility", flag: false)
            return
        }
        subtitlesEnabled = true
        activeSubtitleURL = track.url
        setPropertyAsync("sub-visibility", flag: true)
        if let idx = availableSubtitles.firstIndex(where: { $0.url == track.url }) {
            // Внешние треки добавлены по порядку `1...N` — выбираем напрямую или переподключаем через `sub-add select`
            setPropertyAsync("sid", int64: Int64(idx + 1))
        } else {
            runCommand(["sub-add", track.url.absoluteString, "select", track.language])
        }
    }

    public func loadRawTarget(_ target: String, autoPlay: Bool = true) {
        idleReleaseTask?.cancel()
        idleReleaseTask = nil
        _ = ensureInitialized()
        if shadersClearedForIdle {
            shadersClearedForIdle = false
            applyEffectiveEnhancementToMPV()
        }
        runCommand(["loadfile", target, "replace"])
        setPropertyAsync("pause", flag: !autoPlay)
    }

    public func openInExternalPlayer() {
        guard let url = currentStreamURL else { return }
        log("Передача потока во внешний плеер: \(url.absoluteString)")
        setPaused(true)
        NSWorkspace.shared.open(url)
    }

    /// Полностью останавливает поток и демонтирует фоновую буферизацию/таймеры/GPU-ресурсы `libmpv` при простое
    /// (уход со страницы тайтла, переключение/закрытие вкладки или открытие страницы в режиме ожидания клика «Смотреть»),
    /// сохраняя целевой таймкод и длительность для полосы прогресса.
    public func stopForIdle(preserveTime: Double = 0, preserveDuration: Double = 0) {
        if isHoldSpeedActive {
            endHoldSpeed()
        }
        let wasActive = currentStreamURL != nil
            || isPlaying
            || isBuffering
            || isAwaitingNewVideoFrame
            || pendingLoad != nil
            || telemetryTimer != nil
        telemetryTimer?.invalidate()
        telemetryTimer = nil
        pendingLoad = nil
        if !pendingSubtitles.isEmpty {
            pendingSubtitles = []
        }
        if wasActive && mpv != nil {
            runCommand(["stop"])
            setPropertyAsync("pause", flag: true)
            if !shadersClearedForIdle {
                runCommand(["change-list", "glsl-shaders", "clr", ""])
                shadersClearedForIdle = true
            }
        }
        // ВАЖНО: сначала обнуляем currentStreamURL и обновляем таймкод целевой вкладки,
        // и только потом сбрасываем `isPlaying = false`, чтобы Combine-подписчик `$isPlaying`
        // никогда не записал старый таймкод предыдущей вкладки в новую вкладку!
        if currentStreamURL != nil { currentStreamURL = nil }
        didReportEOFForCurrentStream = false
        let clampedTime = max(0, preserveTime)
        if abs(currentTime - clampedTime) >= 0.05 {
            currentTime = clampedTime
        }
        if preserveDuration > 0 && abs(duration - preserveDuration) >= 0.05 {
            duration = preserveDuration
        } else if preserveDuration <= 0 && duration != 0 {
            duration = 0
        }
        throttleState.resetTimePos(clampedTime)
        if isPlaying { isPlaying = false }
        if isAwaitingNewVideoFrame { isAwaitingNewVideoFrame = false }
        if isBuffering { isBuffering = false }
        if lastStreamError != nil { lastStreamError = nil }
        if lastFailureEvent != nil { lastFailureEvent = nil }
        if wasActive || lastVideoWidth != 0 || lastVideoHeight != 0 {
            throttleState.resetVideoDimensions()
            lastVideoWidth = 0
            lastVideoHeight = 0
        }
        if telemetry.videoResolution != "—" {
            telemetry.videoResolution = "—"
        }
        if isUpscalerBypassedForHighRes {
            isUpscalerBypassedForHighRes = false
        }
        if let layer = activeGLLayer {
            layer.isAsynchronous = false
            layer.setDisplayLinkPlaying(false)
            layer.setOpticalFlowMode(.off)
            layer.teardownFrameGenResources()
            layer.setBlankFrame(true)
        }
        scheduleIdleEngineRelease()
    }

    /// `true`, если libmpv / OpenGL-контексты / render-контекст ещё живы (заняты GPU и RAM).
    /// Используется watchdog-ом `AppState`, чтобы надёжно освобождать плеер, когда не открыта ни одна вкладка тайтла.
    public var holdsLiveResources: Bool {
        mpv != nil || renderContext != nil || sharedGLContext != nil
    }

    /// Планирует полное освобождение GPU/VRAM (`releaseEngineContextsSafely`) через 0.9с простоя.
    /// Если состояние ещё не чистое (переходная гонка при остановке воспроизведения), повторяет попытку
    /// вместо молчаливого отказа: иначе отмена задачи в `attachLayer`/`ensureInitialized` оставляла бы
    /// libmpv с сотнями МБ IOSurface/FBO навсегда и роняла 120 Гц плавность интерфейса после просмотра.
    private func scheduleIdleEngineRelease(attempt: Int = 0) {
        guard mpv != nil || renderContext != nil || sharedGLContext != nil else { return }
        guard attempt < 20 else { return }
        idleReleaseTask?.cancel()
        idleReleaseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard !Task.isCancelled, let self else { return }
            guard self.currentStreamURL == nil,
                  self.pendingLoad == nil,
                  !self.isPlaying,
                  !self.suppressOffscreenFrameSkip else {
                self.scheduleIdleEngineRelease(attempt: attempt + 1)
                return
            }
            self.releaseEngineContextsSafely()
        }
    }

    private func releaseEngineContextsSafely() {
        idleReleaseTask?.cancel()
        idleReleaseTask = nil
        telemetryTimer?.invalidate()
        telemetryTimer = nil

        if let layer = activeGLLayer {
            layer.isAsynchronous = false
            layer.setDisplayLinkPlaying(false)
            layer.setOpticalFlowMode(.off)
            layer.teardownFrameGenResources()
            layer.renderContext = nil
            layer.sharedGLContext = nil
            layer.sharedPixelFormat = nil
            activeGLLayer = nil
        }

        if let rCtx = renderContext, let glCtx = sharedGLContext {
            CGLLockContext(glCtx)
            CGLSetCurrentContext(glCtx)
            rezka_mpv_render_set_update_callback(rCtx, nil, nil)
            rezka_mpv_render_free(rCtx)
            glFlush()
            CGLUnlockContext(glCtx)
            renderContext = nil
        } else {
            renderContext = nil
        }

        if let glCtx = sharedGLContext {
            CGLReleaseContext(glCtx)
            sharedGLContext = nil
        }
        if let pix = sharedPixelFormat {
            CGLReleasePixelFormat(pix)
            sharedPixelFormat = nil
        }

        if let handle = mpv {
            self.mpv = nil
            self.isEventLoopRunning = false
            self.shadersClearedForIdle = false
            let rawHandle = UInt(bitPattern: handle)
            let stopGate = self.eventLoopStopGate
            stopGate.markStopping(rawHandle)
            rezka_mpv_wakeup(handle)
            eventQueue.async {
                if let ptr = OpaquePointer(bitPattern: rawHandle) {
                    rezka_mpv_terminate_destroy(ptr)
                }
                stopGate.clear(rawHandle)
            }
        }

        log("Гибернация завершена: libmpv + OpenGL-контексты освобождены (VRAM/RAM возвращены системе)")
    }

    public func togglePlayPause() {
        guard currentStreamURL != nil else { return }
        if mpv != nil {
            runCommand(["cycle", "pause"])
        } else {
            isPlaying.toggle()
        }
    }

    public func setPaused(_ paused: Bool) {
        if !paused && currentStreamURL == nil { return }
        if mpv != nil {
            setPropertyAsync("pause", flag: paused)
        } else {
            isPlaying = !paused
        }
    }

    public func seek(to seconds: Double) {
        let clamped = max(0, duration > 0 ? min(seconds, duration) : seconds)
        currentTime = clamped
        throttleState.resetTimePos(clamped)
        activeGLLayer?.resetOpticalFlowHistory()
        guard mpv != nil else { return }
        runCommand(["seek", String(format: "%.2f", clamped), "absolute"])
    }

    public func seekRelative(_ delta: Double) {
        let target = max(0, currentTime + delta)
        currentTime = target
        throttleState.resetTimePos(target)
        activeGLLayer?.resetOpticalFlowHistory()
        guard mpv != nil else { return }
        runCommand(["seek", String(format: "%.2f", delta), "relative"])
    }

    public func frameStepForward() {
        runCommand(["frame-step"])
    }

    public func frameStepBackward() {
        runCommand(["frame-back-step"])
    }

    public func setSpeed(_ speed: Double) {
        let clamped = min(max(speed, 0.25), 3.0)
        playbackSpeed = clamped
        setPropertyAsync("speed", double: clamped)
    }

    // MARK: - Hold-to-2x Speed

    private var isCursorHiddenForHoldSpeed = false

    public func beginHoldSpeed(multiplier: Double? = nil) {
        guard !isHoldSpeedActive else { return }
        preHoldSpeed = playbackSpeed
        isHoldSpeedActive = true
        if !isCursorHiddenForHoldSpeed {
            NSCursor.hide()
            isCursorHiddenForHoldSpeed = true
        }
        let target = multiplier ?? config.holdToSpeedMultiplier
        setSpeed(target)
    }

    public func endHoldSpeed() {
        guard isHoldSpeedActive else { return }
        isHoldSpeedActive = false
        if isCursorHiddenForHoldSpeed {
            NSCursor.unhide()
            isCursorHiddenForHoldSpeed = false
        }
        setSpeed(preHoldSpeed)
    }

    // MARK: - Audio & Subtitles

    public func setVolume(_ value: Double) {
        let clamped = min(max(value, 0), Double(config.volumeBoostMaxPercent))
        volume = clamped
        setPropertyAsync("volume", double: clamped)
    }

    public func toggleMute() {
        isMuted.toggle()
        setPropertyAsync("mute", flag: isMuted)
    }

    public func setSubtitlesEnabled(_ enabled: Bool) {
        subtitlesEnabled = enabled
        setPropertyAsync("sub-visibility", flag: enabled)
    }

    public func setSubtitleScale(_ scale: Double) {
        let clamped = min(max(scale, 0.5), 2.5)
        subtitleScale = clamped
        setPropertyAsync("sub-scale", double: clamped)
    }

    public func setSubtitlePosition(_ pos: Int) {
        let clamped = min(max(pos, 50), 100)
        subtitlePosition = clamped
        setPropertyAsync("sub-pos", int64: Int64(clamped))
    }

    // MARK: - Video Enhancement Rack (100% Async — Never Blocks Main Thread!)

    public func applyEnhancement(preset: UpscalePreset, interpolation: InterpolationMode) {
        activePreset = preset
        activeInterpolation = interpolation
        applyEffectiveEnhancementToMPV()
    }

    private func applyEffectiveEnhancementToMPV() {
        let shouldBypass = VideoEnhancementPipeline.shouldBypassUpscaler(
            videoWidth: lastVideoWidth,
            videoHeight: lastVideoHeight
        )
        if isUpscalerBypassedForHighRes != shouldBypass {
            isUpscalerBypassedForHighRes = shouldBypass
        }

        let appliedPreset = shouldBypass ? .off : activePreset
        let shaderDir = pipeline.directive(for: appliedPreset)
        let interpDir = pipeline.interpolationDirective(for: activeInterpolation)

        telemetry.activePreset = appliedPreset
        telemetry.interpolation = activeInterpolation
        telemetry.estimatedGPULoadPercent = min(100, shaderDir.estimatedGPULoadPercent + interpDir.additionalGPULoadPercent)

        guard mpv != nil else { return }
        shadersClearedForIdle = false

        setPropertyAsync("scale", string: shaderDir.scale)
        setPropertyAsync("cscale", string: shaderDir.cscale)
        setPropertyAsync("dscale", string: shaderDir.dscale)

        if shaderDir.glslShaders.isEmpty {
            runCommand(["change-list", "glsl-shaders", "clr", ""])
        } else {
            let shaderList = shaderDir.glslShaders.joined(separator: ":")
            runCommand(["change-list", "glsl-shaders", "set", shaderList])
        }

        let displayFPS = detectDisplayRefreshRate()
        self.targetDisplayFPS = displayFPS

        // libmpv всегда держим на стабильном `video-sync=audio` и `interpolation=no` —
        // реальную 2x / 60-120 Гц генерацию кадров с компенсацией движения выполняет наш GPU-шейдер OpticalFlowFrameGen!
        setPropertyAsync("interpolation", flag: false)
        setPropertyAsync("video-sync", string: "audio")
        setPropertyAsync("display-fps-override", double: 0.0)
        setPropertyAsync("sharpen", double: videoSharpness)
        setPropertyAsync("saturation", double: videoSaturation)
        syncLayerDisplayLinkState()
        syncLayerTiming()

        if shouldBypass && activePreset != .off {
            log("Апскейлер «\(activePreset.shortName)» автоотключён для \(lastVideoWidth)×\(lastVideoHeight) (≥1440p), генерация кадров: \(activeInterpolation.displayName)")
        } else {
            log("Применён пресет видео: \(appliedPreset.shortName) (GLSL: \(shaderDir.glslShaders.count), scale: \(shaderDir.scale)), генерация кадров: \(activeInterpolation.displayName)")
        }
    }

    private func handleVideoDimensionUpdate(width: Int64? = nil, height: Int64? = nil) {
        if let width { lastVideoWidth = width }
        if let height { lastVideoHeight = height }
        if lastVideoWidth > 0 && lastVideoHeight > 0 {
            let res = "\(lastVideoWidth)×\(lastVideoHeight)"
            if telemetry.videoResolution != res {
                telemetry.videoResolution = res
            }
        }
        let shouldBypass = VideoEnhancementPipeline.shouldBypassUpscaler(
            videoWidth: lastVideoWidth,
            videoHeight: lastVideoHeight
        )
        if shouldBypass != isUpscalerBypassedForHighRes {
            isUpscalerBypassedForHighRes = shouldBypass
            applyEffectiveEnhancementToMPV()
        }
    }

    public func setVideoSharpness(_ value: Double) {
        let clamped = (min(max(value, 0.0), 1.5) * 20).rounded() / 20
        videoSharpness = clamped
        guard mpv != nil else { return }
        setPropertyAsync("sharpen", double: clamped)
    }

    public func setVideoSaturation(_ value: Double) {
        let clamped = min(max(value.rounded(), -50.0), 50.0)
        videoSaturation = clamped
        guard mpv != nil else { return }
        setPropertyAsync("saturation", double: clamped)
    }

    public func resetVideoPictureControls() {
        setVideoSharpness(0.0)
        setVideoSaturation(0.0)
    }

    /// Передаёт слою стабильную частоту исходника и дисплея для vsync-привязки ML-фазы и GPU-фолбэка.
    private func syncLayerTiming() {
        guard let layer = activeGLLayer else { return }
        let hz = targetDisplayFPS > 0 ? targetDisplayFPS : detectDisplayRefreshRate()
        let containerFPS = telemetry.fps
        layer.setDisplayRefreshRate(hz)
        layer.setSourceFrameRate(containerFPS > 1.0 ? containerFPS * max(0.1, playbackSpeed) : 0)
    }

    private func detectDisplayRefreshRate() -> Double {
        let screenFPS = Double(activeGLLayer?.superlayer?.delegate as? NSView != nil
            ? ((activeGLLayer?.superlayer?.delegate as? NSView)?.window?.screen?.maximumFramesPerSecond ?? NSScreen.main?.maximumFramesPerSecond ?? 60)
            : (NSScreen.main?.maximumFramesPerSecond ?? 60))
        return min(max(screenFPS, 60.0), 120.0)
    }

    // MARK: - Sleep Timer

    public func setSleepTimer(minutes: Int?) {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepTimerRemainingMinutes = minutes

        guard let minutes, minutes > 0 else { return }
        sleepTimerTask = Task { [weak self] in
            var remaining = minutes
            while remaining > 0 {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                if Task.isCancelled { return }
                remaining -= 1
                self?.sleepTimerRemainingMinutes = remaining > 0 ? remaining : nil
            }
            if !Task.isCancelled {
                self?.setPaused(true)
            }
        }
    }

    // MARK: - Event Loop & Governor

    private func runCommand(_ args: [String]) {
        guard let mpv else { return }
        var cStrings = args.map { strdup($0) }
        cStrings.append(nil)
        defer {
            for ptr in cStrings where ptr != nil {
                free(ptr)
            }
        }
        cStrings.withUnsafeMutableBufferPointer { buffer in
            buffer.baseAddress?.withMemoryRebound(to: UnsafePointer<CChar>?.self, capacity: buffer.count) { rebound in
                _ = rezka_mpv_command_async(mpv, 0, rebound)
            }
        }
    }

    private func startEventLoop() {
        guard !isEventLoopRunning, let handle = mpv else { return }
        isEventLoopRunning = true

        let rawHandle = UInt(bitPattern: handle)
        let stopGate = self.eventLoopStopGate
        eventQueue.async { [weak self] in
            guard let mpvPtr = OpaquePointer(bitPattern: rawHandle) else { return }
            while let self {
                if stopGate.isStopping(rawHandle) { break }
                guard let eventPtr = rezka_mpv_wait_event(mpvPtr, 0.25) else { break }
                if stopGate.isStopping(rawHandle) { break }
                let event = eventPtr.pointee
                if event.event_id == MPV_EVENT_NONE { continue }
                if event.event_id == MPV_EVENT_SHUTDOWN { break }

                if event.event_id == MPV_EVENT_LOG_MESSAGE, let dataPtr = event.data {
                    let msg = dataPtr.assumingMemoryBound(to: mpv_event_log_message.self).pointee
                    if let prefixPtr = msg.prefix, let textPtr = msg.text {
                        let prefix = String(cString: prefixPtr)
                        let text = String(cString: textPtr).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !text.isEmpty {
                            Task { @MainActor in
                                self.log("[\(prefix)] \(text)")
                            }
                        }
                    }
                } else if event.event_id == MPV_EVENT_FILE_LOADED {
                    Task { @MainActor in
                        self.attachPendingSubtitlesIfNeeded()
                        if self.currentStreamURL != nil && self.isAwaitingNewVideoFrame {
                            self.isAwaitingNewVideoFrame = false
                            self.activeGLLayer?.setBlankFrame(false)
                            self.activeGLLayer?.setNeedsDisplay()
                        }
                    }
                } else if event.event_id == MPV_EVENT_PLAYBACK_RESTART {
                    Task { @MainActor in
                        if self.currentStreamURL != nil {
                            self.isAwaitingNewVideoFrame = false
                            self.activeGLLayer?.setBlankFrame(false)
                            self.activeGLLayer?.resetOpticalFlowHistory()
                            if let layer = self.activeGLLayer, layer.bounds.width > 1, layer.bounds.height > 1 {
                                layer.display()
                            }
                        }
                    }
                } else if event.event_id == MPV_EVENT_VIDEO_RECONFIG {
                    Task { @MainActor in
                        if self.currentStreamURL != nil {
                            if self.isAwaitingNewVideoFrame {
                                self.isAwaitingNewVideoFrame = false
                                self.activeGLLayer?.setBlankFrame(false)
                            }
                            self.activeGLLayer?.setNeedsDisplay()
                        }
                    }
                } else if event.event_id == MPV_EVENT_END_FILE, let dataPtr = event.data {
                    let endFile = dataPtr.assumingMemoryBound(to: mpv_event_end_file.self).pointee
                    Task { @MainActor in
                        if endFile.error < 0 {
                            let errStr = String(cString: rezka_mpv_error_string(endFile.error))
                            self.lastStreamError = "Ошибка загрузки потока (\(errStr))"
                            self.lastFailureEvent = StreamLoadFailureEvent(
                                streamURL: self.currentStreamURL,
                                mpvError: errStr
                            )
                            self.log("MPV_EVENT_END_FILE ошибка: \(errStr) для \(self.currentStreamURL?.absoluteString ?? "nil")")
                        } else if endFile.reason == 0 {
                            self.playbackFinishedEventCount += 1
                        }
                    }
                } else if event.event_id == MPV_EVENT_PROPERTY_CHANGE, let dataPtr = event.data {
                    let prop = dataPtr.assumingMemoryBound(to: mpv_event_property.self).pointee
                    self.handlePropertyEvent(id: event.reply_userdata, prop: prop)
                }
            }
        }
    }

    nonisolated private func handlePropertyEvent(id: UInt64, prop: mpv_event_property) {
        guard let propID = PropID(rawValue: id), let data = prop.data else { return }

        switch prop.format {
        case MPV_FORMAT_DOUBLE:
            let val = data.assumingMemoryBound(to: Double.self).pointee
            switch propID {
            case .timePos:
                guard throttleState.shouldDispatchTimePos(val) else { return }
                Task { @MainActor in
                    self.currentTime = val
                    if self.isAwaitingNewVideoFrame && self.currentStreamURL != nil && val > 0.05 {
                        self.isAwaitingNewVideoFrame = false
                        self.activeGLLayer?.setBlankFrame(false)
                    }
                }
            case .duration:
                Task { @MainActor in
                    if abs(self.duration - val) >= 0.05 {
                        self.duration = val
                    }
                }
            case .speed:
                Task { @MainActor in
                    if abs(self.playbackSpeed - val) >= 0.01 {
                        self.playbackSpeed = val
                        self.syncLayerTiming()
                    }
                }
            case .volume:
                Task { @MainActor in
                    if abs(self.volume - val) >= 0.5 {
                        self.volume = val
                    }
                }
            case .fps:
                throttleState.recordTelemetry(fps: val)
            case .estimatedVFFPS:
                throttleState.recordTelemetry(estimatedVFFPS: val)
            case .cacheDuration:
                throttleState.recordTelemetry(cacheDuration: val)
            case .videoBitrate:
                throttleState.recordTelemetry(videoBitrateMbps: max(0, val / 1_000_000.0))
            default:
                break
            }

        case MPV_FORMAT_FLAG:
            let val = data.assumingMemoryBound(to: Int32.self).pointee != 0
            Task { @MainActor in
                switch propID {
                case .pause:
                    let playing = !val
                    if self.isPlaying != playing {
                        self.isPlaying = playing
                        self.syncLayerDisplayLinkState()
                    }
                case .mute:
                    if self.isMuted != val { self.isMuted = val }
                case .pausedForCache:
                    if self.isBuffering != val { self.isBuffering = val }
                case .eofReached:
                    // При `keep-open=yes` libmpv не шлёт MPV_EVENT_END_FILE в конце видео —
                    // вместо этого выставляется флаг `eof-reached=yes`. Ловим его для автоперехода к следующей серии!
                    if val, self.currentStreamURL != nil, self.duration > 10, !self.didReportEOFForCurrentStream {
                        self.didReportEOFForCurrentStream = true
                        self.playbackFinishedEventCount += 1
                    } else if !val {
                        self.didReportEOFForCurrentStream = false
                    }
                default: break
                }
            }

        case MPV_FORMAT_INT64:
            let val = data.assumingMemoryBound(to: Int64.self).pointee
            switch propID {
            case .droppedFrames:
                throttleState.recordTelemetry(droppedFrames: Int(val))
            case .videoWidth:
                throttleState.recordTelemetry(videoWidth: val)
                Task { @MainActor [weak self] in
                    self?.handleVideoDimensionUpdate(width: val)
                }
            case .videoHeight:
                throttleState.recordTelemetry(videoHeight: val)
                Task { @MainActor [weak self] in
                    self?.handleVideoDimensionUpdate(height: val)
                }
            default:
                break
            }

        case MPV_FORMAT_STRING:
            if propID == .hwdecCurrent,
               let cStr = data.assumingMemoryBound(to: UnsafePointer<CChar>?.self).pointee {
                let str = String(cString: cStr)
                throttleState.recordTelemetry(hwdec: str.isEmpty ? "программный" : str)
            }

        default:
            break
        }
    }

    private func startGovernorTimer() {
        telemetryTimer?.invalidate()
        telemetryTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.flushTelemetryAndSampleGovernor()
            }
        }
    }

    private func flushTelemetryAndSampleGovernor() {
        guard isPlaying else { return }
        var next = telemetry
        var changed = throttleState.drainTelemetry(into: &next, width: &lastVideoWidth, height: &lastVideoHeight)

        // Измеряем реальный выходной FPS, отрисованный в `MPVOpenGLLayer` (отражает реальную работу GPU-интерполяции 60/120 Гц)
        let now = CFAbsoluteTimeGetCurrent()
        let elapsed = now - lastRenderFPSMeasurementTime
        if elapsed >= 0.8 {
            let drawn = consumeDrawnFrames()
            let measuredFPS = isPlaying ? (Double(drawn) / elapsed) : 0.0
            lastRenderFPSMeasurementTime = now
            if measuredFPS > 1.0 {
                if abs(next.estimatedOutputFPS - measuredFPS) >= 0.5 {
                    next.estimatedOutputFPS = measuredFPS
                    changed = true
                }
            }
        }

        governorTickCounter += 1
        let shouldEvaluateGovernor = (governorTickCounter % 2 == 0)

        if shouldEvaluateGovernor {
            let thermal = ProcessInfo.processInfo.thermalState
            let thermalLabel: String = {
                switch thermal {
                case .nominal: return "Норма"
                case .fair: return "Умеренный"
                case .serious: return "Высокий"
                case .critical: return "Критический"
                @unknown default: return "Норма"
                }
            }()
            if next.thermalState != thermalLabel {
                next.thermalState = thermalLabel
                changed = true
            }

            if changed && next != telemetry {
                telemetry = next
            }
            syncLayerTiming()

            guard isPlaying else { return }

            if let decision = governor.evaluate(
                droppedFramesTotal: telemetry.droppedFrames,
                thermalState: thermal,
                currentPreset: effectivePreset,
                currentInterpolation: activeInterpolation
            ) {
                let nextRequestedPreset = isUpscalerBypassedForHighRes ? activePreset : decision.newPreset
                applyEnhancement(preset: nextRequestedPreset, interpolation: decision.newInterpolation)
                showGovernorToast(decision.reason)
            }
        } else if changed && next != telemetry {
            telemetry = next
        }
    }

    private func showGovernorToast(_ message: String) {
        governorToastMessage = message
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            if self?.governorToastMessage == message {
                self?.governorToastMessage = nil
            }
        }
    }

    public func shutdown() {
        if isCursorHiddenForHoldSpeed {
            NSCursor.unhide()
            isCursorHiddenForHoldSpeed = false
        }
        sleepTimerTask?.cancel()
        releaseEngineContextsSafely()
    }
}
