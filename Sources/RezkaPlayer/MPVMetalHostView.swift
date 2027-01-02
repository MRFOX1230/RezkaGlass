import SwiftUI
import AppKit
import QuartzCore
import OpenGL.GL3
import CMPVBridge

/// Нативный слой `CAOpenGLLayer`, рисующий видеокадры из `mpv_render_context`
/// с аппаратным ускорением Apple Silicon (`IOSurface` + `videotoolbox`) и поддержкой Retina.
/// Потокобезопасен на любом потоке CoreAnimation благодаря `CGLLockContext`.
@available(macOS, deprecated: 10.14)
public final class MPVOpenGLLayer: CAOpenGLLayer {
    var sharedPixelFormat: CGLPixelFormatObj?
    var sharedGLContext: CGLContextObj?
    var renderContext: OpaquePointer?
    /// Управляется `MPVEngine` потокобезопасно: при активной генерации кадров (`isAsynchronous = true`)
    /// `CAOpenGLLayer` рисует по аппаратному vsync (60/120 Гц) только во время воспроизведения.
    private let stateLock = NSLock()
    private var _isPlayingForDisplayLink: Bool = false
    private var _isBlankFrame: Bool = false
    private var _opticalFlowMode: OpticalFlowOutputMode = .off
    private var _sourceFrameRate: Double = 0
    private var _displayRefreshRate: Double = 60
    private let fallbackGLSLGen = OpticalFlowFrameGen()
    private var neuralGenBox: AnyObject?
    var onFrameDrawn: (() -> Void)?

    // Счётчик подряд идущих ошибок `rezka_mpv_render_draw_gl`: при сбое mpv
    // удерживаем последний валидный FBO слоя, а не «мусорное» содержимое буфера.
    private var consecutiveRenderDrawFailures = 0
    var onRenderDrawFailure: ((Int32, Int) -> Void)?

    private func noteRenderDrawSuccess() {
        stateLock.lock()
        consecutiveRenderDrawFailures = 0
        stateLock.unlock()
    }

    private func noteRenderDrawFailure(_ status: Int32) {
        stateLock.lock()
        consecutiveRenderDrawFailures += 1
        let total = consecutiveRenderDrawFailures
        stateLock.unlock()
        if total >= 3 {
            onRenderDrawFailure?(status, total)
        }
    }

    @available(macOS 15.4, *)
    private func resolveNeuralGen() -> AppleNeuralFrameGen? {
        guard AppleNeuralFrameGen.isAvailableOnThisMac else { return nil }
        if let existing = neuralGenBox as? AppleNeuralFrameGen {
            return existing
        }
        let created = AppleNeuralFrameGen()
        stateLock.lock()
        let sourceFPS = _sourceFrameRate
        let displayFPS = _displayRefreshRate
        stateLock.unlock()
        created.setDisplayRefreshRate(displayFPS)
        created.setSourceFrameRate(sourceFPS)
        neuralGenBox = created
        return created
    }

    /// Стабильная частота исходника (`estimated-vf-fps × скорость`), обновляется из `MPVEngine`.
    func setSourceFrameRate(_ fps: Double) {
        stateLock.lock()
        _sourceFrameRate = fps
        stateLock.unlock()
        fallbackGLSLGen.setSourceFrameRate(fps)
        if #available(macOS 15.4, *), let neural = neuralGenBox as? AppleNeuralFrameGen {
            neural.setSourceFrameRate(fps)
        }
    }

    /// Частота обновления дисплея для привязки ML-фазы к тактам vsync.
    func setDisplayRefreshRate(_ hz: Double) {
        stateLock.lock()
        _displayRefreshRate = hz
        stateLock.unlock()
        if #available(macOS 15.4, *), let neural = neuralGenBox as? AppleNeuralFrameGen {
            neural.setDisplayRefreshRate(hz)
        }
    }

    func setDisplayLinkPlaying(_ playing: Bool) {
        stateLock.lock()
        _isPlayingForDisplayLink = playing
        stateLock.unlock()
    }

    func setBlankFrame(_ blank: Bool) {
        stateLock.lock()
        _isBlankFrame = blank
        stateLock.unlock()
    }

    func setOpticalFlowMode(_ mode: OpticalFlowOutputMode) {
        stateLock.lock()
        let changed = (_opticalFlowMode != mode)
        _opticalFlowMode = mode
        stateLock.unlock()
        if changed {
            resetOpticalFlowHistory()
        }
        if mode == .off {
            if changed {
                teardownFrameGenResources()
            }
        } else {
            if #available(macOS 15.4, *), let neural = resolveNeuralGen() {
                neural.prewarm(mode: mode)
            }
        }
    }

    func resetOpticalFlowHistory() {
        fallbackGLSLGen.resetHistory()
        if #available(macOS 15.4, *), let neural = neuralGenBox as? AppleNeuralFrameGen {
            neural.resetHistory()
        }
    }

    /// Освобождает все FBO, `IOSurface`-текстуры, GLSL-программы и сессию `VTFrameProcessor` из `sharedGLContext`.
    func teardownFrameGenResources() {
        let neuralBox = neuralGenBox
        neuralGenBox = nil
        if let glCtx = sharedGLContext {
            CGLLockContext(glCtx)
            CGLSetCurrentContext(glCtx)
            fallbackGLSLGen.teardownGLResources()
            if #available(macOS 15.4, *), let neural = neuralBox as? AppleNeuralFrameGen {
                neural.teardownGLResources()
            }
            glFlush()
            CGLUnlockContext(glCtx)
        }
    }

    deinit {
        teardownFrameGenResources()
    }

    private var isPlayingForDisplayLink: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _isPlayingForDisplayLink
    }

    private var isBlankFrame: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _isBlankFrame
    }

    private var opticalFlowMode: OpticalFlowOutputMode {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _opticalFlowMode
    }

    public override init() {
        super.init()
        isOpaque = true
        isAsynchronous = false
        needsDisplayOnBoundsChange = true
        backgroundColor = NSColor.black.cgColor
        autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
    }

    public override init(layer: Any) {
        super.init(layer: layer)
        if let other = layer as? MPVOpenGLLayer {
            self.sharedPixelFormat = other.sharedPixelFormat
            self.sharedGLContext = other.sharedGLContext
            self.renderContext = other.renderContext
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func copyCGLPixelFormat(forDisplayMask mask: UInt32) -> CGLPixelFormatObj {
        if let shared = sharedPixelFormat {
            return CGLRetainPixelFormat(shared)
        }
        return super.copyCGLPixelFormat(forDisplayMask: mask)
    }

    public override func copyCGLContext(forPixelFormat pf: CGLPixelFormatObj) -> CGLContextObj {
        if let shared = sharedGLContext {
            return CGLRetainContext(shared)
        }
        return super.copyCGLContext(forPixelFormat: pf)
    }

    public override func canDraw(
        inCGLContext ctx: CGLContextObj,
        pixelFormat pf: CGLPixelFormatObj,
        forLayerTime t: CFTimeInterval,
        displayTime ts: UnsafePointer<CVTimeStamp>?
    ) -> Bool {
        guard bounds.width > 1 && bounds.height > 1 && renderContext != nil else {
            return false
        }
        if isAsynchronous {
            return isPlayingForDisplayLink
        }
        return true
    }

    public override func draw(
        inCGLContext ctx: CGLContextObj,
        pixelFormat pf: CGLPixelFormatObj,
        forLayerTime t: CFTimeInterval,
        displayTime ts: UnsafePointer<CVTimeStamp>?
    ) {
        CGLLockContext(ctx)
        defer { CGLUnlockContext(ctx) }
        CGLSetCurrentContext(ctx)

        var fbo: GLint = 0
        glGetIntegerv(GLenum(GL_DRAW_FRAMEBUFFER_BINDING), &fbo)

        var viewport: [GLint] = [0, 0, 0, 0]
        glGetIntegerv(GLenum(GL_VIEWPORT), &viewport)
        let width = max(1, viewport[2])
        let height = max(1, viewport[3])

        glClearColor(0, 0, 0, 1)
        glClear(GLbitfield(GL_COLOR_BUFFER_BIT))

        if isBlankFrame {
            glFlush()
            return
        }

        if let rCtx = renderContext {
            let flowMode = opticalFlowMode
            if flowMode != .off && isPlayingForDisplayLink {
                let flags = rezka_mpv_render_update(rCtx)
                let now = CACurrentMediaTime()
                let hasNewDecodedFrame = (flags & UInt64(REZKA_MPV_RENDER_UPDATE_FRAME)) != 0

                // Приоритет 1: Аппаратная нейросеть Apple VideoToolbox VTFrameProcessor (Neural Engine / Metal ML)
                if #available(macOS 15.4, *), let neural = resolveNeuralGen(), !neural.hasFailedPermanently {
                    if hasNewDecodedFrame,
                       let cap = neural.beginCaptureNewMPVFrame(in: ctx, mode: flowMode, now: now) {
                        let capStatus = rezka_mpv_render_draw_gl(rCtx, cap.fbo, cap.width, cap.height)
                        if capStatus == 0 {
                            noteRenderDrawSuccess()
                            glFlush()
                            rezka_mpv_render_report_swap(rCtx)
                            neural.submitNeuralInterpolation(mode: flowMode)
                        } else {
                            // mpv не смог отрисовать кадр в capture-слот — не кормим заготовку нейросети
                            noteRenderDrawFailure(capStatus)
                        }
                    }
                    let result = neural.drawCurrentPhase(
                        to: fbo,
                        width: width,
                        height: height,
                        mode: flowMode,
                        now: now
                    )
                    if result.drawn {
                        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), GLuint(fbo))
                        glFlush()
                        if hasNewDecodedFrame || result.isNewBucket {
                            onFrameDrawn?()
                        }
                    } else {
                        // Первый кадр до захвата в IOSurface или сбой инициализации — рисуем напрямую из mpv без чёрного экрана
                        let drawStatus = rezka_mpv_render_draw_gl(rCtx, fbo, width, height)
                        if drawStatus != 0 {
                            noteRenderDrawFailure(drawStatus)
                            return
                        }
                        noteRenderDrawSuccess()
                        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), GLuint(fbo))
                        glFlush()
                        if hasNewDecodedFrame {
                            rezka_mpv_render_report_swap(rCtx)
                        }
                        onFrameDrawn?()
                    }
                } else {
                    // Фолбэк для macOS 14.0–15.3: наш GLSL Optical Flow
                    if hasNewDecodedFrame,
                       let captureFBO = fallbackGLSLGen.beginCaptureNewMPVFrame(width: width, height: height, now: now) {
                        let capStatus = rezka_mpv_render_draw_gl(rCtx, captureFBO, width, height)
                        if capStatus == 0 {
                            noteRenderDrawSuccess()
                            rezka_mpv_render_report_swap(rCtx)
                        } else {
                            noteRenderDrawFailure(capStatus)
                        }
                    }
                    let phase = fallbackGLSLGen.computePhase(mode: flowMode, now: now)
                    fallbackGLSLGen.drawSynthesized(to: fbo, width: width, height: height, alpha: phase.alpha)
                    glBindFramebuffer(GLenum(GL_FRAMEBUFFER), GLuint(fbo))
                    glFlush()
                    if hasNewDecodedFrame || phase.isNewPhase {
                        onFrameDrawn?()
                    }
                }
            } else {
                if isAsynchronous {
                    _ = rezka_mpv_render_update(rCtx)
                }
                let drawStatus = rezka_mpv_render_draw_gl(rCtx, fbo, width, height)
                if drawStatus != 0 {
                    // mpv не отрисовал кадр: держим в FBO последний валидный кадр слоя вместо
                    // показа потенциально «мусорного» содержимого буфера (в т.ч. сплошного синего).
                    noteRenderDrawFailure(drawStatus)
                    return
                }
                noteRenderDrawSuccess()
                // Restore CoreAnimation's IOSurface FBO binding after mpv resets GL state to defaults
                glBindFramebuffer(GLenum(GL_FRAMEBUFFER), GLuint(fbo))
                glFlush()
                rezka_mpv_render_report_swap(rCtx)
                onFrameDrawn?()
            }
        }
    }
}

/// SwiftUI-обёртка для единственного переиспользуемого видеослоя `libmpv`.
public struct MPVMetalHostView: NSViewRepresentable {
    public let engine: MPVEngine
    public let holdThresholdMs: Int
    public let holdSpeedMultiplier: Double
    public let seekStepSeconds: Double
    public let allowsWindowDrag: Bool
    public let onSingleClick: () -> Void
    public let onDoubleClick: () -> Void
    public let onPointerActivity: () -> Void
    public let onEscapeKey: () -> Void
    public let onToggleFullscreenKey: () -> Void
    public let onPreviousEpisodeKey: () -> Void
    public let onNextEpisodeKey: () -> Void
    public let onConfirmKey: () -> Bool

    @MainActor
    public init(
        engine: MPVEngine,
        holdThresholdMs: Int = 200,
        holdSpeedMultiplier: Double = 2.0,
        seekStepSeconds: Double = 10.0,
        allowsWindowDrag: Bool = false,
        onSingleClick: @escaping () -> Void = {},
        onDoubleClick: @escaping () -> Void = {},
        onPointerActivity: @escaping () -> Void = {},
        onEscapeKey: @escaping () -> Void = {},
        onToggleFullscreenKey: @escaping () -> Void = {},
        onPreviousEpisodeKey: @escaping () -> Void = {},
        onNextEpisodeKey: @escaping () -> Void = {},
        onConfirmKey: @escaping () -> Bool = { false }
    ) {
        self.engine = engine
        self.holdThresholdMs = holdThresholdMs
        self.holdSpeedMultiplier = holdSpeedMultiplier
        self.seekStepSeconds = seekStepSeconds
        self.allowsWindowDrag = allowsWindowDrag
        self.onSingleClick = onSingleClick
        self.onDoubleClick = onDoubleClick
        self.onPointerActivity = onPointerActivity
        self.onEscapeKey = onEscapeKey
        self.onToggleFullscreenKey = onToggleFullscreenKey
        self.onPreviousEpisodeKey = onPreviousEpisodeKey
        self.onNextEpisodeKey = onNextEpisodeKey
        self.onConfirmKey = onConfirmKey
    }

    public func makeNSView(context: Context) -> MPVMetalNSView {
        let view = MPVMetalNSView(engine: engine)
        view.holdThresholdSeconds = Double(holdThresholdMs) / 1000.0
        view.holdSpeedMultiplier = holdSpeedMultiplier
        view.seekStepSeconds = seekStepSeconds
        view.allowsWindowDrag = allowsWindowDrag
        view.onSingleClick = onSingleClick
        view.onDoubleClick = onDoubleClick
        view.onPointerActivity = onPointerActivity
        view.onEscapeKey = onEscapeKey
        view.onToggleFullscreenKey = onToggleFullscreenKey
        view.onPreviousEpisodeKey = onPreviousEpisodeKey
        view.onNextEpisodeKey = onNextEpisodeKey
        view.onConfirmKey = onConfirmKey
        return view
    }

    public func updateNSView(_ nsView: MPVMetalNSView, context: Context) {
        nsView.holdThresholdSeconds = Double(holdThresholdMs) / 1000.0
        nsView.holdSpeedMultiplier = holdSpeedMultiplier
        nsView.seekStepSeconds = seekStepSeconds
        nsView.allowsWindowDrag = allowsWindowDrag
        nsView.onSingleClick = onSingleClick
        nsView.onDoubleClick = onDoubleClick
        nsView.onPointerActivity = onPointerActivity
        nsView.onEscapeKey = onEscapeKey
        nsView.onToggleFullscreenKey = onToggleFullscreenKey
        nsView.onPreviousEpisodeKey = onPreviousEpisodeKey
        nsView.onNextEpisodeKey = onNextEpisodeKey
        nsView.onConfirmKey = onConfirmKey
        nsView.reattachIfVisible()
    }
}

public final class MPVMetalNSView: NSView {
    weak var engine: MPVEngine?
    var holdThresholdSeconds: TimeInterval = 0.20
    var holdSpeedMultiplier: Double = 2.0
    var seekStepSeconds: Double = 10.0
    var allowsWindowDrag: Bool = false
    var onSingleClick: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    var onPointerActivity: (() -> Void)?
    var onEscapeKey: (() -> Void)?
    var onToggleFullscreenKey: (() -> Void)?
    var onPreviousEpisodeKey: (() -> Void)?
    var onNextEpisodeKey: (() -> Void)?
    var onConfirmKey: (() -> Bool)?

    private let glLayer = MPVOpenGLLayer()
    private var trackingArea: NSTrackingArea?
    private var lastSyncedBoundsSize: CGSize = .zero
    private var lastSyncedScale: CGFloat = 0

    private var mouseHoldTimer: Timer?
    private var mouseHoldWatchdogTimer: Timer?
    private var pendingSingleClickTimer: Timer?
    private var mouseUpMonitor: Any?
    private var spaceWatchdogTimer: Timer?
    private var windowResignObserver: NSObjectProtocol?
    private var appResignObserver: NSObjectProtocol?
    private var mouseDownLocation: NSPoint = .zero
    private var mouseDownEvent: NSEvent?
    private var isLeftMouseDown = false
    private var didStartWindowDrag = false
    private var lastMouseScreenLocation: NSPoint?
    private var lastPointerDispatchTime: CFTimeInterval = 0
    private var isMouseHold2xActive = false
    private var suppressNextMouseUpSingleClick = false

    private var spaceHoldTimer: Timer?
    private var isSpaceDown = false
    private var isSpaceHold2xActive = false
    private var keyDownMonitor: Any?
    private var keyUpMonitor: Any?

    @MainActor
    public init(engine: MPVEngine) {
        self.engine = engine
        super.init(frame: .zero)
        // Layer-hosting NSView setup: assign `layer` BEFORE `wantsLayer = true`
        _ = engine.ensureInitialized()
        glLayer.sharedPixelFormat = engine.sharedPixelFormat
        glLayer.sharedGLContext = engine.sharedGLContext
        glLayer.renderContext = engine.renderContext
        glLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
        self.layer = glLayer
        self.wantsLayer = true
        self.layerContentsRedrawPolicy = .duringViewResize

        installResignSafetyObservers()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        mouseHoldTimer?.invalidate()
        mouseHoldWatchdogTimer?.invalidate()
        pendingSingleClickTimer?.invalidate()
        spaceHoldTimer?.invalidate()
        spaceWatchdogTimer?.invalidate()
        if let mouseUpMonitor { NSEvent.removeMonitor(mouseUpMonitor) }
        if let keyDownMonitor { NSEvent.removeMonitor(keyDownMonitor) }
        if let keyUpMonitor { NSEvent.removeMonitor(keyUpMonitor) }
        if let windowResignObserver { NotificationCenter.default.removeObserver(windowResignObserver) }
        if let appResignObserver { NotificationCenter.default.removeObserver(appResignObserver) }
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    public override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let loc = NSEvent.mouseLocation
        if let prev = lastMouseScreenLocation {
            let movedDistance = hypot(loc.x - prev.x, loc.y - prev.y)
            if movedDistance < 2.5 && abs(event.deltaX) < 0.5 && abs(event.deltaY) < 0.5 {
                return
            }
        }
        lastMouseScreenLocation = loc
        // Не дёргаем SwiftUI-состояние HUD на каждом событии трекинга мыши/тачпада (до 120+ Гц):
        // 30 Гц достаточно для показа HUD и сброса таймера автоскрытия, но не создаёт лишнюю нагрузку.
        let now = CACurrentMediaTime()
        if now - lastPointerDispatchTime < 0.033 { return }
        lastPointerDispatchTime = now
        onPointerActivity?()
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            pendingSingleClickTimer?.invalidate()
            pendingSingleClickTimer = nil
            cancelMouseHold()
            cancelSpaceHold()
            removeSpacebarMonitors()
            lastSyncedBoundsSize = .zero
            lastSyncedScale = 0
            glLayer.isAsynchronous = false
            glLayer.setDisplayLinkPlaying(false)
            glLayer.teardownFrameGenResources()
            MainActor.assumeIsolated {
                engine?.detachLayer(glLayer)
            }
        } else {
            installSpacebarMonitors()
            syncScaleAndAttach(forceDisplay: true)
        }
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        syncScaleAndAttach(forceDisplay: true)
    }

    public override func layout() {
        super.layout()
        syncScaleAndAttach(forceDisplay: false)
    }

    func reattachIfVisible() {
        guard window != nil, !isHiddenOrHasHiddenAncestor, bounds.width > 1, bounds.height > 1 else { return }
        MainActor.assumeIsolated {
            engine?.attachLayer(glLayer)
        }
    }

    /// Принудительно переподключает этот видеослой к `MPVEngine` и перезапускает `CVDisplayLink`/перерисовку.
    /// Используется после перехода миниатюра ↔ Fullscreen, чтобы картинка гарантированно оживала без паузы.
    public func forceReattachAndRedraw() {
        guard window != nil, !isHiddenOrHasHiddenAncestor, bounds.width > 1, bounds.height > 1 else { return }
        MainActor.assumeIsolated {
            engine?.attachLayer(glLayer)
            engine?.kickActiveLayerDisplay()
        }
    }

    private func syncScaleAndAttach(forceDisplay: Bool) {
        guard bounds.width > 1, bounds.height > 1 else { return }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let sizeChanged = abs(bounds.width - lastSyncedBoundsSize.width) > 0.5
            || abs(bounds.height - lastSyncedBoundsSize.height) > 0.5
        let scaleChanged = abs(scale - lastSyncedScale) > 0.01

        if sizeChanged || scaleChanged {
            lastSyncedBoundsSize = bounds.size
            lastSyncedScale = scale
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            glLayer.frame = bounds
            if glLayer.contentsScale != scale {
                glLayer.contentsScale = scale
            }
            CATransaction.commit()
        }

        if window != nil && !isHiddenOrHasHiddenAncestor {
            MainActor.assumeIsolated {
                engine?.attachLayer(glLayer)
            }
        }
        if forceDisplay || sizeChanged || scaleChanged {
            glLayer.setNeedsDisplay()
        }
    }

    // MARK: - Удержание ЛКМ для 2x (~200 мс) и надёжная обработка мыши/тачпада

    public override var acceptsFirstResponder: Bool {
        // Клавиатура плеера (Space/стрелки/F/M/Esc) обрабатывается через local NSEvent-мониторы,
        // поэтому MPVMetalNSView НЕ должен становиться firstResponder: после удаления вьюхи из окна
        // AppKit передавал бы firstResponder в NSHostingView, из-за чего SwiftUI начинал на каждом кадре
        // скролла вызывать AccessibilityNode.updateFocusResponder() с полным обходом MultiViewResponder.
        false
    }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    public override func mouseDown(with event: NSEvent) {
        // Снимаем зависший фокус со скрытых текстовых полей (например, поиска на «Главной»),
        // возвращая firstResponder окну (`nil`), а не `self`/NSHostingView.
        if let win = window, let fr = win.firstResponder, fr !== win {
            win.makeFirstResponder(nil)
        }
        if isMouseHold2xActive {
            cancelMouseHold()
        }
        isLeftMouseDown = true
        mouseDownLocation = event.locationInWindow
        mouseDownEvent = event
        didStartWindowDrag = false

        if event.clickCount == 2 {
            // Отменяем отложенный одиночный клик, чтобы двойной клик (вход/выход из Fullscreen)
            // НИКОГДА не ставил видео на паузу и не запускал его сам!
            pendingSingleClickTimer?.invalidate()
            pendingSingleClickTimer = nil
            suppressNextMouseUpSingleClick = true
            isLeftMouseDown = false
            cancelMouseHold()
            onDoubleClick?()
            return
        }

        isMouseHold2xActive = false
        suppressNextMouseUpSingleClick = false
        installMouseUpSafetyMonitor()
        mouseHoldTimer?.invalidate()
        let timer = Timer(timeInterval: holdThresholdSeconds, repeats: false) { [weak self] _ in
            guard let self, self.isLeftMouseDown else { return }
            // Проверяем аппаратное состояние кнопки: если палец уже отпущен с тачпада, НЕ включаем 2x!
            guard (NSEvent.pressedMouseButtons & 1) != 0, self.window != nil else {
                self.cancelMouseHold()
                return
            }
            self.isMouseHold2xActive = true
            self.suppressNextMouseUpSingleClick = true
            self.startMouseHoldWatchdog()
            Task { @MainActor in
                self.engine?.beginHoldSpeed(multiplier: self.holdSpeedMultiplier)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        mouseHoldTimer = timer
    }

    public override func mouseDragged(with event: NSEvent) {
        guard allowsWindowDrag, !didStartWindowDrag else { return }
        let dist = hypot(event.locationInWindow.x - mouseDownLocation.x, event.locationInWindow.y - mouseDownLocation.y)
        if dist > 4 {
            didStartWindowDrag = true
            isLeftMouseDown = false
            cancelMouseHold()
            let dragEvent = mouseDownEvent ?? event
            mouseDownEvent = nil
            window?.performDrag(with: dragEvent)
        }
    }

    public override func mouseUp(with event: NSEvent) {
        completeLeftMouseUp(clickCount: event.clickCount)
    }

    private func completeLeftMouseUp(clickCount: Int) {
        guard isLeftMouseDown || isMouseHold2xActive || suppressNextMouseUpSingleClick else { return }
        isLeftMouseDown = false
        mouseHoldTimer?.invalidate()
        mouseHoldTimer = nil
        mouseDownEvent = nil
        stopMouseHoldReleaseSafety()

        if didStartWindowDrag {
            didStartWindowDrag = false
            return
        }

        if isMouseHold2xActive || suppressNextMouseUpSingleClick {
            suppressNextMouseUpSingleClick = false
            cancelMouseHold()
        } else if clickCount != 2 {
            // Ждём 220 мс, чтобы отличить одиночный клик (пауза/плей) от первого клика двойного клика (Fullscreen)
            pendingSingleClickTimer?.invalidate()
            let timer = Timer(timeInterval: 0.22, repeats: false) { [weak self] _ in
                guard let self else { return }
                self.pendingSingleClickTimer = nil
                self.onSingleClick?()
            }
            RunLoop.main.add(timer, forMode: .common)
            pendingSingleClickTimer = timer
        }
    }

    private func installMouseUpSafetyMonitor() {
        if let mouseUpMonitor {
            NSEvent.removeMonitor(mouseUpMonitor)
            self.mouseUpMonitor = nil
        }
        mouseUpMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp, .otherMouseUp, .rightMouseUp]) { [weak self] event in
            guard let self else { return event }
            if event.type == .leftMouseUp {
                // Если mouseUp был перехвачен всплывшим HUD или ScrollView — всё равно корректно завершаем клик/удержание
                DispatchQueue.main.async { [weak self] in
                    self?.completeLeftMouseUp(clickCount: event.clickCount)
                }
            } else {
                self.cancelMouseHold()
            }
            return event
        }
    }

    private func startMouseHoldWatchdog() {
        mouseHoldWatchdogTimer?.invalidate()
        let wd = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in
            guard let self else { return }
            if (NSEvent.pressedMouseButtons & 1) == 0 || self.window == nil {
                self.isLeftMouseDown = false
                self.cancelMouseHold()
            }
        }
        RunLoop.main.add(wd, forMode: .common)
        mouseHoldWatchdogTimer = wd
    }

    private func stopMouseHoldReleaseSafety() {
        mouseHoldWatchdogTimer?.invalidate()
        mouseHoldWatchdogTimer = nil
        if let mouseUpMonitor {
            NSEvent.removeMonitor(mouseUpMonitor)
            self.mouseUpMonitor = nil
        }
    }

    private func cancelMouseHold() {
        isLeftMouseDown = false
        mouseHoldTimer?.invalidate()
        mouseHoldTimer = nil
        stopMouseHoldReleaseSafety()
        if isMouseHold2xActive {
            isMouseHold2xActive = false
            Task { @MainActor in
                self.engine?.endHoldSpeed()
            }
        }
    }

    private func cancelSpaceHold() {
        isSpaceDown = false
        spaceHoldTimer?.invalidate()
        spaceHoldTimer = nil
        spaceWatchdogTimer?.invalidate()
        spaceWatchdogTimer = nil
        if isSpaceHold2xActive {
            isSpaceHold2xActive = false
            Task { @MainActor in
                self.engine?.endHoldSpeed()
            }
        }
    }

    private func installResignSafetyObservers() {
        windowResignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self, let win = note.object as? NSWindow, win === self.window else { return }
            self.cancelMouseHold()
            self.cancelSpaceHold()
        }
        appResignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.cancelMouseHold()
            self?.cancelSpaceHold()
        }
    }

    // MARK: - Удержание Пробела для 2x и горячие клавиши (игнорируются только в реально видимых полях ввода)

    private static func isEffectivelyVisible(_ view: NSView) -> Bool {
        var cur: NSView? = view
        while let v = cur {
            if v.isHidden || v.alphaValue <= 0.01 { return false }
            if let layer = v.layer, layer.isHidden || layer.opacity <= 0.01 { return false }
            cur = v.superview
        }
        return true
    }

    private func isTypingInVisibleTextField() -> Bool {
        let activeWin = NSApp.keyWindow ?? window
        guard let responder = activeWin?.firstResponder else { return false }
        guard responder is NSTextView || responder is NSTextField else { return false }
        if let textView = responder as? NSView {
            // Если поле ввода скрыто под неактивным разделом ZStack (opacity == 0), оно НЕ должно блокировать плеер!
            return Self.isEffectivelyVisible(textView)
        }
        return true
    }

    private func canHandlePlayerKeyboardShortcuts() -> Bool {
        guard let win = self.window,
              !self.isHiddenOrHasHiddenAncestor,
              Self.isEffectivelyVisible(self),
              self.bounds.width > 1,
              !self.isTypingInVisibleTextField() else {
            return false
        }
        if win.isKeyWindow {
            return true
        }
        // Если поверх плеера открыт NSPopover (озвучка/качество/улучшения), keyWindow принадлежит поповеру,
        // а главное окно остаётся mainWindow — разрешаем Space/стрелки/Esc, но не при открытых модальных sheet-окнах.
        if win.isMainWindow, let keyWin = NSApp.keyWindow {
            let className = String(describing: type(of: keyWin))
            if className.contains("Popover") && win.attachedSheet == nil {
                return true
            }
        }
        return false
    }

    private func removeSpacebarMonitors() {
        if let keyDownMonitor {
            NSEvent.removeMonitor(keyDownMonitor)
            self.keyDownMonitor = nil
        }
        if let keyUpMonitor {
            NSEvent.removeMonitor(keyUpMonitor)
            self.keyUpMonitor = nil
        }
    }

    private func installSpacebarMonitors() {
        guard keyDownMonitor == nil && keyUpMonitor == nil else { return }
        keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.canHandlePlayerKeyboardShortcuts() else { return event }

            // Esc (53) exits player fullscreen
            if event.keyCode == 53 {
                self.onEscapeKey?()
                return event
            }

            let noCmdCtrlOpt = event.modifierFlags.intersection([.command, .control, .option]).isEmpty

            // ← (123) / → (124) — перемотка назад / вперёд (Shift = ±5с, обычно = шаг из настроек), без всплытия HUD
            if noCmdCtrlOpt && (event.keyCode == 123 || event.keyCode == 124) {
                let step = event.modifierFlags.contains(.shift) ? 5.0 : max(2.0, self.seekStepSeconds)
                let delta = (event.keyCode == 123) ? -step : step
                Task { @MainActor in
                    self.engine?.seekRelative(delta)
                }
                return nil
            }

            // ↑ (126) / ↓ (125) — громкость +5% / -5%, без всплытия HUD
            if noCmdCtrlOpt && (event.keyCode == 126 || event.keyCode == 125) {
                let delta: Double = (event.keyCode == 126) ? 5.0 : -5.0
                Task { @MainActor in
                    if let engine = self.engine {
                        engine.setVolume(engine.volume + delta)
                    }
                }
                return nil
            }

            // 'M' (46) — вкл/выкл звука
            if noCmdCtrlOpt && event.keyCode == 46 && !event.isARepeat {
                self.onPointerActivity?()
                Task { @MainActor in
                    self.engine?.toggleMute()
                }
                return nil
            }

            // 'F' key (3) without Cmd/Ctrl/Option toggles player fullscreen
            if noCmdCtrlOpt && event.keyCode == 3 {
                if !event.isARepeat {
                    self.onToggleFullscreenKey?()
                }
                return nil
            }

            // Return (36) / keypad Enter (76) — активировать видимую кнопку пропуска или «Смотреть сейчас», без всплытия HUD
            if noCmdCtrlOpt && (event.keyCode == 36 || event.keyCode == 76) && !event.isARepeat {
                if self.onConfirmKey?() == true {
                    return nil
                }
            }

            // '[' (33) / ']' (30) — предыдущая / следующая серия
            if noCmdCtrlOpt && event.keyCode == 33 && !event.isARepeat {
                self.onPointerActivity?()
                self.onPreviousEpisodeKey?()
                return nil
            }
            if noCmdCtrlOpt && event.keyCode == 30 && !event.isARepeat {
                self.onPointerActivity?()
                self.onNextEpisodeKey?()
                return nil
            }

            guard event.keyCode == 49 else { return event }

            if event.isARepeat {
                return nil
            }

            self.isSpaceDown = true
            self.isSpaceHold2xActive = false
            self.spaceHoldTimer?.invalidate()
            let timer = Timer(timeInterval: self.holdThresholdSeconds, repeats: false) { [weak self] _ in
                guard let self, self.isSpaceDown else { return }
                guard CGEventSource.keyState(.combinedSessionState, key: 49), self.window != nil else {
                    self.cancelSpaceHold()
                    return
                }
                self.isSpaceHold2xActive = true
                self.spaceWatchdogTimer?.invalidate()
                let wd = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in
                    guard let self else { return }
                    if !CGEventSource.keyState(.combinedSessionState, key: 49) || self.window == nil {
                        self.cancelSpaceHold()
                    }
                }
                RunLoop.main.add(wd, forMode: .common)
                self.spaceWatchdogTimer = wd
                Task { @MainActor in
                    self.engine?.beginHoldSpeed(multiplier: self.holdSpeedMultiplier)
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.spaceHoldTimer = timer
            return nil
        }

        keyUpMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyUp) { [weak self] event in
            guard let self, event.keyCode == 49 else { return event }
            guard self.isSpaceDown else { return event }

            self.isSpaceDown = false
            self.spaceHoldTimer?.invalidate()
            self.spaceHoldTimer = nil
            self.spaceWatchdogTimer?.invalidate()
            self.spaceWatchdogTimer = nil

            if self.isSpaceHold2xActive {
                self.isSpaceHold2xActive = false
                Task { @MainActor in
                    self.engine?.endHoldSpeed()
                }
            } else {
                Task { @MainActor in
                    self.engine?.togglePlayPause()
                }
            }
            return nil
        }
    }
}
