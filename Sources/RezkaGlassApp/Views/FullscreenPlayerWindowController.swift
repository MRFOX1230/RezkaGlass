import SwiftUI
import AppKit
import RezkaCore
import RezkaPlayer

/// Borderless-окно для полноэкранного видеоплеера (принимает клавиатуру и фокус как обычное окно).
private final class BorderlessFullscreenWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Выделенное полноэкранное `NSWindow` для видеоплеера (borderless fullscreen на текущем экране).
///
/// Преимущества перед `mainWindow.toggleFullScreen(nil)`:
/// 1. Не переводит главное окно в системный Fullscreen Space — macOS не пробуждает `AccessibilityNode`
///    на главном `NSHostingView`, сохраняя 120 Гц плавность во всех разделах.
/// 2. Нет бокового сдвига/вылета окна и задержки системного Space: вход и выход выполняются
///    плавным fade (0.16с / 0.14с) ровно на весь экран, включая область меню-бара.
@MainActor
final class FullscreenPlayerWindowController: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let onDidExit: () -> Void
    private var savedPresentationOptions: NSApplication.PresentationOptions = []
    private var didApplyPresentationOptions = false
    private var isExiting = false
    private var didFinish = false

    init(
        appState: AppState,
        sourceWindow: NSWindow?,
        palette: ThemePalette,
        onDidExit: @escaping () -> Void
    ) {
        self.onDidExit = onDidExit

        let targetScreen = sourceWindow?.screen ?? NSScreen.main ?? NSScreen.screens.first
        let fullRect = targetScreen?.frame ?? NSRect(x: 0, y: 0, width: 1512, height: 982)

        let win = BorderlessFullscreenWindow(
            contentRect: fullRect,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.backgroundColor = .black
        win.isOpaque = true
        win.hasShadow = false
        win.level = .normal
        win.isReleasedWhenClosed = false
        win.collectionBehavior = [.fullScreenAuxiliary, .managed]
        win.alphaValue = 0
        self.window = win

        super.init()
        win.delegate = self

        let rootView = FullscreenPlayerContainerView()
            .environmentObject(appState)
            .environmentObject(appState.tabManager)
            .environmentObject(appState.player)
            .environmentObject(appState.player.timeline)
            .environmentObject(appState.player.metrics)
            .environmentObject(appState.downloadManager)
            .environmentObject(appState.nextEpisodeCountdown)
            .environmentObject(appState.updater)
            .environment(\.themePalette, palette)

        let hostingView = NSHostingView(rootView: rootView)
        hostingView.frame = NSRect(origin: .zero, size: fullRect.size)
        hostingView.autoresizingMask = [.width, .height]
        win.contentView = hostingView
    }

    func enterFullscreen() {
        guard !didFinish else { return }
        if !didApplyPresentationOptions {
            savedPresentationOptions = NSApp.presentationOptions
            didApplyPresentationOptions = true
            NSApp.presentationOptions = [.hideMenuBar, .hideDock]
        }
        window.alphaValue = 0.01
        window.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().alphaValue = 1
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                self?.reattachPlayerLayerInFullscreenWindow()
            }
        })
        // Повторно привязываем полноэкранный MPVMetalNSView на следующем тике RunLoop —
        // уже ПОСЛЕ того как SwiftUI демонтирует старый инлайн-плеер в главном окне.
        DispatchQueue.main.async { [weak self] in
            self?.reattachPlayerLayerInFullscreenWindow()
        }
    }

    private func reattachPlayerLayerInFullscreenWindow() {
        guard !didFinish, !isExiting, let root = window.contentView else { return }
        func findMPVView(in view: NSView) -> MPVMetalNSView? {
            if let mpv = view as? MPVMetalNSView { return mpv }
            for sub in view.subviews {
                if let found = findMPVView(in: sub) { return found }
            }
            return nil
        }
        if let mpvView = findMPVView(in: root) {
            mpvView.forceReattachAndRedraw()
        }
    }

    func exitFullscreen() {
        guard !didFinish, !isExiting else { return }
        isExiting = true
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.14
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            window.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                self?.finishAndClose()
            }
        })
    }

    func forceCloseImmediately() {
        finishAndClose()
    }

    private func finishAndClose() {
        guard !didFinish else { return }
        didFinish = true
        if didApplyPresentationOptions {
            didApplyPresentationOptions = false
            NSApp.presentationOptions = savedPresentationOptions
        }
        window.delegate = nil
        window.orderOut(nil)
        window.contentView = nil
        onDidExit()
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        finishAndClose()
    }
}
