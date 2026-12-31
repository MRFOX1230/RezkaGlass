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
    private let fallbackGLSLGen = OpticalFlowFrameGen()
    private var neuralGenBox: AnyObject?
    var onFrameDrawn: (() -> Void)?

    @available(macOS 15.4, *)
    private func resolveNeuralGen() -> AppleNeuralFrameGen? {
        guard AppleNeuralFrameGen.isAvailableOnThisMac else { return nil }
        if let existing = neuralGenBox as? AppleNeuralFrameGen {
            return existing
        }
        let created = AppleNeuralFrameGen()
        neuralGenBox = created
        return created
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
        if mode != .off {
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
                        _ = rezka_mpv_render_draw_gl(rCtx, cap.fbo, cap.width, cap.height)
                        glFlush()
                        rezka_mpv_render_report_swap(rCtx)
                        neural.submitNeuralInterpolation(mode: flowMode)
                    }
                    let result = neural.drawCurrentPhase(to: fbo, width: width, height: height, mode: flowMode, now: now)
                    if result.drawn {
                        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), GLuint(fbo))
                        glFlush()
                        if hasNewDecodedFrame || result.isNewBucket {
                            onFrameDrawn?()
                        }
                    } else {
                        // Первый кадр до захвата в IOSurface или сбой инициализации — рисуем напрямую из mpv без чёрного экрана
                        _ = rezka_mpv_render_draw_gl(rCtx, fbo, width, height)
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
                        _ = rezka_mpv_render_draw_gl(rCtx, captureFBO, width, height)
                        rezka_mpv_render_report_swap(rCtx)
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
                _ = rezka_mpv_render_draw_gl(rCtx, fbo, width, height)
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
        onNextEpisodeKey: @escaping () -> Void = {}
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

    private let glLayer = MPVOpenGLLayer()
    private var trackingArea: NSTrackingArea?

    private var mouseHoldTimer: Timer?
    private var mouseHoldWatchdogTimer: Timer?
    private var mouseUpMonitor: Any?
    private var windowResignObserver: NSObjectProtocol?
    private var appResignObserver: NSObjectProtocol?
    private var mouseDownLocation: NSPoint = .zero
    private var mouseDownEvent: NSEvent?
    private var didStartWindowDrag = false
    private var lastMouseScreenLocation: NSPoint?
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

        installSpacebarMonitors()
        installResignSafetyObservers()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        mouseHoldTimer?.invalidate()
        mouseHoldWatchdogTimer?.invalidate()
        spaceHoldTimer?.invalidate()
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
        onPointerActivity?()
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            cancelMouseHold()
            cancelSpaceHold()
            glLayer.isAsynchronous = false
            glLayer.setDisplayLinkPlaying(false)
            MainActor.assumeIsolated {
                engine?.detachLayer(glLayer)
            }
        } else {
            syncScaleAndAttach()
        }
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        syncScaleAndAttach()
    }

    public override func layout() {
        super.layout()
        syncScaleAndAttach()
    }

    func reattachIfVisible() {
        guard window != nil, !isHiddenOrHasHiddenAncestor, bounds.width > 1, bounds.height > 1 else { return }
        MainActor.assumeIsolated {
            engine?.attachLayer(glLayer)
        }
    }

    private func syncScaleAndAttach() {
        guard bounds.width > 1, bounds.height > 1 else { return }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glLayer.frame = bounds
        if glLayer.contentsScale != scale {
            glLayer.contentsScale = scale
        }
        CATransaction.commit()

        if window != nil && !isHiddenOrHasHiddenAncestor {
            MainActor.assumeIsolated {
                engine?.attachLayer(glLayer)
            }
        }
        glLayer.setNeedsDisplay()
    }

    // MARK: - Удержание ЛКМ для 2x (~200 мс)

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    public override func mouseDown(with event: NSEvent) {
        // НЕ вызываем super.mouseDown(with: event), чтобы родительский NSTableView (SwiftUI List)
        // не перехватывал клик в свой модальный tracking loop и не проглатывал mouseUp!
        onPointerActivity?()
        if isMouseHold2xActive {
            cancelMouseHold()
        }
        mouseDownLocation = event.locationInWindow
        mouseDownEvent = event
        didStartWindowDrag = false
        if event.clickCount == 2 {
            cancelMouseHold()
            onDoubleClick?()
            return
        }

        isMouseHold2xActive = false
        suppressNextMouseUpSingleClick = false
        mouseHoldTimer?.invalidate()
        let timer = Timer(timeInterval: holdThresholdSeconds, repeats: false) { [weak self] _ in
            guard let self else { return }
            // Проверяем аппаратное состояние кнопки: если палец уже отпущен с тачпада, НЕ включаем 2x!
            guard (NSEvent.pressedMouseButtons & 1) != 0, self.window != nil else {
                self.cancelMouseHold()
                return
            }
            self.isMouseHold2xActive = true
            self.suppressNextMouseUpSingleClick = true
            self.startMouseHoldReleaseSafety()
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
            cancelMouseHold()
            let dragEvent = mouseDownEvent ?? event
            mouseDownEvent = nil
            window?.performDrag(with: dragEvent)
        }
    }

    public override func mouseUp(with event: NSEvent) {
        mouseHoldTimer?.invalidate()
        mouseHoldTimer = nil
        mouseDownEvent = nil

        if didStartWindowDrag {
            didStartWindowDrag = false
            return
        }

        if isMouseHold2xActive || suppressNextMouseUpSingleClick {
            suppressNextMouseUpSingleClick = false
            cancelMouseHold()
        } else if event.clickCount == 1 {
            onSingleClick?()
        }
    }

    private func startMouseHoldReleaseSafety() {
        stopMouseHoldReleaseSafety()
        mouseUpMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp, .otherMouseUp, .rightMouseUp]) { [weak self] event in
            self?.cancelMouseHold()
            return event
        }
        let wd = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in
            guard let self else { return }
            if (NSEvent.pressedMouseButtons & 1) == 0 || self.window == nil {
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

    // MARK: - Удержание Пробела для 2x (игнорируется в полях ввода)

    private func isTypingInTextField() -> Bool {
        guard let responder = window?.firstResponder else { return false }
        return responder is NSTextView || responder is NSTextField
    }

    private func installSpacebarMonitors() {
        keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.window?.isKeyWindow == true, !self.isTypingInTextField() else { return event }
            // Only let the currently visible player NSView handle shortcuts so inline + fullscreen don't double-fire
            guard !self.isHiddenOrHasHiddenAncestor, self.bounds.width > 1 else { return event }

            // Esc (53) exits player fullscreen
            if event.keyCode == 53 {
                self.onEscapeKey?()
                return event
            }

            let noCmdCtrlOpt = event.modifierFlags.intersection([.command, .control, .option]).isEmpty

            // ← (123) / → (124) — перемотка назад / вперёд (Shift = ±5с, обычно = шаг из настроек)
            if noCmdCtrlOpt && (event.keyCode == 123 || event.keyCode == 124) {
                let step = event.modifierFlags.contains(.shift) ? 5.0 : max(2.0, self.seekStepSeconds)
                let delta = (event.keyCode == 123) ? -step : step
                self.onPointerActivity?()
                Task { @MainActor in
                    self.engine?.seekRelative(delta)
                }
                return nil
            }

            // ↑ (126) / ↓ (125) — громкость +5% / -5%
            if noCmdCtrlOpt && (event.keyCode == 126 || event.keyCode == 125) {
                let delta: Double = (event.keyCode == 126) ? 5.0 : -5.0
                self.onPointerActivity?()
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
            self.spaceHoldTimer = Timer.scheduledTimer(withTimeInterval: self.holdThresholdSeconds, repeats: false) { [weak self] _ in
                guard let self, self.isSpaceDown else { return }
                self.isSpaceHold2xActive = true
                Task { @MainActor in
                    self.engine?.beginHoldSpeed(multiplier: self.holdSpeedMultiplier)
                }
            }
            return nil
        }

        keyUpMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyUp) { [weak self] event in
            guard let self, event.keyCode == 49 else { return event }
            guard self.isSpaceDown else { return event }

            self.isSpaceDown = false
            self.spaceHoldTimer?.invalidate()
            self.spaceHoldTimer = nil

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
