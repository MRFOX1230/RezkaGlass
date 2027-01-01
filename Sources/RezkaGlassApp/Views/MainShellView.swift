import SwiftUI
import AppKit
import RezkaCore
import RezkaPlayer

/// Привязывает главное `NSWindow` к `AppState`, разрешает нативный macOS Fullscreen (`.fullScreenPrimary`)
/// и синхронизирует системный полноэкранный режим с полноэкранным режимом видеоплеера.
private struct WindowFullscreenBridge: NSViewRepresentable {
    let appState: AppState

    func makeCoordinator() -> Coordinator {
        Coordinator(appState: appState)
    }

    func makeNSView(context: Context) -> BridgeView {
        let view = BridgeView()
        view.onWindowAttached = { window in
            context.coordinator.attach(to: window)
        }
        return view
    }

    func updateNSView(_ nsView: BridgeView, context: Context) {
        if let window = nsView.window {
            context.coordinator.attach(to: window)
        }
    }

    final class BridgeView: NSView {
        var onWindowAttached: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window {
                onWindowAttached?(window)
            }
        }
    }

    final class Coordinator: NSObject {
        let appState: AppState
        private weak var observedWindow: NSWindow?
        private var clickOutsideMonitor: Any?

        init(appState: AppState) {
            self.appState = appState
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
            if let clickOutsideMonitor {
                NSEvent.removeMonitor(clickOutsideMonitor)
            }
        }

        func attach(to window: NSWindow) {
            guard observedWindow !== window else { return }
            NotificationCenter.default.removeObserver(self)
            if let clickOutsideMonitor {
                NSEvent.removeMonitor(clickOutsideMonitor)
                self.clickOutsideMonitor = nil
            }
            observedWindow = window
            window.collectionBehavior.insert([.fullScreenPrimary, .managed])
            window.isReleasedWhenClosed = false
            // Блокируем системный titlebar-драг окна, чтобы перетаскивание вкладок в верхней панели
            // никогда не двигало само окно; перемещение окна разрешено только через TitlebarEmptySpaceView.
            window.isMovableByWindowBackground = false
            window.isMovable = false

            // Снимаем фокус с поля поиска (или любого текстового поля), если пользователь кликнул в другую область окна
            clickOutsideMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
                guard let self, let win = self.observedWindow, event.window === win else { return event }
                guard let fr = win.firstResponder as? NSView,
                      fr is NSTextView || fr is NSTextField else {
                    return event
                }
                // Находим родительский NSTextField (для field editor NSTextView)
                var fieldContainer: NSView = fr
                var cur: NSView? = fr
                while let v = cur {
                    if v is NSTextField {
                        fieldContainer = v
                        break
                    }
                    cur = v.superview
                }
                let hit = win.contentView?.hitTest(event.locationInWindow)
                if hit == nil || !hit!.isDescendant(of: fieldContainer) {
                    weak let capturedFR = fr
                    DispatchQueue.main.async { [weak win] in
                        guard let win, win.firstResponder === capturedFR else { return }
                        win.makeFirstResponder(nil)
                    }
                }
                return event
            }

            // Перехватываем клик по красному крестику (×): скрываем окно в фоне вместо уничтожения,
            // чтобы повторный клик по иконке в Dock мгновенно возвращал окно на экран.
            if let closeButton = window.standardWindowButton(.closeButton) {
                closeButton.target = self
                closeButton.action = #selector(handleCloseButton(_:))
            }

            Task { @MainActor in
                appState.mainHostWindow = window
                RezkaAppDelegate.shared?.mainWindow = window
            }

            NotificationCenter.default.addObserver(
                self,
                selector: #selector(didEnterFullScreen(_:)),
                name: NSWindow.didEnterFullScreenNotification,
                object: window
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(didExitFullScreen(_:)),
                name: NSWindow.didExitFullScreenNotification,
                object: window
            )
        }

        @objc private func handleCloseButton(_ sender: Any?) {
            guard let window = observedWindow else { return }
            Task { @MainActor in
                if !appState.isPiPMode {
                    appState.player.setPaused(true)
                }
                if window.styleMask.contains(.fullScreen) {
                    window.toggleFullScreen(nil)
                }
                if appState.config.closeTabsOnQuit {
                    appState.tabManager.clearAllTabsSynchronously()
                }
                window.orderOut(nil)
            }
        }

        @objc private func didEnterFullScreen(_ note: Notification) {
            Task { @MainActor in
                appState.handleWindowDidEnterSystemFullscreen()
            }
        }

        @objc private func didExitFullScreen(_ note: Notification) {
            Task { @MainActor in
                appState.handleWindowDidExitSystemFullscreen()
            }
        }
    }
}

/// Верхняя плашка полноэкранного плеера (постер + название).
/// Вынесена в отдельное представление с `@ObservedObject var hud`, чтобы синхронно с нижним доком
/// появляться и скрываться, не перерисовывая `MPVMetalHostView`.
private struct FullscreenTopBarView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var tabManager: TabManager
    @EnvironmentObject private var player: MPVEngine
    @ObservedObject var hud: PlayerHUDController

    private var isVisible: Bool {
        let isUserPaused = !player.isPlaying && !appState.isStartingPlayback && !player.isAwaitingNewVideoFrame
        return !player.isHoldSpeedActive && (hud.isHUDVisible || isUserPaused)
    }

    private var fullscreenTopNotchInset: CGFloat {
        let screen = NSApp.keyWindow?.screen ?? NSScreen.main
        return max(0, screen?.safeAreaInsets.top ?? 0)
    }

    var body: some View {
        GeometryReader { geo in
            let notchInset = fullscreenTopNotchInset
            let topPadding: CGFloat = notchInset > 0 ? (notchInset + 14) : 20
            let maxCardWidth: CGFloat = max(280, min(geo.size.width * 0.48 - 22, 680))

            ZStack {
                if isVisible {
                    VStack {
                        HStack(alignment: .top) {
                            if let detail = appState.activeDetail {
                                let activeTab = tabManager.activeTab
                                HStack(spacing: 11) {
                                    CachedPosterView(
                                        url: detail.item.posterURL ?? activeTab?.posterURL,
                                        title: "",
                                        cornerRadius: 6,
                                        maxPixelSize: 180
                                    )
                                    .frame(width: 30, height: 44)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.6)
                                    )

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(detail.item.title)
                                            .font(.system(size: 15.5, weight: .bold))
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                            .truncationMode(.tail)

                                        if (!detail.seasons.isEmpty || detail.isSeriesPlayer), let tab = activeTab {
                                            HStack(spacing: 6) {
                                                Text("Сезон \(tab.season) · Серия \(tab.episode)")
                                                    .font(.system(size: 12.5, weight: .semibold))
                                                    .foregroundStyle(.white.opacity(0.78))
                                                    .fixedSize(horizontal: true, vertical: false)

                                                if let episodeName = detail.episodeDisplayName(season: tab.season, episode: tab.episode) {
                                                    Text("·")
                                                        .font(.system(size: 12.5, weight: .semibold))
                                                        .foregroundStyle(.white.opacity(0.45))

                                                    Text(episodeName)
                                                        .font(.system(size: 12.5, weight: .medium))
                                                        .foregroundStyle(.white.opacity(0.68))
                                                        .lineLimit(1)
                                                        .truncationMode(.tail)
                                                }
                                            }
                                        } else if let year = detail.item.year {
                                            Text(String(year))
                                                .font(.system(size: 12.5, weight: .medium))
                                                .foregroundStyle(.white.opacity(0.72))
                                                .lineLimit(1)
                                        }
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .liquidGlass(cornerRadius: 13, material: .hudWindow, tintOpacity: 0.12, forceDarkCinema: true)
                                .frame(maxWidth: maxCardWidth, alignment: .leading)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 22)
                        .padding(.top, topPadding)
                        Spacer()
                    }
                    .transition(.opacity)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .animation(.easeOut(duration: 0.22), value: hud.isHUDVisible)
            .animation(.easeOut(duration: 0.16), value: player.isHoldSpeedActive)
        }
    }
}

/// Полноэкранный контейнер видеоплеера на 100% экрана без сайдбара и вкладок.
struct FullscreenPlayerContainerView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var tabManager: TabManager

    @LocalState private var showStatsOverlay = false
    @LocalState private var hud = PlayerHUDController()
    @LocalState private var lastObservedPlaying: Bool? = nil

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            MPVMetalHostView(
                engine: appState.player,
                holdThresholdMs: appState.config.player.holdThresholdMilliseconds,
                holdSpeedMultiplier: appState.config.player.holdToSpeedMultiplier,
                seekStepSeconds: appState.config.player.seekStepSeconds,
                onSingleClick: {
                    registerPointerActivity()
                    appState.player.togglePlayPause()
                },
                onDoubleClick: {
                    appState.exitPlayerFullscreen()
                },
                onPointerActivity: {
                    registerPointerActivity()
                },
                onEscapeKey: {
                    appState.exitPlayerFullscreen()
                },
                onToggleFullscreenKey: {
                    appState.togglePlayerFullscreen()
                },
                onPreviousEpisodeKey: {
                    appState.selectPreviousEpisode()
                },
                onNextEpisodeKey: {
                    appState.selectNextEpisode()
                },
                onConfirmKey: {
                    appState.confirmVisiblePlayerPrompt()
                }
            )
            .ignoresSafeArea()

            // Верхняя плавающая шапка тайтла (постер + название + сезон/серия) и кнопка возврата из полного экрана
            FullscreenTopBarView(hud: hud)

            if let detail = appState.activeDetail {
                PlayerOverlayView(
                    detail: detail,
                    hud: hud,
                    showStatsOverlay: $showStatsOverlay,
                    isPiPMode: Binding(
                        get: { appState.isPiPMode },
                        set: { appState.setPiPMode($0) }
                    ),
                    onInteraction: { registerPointerActivity() }
                )
            }
        }
        .onAppear {
            hud.appState = appState
            hud.isHUDVisible = true
            registerPointerActivity()
        }
        .onDisappear {
            hud.cancel()
        }
        .onReceive(appState.player.$isPlaying) { playing in
            guard lastObservedPlaying != playing else { return }
            lastObservedPlaying = playing
            hud.appState = appState
            hud.handlePlayingChange(playing, respectPopovers: true)
        }
        .onReceive(appState.player.$isHoldSpeedActive.removeDuplicates()) { active in
            hud.appState = appState
            hud.handleHoldSpeedChange(active, respectPopovers: true)
        }
    }

    private func registerPointerActivity() {
        hud.appState = appState
        hud.registerPointerActivity(respectPopovers: true)
    }
}

struct MainShellView: View {
    @Environment(\.colorScheme) private var systemColorScheme
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var tabManager: TabManager
    /// Удерживаем в памяти «Главную» + максимум 1 последний посещённый вторичный раздел (LRU):
    /// возврат из вкладки сериала в текущий раздел (Закладки, История, Подборки и т.д.) мгновенный и сохраняет позицию скролла,
    /// но за часы работы в окне не накапливаются тысячи скрытых `NSView` и `CALayer` от всех 8 разделов одновременно.
    @LocalState private var warmSecondarySection: SidebarSection? = nil

    private var activePalette: ThemePalette {
        switch appState.config.appearance.themeMode {
        case .darkGlass:
            return ThemePalette(isDark: true)
        case .lightClean:
            return ThemePalette(isDark: false)
        case .system:
            return ThemePalette(isDark: appState.isSystemDarkMode)
        }
    }

    var body: some View {
        let palette = activePalette
        ZStack {
            WindowFullscreenBridge(appState: appState)
                .frame(width: 0, height: 0)

            if !appState.hasCheckedInitialAuth {
                (palette.isDark
                    ? Color(red: 0.055, green: 0.06, blue: 0.075)
                    : Color(red: 0.955, green: 0.962, blue: 0.976))
                    .ignoresSafeArea()
            } else if !appState.isAuthenticated || appState.showFirstLaunchAuth {
                FirstLaunchAuthView()
            } else {
                // Основной интерфейс всегда остаётся в иерархии (не уничтожается при входе в полноэкранный плеер),
                // благодаря чему при выходе из Fullscreen позиция прокрутки на странице тайтла сохраняется до пикселя.
                let inlineFullscreenActive = appState.isPlayerFullscreen
                    && !appState.usesDedicatedFullscreenWindow
                    && tabManager.activeTabID != nil
                VStack(spacing: 0) {
                    TabStripView(
                        themeMode: appState.config.appearance.themeMode,
                        onSelectTheme: { mode in appState.setThemeMode(mode) },
                        onToggleWindowZoom: { appState.toggleWindowZoom() },
                        onOpenNewHomeTab: {
                            appState.selectedSection = .home
                            tabManager.showCatalogHome()
                            let hadSearchOrCategory = !appState.searchQuery.isEmpty
                                || !appState.searchSuggestions.isEmpty
                                || appState.filter.contentType != nil
                                || appState.filter.genre != nil
                                || appState.filter.year != nil
                            appState.searchQuery = ""
                            appState.searchSuggestions = []
                            appState.filter.contentType = nil
                            appState.filter.genre = nil
                            appState.activeGenreDisplayTitle = nil
                            appState.filter.year = nil
                            appState.filter.page = 1
                            if hadSearchOrCategory {
                                appState.switchCatalogPage(force: false)
                            }
                        }
                    )

                    HStack(spacing: 0) {
                        SidebarView()

                        let canvasBG = palette.isDark
                            ? Color(red: 0.055, green: 0.06, blue: 0.075)
                            : Color(red: 0.955, green: 0.962, blue: 0.976)

                        ZStack {
                            canvasBG.ignoresSafeArea()

                            // «Главная» и текущий/последний активный раздел остаются прогретыми в ZStack
                            // (мгновенный возврат из вкладок плеера с сохранением позиции скролла без накопления тысяч скрытых слоёв всех разделов).
                            let activeSection: SidebarSection? = (tabManager.activeTabID == nil) ? appState.selectedSection : nil
                            // Когда открыта вкладка видео/тайтла (`activeTabID != nil`), НЕ держим в окне второй фоновый раздел
                            // с сотнями строк и `NSTrackingArea` под `TitleDetailPlayerView`: остаётся только лёгкая замороженная «Главная»,
                            // а вторичный раздел мгновенно монтируется из памяти при возврате из вкладки.
                            let keptSecondary: SidebarSection? = {
                                guard tabManager.activeTabID == nil else { return nil }
                                if appState.selectedSection != .home && appState.selectedSection != .settings {
                                    return appState.selectedSection
                                }
                                return warmSecondarySection
                            }()

                            CatalogGridView(
                                title: appState.filter.contentType?.displayName ?? "Главная",
                                items: appState.catalogItems,
                                showFilters: true,
                                isHomeMode: true,
                                isActive: activeSection == .home
                            )
                            .background(canvasBG)
                            .opacity(activeSection == .home ? 1 : 0)
                            .allowsHitTesting(activeSection == .home)
                            .disabled(activeSection != .home)
                            .accessibilityHidden(activeSection != .home)
                            .zIndex(activeSection == .home ? 2 : 0)

                            if keptSecondary == .collections {
                                CollectionsView(isActive: activeSection == .collections)
                                    .background(canvasBG)
                                    .opacity(activeSection == .collections ? 1 : 0)
                                    .allowsHitTesting(activeSection == .collections)
                                    .disabled(activeSection != .collections)
                                    .accessibilityHidden(activeSection != .collections)
                                    .zIndex(activeSection == .collections ? 2 : 0)
                            }

                            if keptSecondary == .updates {
                                LatestUpdatesView(isActive: activeSection == .updates)
                                    .background(canvasBG)
                                    .opacity(activeSection == .updates ? 1 : 0)
                                    .allowsHitTesting(activeSection == .updates)
                                    .disabled(activeSection != .updates)
                                    .accessibilityHidden(activeSection != .updates)
                                    .zIndex(activeSection == .updates ? 2 : 0)
                            }

                            if keptSecondary == .bookmarks {
                                BookmarksFoldersView(isActive: activeSection == .bookmarks)
                                    .background(canvasBG)
                                    .opacity(activeSection == .bookmarks ? 1 : 0)
                                    .allowsHitTesting(activeSection == .bookmarks)
                                    .disabled(activeSection != .bookmarks)
                                    .accessibilityHidden(activeSection != .bookmarks)
                                    .zIndex(activeSection == .bookmarks ? 2 : 0)
                            }

                            if keptSecondary == .history {
                                WatchHistoryView(isActive: activeSection == .history)
                                    .background(canvasBG)
                                    .opacity(activeSection == .history ? 1 : 0)
                                    .allowsHitTesting(activeSection == .history)
                                    .disabled(activeSection != .history)
                                    .accessibilityHidden(activeSection != .history)
                                    .zIndex(activeSection == .history ? 2 : 0)
                            }

                            if keptSecondary == .reactions {
                                ReactionsView(isActive: activeSection == .reactions)
                                    .background(canvasBG)
                                    .opacity(activeSection == .reactions ? 1 : 0)
                                    .allowsHitTesting(activeSection == .reactions)
                                    .disabled(activeSection != .reactions)
                                    .accessibilityHidden(activeSection != .reactions)
                                    .zIndex(activeSection == .reactions ? 2 : 0)
                            }

                            if keptSecondary == .downloads {
                                DownloadsView(isActive: activeSection == .downloads)
                                    .background(canvasBG)
                                    .opacity(activeSection == .downloads ? 1 : 0)
                                    .allowsHitTesting(activeSection == .downloads)
                                    .disabled(activeSection != .downloads)
                                    .accessibilityHidden(activeSection != .downloads)
                                    .zIndex(activeSection == .downloads ? 2 : 0)
                            }

                            if activeSection == .settings {
                                SettingsView()
                                    .background(canvasBG)
                                    .zIndex(2)
                            }

                            if tabManager.activeTabID != nil {
                                TitleDetailPlayerView()
                                    .background(canvasBG)
                                    .zIndex(3)
                            }
                        }
                        .onChange(of: appState.selectedSection) { _, newSection in
                            if newSection != .home && newSection != .settings {
                                warmSecondarySection = newSection
                            }
                            appState.resetStaleWindowFocusIfNeeded()
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .opacity(inlineFullscreenActive ? 0 : 1)
                .allowsHitTesting(!inlineFullscreenActive)

                if inlineFullscreenActive {
                    FullscreenPlayerContainerView()
                        .transition(.opacity)
                        .zIndex(20)
                }
            }
        }
        .environment(\.themePalette, palette)
        .ignoresSafeArea(edges: .top)
        .sheet(isPresented: $appState.showWebAuthSheet) {
            WebAuthChallengeSheet(
                targetURL: appState.antiBotChallengeURL ?? appState.config.mirror.resolvedBaseURL,
                mirrorHost: appState.config.mirror.currentScope.mirrorHost,
                modeTitle: appState.webAuthModeTitle,
                startAtLogin: appState.webAuthStartAtLogin,
                onSessionCaptured: { cookieHeader, userAgent, resolvedMirrorURL, closeSheet in
                    appState.handleCapturedWebSession(
                        cookieHeader: cookieHeader,
                        userAgent: userAgent,
                        resolvedMirrorURL: resolvedMirrorURL,
                        closeSheet: closeSheet
                    )
                },
                onCancel: {
                    appState.showWebAuthSheet = false
                }
            )
            .environment(\.themePalette, palette)
        }
        .sheet(isPresented: $appState.showIMDbAuthSheet) {
            WebAuthChallengeSheet(
                targetURL: appState.imdbVerificationURL ?? URL(string: "https://www.imdb.com/")!,
                mirrorHost: "imdb.com",
                modeTitle: "Проверка безопасности IMDb",
                startAtLogin: false,
                showLoginHelperButton: false,
                autoCloseOnIMDbReady: true,
                onSessionCaptured: { cookieHeader, userAgent, _, closeSheet in
                    appState.handleCapturedIMDbSession(
                        cookieHeader: cookieHeader,
                        userAgent: userAgent,
                        closeSheet: closeSheet
                    )
                },
                onCancel: {
                    appState.showIMDbAuthSheet = false
                }
            )
            .environment(\.themePalette, palette)
        }
        .sheet(isPresented: $appState.showKinopoiskAuthSheet) {
            WebAuthChallengeSheet(
                targetURL: appState.kinopoiskAuthURL ?? URL(string: "https://www.kinopoisk.ru/")!,
                mirrorHost: "kinopoisk.ru",
                modeTitle: "Вход в Кинопоиск (Яндекс)",
                startAtLogin: false,
                showLoginHelperButton: false,
                autoCloseOnIMDbReady: false,
                onSessionCaptured: { cookieHeader, userAgent, _, closeSheet in
                    appState.handleCapturedKinopoiskSession(
                        cookieHeader: cookieHeader,
                        userAgent: userAgent,
                        closeSheet: closeSheet
                    )
                },
                onCancel: {
                    appState.showKinopoiskAuthSheet = false
                }
            )
            .environment(\.themePalette, palette)
        }
        .sheet(isPresented: $appState.showTrailerSheet) {
            if let trailerURL = appState.activeTrailerURL {
                InAppTrailerSheet(
                    title: appState.activeTrailerTitle,
                    trailerURL: trailerURL,
                    onClose: { appState.showTrailerSheet = false }
                )
                .environment(\.themePalette, palette)
            }
        }
        .sheet(item: $appState.quickPreviewItem) { previewItem in
            QuickPreviewSheet(
                item: previewItem,
                info: appState.quickPreviewInfo,
                isLoading: appState.isLoadingQuickPreview,
                onOpen: {
                    appState.quickPreviewItem = nil
                    appState.openInTab(previewItem, activate: true)
                },
                onOpenNewTab: {
                    appState.quickPreviewItem = nil
                    appState.openInTab(previewItem, activate: false)
                },
                onClose: {
                    appState.quickPreviewItem = nil
                }
            )
            .environment(\.themePalette, palette)
        }
        .sheet(isPresented: $appState.showShortcutsHelpSheet) {
            ShortcutsHelpSheet(onClose: { appState.showShortcutsHelpSheet = false })
                .environment(\.themePalette, palette)
        }
    }
}
