import SwiftUI
import AppKit
import RezkaCore
import RezkaPlayer

@MainActor
final class RezkaAppDelegate: NSObject, NSApplicationDelegate {
    static weak var shared: RezkaAppDelegate?
    weak var mainWindow: NSWindow?
    var onOpenMainWindow: (() -> Void)?
    var onWillTerminate: (() -> Void)?

    override init() {
        super.init()
        Self.shared = self
    }

    func applicationWillTerminate(_ notification: Notification) {
        onWillTerminate?()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            if let win = mainWindow ?? sender.windows.first(where: { $0.canBecomeMain && !($0 is NSPanel) }) {
                win.deminiaturize(nil)
                win.makeKeyAndOrderFront(nil)
                sender.activate(ignoringOtherApps: true)
            } else {
                onOpenMainWindow?()
                sender.activate(ignoringOtherApps: true)
            }
        } else if let win = mainWindow ?? sender.windows.first(where: { $0.canBecomeMain && !($0 is NSPanel) }), win.isMiniaturized {
            win.deminiaturize(nil)
            win.makeKeyAndOrderFront(nil)
            sender.activate(ignoringOtherApps: true)
        }
        return true
    }
}

@main
struct RezkaGlassApp: App {
    @NSApplicationDelegateAdaptor(RezkaAppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    @StateObject private var appState = AppState()

    private var preferredScheme: ColorScheme? {
        switch appState.config.appearance.themeMode {
        case .darkGlass: return .dark
        case .lightClean: return .light
        case .system: return nil
        }
    }

    var body: some Scene {
        WindowGroup(id: "main") {
            MainShellView()
                .environmentObject(appState)
                .environmentObject(appState.tabManager)
                .environmentObject(appState.player)
                .environmentObject(appState.player.timeline)
                .environmentObject(appState.player.metrics)
                .environmentObject(appState.downloadManager)
                .environmentObject(appState.nextEpisodeCountdown)
                .environmentObject(appState.updater)
                .frame(minWidth: 1160, minHeight: 760)
                .onAppear {
                    appDelegate.onOpenMainWindow = { [openWindow] in
                        openWindow(id: "main")
                    }
                    appDelegate.onWillTerminate = { [weak appState] in
                        appState?.handleAppWillTerminate()
                    }
                    if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
                       let icon = NSImage(contentsOf: iconURL) {
                        NSApp.applicationIconImage = icon
                    }
                }
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Проверить обновления…") {
                    Task { await appState.updater.checkForUpdates(manual: true) }
                }
                .disabled(appState.updater.state.isBusy)
            }

            CommandGroup(after: .newItem) {
                Button("Восстановить закрытую вкладку") {
                    _ = appState.tabManager.reopenLastClosedTab()
                }
                .keyboardShortcut("t", modifiers: [.command, .shift])

                Button("Закрыть текущую вкладку") {
                    if let active = appState.tabManager.activeTabID {
                        appState.tabManager.closeTab(id: active)
                    }
                }
                .keyboardShortcut("w", modifiers: [.command])

                Button("Перейти на Главную") {
                    appState.tabManager.showCatalogHome()
                    appState.selectedSection = .home
                }
                .keyboardShortcut("0", modifiers: [.command])

                Divider()

                Menu("Тема оформления") {
                    ForEach(AppThemeMode.allCases) { mode in
                        Button(mode.displayName) {
                            appState.setThemeMode(mode)
                        }
                    }
                }

                Button("Вход / Проверка безопасности HDRezka") {
                    appState.presentNativeLoginScreen()
                }
                .keyboardShortcut("l", modifiers: [.command, .shift])

                Button("Обновить текущий раздел") {
                    Task { await appState.refreshCatalog() }
                }
                .keyboardShortcut("r", modifiers: [.command])

                Divider()

                Button("Воспроизведение / Пауза") {
                    if appState.player.currentStreamURL == nil {
                        appState.startActiveTabPlayback()
                    } else {
                        appState.player.togglePlayPause()
                    }
                }
                .keyboardShortcut("k", modifiers: [.command])

                Button("Следующая серия") {
                    if let detail = appState.activeDetail,
                       let tab = appState.tabManager.activeTab,
                       let next = detail.nextEpisode(afterSeason: tab.season, episode: tab.episode) {
                        appState.selectEpisode(season: next.season, episode: next.episode)
                    }
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(appState.tabManager.activeTabID == nil)

                Button("Выключить / включить звук") {
                    appState.player.toggleMute()
                }
                .keyboardShortcut("m", modifiers: [.command, .option])

                Button("Полноэкранный режим плеера") {
                    appState.togglePlayerFullscreen()
                }
                .keyboardShortcut("f", modifiers: [.command, .control])
                .disabled(appState.tabManager.activeTabID == nil)

                Button("Кадр вперёд") {
                    appState.player.frameStepForward()
                }
                .keyboardShortcut(".", modifiers: [])

                Button("Кадр назад") {
                    appState.player.frameStepBackward()
                }
                .keyboardShortcut(",", modifiers: [])
            }

            CommandMenu("Разделы") {
                Button("Главная (Все категории)") {
                    appState.selectedSection = .home
                    appState.filter.contentType = nil
                    appState.tabManager.showCatalogHome()
                    Task { await appState.refreshCatalog() }
                }
                .keyboardShortcut("1", modifiers: [.command])

                Button("Фильмы") {
                    appState.selectedSection = .home
                    appState.filter.contentType = .movie
                    appState.tabManager.showCatalogHome()
                    Task { await appState.refreshCatalog() }
                }
                .keyboardShortcut("2", modifiers: [.command])

                Button("Сериалы") {
                    appState.selectedSection = .home
                    appState.filter.contentType = .series
                    appState.tabManager.showCatalogHome()
                    Task { await appState.refreshCatalog() }
                }
                .keyboardShortcut("3", modifiers: [.command])

                Button("Мультфильмы") {
                    appState.selectedSection = .home
                    appState.filter.contentType = .cartoon
                    appState.tabManager.showCatalogHome()
                    Task { await appState.refreshCatalog() }
                }
                .keyboardShortcut("4", modifiers: [.command])

                Button("Аниме") {
                    appState.selectedSection = .home
                    appState.filter.contentType = .anime
                    appState.tabManager.showCatalogHome()
                    Task { await appState.refreshCatalog() }
                }
                .keyboardShortcut("5", modifiers: [.command])

                Divider()

                Button("Последние обновления сериалов") {
                    appState.selectedSection = .updates
                    appState.tabManager.showCatalogHome()
                    Task { await appState.refreshSeriesUpdates() }
                }
                .keyboardShortcut("6", modifiers: [.command])

                Button("Закладки") {
                    appState.selectedSection = .bookmarks
                    appState.tabManager.showCatalogHome()
                    Task { await appState.refreshBookmarkFoldersAndItems() }
                }
                .keyboardShortcut("7", modifiers: [.command])

                Button("История просмотров") {
                    appState.selectedSection = .history
                    appState.tabManager.showCatalogHome()
                    Task { await appState.refreshWatchHistory(force: false) }
                }
                .keyboardShortcut("8", modifiers: [.command])
            }

            CommandGroup(replacing: .help) {
                Button("Горячие клавиши RezkaGlass") {
                    appState.showShortcutsHelpSheet = true
                }
                .keyboardShortcut("/", modifiers: [.command])
            }
        }
    }
}
