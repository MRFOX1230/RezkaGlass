import Foundation
import SwiftUI
import AppKit
import WebKit
import Combine
import RezkaCore
import RezkaPlayer

public enum SidebarSection: String, CaseIterable, Identifiable {
    case home = "Главная"
    case collections = "Подборки"
    case updates = "Последние обновления"
    case bookmarks = "Закладки"
    case history = "История"
    case reactions = "Оценки"
    case downloads = "Загрузки"
    case settings = "Настройки"

    public var id: String { rawValue }

    public var iconName: String {
        switch self {
        case .home: return "sparkles.tv"
        case .collections: return "rectangle.stack.fill"
        case .updates: return "bell.badge"
        case .bookmarks: return "bookmark.fill"
        case .history: return "clock.arrow.circlepath"
        case .reactions: return "hand.thumbsup.fill"
        case .downloads: return "arrow.down.circle.fill"
        case .settings: return "gearshape"
        }
    }
}

/// Изолированный таймер обратного отсчёта до следующей серии.
/// Тикает раз в секунду только в баннере плеера, не перерисовывая всю страницу тайтла и остальные разделы.
@MainActor
public final class NextEpisodeCountdownModel: ObservableObject {
    @Published public var secondsRemaining: Int?

    public init() {}
}

@MainActor
public final class AppState: ObservableObject {
    @Published public var config: AppConfig
    @Published public var selectedSection: SidebarSection = .home
    @Published public var searchQuery: String = ""
    @Published public var searchSuggestions: [MediaItem] = []
    @Published public var searchHistory: [String] = []
    @Published public var filter: CatalogFilter = CatalogFilter()
    @Published public var activeGenreDisplayTitle: String? = nil

    // Каталог, папки закладок и бесконечная пагинация
    @Published public var catalogItems: [MediaItem] = []
    @Published public var hasMoreCatalogPages: Bool = false
    @Published public var isLoadingMoreCatalog: Bool = false
    @Published public var newestItems: [MediaItem] = []
    @Published public var upcomingItems: [MediaItem] = []
    @Published public var continueWatching: [WatchProgressRecord] = []
    @Published public var bookmarks: [MediaItem] = []
    @Published public var hasMoreBookmarkPages: Bool = false
    @Published public var isLoadingMoreBookmarks: Bool = false
    @Published public var bookmarkFolders: [BookmarkFolder] = []
    @Published public var selectedBookmarkFolderId: String?
    @Published public var bookmarkedTitleIds: Set<String> = []
    @Published public var bookmarkedRecommendationKeys: Set<String> = []
    @Published public var isLoadingBookmarks: Bool = false
    @Published public var bookmarkActionError: String?
    @Published public var collections: [CollectionItem] = []
    @Published public var isLoadingCollections: Bool = false
    @Published public var isLoadingMoreCollections: Bool = false
    @Published public var hasMoreCollections: Bool = false
    @Published public var collectionsError: String?
    @Published public var selectedCollection: CollectionItem?
    @Published public var selectedCollectionItems: [MediaItem] = []
    @Published public var selectedCollectionSort: CatalogSort = .popular
    @Published public var isLoadingSelectedCollection: Bool = false
    @Published public var isLoadingMoreSelectedCollection: Bool = false
    @Published public var hasMoreSelectedCollectionPages: Bool = false
    private var currentCollectionsPage: Int = 1
    private var lastCollectionsFetchedAt: Date = .distantPast
    private var currentSelectedCollectionPage: Int = 1
    @Published public var watchHistory: [MediaItem] = []
    @Published public var serverWatchHistory: [ServerWatchHistoryEntry] = []
    @Published public var isLoadingHistory: Bool = false
    @Published public var historyStatusMessage: String?
    @Published public var seriesUpdates: [SeriesUpdateItem] = []
    @Published public private(set) var filteredSeriesUpdates: [SeriesUpdateItem] = []
    @Published public private(set) var unseenUpdateCount: Int = 0
    @Published public var isLoadingSeriesUpdates: Bool = false
    @Published public var filterUpdatesByBookmarked: Bool = true {
        didSet {
            if oldValue != filterUpdatesByBookmarked {
                rebuildFilteredSeriesUpdates()
            }
        }
    }
    private var siteSeriesUpdates: [SeriesUpdateItem] = []
    private var seenSeriesUpdateIds: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "rezka.seenSeriesUpdateIds") ?? [])
    @Published public var ratingsByTitleId: [String: RatingPair] = [:]
    @Published public private(set) var ratingsVersion: Int = 0

    // Стартовый экран входа (при первом запуске или по запросу) и встроенный WKWebView антибота
    public enum RegistrationStep: Equatable {
        case credentials
        case verifyCode
    }

    @Published public var showFirstLaunchAuth: Bool = false
    @Published public var isLoggingInDirect: Bool = false
    @Published public var directLoginError: String?
    @Published public var isSolvingMirrorChallenge: Bool = false
    @Published public var authProgressText: String?
    @Published public var isRegistering: Bool = false
    @Published public var registrationError: String?
    @Published public var registrationStep: RegistrationStep = .credentials
    @Published public var registrationPendingEmail: String = ""
    @Published public var registrationPendingPassword: String = ""
    @Published public var registrationResendCooldown: Int = 0
    private var registrationCooldownTask: Task<Void, Never>?
    @Published public var isProbingMirrors: Bool = false
    @Published public var discoveredWorkingMirrors: [String] = []
    @Published public var accountNickname: String?
    @Published public var accountAvatarURL: URL?
    @Published public var isPremiumAccount: Bool = false
    @Published public var antiBotChallengeURL: URL?
    @Published public var showWebAuthSheet: Bool = false
    @Published public var webAuthStartAtLogin: Bool = false
    @Published public var webAuthModeTitle: String = "Вход в профиль HDRezka"
    @Published public var mirrorStatus: MirrorConnectionStatus?
    @Published public var isCheckingConnection: Bool = false

    // Активный тайтл, трейлер, голосование, отзывы, быстрый просмотр и справка хоткеев
    @Published public var activeDetail: MediaDetail?
    @Published public var activeStreamBundle: StreamBundle?
    @Published public var streamDiagnosis: StreamFailureDiagnosis?
    @Published public var watchedEpisodeKeys: Set<String> = []
    @Published public var isLoadingCatalog: Bool = false
    @Published public var isLoadingDetail: Bool = false
    @Published public var isStartingPlayback: Bool = false
    @Published public var statusBanner: String?
    @Published public var isAuthenticated: Bool = false
    @Published public var hasCheckedInitialAuth: Bool = false
    @Published public var hasMirrorSessionCookies: Bool = false
    @Published public var pendingSyncCount: Int = 0
    @Published public var showTrailerSheet: Bool = false
    @Published public var activeTrailerURL: URL?
    @Published public var activeTrailerTitle: String = ""
    @Published public var isLoadingTrailer: Bool = false
    @Published public var userVotedScoresByTitleId: [String: Int] = [:]
    @Published public var isSubmittingRatingVote: Bool = false
    public enum ReviewSourceTab: String, CaseIterable, Identifiable {
        case hdrezka = "HDRezka"
        case kinopoisk = "Кинопоиск"
        public var id: String { rawValue }
    }

    @Published public var commentsNextPage: Int = 2
    @Published public var hasMoreComments: Bool = false
    @Published public var isLoadingCommentsInitial: Bool = false
    @Published public var isLoadingMoreComments: Bool = false
    @Published public var activeReviewSource: ReviewSourceTab = .hdrezka
    @Published public var kinopoiskReviews: [TitleReview] = []
    @Published public var isLoadingKinopoiskReviews: Bool = false
    @Published public var kinopoiskReviewsNeedsAuth: Bool = false
    @Published public var kinopoiskReviewsError: String?
    @Published public var showKinopoiskAuthSheet: Bool = false
    @Published public var kinopoiskAuthURL: URL?
    @Published public var isKinopoiskConnected: Bool = false
    private var kinopoiskReviewsLoadedTitleId: String?
    private var externalReviewsTask: Task<Void, Never>?

    // Профиль и фильмография выбранного актёра / режиссёра с HDRezka
    @Published public var activePersonCredit: PersonCredit?
    @Published public var activePersonProfile: PersonProfile?
    @Published public var isLoadingPersonProfile: Bool = false
    @Published public var personProfileError: String?
    private var personProfileCache: [String: PersonProfile] = [:]
    private var personProfileTask: Task<Void, Never>?
    @Published public var showShortcutsHelpSheet: Bool = false
    @Published public var quickPreviewItem: MediaItem?
    @Published public var quickPreviewInfo: QuickPreviewInfo?
    @Published public var isLoadingQuickPreview: Bool = false
    @Published public var requestFocusSearchTick: Int = 0
    @Published public var imdbRecommendations: [IMDbRecommendation] = []
    @Published public var isLoadingIMDbRecommendations: Bool = false
    @Published public var resolvingIMDbRecommendationId: String?
    @Published public var imdbVerificationURL: URL?
    @Published public var showIMDbAuthSheet: Bool = false
    @Published public var needsIMDbVerificationForHome: Bool = false
    @Published public var isAutoRefreshingIMDb: Bool = false
    @Published public var activeRecommendationBadge: String = "IMDb"

    // Персональные рекомендации на Главной (всегда 20 штук + резерв для мгновенной замены при лайке/дизлайке)
    @Published public var personalizedRecommendations: [RankedRecommendation] = []
    @Published public var personalizedSeedTitles: [String] = []
    @Published public var isLoadingPersonalizedRecommendations: Bool = false
    @Published public var titleReactionsVersion: Int = 0
    @Published public var likedReactionTitles: [StoredReactionTitle] = []
    @Published public var dislikedReactionTitles: [StoredReactionTitle] = []
    private var personalizedRecommendationsReserve: [RankedRecommendation] = []
    private var personalizedRecsTask: Task<Void, Never>?
    private var dismissedRecommendationKeys: Set<String> = []
    private var likedRecommendationKeys: Set<String> = []
    private var likedRecommendationSeeds: [MediaItem] = []
    private var dislikedGenreCounts: [String: Int] = [:]
    private var recentlyShownRecommendationKeys: [String] = []

    // Полноэкранный режим видеоплеера (скрывает вкладки/сайдбар/страницу и разворачивает окно macOS)
    @Published public var isPlayerFullscreen: Bool = false
    @Published public var usesDedicatedFullscreenWindow: Bool = false
    @Published public var isPiPMode: Bool = false
    @Published public var isSystemDarkMode: Bool = AppState.detectSystemDarkMode()
    public let downloadManager = DownloadManager()
    public let updater = AppUpdater()
    @Published public var offlineTabIDs: Set<UUID> = []

    public var isActiveTabOffline: Bool {
        guard let activeId = tabManager.activeTabID else { return false }
        return offlineTabIDs.contains(activeId)
    }

    /// Идёт ли сейчас показ временной заглушки страницы тайтла до прихода полной карточки с зеркала.
    /// Нужно, чтобы интерактивные кнопки шапки не появлялись до финальной раскладки (иначе клик,
    /// нацеленный на «Закладки»/«Нравится», после сдвига вёрстки попадает в кнопку «Продолжить»).
    public var isActiveDetailPlaceholder: Bool {
        guard let detail = activeDetail else { return false }
        return detail.dubbings.isEmpty
            && detail.seasons.isEmpty
            && detail.releasedEpisodes.isEmpty
            && detail.description == AppState.placeholderDetailDescription
    }

    public static let placeholderDetailDescription = "Загрузка информации о тайтле с зеркала HDRezka..."
    private var systemThemeObserver: NSObjectProtocol?
    private var pipWindowController: PiPWindowController?
    private var fullscreenWindowController: FullscreenPlayerWindowController?
    private var wasWindowFullscreenBeforePlayerFullscreen: Bool = false
    private var pendingFullscreenExitFallbackTask: Task<Void, Never>?
    public weak var mainHostWindow: NSWindow?

    // Автопереход на следующую серию и автодетектор опенинга / эндинга
    public let nextEpisodeCountdown = NextEpisodeCountdownModel()
    @Published public var nextEpisodeCandidate: EpisodeInfo?
    @Published public var activeSkipSegments: [SkipSegment] = []
    /// ID реально показанного пользователю баннера «Пропустить опенинг/титры» (для клавиши Enter).
    /// Хранится вне `@Published`, чтобы не перерисовывать наблюдателей AppState при показе/скрытии баннера.
    public var visibleSkipPromptID: String?
    private var nextEpisodeTask: Task<Void, Never>?
    private var dismissedNextEpisodeKey: String?
    private var nextEpisodeTriggerAllowedAfter: Date = .distantPast
    private var skipDetectTask: Task<Void, Never>?
    private var lastSkipDetectKey: String?

    // Сервисы
    public let tabManager: TabManager
    public let catalogClient: CatalogClient
    public let ratingsService: RatingsService
    public let imdbRecommendationsService: IMDbRecommendationsService
    public let introOutroDetector = IntroOutroDetector()
    public let progressStore: WatchProgressStore
    public let player: MPVEngine
    public let voiceSearch = TinyASRVoiceSearchService()
    public let semanticEmbeddings = SemanticEmbeddingService()
    private let mediaKeys = MediaKeyController()

    private var detailCache: [String: MediaDetail] = [:]
    /// Удалённые постеры офлайн-тайтлов (titleId -> remote URL), переживают удаление офлайн-версии.
    private var offlineRemotePosterByTitleId: [String: URL] = [:]
    private var reactionKeysCache: [String: Set<String>] = [:]
    nonisolated private static let detailDiskQueue = DispatchQueue(label: "com.rezkaglass.detailcache.io", qos: .utility)
    nonisolated private static let detailCacheDir: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let dir = caches.appendingPathComponent("RezkaGlass/Details", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()
    private var catalogPageCache: [String: (items: [MediaItem], hasMore: Bool, cachedAt: Date)] = [:]
    private var catalogLoadTask: Task<Void, Never>?
    private var streamBundleCache: [String: (bundle: StreamBundle, cachedAt: Date)] = [:]
    private var imdbRecommendationsCache: [String: [IMDbRecommendation]] = [:]
    private var recSeedsDiskCache: [String: CachedSeedRecommendations] = [:]
    private var cachedPlaybackHeaders: (ua: String, referer: String, cookie: String?)?
    public private(set) var tabFrameSnapshots: [UUID: NSImage] = [:]
    private var loadedPlayerTabID: UUID?
    private var loadedPlayerContextKey: String?
    private var detailLoadTask: Task<Void, Never>?
    private var activeDetailLoadToken: UUID = UUID()
    private var streamLoadTask: Task<Void, Never>?
    private var commentsLoadTask: Task<Void, Never>?
    private var commentsLoadToken: UUID = UUID()
    private var imdbRecsTask: Task<Void, Never>?
    private var imdbRecsToken: UUID = UUID()
    private var lastRecommendationsRefreshedAt: Date = .distantPast
    private var recsAutoRefreshTask: Task<Void, Never>?
    private var playerIdleWatchdogTask: Task<Void, Never>?
    private var recsWakeObservers: [NSObjectProtocol] = []
    private var triedFallbackURLs: Set<URL> = []
    private var preferredCDNHost: String?
    private var currentCatalogPage: Int = 1
    private var currentBookmarksPage: Int = 1
    private var lastServerProgressSyncByTitle: [String: (key: String, at: Date)] = [:]
    private var lastHomeShelvesFetchedAt: Date = .distantPast
    private var lastBookmarksFetchedAt: Date = .distantPast
    private var lastHistoryFetchedAt: Date = .distantPast
    private var lastSeriesUpdatesFetchedAt: Date = .distantPast
    private var cancellables: Set<AnyCancellable> = []
    private var searchDebounceTask: Task<Void, Never>?
    private var suppressNextActiveTabAutoRehydrate: Bool = false

    public init() {
        var loadedConfig = AppConfig.load()
        let needsAutoQualityMigration = !UserDefaults.standard.bool(forKey: "rezka.migratedDefaultQualityAutoV3")
        if needsAutoQualityMigration {
            loadedConfig.player.preferredQuality = .auto
            try? loadedConfig.save()
            UserDefaults.standard.set(true, forKey: "rezka.migratedDefaultQualityAutoV3")
        }
        self.config = loadedConfig
        self.filter = CatalogFilter(sort: loadedConfig.defaultCatalogSort)
        let tabs = TabManager(restoreSavedTabs: !loadedConfig.closeTabsOnQuit)
        if needsAutoQualityMigration {
            tabs.resetAllTabsQualityToAuto()
        }
        self.tabManager = tabs
        self.catalogClient = CatalogClient(config: loadedConfig.mirror)
        self.ratingsService = RatingsService(config: loadedConfig.ratings)
        self.imdbRecommendationsService = IMDbRecommendationsService()
        self.progressStore = WatchProgressStore(scope: loadedConfig.mirror.currentScope)
        self.player = MPVEngine.shared
        self.isKinopoiskConnected = KinopoiskWebReviewsService.shared.hasSavedSession()

        self.downloadManager.resolveDownloadDirectory = { [weak self] in
            self?.config.resolvedDownloadsDirectoryURL ?? AppConfig.defaultDownloadsDirectoryURL
        }
        self.downloadManager.catalogClientProvider = { [weak self] in
            self?.catalogClient ?? CatalogClient()
        }
        self.downloadManager.reloadForCurrentDirectory()
        self.downloadManager.$offlineTitles
            .sink { [weak self] titles in
                guard let self else { return }
                self.cacheOfflineRemotePosters(from: titles)
                self.sanitizeStaleProgressPosters()
            }
            .store(in: &cancellables)

        self.updater.onStatusBanner = { [weak self] message in
            self?.statusBanner = message
        }
        self.updater.onBeforeRelaunch = { [weak self] in
            self?.player.setPaused(true)
            try? self?.config.save()
        }
        self.updater.configureAutoCheck(enabled: loadedConfig.autoCheckUpdates)

        self.player.configure(
            playerConfig: loadedConfig.player,
            enhancementConfig: loadedConfig.enhancements
        )
        self.configureMediaKeys()
        self.startPlayerIdleWatchdog()
        self.searchHistory = UserDefaults.standard.stringArray(forKey: "rezka.searchHistory") ?? []
        let savedWatched = UserDefaults.standard.stringArray(forKey: "rezka.watchedEpisodes") ?? []
        self.watchedEpisodeKeys = Set(savedWatched)
        // Загружаем реакции из атомарного файла `~/Library/Application Support/RezkaGlass/reactions.json`
        // (не слетает при пересборке `.app` и принудительном перезапуске), с мягкой миграцией из UserDefaults.
        if let saved = UserReactionsStore.load() {
            self.likedReactionTitles = saved.likedItems
            self.dislikedReactionTitles = saved.dislikedItems
            self.likedRecommendationKeys = Set(saved.likedKeys)
            self.dismissedRecommendationKeys = Set(saved.dislikedKeys)
            self.userVotedScoresByTitleId = saved.userVotedScores
            self.dislikedGenreCounts = saved.dislikedGenreCounts
            self.likedRecommendationSeeds = saved.likedItems.compactMap(\.rezkaItem)
            self.deduplicateStoredReactions(persistIfChanged: true)
        } else {
            if let savedVotes = UserDefaults.standard.dictionary(forKey: "rezka.userVotedScores") as? [String: Int] {
                self.userVotedScoresByTitleId = savedVotes
            }
            if let savedDismissed = UserDefaults.standard.stringArray(forKey: "rezka.dismissedRecs") {
                self.dismissedRecommendationKeys = Set(savedDismissed)
            }
            if let savedLikedKeys = UserDefaults.standard.stringArray(forKey: "rezka.likedRecKeys") {
                self.likedRecommendationKeys = Set(savedLikedKeys)
            }
            if let savedLikedData = UserDefaults.standard.data(forKey: "rezka.likedRecSeeds"),
               let decodedSeeds = try? JSONDecoder().decode([MediaItem].self, from: savedLikedData) {
                self.likedRecommendationSeeds = decodedSeeds
                self.likedReactionTitles = decodedSeeds.map(StoredReactionTitle.from(mediaItem:))
            }
            if let savedDislikedGenres = UserDefaults.standard.dictionary(forKey: "rezka.dislikedGenreCounts") as? [String: Int] {
                self.dislikedGenreCounts = savedDislikedGenres
            }
            if !self.likedRecommendationKeys.isEmpty || !self.dismissedRecommendationKeys.isEmpty || !self.userVotedScoresByTitleId.isEmpty {
                self.persistRecommendationReactions()
            }
        }

        applyAppKitAppearance(loadedConfig.appearance.themeMode)
        observeSystemThemeChanges()

        // Сохраняем прогресс воспроизведения без лишней нагрузки на диск и SwiftUI:
        // пишем строго во вкладку `loadedPlayerTabID`, чей поток реально загружен в `MPVEngine`
        // (чтобы при переключении вкладок старый таймкод никогда не перезаписывал новую вкладку).
        var lastDiskPersistTime: Date = .distantPast
        player.currentTimePublisher
            .throttle(for: .seconds(8), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] time in
                guard let self,
                      self.player.currentStreamURL != nil,
                      let targetID = self.loadedPlayerTabID,
                      let tab = self.tabManager.tabs.first(where: { $0.id == targetID }) else { return }
                let dur = self.player.duration
                let now = Date()
                let shouldPersistToDisk = now.timeIntervalSince(lastDiskPersistTime) >= 15
                self.tabManager.updatePlaybackState(
                    tabID: targetID,
                    timestamp: time,
                    duration: dur,
                    persistToDisk: shouldPersistToDisk
                )
                if time > 5 {
                    let record = WatchProgressRecord(
                        titleId: tab.titleId,
                        title: tab.title,
                        originalTitle: tab.originalTitle,
                        contentType: tab.contentType,
                        posterURL: self.resolvedProgressPosterURL(for: tab),
                        pageURL: tab.pageURL,
                        season: tab.season,
                        episode: tab.episode,
                        dubbingId: tab.selectedDubbingId,
                        dubbingName: tab.selectedDubbingName,
                        positionSeconds: time,
                        durationSeconds: dur
                    )
                    if record.isCompleted {
                        self.markEpisodeWatched(titleId: tab.titleId, season: tab.season, episode: tab.episode, watched: true)
                    }
                    if shouldPersistToDisk || record.isCompleted {
                        lastDiskPersistTime = now
                        Task {
                            await self.progressStore.saveProgress(record, enqueueRemoteSync: true)
                            await self.pushEpisodeProgressToRezkaServer(
                                tab: tab,
                                positionSeconds: time,
                                durationSeconds: dur,
                                force: record.isCompleted
                            )
                            if record.isCompleted {
                                await self.refreshContinueWatching()
                            }
                        }
                    }
                }
            }
            .store(in: &cancellables)

        // При постановке на паузу — сразу фиксируем прогресс на диск и обновляем полку «Продолжить просмотр»
        player.$isPlaying
            .removeDuplicates()
            .sink { [weak self] playing in
                guard let self else { return }
                if playing && self.isStartingPlayback {
                    self.isStartingPlayback = false
                }
                self.syncNowPlayingInfo(isPlayingOverride: playing)
                guard !playing,
                      self.player.currentStreamURL != nil,
                      let targetID = self.loadedPlayerTabID,
                      let tab = self.tabManager.tabs.first(where: { $0.id == targetID }),
                      self.player.currentTime > 5 else { return }
                let time = self.player.currentTime
                let dur = self.player.duration
                self.tabManager.updatePlaybackState(tabID: targetID, timestamp: time, duration: dur, persistToDisk: true)
                let record = WatchProgressRecord(
                    titleId: tab.titleId,
                    title: tab.title,
                    originalTitle: tab.originalTitle,
                    contentType: tab.contentType,
                    posterURL: self.resolvedProgressPosterURL(for: tab),
                    pageURL: tab.pageURL,
                    season: tab.season,
                    episode: tab.episode,
                    dubbingId: tab.selectedDubbingId,
                    dubbingName: tab.selectedDubbingName,
                    positionSeconds: time,
                    durationSeconds: dur
                )
                Task {
                    await self.progressStore.saveProgress(record, enqueueRemoteSync: true)
                    await self.pushEpisodeProgressToRezkaServer(
                        tab: tab,
                        positionSeconds: time,
                        durationSeconds: dur,
                        force: true
                    )
                    await self.refreshContinueWatching()
                }
            }
            .store(in: &cancellables)

        player.$playbackSpeed
            .removeDuplicates()
            .sink { [weak self] speed in
                self?.syncNowPlayingInfo(playbackRateOverride: speed)
            }
            .store(in: &cancellables)

        // Запоминаем рабочий CDN-узел при успешном открытии контейнера/потока, обновляем Now Playing и детектим OP/ED
        player.durationPublisher
            .filter { $0 > 0 }
            .sink { [weak self] dur in
                guard let self, self.player.currentStreamURL != nil else { return }
                if let host = self.player.currentStreamURL?.host {
                    self.preferredCDNHost = host
                }
                self.syncNowPlayingInfo(durationOverride: dur)
                self.detectIntroOutroIfNeeded(duration: dur)
            }
            .store(in: &cancellables)

        // Автофолбэк по зеркалам CDN внутри ТОГО ЖЕ максимального качества и диагностика при `loading failed`
        player.$lastFailureEvent
            .compactMap { $0 }
            .sink { [weak self] event in
                self?.handleStreamLoadFailure(event)
            }
            .store(in: &cancellables)

        player.$playbackFinishedEventCount
            .dropFirst()
            .sink { [weak self] _ in
                guard let self,
                      !self.isStartingPlayback,
                      !self.player.isAwaitingNewVideoFrame,
                      Date() >= self.nextEpisodeTriggerAllowedAfter else {
                    return
                }
                self.triggerNextEpisodeCountdownIfAvailable(seconds: 5, fromEOF: true)
            }
            .store(in: &cancellables)

        // Предлагаем следующую серию заранее в последние 12 секунд (во время финальных титров)
        player.currentTimePublisher
            .sink { [weak self] time in
                guard let self,
                      !self.isStartingPlayback,
                      !self.player.isAwaitingNewVideoFrame,
                      Date() >= self.nextEpisodeTriggerAllowedAfter,
                      self.player.isPlaying,
                      self.nextEpisodeCandidate == nil,
                      self.player.duration >= 60,
                      time >= 30 else {
                    return
                }
                let remaining = self.player.duration - time
                if remaining > 0.5 && remaining <= 12.0 {
                    let secs = max(5, min(12, Int(ceil(remaining))))
                    self.triggerNextEpisodeCountdownIfAvailable(seconds: secs, fromEOF: false)
                }
            }
            .store(in: &cancellables)

        tabManager.tabsChangedPublisher
            .sink { [weak self] currentTabs in
                guard let self else { return }
                let openIDs = Set(currentTabs.map(\.id))
                if !self.tabFrameSnapshots.isEmpty {
                    self.tabFrameSnapshots = self.tabFrameSnapshots.filter { openIDs.contains($0.key) }
                }
                if !self.offlineTabIDs.isEmpty {
                    let filteredOffline = self.offlineTabIDs.intersection(openIDs)
                    if filteredOffline.count != self.offlineTabIDs.count {
                        self.offlineTabIDs = filteredOffline
                    }
                }
                guard let loadedID = self.loadedPlayerTabID else { return }
                // Если вкладку, которая сейчас играет/загружена в плеере, закрыли — полностью останавливаем и освобождаем плеер/GPU!
                if !openIDs.contains(loadedID) {
                    if self.isPiPMode {
                        self.setPiPMode(false)
                    }
                    self.loadedPlayerTabID = nil
                    self.loadedPlayerContextKey = nil
                    self.streamLoadTask?.cancel()
                    self.isStartingPlayback = false
                    self.player.stopForIdle()
                }
            }
            .store(in: &cancellables)

        tabManager.$activeTabID
            .removeDuplicates()
            .sink { [weak self] newTabID in
                guard let self else { return }
                self.cancelNextEpisodeCountdown()
                self.streamDiagnosis = nil
                self.triedFallbackURLs.removeAll()
                if newTabID == nil {
                    if self.isPlayerFullscreen {
                        self.exitPlayerFullscreen()
                    }
                    // При уходе из вкладки видео в любой другой раздел/область (Главная, История, Закладки, Настройки и т.д.)
                    // сохраняем точную секунду и полностью останавливаем фоновый поток/буфер/GPU libmpv (если не в режиме PiP),
                    // чтобы не оставлять OpenGL/декодер активными и не снижать плавность остального интерфейса.
                    if !self.isPiPMode {
                        if let prevID = self.loadedPlayerTabID,
                           self.player.currentStreamURL != nil,
                           self.player.currentTime > 0.5 {
                            let savedTime = self.player.currentTime
                            let savedDur = self.player.duration
                            self.tabManager.updatePlaybackState(
                                tabID: prevID,
                                timestamp: savedTime,
                                duration: savedDur,
                                persistToDisk: true
                            )
                            if let prevTab = self.tabManager.tabs.first(where: { $0.id == prevID }) {
                                Task {
                                    await self.pushEpisodeProgressToRezkaServer(
                                        tab: prevTab,
                                        positionSeconds: savedTime,
                                        durationSeconds: savedDur,
                                        force: true
                                    )
                                }
                            }
                        }
                        self.loadedPlayerTabID = nil
                        self.loadedPlayerContextKey = nil
                        self.streamLoadTask?.cancel()
                        self.isStartingPlayback = false
                        self.player.stopForIdle()
                    }
                    self.resetStaleWindowFocusIfNeeded()
                } else if let session = self.tabManager.tabs.first(where: { $0.id == newTabID }) {
                    // Снимаем фокус с поля поиска/настроек при открытии вкладки видео, чтобы клавиатура плеера работала сразу
                    if let win = self.resolveHostWindow(),
                       let fr = win.firstResponder,
                       fr is NSTextView || fr is NSTextField {
                        win.makeFirstResponder(nil)
                    }
                    if let prevLoaded = self.loadedPlayerTabID,
                       prevLoaded != newTabID,
                       !self.isPiPMode {
                        if self.player.currentStreamURL != nil && self.player.currentTime > 0.5 {
                            self.tabManager.updatePlaybackState(
                                tabID: prevLoaded,
                                timestamp: self.player.currentTime,
                                duration: self.player.duration,
                                persistToDisk: true
                            )
                        }
                        self.loadedPlayerTabID = nil
                        self.loadedPlayerContextKey = nil
                    }
                    if self.suppressNextActiveTabAutoRehydrate {
                        self.suppressNextActiveTabAutoRehydrate = false
                    } else {
                        self.rehydrateActiveTab(session)
                    }
                }
            }
            .store(in: &cancellables)

        Task {
            // Фоново прогреваем локальный дисковый кэш открытых вкладок в RAM (0 сетевых запросов),
            // чтобы переключение между восстановленными вкладками было мгновенным.
            let restoredTitleIds = Array(Set(self.tabManager.tabs.map(\.titleId)))
            if !restoredTitleIds.isEmpty {
                Task.detached(priority: .utility) { [weak self] in
                    var loaded: [String: MediaDetail] = [:]
                    for tid in restoredTitleIds {
                        if let detail = Self.loadDetailFromDiskCache(titleId: tid) {
                            loaded[tid] = detail
                        }
                    }
                    guard !loaded.isEmpty else { return }
                    await MainActor.run { [weak self] in
                        guard let self else { return }
                        for (tid, detail) in loaded where self.detailCache[tid] == nil {
                            self.detailCache[tid] = detail
                        }
                    }
                }
            }
            await importExistingWebKitCookiesIfNeeded()
            await syncPosterCacheHeaders()
            let authed = await catalogClient.isAuthenticated()
            let hasCookies = await catalogClient.hasAnySessionCookies()
            self.isAuthenticated = authed
            self.hasMirrorSessionCookies = hasCookies
            self.hasCheckedInitialAuth = true

            // Обязательная авторизация: без входа в аккаунт HDRezka приложение не загружает каталог и требует вход.
            guard authed else {
                self.showFirstLaunchAuth = true
                return
            }
            if !self.config.onboardingCompleted {
                self.config.onboardingCompleted = true
                try? self.config.save()
            }
            self.showFirstLaunchAuth = false

            await refreshAccountProfile()
            await refreshContinueWatching()
            await refreshCatalog()
            // Загружаем только историю (/continue/), а «Закладки» и «Обновления» подгружаем лениво при переходе в раздел,
            // чтобы запуск приложения не создавал всплеск запросов к зеркалу HDRezka.
            await refreshWatchHistory(force: true)
            // При каждом новом запуске закрытого приложения обязательно обновляем рекомендации (IMDb + AniList, 0 запросов к HDRezka)
            self.refreshPersonalizedRecommendations(force: true)
            self.startRecommendationsAutoRefreshSchedule()
            await flushOfflineProgressQueue()
        }
    }

    /// Автообновление рекомендаций каждые 6 часов в открытом или свёрнутом режиме,
    /// а также сразу после выхода Mac из сна / активации окна, если прошло ≥ 6 часов.
    private func startRecommendationsAutoRefreshSchedule() {
        recsAutoRefreshTask?.cancel()
        let intervalSeconds: TimeInterval = 6 * 3600

        recsAutoRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(intervalSeconds) * 1_000_000_000)
                guard !Task.isCancelled, let self else { break }
                if Date().timeIntervalSince(self.lastRecommendationsRefreshedAt) >= intervalSeconds - 60 {
                    self.refreshPersonalizedRecommendations(force: true)
                }
            }
        }

        if recsWakeObservers.isEmpty {
            let wakeObs = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if Date().timeIntervalSince(self.lastRecommendationsRefreshedAt) >= intervalSeconds {
                        self.refreshPersonalizedRecommendations(force: true)
                    }
                }
            }
            let activeObs = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if Date().timeIntervalSince(self.lastRecommendationsRefreshedAt) >= intervalSeconds {
                        self.refreshPersonalizedRecommendations(force: true)
                    }
                }
            }
            recsWakeObservers = [wakeObs, activeObs]
        }
    }

    /// «Страховка» гибернации плеера: если не открыта ни одна вкладка тайтла (и нет PiP),
    /// но libmpv всё ещё держит GPU/RAM-ресурсы, надёжно освобождаем их через `stopForIdle`.
    /// Хвостовой `layout()`/`updateNSView` уходящего представления плеера мог отменить задачу
    /// гибернации внутри `attachLayer` (`idleReleaseTask?.cancel()`) — без этого watchdog-а движок
    /// держал ~1 ГБ (IOSurface/FBO/декодированные кадры + ~10 потоков libmpv) после любого просмотра,
    /// из-за чего 120 Гц плавность интерфейса (особенно в «Истории») проседала до перезапуска приложения.
    private func startPlayerIdleWatchdog() {
        playerIdleWatchdogTask?.cancel()
        playerIdleWatchdogTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard let self else { break }
                guard self.tabManager.activeTabID == nil,
                      !self.isPiPMode,
                      self.loadedPlayerTabID == nil,
                      self.player.holdsLiveResources else { continue }
                self.player.stopForIdle()
            }
        }
    }

    // MARK: - Полноэкранный режим плеера

    private func resolveHostWindow() -> NSWindow? {
        if let mainHostWindow {
            return mainHostWindow
        }
        return NSApp?.mainWindow
            ?? NSApp?.keyWindow
            ?? NSApp?.windows.first(where: { $0.isVisible && $0.canBecomeMain })
    }

    public func toggleWindowZoom() {
        guard let win = resolveHostWindow() else { return }
        if win.styleMask.contains(.fullScreen) {
            win.toggleFullScreen(nil)
        } else {
            win.zoom(nil)
        }
    }

    public func togglePlayerFullscreen() {
        if isPlayerFullscreen {
            exitPlayerFullscreen()
        } else {
            enterPlayerFullscreen()
        }
    }

    private var activeThemePalette: ThemePalette {
        switch config.appearance.themeMode {
        case .darkGlass: return ThemePalette(isDark: true)
        case .lightClean: return ThemePalette(isDark: false)
        case .system: return ThemePalette(isDark: isSystemDarkMode)
        }
    }

    public func enterPlayerFullscreen() {
        guard tabManager.activeTabID != nil else { return }
        pendingFullscreenExitFallbackTask?.cancel()
        if isPiPMode {
            setPiPMode(false, restoreMainWindow: false, pausePlayback: false)
        }
        if let win = resolveHostWindow() {
            win.collectionBehavior.insert(.fullScreenPrimary)
            let alreadySystemFS = win.styleMask.contains(.fullScreen)
            wasWindowFullscreenBeforePlayerFullscreen = alreadySystemFS
            if alreadySystemFS {
                usesDedicatedFullscreenWindow = false
                withAnimation(.easeInOut(duration: 0.20)) {
                    isPlayerFullscreen = true
                }
            } else {
                // Открываем выделенное полноэкранное NSWindow для плеера вместо `mainWindow.toggleFullScreen`,
                // чтобы macOS не пробуждал Accessibility-дерево у главного NSHostingView (сохраняя 120 Гц во всех разделах).
                fullscreenWindowController?.forceCloseImmediately()
                usesDedicatedFullscreenWindow = true
                isPlayerFullscreen = true
                let controller = FullscreenPlayerWindowController(
                    appState: self,
                    sourceWindow: win,
                    palette: activeThemePalette,
                    onDidExit: { [weak self] in
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            self.pendingFullscreenExitFallbackTask?.cancel()
                            self.fullscreenWindowController = nil
                            self.usesDedicatedFullscreenWindow = false
                            self.wasWindowFullscreenBeforePlayerFullscreen = false
                            if self.isPlayerFullscreen {
                                self.isPlayerFullscreen = false
                            }
                            self.resolveHostWindow()?.makeKeyAndOrderFront(nil)
                            DispatchQueue.main.async { [weak self] in
                                self?.player.kickActiveLayerDisplay()
                            }
                        }
                    }
                )
                self.fullscreenWindowController = controller
                controller.enterFullscreen()
            }
        } else {
            usesDedicatedFullscreenWindow = false
            isPlayerFullscreen = true
        }
    }

    public func togglePiPMode() {
        setPiPMode(!isPiPMode)
    }

    public func setPiPMode(_ enabled: Bool, restoreMainWindow: Bool = false, pausePlayback: Bool = false) {
        if enabled {
            guard tabManager.activeTabID != nil || player.currentStreamURL != nil else { return }
            if isPlayerFullscreen {
                exitPlayerFullscreen()
            }
            if pipWindowController == nil {
                pipWindowController = PiPWindowController(
                    appState: self,
                    tabManager: tabManager,
                    onExitPiP: { [weak self] restoreMain, shouldPause in
                        Task { @MainActor in
                            self?.setPiPMode(false, restoreMainWindow: restoreMain, pausePlayback: shouldPause)
                        }
                    }
                )
            }
            isPiPMode = true
            pipWindowController?.show()
        } else {
            let wasActive = isPiPMode
            isPiPMode = false
            pipWindowController?.hide()
            pipWindowController = nil
            if restoreMainWindow && wasActive {
                if tabManager.activeTabID == nil,
                   let loadedID = loadedPlayerTabID,
                   tabManager.tabs.contains(where: { $0.id == loadedID }) {
                    tabManager.selectTab(id: loadedID)
                }
                NSApp.activate(ignoringOtherApps: true)
                resolveHostWindow()?.makeKeyAndOrderFront(nil)
            }
            if pausePlayback || (tabManager.activeTabID == nil && player.isPlaying) {
                player.setPaused(true)
            }
        }
    }

    public func exitPlayerFullscreen() {
        guard isPlayerFullscreen || fullscreenWindowController != nil else { return }
        pendingFullscreenExitFallbackTask?.cancel()
        if let fsController = fullscreenWindowController {
            fsController.exitFullscreen()
            pendingFullscreenExitFallbackTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard !Task.isCancelled, let self, let stillOpen = self.fullscreenWindowController else { return }
                stillOpen.forceCloseImmediately()
            }
            return
        }
        if let win = resolveHostWindow(), win.styleMask.contains(.fullScreen) {
            if wasWindowFullscreenBeforePlayerFullscreen {
                // Окно уже было на весь экран до входа в плеер — плавно возвращаемся на страницу тайтла без выхода из Space
                wasWindowFullscreenBeforePlayerFullscreen = false
                withAnimation(.easeInOut(duration: 0.20)) {
                    isPlayerFullscreen = false
                }
            } else {
                // Оставляем чёрный фуллскрин-плеер на время системной анимации выхода из Space,
                // чтобы сайдбар и вкладки не «прыгали» в воздухе; выключим сразу в handleWindowDidExitSystemFullscreen.
                win.toggleFullScreen(nil)
                pendingFullscreenExitFallbackTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 1_100_000_000)
                    guard !Task.isCancelled, let self, self.isPlayerFullscreen else { return }
                    self.isPlayerFullscreen = false
                }
            }
        } else {
            wasWindowFullscreenBeforePlayerFullscreen = false
            withAnimation(.easeInOut(duration: 0.20)) {
                isPlayerFullscreen = false
            }
        }
    }

    public func handleWindowDidExitSystemFullscreen() {
        pendingFullscreenExitFallbackTask?.cancel()
        wasWindowFullscreenBeforePlayerFullscreen = false
        if isPlayerFullscreen {
            isPlayerFullscreen = false
        }
        resetStaleWindowFocusIfNeeded()
    }

    /// Сбрасывает `firstResponder` обратно в `NSWindow` (`makeFirstResponder(nil)`), если он застрял
    /// на `NSHostingView` или неактивном `NSView` после закрытия плеера/Fullscreen/поповера.
    /// Без этого SwiftUI на macOS активирует `AccessibilityNode.updateFocusResponder()` на каждом
    /// кадре прокрутки `LazyVStack`, съедая >80% главного потока на обходе `MultiViewResponder`.
    public func resetStaleWindowFocusIfNeeded() {
        let performReset: @MainActor () -> Void = { [weak self] in
            guard let self, let win = self.resolveHostWindow() else { return }
            guard let fr = win.firstResponder, fr !== win else { return }
            if let textView = fr as? NSView,
               (textView is NSTextView || textView is NSTextField),
               !textView.isHiddenOrHasHiddenAncestor,
               textView.alphaValue > 0.01 {
                return
            }
            win.makeFirstResponder(nil)
        }
        performReset()
        DispatchQueue.main.async {
            performReset()
        }
    }

    public func handleWindowDidEnterSystemFullscreen() {
        // Не перехватываем ручной переход окна в полноэкранный режим в полноэкранный видеоплеер
    }

    // MARK: - Доступные качества активного потока (без лишних недоступных разрешений)

    public var availableQualitiesForActiveStream: [StreamQuality] {
        if let bundle = activeStreamBundle, !bundle.sources.isEmpty {
            return bundle.availableQualities
        }
        return [.auto]
    }

    public var effectiveSelectedQuality: StreamQuality {
        let requested = tabManager.activeTab?.selectedQuality ?? config.player.preferredQuality
        guard let bundle = activeStreamBundle, !bundle.sources.isEmpty else {
            return requested
        }
        return bundle.effectiveQuality(for: requested)
    }

    public var displayedQualityPillText: String {
        let effective = effectiveSelectedQuality
        if effective == .auto, let maxQ = activeStreamBundle?.maxAvailableQuality {
            return "Авто (\(maxQ.rawValue))"
        }
        return effective.rawValue
    }

    private func clampTabQualityToBundle(_ bundle: StreamBundle, tabID: UUID) {
        guard !bundle.sources.isEmpty,
              let tab = tabManager.tabs.first(where: { $0.id == tabID }),
              tab.selectedQuality != .auto else {
            return
        }
        let realQuality = bundle.effectiveQuality(for: tab.selectedQuality)
        if realQuality != tab.selectedQuality {
            tabManager.updatePlaybackState(tabID: tabID, timestamp: player.currentTime, quality: realQuality)
        }
    }

    // MARK: - Тема оформления (Тёмная Liquid Glass / Светлая / Системная)

    private static func detectSystemDarkMode() -> Bool {
        if let style = UserDefaults.standard.string(forKey: "AppleInterfaceStyle") {
            return style.caseInsensitiveCompare("Dark") == .orderedSame
        }
        return false
    }

    private func observeSystemThemeChanges() {
        isSystemDarkMode = Self.detectSystemDarkMode()
        systemThemeObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.isSystemDarkMode = Self.detectSystemDarkMode()
                if self.config.appearance.themeMode == .system {
                    self.applyAppKitAppearance(.system)
                }
            }
        }
    }

    public func setThemeMode(_ mode: AppThemeMode) {
        config.appearance.themeMode = mode
        try? config.save()
        isSystemDarkMode = Self.detectSystemDarkMode()
        applyAppKitAppearance(mode)
    }

    public func setDefaultCatalogSort(_ sort: CatalogSort) {
        config.defaultCatalogSort = sort
        try? config.save()
        if filter.sort != sort {
            filter.sort = sort
            filter.page = 1
            Task { await refreshCatalog() }
        }
    }

    public func setCloseTabsOnQuit(_ enabled: Bool) {
        guard config.closeTabsOnQuit != enabled else { return }
        config.closeTabsOnQuit = enabled
        try? config.save()
    }

    public func handleAppWillTerminate() {
        player.setPaused(true)
        if config.closeTabsOnQuit {
            tabManager.clearAllTabsSynchronously()
        }
        try? config.save()
    }

    private func applyAppKitAppearance(_ mode: AppThemeMode) {
        let target: NSAppearance?
        switch mode {
        case .darkGlass:
            target = NSAppearance(named: .darkAqua)
        case .lightClean:
            target = NSAppearance(named: .aqua)
        case .system:
            target = nil
        }
        NSApp?.appearance = target
        for window in NSApp?.windows ?? [] {
            window.appearance = target
        }
    }

    private func isSeriesUpdateDisliked(_ item: SeriesUpdateItem) -> Bool {
        guard !dismissedRecommendationKeys.isEmpty else { return false }
        if !item.titleId.isEmpty, dismissedRecommendationKeys.contains("id:\(item.titleId)") {
            return true
        }
        var keys: Set<String> = []
        addTitleKeys(title: item.title, year: nil, into: &keys)
        if let cachedOriginal = detailCache[item.titleId]?.item.originalTitle, !cachedOriginal.isEmpty {
            addTitleKeys(title: cachedOriginal, year: nil, into: &keys)
        }
        return !dismissedRecommendationKeys.isDisjoint(with: keys)
    }

    private func recomputeFilteredSeriesUpdatesValue() -> [SeriesUpdateItem] {
        guard filterUpdatesByBookmarked else {
            return Array(seriesUpdates.prefix(20))
        }
        var myTitleIds = Set(bookmarks.map(\.id))
        myTitleIds.formUnion(serverWatchHistory.map(\.item.id))
        myTitleIds.formUnion(continueWatching.map(\.titleId))
        var myNormTitles = Set(serverWatchHistory.map { RecommendationEngine.normalizeTitle($0.item.title) })
        myNormTitles.formUnion(continueWatching.map { RecommendationEngine.normalizeTitle($0.title) })
        myNormTitles.formUnion(bookmarks.map { RecommendationEngine.normalizeTitle($0.title) })
        myNormTitles.remove("")

        let matched = siteSeriesUpdates.compactMap { item -> SeriesUpdateItem? in
            guard !isSeriesUpdateDisliked(item) else { return nil }
            let matchesId = myTitleIds.contains(item.titleId)
            let normTitle = RecommendationEngine.normalizeTitle(item.title)
            let matchesTitle = !normTitle.isEmpty && myNormTitles.contains(normTitle)
            guard matchesId || matchesTitle else { return nil }
            return SeriesUpdateItem(
                id: item.id,
                titleId: item.titleId,
                title: item.title,
                pageURL: item.pageURL,
                seasonNumber: item.seasonNumber,
                episodeLabel: item.episodeLabel,
                dubbingName: item.dubbingName,
                dateGroup: Self.normalizeUpdateDateGroup(item.dateGroup),
                isSeen: seenSeriesUpdateIds.contains(item.id),
                isPersonalServerUpdate: true
            )
        }
        return Array(matched.prefix(20))
    }

    private func rebuildFilteredSeriesUpdates() {
        let next = recomputeFilteredSeriesUpdatesValue()
        let nextUnseen = next.reduce(0) { $0 + ($1.isSeen ? 0 : 1) }
        if self.filteredSeriesUpdates != next {
            self.filteredSeriesUpdates = next
        }
        if self.unseenUpdateCount != nextUnseen {
            self.unseenUpdateCount = nextUnseen
        }
    }

    public var heroItem: MediaItem? {
        catalogItems.first(where: { $0.posterURL != nil }) ?? catalogItems.first
    }

    // MARK: - Нативный вход при первом запуске, автопоиск зеркал и встроенный антибот

    public func presentNativeLoginScreen() {
        directLoginError = nil
        showFirstLaunchAuth = true
    }

    public func continueAsGuest() {
        config.onboardingCompleted = true
        try? config.save()
        directLoginError = nil
        showFirstLaunchAuth = false
        Task {
            await refreshCatalog()
            await refreshSeriesUpdates()
        }
    }

    @discardableResult
    public func applyMirrorAddress(_ rawInput: String) -> Bool {
        guard let normalized = MirrorConfig.normalizeMirrorURLString(rawInput) else {
            return false
        }
        if config.mirror.baseURL != normalized {
            config.mirror.baseURL = normalized
            mirrorStatus = nil
            saveConfig()
        }
        return true
    }

    public func probeWorkingMirrors() async {
        isProbingMirrors = true
        defer { isProbingMirrors = false }
        let found = await catalogClient.findWorkingMirrors()
        self.discoveredWorkingMirrors = found
        if let first = found.first, mirrorStatus == nil {
            _ = applyMirrorAddress(first)
            await checkMirrorConnection()
        }
    }

    /// Автоматически проходит Anubis / Cloudflare JS-проверку на зеркале HDRezka в скрытом `WKWebView`.
    /// Возвращает `true`, если получена чистая сессия и можно повторять запрос без показа окна пользователю.
    @discardableResult
    public func solveMirrorChallengeSilently(for targetURL: URL, force: Bool = false) async -> Bool {
        isSolvingMirrorChallenge = true
        defer { isSolvingMirrorChallenge = false }

        let outcome = await SilentHDRezkaChallengeSolver.shared.solveIfNeeded(targetURL: targetURL, force: force)
        switch outcome {
        case .solved(let session):
            if let redirected = session.resolvedMirrorURL,
               let newHost = redirected.host?.lowercased().replacingOccurrences(of: "www.", with: ""),
               newHost != config.mirror.currentScope.mirrorHost.lowercased().replacingOccurrences(of: "www.", with: "") {
                if applyMirrorAddress(redirected.absoluteString) {
                    await catalogClient.updateConfig(config.mirror)
                }
            }
            try? await catalogClient.mergeAntiBotCookies(
                cookieHeader: session.cookieHeader,
                userAgent: session.userAgent,
                stripAuthCookies: !isAuthenticated
            )
            await syncPosterCacheHeaders()
            self.hasMirrorSessionCookies = await catalogClient.hasAnySessionCookies()
            self.antiBotChallengeURL = nil
            return true
        case .captchaRequired, .failed:
            return false
        }
    }

    /// Фоновая подготовка зеркала при открытии экрана авторизации: проверяет доступность и при необходимости
    /// тихо проходит Anubis / Cloudflare в скрытом `WKWebView`, чтобы вход сработал с первой попытки.
    public func prepareAuthScreenMirror() async {
        guard !isAuthenticated else { return }
        await checkMirrorConnection()
    }

    private func finishSuccessfulAuthentication() async {
        await syncPosterCacheHeaders()
        self.isAuthenticated = await catalogClient.isAuthenticated()
        self.hasMirrorSessionCookies = await catalogClient.hasAnySessionCookies()
        self.config.onboardingCompleted = true
        try? self.config.save()
        self.antiBotChallengeURL = nil
        self.statusBanner = nil
        self.streamDiagnosis = nil
        self.directLoginError = nil
        self.registrationError = nil
        self.resetRegistrationFlow()
        self.showFirstLaunchAuth = false

        await refreshAccountProfile()
        await refreshContinueWatching()
        await refreshCatalog()
        await refreshWatchHistory(force: true)
        self.refreshPersonalizedRecommendations(force: true)
        self.startRecommendationsAutoRefreshSchedule()
        await flushOfflineProgressQueue()

        if let session = tabManager.activeTab {
            detailCache.removeValue(forKey: session.titleId)
            rehydrateActiveTab(session)
        }
    }

    public func performDirectLogin(loginName: String, password: String, mirrorInput: String? = nil) async {
        guard !isLoggingInDirect else { return }
        if let mirrorInput, !mirrorInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard applyMirrorAddress(mirrorInput) else {
                directLoginError = "Некорректный адрес зеркала. Введите домен, например rezka.ag"
                return
            }
            await catalogClient.updateConfig(config.mirror)
        }

        isLoggingInDirect = true
        directLoginError = nil
        authProgressText = "Выполняется вход…"
        defer {
            isLoggingInDirect = false
            authProgressText = nil
        }

        do {
            _ = try await catalogClient.loginDirect(loginName: loginName, password: password)
            await finishSuccessfulAuthentication()
        } catch CatalogClientError.antiBotChallenge(let url) {
            // Сначала пытаемся пройти Anubis / Cloudflare автоматически в фоне (как IMDb AWS WAF)
            authProgressText = "Проходим проверку безопасности…"
            let solved = await solveMirrorChallengeSilently(for: url, force: true)
            if solved {
                authProgressText = "Выполняется вход…"
                do {
                    _ = try await catalogClient.loginDirect(loginName: loginName, password: password)
                    await finishSuccessfulAuthentication()
                    return
                } catch CatalogClientError.antiBotChallenge(let retryURL) {
                    self.antiBotChallengeURL = retryURL
                    self.directLoginError = "Зеркало запросило ручную проверку CAPTCHA. Пройдите её в открывшемся окне."
                    presentWebAuth(forAntiBot: true)
                    return
                } catch {
                    self.directLoginError = error.localizedDescription
                    return
                }
            }
            self.antiBotChallengeURL = url
            self.directLoginError = "Зеркало запросило ручную проверку безопасности. Пройдите её в открывшемся окне."
            presentWebAuth(forAntiBot: true)
        } catch {
            self.directLoginError = error.localizedDescription
        }
    }

    // MARK: - Регистрация аккаунта HDRezka

    public func performRegistrationStart(email: String, password: String, mirrorInput: String? = nil) async {
        guard !isRegistering else { return }
        if let mirrorInput, !mirrorInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard applyMirrorAddress(mirrorInput) else {
                registrationError = "Некорректный адрес зеркала. Введите домен, например rezka.fi"
                return
            }
            await catalogClient.updateConfig(config.mirror)
        }

        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        isRegistering = true
        registrationError = nil
        authProgressText = "Отправляем код подтверждения…"
        defer {
            isRegistering = false
            authProgressText = nil
        }

        do {
            try await catalogClient.registerStart(email: trimmedEmail, password: password)
            registrationPendingEmail = trimmedEmail
            registrationPendingPassword = password
            registrationStep = .verifyCode
            startRegistrationResendCooldown(seconds: 120)
        } catch CatalogClientError.antiBotChallenge(let url) {
            authProgressText = "Проходим проверку безопасности…"
            let solved = await solveMirrorChallengeSilently(for: url, force: true)
            if solved {
                authProgressText = "Отправляем код подтверждения…"
                do {
                    try await catalogClient.registerStart(email: trimmedEmail, password: password)
                    registrationPendingEmail = trimmedEmail
                    registrationPendingPassword = password
                    registrationStep = .verifyCode
                    startRegistrationResendCooldown(seconds: 120)
                    return
                } catch CatalogClientError.antiBotChallenge(let retryURL) {
                    self.antiBotChallengeURL = retryURL
                    self.registrationError = "Зеркало запросило ручную проверку CAPTCHA. Пройдите её в открывшемся окне."
                    presentWebAuth(forAntiBot: true)
                    return
                } catch {
                    self.registrationError = error.localizedDescription
                    return
                }
            }
            self.antiBotChallengeURL = url
            self.registrationError = "Зеркало запросило ручную проверку безопасности. Пройдите её в открывшемся окне."
            presentWebAuth(forAntiBot: true)
        } catch {
            self.registrationError = error.localizedDescription
        }
    }

    public func performRegistrationVerify(code: String) async {
        guard !isRegistering else { return }
        isRegistering = true
        registrationError = nil
        authProgressText = "Создаём аккаунт…"
        defer {
            isRegistering = false
            authProgressText = nil
        }

        do {
            _ = try await catalogClient.registerVerifyCode(
                email: registrationPendingEmail,
                password: registrationPendingPassword,
                code: code
            )
            await finishSuccessfulAuthentication()
        } catch CatalogClientError.antiBotChallenge(let url) {
            authProgressText = "Проходим проверку безопасности…"
            let solved = await solveMirrorChallengeSilently(for: url, force: true)
            if solved {
                authProgressText = "Создаём аккаунт…"
                do {
                    _ = try await catalogClient.registerVerifyCode(
                        email: registrationPendingEmail,
                        password: registrationPendingPassword,
                        code: code
                    )
                    await finishSuccessfulAuthentication()
                    return
                } catch {
                    self.registrationError = error.localizedDescription
                    return
                }
            }
            self.antiBotChallengeURL = url
            self.registrationError = "Зеркало запросило ручную проверку безопасности."
            presentWebAuth(forAntiBot: true)
        } catch {
            self.registrationError = error.localizedDescription
        }
    }

    public func performRegistrationResend() async {
        guard !isRegistering, registrationResendCooldown == 0 else { return }
        isRegistering = true
        registrationError = nil
        authProgressText = "Отправляем код повторно…"
        defer {
            isRegistering = false
            authProgressText = nil
        }

        do {
            try await catalogClient.registerResendCode(
                email: registrationPendingEmail,
                password: registrationPendingPassword
            )
            startRegistrationResendCooldown(seconds: 120)
        } catch CatalogClientError.antiBotChallenge(let url) {
            let solved = await solveMirrorChallengeSilently(for: url, force: true)
            if solved {
                do {
                    try await catalogClient.registerResendCode(
                        email: registrationPendingEmail,
                        password: registrationPendingPassword
                    )
                    startRegistrationResendCooldown(seconds: 120)
                    return
                } catch {
                    self.registrationError = error.localizedDescription
                    return
                }
            }
            self.registrationError = "Зеркало запросило проверку безопасности."
        } catch {
            self.registrationError = error.localizedDescription
        }
    }

    public func resetRegistrationFlow() {
        registrationCooldownTask?.cancel()
        registrationCooldownTask = nil
        registrationResendCooldown = 0
        registrationStep = .credentials
        registrationPendingEmail = ""
        registrationPendingPassword = ""
        registrationError = nil
    }

    private func startRegistrationResendCooldown(seconds: Int) {
        registrationCooldownTask?.cancel()
        registrationResendCooldown = seconds
        registrationCooldownTask = Task { @MainActor [weak self] in
            var remaining = seconds
            while remaining > 0 && !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { break }
                remaining -= 1
                self?.registrationResendCooldown = remaining
            }
        }
    }

    public func refreshAccountProfile() async {
        let profile = await catalogClient.fetchAccountProfile()
        if let nick = profile.nickname, !nick.isEmpty {
            self.accountNickname = nick
        }
        if let avatar = profile.avatarURL {
            self.accountAvatarURL = avatar
        }
        if profile.isPremium {
            self.isPremiumAccount = true
        }
    }

    public func logoutSession() async {
        // Останавливаем все фоновые задачи и плеер
        detailLoadTask?.cancel()
        streamLoadTask?.cancel()
        personalizedRecsTask?.cancel()
        recsAutoRefreshTask?.cancel()
        skipDetectTask?.cancel()
        nextEpisodeTask?.cancel()

        if isPiPMode {
            setPiPMode(false, restoreMainWindow: false, pausePlayback: true)
        }
        if isPlayerFullscreen {
            exitPlayerFullscreen()
        }
        player.setPaused(true)

        // 1. Удаляем сессию из Keychain и HTTPCookieStorage.shared + отправляем /logout/
        try? await catalogClient.logout()

        // 2. Очищаем cookies HDRezka из WKWebsiteDataStore и сбрасываем кэш фонового антибот-солвера
        await clearWebKitMirrorCookies()
        SilentHDRezkaChallengeSolver.shared.invalidateCache()
        resetRegistrationFlow()

        // 3. Очищаем заголовки постеров и все загруженные данные сессии
        PosterImageCache.shared.updateHeaders([:])
        cachedPlaybackHeaders = nil
        isAuthenticated = false
        hasMirrorSessionCookies = false
        accountNickname = nil
        accountAvatarURL = nil
        isPremiumAccount = false
        antiBotChallengeURL = nil
        statusBanner = nil
        directLoginError = nil
        bookmarkFolders = []
        selectedBookmarkFolderId = nil
        bookmarks = []
        serverWatchHistory = []
        watchHistory = []
        seriesUpdates = []
        catalogItems = []
        newestItems = []
        upcomingItems = []
        personalizedRecommendations = []
        personalizedRecommendationsReserve = []
        personalizedSeedTitles = []
        detailCache.removeAll()
        streamBundleCache.removeAll()
        activeDetail = nil
        activeStreamBundle = nil
        tabManager.showCatalogHome()

        config.onboardingCompleted = false
        try? config.save()
        showFirstLaunchAuth = true
    }

    private func clearWebKitMirrorCookies() async {
        let store = WKWebsiteDataStore.default().httpCookieStore
        let mirrorHost = config.mirror.currentScope.mirrorHost.lowercased()
        let cookies = await withCheckedContinuation { (continuation: CheckedContinuation<[HTTPCookie], Never>) in
            store.getAllCookies { list in
                continuation.resume(returning: list)
            }
        }
        for cookie in cookies {
            let domain = cookie.domain.lowercased()
            if domain.contains("rezka") || (!mirrorHost.isEmpty && domain.contains(mirrorHost)) {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    store.delete(cookie) {
                        continuation.resume()
                    }
                }
            }
        }
    }

    public func checkMirrorConnection() async {
        isCheckingConnection = true
        defer { isCheckingConnection = false }
        let baseURL = config.mirror.resolvedBaseURL
        let status = await catalogClient.checkConnection(mirrorURL: baseURL)
        self.mirrorStatus = status
        if case .antiBotRequired = status {
            // Автоматически проходим Anubis / Cloudflare JS-проверку в скрытом WKWebView
            let solved = await solveMirrorChallengeSilently(for: baseURL, force: true)
            if solved {
                let recheck = await catalogClient.checkConnection(mirrorURL: config.mirror.resolvedBaseURL)
                self.mirrorStatus = recheck
                if case .ok = recheck {
                    self.antiBotChallengeURL = nil
                    return
                }
            }
            self.antiBotChallengeURL = config.mirror.resolvedBaseURL
        } else if case .ok = status {
            self.antiBotChallengeURL = nil
        }
    }

    public func presentWebAuth(forAntiBot: Bool) {
        webAuthStartAtLogin = !forAntiBot
        webAuthModeTitle = forAntiBot
            ? "Проверка безопасности зеркала HDRezka"
            : "Вход в аккаунт HDRezka"
        showWebAuthSheet = true
    }

    public func handleCapturedWebSession(
        cookieHeader: String,
        userAgent: String?,
        resolvedMirrorURL: URL? = nil,
        closeSheet: Bool = true
    ) {
        if closeSheet {
            showWebAuthSheet = false
        }
        Task {
            // Если зеркало перенаправило на рабочий домен (например, rezka.ag → hdrezka.mn),
            // автоматически переключаем активное зеркало и сохраняем сессию уже под него!
            if let redirected = resolvedMirrorURL,
               let newHost = redirected.host?.lowercased().replacingOccurrences(of: "www.", with: ""),
               newHost != config.mirror.currentScope.mirrorHost.lowercased().replacingOccurrences(of: "www.", with: "") {
                if applyMirrorAddress(redirected.absoluteString) {
                    await catalogClient.updateConfig(config.mirror)
                    self.detailCache.removeAll()
                    self.streamBundleCache.removeAll()
                    self.cachedPlaybackHeaders = nil
                }
            }

            try? await catalogClient.saveWebSession(cookieHeader: cookieHeader, userAgent: userAgent)
            await syncPosterCacheHeaders()
            self.isAuthenticated = await catalogClient.isAuthenticated()
            self.hasMirrorSessionCookies = await catalogClient.hasAnySessionCookies()
            self.antiBotChallengeURL = nil
            self.statusBanner = nil
            self.streamDiagnosis = nil
            self.directLoginError = nil
            if self.isAuthenticated {
                self.config.onboardingCompleted = true
                try? self.config.save()
                if closeSheet {
                    self.showFirstLaunchAuth = false
                }
                await refreshAccountProfile()
                await refreshContinueWatching()
                await refreshCatalog()
                await refreshWatchHistory(force: true)
                self.refreshPersonalizedRecommendations(force: true)
                self.startRecommendationsAutoRefreshSchedule()
                await flushOfflineProgressQueue()

                // Если была открыта вкладка сериала/фильма — перезагружаем её поток со свежими cookies!
                if let session = tabManager.activeTab {
                    detailCache.removeValue(forKey: session.titleId)
                    rehydrateActiveTab(session)
                }
            } else {
                // Без входа в аккаунт HDRezka остаёмся на экране авторизации
                self.showFirstLaunchAuth = true
                self.directLoginError = "Для работы приложения войдите в свой аккаунт HDRezka."
            }
        }
    }

    private func importExistingWebKitCookiesIfNeeded() async {
        let alreadyHasCookies = await catalogClient.hasAnySessionCookies()
        guard !alreadyHasCookies else { return }

        let targetHost = config.mirror.currentScope.mirrorHost.lowercased().replacingOccurrences(of: "www.", with: "")
        let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { list in
                continuation.resume(returning: list)
            }
        }
        let relevant = cookies.filter { cookie in
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return domain == targetHost || targetHost.hasSuffix(".\(domain)") || domain.hasSuffix(targetHost)
        }
        guard !relevant.isEmpty else { return }

        var byName: [String: String] = [:]
        var orderedNames: [String] = []
        for c in relevant {
            HTTPCookieStorage.shared.setCookie(c)
            if byName[c.name] == nil {
                orderedNames.append(c.name)
            }
            byName[c.name] = c.value
        }
        let header = orderedNames.compactMap { name in byName[name].map { "\(name)=\($0)" } }.joined(separator: "; ")
        if !header.isEmpty {
            try? await catalogClient.saveWebSession(cookieHeader: header, userAgent: nil)
        }
    }

    private func syncPosterCacheHeaders() async {
        let (_, _, _, headers) = await catalogClient.playbackHTTPHeaders()
        PosterImageCache.shared.updateHeaders(headers)
    }

    // MARK: - Обработка `loading failed` (автофолбэк MP4/HLS + диагностика)

    private func handleStreamLoadFailure(_ event: StreamLoadFailureEvent) {
        if let failedURL = event.streamURL {
            triedFallbackURLs.insert(failedURL)
            if preferredCDNHost?.lowercased() == failedURL.host?.lowercased() {
                preferredCDNHost = nil
            }
            if let bundle = activeStreamBundle {
                let quality = tabManager.activeTab?.selectedQuality ?? config.player.preferredQuality
                if let altURL = bundle.fallbackURL(
                    for: quality,
                    preferringHost: preferredCDNHost,
                    avoiding: triedFallbackURLs
                ) {
                    let resumeTime = player.currentTime
                    let wasPlaying = player.isPlaying
                    let tierLabel = quality == .auto ? (bundle.maxAvailableQuality?.rawValue ?? "Авто") : quality.rawValue
                    player.log("Автопереключение CDN без потери качества (\(tierLabel)): \(altURL.host ?? "cdn")/\(altURL.lastPathComponent)")
                    Task {
                        let (ua, referer, cookie, _) = await catalogClient.playbackHTTPHeaders()
                        let pageReferer = activeDetail?.item.pageURL.absoluteString ?? referer
                        player.loadStream(
                            url: altURL,
                            startTime: resumeTime,
                            subtitles: bundle.subtitles,
                            autoPlay: wasPlaying,
                            userAgent: ua,
                            referer: pageReferer,
                            cookieHeader: cookie
                        )
                    }
                    return
                }
            }
        }

        Task {
            let diagnosis = await catalogClient.diagnoseStreamFailure(
                streamURL: event.streamURL,
                mpvError: event.mpvError
            )
            self.streamDiagnosis = diagnosis
        }
    }

    public func retryActiveStream() {
        guard let session = tabManager.activeTab, let detail = activeDetail else { return }
        triedFallbackURLs.removeAll()
        let wasUnreleasedAnnouncement = streamDiagnosis?.kind == .unreleased
        streamDiagnosis = nil
        player.clearStreamError()
        if wasUnreleasedAnnouncement {
            // Для анонсов «проверить снова» должно заново скачать страницу с зеркала:
            // премьера могла уже состояться, кэшированную страницу-анонс используем только как последний резерв.
            detailCache.removeValue(forKey: detail.item.id)
            Self.detailDiskQueue.async {
                try? FileManager.default.removeItem(at: Self.detailDiskURL(for: detail.item.id))
            }
            rehydrateActiveTab(session, autoPlay: true)
            return
        }
        loadStreamForSession(session, detail: detail, autoPlay: true)
    }

    // MARK: - Папки закладок, трейлер, оценка сайта, отметки просмотра и отзывы

    public var selectedBookmarkFolder: BookmarkFolder? {
        guard let selectedBookmarkFolderId else { return bookmarkFolders.first }
        return bookmarkFolders.first(where: { $0.id == selectedBookmarkFolderId }) ?? bookmarkFolders.first
    }

    public func refreshBookmarkFoldersAndItems(preferredFolderId: String? = nil, force: Bool = true) async {
        guard isAuthenticated || hasMirrorSessionCookies else { return }
        if !force && !bookmarkFolders.isEmpty && Date().timeIntervalSince(lastBookmarksFetchedAt) < 120 {
            return
        }
        isLoadingBookmarks = true
        defer { isLoadingBookmarks = false }

        do {
            let folders = try await catalogClient.fetchBookmarkFolders()
            self.bookmarkFolders = folders
            let targetId = preferredFolderId
                ?? selectedBookmarkFolderId.flatMap { id in folders.contains(where: { $0.id == id }) ? id : nil }
                ?? folders.first?.id
            self.selectedBookmarkFolderId = targetId
            self.currentBookmarksPage = 1
            let pageResult = try await catalogClient.fetchBookmarksPage(folderId: targetId, page: 1)
            self.bookmarks = pageResult.items
            self.bookmarkedTitleIds.formUnion(pageResult.items.map(\.id))
            self.titleReactionsVersion += 1
            self.hasMoreBookmarkPages = pageResult.hasMore
            self.lastBookmarksFetchedAt = Date()
            enrichRatingsInBackground(for: pageResult.items)
        } catch let error as CatalogClientError {
            if case .antiBotChallenge(let url) = error {
                self.antiBotChallengeURL = url
            }
        } catch {}
    }

    public func selectBookmarkFolder(_ folderId: String) {
        guard selectedBookmarkFolderId != folderId else { return }
        selectedBookmarkFolderId = folderId
        currentBookmarksPage = 1
        hasMoreBookmarkPages = false
        Task {
            isLoadingBookmarks = true
            defer { isLoadingBookmarks = false }
            if let pageResult = try? await catalogClient.fetchBookmarksPage(folderId: folderId, page: 1) {
                self.bookmarks = pageResult.items
                self.bookmarkedTitleIds.formUnion(pageResult.items.map(\.id))
                self.titleReactionsVersion += 1
                self.hasMoreBookmarkPages = pageResult.hasMore
                enrichRatingsInBackground(for: pageResult.items)
            }
        }
    }

    public func loadMoreBookmarks() async {
        guard hasMoreBookmarkPages, !isLoadingBookmarks, !isLoadingMoreBookmarks else { return }
        let nextPage = currentBookmarksPage + 1
        let folderId = selectedBookmarkFolderId
        isLoadingMoreBookmarks = true
        defer { isLoadingMoreBookmarks = false }

        if let pageResult = try? await catalogClient.fetchBookmarksPage(folderId: folderId, page: nextPage) {
            let existing = Set(self.bookmarks.map(\.id))
            let fresh = pageResult.items.filter { !existing.contains($0.id) }
            if !fresh.isEmpty {
                self.bookmarks.append(contentsOf: fresh)
                self.currentBookmarksPage = nextPage
                self.hasMoreBookmarkPages = pageResult.hasMore
                enrichRatingsInBackground(for: fresh)
            } else {
                self.hasMoreBookmarkPages = false
            }
        } else {
            self.hasMoreBookmarkPages = false
        }
    }

    public func createNewBookmarkFolder(name: String, addActiveTitleAfter: Bool = false) async {
        do {
            let created = try await catalogClient.createBookmarkFolder(name: name)
            bookmarkFolders.insert(created, at: 0)
            if addActiveTitleAfter, let detail = activeDetail {
                try? await catalogClient.toggleBookmarkInFolder(postId: detail.item.id, folderId: created.id)
                var updated = detail
                if !updated.bookmarkFolders.contains(where: { $0.id == created.id }) {
                    updated.bookmarkFolders.insert(created, at: 0)
                }
                updated.bookmarkedFolderIds.insert(created.id)
                updated.isBookmarked = true
                activeDetail = updated
                detailCache[updated.item.id] = updated
            }
            await refreshBookmarkFoldersAndItems(preferredFolderId: created.id)
        } catch {
            bookmarkActionError = error.localizedDescription
        }
    }

    public func renameSelectedBookmarkFolder(to newName: String) async {
        guard let folder = selectedBookmarkFolder else { return }
        do {
            try await catalogClient.renameBookmarkFolder(id: folder.id, name: newName)
            if let idx = bookmarkFolders.firstIndex(where: { $0.id == folder.id }) {
                bookmarkFolders[idx].name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        } catch {
            bookmarkActionError = error.localizedDescription
        }
    }

    public func deleteSelectedBookmarkFolder() async {
        guard let folder = selectedBookmarkFolder else { return }
        do {
            try await catalogClient.deleteBookmarkFolder(id: folder.id)
            bookmarkFolders.removeAll { $0.id == folder.id }
            selectedBookmarkFolderId = bookmarkFolders.first?.id
            await refreshBookmarkFoldersAndItems(preferredFolderId: selectedBookmarkFolderId)
        } catch {
            bookmarkActionError = error.localizedDescription
        }
    }

    public func removeBookmarkFromCurrentFolder(_ item: MediaItem) async {
        guard let folder = selectedBookmarkFolder else { return }
        let previousBookmarks = bookmarks
        bookmarks.removeAll { $0.id == item.id }
        bookmarkedTitleIds.remove(item.id)
        detailCache.removeValue(forKey: item.id)
        titleReactionsVersion += 1
        do {
            try await catalogClient.removeBookmarkFromFolder(postId: item.id, folderId: folder.id)
            if let idx = bookmarkFolders.firstIndex(where: { $0.id == folder.id }),
               let cnt = bookmarkFolders[idx].count {
                bookmarkFolders[idx].count = max(0, cnt - 1)
            }
            statusBanner = "Удалено из закладок: «\(item.title)»"
        } catch {
            bookmarks = previousBookmarks
            bookmarkedTitleIds.insert(item.id)
            titleReactionsVersion += 1
            bookmarkActionError = error.localizedDescription
        }
    }

    public func moveBookmarkItem(_ item: MediaItem, to targetFolder: BookmarkFolder) async {
        guard let sourceFolder = selectedBookmarkFolder, sourceFolder.id != targetFolder.id else { return }
        do {
            try await catalogClient.moveBookmark(postId: item.id, fromFolderId: sourceFolder.id, toFolderId: targetFolder.id)
            bookmarks.removeAll { $0.id == item.id }
            await refreshBookmarkFoldersAndItems(preferredFolderId: sourceFolder.id)
            detailCache.removeValue(forKey: item.id)
        } catch {
            bookmarkActionError = error.localizedDescription
        }
    }

    public func toggleActiveTitleInFolder(_ folder: BookmarkFolder) {
        guard var detail = activeDetail else { return }
        if detail.bookmarkedFolderIds.contains(folder.id) {
            detail.bookmarkedFolderIds.remove(folder.id)
        } else {
            detail.bookmarkedFolderIds.insert(folder.id)
        }
        detail.isBookmarked = !detail.bookmarkedFolderIds.isEmpty
        activeDetail = detail
        detailCache[detail.item.id] = detail

        Task {
            do {
                try await catalogClient.toggleBookmarkInFolder(postId: detail.item.id, folderId: folder.id)
                await refreshBookmarkFoldersAndItems()
            } catch {
                bookmarkActionError = error.localizedDescription
            }
        }
    }

    public func isTitleBookmarked(_ item: MediaItem) -> Bool {
        if bookmarkedTitleIds.contains(item.id) { return true }
        if detailCache[item.id]?.isBookmarked == true { return true }
        return false
    }

    public func isRecommendationBookmarked(_ rec: RankedRecommendation) -> Bool {
        if let ri = rec.rezkaItem, isTitleBookmarked(ri) { return true }
        if bookmarkedRecommendationKeys.contains(rec.normalizedKey) { return true }
        return false
    }

    /// Быстрое добавление/удаление тайтла в закладки прямо с карточки (1 клик).
    public func quickToggleBookmark(for item: MediaItem) {
        guard isAuthenticated || hasMirrorSessionCookies else {
            statusBanner = "Войдите в аккаунт HDRezka, чтобы добавлять в закладки"
            return
        }
        let wasBookmarked = isTitleBookmarked(item)
        if wasBookmarked {
            bookmarkedTitleIds.remove(item.id)
            bookmarks.removeAll { $0.id == item.id }
        } else {
            bookmarkedTitleIds.insert(item.id)
            if !bookmarks.contains(where: { $0.id == item.id }) {
                bookmarks.insert(item, at: 0)
            }
        }
        if var cached = detailCache[item.id] {
            cached.isBookmarked = !wasBookmarked
            detailCache[item.id] = cached
        }
        titleReactionsVersion += 1

        Task {
            do {
                var targetFolder = selectedBookmarkFolder ?? bookmarkFolders.first
                if targetFolder == nil {
                    if let folders = try? await catalogClient.fetchBookmarkFolders(), !folders.isEmpty {
                        self.bookmarkFolders = folders
                        if self.selectedBookmarkFolderId == nil {
                            self.selectedBookmarkFolderId = folders.first?.id
                        }
                        targetFolder = folders.first
                    }
                }
                if let folder = targetFolder {
                    try await catalogClient.toggleBookmarkInFolder(postId: item.id, folderId: folder.id)
                } else {
                    try await catalogClient.toggleBookmarkRemote(postId: item.id)
                }
                detailCache.removeValue(forKey: item.id)
                statusBanner = wasBookmarked
                    ? "Удалено из закладок: «\(item.title)»"
                    : "Добавлено в закладки: «\(item.title)»"
                await refreshBookmarkFoldersAndItems(force: true)
            } catch {
                // Откатываем оптимистичное состояние при ошибке
                if wasBookmarked {
                    bookmarkedTitleIds.insert(item.id)
                } else {
                    bookmarkedTitleIds.remove(item.id)
                }
                titleReactionsVersion += 1
                bookmarkActionError = error.localizedDescription
            }
        }
    }

    /// Быстрое добавление в закладки с карточки рекомендаций (включая IMDb/AniList через умный поиск на HDRezka).
    public func quickToggleBookmark(for rec: RankedRecommendation) {
        if let rezkaItem = rec.rezkaItem {
            quickToggleBookmark(for: rezkaItem)
            return
        }
        guard isAuthenticated || hasMirrorSessionCookies else {
            statusBanner = "Войдите в аккаунт HDRezka, чтобы добавлять в закладки"
            return
        }
        guard let imdb = rec.imdbItem else { return }
        let key = rec.normalizedKey
        let wasBookmarked = bookmarkedRecommendationKeys.contains(key)
        if wasBookmarked {
            bookmarkedRecommendationKeys.remove(key)
        } else {
            bookmarkedRecommendationKeys.insert(key)
        }
        titleReactionsVersion += 1

        Task {
            let preferAnime = imdb.id.hasPrefix("al-") || imdb.contentTypeHint == .anime
            let matched = await self.resolveHDRezkaMatch(for: imdb, preferAnime: preferAnime)
            if let matched {
                linkIMDbTitleToRezkaItem(recTitle: imdb.title, imdbItem: imdb, rezkaItem: matched)
                quickToggleBookmark(for: matched)
            } else {
                if wasBookmarked {
                    bookmarkedRecommendationKeys.insert(key)
                } else {
                    bookmarkedRecommendationKeys.remove(key)
                }
                titleReactionsVersion += 1
                statusBanner = "Не удалось найти «\(rec.title)» на HDRezka"
            }
        }
    }

    public func addCardItemToBookmarkFolder(_ item: MediaItem, folder: BookmarkFolder) {
        Task {
            do {
                try await catalogClient.toggleBookmarkInFolder(postId: item.id, folderId: folder.id)
                detailCache.removeValue(forKey: item.id)
                await refreshBookmarkFoldersAndItems()
            } catch {
                bookmarkActionError = error.localizedDescription
            }
        }
    }

    public func toggleActiveBookmark() {
        guard var detail = activeDetail else { return }
        if let firstFolder = detail.bookmarkFolders.first ?? bookmarkFolders.first {
            toggleActiveTitleInFolder(firstFolder)
            return
        }
        detail.isBookmarked.toggle()
        activeDetail = detail
        detailCache[detail.item.id] = detail

        if detail.isBookmarked {
            if !bookmarks.contains(where: { $0.id == detail.item.id }) {
                bookmarks.insert(detail.item, at: 0)
            }
        } else {
            bookmarks.removeAll { $0.id == detail.item.id }
        }

        Task {
            try? await catalogClient.toggleBookmarkRemote(postId: detail.item.id)
        }
    }

    // MARK: - Подборки HDRezka

    public func refreshCollections(force: Bool = true) async {
        if !force && !collections.isEmpty && Date().timeIntervalSince(lastCollectionsFetchedAt) < 180 {
            return
        }
        guard !isLoadingCollections else { return }
        isLoadingCollections = true
        collectionsError = nil
        defer { isLoadingCollections = false }

        do {
            let result = try await catalogClient.fetchCollections(page: 1)
            self.collections = result.items
            self.hasMoreCollections = result.hasMore
            self.currentCollectionsPage = 1
            self.lastCollectionsFetchedAt = Date()
            PosterImageCache.shared.prefetch(urls: result.items.compactMap(\.coverURL))
            if result.items.isEmpty {
                self.collectionsError = "Подборки не найдены на текущем зеркале."
            }
        } catch let error as CatalogClientError {
            if case .antiBotChallenge(let url) = error {
                self.antiBotChallengeURL = url
            }
            self.collectionsError = error.localizedDescription
        } catch {
            self.collectionsError = error.localizedDescription
        }
    }

    public func loadMoreCollections() async {
        guard hasMoreCollections, !isLoadingMoreCollections, !isLoadingCollections else { return }
        isLoadingMoreCollections = true
        defer { isLoadingMoreCollections = false }

        let nextPage = currentCollectionsPage + 1
        do {
            let result = try await catalogClient.fetchCollections(page: nextPage)
            let existing = Set(collections.map(\.id))
            let appended = result.items.filter { !existing.contains($0.id) }
            if !appended.isEmpty {
                self.collections.append(contentsOf: appended)
                self.currentCollectionsPage = nextPage
                PosterImageCache.shared.prefetch(urls: appended.compactMap(\.coverURL))
            }
            self.hasMoreCollections = result.hasMore && !appended.isEmpty
        } catch {
            self.hasMoreCollections = false
        }
    }

    public func openCollection(_ collection: CollectionItem) {
        selectedCollection = collection
        selectedCollectionItems = []
        selectedCollectionSort = .popular
        currentSelectedCollectionPage = 1
        hasMoreSelectedCollectionPages = false
        Task {
            await loadSelectedCollection(reset: true)
        }
    }

    public func closeSelectedCollection() {
        selectedCollection = nil
        selectedCollectionItems = []
        hasMoreSelectedCollectionPages = false
        currentSelectedCollectionPage = 1
    }

    public func setSelectedCollectionSort(_ sort: CatalogSort) {
        guard selectedCollectionSort != sort else { return }
        selectedCollectionSort = sort
        Task {
            await loadSelectedCollection(reset: true)
        }
    }

    public func loadSelectedCollection(reset: Bool = true) async {
        guard let collection = selectedCollection else { return }
        if reset {
            guard !isLoadingSelectedCollection else { return }
            isLoadingSelectedCollection = true
            defer { isLoadingSelectedCollection = false }
            currentSelectedCollectionPage = 1
            do {
                let result = try await catalogClient.fetchCollectionItems(
                    collectionURL: collection.url,
                    page: 1,
                    sort: selectedCollectionSort
                )
                guard selectedCollection?.id == collection.id else { return }
                self.selectedCollectionItems = result.items
                self.hasMoreSelectedCollectionPages = result.hasMore
                PosterImageCache.shared.prefetch(urls: result.items.compactMap(\.posterURL))
                enrichRatingsInBackground(for: result.items)
            } catch let error as CatalogClientError {
                if case .antiBotChallenge(let url) = error {
                    self.antiBotChallengeURL = url
                }
            } catch {}
        } else {
            guard hasMoreSelectedCollectionPages, !isLoadingMoreSelectedCollection, !isLoadingSelectedCollection else { return }
            isLoadingMoreSelectedCollection = true
            defer { isLoadingMoreSelectedCollection = false }
            let nextPage = currentSelectedCollectionPage + 1
            do {
                let result = try await catalogClient.fetchCollectionItems(
                    collectionURL: collection.url,
                    page: nextPage,
                    sort: selectedCollectionSort
                )
                guard selectedCollection?.id == collection.id else { return }
                let existing = Set(selectedCollectionItems.map(\.id))
                let appended = result.items.filter { !existing.contains($0.id) }
                if !appended.isEmpty {
                    self.selectedCollectionItems.append(contentsOf: appended)
                    self.currentSelectedCollectionPage = nextPage
                    PosterImageCache.shared.prefetch(urls: appended.compactMap(\.posterURL))
                    enrichRatingsInBackground(for: appended)
                }
                self.hasMoreSelectedCollectionPages = result.hasMore && !appended.isEmpty
            } catch {
                self.hasMoreSelectedCollectionPages = false
            }
        }
    }

    public func openActiveTrailer() {
        guard let detail = activeDetail, !isLoadingTrailer else { return }
        isLoadingTrailer = true
        player.setPaused(true)
        Task {
            defer { isLoadingTrailer = false }
            do {
                if let url = try await catalogClient.fetchTrailerURL(postId: detail.item.id) {
                    self.activeTrailerTitle = detail.item.title
                    self.activeTrailerURL = url
                    self.showTrailerSheet = true
                } else {
                    self.statusBanner = "Трейлер для «\(detail.item.title)» не найден на зеркале."
                }
            } catch {
                self.statusBanner = "Не удалось загрузить трейлер: \(error.localizedDescription)"
            }
        }
    }

    public func submitSiteRatingVote(score: Int) {
        guard var detail = activeDetail, !isSubmittingRatingVote else { return }
        isSubmittingRatingVote = true
        Task {
            defer { isSubmittingRatingVote = false }
            do {
                let updated = try await catalogClient.voteSiteRating(postId: detail.item.id, score: score)
                userVotedScoresByTitleId[detail.item.id] = score
                persistRecommendationReactions()
                detail.siteRating = updated
                activeDetail = detail
                detailCache[detail.item.id] = detail
            } catch {
                bookmarkActionError = error.localizedDescription
            }
        }
    }

    public func toggleScheduleRowWatched(_ row: ReleasedEpisodeRow, titleId: String) {
        let currentlyWatched = isEpisodeWatched(titleId: titleId, season: row.season, episode: row.episode) || row.isWatchedOnServer
        let nextWatched = !currentlyWatched
        markEpisodeWatched(titleId: titleId, season: row.season, episode: row.episode, watched: nextWatched)

        if var detail = activeDetail, detail.item.id == titleId,
           let idx = detail.releasedEpisodes.firstIndex(where: { $0.id == row.id }) {
            detail.releasedEpisodes[idx].isWatchedOnServer = nextWatched
            activeDetail = detail
            detailCache[titleId] = detail
        }

        if isAuthenticated, let watchId = row.scheduleWatchId, !watchId.isEmpty {
            Task {
                try? await catalogClient.toggleScheduleEpisodeWatched(scheduleWatchId: watchId)
            }
        }
    }

    public func presentKinopoiskAuth(url: URL? = nil) {
        kinopoiskAuthURL = url ?? URL(string: "https://www.kinopoisk.ru/")
        showKinopoiskAuthSheet = true
    }

    public func handleCapturedKinopoiskSession(cookieHeader: String, userAgent: String?, closeSheet: Bool = true) {
        if closeSheet {
            showKinopoiskAuthSheet = false
        }
        KinopoiskWebReviewsService.shared.saveSession(cookieHeader: cookieHeader, userAgent: userAgent)
        isKinopoiskConnected = true
        kinopoiskReviewsNeedsAuth = false
        kinopoiskReviewsError = nil
        kinopoiskReviewsLoadedTitleId = nil
        if let detail = activeDetail, activeReviewSource == .kinopoisk {
            selectReviewSource(.kinopoisk, for: detail, forceReload: true)
        }
    }

    public func logoutKinopoiskSession() async {
        await KinopoiskWebReviewsService.shared.clearSession()
        isKinopoiskConnected = false
        kinopoiskReviews = []
        kinopoiskReviewsLoadedTitleId = nil
        activeReviewSource = .hdrezka
    }

    private func cancelPendingCommentsLoad(resetPagination: Bool = true) {
        commentsLoadTask?.cancel()
        commentsLoadTask = nil
        externalReviewsTask?.cancel()
        externalReviewsTask = nil
        commentsLoadToken = UUID()
        if isLoadingCommentsInitial { isLoadingCommentsInitial = false }
        if isLoadingMoreComments { isLoadingMoreComments = false }
        if isLoadingKinopoiskReviews { isLoadingKinopoiskReviews = false }
        if resetPagination {
            if commentsNextPage != 2 { commentsNextPage = 2 }
            if hasMoreComments { hasMoreComments = false }
            if activeReviewSource != .hdrezka { activeReviewSource = .hdrezka }
            if !kinopoiskReviews.isEmpty { kinopoiskReviews = [] }
            kinopoiskReviewsNeedsAuth = false
            kinopoiskReviewsError = nil
            kinopoiskReviewsLoadedTitleId = nil
        }
    }

    /// Переключает вкладку отзывов (`HDRezka` / `Кинопоиск`) и лениво подгружает рецензии Кинопоиска через сессию Яндекса.
    public func selectReviewSource(_ source: ReviewSourceTab, for detail: MediaDetail, forceReload: Bool = false) {
        activeReviewSource = source
        if source == .hdrezka {
            if detail.reviews.isEmpty && !isLoadingCommentsInitial {
                loadInitialReviewsIfNeeded(for: detail)
            }
            return
        }

        let titleId = detail.item.id
        if !forceReload && kinopoiskReviewsLoadedTitleId == titleId && !kinopoiskReviewsNeedsAuth {
            return
        }

        externalReviewsTask?.cancel()
        isLoadingKinopoiskReviews = true
        kinopoiskReviewsNeedsAuth = false
        kinopoiskReviewsError = nil

        let kpId = detail.kinopoiskId

        externalReviewsTask = Task { [weak self] in
            guard let self else { return }
            defer { self.isLoadingKinopoiskReviews = false }

            guard let filmId = kpId else {
                self.kinopoiskReviews = []
                self.kinopoiskReviewsLoadedTitleId = titleId
                self.kinopoiskReviewsError = "На странице HDRezka не указана ссылка на Кинопоиск для этого тайтла."
                return
            }

            guard self.isKinopoiskConnected else {
                self.kinopoiskReviews = []
                self.kinopoiskReviewsNeedsAuth = true
                self.kinopoiskAuthURL = URL(string: "https://www.kinopoisk.ru/film/\(filmId)/reviews/")
                return
            }

            let webResult = await KinopoiskWebReviewsService.shared.fetchReviews(kpId: filmId, forceReload: forceReload)
            guard !Task.isCancelled else { return }

            switch webResult {
            case .loaded(let list):
                self.kinopoiskReviews = list
                self.kinopoiskReviewsLoadedTitleId = titleId
                self.kinopoiskReviewsNeedsAuth = false
                self.kinopoiskReviewsError = nil
            case .authOrCaptchaRequired(let url):
                self.kinopoiskReviews = []
                self.kinopoiskReviewsNeedsAuth = true
                self.kinopoiskAuthURL = url
            case .unavailable:
                self.kinopoiskReviews = []
                self.kinopoiskReviewsNeedsAuth = false
                self.kinopoiskReviewsError = "Не удалось загрузить рецензии с Кинопоиска."
            }
        }
    }

    // MARK: - Профиль и фильмография актёра / режиссёра с HDRezka

    public func openPersonFilmography(_ person: PersonCredit) {
        personProfileTask?.cancel()
        activePersonCredit = person
        personProfileError = nil

        let cacheKey = person.pageURL.absoluteString
        if let cached = personProfileCache[cacheKey] {
            activePersonProfile = cached
            isLoadingPersonProfile = false
            return
        }

        activePersonProfile = nil
        isLoadingPersonProfile = true
        let targetURL = person.pageURL

        personProfileTask = Task { [weak self] in
            guard let self else { return }
            defer { self.isLoadingPersonProfile = false }
            do {
                let profile = try await self.catalogClient.fetchPersonProfile(personURL: targetURL)
                guard !Task.isCancelled else { return }
                self.personProfileCache[cacheKey] = profile
                self.activePersonProfile = profile
            } catch CatalogClientError.antiBotChallenge(let challengeURL) {
                guard !Task.isCancelled else { return }
                let solved = await self.solveMirrorChallengeSilently(for: challengeURL, force: true)
                guard !Task.isCancelled else { return }
                if solved, let retry = try? await self.catalogClient.fetchPersonProfile(personURL: targetURL) {
                    self.personProfileCache[cacheKey] = retry
                    self.activePersonProfile = retry
                    return
                }
                self.personProfileError = "Зеркало запросило проверку безопасности."
            } catch {
                guard !Task.isCancelled else { return }
                self.personProfileError = error.localizedDescription
            }
        }
    }

    public func closePersonFilmography() {
        personProfileTask?.cancel()
        personProfileTask = nil
        activePersonCredit = nil
        activePersonProfile = nil
        isLoadingPersonProfile = false
        personProfileError = nil
    }

    public func loadInitialReviewsIfNeeded(for detail: MediaDetail) {
        guard detail.reviews.isEmpty else {
            cancelPendingCommentsLoad(resetPagination: false)
            if self.commentsNextPage != 2 { self.commentsNextPage = 2 }
            let nextHasMore = detail.commentsTotalCount > detail.reviews.count
            if self.hasMoreComments != nextHasMore { self.hasMoreComments = nextHasMore }
            return
        }
        let targetId = detail.item.id
        cancelPendingCommentsLoad(resetPagination: true)
        let token = commentsLoadToken
        if !isLoadingCommentsInitial { isLoadingCommentsInitial = true }
        commentsLoadTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.commentsLoadToken == token {
                    self.isLoadingCommentsInitial = false
                }
            }
            // Короткий дебаунс (220 мс): при быстром перелистывании верхних вкладок
            // не занимаем последовательный NetworkRequestGate сетевыми запросами комментариев.
            try? await Task.sleep(nanoseconds: 220_000_000)
            guard !Task.isCancelled, self.commentsLoadToken == token else { return }
            if let page1 = try? await self.catalogClient.fetchCommentsPage(postId: targetId, page: 1) {
                guard !Task.isCancelled, self.commentsLoadToken == token else { return }
                if var current = self.activeDetail, current.item.id == targetId {
                    current.reviews = page1.reviews
                    self.activeDetail = current
                    self.detailCache[targetId] = current
                    self.commentsNextPage = 2
                    self.hasMoreComments = page1.hasMore
                }
            } else if !Task.isCancelled, self.commentsLoadToken == token {
                self.hasMoreComments = false
            }
        }
    }

    public func loadMoreReviewsForActiveTitle() {
        guard let detail = activeDetail, !isLoadingMoreComments else { return }
        let targetId = detail.item.id
        let pageToLoad = commentsNextPage
        cancelPendingCommentsLoad(resetPagination: false)
        let token = commentsLoadToken
        isLoadingMoreComments = true
        commentsLoadTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.commentsLoadToken == token {
                    self.isLoadingMoreComments = false
                }
            }
            if let (more, hasNext) = try? await self.catalogClient.fetchCommentsPage(postId: targetId, page: pageToLoad),
               !Task.isCancelled,
               self.commentsLoadToken == token,
               var current = self.activeDetail, current.item.id == targetId {
                let existingIds = Set(current.reviews.map(\.id))
                let uniqueNew = more.filter { !existingIds.contains($0.id) }
                if !uniqueNew.isEmpty {
                    current.reviews.append(contentsOf: uniqueNew)
                    self.activeDetail = current
                    self.detailCache[current.item.id] = current
                    self.commentsNextPage = pageToLoad + 1
                    self.hasMoreComments = hasNext
                } else {
                    self.hasMoreComments = false
                }
            } else if !Task.isCancelled, self.commentsLoadToken == token {
                self.hasMoreComments = false
            }
        }
    }

    public func toggleLikeOnReview(_ review: TitleReview) {
        guard activeDetail != nil else { return }
        Task {
            do {
                let res = try await catalogClient.toggleCommentLike(commentId: review.id)
                if var current = activeDetail,
                   let idx = current.reviews.firstIndex(where: { $0.id == review.id }) {
                    current.reviews[idx].likesCount = res.likesCount
                    current.reviews[idx].isLiked = res.isLiked
                    activeDetail = current
                    detailCache[current.item.id] = current
                }
            } catch {
                bookmarkActionError = error.localizedDescription
            }
        }
    }

    public func removeServerHistoryEntry(_ entry: ServerWatchHistoryEntry) {
        serverWatchHistory.removeAll { $0.id == entry.id }
        watchHistory = serverWatchHistory.map(\.item)
        let saveId = entry.removeSaveId
        let titleId = entry.item.id
        Task {
            await progressStore.removeProgressForTitle(titleId: titleId)
            await refreshContinueWatching()
            if let saveId, !saveId.isEmpty {
                try? await catalogClient.removeContinueWatchingEntry(saveId: saveId)
            }
        }
    }

    public func removeLocalContinueWatching(_ record: WatchProgressRecord) {
        Task {
            await progressStore.removeProgress(id: record.id)
            await refreshContinueWatching()
        }
    }

    public func presentQuickPreview(for item: MediaItem) {
        quickPreviewItem = item
        quickPreviewInfo = nil
        isLoadingQuickPreview = true
        Task {
            defer { isLoadingQuickPreview = false }
            quickPreviewInfo = try? await catalogClient.fetchQuickInfo(postId: item.id)
        }
    }

    // MARK: - Рекомендации с IMDb («More like this») -> открытие на HDRezka

    public func setRecommendationsSource(_ source: RecommendationsSource) {
        config.ratings.recommendationsSource = source
        try? config.save()
        if let detail = activeDetail {
            loadIMDbRecommendations(for: detail)
        }
    }

    public func loadIMDbRecommendations(for detail: MediaDetail) {
        imdbRecsTask?.cancel()
        imdbRecsTask = nil
        let token = UUID()
        imdbRecsToken = token

        let cacheKey = detail.imdbId ?? "title:\(detail.item.id)"
        if let cached = imdbRecommendationsCache[cacheKey], !cached.isEmpty {
            if imdbRecommendations != cached { imdbRecommendations = cached }
            if imdbVerificationURL != nil { imdbVerificationURL = nil }
            let badge = cached.first?.id.hasPrefix("al-") == true ? "AniList" : "IMDb"
            if activeRecommendationBadge != badge { activeRecommendationBadge = badge }
            if isLoadingIMDbRecommendations { isLoadingIMDbRecommendations = false }
            return
        }
        if !imdbRecommendations.isEmpty { imdbRecommendations = [] }
        if imdbVerificationURL != nil { imdbVerificationURL = nil }
        let targetTitleId = detail.item.id
        let isAnime = detail.item.contentType == .anime
            || detail.item.title.contains("[ТВ")
            || (detail.item.country?.localizedCaseInsensitiveContains("Япония") == true)
        if !isLoadingIMDbRecommendations { isLoadingIMDbRecommendations = true }

        imdbRecsTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.imdbRecsToken == token {
                    self.isLoadingIMDbRecommendations = false
                }
            }

            // Короткий дебаунс (220 мс): при быстром перелистывании вкладок не стартуем лишние запросы IMDb/AniList.
            try? await Task.sleep(nanoseconds: 220_000_000)
            guard !Task.isCancelled, self.imdbRecsToken == token else { return }

            // 1. Определяем imdbId: берём со страницы тайтла или резолвим через публичный API IMDb (0 запросов к HDRezka)
            var resolvedImdbId = detail.imdbId
            if resolvedImdbId == nil || resolvedImdbId?.isEmpty == true {
                resolvedImdbId = await imdbRecommendationsService.resolveIMDbID(
                    title: detail.item.title,
                    originalTitle: detail.item.originalTitle,
                    year: detail.item.year
                )
            }

            // 2. Пробуем IMDb «More like this» (для фильмов, сериалов, мультфильмов и аниме)
            if let imdbId = resolvedImdbId, !imdbId.isEmpty {
                var result = await imdbRecommendationsService.fetchRecommendations(imdbId: imdbId)
                if case .requiresVerification(let challengeURL) = result {
                    let solved = await self.tryAutoRefreshIMDbSession(for: challengeURL)
                    if solved, !Task.isCancelled, self.imdbRecsToken == token {
                        result = await imdbRecommendationsService.fetchRecommendations(imdbId: imdbId)
                    }
                }
                guard !Task.isCancelled, self.imdbRecsToken == token else { return }
                switch result {
                case .loaded(let items) where !items.isEmpty:
                    self.imdbRecommendationsCache[cacheKey] = items
                    self.needsIMDbVerificationForHome = false
                    if self.activeDetail?.item.id == targetTitleId {
                        self.imdbRecommendations = items
                        self.activeRecommendationBadge = "IMDb"
                        self.imdbVerificationURL = nil
                    }
                    return
                case .requiresVerification(let challengeURL):
                    self.needsIMDbVerificationForHome = true
                    if self.activeDetail?.item.id == targetTitleId {
                        self.imdbVerificationURL = challengeURL
                    }
                default:
                    break
                }
            }

            // 3. Для аниме мгновенно дополняем рекомендациями с AniList GraphQL (без WAF и без авторизации)
            if isAnime {
                let aniItems = await imdbRecommendationsService.fetchAniListRecommendations(
                    title: detail.item.title,
                    originalTitle: detail.item.originalTitle
                )
                if !aniItems.isEmpty {
                    self.imdbRecommendationsCache[cacheKey] = aniItems
                    if self.activeDetail?.item.id == targetTitleId {
                        self.imdbRecommendations = aniItems
                        self.activeRecommendationBadge = "AniList"
                    }
                    return
                }
            }
        }
    }

    /// Автоматически проходит AWS WAF JS-проверку IMDb в скрытом `WKWebView` без участия пользователя.
    private func tryAutoRefreshIMDbSession(for challengeURL: URL, force: Bool = false) async -> Bool {
        isAutoRefreshingIMDb = true
        defer { isAutoRefreshingIMDb = false }

        let outcome = await SilentIMDbWAFSolver.shared.solveIfNeeded(targetURL: challengeURL, force: force)
        switch outcome {
        case .solved(let session):
            await imdbRecommendationsService.saveIMDbSession(
                cookieHeader: session.cookieHeader,
                userAgent: session.userAgent
            )
            self.imdbVerificationURL = nil
            self.needsIMDbVerificationForHome = false
            return true
        case .captchaRequired, .failed:
            return false
        }
    }

    public func presentIMDbVerification() {
        let targetURL = imdbVerificationURL ?? URL(string: "https://www.imdb.com/")!
        Task { @MainActor [weak self] in
            guard let self else { return }
            let solved = await self.tryAutoRefreshIMDbSession(for: targetURL, force: true)
            if solved {
                if let detail = self.activeDetail {
                    if let imdbId = detail.imdbId {
                        self.imdbRecommendationsCache.removeValue(forKey: imdbId)
                    }
                    self.imdbRecommendationsCache.removeValue(forKey: "title:\(detail.item.id)")
                    self.loadIMDbRecommendations(for: detail)
                }
                self.refreshPersonalizedRecommendations(force: true)
                self.statusBanner = "Сессия IMDb обновлена автоматически"
            } else {
                // Если IMDb запросил ручную CAPTCHA — открываем встроенное окно (которое само закроется после прохождения)
                self.showIMDbAuthSheet = true
            }
        }
    }

    public func handleCapturedIMDbSession(cookieHeader: String, userAgent: String?, closeSheet: Bool) {
        if closeSheet {
            showIMDbAuthSheet = false
        }
        Task {
            await imdbRecommendationsService.saveIMDbSession(cookieHeader: cookieHeader, userAgent: userAgent)
            self.imdbVerificationURL = nil
            self.needsIMDbVerificationForHome = false
            if let detail = self.activeDetail {
                if let imdbId = detail.imdbId {
                    self.imdbRecommendationsCache.removeValue(forKey: imdbId)
                }
                self.imdbRecommendationsCache.removeValue(forKey: "title:\(detail.item.id)")
                self.loadIMDbRecommendations(for: detail)
            }
            // Сразу пересобираем главную ленту рекомендаций уже с подключённым IMDb
            self.refreshPersonalizedRecommendations(force: true)
        }
    }

    /// Умный рекомендательный движок на основе профиля вкусов, личных оценок (1–10),
    /// свежести истории, консенсуса между якорями/источниками (HDRezka + IMDb/AniList) и ротации показов.
    public func refreshPersonalizedRecommendations(force: Bool = false) {
        if !force && !personalizedRecommendations.isEmpty { return }
        personalizedRecsTask?.cancel()
        lastRecommendationsRefreshedAt = Date()

        var seedInputs: [RecommendationSeedInput] = []
        var seenPoolIds = Set<String>()
        var watchedIds = Set<String>()
        var watchedNormalizedTitles = Set<String>()

        let bookmarkedIds = Set(bookmarks.map(\.id))
        let votesSnapshot = userVotedScoresByTitleId

        for (idx, entry) in serverWatchHistory.enumerated() {
            watchedIds.insert(entry.item.id)
            watchedNormalizedTitles.insert(RecommendationEngine.normalizeTitle(entry.item.title))
            if seenPoolIds.insert(entry.item.id).inserted {
                let sNum = max(1, entry.season ?? 1)
                let eNum = max(1, entry.episode ?? 1)
                // Глубина просмотра (YouTube Watch Depth): 3-й сезон 1-я серия весит как 25 просмотренных серий!
                let epHint = (sNum - 1) * 12 + eNum
                let isDislikedEntry = dismissedRecommendationKeys.contains("id:\(entry.item.id)")
                    || dismissedRecommendationKeys.contains(RecommendationEngine.normalizeTitle(entry.item.title))
                seedInputs.append(RecommendationSeedInput(
                    item: entry.item,
                    historyIndex: idx,
                    userScore: votesSnapshot[entry.item.id],
                    episodesWatchedHint: epHint,
                    isDropped: isDislikedEntry,
                    isPositiveFolder: bookmarkedIds.contains(entry.item.id)
                ))
            }
        }

        for (offset, rec) in continueWatching.enumerated() {
            watchedIds.insert(rec.titleId)
            watchedNormalizedTitles.insert(RecommendationEngine.normalizeTitle(rec.title))
            if seenPoolIds.insert(rec.titleId).inserted {
                let item = MediaItem(
                    id: rec.titleId,
                    title: rec.title,
                    originalTitle: rec.originalTitle,
                    year: nil,
                    country: nil,
                    genres: [],
                    contentType: rec.contentType,
                    posterURL: rec.posterURL,
                    pageURL: rec.pageURL
                )
                let epHint = max(1, (max(1, rec.season) - 1) * 12 + max(1, rec.episode))
                seedInputs.append(RecommendationSeedInput(
                    item: item,
                    historyIndex: offset,
                    userScore: votesSnapshot[rec.titleId],
                    episodesWatchedHint: epHint,
                    isDropped: dismissedRecommendationKeys.contains("id:\(rec.titleId)"),
                    isPositiveFolder: bookmarkedIds.contains(rec.titleId)
                ))
            }
        }

        // Лайкнутые пользователем тайтлы участвуют в отборе якорей с максимальным приоритетом (10/10)
        for likedItem in likedRecommendationSeeds {
            if seenPoolIds.insert(likedItem.id).inserted {
                seedInputs.append(RecommendationSeedInput(
                    item: likedItem,
                    historyIndex: 0,
                    userScore: 10,
                    episodesWatchedHint: 12,
                    isDropped: false,
                    isPositiveFolder: true
                ))
            }
        }

        let chosenSeeds = RecommendationEngine.selectSeeds(from: seedInputs, count: 12)

        // Холодный старт (нет истории просмотров и лайков): собираем 20 карточек из самых просматриваемых + свежих релизов
        if chosenSeeds.isEmpty {
            personalizedSeedTitles = []
            let coldStart = buildColdStartRecommendations(
                popular: catalogItems,
                newest: newestItems,
                dismissedKeys: dismissedRecommendationKeys,
                recentlyShownKeys: Set(recentlyShownRecommendationKeys)
            )
            let visibleTwenty = Array(coldStart.prefix(20))
            let reservePool = Array(coldStart.dropFirst(20))
            withAnimation(.easeOut(duration: 0.25)) {
                self.personalizedRecommendations = visibleTwenty
            }
            self.personalizedRecommendationsReserve = reservePool
            self.recentlyShownRecommendationKeys.append(contentsOf: visibleTwenty.map(\.normalizedKey))
            if self.recentlyShownRecommendationKeys.count > 40 {
                self.recentlyShownRecommendationKeys.removeFirst(self.recentlyShownRecommendationKeys.count - 40)
            }
            self.isLoadingPersonalizedRecommendations = false
            return
        }

        self.personalizedSeedTitles = chosenSeeds.map(\.item.title)
        self.isLoadingPersonalizedRecommendations = true

        let cachedDetailsSnapshot = self.detailCache
        let diskCacheSnapshot = self.recSeedsDiskCache.isEmpty ? Self.loadRecSeedsDiskCache() : self.recSeedsDiskCache
        if self.recSeedsDiskCache.isEmpty && !diskCacheSnapshot.isEmpty {
            self.recSeedsDiskCache = diskCacheSnapshot
        }
        let imdbService = self.imdbRecommendationsService
        let dismissedSnapshot = self.dismissedRecommendationKeys
        let likedKeysSnapshot = self.likedRecommendationKeys
        let dislikedGenresSnapshot = self.dislikedGenreCounts
        let recentlyShownSnapshot = Set(self.recentlyShownRecommendationKeys)
        let discoveryPoolSnapshot = self.catalogItems + self.newestItems
        let historySnapshot = seedInputs

        personalizedRecsTask = Task { [weak self] in
            defer {
                Task { @MainActor [weak self] in
                    self?.isLoadingPersonalizedRecommendations = false
                }
            }

            var collected: [RecommendationCandidateInput] = []
            var updatedDiskCache = diskCacheSnapshot
            let ttlSeconds: TimeInterval = 14 * 24 * 3600
            var imdbNeedsVerificationURL: URL? = nil
            var imdbLoadedAny = false
            var didAttemptSilentIMDbSolve = false

            // Рекомендательная система работает полностью на IMDb + AniList (0 запросов к HDRezka!):
            // 1) IMDb («More like this» + публичный поиск imdbId на v3.sg.media-imdb.com),
            // 2) AniList GraphQL для аниме.
            for seed in chosenSeeds {
                if Task.isCancelled { return }

                let now = Date()
                let isAnimeSeed = seed.item.contentType == .anime
                    || seed.item.title.contains("[ТВ")
                    || seed.item.genres.contains(where: { $0.localizedCaseInsensitiveContains("аниме") })
                    || (seed.item.country?.localizedCaseInsensitiveContains("Япония") == true)

                let cachedDetail = cachedDetailsSnapshot[seed.item.id]
                let diskEntry = updatedDiskCache[seed.item.id]
                let isDiskFresh = diskEntry.map { now.timeIntervalSince($0.cachedAt) < ttlSeconds } ?? false

                var imdbRecs: [IMDbRecommendation] = isDiskFresh ? (diskEntry?.imdbRecs ?? []) : []
                var aniListRecs: [IMDbRecommendation] = isDiskFresh ? (diskEntry?.aniListRecs ?? []) : []
                var resolvedImdbId: String? = cachedDetail?.imdbId ?? diskEntry?.imdbId
                let resolvedGenres = cachedDetail?.item.genres ?? seed.item.genres
                let resolvedType = cachedDetail?.item.contentType ?? seed.item.contentType

                // 1. IMDb (для всех типов: фильмы, сериалы, мультфильмы и аниме) — 0 запросов к HDRezka!
                if imdbRecs.isEmpty && imdbNeedsVerificationURL == nil {
                    if resolvedImdbId == nil || resolvedImdbId?.isEmpty == true {
                        resolvedImdbId = await imdbService.resolveIMDbID(
                            title: seed.item.title,
                            originalTitle: cachedDetail?.item.originalTitle ?? seed.item.originalTitle,
                            year: cachedDetail?.item.year ?? seed.item.year
                        )
                    }
                    if let imdbId = resolvedImdbId, !imdbId.isEmpty {
                        var fetchResult = await imdbService.fetchRecommendations(imdbId: imdbId)
                        if case .requiresVerification(let challengeURL) = fetchResult, !didAttemptSilentIMDbSolve {
                            didAttemptSilentIMDbSolve = true
                            let solved = await self?.tryAutoRefreshIMDbSession(for: challengeURL) ?? false
                            if solved && !Task.isCancelled {
                                fetchResult = await imdbService.fetchRecommendations(imdbId: imdbId)
                            }
                        }
                        switch fetchResult {
                        case .loaded(let items) where !items.isEmpty:
                            imdbRecs = items
                            imdbLoadedAny = true
                        case .requiresVerification(let challengeURL):
                            // Если даже авто-обновление не помогло (например, ручная CAPTCHA) — показываем кнопку «Подключить IMDb»
                            imdbNeedsVerificationURL = challengeURL
                        default:
                            break
                        }
                    }
                } else if !imdbRecs.isEmpty {
                    imdbLoadedAny = true
                }

                // 2. AniList GraphQL — независимый публичный API для аниме (0 запросов к HDRezka)
                if aniListRecs.isEmpty && isAnimeSeed {
                    let ani = await imdbService.fetchAniListRecommendations(
                        title: seed.item.title,
                        originalTitle: cachedDetail?.item.originalTitle ?? seed.item.originalTitle
                    )
                    if !ani.isEmpty {
                        aniListRecs = ani
                    }
                }

                if !imdbRecs.isEmpty || !aniListRecs.isEmpty || resolvedImdbId != nil {
                    updatedDiskCache[seed.item.id] = CachedSeedRecommendations(
                        imdbId: resolvedImdbId,
                        imdbRecs: imdbRecs,
                        aniListRecs: aniListRecs,
                        cachedAt: now
                    )
                }

                for rec in imdbRecs {
                    let ratingStr = rec.rating.map { String(format: "★ %.1f", $0) }
                    collected.append(RecommendationCandidateInput(
                        id: "imdb-\(rec.id)",
                        rezkaId: nil,
                        title: rec.title,
                        year: rec.year,
                        posterURL: rec.posterURL,
                        ratingValue: rec.rating,
                        ratingText: ratingStr,
                        genres: rec.genres.isEmpty ? resolvedGenres : rec.genres,
                        tags: rec.tags,
                        voteCount: rec.voteCount,
                        recommendationVotes: rec.recommendationVotes,
                        contentType: rec.contentTypeHint ?? (isAnimeSeed ? .anime : resolvedType),
                        seedId: seed.item.id,
                        seedTitle: seed.item.title,
                        seedUserScore: seed.userScore,
                        seedWeight: seed.weight,
                        sourceBadge: "IMDb",
                        rezkaItem: nil,
                        imdbItem: rec
                    ))
                }

                for rec in aniListRecs {
                    let ratingStr = rec.rating.map { String(format: "★ %.1f", $0) }
                    collected.append(RecommendationCandidateInput(
                        id: "al-\(rec.id)",
                        rezkaId: nil,
                        title: rec.title,
                        year: rec.year,
                        posterURL: rec.posterURL,
                        ratingValue: rec.rating,
                        ratingText: ratingStr,
                        genres: rec.genres.isEmpty ? resolvedGenres : rec.genres,
                        tags: rec.tags,
                        voteCount: rec.voteCount,
                        recommendationVotes: rec.recommendationVotes,
                        contentType: .anime,
                        seedId: seed.item.id,
                        seedTitle: seed.item.title,
                        seedUserScore: seed.userScore,
                        seedWeight: seed.weight,
                        sourceBadge: "AniList",
                        rezkaItem: nil,
                        imdbItem: rec
                    ))
                }
            }

            // 3. YouTube-style Taste Profile Discovery (1 лёгкий запрос AniList по любимым жанрам пользователя, 0 запросов к HDRezka)
            if !Task.isCancelled {
                let tasteProfile = RecommendationEngine.buildTasteProfile(
                    from: historySnapshot,
                    dislikedGenreCounts: dislikedGenresSnapshot
                )
                let animeShare = tasteProfile.contentTypeShare[.anime] ?? 0
                let topGenres = tasteProfile.topPreferredGenres(limit: 3)
                if animeShare >= 0.25, !topGenres.isEmpty {
                    let dislikedList = dislikedGenresSnapshot.filter { $0.value >= 2 }.map(\.key)
                    let discoveryHits = await imdbService.fetchAniListTasteDiscovery(
                        preferredRussianGenres: topGenres,
                        excludedRussianGenres: dislikedList,
                        minScore: 76
                    )
                    for rec in discoveryHits {
                        let ratingStr = rec.rating.map { String(format: "★ %.1f", $0) }
                        collected.append(RecommendationCandidateInput(
                            id: "al-taste-\(rec.id)",
                            rezkaId: nil,
                            title: rec.title,
                            year: rec.year,
                            posterURL: rec.posterURL,
                            ratingValue: rec.rating,
                            ratingText: ratingStr,
                            genres: rec.genres,
                            tags: rec.tags,
                            voteCount: rec.voteCount,
                            recommendationVotes: rec.recommendationVotes,
                            contentType: .anime,
                            seedId: "taste-discovery",
                            seedTitle: "Ваш профиль вкусов",
                            seedUserScore: nil,
                            seedWeight: 1.0,
                            sourceBadge: "AniList",
                            rezkaItem: nil,
                            imdbItem: rec
                        ))
                    }
                }
            }

            Self.saveRecSeedsDiskCache(updatedDiskCache)

            guard !Task.isCancelled else { return }

            // 4. Нейросетевой семантический скоринг (встроенная EmbeddingGemma 2 на Metal GPU)
            var semanticSignals: [String: SemanticMatchSignal] = [:]
            let useSemantic = await MainActor.run { [weak self] () -> Bool in
                guard let self else { return false }
                return self.semanticEmbeddings.isModelDownloaded
            }
            if useSemantic && !collected.isEmpty && !historySnapshot.isEmpty {
                var itemsToEmbed: [(key: String, text: String)] = []
                var seedMeta: [(key: String, title: String, weight: Double, isNegative: Bool)] = []
                var seenKeys = Set<String>()

                // Берём до 65 наиболее показательных записей истории (свежие + высокооценённые + дизлайки/брошенные)
                for input in historySnapshot.prefix(65) {
                    let seedKey = "seed:\(RecommendationEngine.normalizeTitle(input.item.title))"
                    guard seenKeys.insert(seedKey).inserted else { continue }
                    let isNeg = input.isDropped || (input.userScore.map { $0 <= 4 } ?? false)
                    let recency = exp(-Double(min(input.historyIndex, 100)) / 36.0)
                    let scoreW: Double = {
                        guard let s = input.userScore else { return 1.0 }
                        switch s {
                        case 9...10: return 2.4
                        case 8: return 1.8
                        case 7: return 1.3
                        case 5...6: return 0.65
                        default: return 1.0
                        }
                    }()
                    let depthW = input.episodesWatchedHint >= 5 ? 1.5 : (input.episodesWatchedHint >= 2 ? 1.2 : 0.85)
                    let w = (0.45 + 0.55 * recency) * scoreW * depthW * (input.isPositiveFolder ? 1.35 : 1.0)
                    let text = RecommendationEngine.buildSemanticText(
                        title: input.item.title,
                        originalTitle: input.item.originalTitle,
                        year: input.item.year,
                        contentType: input.item.contentType,
                        genres: input.item.genres,
                        tags: [],
                        description: input.item.country.map { "Страна: \($0)" }
                    )
                    if !text.isEmpty {
                        itemsToEmbed.append((seedKey, text))
                        seedMeta.append((seedKey, input.item.title, w, isNeg))
                    }
                }

                // Уникальные кандидаты для векторизации
                var candidateKeys: [String] = []
                for c in collected {
                    let norm = RecommendationEngine.normalizeTitle(c.title)
                    guard !norm.isEmpty else { continue }
                    let candKey = "cand:\(norm)"
                    guard seenKeys.insert(candKey).inserted else { continue }
                    let text = RecommendationEngine.buildSemanticText(
                        title: c.title,
                        originalTitle: c.imdbItem?.originalTitle ?? c.rezkaItem?.originalTitle,
                        year: c.year,
                        contentType: c.contentType,
                        genres: c.genres,
                        tags: c.tags,
                        description: c.rezkaItem?.country.map { "Страна: \($0)" }
                    )
                    if !text.isEmpty {
                        itemsToEmbed.append((candKey, text))
                        candidateKeys.append(norm)
                    }
                }

                if !itemsToEmbed.isEmpty, let embeddingService = await MainActor.run(body: { [weak self] in self?.semanticEmbeddings }) {
                    let vectors = await embeddingService.embedTexts(itemsToEmbed)
                    if !Task.isCancelled && !vectors.isEmpty {
                        let seedVectors: [SemanticSeedVector] = seedMeta.compactMap { meta in
                            guard let vec = vectors[meta.key] else { return nil }
                            return SemanticSeedVector(
                                title: meta.title,
                                weight: meta.weight,
                                isNegative: meta.isNegative,
                                vector: vec
                            )
                        }
                        var candVectors: [String: [Float]] = [:]
                        candVectors.reserveCapacity(candidateKeys.count)
                        for norm in candidateKeys {
                            if let vec = vectors["cand:\(norm)"] {
                                candVectors[norm] = vec
                            }
                        }
                        semanticSignals = RecommendationEngine.computeSemanticSignals(
                            candidateVectors: candVectors,
                            seedVectors: seedVectors
                        )
                    }
                }
            }

            guard !Task.isCancelled else { return }

            let rankedBatch = RecommendationEngine.rankCandidates(
                candidates: collected,
                historyInputs: historySnapshot,
                watchedIds: watchedIds,
                watchedNormalizedTitles: watchedNormalizedTitles,
                dismissedKeys: dismissedSnapshot,
                likedKeys: likedKeysSnapshot,
                dislikedGenreCounts: dislikedGenresSnapshot,
                recentlyShownKeys: recentlyShownSnapshot,
                discoveryPool: discoveryPoolSnapshot,
                discoveryProbabilityPerSlot: 1.0 / 50.0,
                targetCount: 50,
                semanticSignals: semanticSignals
            )

            let visibleTwenty = Array(rankedBatch.prefix(20))
            let reservePool = Array(rankedBatch.dropFirst(20))

            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled else { return }
                self.recSeedsDiskCache = updatedDiskCache
                if let challengeURL = imdbNeedsVerificationURL {
                    if self.imdbVerificationURL == nil {
                        self.imdbVerificationURL = challengeURL
                    }
                    self.needsIMDbVerificationForHome = true
                } else if imdbLoadedAny {
                    self.needsIMDbVerificationForHome = false
                }
                if !visibleTwenty.isEmpty {
                    self.personalizedRecommendations = visibleTwenty
                    self.personalizedRecommendationsReserve = reservePool
                    PosterImageCache.shared.prefetch(urls: visibleTwenty.compactMap(\.posterURL))
                    let newKeys = visibleTwenty.map(\.normalizedKey)
                    self.recentlyShownRecommendationKeys.append(contentsOf: newKeys)
                    if self.recentlyShownRecommendationKeys.count > 40 {
                        self.recentlyShownRecommendationKeys.removeFirst(self.recentlyShownRecommendationKeys.count - 40)
                    }
                } else if self.personalizedRecommendations.isEmpty {
                    let fallback = self.buildColdStartRecommendations(
                        popular: self.catalogItems,
                        newest: self.newestItems,
                        dismissedKeys: self.dismissedRecommendationKeys,
                        recentlyShownKeys: Set(self.recentlyShownRecommendationKeys)
                    )
                    self.personalizedRecommendations = Array(fallback.prefix(20))
                    self.personalizedRecommendationsReserve = Array(fallback.dropFirst(20))
                }
            }
        }
    }

    private func buildColdStartRecommendations(
        popular: [MediaItem],
        newest: [MediaItem],
        dismissedKeys: Set<String>,
        recentlyShownKeys: Set<String>
    ) -> [RankedRecommendation] {
        var combined: [(item: MediaItem, badge: String, reason: String, baseScore: Double)] = []
        var seenIds = Set<String>()
        var seenNorms = Set<String>()

        func appendPool(_ list: [MediaItem], badge: String, reason: String, boost: Double) {
            for (idx, item) in list.enumerated() {
                guard seenIds.insert(item.id).inserted else { continue }
                let norm = RecommendationEngine.normalizeTitle(item.title)
                guard !norm.isEmpty,
                      seenNorms.insert(norm).inserted,
                      !dismissedKeys.contains(norm),
                      !dismissedKeys.contains("id:\(item.id)") else { continue }
                var score = boost - Double(idx) * 0.08 + Double.random(in: 0...0.6)
                if recentlyShownKeys.contains(norm) {
                    score -= 2.5
                }
                combined.append((item, badge, reason, score))
            }
        }

        appendPool(popular, badge: "Популярное", reason: "Популярно сейчас", boost: 3.0)
        appendPool(newest, badge: "Новинка", reason: "Свежий релиз", boost: 2.8)

        combined.sort { $0.baseScore > $1.baseScore }

        return combined.prefix(40).map { entry in
            let ratingStr: String? = {
                if let kp = entry.item.embeddedRatings?.kinopoisk?.formattedValue { return "КП \(kp)" }
                if let imdb = entry.item.embeddedRatings?.imdb?.formattedValue { return "IMDb \(imdb)" }
                return nil
            }()
            return RankedRecommendation(
                id: "cold-\(entry.item.id)",
                normalizedKey: RecommendationEngine.normalizeTitle(entry.item.title),
                title: entry.item.title,
                year: entry.item.year,
                posterURL: entry.item.posterURL,
                ratingText: ratingStr,
                reasonText: entry.reason,
                sourceBadge: entry.badge,
                score: entry.baseScore,
                matchCount: 0,
                rezkaItem: entry.item,
                imdbItem: nil
            )
        }
    }

    public func openPersonalizedRecommendation(_ rec: RankedRecommendation, activate: Bool = true) {
        if let rezkaItem = rec.rezkaItem {
            openInTab(rezkaItem, activate: activate)
        } else if let imdbItem = rec.imdbItem {
            openIMDbRecommendation(imdbItem, activate: activate)
        }
    }

    private func addTitleKeys(title: String, year: Int?, into keys: inout Set<String>) {
        let parts = title.components(separatedBy: CharacterSet(charactersIn: "/|"))
        for raw in parts {
            let norm = RecommendationEngine.normalizeTitle(raw)
            if !norm.isEmpty {
                keys.insert(norm)
            }
            // Поддержка составных названий (например, «Mushoku Tensei: Jobless Reincarnation» vs «Mushoku Tensei: Isekai Ittara Honki Dasu»)
            if let colonRange = raw.range(of: ":") {
                let prefixNorm = RecommendationEngine.normalizeTitle(String(raw[..<colonRange.lowerBound]))
                if prefixNorm.count >= 5 {
                    if let year {
                        keys.insert("root:\(prefixNorm)|\(year)")
                    } else {
                        keys.insert("root:\(prefixNorm)")
                    }
                }
            }
            if let year, norm.count >= 4 {
                keys.insert("root:\(norm)|\(year)")
            }
        }
    }

    /// Единый кэшируемый набор ключей тайтла (ID HDRezka + русское название + все оригинальные названия через `/` и `|` + кэшированный `originalTitle` из `detailCache`):
    /// O(1) при повторных проверках во время 120 Гц скролла ленты (0 лишних regex/нормализаций на MainActor).
    private func allReactionKeys(for item: MediaItem) -> Set<String> {
        let resolvedOriginal = item.originalTitle ?? detailCache[item.id]?.item.originalTitle
        let cacheKey = "\(item.id)|\(item.title)|\(resolvedOriginal ?? "")|\(item.year ?? 0)"
        if let cached = reactionKeysCache[cacheKey] {
            return cached
        }
        var keys: Set<String> = ["id:\(item.id)"]
        addTitleKeys(title: item.title, year: item.year, into: &keys)
        if let orig = resolvedOriginal, !orig.isEmpty {
            addTitleKeys(title: orig, year: item.year, into: &keys)
        }
        if reactionKeysCache.count > 2500 {
            reactionKeysCache.removeAll(keepingCapacity: true)
        }
        reactionKeysCache[cacheKey] = keys
        return keys
    }

    private func allReactionKeys(for entry: StoredReactionTitle) -> Set<String> {
        var keys: Set<String> = []
        if !entry.normalizedKey.isEmpty { keys.insert(entry.normalizedKey) }
        addTitleKeys(title: entry.title, year: entry.year, into: &keys)
        if let ri = entry.rezkaItem {
            keys.formUnion(allReactionKeys(for: ri))
        }
        if let ii = entry.imdbItem {
            addTitleKeys(title: ii.title, year: ii.year ?? entry.year, into: &keys)
            if let orig = ii.originalTitle, !orig.isEmpty {
                addTitleKeys(title: orig, year: ii.year ?? entry.year, into: &keys)
            }
            if !ii.id.isEmpty {
                keys.insert("imdb:\(ii.id.lowercased())")
            }
        }
        return keys
    }

    private func allReactionKeys(for rec: RankedRecommendation) -> Set<String> {
        var keys: Set<String> = []
        if !rec.normalizedKey.isEmpty { keys.insert(rec.normalizedKey) }
        addTitleKeys(title: rec.title, year: rec.year, into: &keys)
        if let ri = rec.rezkaItem {
            keys.formUnion(allReactionKeys(for: ri))
        }
        if let ii = rec.imdbItem {
            addTitleKeys(title: ii.title, year: ii.year ?? rec.year, into: &keys)
            if let orig = ii.originalTitle, !orig.isEmpty {
                addTitleKeys(title: orig, year: ii.year ?? rec.year, into: &keys)
            }
            if !ii.id.isEmpty {
                keys.insert("imdb:\(ii.id.lowercased())")
            }
        }
        return keys
    }

    private func storedEntry(_ entry: StoredReactionTitle, matches keys: Set<String>) -> Bool {
        !allReactionKeys(for: entry).isDisjoint(with: keys)
    }

    /// Сливает дубликаты в списках лайков/дизлайков (если один и тот же тайтл был сохранён и под английским именем из IMDb/AniList, и под русским с HDRezka).
    private func deduplicateStoredReactions(persistIfChanged: Bool) {
        func dedupe(_ list: [StoredReactionTitle]) -> [StoredReactionTitle] {
            var result: [StoredReactionTitle] = []
            for entry in list {
                let entryKeys = allReactionKeys(for: entry)
                if let existingIdx = result.firstIndex(where: { storedEntry($0, matches: entryKeys) }) {
                    let existing = result[existingIdx]
                    let mergedRezka = existing.rezkaItem ?? entry.rezkaItem
                    let mergedImdb = existing.imdbItem ?? entry.imdbItem
                    let preferred = (existing.rezkaItem != nil) ? existing : entry
                    result[existingIdx] = StoredReactionTitle(
                        id: mergedRezka.map { "rezka-\($0.id)" } ?? preferred.id,
                        normalizedKey: preferred.normalizedKey,
                        title: mergedRezka?.title ?? preferred.title,
                        year: mergedRezka?.year ?? preferred.year ?? existing.year ?? entry.year,
                        posterURL: mergedRezka?.posterURL ?? preferred.posterURL ?? existing.posterURL ?? entry.posterURL,
                        genres: preferred.genres.isEmpty ? (existing.genres.isEmpty ? entry.genres : existing.genres) : preferred.genres,
                        rezkaItem: mergedRezka,
                        imdbItem: mergedImdb,
                        updatedAt: max(existing.updatedAt, entry.updatedAt)
                    )
                } else {
                    result.append(entry)
                }
            }
            return result
        }

        let oldLikedCount = likedReactionTitles.count
        let oldDislikedCount = dislikedReactionTitles.count
        let newLiked = dedupe(likedReactionTitles)
        let newDisliked = dedupe(dislikedReactionTitles)
        var changed = (newLiked.count != oldLikedCount || newDisliked.count != oldDislikedCount)

        likedReactionTitles = newLiked
        dislikedReactionTitles = newDisliked

        for entry in likedReactionTitles {
            let ks = allReactionKeys(for: entry)
            if !ks.isSubset(of: likedRecommendationKeys) {
                likedRecommendationKeys.formUnion(ks)
                changed = true
            }
        }
        for entry in dislikedReactionTitles {
            let ks = allReactionKeys(for: entry)
            if !ks.isSubset(of: dismissedRecommendationKeys) {
                dismissedRecommendationKeys.formUnion(ks)
                changed = true
            }
        }
        if changed && persistIfChanged {
            persistRecommendationReactions()
        }
    }

    /// Локальная дедупликация реакций без фонового обхода поиска HDRezka (соблюдаем правила сервиса: никаких пакетных автозапросов).
    public func reconcileUnlinkedReactionsInBackground() {
        deduplicateStoredReactions(persistIfChanged: true)
    }

    /// Бережная одиночная связка ровно той IMDb/AniList-карточки, по которой пользователь только что нажал 👍/👎:
    /// максимум 2 поисковых запроса с вежливой паузой, без циклов и пакетного обхода.
    private func reconcileSingleIMDbReaction(_ imdb: IMDbRecommendation?) {
        guard isAuthenticated, let imdb else { return }
        let queries = Self.buildHDRezkaSearchQueries(for: imdb)
        guard !queries.isEmpty else { return }
        let preferAnime = imdb.id.hasPrefix("al-")

        Task { [weak self] in
            guard let self else { return }
            var matchedItem: MediaItem? = nil
            for (idx, q) in queries.prefix(2).enumerated() {
                if idx > 0 {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                }
                if let results = try? await self.catalogClient.search(query: q, page: 1), !results.isEmpty {
                    if let best = Self.pickBestHDRezkaMatch(for: imdb, from: results, preferAnime: preferAnime) {
                        matchedItem = best
                        break
                    }
                }
            }
            if let matchedItem {
                self.linkIMDbTitleToRezkaItem(recTitle: imdb.title, imdbItem: imdb, rezkaItem: matchedItem)
            }
        }
    }

    /// Связывает сохранённую реакцию рекомендации (IMDb/AniList) с найденным тайтлом HDRezka,
    /// обновляет ключи/сиды рекомендаций и отправляет оценку (10/10 или 1/10) на сайт HDRezka.
    private func linkIMDbTitleToRezkaItem(
        recTitle: String,
        imdbItem: IMDbRecommendation? = nil,
        rezkaItem: MediaItem
    ) {
        var mergedKeys = allReactionKeys(for: rezkaItem)
        addTitleKeys(title: recTitle, year: imdbItem?.year ?? rezkaItem.year, into: &mergedKeys)
        if let orig = imdbItem?.originalTitle, !orig.isEmpty {
            addTitleKeys(title: orig, year: imdbItem?.year ?? rezkaItem.year, into: &mergedKeys)
        }
        if let imdbId = imdbItem?.id, !imdbId.isEmpty {
            mergedKeys.insert("imdb:\(imdbId.lowercased())")
        }
        guard !mergedKeys.isEmpty else { return }
        var changed = false

        if !likedRecommendationKeys.isDisjoint(with: mergedKeys) {
            likedRecommendationKeys.formUnion(mergedKeys)
            if let idx = likedReactionTitles.firstIndex(where: { storedEntry($0, matches: mergedKeys) }) {
                let old = likedReactionTitles[idx]
                if old.rezkaItem == nil {
                    likedReactionTitles[idx] = StoredReactionTitle(
                        id: "rezka-\(rezkaItem.id)",
                        normalizedKey: RecommendationEngine.normalizeTitle(rezkaItem.title),
                        title: rezkaItem.title,
                        year: rezkaItem.year ?? old.year,
                        posterURL: rezkaItem.posterURL ?? old.posterURL,
                        genres: rezkaItem.genres.isEmpty ? old.genres : rezkaItem.genres,
                        rezkaItem: rezkaItem,
                        imdbItem: old.imdbItem ?? imdbItem,
                        updatedAt: old.updatedAt
                    )
                }
            }
            if !likedRecommendationSeeds.contains(where: { $0.id == rezkaItem.id }) {
                likedRecommendationSeeds.insert(rezkaItem, at: 0)
                if likedRecommendationSeeds.count > 40 {
                    likedRecommendationSeeds = Array(likedRecommendationSeeds.prefix(40))
                }
            }
            syncSiteRatingForReaction(postId: rezkaItem.id, score: 10)
            changed = true
        }
        if !dismissedRecommendationKeys.isDisjoint(with: mergedKeys) {
            dismissedRecommendationKeys.formUnion(mergedKeys)
            if let idx = dislikedReactionTitles.firstIndex(where: { storedEntry($0, matches: mergedKeys) }) {
                let old = dislikedReactionTitles[idx]
                if old.rezkaItem == nil {
                    dislikedReactionTitles[idx] = StoredReactionTitle(
                        id: "rezka-\(rezkaItem.id)",
                        normalizedKey: RecommendationEngine.normalizeTitle(rezkaItem.title),
                        title: rezkaItem.title,
                        year: rezkaItem.year ?? old.year,
                        posterURL: rezkaItem.posterURL ?? old.posterURL,
                        genres: rezkaItem.genres.isEmpty ? old.genres : rezkaItem.genres,
                        rezkaItem: rezkaItem,
                        imdbItem: old.imdbItem ?? imdbItem,
                        updatedAt: old.updatedAt
                    )
                }
            }
            for g in rezkaItem.genres {
                let key = g.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
                if !key.isEmpty {
                    dislikedGenreCounts[key, default: 0] += 1
                }
            }
            syncSiteRatingForReaction(postId: rezkaItem.id, score: 1)
            changed = true
        }
        if changed {
            deduplicateStoredReactions(persistIfChanged: false)
            persistRecommendationReactions()
            titleReactionsVersion += 1
        }
    }

    public func isTitleLiked(_ item: MediaItem) -> Bool {
        guard !likedRecommendationKeys.isEmpty else { return false }
        if likedRecommendationKeys.contains("id:\(item.id)") { return true }
        return !likedRecommendationKeys.isDisjoint(with: allReactionKeys(for: item))
    }

    public func isTitleDisliked(_ item: MediaItem) -> Bool {
        guard !dismissedRecommendationKeys.isEmpty else { return false }
        if dismissedRecommendationKeys.contains("id:\(item.id)") { return true }
        return !dismissedRecommendationKeys.isDisjoint(with: allReactionKeys(for: item))
    }

    /// Синхронизирует реакцию 👍 (10/10) или 👎 (1/10) с рейтингом тайтла на сайте HDRezka.
    /// На HDRezka за один тайтл можно проголосовать 1 раз — повторный запрос не отправляется.
    private func syncSiteRatingForReaction(postId: String, score: Int) {
        guard isAuthenticated, !postId.isEmpty else { return }
        guard userVotedScoresByTitleId[postId] == nil else { return }
        userVotedScoresByTitleId[postId] = score
        persistRecommendationReactions()
        Task {
            do {
                let updated = try await catalogClient.voteSiteRating(postId: postId, score: score)
                if var current = self.activeDetail, current.item.id == postId {
                    current.siteRating = updated
                    self.activeDetail = current
                }
                if var cached = self.detailCache[postId] {
                    cached.siteRating = updated
                    self.detailCache[postId] = cached
                }
            } catch CatalogClientError.siteMessage {
                // Если пользователь уже голосовал ранее с браузера — оставляем отметку, чтобы не повторять запрос.
            } catch {
                // При временной сетевой ошибке снимаем локальную отметку, чтобы можно было повторить синхронизацию.
                self.userVotedScoresByTitleId.removeValue(forKey: postId)
                self.persistRecommendationReactions()
            }
        }
    }

    public func toggleLikeForTitle(_ item: MediaItem) {
        let keys = allReactionKeys(for: item)
        if isTitleLiked(item) {
            let matchedEntries = likedReactionTitles.filter { storedEntry($0, matches: keys) }
            let allKeysToRemove = matchedEntries.reduce(keys) { $0.union(allReactionKeys(for: $1)) }
            likedRecommendationKeys.subtract(allKeysToRemove)
            likedRecommendationSeeds.removeAll { $0.id == item.id }
            likedReactionTitles.removeAll { storedEntry($0, matches: allKeysToRemove) }
        } else {
            let matchedDisliked = dislikedReactionTitles.filter { storedEntry($0, matches: keys) }
            let mergedKeys = matchedDisliked.reduce(keys) { $0.union(allReactionKeys(for: $1)) }
            let preservedImdb = matchedDisliked.compactMap(\.imdbItem).first
            likedRecommendationKeys.formUnion(mergedKeys)
            if !likedRecommendationSeeds.contains(where: { $0.id == item.id }) {
                likedRecommendationSeeds.insert(item, at: 0)
                if likedRecommendationSeeds.count > 40 {
                    likedRecommendationSeeds = Array(likedRecommendationSeeds.prefix(40))
                }
            }
            likedReactionTitles.removeAll { storedEntry($0, matches: mergedKeys) }
            var newEntry = StoredReactionTitle.from(mediaItem: item)
            if let preservedImdb {
                newEntry = StoredReactionTitle(
                    id: newEntry.id, normalizedKey: newEntry.normalizedKey, title: newEntry.title,
                    year: newEntry.year, posterURL: newEntry.posterURL, genres: newEntry.genres,
                    rezkaItem: item, imdbItem: preservedImdb, updatedAt: Date()
                )
            }
            likedReactionTitles.insert(newEntry, at: 0)
            // Взаимоисключающе с дизлайком
            dismissedRecommendationKeys.subtract(mergedKeys)
            dislikedReactionTitles.removeAll { storedEntry($0, matches: mergedKeys) }
            syncSiteRatingForReaction(postId: item.id, score: 10)
        }
        persistRecommendationReactions()
        titleReactionsVersion += 1
    }

    public func toggleDislikeForTitle(_ item: MediaItem) {
        let keys = allReactionKeys(for: item)
        if isTitleDisliked(item) {
            let matchedEntries = dislikedReactionTitles.filter { storedEntry($0, matches: keys) }
            let allKeysToRemove = matchedEntries.reduce(keys) { $0.union(allReactionKeys(for: $1)) }
            dismissedRecommendationKeys.subtract(allKeysToRemove)
            dislikedReactionTitles.removeAll { storedEntry($0, matches: allKeysToRemove) }
        } else {
            let matchedLiked = likedReactionTitles.filter { storedEntry($0, matches: keys) }
            let mergedKeys = matchedLiked.reduce(keys) { $0.union(allReactionKeys(for: $1)) }
            let preservedImdb = matchedLiked.compactMap(\.imdbItem).first
            dismissedRecommendationKeys.formUnion(mergedKeys)
            dislikedReactionTitles.removeAll { storedEntry($0, matches: mergedKeys) }
            var newEntry = StoredReactionTitle.from(mediaItem: item)
            if let preservedImdb {
                newEntry = StoredReactionTitle(
                    id: newEntry.id, normalizedKey: newEntry.normalizedKey, title: newEntry.title,
                    year: newEntry.year, posterURL: newEntry.posterURL, genres: newEntry.genres,
                    rezkaItem: item, imdbItem: preservedImdb, updatedAt: Date()
                )
            }
            dislikedReactionTitles.insert(newEntry, at: 0)
            for g in item.genres {
                let key = g.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
                if !key.isEmpty {
                    dislikedGenreCounts[key, default: 0] += 1
                }
            }
            // Взаимоисключающе с лайком
            likedRecommendationKeys.subtract(mergedKeys)
            likedRecommendationSeeds.removeAll { $0.id == item.id }
            likedReactionTitles.removeAll { storedEntry($0, matches: mergedKeys) }
            if let existing = personalizedRecommendations.first(where: { !allReactionKeys(for: $0).isDisjoint(with: mergedKeys) }) {
                replacePersonalizedRecommendation(removing: existing)
            }
            syncSiteRatingForReaction(postId: item.id, score: 1)
        }
        persistRecommendationReactions()
        titleReactionsVersion += 1
    }

    public func openStoredReactionTitle(_ entry: StoredReactionTitle, activate: Bool = true) {
        if let rezkaItem = entry.rezkaItem {
            openInTab(rezkaItem, activate: activate)
        } else if let imdbItem = entry.imdbItem {
            openIMDbRecommendation(imdbItem, activate: activate)
        }
    }

    public func toggleLikeForStoredReaction(_ entry: StoredReactionTitle) {
        if let item = entry.rezkaItem {
            toggleLikeForTitle(item)
            return
        }
        let keys = allReactionKeys(for: entry)
        let alreadyLiked = !likedRecommendationKeys.isDisjoint(with: keys)
        if alreadyLiked {
            likedRecommendationKeys.subtract(keys)
            likedReactionTitles.removeAll { storedEntry($0, matches: keys) }
        } else {
            likedRecommendationKeys.formUnion(keys)
            likedReactionTitles.removeAll { storedEntry($0, matches: keys) }
            likedReactionTitles.insert(entry, at: 0)
            dismissedRecommendationKeys.subtract(keys)
            dislikedReactionTitles.removeAll { storedEntry($0, matches: keys) }
            reconcileSingleIMDbReaction(entry.imdbItem)
        }
        persistRecommendationReactions()
        titleReactionsVersion += 1
    }

    public func toggleDislikeForStoredReaction(_ entry: StoredReactionTitle) {
        if let item = entry.rezkaItem {
            toggleDislikeForTitle(item)
            return
        }
        let keys = allReactionKeys(for: entry)
        let alreadyDisliked = !dismissedRecommendationKeys.isDisjoint(with: keys)
        if alreadyDisliked {
            dismissedRecommendationKeys.subtract(keys)
            dislikedReactionTitles.removeAll { storedEntry($0, matches: keys) }
        } else {
            dismissedRecommendationKeys.formUnion(keys)
            dislikedReactionTitles.removeAll { storedEntry($0, matches: keys) }
            dislikedReactionTitles.insert(entry, at: 0)
            likedRecommendationKeys.subtract(keys)
            likedReactionTitles.removeAll { storedEntry($0, matches: keys) }
            reconcileSingleIMDbReaction(entry.imdbItem)
        }
        persistRecommendationReactions()
        titleReactionsVersion += 1
    }

    private func persistRecommendationReactions() {
        let snapshot = currentReactionsSnapshot()
        UserReactionsStore.save(snapshot)
        if !siteSeriesUpdates.isEmpty {
            rebuildMergedSeriesUpdates()
        }
    }

    public func currentReactionsSnapshot() -> UserReactionsSnapshot {
        UserReactionsSnapshot(
            likedItems: likedReactionTitles,
            dislikedItems: dislikedReactionTitles,
            likedKeys: Array(likedRecommendationKeys),
            dislikedKeys: Array(dismissedRecommendationKeys),
            userVotedScores: userVotedScoresByTitleId,
            dislikedGenreCounts: dislikedGenreCounts
        )
    }

    public func exportReactionsData() throws -> Data {
        try UserReactionsStore.exportData(currentReactionsSnapshot())
    }

    @discardableResult
    public func importReactions(from data: Data) throws -> (likedCount: Int, dislikedCount: Int, scoresCount: Int) {
        let incoming = try UserReactionsStore.decode(from: data)
        let merged = currentReactionsSnapshot().merged(with: incoming)
        likedReactionTitles = merged.likedItems
        dislikedReactionTitles = merged.dislikedItems
        likedRecommendationKeys = Set(merged.likedKeys)
        dismissedRecommendationKeys = Set(merged.dislikedKeys)
        userVotedScoresByTitleId = merged.userVotedScores
        dislikedGenreCounts = merged.dislikedGenreCounts
        UserReactionsStore.save(merged)
        titleReactionsVersion += 1
        refreshPersonalizedRecommendations(force: true)
        return (merged.likedItems.count, merged.dislikedItems.count, merged.userVotedScores.count)
    }

    public func dismissPersonalizedRecommendation(_ rec: RankedRecommendation) {
        let keys = allReactionKeys(for: rec)
        let existingMatched = (dislikedReactionTitles + likedReactionTitles).first { storedEntry($0, matches: keys) }
        let mergedKeys = existingMatched.map { keys.union(allReactionKeys(for: $0)) } ?? keys
        dismissedRecommendationKeys.formUnion(mergedKeys)
        dislikedReactionTitles.removeAll { storedEntry($0, matches: mergedKeys) }
        if let ri = rec.rezkaItem ?? existingMatched?.rezkaItem {
            let entry = StoredReactionTitle(
                id: "rezka-\(ri.id)",
                normalizedKey: RecommendationEngine.normalizeTitle(ri.title),
                title: ri.title,
                year: ri.year ?? rec.year,
                posterURL: ri.posterURL ?? rec.posterURL,
                genres: ri.genres,
                rezkaItem: ri,
                imdbItem: rec.imdbItem ?? existingMatched?.imdbItem,
                updatedAt: Date()
            )
            dislikedReactionTitles.insert(entry, at: 0)
            syncSiteRatingForReaction(postId: ri.id, score: 1)
            likedRecommendationSeeds.removeAll { $0.id == ri.id }
        } else {
            dislikedReactionTitles.insert(StoredReactionTitle.from(recommendation: rec), at: 0)
            reconcileSingleIMDbReaction(rec.imdbItem)
        }
        if let genres = rec.rezkaItem?.genres, !genres.isEmpty {
            for g in genres {
                let key = g.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
                if !key.isEmpty {
                    dislikedGenreCounts[key, default: 0] += 1
                }
            }
        }
        likedRecommendationKeys.subtract(mergedKeys)
        likedReactionTitles.removeAll { storedEntry($0, matches: mergedKeys) }
        persistRecommendationReactions()
        titleReactionsVersion += 1
        replacePersonalizedRecommendation(removing: rec)
    }

    public func likePersonalizedRecommendation(_ rec: RankedRecommendation) {
        let keys = allReactionKeys(for: rec)
        let existingMatched = (likedReactionTitles + dislikedReactionTitles).first { storedEntry($0, matches: keys) }
        let mergedKeys = existingMatched.map { keys.union(allReactionKeys(for: $0)) } ?? keys
        likedRecommendationKeys.formUnion(mergedKeys)
        likedReactionTitles.removeAll { storedEntry($0, matches: mergedKeys) }
        if let ri = rec.rezkaItem ?? existingMatched?.rezkaItem {
            let entry = StoredReactionTitle(
                id: "rezka-\(ri.id)",
                normalizedKey: RecommendationEngine.normalizeTitle(ri.title),
                title: ri.title,
                year: ri.year ?? rec.year,
                posterURL: ri.posterURL ?? rec.posterURL,
                genres: ri.genres,
                rezkaItem: ri,
                imdbItem: rec.imdbItem ?? existingMatched?.imdbItem,
                updatedAt: Date()
            )
            likedReactionTitles.insert(entry, at: 0)
            if !likedRecommendationSeeds.contains(where: { $0.id == ri.id }) {
                likedRecommendationSeeds.insert(ri, at: 0)
                if likedRecommendationSeeds.count > 40 {
                    likedRecommendationSeeds = Array(likedRecommendationSeeds.prefix(40))
                }
            }
            syncSiteRatingForReaction(postId: ri.id, score: 10)
        } else {
            likedReactionTitles.insert(StoredReactionTitle.from(recommendation: rec), at: 0)
            reconcileSingleIMDbReaction(rec.imdbItem)
        }
        dismissedRecommendationKeys.subtract(mergedKeys)
        dislikedReactionTitles.removeAll { storedEntry($0, matches: mergedKeys) }
        persistRecommendationReactions()
        titleReactionsVersion += 1
        recentlyShownRecommendationKeys.append(rec.normalizedKey)
        replacePersonalizedRecommendation(removing: rec)
    }

    public func isRecommendationAlreadyLiked(_ rec: RankedRecommendation) -> Bool {
        if !likedRecommendationKeys.isDisjoint(with: allReactionKeys(for: rec)) {
            return true
        }
        let lowerReason = rec.reasonText.lowercased()
        return lowerReason.contains("пересмотр") || lowerReason.contains("понрав")
    }

    /// Убирает уже залайканный тайтл с текущей полки рекомендаций без снятия лайка и без добавления в дизлайки.
    public func hideLikedRecommendationTemporarily(_ rec: RankedRecommendation) {
        recentlyShownRecommendationKeys.append(rec.normalizedKey)
        replacePersonalizedRecommendation(removing: rec)
    }

    /// Мгновенно убирает оценённую карточку и докладывает замену из резерва, чтобы рекомендаций всегда оставалось 20.
    private func replacePersonalizedRecommendation(removing rec: RankedRecommendation) {
        personalizedRecommendations.removeAll { $0.id == rec.id }
        let existingNorms = Set(personalizedRecommendations.map(\.normalizedKey))
        let existingIds = Set(personalizedRecommendations.map(\.id))

        while personalizedRecommendations.count < 20 && !personalizedRecommendationsReserve.isEmpty {
            let next = personalizedRecommendationsReserve.removeFirst()
            if dismissedRecommendationKeys.contains(next.normalizedKey) { continue }
            if let rId = next.rezkaItem?.id, dismissedRecommendationKeys.contains("id:\(rId)") { continue }
            if existingNorms.contains(next.normalizedKey) || existingIds.contains(next.id) { continue }
            personalizedRecommendations.append(next)
            recentlyShownRecommendationKeys.append(next.normalizedKey)
        }
    }

    /// Ищет выбранную рекомендацию IMDb/AniList на активном зеркале HDRezka и открывает вкладку этого тайтла.
    public func openIMDbRecommendation(
        _ rec: IMDbRecommendation,
        activate: Bool = true,
        preferAnime: Bool? = nil
    ) {
        guard resolvingIMDbRecommendationId == nil else { return }
        resolvingIMDbRecommendationId = rec.id
        let expectedAnime: Bool = {
            if let preferAnime { return preferAnime }
            if rec.id.hasPrefix("al-") || rec.contentTypeHint == .anime { return true }
            if let detail = activeDetail, tabManager.activeTabID != nil {
                return detail.item.contentType == .anime
                    || detail.item.title.contains("[ТВ")
                    || (detail.item.country?.localizedCaseInsensitiveContains("Япония") == true)
            }
            return false
        }()

        Task {
            defer { self.resolvingIMDbRecommendationId = nil }
            let queries = Self.buildHDRezkaSearchQueries(for: rec)
            let matchedItem = await self.resolveHDRezkaMatch(for: rec, preferAnime: expectedAnime)

            if let best = matchedItem {
                linkIMDbTitleToRezkaItem(recTitle: rec.title, imdbItem: rec, rezkaItem: best)
                openInTab(best, activate: activate)
            } else {
                // Если уверенного совпадения нет — открываем поиск в каталоге с очищенным названием,
                // чтобы пользователь мог выбрать нужный тайтл вручную (без открытия случайного фильма).
                let fallbackQuery = queries.first ?? rec.title
                tabManager.showCatalogHome()
                selectedSection = .home
                scheduleSearch(fallbackQuery)
            }
        }
    }

    /// Двухэтапный точный подбор тайтла HDRezka по рекомендации IMDb/AniList:
    /// 1) Сначала обращается к `/engine/ajax/search.php` (`fetchSearchSuggestions`), который возвращает ВСЕ
    ///    оригинальные названия через `/` (`Romaji / English`) + точный год + категорию.
    /// 2) При необходимости дополняет полнотекстовым `search(query:page:1)` и выбирает глобально лучшего кандидата.
    private func resolveHDRezkaMatch(for rec: IMDbRecommendation, preferAnime: Bool) async -> MediaItem? {
        let queries = Self.buildHDRezkaSearchQueries(for: rec)
        guard !queries.isEmpty else { return nil }

        var candidateOrder: [String] = []
        var candidatesById: [String: MediaItem] = [:]

        func mergeCandidates(_ items: [MediaItem]) {
            for item in items {
                if let existing = candidatesById[item.id] {
                    // Сохраняем более богатые поля (originalTitle из autocomplete + posterURL/genres из search)
                    let merged = MediaItem(
                        id: existing.id,
                        title: existing.title.isEmpty ? item.title : existing.title,
                        originalTitle: existing.originalTitle ?? item.originalTitle,
                        year: existing.year ?? item.year,
                        country: existing.country ?? item.country,
                        genres: existing.genres.isEmpty ? item.genres : existing.genres,
                        contentType: existing.contentType,
                        posterURL: existing.posterURL ?? item.posterURL,
                        pageURL: existing.pageURL,
                        statusBadge: existing.statusBadge ?? item.statusBadge,
                        embeddedRatings: existing.embeddedRatings ?? item.embeddedRatings
                    )
                    candidatesById[item.id] = merged
                } else {
                    candidateOrder.append(item.id)
                    candidatesById[item.id] = item
                }
            }
        }

        // Этап 1: быстрый AJAX-автокомплит HDRezka (содержит originalTitle + точный год)
        for q in queries.prefix(3) {
            if let suggestions = try? await catalogClient.fetchSearchSuggestions(query: q), !suggestions.isEmpty {
                mergeCandidates(suggestions)
                let pool = candidateOrder.compactMap { candidatesById[$0] }
                if let confident = Self.pickBestHDRezkaMatch(for: rec, from: pool, preferAnime: preferAnime, minConfidenceScore: 120) {
                    return confident
                }
            }
        }

        // Этап 2: полнотекстовый поиск HDRezka (на случай если в автокомплите не хватило топ-5 строк)
        for q in queries.prefix(2) {
            if let results = try? await catalogClient.search(query: q, page: 1), !results.isEmpty {
                mergeCandidates(results)
                let pool = candidateOrder.compactMap { candidatesById[$0] }
                if let confident = Self.pickBestHDRezkaMatch(for: rec, from: pool, preferAnime: preferAnime, minConfidenceScore: 120) {
                    return confident
                }
            }
        }

        let finalPool = candidateOrder.compactMap { candidatesById[$0] }
        return Self.pickBestHDRezkaMatch(for: rec, from: finalPool, preferAnime: preferAnime)
    }

    /// Убирает суффиксы сезонов и частей (`Season 2`, `Part 2`, `2nd Season`, `Cour 2`, `[ТВ-2]`),
    /// которые сбивают поиск HDRezka и приводят к совпадению со случайными фильмами с «Part 2» в названии.
    private static func stripSeasonAndPartSuffixes(_ raw: String) -> String {
        var s = raw
        let patterns = [
            #"\b\d+(st|nd|rd|th)\s+season\b"#,
            #"\bseason\s*\d+\b"#,
            #"\bpart\s*\d+\b"#,
            #"\bcour\s*\d+\b"#,
            #"\b(the\s+)?final\s+season\b"#,
            #"\[[^\]]+\]"#,
            #"\((tv|ova|ona|movie|film|\d{4})\)"#
        ]
        for p in patterns {
            s = s.replacingOccurrences(of: p, with: " ", options: [.regularExpression, .caseInsensitive])
        }
        s = s.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ":-–—/")))
    }

    /// Извлекает номер сезона из названия рекомендации или карточки HDRezka (`[ТВ-2]`, `Season 2`, `2nd Season`, `II`).
    private static func extractSeasonNumber(from raw: String) -> Int? {
        let lower = raw.lowercased()
        let patterns: [(String, Int)] = [
            (#"\[тв[\s-]*(\d+)\]"#, 1),
            (#"\b(\d+)(?:st|nd|rd|th)\s+season\b"#, 1),
            (#"\bseason\s*(\d+)\b"#, 1),
            (#"\b(\d+)\s*сезон\b"#, 1)
        ]
        for (p, group) in patterns {
            if let rx = try? NSRegularExpression(pattern: p, options: [.caseInsensitive]),
               let m = rx.firstMatch(in: lower, range: NSRange(location: 0, length: (lower as NSString).length)),
               m.numberOfRanges > group {
                let str = (lower as NSString).substring(with: m.range(at: group))
                if let num = Int(str), num >= 1, num <= 20 { return num }
            }
        }
        if lower.range(of: #"\bii\b"#, options: .regularExpression) != nil { return 2 }
        if lower.range(of: #"\biii\b"#, options: .regularExpression) != nil { return 3 }
        return nil
    }

    private static func normalizeForMatching(_ raw: String) -> String {
        let folded = raw
            .lowercased()
            .replacingOccurrences(of: "ё", with: "е")
            .replacingOccurrences(of: "['’`\"“”«»]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "[^\\p{L}\\p{N}]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return folded
    }

    private static func buildHDRezkaSearchQueries(for rec: IMDbRecommendation) -> [String] {
        var out: [String] = []
        func appendUnique(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ":-–—/")))
            guard trimmed.count >= 2 else { return }
            if !out.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                out.append(trimmed)
            }
        }

        let cleanedPrimary = stripSeasonAndPartSuffixes(rec.title)
        let cleanedOrig = rec.originalTitle.map(stripSeasonAndPartSuffixes)

        // 1. Сначала ВСЕГДА полные очищенные названия (чтобы «The Dark Knight: Rises» не искал сначала «The Dark Knight»!)
        if let orig = cleanedOrig, !orig.isEmpty, orig.caseInsensitiveCompare(cleanedPrimary) != .orderedSame {
            appendUnique(orig)
        }
        appendUnique(cleanedPrimary)

        // 2. Затем префиксы до двоеточия (если полное название слишком длинное для поиска HDRezka)
        if let orig = cleanedOrig, let colonIdx = orig.firstIndex(of: ":") {
            let prefix = String(orig[..<colonIdx])
            if prefix.trimmingCharacters(in: .whitespaces).count >= 4 {
                appendUnique(prefix)
            }
        }
        if let colonIdx = cleanedPrimary.firstIndex(of: ":") {
            let prefix = String(cleanedPrimary[..<colonIdx])
            if prefix.trimmingCharacters(in: .whitespaces).count >= 4 {
                appendUnique(prefix)
            }
            let suffix = String(cleanedPrimary[cleanedPrimary.index(after: colonIdx)...])
            if suffix.trimmingCharacters(in: .whitespaces).count >= 7 {
                appendUnique(suffix)
            }
        }

        appendUnique(rec.title)
        return out
    }

    private static func pickBestHDRezkaMatch(
        for rec: IMDbRecommendation,
        from candidates: [MediaItem],
        preferAnime: Bool,
        minConfidenceScore: Int = 60
    ) -> MediaItem? {
        guard !candidates.isEmpty else { return nil }
        let isAnimeRec = preferAnime || rec.id.hasPrefix("al-") || rec.contentTypeHint == .anime
        let stopWords: Set<String> = [
            "the", "a", "an", "of", "in", "on", "to", "for", "and", "or", "at", "by", "from", "is", "are", "but", "not",
            "no", "ni", "wa", "wo", "ga", "de", "to", "mo", "na",
            "season", "part", "cour", "tv", "ova", "ona", "movie", "film", "ii", "iii", "iv", "2", "3", "4"
        ]

        let rawTargets = [rec.title, rec.originalTitle]
            .compactMap { $0 }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let cleanedTargets = rawTargets
            .map { normalizeForMatching(stripSeasonAndPartSuffixes($0)) }
            .filter { !$0.isEmpty }
        let targetTokenSets: [Set<String>] = cleanedTargets.map { t in
            Set(t.split(separator: " ").map(String.init).filter { $0.count >= 2 && !stopWords.contains($0) })
        }.filter { !$0.isEmpty }

        let targetSeason = rawTargets.compactMap(extractSeasonNumber(from:)).first

        let scored: [(item: MediaItem, score: Int, titleMatched: Bool, exactTitleMatch: Bool, yearDiff: Int?)] = candidates.enumerated().map { (idx, item) in
            var score = max(0, 14 - idx * 2)

            // Собираем ВСЕ варианты названия кандидата: русское + все алиасы из `originalTitle` через `/`
            var itemVariants: [String] = [item.title]
            if let orig = item.originalTitle, !orig.isEmpty {
                itemVariants.append(contentsOf: orig.components(separatedBy: "/"))
            }
            let normalizedVariants = itemVariants
                .map { normalizeForMatching(stripSeasonAndPartSuffixes($0)) }
                .filter { !$0.isEmpty }
            let slugNormalized = normalizeForMatching(item.pageURL.deletingPathExtension().lastPathComponent)

            var bestTitlePoints = 0
            var titleMatched = false
            var exactTitleMatch = false

            for target in cleanedTargets {
                for variant in normalizedVariants {
                    if variant == target {
                        bestTitlePoints = max(bestTitlePoints, 160)
                        titleMatched = true
                        exactTitleMatch = true
                    } else if target.count >= 6 && variant.count >= 6 && (variant.contains(target) || target.contains(variant)) {
                        let ratio = Double(min(target.count, variant.count)) / Double(max(target.count, variant.count))
                        if ratio >= 0.72 {
                            bestTitlePoints = max(bestTitlePoints, 120)
                            titleMatched = true
                        } else if ratio >= 0.45 {
                            bestTitlePoints = max(bestTitlePoints, 85)
                            titleMatched = true
                        }
                    }
                }
            }

            // Токенное совпадение (Dice coefficient) по значимым словам
            if !exactTitleMatch && !targetTokenSets.isEmpty {
                let variantTokenSets: [Set<String>] = (normalizedVariants + [slugNormalized]).map { v in
                    Set(v.split(separator: " ").map(String.init).filter { $0.count >= 2 && !stopWords.contains($0) })
                }.filter { !$0.isEmpty }

                for tTokens in targetTokenSets {
                    for vTokens in variantTokenSets {
                        let hits = tTokens.intersection(vTokens).count
                        guard hits > 0 else { continue }
                        let dice = (2.0 * Double(hits)) / Double(tTokens.count + vTokens.count)
                        let minRequired = tTokens.count >= 2 ? 2 : 1
                        if hits >= minRequired {
                            if dice >= 0.85 {
                                bestTitlePoints = max(bestTitlePoints, 125)
                                titleMatched = true
                            } else if dice >= 0.60 {
                                bestTitlePoints = max(bestTitlePoints, 85)
                                titleMatched = true
                            } else if dice >= 0.40 && hits >= 2 {
                                bestTitlePoints = max(bestTitlePoints, 55)
                                titleMatched = true
                            }
                        }
                    }
                }
            }
            score += bestTitlePoints

            // Категория контента (аниме / сериал / фильм / мультфильм)
            if isAnimeRec {
                if item.contentType == .anime {
                    score += 55
                } else if item.contentType == .cartoon {
                    score += 10
                } else {
                    score -= 100
                }
            } else if let hint = rec.contentTypeHint {
                if item.contentType == hint {
                    score += 40
                } else if (hint == .movie && item.contentType == .series) || (hint == .series && item.contentType == .movie) {
                    score -= 50
                } else {
                    score -= 20
                }
            }

            // Совпадение номера сезона (актуально для аниме [ТВ-1]/[ТВ-2]/[ТВ-3])
            let itemSeason = extractSeasonNumber(from: item.title) ?? item.originalTitle.flatMap(extractSeasonNumber(from:))
            if let targetSeason {
                if itemSeason == targetSeason {
                    score += 35
                } else if let itemSeason, itemSeason != targetSeason {
                    score -= 30
                }
            } else if let itemSeason {
                // Если в рекомендации сезон не указан, предпочитаем 1-й сезон ([ТВ-1]), а не 2-й/3-й
                if itemSeason == 1 {
                    score += 15
                } else {
                    score -= 20
                }
            }

            // Строгая проверка года релиза
            var yDiff: Int? = nil
            if let recYear = rec.year, let itemYear = item.year {
                let diff = abs(recYear - itemYear)
                yDiff = diff
                if diff == 0 { score += 40 }
                else if diff == 1 { score += 20 }
                else if diff == 2 { score += 5 }
                else if diff >= 8 { score -= 95 }
                else if diff >= 4 { score -= 55 }
                else { score -= 15 }
            }

            return (item, score, titleMatched, exactTitleMatch, yDiff)
        }

        guard let best = scored.max(by: { $0.score < $1.score }) else { return nil }

        if best.score < minConfidenceScore {
            return nil
        }
        if isAnimeRec && best.item.contentType != .anime && best.item.contentType != .cartoon {
            return nil
        }
        if !best.titleMatched {
            // Без совпадения названия принимаем только при точном совпадении года (diff == 0) и высоком счёте
            guard best.yearDiff == 0 && best.score >= 70 else { return nil }
        }
        return best.item
    }

    public func isEpisodeWatched(titleId: String, season: Int, episode: Int) -> Bool {
        watchedEpisodeKeys.contains("\(titleId)|s\(season)e\(episode)")
    }

    public func toggleEpisodeWatched(titleId: String, season: Int, episode: Int) {
        let key = "\(titleId)|s\(season)e\(episode)"
        let next = !watchedEpisodeKeys.contains(key)
        markEpisodeWatched(titleId: titleId, season: season, episode: episode, watched: next)
    }

    public func markEpisodeWatched(titleId: String, season: Int, episode: Int, watched: Bool) {
        let key = "\(titleId)|s\(season)e\(episode)"
        let changed: Bool
        if watched {
            changed = watchedEpisodeKeys.insert(key).inserted
        } else {
            changed = (watchedEpisodeKeys.remove(key) != nil)
        }
        guard changed else { return }
        persistWatchedEpisodesAsync()
    }

    private func markEpisodesWatchedBatch(titleId: String, episodes: [(season: Int, episode: Int)]) {
        guard !episodes.isEmpty else { return }
        var missing: Set<String> = []
        for ep in episodes {
            let key = "\(titleId)|s\(ep.season)e\(ep.episode)"
            if !watchedEpisodeKeys.contains(key) {
                missing.insert(key)
            }
        }
        guard !missing.isEmpty else { return }
        watchedEpisodeKeys.formUnion(missing)
        persistWatchedEpisodesAsync()
    }

    private func persistWatchedEpisodesAsync() {
        let snapshot = Array(watchedEpisodeKeys)
        Self.detailDiskQueue.async {
            UserDefaults.standard.set(snapshot, forKey: "rezka.watchedEpisodes")
        }
    }

    // MARK: - Каталог, поиск и обновления

    private func catalogCacheKey(filter: CatalogFilter, query: String) -> String {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(filter.contentType?.rawValue ?? "all")|\(filter.genre ?? "")|\(filter.year.map(String.init) ?? "")|\(filter.sort.rawValue)|\(q)"
    }

    public func switchCatalogPage(force: Bool = false) {
        catalogLoadTask?.cancel()
        catalogLoadTask = Task { [weak self] in
            await self?.refreshCatalog(force: force)
        }
    }

    /// Переходит из карточки тайтла в каталог той же категории (`Аниме`, `Фильмы`, `Сериалы`, `Мультфильмы`)
    /// с автоматическим фильтром по выбранному жанру (например, «Аниме» → «Комедия»).
    public func openCatalogByGenre(genreTitle: String, genreSlug: String?, contentType: ContentType) {
        let trimmed = genreTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased().replacingOccurrences(of: "ё", with: "е")

        // Если тег совпадает с названием самой категории (например, «Аниме» или «Мультфильмы»),
        // открываем соответствующий раздел без лишнего подпути жанра.
        let categoryTagTarget: ContentType? = {
            switch lower {
            case "аниме": return .anime
            case "мультфильм", "мультфильмы": return .cartoon
            case "фильм", "фильмы": return .movie
            case "сериал", "сериалы": return .series
            default: return nil
            }
        }()

        let targetType = categoryTagTarget ?? contentType
        let resolvedSlug: String? = {
            if categoryTagTarget != nil { return nil }
            if let htmlSlug = genreSlug?.trimmingCharacters(in: .whitespacesAndNewlines), !htmlSlug.isEmpty {
                return htmlSlug
            }
            return GenreOption.resolveSlug(forRussianTitle: trimmed, contentType: targetType)
        }()

        searchDebounceTask?.cancel()
        if !searchQuery.isEmpty {
            searchQuery = ""
            searchSuggestions = []
        }

        selectedSection = .home
        filter.contentType = targetType
        filter.genre = resolvedSlug
        filter.year = nil
        filter.page = 1
        activeGenreDisplayTitle = resolvedSlug != nil ? trimmed : nil

        tabManager.showCatalogHome()
        switchCatalogPage(force: false)
    }

    public func refreshCatalog(force: Bool = true) async {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let cacheKey = catalogCacheKey(filter: filter, query: query)

        if !force,
           let cached = catalogPageCache[cacheKey],
           Date().timeIntervalSince(cached.cachedAt) < 300 {
            self.catalogItems = cached.items
            self.hasMoreCatalogPages = cached.hasMore
            self.currentCatalogPage = 1
            self.filter.page = 1
            self.isLoadingCatalog = false
            return
        }

        isLoadingCatalog = true
        currentCatalogPage = 1
        filter.page = 1
        hasMoreCatalogPages = false
        defer { isLoadingCatalog = false }

        do {
            let pageResult: (items: [MediaItem], hasMore: Bool)
            if query.isEmpty {
                pageResult = try await catalogClient.fetchCatalogPage(filter: filter)
            } else {
                pageResult = try await catalogClient.searchPage(query: query, page: 1)
                recordSearchHistory(query)
            }
            guard !Task.isCancelled else { return }
            self.catalogItems = pageResult.items
            self.hasMoreCatalogPages = pageResult.hasMore
            if self.catalogPageCache.count >= 20,
               let oldestKey = self.catalogPageCache.min(by: { $0.value.cachedAt < $1.value.cachedAt })?.key {
                self.catalogPageCache.removeValue(forKey: oldestKey)
            }
            self.catalogPageCache[cacheKey] = (pageResult.items, pageResult.hasMore, Date())
            self.antiBotChallengeURL = nil
            self.statusBanner = nil
            // Пассивно забираем серверный виджет «Последние обновления сериалов» из HTML главной страницы (0 лишних запросов к HDRezka!)
            let passiveHomeUpdates = await catalogClient.lastCachedHomeSeriesUpdates()
            if !passiveHomeUpdates.isEmpty {
                self.siteSeriesUpdates = passiveHomeUpdates
                self.rebuildMergedSeriesUpdates()
            }
            PosterImageCache.shared.prefetch(urls: pageResult.items.compactMap(\.posterURL))
            enrichRatingsInBackground(for: pageResult.items)

            if selectedSection == .home && searchQuery.isEmpty && filter.contentType == nil && filter.genre == nil && filter.year == nil {
                // Полки «Новинки» и «Анонсы» кэшируем на 15 минут, чтобы не дублировать HTML-запросы при каждом возврате на Главную
                let shelvesStale = newestItems.isEmpty || upcomingItems.isEmpty || Date().timeIntervalSince(lastHomeShelvesFetchedAt) > 900
                if shelvesStale {
                    if let latest = try? await catalogClient.fetchCatalog(filter: CatalogFilter(sort: .last)) {
                        self.newestItems = Array(latest.prefix(12))
                        PosterImageCache.shared.prefetch(urls: self.newestItems.compactMap(\.posterURL))
                        enrichRatingsInBackground(for: self.newestItems)
                    }
                    if let soon = try? await catalogClient.fetchCatalog(filter: CatalogFilter(sort: .soon)) {
                        self.upcomingItems = Array(soon.prefix(12))
                        PosterImageCache.shared.prefetch(urls: self.upcomingItems.compactMap(\.posterURL))
                        enrichRatingsInBackground(for: self.upcomingItems)
                    }
                    self.lastHomeShelvesFetchedAt = Date()
                }
                if self.personalizedRecommendations.isEmpty {
                    self.refreshPersonalizedRecommendations(force: false)
                }
            }
        } catch let error as CatalogClientError {
            switch error {
            case .antiBotChallenge(let url):
                self.antiBotChallengeURL = url
                self.statusBanner = nil
            default:
                self.statusBanner = error.localizedDescription
            }
        } catch {
            self.statusBanner = "Не удалось загрузить каталог: \(error.localizedDescription)"
        }
    }

    public func loadMoreCatalogItems() async {
        guard hasMoreCatalogPages, !isLoadingCatalog, !isLoadingMoreCatalog else { return }
        let nextPage = currentCatalogPage + 1
        var nextFilter = filter
        nextFilter.page = nextPage
        let activeQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)

        isLoadingMoreCatalog = true
        defer { isLoadingMoreCatalog = false }

        do {
            let pageResult: (items: [MediaItem], hasMore: Bool)
            if activeQuery.isEmpty {
                pageResult = try await catalogClient.fetchCatalogPage(filter: nextFilter)
            } else {
                pageResult = try await catalogClient.searchPage(query: activeQuery, page: nextPage)
            }
            // Проверяем, что пользователь не успел сменить раздел/фильтр во время запроса
            guard nextFilter.contentType == filter.contentType,
                  nextFilter.genre == filter.genre,
                  nextFilter.year == filter.year,
                  nextFilter.sort == filter.sort,
                  activeQuery == searchQuery.trimmingCharacters(in: .whitespacesAndNewlines) else {
                return
            }

            let existingIds = Set(self.catalogItems.map(\.id))
            let fresh = pageResult.items.filter { !existingIds.contains($0.id) }
            if !fresh.isEmpty {
                self.catalogItems.append(contentsOf: fresh)
                self.currentCatalogPage = nextPage
                self.hasMoreCatalogPages = pageResult.hasMore
                PosterImageCache.shared.prefetch(urls: fresh.compactMap(\.posterURL))
                enrichRatingsInBackground(for: fresh)
            } else {
                self.hasMoreCatalogPages = false
            }
        } catch {
            self.hasMoreCatalogPages = false
        }
    }

    public func scheduleSearch(_ query: String) {
        searchQuery = query
        searchDebounceTask?.cancel()
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            searchSuggestions = []
            Task { await refreshCatalog() }
            return
        }
        searchDebounceTask = Task {
            try? await Task.sleep(nanoseconds: 520_000_000)
            guard !Task.isCancelled else { return }
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.count >= 2, let suggestions = try? await catalogClient.fetchSearchSuggestions(query: trimmed) {
                self.searchSuggestions = Array(suggestions.prefix(6))
            }
            guard !Task.isCancelled else { return }
            await refreshCatalog()
        }
    }

    private func recordSearchHistory(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return }
        searchHistory.removeAll { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
        searchHistory.insert(trimmed, at: 0)
        if searchHistory.count > 10 {
            searchHistory = Array(searchHistory.prefix(10))
        }
        UserDefaults.standard.set(searchHistory, forKey: "rezka.searchHistory")
    }

    public func clearSearchHistory() {
        searchHistory.removeAll()
        UserDefaults.standard.removeObject(forKey: "rezka.searchHistory")
    }

    private static let updateDateTimeSuffixRegex: NSRegularExpression = {
        try! NSRegularExpression(pattern: #",?\s*\d{1,2}:\d{2}\s*$"#, options: [])
    }()

    private static func normalizeUpdateDateGroup(_ raw: String) -> String {
        let range = NSRange(location: 0, length: (raw as NSString).length)
        let stripped = updateDateTimeSuffixRegex.stringByReplacingMatches(in: raw, options: [], range: range, withTemplate: "")
        let trimmed = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Недавно" }
        return trimmed.prefix(1).uppercased() + trimmed.dropFirst()
    }

    private func rebuildMergedSeriesUpdates() {
        var myTitleIds = Set(bookmarks.map(\.id))
        myTitleIds.formUnion(serverWatchHistory.map(\.item.id))
        myTitleIds.formUnion(continueWatching.map(\.titleId))

        // Берём ТОЛЬКО реальные свежие релизы серий с сервера HDRezka (`b-seriesupdate__block` с главной `/`),
        // без примешивания старых недосмотренных сериалов из `/continue/` и без дизлайкнутых тайтлов.
        // Ограничиваем до 20 самых свежих обновлений; если сериал есть в вашей истории/закладках — ставим бейдж «Мои сериалы».
        let top20: [SeriesUpdateItem] = siteSeriesUpdates
            .lazy
            .filter { !self.isSeriesUpdateDisliked($0) }
            .prefix(20)
            .map { item in
                SeriesUpdateItem(
                    id: item.id,
                    titleId: item.titleId,
                    title: item.title,
                    pageURL: item.pageURL,
                    seasonNumber: item.seasonNumber,
                    episodeLabel: item.episodeLabel,
                    dubbingName: item.dubbingName,
                    dateGroup: Self.normalizeUpdateDateGroup(item.dateGroup),
                    isSeen: seenSeriesUpdateIds.contains(item.id),
                    isPersonalServerUpdate: myTitleIds.contains(item.titleId)
                )
            }

        self.seriesUpdates = top20
        self.rebuildFilteredSeriesUpdates()
        tabManager.applyUnreadUpdates(self.filteredSeriesUpdates)
    }

    private func persistSeenSeriesUpdateIds() {
        // Ограничиваем размер кэша просмотренных ID на диске до 400 записей
        let list = Array(seenSeriesUpdateIds.suffix(400))
        UserDefaults.standard.set(list, forKey: "rezka.seenSeriesUpdateIds")
    }

    public func refreshSeriesUpdates(force: Bool = true) async {
        if !force && !siteSeriesUpdates.isEmpty && Date().timeIntervalSince(lastSeriesUpdatesFetchedAt) < 120 {
            rebuildMergedSeriesUpdates()
            return
        }
        isLoadingSeriesUpdates = true
        defer { isLoadingSeriesUpdates = false }
        do {
            // 1. Обновляем общесайтовые обновления сериалов с главной страницы `/`
            let updates = try await catalogClient.fetchLatestSeriesUpdates()
            self.siteSeriesUpdates = updates
            // 2. Если авторизован — синхронизируем персональные новые серии с `/continue/`
            if isAuthenticated && (force || serverWatchHistory.isEmpty) {
                if let entries = try? await catalogClient.fetchWatchHistoryEntries(), !entries.isEmpty {
                    self.serverWatchHistory = entries
                    self.watchHistory = entries.map(\.item)
                    self.lastHistoryFetchedAt = Date()
                }
            }
            self.lastSeriesUpdatesFetchedAt = Date()
            rebuildMergedSeriesUpdates()
        } catch let error as CatalogClientError {
            if case .antiBotChallenge(let url) = error {
                self.antiBotChallengeURL = url
            }
        } catch {}
    }

    public func markUpdateSeen(id: String) {
        seenSeriesUpdateIds.insert(id)
        persistSeenSeriesUpdateIds()
        rebuildMergedSeriesUpdates()
        tabManager.applyUnreadUpdates(filteredSeriesUpdates)
    }

    public func markAllUpdatesSeen() {
        for item in filteredSeriesUpdates {
            seenSeriesUpdateIds.insert(item.id)
        }
        persistSeenSeriesUpdateIds()
        rebuildMergedSeriesUpdates()
        tabManager.applyUnreadUpdates(filteredSeriesUpdates)
    }

    public func refreshWatchHistory(force: Bool = true) async {
        await refreshContinueWatching()
        guard isAuthenticated || hasMirrorSessionCookies else {
            historyStatusMessage = "Войдите в аккаунт HDRezka, чтобы загрузить историю просмотров с серверов Резки."
            return
        }
        if !force && !serverWatchHistory.isEmpty && Date().timeIntervalSince(lastHistoryFetchedAt) < 120 {
            return
        }

        isLoadingHistory = true
        defer { isLoadingHistory = false }

        do {
            let entries = try await catalogClient.fetchWatchHistoryEntries()
            self.serverWatchHistory = entries
            self.watchHistory = entries.map(\.item)
            self.lastHistoryFetchedAt = Date()
            self.rebuildMergedSeriesUpdates()
            PosterImageCache.shared.prefetch(urls: entries.prefix(50).compactMap(\.item.posterURL), maxPixelSize: 180)
            self.historyStatusMessage = entries.isEmpty
                ? (isAuthenticated ? "На сервере HDRezka пока нет записей истории просмотров." : "Для загрузки истории с серверов HDRezka войдите в свой профиль.")
                : nil
            enrichRatingsInBackground(for: self.watchHistory)
            // Пассивно подставляем постеры только из уже загруженного локального кэша (0 сетевых запросов к HDRezka!)
            fillMissingHistoryPostersFromLocalCache(entries: entries)
            if self.personalizedRecommendations.isEmpty || self.personalizedSeedTitles.isEmpty {
                self.refreshPersonalizedRecommendations(force: true)
            }
        } catch let error as CatalogClientError {
            if case .antiBotChallenge(let url) = error {
                self.antiBotChallengeURL = url
                self.historyStatusMessage = "Зеркало запросило проверку безопасности для загрузки истории."
            } else {
                self.historyStatusMessage = error.localizedDescription
            }
        } catch {
            self.historyStatusMessage = "Не удалось загрузить историю с HDRezka: \(error.localizedDescription)"
        }
    }

    public func refreshBookmarksAndHistory(force: Bool = true) async {
        await refreshBookmarkFoldersAndItems(force: force)
        await refreshWatchHistory(force: force)
    }

    private func fillMissingHistoryPostersFromLocalCache(entries: [ServerWatchHistoryEntry]) {
        let localItemsById: [String: MediaItem] = {
            var map: [String: MediaItem] = [:]
            for item in (catalogItems + newestItems + upcomingItems + bookmarks) where item.posterURL != nil {
                map[item.id] = item
            }
            for (id, detail) in detailCache where detail.item.posterURL != nil {
                map[id] = detail.item
            }
            return map
        }()
        for entry in entries where entry.item.posterURL == nil {
            if let known = localItemsById[entry.item.id], let poster = known.posterURL {
                applyPosterToHistoryItem(titleId: entry.item.id, posterURL: poster, year: known.year, country: known.country)
            }
        }
    }

    private func applyPosterToHistoryItem(titleId: String, posterURL: URL, year: Int?, country: String?) {
        for idx in serverWatchHistory.indices where serverWatchHistory[idx].item.id == titleId {
            let old = serverWatchHistory[idx]
            let updatedItem = MediaItem(
                id: old.item.id,
                title: old.item.title,
                originalTitle: old.item.originalTitle,
                year: old.item.year ?? year,
                country: old.item.country ?? country,
                genres: old.item.genres,
                contentType: old.item.contentType,
                posterURL: posterURL,
                pageURL: old.item.pageURL,
                statusBadge: old.item.statusBadge,
                embeddedRatings: old.item.embeddedRatings
            )
            serverWatchHistory[idx] = ServerWatchHistoryEntry(
                id: old.id,
                item: updatedItem,
                watchedInfo: old.watchedInfo,
                dubbingName: old.dubbingName,
                watchDateText: old.watchDateText,
                season: old.season,
                episode: old.episode
            )
        }
        watchHistory = serverWatchHistory.map(\.item)
    }

    /// Снимает офлайн-флаг с любой существующей вкладки этого тайтла ДО активации `tabManager.open`,
    /// чтобы открытие из Истории / Каталога / Закладок / Обновлений всегда открывало онлайн-версию.
    private func clearOfflineModeForTitle(titleId: String) {
        let matchingIds = tabManager.tabs.filter { $0.titleId == titleId }.map(\.id)
        for id in matchingIds {
            if offlineTabIDs.remove(id) != nil {
                if loadedPlayerTabID == id {
                    loadedPlayerTabID = nil
                    loadedPlayerContextKey = nil
                }
            }
        }
    }

    public func openServerHistoryEntry(
        _ entry: ServerWatchHistoryEntry,
        autoPlay: Bool = true,
        enterFullscreen: Bool = false
    ) {
        clearOfflineModeForTitle(titleId: entry.item.id)
        let session = tabManager.open(
            item: entry.item,
            preferredQuality: config.player.preferredQuality,
            activate: false
        )
        let targetSeason = entry.season ?? session.season
        let targetEpisode = entry.episode ?? session.episode
        tabManager.updatePlaybackState(
            tabID: session.id,
            timestamp: 0,
            dubbingName: entry.dubbingName,
            season: targetSeason,
            episode: targetEpisode,
            persistToDisk: false
        )
        suppressNextActiveTabAutoRehydrate = true
        tabManager.selectTab(id: session.id)
        suppressNextActiveTabAutoRehydrate = false
        if enterFullscreen {
            enterPlayerFullscreen()
        }
        Task {
            var startPos: Double = 0
            if let local = await progressStore.record(
                titleId: entry.item.id,
                season: targetSeason,
                episode: targetEpisode,
                dubbingId: nil
            ) {
                startPos = local.resumePosition(rollbackSeconds: config.player.resumeRollbackSeconds)
            }
            tabManager.updatePlaybackState(
                tabID: session.id,
                timestamp: startPos,
                dubbingName: entry.dubbingName,
                season: targetSeason,
                episode: targetEpisode
            )
            if let updated = tabManager.activeTab {
                rehydrateActiveTab(updated, autoPlay: autoPlay)
            }
        }
    }

    nonisolated private static func remotePosterURL(_ url: URL?) -> URL? {
        guard let url, !url.isFileURL, let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return nil }
        return url
    }

    private func cacheOfflineRemotePosters(from titles: [OfflineTitleRecord]) {
        for rec in titles {
            guard let remote = Self.remotePosterURL(rec.detailSnapshot.item.posterURL) else { continue }
            offlineRemotePosterByTitleId[rec.id] = remote
        }
    }

    /// Известные удалённые постеры по titleId (для восстановления локальных URL после удаления офлайн-версии).
    private func knownRemotePosterMap() -> [String: URL] {
        var map: [String: URL] = [:]
        for (id, url) in offlineRemotePosterByTitleId {
            if let remote = Self.remotePosterURL(url) { map[id] = remote }
        }
        for rec in downloadManager.offlineTitles where map[rec.id] == nil {
            if let remote = Self.remotePosterURL(rec.detailSnapshot.item.posterURL) { map[rec.id] = remote }
        }
        if let detail = activeDetail, map[detail.item.id] == nil,
           let remote = Self.remotePosterURL(detail.item.posterURL) {
            map[detail.item.id] = remote
        }
        for (id, detail) in detailCache where map[id] == nil {
            if let remote = Self.remotePosterURL(detail.item.posterURL) { map[id] = remote }
        }
        for entry in serverWatchHistory where map[entry.item.id] == nil {
            if let remote = Self.remotePosterURL(entry.item.posterURL) { map[entry.item.id] = remote }
        }
        for item in watchHistory where map[item.id] == nil {
            if let remote = Self.remotePosterURL(item.posterURL) { map[item.id] = remote }
        }
        for item in bookmarks where map[item.id] == nil {
            if let remote = Self.remotePosterURL(item.posterURL) { map[item.id] = remote }
        }
        for item in catalogItems where map[item.id] == nil {
            if let remote = Self.remotePosterURL(item.posterURL) { map[item.id] = remote }
        }
        return map
    }

    private func remotePosterURL(forTitleId titleId: String) -> URL? {
        if let cached = offlineRemotePosterByTitleId[titleId],
           let remote = Self.remotePosterURL(cached) {
            return remote
        }
        if let detail = activeDetail, detail.item.id == titleId,
           let remote = Self.remotePosterURL(detail.item.posterURL) {
            return remote
        }
        if let detail = detailCache[titleId],
           let remote = Self.remotePosterURL(detail.item.posterURL) {
            return remote
        }
        if let rec = downloadManager.offlineTitles.first(where: { $0.id == titleId }),
           let remote = Self.remotePosterURL(rec.detailSnapshot.item.posterURL) {
            return remote
        }
        if let entry = serverWatchHistory.first(where: { $0.item.id == titleId }),
           let remote = Self.remotePosterURL(entry.item.posterURL) {
            return remote
        }
        if let item = bookmarks.first(where: { $0.id == titleId }),
           let remote = Self.remotePosterURL(item.posterURL) {
            return remote
        }
        return nil
    }

    /// Постер для записи прогресса: для локальных файлов офлайн-постера предпочитаем удалённый URL,
    /// чтобы после удаления офлайн-версии полка «Продолжить просмотр» не теряла постер.
    private func resolvedProgressPosterURL(for tab: TabSession) -> URL? {
        if let poster = tab.posterURL, poster.isFileURL {
            // Пока офлайн-постер реально есть на диске — сохраняем локальный (работает и без сети).
            if FileManager.default.fileExists(atPath: poster.path) {
                return poster
            }
            return remotePosterURL(forTitleId: tab.titleId) ?? poster
        }
        return tab.posterURL ?? remotePosterURL(forTitleId: tab.titleId)
    }

    private func hasStaleProgressPoster(in records: [WatchProgressRecord]) -> Bool {
        records.contains { rec in
            guard let poster = rec.posterURL, poster.isFileURL else { return false }
            return !FileManager.default.fileExists(atPath: poster.path)
        }
    }

    private func sanitizeStaleProgressPosters() {
        var remoteMap = knownRemotePosterMap()
        // Для уже удалённых до запуска приложения офлайн-тайтлов пробуем восстановить удалённый постер
        // из локального дискового кэша деталей страницы (без сетевых запросов).
        for rec in continueWatching where remoteMap[rec.titleId] == nil {
            guard let poster = rec.posterURL, poster.isFileURL,
                  !FileManager.default.fileExists(atPath: poster.path) else { continue }
            guard let disk = Self.loadDetailFromDiskCache(titleId: rec.titleId),
                  let remote = Self.remotePosterURL(disk.item.posterURL) else { continue }
            remoteMap[rec.titleId] = remote
            if detailCache[rec.titleId] == nil {
                detailCache[rec.titleId] = disk
            }
        }
        guard !remoteMap.isEmpty else { return }
        Task { [weak self] in
            guard let self else { return }
            let changed = await self.progressStore.replaceFilePosters(remoteByTitleId: remoteMap)
            if changed > 0 {
                await self.refreshContinueWatching()
            }
        }
    }

    public func refreshContinueWatching() async {
        let items = await progressStore.continueWatchingItems(autoHideCompleted: config.player.autoHideCompleted)
        if self.continueWatching != items {
            self.continueWatching = items
        }
        if hasStaleProgressPoster(in: items) {
            sanitizeStaleProgressPosters()
        }
        let nextPending = await progressStore.pendingSyncItems().count
        if self.pendingSyncCount != nextPending {
            self.pendingSyncCount = nextPending
        }
    }

    public func flushOfflineProgressQueue() async {
        guard isAuthenticated else { return }
        let client = catalogClient
        _ = await progressStore.flushPendingSync { item in
            try await client.syncProgress(item)
        }
        self.pendingSyncCount = await progressStore.pendingSyncItems().count
    }

    /// Двусторонняя синхронизация (RezkaGlass → HDRezka `/ajax/send_save/`):
    /// отправляет текущую серию, сезон, озвучку и секунду остановки на сервер HDRezka (с защитой от спама)
    /// и сразу обновляет локальное отображение серверной истории `/continue/`.
    private func pushEpisodeProgressToRezkaServer(
        tab: TabSession,
        positionSeconds: Double,
        durationSeconds: Double,
        force: Bool
    ) async {
        // Синхронизируем прогресс и с онлайн, и с офлайн-вкладок:
        // при наличии сети прогресс сразу уходит на HDRezka и в «Историю», а без сети безопасно остаётся в pendingSync.
        guard isAuthenticated else { return }
        let syncKey = "\(tab.selectedDubbingId ?? "0")|\(tab.season)|\(tab.episode)"
        let now = Date()
        if let prev = lastServerProgressSyncByTitle[tab.titleId] {
            let minInterval: TimeInterval = force ? 12 : 45
            if prev.key == syncKey && now.timeIntervalSince(prev.at) < minInterval {
                return
            }
        }
        lastServerProgressSyncByTitle[tab.titleId] = (syncKey, now)

        let item = PendingProgressSyncItem(
            titleId: tab.titleId,
            season: tab.season,
            episode: tab.episode,
            dubbingId: tab.selectedDubbingId,
            positionSeconds: max(0, positionSeconds),
            durationSeconds: max(0, durationSeconds)
        )
        do {
            try await catalogClient.syncProgress(item)
            await flushOfflineProgressQueue()
            updateInMemoryServerHistoryEntry(for: tab)
        } catch {
            // При временной ошибке сети запись уже лежит в pendingSync `WatchProgressStore` и дошлётся позже.
        }
    }

    private func updateInMemoryServerHistoryEntry(for tab: TabSession) {
        let watchedInfo = tab.contentType.isEpisodic
            ? "\(tab.season) сезон \(tab.episode) серия"
            : "Просмотрено"
        if let idx = serverWatchHistory.firstIndex(where: { $0.item.id == tab.titleId }) {
            let old = serverWatchHistory[idx]
            let newDub = tab.selectedDubbingName ?? old.dubbingName
            if idx == 0,
               old.watchedInfo == watchedInfo,
               old.dubbingName == newDub,
               old.watchDateText == "сегодня" {
                return
            }
            let updated = ServerWatchHistoryEntry(
                id: old.id,
                item: old.item,
                watchedInfo: watchedInfo,
                dubbingName: newDub,
                watchDateText: "сегодня",
                season: tab.contentType.isEpisodic ? tab.season : old.season,
                episode: tab.contentType.isEpisodic ? tab.episode : old.episode,
                removeSaveId: old.removeSaveId,
                newEpisodesCount: old.newEpisodesCount,
                newEpisodesText: old.newEpisodesText
            )
            serverWatchHistory.remove(at: idx)
            serverWatchHistory.insert(updated, at: 0)
            if idx != 0 {
                watchHistory = serverWatchHistory.map(\.item)
            }
        }
    }

    /// Двусторонняя синхронизация (HDRezka `/continue/` и страница тайтла → RezkaGlass):
    /// сравнивает локальный прогресс на этом Mac с серверной позицией HDRezka (Android/iOS/веб)
    /// и подтягивает более свежую серию/сезон/озвучку при открытии тайтла.
    private func applyServerResumePositionIfNewer(session: TabSession, detail: MediaDetail) async -> TabSession {
        guard !offlineTabIDs.contains(session.id) else { return session }
        let localRecord = await progressStore.latestRecord(forTitleId: session.titleId)
        let serverEntry = serverWatchHistory.first(where: { $0.item.id == session.titleId })

        let serverSeason: Int? = serverEntry?.season ?? detail.initialStreamSeason
        let serverEpisode: Int? = serverEntry?.episode ?? detail.initialStreamEpisode

        var targetSeason = session.season
        var targetEpisode = session.episode
        var targetTimestamp = session.playbackTimestamp
        var targetDubId = session.selectedDubbingId
        var targetDubName = session.selectedDubbingName
        var shouldUpdate = false

        // 1. Сначала применяем локальный сохранённый прогресс, если вкладка только что открыта (timestamp < 1)
        if targetTimestamp < 1, let local = localRecord {
            targetSeason = local.season
            targetEpisode = local.episode
            targetTimestamp = local.resumePosition(rollbackSeconds: config.player.resumeRollbackSeconds)
            if targetDubId == nil {
                targetDubId = local.dubbingId
                targetDubName = local.dubbingName
            }
            shouldUpdate = true
        }

        // 2. Сравниваем с серверной серией HDRezka (/continue/ или активная серия на странице):
        //    если на сервере серия новее (например, смотрели на телефоне/в браузере) ИЛИ локального прогресса ещё не было —
        //    переключаемся на серверную серию и озвучку!
        if detail.isSeriesPlayer, let sSeason = serverSeason, let sEpisode = serverEpisode, sSeason > 0, sEpisode > 0 {
            let serverIsAhead = (sSeason > targetSeason) || (sSeason == targetSeason && sEpisode > targetEpisode)
            let noLocalProgress = (localRecord == nil && targetTimestamp < 1)
            if serverIsAhead || noLocalProgress {
                targetSeason = sSeason
                targetEpisode = sEpisode
                if serverIsAhead {
                    targetTimestamp = 0
                }
                if let sDubName = serverEntry?.dubbingName, !sDubName.isEmpty,
                   let matchedDub = detail.dubbings.first(where: {
                       $0.name.localizedCaseInsensitiveContains(sDubName) || sDubName.localizedCaseInsensitiveContains($0.name)
                   }) {
                    targetDubId = matchedDub.id
                    targetDubName = matchedDub.name
                } else if targetDubId == nil, let activeDubId = detail.activeDubbingId,
                          let activeDub = detail.dubbings.first(where: { $0.id == activeDubId }) {
                    targetDubId = activeDub.id
                    targetDubName = activeDub.name
                }
                shouldUpdate = true
            }
        }

        if shouldUpdate {
            tabManager.updatePlaybackState(
                tabID: session.id,
                timestamp: targetTimestamp,
                dubbingId: targetDubId,
                dubbingName: targetDubName,
                season: targetSeason,
                episode: targetEpisode,
                persistToDisk: false
            )
            return tabManager.tabs.first(where: { $0.id == session.id }) ?? session
        }
        return session
    }

    private func enrichRatingsInBackground(for items: [MediaItem]) {
        guard !items.isEmpty else { return }
        var immediateChanged = false
        var remoteCandidates: [MediaItem] = []
        for item in items {
            if let embedded = item.embeddedRatings, !embedded.isEmpty {
                if ratingsByTitleId[item.id] != embedded {
                    ratingsByTitleId[item.id] = embedded
                    immediateChanged = true
                }
            } else if ratingsByTitleId[item.id] == nil {
                remoteCandidates.append(item)
            }
        }
        if immediateChanged {
            pruneRatingsCacheIfNeeded()
            ratingsVersion &+= 1
        }

        // Тайтлы со встроенным рейтингом сохраняем в SQLite тихо в фоне без повторного обновления UI
        let embeddedItems = items.filter { $0.embeddedRatings?.isEmpty == false }
        if !embeddedItems.isEmpty {
            Task.detached(priority: .background) { [ratingsService] in
                for item in embeddedItems {
                    if let emb = item.embeddedRatings {
                        await ratingsService.ingestEmbeddedRating(emb, for: item)
                    }
                }
            }
        }

        guard !remoteCandidates.isEmpty, config.ratings.enabled else { return }
        Task.detached(priority: .utility) { [ratingsService] in
            let enriched = await ratingsService.enrichBatch(remoteCandidates)
            guard !enriched.isEmpty else { return }
            await MainActor.run {
                var changed = false
                for (id, pair) in enriched where self.ratingsByTitleId[id] != pair {
                    self.ratingsByTitleId[id] = pair
                    changed = true
                }
                if changed {
                    self.pruneRatingsCacheIfNeeded()
                    self.ratingsVersion &+= 1
                }
            }
        }
    }

    private func pruneRatingsCacheIfNeeded() {
        guard ratingsByTitleId.count > 2400 else { return }
        var protectedIds = Set(catalogItems.map(\.id))
        protectedIds.formUnion(newestItems.map(\.id))
        protectedIds.formUnion(upcomingItems.map(\.id))
        protectedIds.formUnion(bookmarks.map(\.id))
        protectedIds.formUnion(tabManager.tabs.map(\.titleId))
        for key in ratingsByTitleId.keys where !protectedIds.contains(key) {
            ratingsByTitleId.removeValue(forKey: key)
            if ratingsByTitleId.count <= 1800 { break }
        }
    }

    // MARK: - Вкладки и мгновенная подстановка (<50 мс)

    public func openInTab(_ item: MediaItem, activate: Bool = true) {
        clearOfflineModeForTitle(titleId: item.id)
        let prevActiveID = tabManager.activeTabID
        let session = tabManager.open(
            item: item,
            preferredQuality: config.player.preferredQuality,
            activate: activate
        )
        // Если activeTabID изменился, Combine-подписчик `$activeTabID` УЖЕ вызвал `rehydrateActiveTab(session)` ровно 1 раз.
        // Вызываем вручную только при повторном открытии уже активной вкладки.
        if activate && prevActiveID == session.id {
            rehydrateActiveTab(session)
        }
    }

    public func resumeProgress(
        _ record: WatchProgressRecord,
        autoPlay: Bool = true,
        enterFullscreen: Bool = false
    ) {
        let item = record.toMediaItem()
        clearOfflineModeForTitle(titleId: item.id)
        let session = tabManager.open(item: item, preferredQuality: config.player.preferredQuality, activate: false)
        let rollbackPos = record.resumePosition(rollbackSeconds: config.player.resumeRollbackSeconds)
        tabManager.updatePlaybackState(
            tabID: session.id,
            timestamp: rollbackPos,
            duration: record.durationSeconds,
            dubbingId: record.dubbingId,
            dubbingName: record.dubbingName,
            season: record.season,
            episode: record.episode
        )
        suppressNextActiveTabAutoRehydrate = true
        tabManager.selectTab(id: session.id)
        suppressNextActiveTabAutoRehydrate = false
        if enterFullscreen {
            enterPlayerFullscreen()
        }
        rehydrateActiveTab(tabManager.activeTab ?? session, autoPlay: autoPlay)
    }

    public func openUpdateInTab(_ update: SeriesUpdateItem) {
        markUpdateSeen(id: update.id)
        let item = MediaItem(
            id: update.titleId,
            title: update.title,
            contentType: .series,
            pageURL: update.pageURL
        )
        clearOfflineModeForTitle(titleId: item.id)
        let session = tabManager.open(item: item, preferredQuality: config.player.preferredQuality, activate: false)
        tabManager.updatePlaybackState(tabID: session.id, timestamp: 0, season: update.seasonNumber)
        suppressNextActiveTabAutoRehydrate = true
        tabManager.selectTab(id: session.id)
        suppressNextActiveTabAutoRehydrate = false
        rehydrateActiveTab(tabManager.activeTab ?? session, autoPlay: false)
    }

    private func playerContextKey(for session: TabSession) -> String {
        "\(session.titleId)|\(session.season)|\(session.episode)|\(session.selectedDubbingId ?? "")"
    }

    // MARK: - Офлайн-загрузки (строго по 1 серии, без массового парсинга сезонов)

    public func setDownloadDirectory(_ url: URL?) {
        config.downloadDirectoryPath = url?.path
        try? config.save()
        downloadManager.reloadForCurrentDirectory()
        // Если сейчас открыта офлайн-вкладка тайтла, которого нет в новой папке — переводим её в онлайн-режим
        if let activeId = tabManager.activeTabID,
           offlineTabIDs.contains(activeId),
           let activeTab = tabManager.activeTab,
           downloadManager.offlineRecord(for: activeTab.titleId) == nil {
            offlineTabIDs.remove(activeId)
            loadedPlayerTabID = nil
            loadedPlayerContextKey = nil
            rehydrateActiveTab(activeTab, autoPlay: false)
        }
    }

    public func openOfflineTitle(_ record: OfflineTitleRecord, activate: Bool = true) {
        let offlineDetail = record.toOfflineMediaDetail()
        let existingTab = tabManager.tabs.first(where: { $0.titleId == record.id })
        let validEpisodes = record.episodes.filter(\.fileExistsOnDisk)
        let firstEp = validEpisodes.first

        // Сохраняем текущую серию, если вкладка уже открыта и эта серия скачана;
        // иначе сначала проверяем серверную историю (если смотрели онлайн), а потом фолбэчим на первую скачанную.
        let chosenEp: DownloadedEpisodeRecord? = {
            if let existingTab {
                if let exact = record.findDownloadedEpisode(
                    season: existingTab.season,
                    episode: existingTab.episode,
                    dubbingId: existingTab.selectedDubbingId
                ) {
                    return exact
                }
                if let anyDub = record.findDownloadedEpisode(
                    season: existingTab.season,
                    episode: existingTab.episode,
                    dubbingId: nil
                ) {
                    return anyDub
                }
            }
            if let srv = serverWatchHistory.first(where: { $0.item.id == record.id }),
               let s = srv.season, let e = srv.episode,
               let matched = record.findDownloadedEpisode(season: s, episode: e, dubbingId: nil) {
                return matched
            }
            return firstEp
        }()

        let session = tabManager.open(
            item: offlineDetail.item,
            preferredQuality: chosenEp?.quality ?? config.player.preferredQuality,
            activate: false
        )
        offlineTabIDs.insert(session.id)
        if let chosenEp {
            let preserveTimestamp = (existingTab?.season == chosenEp.season && existingTab?.episode == chosenEp.episode)
                ? session.playbackTimestamp
                : 0
            tabManager.updatePlaybackState(
                tabID: session.id,
                timestamp: preserveTimestamp,
                dubbingId: chosenEp.dubbingId,
                dubbingName: chosenEp.dubbingName,
                season: chosenEp.season,
                episode: chosenEp.episode,
                persistToDisk: false
            )
        }
        if activate {
            tabManager.selectTab(id: session.id)
        }
    }

    public func switchActiveOfflineTabToOnline() {
        guard let session = tabManager.activeTab else { return }
        offlineTabIDs.remove(session.id)
        loadedPlayerTabID = nil
        loadedPlayerContextKey = nil
        rehydrateActiveTab(session, autoPlay: false)
    }

    public func downloadSingleEpisode(
        detail: MediaDetail,
        season: Int,
        episode: Int,
        episodeTitle: String? = nil
    ) {
        let activeTab = tabManager.activeTab
        let dubId = activeTab?.selectedDubbingId ?? detail.activeDubbingId ?? detail.dubbings.first?.id ?? "111"
        let dubTrack = detail.dubbings.first(where: { $0.id == dubId })
        let dubName = dubTrack?.name ?? activeTab?.selectedDubbingName ?? "Основная озвучка"
        let quality = activeTab?.selectedQuality ?? config.player.preferredQuality
        let cacheKey = "\(detail.item.id)|\(dubId)|\(season)|\(episode)"
        let preCached: StreamBundle? = {
            if let entry = streamBundleCache[cacheKey], Date().timeIntervalSince(entry.cachedAt) < 1800 {
                return entry.bundle
            }
            if !detail.isSeriesPlayer, detail.initialStream != nil,
               (dubId == (detail.activeDubbingId ?? detail.dubbings.first?.id)) {
                return detail.initialStream
            }
            if detail.isSeriesPlayer, detail.initialStream != nil,
               detail.initialStreamSeason == season, detail.initialStreamEpisode == episode,
               (dubId == (detail.activeDubbingId ?? detail.dubbings.first?.id)) {
                return detail.initialStream
            }
            return nil
        }()

        downloadManager.enqueueSingleDownload(
            detail: detail,
            season: season,
            episode: episode,
            episodeTitle: episodeTitle,
            dubbingId: dubId,
            dubbingName: dubName,
            dubTrack: dubTrack,
            quality: quality,
            preResolvedBundle: preCached,
            preferredCDNHost: preferredCDNHost
        )
    }

    public func downloadActiveEpisodeOrMovie() {
        guard let detail = activeDetail, let session = tabManager.activeTab else { return }
        let s = detail.isSeriesPlayer ? session.season : 1
        let e = detail.isSeriesPlayer ? session.episode : 1
        let epTitle = detail.seasons
            .first(where: { $0.number == s })?
            .episodes.first(where: { $0.episode == e })?.title
        downloadSingleEpisode(detail: detail, season: s, episode: e, episodeTitle: epTitle)
    }

    /// Ставит в последовательную очередь (строго 1 файл за раз, пауза 4.5с между запросами) все серии выбранного сезона.
    public func downloadSeason(detail: MediaDetail, season: SeasonInfo) {
        for ep in season.episodes {
            downloadSingleEpisode(
                detail: detail,
                season: ep.season,
                episode: ep.episode,
                episodeTitle: ep.title
            )
        }
    }

    /// Явный запуск воспроизведения на текущей вкладке (по клику на «Смотреть», кнопку Play, Пробел или выбор серии).
    /// Видео НЕ подгружается фоном при простом открытии страницы тайтла — только по команде пользователя.
    public func startActiveTabPlayback() {
        guard let session = tabManager.activeTab,
              let detail = activeDetail,
              !isActiveDetailPlaceholder else { return }
        if player.currentStreamURL != nil && loadedPlayerTabID == session.id {
            player.setPaused(false)
            return
        }
        isStartingPlayback = true
        let normalized = normalizeSessionSeasonIfNeeded(session, detail: detail)
        loadedPlayerTabID = normalized.id
        loadedPlayerContextKey = playerContextKey(for: normalized)
        loadStreamForSession(normalized, detail: detail, autoPlay: true)
        detectIntroOutroIfNeeded(duration: max(normalized.duration, player.duration, 1440))
    }

    private func pruneInMemoryTitleCaches() {
        let openTitleIDs = Set(tabManager.tabs.map(\.titleId))
        if detailCache.count > 72 {
            for key in detailCache.keys where !openTitleIDs.contains(key) {
                detailCache.removeValue(forKey: key)
                if detailCache.count <= 60 { break }
            }
        }
        if imdbRecommendationsCache.count > 72 {
            for key in imdbRecommendationsCache.keys where !openTitleIDs.contains(key) {
                imdbRecommendationsCache.removeValue(forKey: key)
                if imdbRecommendationsCache.count <= 60 { break }
            }
        }
        if streamBundleCache.count > 32 {
            streamBundleCache.removeAll(keepingCapacity: true)
        }
    }

    private func rehydrateActiveTab(_ session: TabSession, autoPlay: Bool = false) {
        pruneInMemoryTitleCaches()
        // Офлайн-режим: 0 сетевых запросов к HDRezka, только скачанные озвучки и серии, без рекомендаций и комментариев!
        if offlineTabIDs.contains(session.id),
           let offlineRec = downloadManager.offlineRecord(for: session.titleId) {
            detailLoadTask?.cancel()
            streamLoadTask?.cancel()
            skipDetectTask?.cancel()
            cancelPendingCommentsLoad(resetPagination: true)
            isLoadingDetail = false
            isStartingPlayback = autoPlay
            streamDiagnosis = nil
            triedFallbackURLs.removeAll()

            let offlineDetail = offlineRec.toOfflineMediaDetail(preferredDubbingId: session.selectedDubbingId)
            self.activeDetail = offlineDetail
            self.imdbRecommendations = []
            let normalized = normalizeSessionSeasonIfNeeded(session, detail: offlineDetail)
            if autoPlay {
                loadedPlayerTabID = session.id
                loadedPlayerContextKey = playerContextKey(for: normalized)
                loadStreamForSession(normalized, detail: offlineDetail, autoPlay: true)
            } else {
                loadedPlayerTabID = nil
                loadedPlayerContextKey = nil
                player.stopForIdle(preserveTime: normalized.playbackTimestamp, preserveDuration: normalized.duration)
                // Синхронизация онлайн ↔ офлайн: подтягиваем последнюю просмотренную серию и таймкод из единого progressStore
                let tabID = session.id
                let titleID = session.titleId
                detailLoadTask = Task { [weak self] in
                    guard let self else { return }
                    guard let local = await self.progressStore.latestRecord(forTitleId: titleID),
                          let matched = offlineRec.findDownloadedEpisode(
                            season: local.season,
                            episode: local.episode,
                            dubbingId: local.dubbingId
                          ) ?? offlineRec.findDownloadedEpisode(
                            season: local.season,
                            episode: local.episode,
                            dubbingId: nil
                          ) else {
                        return
                    }
                    guard !Task.isCancelled, self.tabManager.activeTabID == tabID else { return }
                    let resumePos = local.resumePosition(rollbackSeconds: self.config.player.resumeRollbackSeconds)
                    let currentTab = self.tabManager.tabs.first(where: { $0.id == tabID })
                    let isAheadOrNew = (currentTab == nil)
                        || (matched.season > currentTab!.season)
                        || (matched.season == currentTab!.season && matched.episode > currentTab!.episode)
                        || (matched.season == currentTab!.season && matched.episode == currentTab!.episode && currentTab!.playbackTimestamp < 1 && resumePos > 1)
                    if isAheadOrNew {
                        self.tabManager.updatePlaybackState(
                            tabID: tabID,
                            timestamp: resumePos,
                            duration: local.durationSeconds,
                            dubbingId: matched.dubbingId,
                            dubbingName: matched.dubbingName,
                            season: matched.season,
                            episode: matched.episode,
                            persistToDisk: false
                        )
                        self.activeDetail = offlineRec.toOfflineMediaDetail(preferredDubbingId: matched.dubbingId)
                        if self.player.currentStreamURL == nil {
                            self.player.stopForIdle(preserveTime: resumePos, preserveDuration: local.durationSeconds)
                        }
                    }
                }
            }
            return
        }
        let newContextKey = playerContextKey(for: session)
        let isSameLoadedSession = (loadedPlayerTabID == session.id
            && loadedPlayerContextKey == newContextKey
            && player.currentStreamURL != nil)

        // Возврат в ту же вкладку (например, после просмотра Истории/Каталога):
        // сохраняем текущее состояние плеера без паузы и без перезагрузки потока!
        if isSameLoadedSession, let cached = detailCache[session.titleId] {
            self.activeDetail = cached
            if self.activeStreamBundle == nil {
                self.activeStreamBundle = cached.initialStream
            }
            if autoPlay && !player.isPlaying {
                player.setPaused(false)
            }
            return
        }

        // Перед уходом на другую вкладку сохраняем точную секунду предыдущей вкладки без синхронного glReadPixels
        // (синхронное чтение кадра из OpenGL блокировало MainActor и GPU на 50–300 мс при каждом переключении вкладок).
        if let prevTabID = loadedPlayerTabID,
           prevTabID != session.id,
           player.currentStreamURL != nil,
           player.currentTime > 0.5 {
            tabManager.updatePlaybackState(
                tabID: prevTabID,
                timestamp: player.currentTime,
                duration: player.duration,
                persistToDisk: false
            )
        }

        if isStartingPlayback != autoPlay {
            isStartingPlayback = autoPlay
        }
        if autoPlay {
            loadedPlayerTabID = session.id
            loadedPlayerContextKey = newContextKey
        } else {
            loadedPlayerTabID = nil
            loadedPlayerContextKey = nil
            player.stopForIdle(preserveTime: session.playbackTimestamp, preserveDuration: session.duration)
        }

        // Отменяем любые старые фоновые загрузки предыдущей вкладки
        detailLoadTask?.cancel()
        streamLoadTask?.cancel()
        skipDetectTask?.cancel()
        imdbRecsTask?.cancel()
        imdbRecsTask = nil
        imdbRecsToken = UUID()
        cancelPendingCommentsLoad(resetPagination: true)
        lastSkipDetectKey = nil
        if !activeSkipSegments.isEmpty {
            activeSkipSegments = []
        }
        if visibleSkipPromptID != nil {
            visibleSkipPromptID = nil
        }

        let cachedDetail: MediaDetail? = {
            if let mem = detailCache[session.titleId] {
                return mem
            }
            // Мгновенное чтение (~0.25 мс с SSD) локального дискового кэша ДО показа скелетона —
            // устраняет двойную перерисовку страницы и вспышку «Загрузка информации...» при переключении вкладок.
            if let disk = Self.loadDetailFromDiskCache(titleId: session.titleId) {
                detailCache[session.titleId] = disk
                return disk
            }
            return nil
        }()

        if autoPlay {
            player.prepareForTabSwitch(
                targetTime: session.playbackTimestamp,
                targetDuration: session.duration,
                stopCurrent: true
            )
            let defaultPreset = config.enhancements.preset(for: session.contentType)
            if player.activePreset != defaultPreset || player.activeInterpolation != config.enhancements.frameInterpolation {
                player.applyEnhancement(preset: defaultPreset, interpolation: config.enhancements.frameInterpolation)
            }
        }
        if streamDiagnosis != nil {
            streamDiagnosis = nil
        }
        triedFallbackURLs.removeAll()

        if let cached = cachedDetail {
            if isLoadingDetail { isLoadingDetail = false }
            self.activeDetail = cached
            self.activeStreamBundle = cached.initialStream
            if session.posterURL == nil, let poster = cached.item.posterURL {
                tabManager.updateMetadata(
                    tabID: session.id,
                    title: cached.item.title,
                    originalTitle: cached.item.originalTitle,
                    posterURL: poster,
                    year: cached.item.year
                )
            }
            if cached.isPremiumAccountDetected {
                self.isPremiumAccount = true
            }
            loadInitialReviewsIfNeeded(for: cached)
            loadIMDbRecommendations(for: cached)
            Task { @MainActor [weak self] in
                guard let self, self.tabManager.activeTabID == session.id else { return }
                let syncedSession = await self.applyServerResumePositionIfNewer(session: session, detail: cached)
                let normalizedSession = self.normalizeSessionSeasonIfNeeded(syncedSession, detail: cached)
                if autoPlay {
                    self.loadedPlayerTabID = normalizedSession.id
                    self.loadedPlayerContextKey = self.playerContextKey(for: normalizedSession)
                    self.loadStreamForSession(normalizedSession, detail: cached, autoPlay: true)
                    self.detectIntroOutroIfNeeded(duration: max(normalizedSession.duration, self.player.duration, 1440))
                } else {
                    if !self.offlineTabIDs.contains(session.id),
                       let unreleasedDiag = self.makeUnreleasedDiagnosis(for: cached) {
                        self.streamDiagnosis = unreleasedDiag
                    }
                    if self.player.currentStreamURL != nil
                        || abs(self.player.currentTime - normalizedSession.playbackTimestamp) >= 0.5
                        || abs(self.player.duration - normalizedSession.duration) >= 0.5 {
                        self.player.stopForIdle(preserveTime: normalizedSession.playbackTimestamp, preserveDuration: normalizedSession.duration)
                    }
                }
            }
            return
        }

        let placeholderItem = MediaItem(
            id: session.titleId,
            title: session.title,
            originalTitle: session.originalTitle,
            year: session.year,
            contentType: session.contentType,
            posterURL: session.posterURL,
            pageURL: session.pageURL,
            embeddedRatings: ratingsByTitleId[session.titleId]
        )
        self.activeDetail = MediaDetail(
            item: placeholderItem,
            description: AppState.placeholderDetailDescription,
            dubbings: [],
            seasons: []
        )

        let loadToken = UUID()
        activeDetailLoadToken = loadToken
        isLoadingDetail = true
        detailLoadTask = Task {
            defer {
                if self.activeDetailLoadToken == loadToken {
                    self.isLoadingDetail = false
                }
            }
            do {
                let detail = try await catalogClient.fetchDetail(for: session.pageURL)
                guard !Task.isCancelled, self.activeDetailLoadToken == loadToken else { return }
                Self.saveDetailToDiskCache(detail)
                self.detailCache[session.titleId] = detail
                if !self.likedRecommendationKeys.isEmpty || !self.dismissedRecommendationKeys.isEmpty {
                    if let orig = detail.item.originalTitle, !orig.isEmpty {
                        for part in orig.components(separatedBy: CharacterSet(charactersIn: "/|")) {
                            self.linkIMDbTitleToRezkaItem(recTitle: part, rezkaItem: detail.item)
                        }
                    }
                    self.linkIMDbTitleToRezkaItem(recTitle: detail.item.title, rezkaItem: detail.item)
                }
                // Синхронизируем офлайн-снимок ТОЛЬКО при реальном онлайн-открытии страницы тайтла
                self.downloadManager.syncOnlineDetailMetadata(detail)
                // Пассивно запоминаем imdbId открытого тайтла в дисковый кэш для мгновенного поиска рекомендаций IMDb
                if let imdbId = detail.imdbId, !imdbId.isEmpty {
                    if self.recSeedsDiskCache.isEmpty {
                        self.recSeedsDiskCache = Self.loadRecSeedsDiskCache()
                    }
                    let existing = self.recSeedsDiskCache[detail.item.id]
                    self.recSeedsDiskCache[detail.item.id] = CachedSeedRecommendations(
                        imdbId: imdbId,
                        imdbRecs: existing?.imdbRecs ?? [],
                        aniListRecs: existing?.aniListRecs ?? [],
                        cachedAt: Date()
                    )
                    Self.saveRecSeedsDiskCache(self.recSeedsDiskCache)
                }
                self.tabManager.updateMetadata(
                    tabID: session.id,
                    title: detail.item.title,
                    originalTitle: detail.item.originalTitle,
                    posterURL: detail.item.posterURL,
                    year: detail.item.year
                )
                if let rating = detail.item.embeddedRatings {
                    if self.ratingsByTitleId[session.titleId] != rating {
                        self.ratingsByTitleId[session.titleId] = rating
                        self.ratingsVersion &+= 1
                    }
                    await ratingsService.ingestEmbeddedRating(rating, for: detail.item)
                }
                if self.tabManager.activeTabID == session.id {
                    self.activeDetail = detail
                    self.activeStreamBundle = detail.initialStream
                    if detail.isPremiumAccountDetected {
                        self.isPremiumAccount = true
                    }
                    let serverWatched = detail.releasedEpisodes
                        .filter(\.isWatchedOnServer)
                        .map { (season: $0.season, episode: $0.episode) }
                    self.markEpisodesWatchedBatch(titleId: detail.item.id, episodes: serverWatched)
                    self.loadInitialReviewsIfNeeded(for: detail)
                    self.loadIMDbRecommendations(for: detail)

                    let defaultDubId = detail.activeDubbingId ?? detail.dubbings.first?.id
                    let defaultDub = detail.dubbings.first(where: { $0.id == defaultDubId }) ?? detail.dubbings.first
                    if session.selectedDubbingId == nil, let defaultDub {
                        tabManager.updatePlaybackState(
                            tabID: session.id,
                            timestamp: session.playbackTimestamp,
                            dubbingId: defaultDub.id,
                            dubbingName: defaultDub.name
                        )
                    }
                    let syncedSession = await self.applyServerResumePositionIfNewer(
                        session: self.tabManager.activeTab ?? session,
                        detail: detail
                    )
                    let latestSession = self.normalizeSessionSeasonIfNeeded(syncedSession, detail: detail)
                    if autoPlay {
                        self.loadedPlayerTabID = latestSession.id
                        self.loadedPlayerContextKey = self.playerContextKey(for: latestSession)
                        self.loadStreamForSession(latestSession, detail: detail, autoPlay: true)
                        self.detectIntroOutroIfNeeded(duration: max(latestSession.duration, self.player.duration, 1440))
                    } else {
                        if !self.offlineTabIDs.contains(session.id),
                           let unreleasedDiag = self.makeUnreleasedDiagnosis(for: detail) {
                            self.streamDiagnosis = unreleasedDiag
                        }
                        // Не подгружаем видеопоток фоном при простом открытии страницы тайтла — старт только по клику Play!
                        self.player.stopForIdle(preserveTime: latestSession.playbackTimestamp, preserveDuration: latestSession.duration)
                    }
                }
            } catch let error as CatalogClientError {
                if case .antiBotChallenge(let url) = error {
                    self.antiBotChallengeURL = url
                } else {
                    self.statusBanner = error.localizedDescription
                }
            } catch is CancellationError {
                return
            } catch let urlErr as URLError where urlErr.code == .cancelled {
                return
            } catch {
                self.statusBanner = "Не удалось открыть страницу тайтла: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Бесшовное переключение качества, озвучки и серий

    public func switchQuality(_ quality: StreamQuality) {
        guard let tabID = tabManager.activeTabID else { return }
        let exactTimestamp = player.currentTime
        let wasPlaying = player.isPlaying
        tabManager.updatePlaybackState(tabID: tabID, timestamp: exactTimestamp, quality: quality)
        triedFallbackURLs.removeAll()
        streamDiagnosis = nil

        Task {
            let (ua, referer, cookie, _) = await catalogClient.playbackHTTPHeaders()
            let pageReferer = activeDetail?.item.pageURL.absoluteString ?? referer
            if let bundle = activeStreamBundle,
               let (resolvedQ, url) = bundle.resolveURL(for: quality, preferringHost: preferredCDNHost) {
                player.log("Выбрано качество \(resolvedQ.rawValue) (\(url.host ?? "cdn"))")
                player.loadStream(
                    url: url,
                    startTime: exactTimestamp,
                    subtitles: bundle.subtitles,
                    autoPlay: wasPlaying,
                    userAgent: url.isFileURL ? nil : ua,
                    referer: url.isFileURL ? nil : pageReferer,
                    cookieHeader: url.isFileURL ? nil : cookie
                )
            }
        }
    }

    public func switchDubbing(_ track: DubbingTrack) {
        guard let session = tabManager.activeTab, var detail = activeDetail else { return }
        let hadActiveStream = (player.currentStreamURL != nil || isStartingPlayback)
        let exactTimestamp = hadActiveStream ? player.currentTime : session.playbackTimestamp
        let wasPlaying = player.isPlaying
        tabManager.updatePlaybackState(
            tabID: session.id,
            timestamp: exactTimestamp,
            dubbingId: track.id,
            dubbingName: track.name
        )
        triedFallbackURLs.removeAll()
        streamDiagnosis = nil
        streamLoadTask?.cancel()

        // 1. Офлайн-вкладка: мгновенно переключаемся между скачанными озвучками на диске без сетевых запросов!
        if offlineTabIDs.contains(session.id),
           let offlineRec = downloadManager.offlineRecord(for: detail.item.id) {
            let offlineDetail = offlineRec.toOfflineMediaDetail(preferredDubbingId: track.id)
            self.activeDetail = offlineDetail
            let latestTab = tabManager.tabs.first(where: { $0.id == session.id }) ?? session
            let normalized: TabSession = {
                if !offlineDetail.isSeriesPlayer {
                    return latestTab
                }
                if offlineRec.findDownloadedEpisode(season: latestTab.season, episode: latestTab.episode, dubbingId: track.id) != nil {
                    return latestTab
                }
                if let firstForDub = offlineRec.episodes.first(where: { $0.dubbingId == track.id && $0.fileExistsOnDisk }) {
                    tabManager.updatePlaybackState(
                        tabID: latestTab.id,
                        timestamp: 0,
                        dubbingId: track.id,
                        dubbingName: track.name,
                        season: firstForDub.season,
                        episode: firstForDub.episode,
                        persistToDisk: false
                    )
                    return tabManager.tabs.first(where: { $0.id == latestTab.id }) ?? latestTab
                }
                return normalizeSessionSeasonIfNeeded(latestTab, detail: offlineDetail)
            }()

            if hadActiveStream || wasPlaying {
                self.loadedPlayerTabID = normalized.id
                self.loadedPlayerContextKey = playerContextKey(for: normalized)
                loadStreamForSession(normalized, detail: offlineDetail, autoPlay: wasPlaying)
            } else {
                player.stopForIdle(preserveTime: normalized.playbackTimestamp, preserveDuration: normalized.duration)
            }
            return
        }

        // 2. Онлайн-вкладка: если серия в новой озвучке уже скачана на диск и выбран режим «Авто» — играем локальный файл мгновенно!
        if (hadActiveStream || wasPlaying),
           let updatedTab = tabManager.tabs.first(where: { $0.id == session.id }),
           let offlineRec = downloadManager.offlineRecord(for: detail.item.id),
           let localEp = offlineRec.findDownloadedEpisode(
               season: detail.isSeriesPlayer ? updatedTab.season : 1,
               episode: detail.isSeriesPlayer ? updatedTab.episode : 1,
               dubbingId: track.id
           ),
           (updatedTab.selectedQuality == .auto || updatedTab.selectedQuality == localEp.quality) {
            self.loadedPlayerTabID = updatedTab.id
            self.loadedPlayerContextKey = playerContextKey(for: updatedTab)
            loadStreamForSession(updatedTab, detail: detail, autoPlay: wasPlaying)
            return
        }

        // 3. Онлайн-запрос к зеркалу: если видео ещё НЕ запускалось пользователем и это фильм без сезонов —
        // не будим libmpv в фоне раньше времени (поток загрузится при клике на «Смотреть»).
        if !hadActiveStream && !wasPlaying && !detail.isSeriesPlayer {
            return
        }

        streamLoadTask = Task {
            defer {
                if !hadActiveStream && !wasPlaying {
                    self.isStartingPlayback = false
                }
            }
            do {
                let (ua, referer, cookie, _) = await catalogClient.playbackHTTPHeaders()
                self.cachedPlaybackHeaders = (ua, referer, cookie)
                guard !Task.isCancelled, self.tabManager.activeTabID == session.id else { return }
                let pageReferer = detail.item.pageURL.absoluteString.isEmpty ? referer : detail.item.pageURL.absoluteString
                let fetchResult = try await catalogClient.fetchStreamWithSeasons(
                    titleId: detail.item.id,
                    translatorId: track.id,
                    dubbing: track,
                    isSeries: detail.isSeriesPlayer,
                    season: session.season,
                    episode: session.episode,
                    favs: detail.favsToken,
                    refererPageURL: detail.item.pageURL
                )
                guard !Task.isCancelled, self.tabManager.activeTabID == session.id else { return }

                if let updatedSeasons = fetchResult.updatedSeasons, !updatedSeasons.isEmpty {
                    detail.seasons = updatedSeasons
                    self.activeDetail = detail
                    self.detailCache[detail.item.id] = detail
                    if fetchResult.resolvedSeason != session.season || fetchResult.resolvedEpisode != session.episode {
                        tabManager.updatePlaybackState(
                            tabID: session.id,
                            timestamp: 0,
                            season: fetchResult.resolvedSeason,
                            episode: fetchResult.resolvedEpisode
                        )
                    }
                }

                let bundle = fetchResult.bundle
                let resolvedCacheKey = "\(detail.item.id)|\(track.id)|\(fetchResult.resolvedSeason)|\(fetchResult.resolvedEpisode)"
                self.streamBundleCache[resolvedCacheKey] = (bundle, Date())
                self.activeStreamBundle = bundle
                clampTabQualityToBundle(bundle, tabID: session.id)

                // Если пользователь просто выбрал озвучку до нажатия «Смотреть» — обновляем список сезонов/серий и кэш, НЕ запуская libmpv!
                guard hadActiveStream || wasPlaying else {
                    return
                }

                let targetQuality = tabManager.activeTab?.selectedQuality ?? session.selectedQuality
                let resumeAt = (fetchResult.resolvedSeason == session.season && fetchResult.resolvedEpisode == session.episode)
                    ? exactTimestamp
                    : 0

                if let (resolvedQ, url) = bundle.resolveURL(for: targetQuality, preferringHost: preferredCDNHost) {
                    if let currentTab = tabManager.tabs.first(where: { $0.id == session.id }) {
                        self.loadedPlayerTabID = currentTab.id
                        self.loadedPlayerContextKey = self.playerContextKey(for: currentTab)
                    }
                    self.isStartingPlayback = false
                    player.log("Поток озвучки «\(track.name)» в качестве \(resolvedQ.rawValue) (\(url.host ?? "cdn"))")
                    player.loadStream(
                        url: url,
                        startTime: resumeAt,
                        subtitles: bundle.subtitles,
                        autoPlay: wasPlaying,
                        userAgent: ua,
                        referer: pageReferer,
                        cookieHeader: cookie
                    )
                }
            } catch let error as CatalogClientError {
                if case .antiBotChallenge(let url) = error {
                    self.antiBotChallengeURL = url
                }
                if hadActiveStream || wasPlaying {
                    self.streamDiagnosis = await catalogClient.diagnoseStreamFailure(
                        streamURL: nil,
                        mpvError: error.localizedDescription
                    )
                }
            } catch {
                if hadActiveStream || wasPlaying {
                    self.streamDiagnosis = await catalogClient.diagnoseStreamFailure(
                        streamURL: nil,
                        mpvError: error.localizedDescription
                    )
                }
            }
        }
    }

    public func selectEpisode(season: Int, episode: Int) {
        cancelNextEpisodeCountdown(rememberDismissed: false)
        nextEpisodeTriggerAllowedAfter = Date().addingTimeInterval(3.5)
        skipDetectTask?.cancel()
        lastSkipDetectKey = nil
        activeSkipSegments = []
        visibleSkipPromptID = nil
        guard let session = tabManager.activeTab, let detail = activeDetail else { return }
        triedFallbackURLs.removeAll()
        streamDiagnosis = nil
        // Немедленно останавливаем старый поток и сбрасываем currentTime/duration до 0,
        // чтобы запоздалые тики/EOF от завершающейся серии не запустили повторный отсчёт для N+2.
        player.prepareForTabSwitch(targetTime: 0, targetDuration: 0, stopCurrent: true)
        tabManager.updatePlaybackState(tabID: session.id, timestamp: 0, season: season, episode: episode)
        if let updated = tabManager.activeTab {
            isStartingPlayback = true
            loadedPlayerTabID = updated.id
            loadedPlayerContextKey = playerContextKey(for: updated)
            loadStreamForSession(updated, detail: detail, autoPlay: true)
            detectIntroOutroIfNeeded(duration: max(updated.duration, player.duration, 1440))
            Task {
                await self.pushEpisodeProgressToRezkaServer(
                    tab: updated,
                    positionSeconds: 0,
                    durationSeconds: max(updated.duration, 0),
                    force: true
                )
            }
        }
        syncNowPlayingInfo()
    }

    public func previousEpisodeForActiveTab() -> EpisodeInfo? {
        guard let detail = activeDetail,
              let session = tabManager.activeTab ?? loadedPlayerTabID.flatMap({ id in tabManager.tabs.first(where: { $0.id == id }) }),
              (!detail.seasons.isEmpty || detail.isSeriesPlayer) else {
            return nil
        }
        return detail.previousEpisode(beforeSeason: session.season, episode: session.episode)
    }

    public func nextEpisodeForActiveTab() -> EpisodeInfo? {
        guard let detail = activeDetail,
              let session = tabManager.activeTab ?? loadedPlayerTabID.flatMap({ id in tabManager.tabs.first(where: { $0.id == id }) }),
              (!detail.seasons.isEmpty || detail.isSeriesPlayer) else {
            return nil
        }
        return detail.nextEpisode(afterSeason: session.season, episode: session.episode)
    }

    public func selectPreviousEpisode() {
        if let prev = previousEpisodeForActiveTab() {
            selectEpisode(season: prev.season, episode: prev.episode)
        } else {
            player.seekRelative(-config.player.seekStepSeconds)
        }
    }

    public func selectNextEpisode() {
        if let next = nextEpisodeForActiveTab() {
            selectEpisode(season: next.season, episode: next.episode)
        } else {
            player.seekRelative(config.player.seekStepSeconds)
        }
    }

    /// Извлекает/кэширует миниатюру серии (кадр на 30% видео) в минимальном качестве (`360p` mp4) для мгновенной загрузки.
    public func fetchEpisodeThumbnail(detail: MediaDetail, season: Int, episode: Int) async -> NSImage? {
        let titleId = detail.item.id
        let activeTab = tabManager.activeTab
        let translatorId = activeTab?.selectedDubbingId ?? detail.activeDubbingId ?? detail.dubbings.first?.id ?? "111"
        let dubTrack = detail.dubbings.first(where: { $0.id == translatorId })
        let client = self.catalogClient
        let isSeries = detail.isSeriesPlayer
        let favs = detail.favsToken
        let pageURL = detail.item.pageURL
        let preferredHost = self.preferredCDNHost
        // Известная примерная длительность серии позволяет пропустить лишний сетевой `asset.load(.duration)`!
        let approxDuration: Double = {
            if player.duration > 60 { return player.duration }
            if let text = detail.durationText,
               let mins = Int(text.components(separatedBy: CharacterSet.decimalDigits.inverted).joined()),
               mins > 1, mins < 300 {
                return Double(mins * 60)
            }
            return 0
        }()

        let localDownloadedURL: URL? = {
            guard let rec = downloadManager.offlineRecord(for: titleId) else { return nil }
            return (rec.findDownloadedEpisode(season: season, episode: episode, dubbingId: translatorId)
                ?? rec.findDownloadedEpisode(season: season, episode: episode, dubbingId: nil))?
                .localFileURL
        }()

        let streamCacheKey = "\(titleId)|\(translatorId)|s\(season)e\(episode)"
        let preCachedBundle: StreamBundle? = {
            if let entry = streamBundleCache[streamCacheKey], Date().timeIntervalSince(entry.cachedAt) < 1800 {
                return entry.bundle
            }
            return nil
        }()

        // Безопасность аккаунта HDRezka: НИКОГДА не отправляем фоновые POST `/ajax/get_cdn_series/`
        // ради генерации миниатюр серий — используем локальный скачанный `.mp4` (если серия скачана),
        // уже закэшированный поток или уже сохранённую дисковую миниатюру.
        return await EpisodeThumbnailCache.shared.thumbnail(
            titleId: titleId,
            season: season,
            episode: episode,
            approxDurationSeconds: approxDuration
        ) {
            if let localDownloadedURL {
                return (url: localDownloadedURL, headers: [:])
            }
            guard let resolvedBundle = preCachedBundle else {
                return nil
            }
            let (ua, referer, cookie, _) = await client.playbackHTTPHeaders()
            let pageReferer = pageURL.absoluteString.isEmpty ? referer : pageURL.absoluteString
            // Всегда берём самый минимальный битрейт (360p → 480p → 720p) и предпочитаем прямой `.mp4`
            // (один короткий HTTP Range-запрос вместо скачивания HLS-сегмента).
            let lowestFirst = resolvedBundle.sources.sorted { $0.quality < $1.quality }
            var pickedURL: URL?
            for src in lowestFirst {
                let candidates = src.allCandidateURLs
                if let mp4SameHost = candidates.first(where: {
                    $0.pathExtension.lowercased() == "mp4" && $0.host?.lowercased() == preferredHost?.lowercased()
                }) {
                    pickedURL = mp4SameHost
                    break
                }
                if let anyMP4 = candidates.first(where: { $0.pathExtension.lowercased() == "mp4" }) {
                    pickedURL = anyMP4
                    break
                }
            }
            if pickedURL == nil, let lowest = lowestFirst.first {
                pickedURL = lowest.preferredURL(preferringHost: preferredHost)
            }
            guard let url = pickedURL else { return nil }
            var headers: [String: String] = [:]
            if !ua.isEmpty { headers["User-Agent"] = ua }
            if !pageReferer.isEmpty { headers["Referer"] = pageReferer }
            if let cookie, !cookie.isEmpty { headers["Cookie"] = cookie }
            return (url, headers)
        }
    }

    private func detectIntroOutroIfNeeded(duration: Double) {
        guard duration >= 600,
              let detail = activeDetail,
              (!detail.seasons.isEmpty || detail.isSeriesPlayer),
              let tab = tabManager.activeTab ?? loadedPlayerTabID.flatMap({ id in tabManager.tabs.first(where: { $0.id == id }) }) else {
            return
        }
        let key = "\(detail.item.id)|s\(tab.season)|e\(tab.episode)"
        guard key != lastSkipDetectKey else { return }
        lastSkipDetectKey = key

        skipDetectTask?.cancel()
        skipDetectTask = Task {
            let detected = await introOutroDetector.detectSegments(
                titleId: detail.item.id,
                title: detail.item.title,
                originalTitle: detail.item.originalTitle,
                year: detail.item.year,
                contentType: detail.item.contentType,
                country: detail.item.country,
                season: tab.season,
                episode: tab.episode,
                durationSeconds: duration
            )
            guard !Task.isCancelled, self.lastSkipDetectKey == key else { return }
            self.activeSkipSegments = detected
            if !detected.isEmpty {
                let summary = detected.map { "\($0.kind.rawValue) \(Int($0.startSeconds))–\(Int($0.endSeconds))с" }.joined(separator: ", ")
                self.player.log("OP/ED детектор (\(detail.item.title) С\(tab.season)Е\(tab.episode)): \(summary)")
            }
        }
    }

    private func configureMediaKeys() {
        mediaKeys.onTogglePlayPause = { [weak self] in
            self?.player.togglePlayPause()
        }
        mediaKeys.onPlay = { [weak self] in
            self?.player.setPaused(false)
        }
        mediaKeys.onPause = { [weak self] in
            self?.player.setPaused(true)
        }
        mediaKeys.onPreviousTrack = { [weak self] in
            self?.selectPreviousEpisode()
        }
        mediaKeys.onNextTrack = { [weak self] in
            self?.selectNextEpisode()
        }
        mediaKeys.onSeekTo = { [weak self] seconds in
            self?.player.seek(to: seconds)
        }
        mediaKeys.configure()
    }

    private func syncNowPlayingInfo(
        isPlayingOverride: Bool? = nil,
        playbackRateOverride: Double? = nil,
        durationOverride: Double? = nil
    ) {
        let activeTab = tabManager.activeTab
            ?? loadedPlayerTabID.flatMap { id in tabManager.tabs.first(where: { $0.id == id }) }
        guard let tab = activeTab, player.currentStreamURL != nil else {
            mediaKeys.updateNowPlaying(
                title: nil,
                subtitle: nil,
                duration: 0,
                elapsedTime: 0,
                isPlaying: false,
                playbackRate: 1.0,
                hasPrevious: false,
                hasNext: false
            )
            return
        }
        let isPlayingNow = isPlayingOverride ?? player.isPlaying
        let rateNow = playbackRateOverride ?? player.playbackSpeed
        let durationNow = durationOverride ?? player.duration
        let isEpisodicNow = (activeDetail?.seasons.isEmpty == false) || (activeDetail?.isSeriesPlayer == true) || tab.contentType.isEpisodic
        let subtitle: String? = isEpisodicNow
            ? "Сезон \(tab.season) · Серия \(tab.episode)" + (tab.selectedDubbingName.map { " · \($0)" } ?? "")
            : tab.selectedDubbingName
        let posterURL = tab.posterURL ?? activeDetail?.item.posterURL
        let cachedPoster = posterURL.flatMap { PosterImageCache.shared.cachedImage(for: $0, maxPixelSize: 512) }
        mediaKeys.updateNowPlaying(
            title: tab.title,
            subtitle: subtitle,
            artworkURL: posterURL,
            artworkImage: cachedPoster,
            duration: durationNow,
            elapsedTime: player.currentTime,
            isPlaying: isPlayingNow,
            playbackRate: rateNow,
            hasPrevious: previousEpisodeForActiveTab() != nil,
            hasNext: nextEpisodeForActiveTab() != nil
        )
        if let posterURL, cachedPoster == nil {
            Task { [weak self] in
                let loaded = await PosterImageCache.shared.image(for: posterURL, maxPixelSize: 512)
                guard loaded != nil, let self else { return }
                self.syncNowPlayingInfo()
            }
        }
    }

    private func triggerNextEpisodeCountdownIfAvailable(seconds: Int = 5, fromEOF: Bool = false) {
        guard config.player.autoPlayNextEpisode,
              !isStartingPlayback,
              !player.isAwaitingNewVideoFrame,
              Date() >= nextEpisodeTriggerAllowedAfter,
              let detail = activeDetail,
              let session = tabManager.activeTab,
              (!detail.seasons.isEmpty || detail.isSeriesPlayer),
              let next = detail.nextEpisode(afterSeason: session.season, episode: session.episode) else {
            return
        }
        if !fromEOF && (player.duration < 60 || player.currentTime < 30) {
            return
        }

        let epKey = "\(session.titleId)|s\(session.season)e\(session.episode)"
        if dismissedNextEpisodeKey == epKey {
            return
        }
        if nextEpisodeCandidate != nil && !fromEOF {
            return
        }
        // Если отсчёт уже идёт для этой же серии и пришёл EOF — не перезапускаем его заново
        if fromEOF && nextEpisodeCandidate == next && nextEpisodeTask != nil {
            return
        }

        markEpisodeWatched(titleId: session.titleId, season: session.season, episode: session.episode, watched: true)
        cancelNextEpisodeCountdown(rememberDismissed: false)
        nextEpisodeCandidate = next
        let startSeconds = max(3, seconds)
        nextEpisodeCountdown.secondsRemaining = startSeconds

        nextEpisodeTask = Task { [weak self] in
            for remaining in stride(from: startSeconds, through: 1, by: -1) {
                if Task.isCancelled { return }
                self?.nextEpisodeCountdown.secondsRemaining = remaining
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            if !Task.isCancelled {
                self?.nextEpisodeCountdown.secondsRemaining = nil
                self?.nextEpisodeCandidate = nil
                self?.nextEpisodeTask = nil
                self?.selectEpisode(season: next.season, episode: next.episode)
            }
        }
    }

    public func playNextEpisodeNow() {
        guard let next = nextEpisodeCandidate else { return }
        cancelNextEpisodeCountdown(rememberDismissed: false)
        selectEpisode(season: next.season, episode: next.episode)
    }

    /// Активация видимой подсказки плеера клавишей Enter / keypad Enter:
    /// приоритет у карточки «Следующая серия · Смотреть сейчас», затем у баннера пропуска опенинга/эндинга.
    public func confirmVisiblePlayerPrompt() -> Bool {
        if nextEpisodeCountdown.secondsRemaining != nil, nextEpisodeCandidate != nil {
            playNextEpisodeNow()
            return true
        }
        guard let visibleID = visibleSkipPromptID else { return false }
        let segments = !activeSkipSegments.isEmpty
            ? activeSkipSegments
            : (activeStreamBundle?.skipSegments ?? [])
        guard let activeSkip = segments.first(where: {
            $0.id == visibleID
                && player.currentTime >= $0.startSeconds
                && player.currentTime < ($0.endSeconds - 4)
        }) else {
            visibleSkipPromptID = nil
            return false
        }
        visibleSkipPromptID = nil
        let isEndingNearEnd = (activeSkip.kind == .credits
            && player.duration > 0
            && activeSkip.endSeconds >= player.duration - 15
            && nextEpisodeForActiveTab() != nil)
        if isEndingNearEnd {
            selectNextEpisode()
        } else {
            player.seek(to: activeSkip.endSeconds)
        }
        return true
    }

    public func cancelNextEpisodeCountdown(rememberDismissed: Bool = true) {
        if rememberDismissed, let session = tabManager.activeTab {
            dismissedNextEpisodeKey = "\(session.titleId)|s\(session.season)e\(session.episode)"
        }
        nextEpisodeTask?.cancel()
        nextEpisodeTask = nil
        nextEpisodeCountdown.secondsRemaining = nil
        nextEpisodeCandidate = nil
    }

    /// Если на странице тайтла нет сезона из сессии (например, отдельный 3-й сезон аниме, где `seasons = [3]`,
    /// а новая вкладка стартует с `season = 1`), нормализует сезон/серию на первый реальный сезон тайтла.
    private func normalizeSessionSeasonIfNeeded(_ session: TabSession, detail: MediaDetail) -> TabSession {
        guard !detail.seasons.isEmpty else { return session }
        if detail.seasons.contains(where: { $0.number == session.season }) {
            return session
        }
        guard let firstSeason = detail.seasons.first else { return session }
        let firstEpisode = firstSeason.episodes.first?.episode ?? 1
        tabManager.updatePlaybackState(
            tabID: session.id,
            timestamp: session.playbackTimestamp,
            season: firstSeason.number,
            episode: firstEpisode,
            persistToDisk: false
        )
        let updated = tabManager.tabs.first(where: { $0.id == session.id }) ?? session
        if loadedPlayerTabID == updated.id {
            loadedPlayerContextKey = playerContextKey(for: updated)
        }
        return updated
    }

    /// Объединяет локальный скачанный файл с онлайн-источниками серии:
    /// скачанное качество всегда отдаётся с диска (0 мс / 0 трафика), а все остальные качества остаются доступными для выбора онлайн.
    private func mergeLocalEpisode(_ localEp: DownloadedEpisodeRecord, into onlineBundle: StreamBundle?) -> StreamBundle {
        let localSource = StreamSource(quality: localEp.quality, hlsURL: nil, mp4URL: localEp.localFileURL)
        let localSubs = localEp.subtitleLocalPaths.map { $0.toSubtitleTrack() }
        guard let onlineBundle else {
            return StreamBundle(sources: [localSource], subtitles: localSubs)
        }
        var mergedSources = onlineBundle.sources.filter { $0.quality != localEp.quality }
        mergedSources.append(localSource)
        mergedSources.sort { $0.quality.rank > $1.quality.rank }
        let mergedSubs = localSubs.isEmpty ? onlineBundle.subtitles : localSubs
        return StreamBundle(sources: mergedSources, subtitles: mergedSubs)
    }

    private func loadStreamForSession(_ session: TabSession, detail: MediaDetail, autoPlay: Bool = false) {
        let defaultPreset = config.enhancements.preset(for: session.contentType)
        if player.activePreset != defaultPreset || player.activeInterpolation != config.enhancements.frameInterpolation {
            player.applyEnhancement(preset: defaultPreset, interpolation: config.enhancements.frameInterpolation)
        }
        let defaultDubId = detail.activeDubbingId ?? detail.dubbings.first?.id
        let translatorId = session.selectedDubbingId ?? defaultDubId ?? "111"
        let targetS = detail.isSeriesPlayer ? session.season : 1
        let targetE = detail.isSeriesPlayer ? session.episode : 1
        let isOfflineTab = offlineTabIDs.contains(session.id)
        let cacheKey = "\(detail.item.id)|\(translatorId)|\(session.season)|\(session.episode)"
        let activeDubTrack = detail.dubbings.first(where: { $0.id == translatorId })
        let initialMatchesRequested: Bool = {
            guard detail.initialStream != nil else { return false }
            guard session.selectedDubbingId == nil || session.selectedDubbingId == defaultDubId else { return false }
            if detail.isSeriesPlayer || !detail.seasons.isEmpty {
                return detail.initialStreamSeason == session.season && detail.initialStreamEpisode == session.episode
            }
            return true
        }()

        // Приоритет локального файла: если серия/фильм уже скачаны для выбранной озвучки и пользователь
        // выбрал «Авто» или именно скачанное качество (либо вкладка строго офлайн), воспроизводим локальный `.mp4` мгновенно.
        // На онлайн-странице при этом сохраняем/подгружаем в фоне остальные доступные онлайн-качества в меню плеера!
        if let offlineRec = downloadManager.offlineRecord(for: detail.item.id),
           let localEp = offlineRec.findDownloadedEpisode(season: targetS, episode: targetE, dubbingId: translatorId)
               ?? (isOfflineTab
                    ? (offlineRec.findDownloadedEpisode(season: targetS, episode: targetE, dubbingId: session.selectedDubbingId)
                        ?? offlineRec.findDownloadedEpisode(season: targetS, episode: targetE, dubbingId: nil))
                    : nil),
           (isOfflineTab || session.selectedQuality == .auto || session.selectedQuality == localEp.quality) {
            streamLoadTask?.cancel()
            if isStartingPlayback { isStartingPlayback = false }
            let subs = localEp.subtitleLocalPaths.map { $0.toSubtitleTrack() }
            let cachedOnlineBundle: StreamBundle? = {
                guard !isOfflineTab else { return nil }
                if let entry = streamBundleCache[cacheKey], Date().timeIntervalSince(entry.cachedAt) < 1800 {
                    return entry.bundle
                }
                if initialMatchesRequested {
                    return detail.initialStream
                }
                return nil
            }()
            self.activeStreamBundle = mergeLocalEpisode(localEp, into: cachedOnlineBundle)
            player.log("Локальное воспроизведение скачанного файла: \(localEp.localFileURL.lastPathComponent)")
            player.loadStream(
                url: localEp.localFileURL,
                startTime: session.playbackTimestamp,
                subtitles: subs,
                autoPlay: autoPlay,
                userAgent: nil,
                referer: nil,
                cookieHeader: nil
            )

            // В онлайн-режиме тихо подтягиваем список остальных доступных качеств с сервера, не прерывая локальное воспроизведение
            if !isOfflineTab && cachedOnlineBundle == nil {
                let tabID = session.id
                let titleID = detail.item.id
                let isSeries = detail.isSeriesPlayer
                let favs = detail.favsToken
                let pageURL = detail.item.pageURL
                streamLoadTask = Task { [weak self] in
                    guard let self else { return }
                    guard let onlineBundle = try? await self.catalogClient.fetchStream(
                        titleId: titleID,
                        translatorId: translatorId,
                        dubbing: activeDubTrack,
                        isSeries: isSeries,
                        season: targetS,
                        episode: targetE,
                        favs: favs,
                        refererPageURL: pageURL
                    ) else {
                        return
                    }
                    guard !Task.isCancelled, self.tabManager.activeTabID == tabID else { return }
                    self.streamBundleCache[cacheKey] = (onlineBundle, Date())
                    self.activeStreamBundle = self.mergeLocalEpisode(localEp, into: onlineBundle)
                }
            }
            return
        }

        // Если вкладка открыта строго в офлайн-режиме, а файла нет — не лезем в сеть
        if isOfflineTab {
            streamLoadTask?.cancel()
            isStartingPlayback = false
            streamDiagnosis = StreamFailureDiagnosis(
                title: "Серия не скачана офлайн",
                reasonDetail: "Эта серия не загружена для выбранной озвучки. Откройте страницу онлайн, чтобы посмотреть или скачать её.",
                httpStatusCode: nil,
                hasSessionCookies: true,
                mirrorHost: "offline"
            )
            return
        }

        // Анонс/ещё не вышедший тайтл или страница без плеера: не мучим пользователя ошибкой зеркала,
        // а спокойно объясняем, что релиза/видео ещё нет.
        if let unreleasedDiag = makeUnreleasedDiagnosis(for: detail) {
            streamLoadTask?.cancel()
            isStartingPlayback = false
            player.stopForIdle(preserveTime: 0, preserveDuration: 0)
            streamDiagnosis = unreleasedDiag
            return
        }

        streamLoadTask?.cancel()

        // Синхронный мгновенный путь (0 мс до `loadfile replace`) если поток и заголовки уже в памяти!
        if let hdrs = cachedPlaybackHeaders {
            let pageReferer = detail.item.pageURL.absoluteString.isEmpty ? hdrs.referer : detail.item.pageURL.absoluteString
            if let cachedEntry = streamBundleCache[cacheKey],
               Date().timeIntervalSince(cachedEntry.cachedAt) < 1800,
               let (resolvedQ, url) = cachedEntry.bundle.resolveURL(for: session.selectedQuality, preferringHost: preferredCDNHost) {
                if isStartingPlayback { isStartingPlayback = false }
                self.activeStreamBundle = cachedEntry.bundle
                clampTabQualityToBundle(cachedEntry.bundle, tabID: session.id)
                player.log("Мгновенный возврат потока из кэша: \(resolvedQ.rawValue) (\(url.host ?? "cdn"))")
                player.loadStream(
                    url: url,
                    startTime: session.playbackTimestamp,
                    subtitles: cachedEntry.bundle.subtitles,
                    autoPlay: autoPlay,
                    userAgent: hdrs.ua,
                    referer: pageReferer,
                    cookieHeader: hdrs.cookie
                )
                return
            }
            if initialMatchesRequested,
               let initial = detail.initialStream,
               let (resolvedQ, url) = initial.resolveURL(for: session.selectedQuality, preferringHost: preferredCDNHost) {
                if isStartingPlayback { isStartingPlayback = false }
                self.streamBundleCache[cacheKey] = (initial, Date())
                self.activeStreamBundle = initial
                clampTabQualityToBundle(initial, tabID: session.id)
                player.log("Подготовлен поток в качестве \(resolvedQ.rawValue) (\(url.host ?? "cdn"))")
                player.loadStream(
                    url: url,
                    startTime: session.playbackTimestamp,
                    subtitles: initial.subtitles,
                    autoPlay: autoPlay,
                    userAgent: hdrs.ua,
                    referer: pageReferer,
                    cookieHeader: hdrs.cookie
                )
                return
            }
        }

        streamLoadTask = Task {
            defer { self.isStartingPlayback = false }
            let (ua, referer, cookie, _) = await catalogClient.playbackHTTPHeaders()
            self.cachedPlaybackHeaders = (ua, referer, cookie)
            guard !Task.isCancelled, self.tabManager.activeTabID == session.id else { return }
            let pageReferer = detail.item.pageURL.absoluteString.isEmpty ? referer : detail.item.pageURL.absoluteString

            // 1. Мгновенный кэш уже полученных CDN-потоков (TTL 30 мин) — 0 мс задержки при переключении вкладок!
            if let cachedEntry = self.streamBundleCache[cacheKey],
               Date().timeIntervalSince(cachedEntry.cachedAt) < 1800,
               let (resolvedQ, url) = cachedEntry.bundle.resolveURL(for: session.selectedQuality, preferringHost: preferredCDNHost) {
                self.activeStreamBundle = cachedEntry.bundle
                clampTabQualityToBundle(cachedEntry.bundle, tabID: session.id)
                player.log("Мгновенный возврат потока из кэша: \(resolvedQ.rawValue) (\(url.host ?? "cdn"))")
                player.loadStream(
                    url: url,
                    startTime: session.playbackTimestamp,
                    subtitles: cachedEntry.bundle.subtitles,
                    autoPlay: autoPlay,
                    userAgent: ua,
                    referer: pageReferer,
                    cookieHeader: cookie
                )
                return
            }

            if initialMatchesRequested,
               let initial = detail.initialStream,
               let (resolvedQ, url) = initial.resolveURL(for: session.selectedQuality, preferringHost: preferredCDNHost) {
                self.streamBundleCache[cacheKey] = (initial, Date())
                self.activeStreamBundle = initial
                clampTabQualityToBundle(initial, tabID: session.id)
                player.log("Подготовлен поток в качестве \(resolvedQ.rawValue) (\(url.host ?? "cdn"))")
                player.loadStream(
                    url: url,
                    startTime: session.playbackTimestamp,
                    subtitles: initial.subtitles,
                    autoPlay: autoPlay,
                    userAgent: ua,
                    referer: pageReferer,
                    cookieHeader: cookie
                )
                return
            }

            do {
                let fetchResult = try await catalogClient.fetchStreamWithSeasons(
                    titleId: detail.item.id,
                    translatorId: translatorId,
                    dubbing: activeDubTrack,
                    isSeries: detail.isSeriesPlayer,
                    season: session.season,
                    episode: session.episode,
                    favs: detail.favsToken,
                    refererPageURL: detail.item.pageURL
                )
                guard !Task.isCancelled, self.tabManager.activeTabID == session.id else { return }
                if fetchResult.resolvedSeason != session.season || fetchResult.resolvedEpisode != session.episode {
                    self.tabManager.updatePlaybackState(
                        tabID: session.id,
                        timestamp: session.playbackTimestamp,
                        season: fetchResult.resolvedSeason,
                        episode: fetchResult.resolvedEpisode,
                        persistToDisk: false
                    )
                    if let currentTab = self.tabManager.tabs.first(where: { $0.id == session.id }) {
                        self.loadedPlayerContextKey = self.playerContextKey(for: currentTab)
                    }
                }
                let bundle = fetchResult.bundle
                self.streamBundleCache[cacheKey] = (bundle, Date())
                self.activeStreamBundle = bundle
                clampTabQualityToBundle(bundle, tabID: session.id)
                let targetQuality = tabManager.activeTab?.selectedQuality ?? session.selectedQuality
                if let (resolvedQ, url) = bundle.resolveURL(for: targetQuality, preferringHost: preferredCDNHost) {
                    player.log("Подготовлен поток в качестве \(resolvedQ.rawValue) (\(url.host ?? "cdn"))")
                    player.loadStream(
                        url: url,
                        startTime: session.playbackTimestamp,
                        subtitles: bundle.subtitles,
                        autoPlay: autoPlay,
                        userAgent: ua,
                        referer: pageReferer,
                        cookieHeader: cookie
                    )
                }
            } catch let error as CatalogClientError {
                if case .antiBotChallenge(let url) = error {
                    self.antiBotChallengeURL = url
                }
                if let unreleasedDiag = self.makeUnreleasedDiagnosis(for: detail) {
                    self.streamDiagnosis = unreleasedDiag
                } else {
                    self.streamDiagnosis = await catalogClient.diagnoseStreamFailure(
                        streamURL: nil,
                        mpvError: error.localizedDescription
                    )
                }
            } catch {
                if let unreleasedDiag = self.makeUnreleasedDiagnosis(for: detail) {
                    self.streamDiagnosis = unreleasedDiag
                } else {
                    self.streamDiagnosis = await catalogClient.diagnoseStreamFailure(
                        streamURL: nil,
                        mpvError: error.localizedDescription
                    )
                }
            }
        }
    }

    private func makeUnreleasedDiagnosis(for detail: MediaDetail) -> StreamFailureDiagnosis? {
        guard detail.description != AppState.placeholderDetailDescription else { return nil }
        guard detail.hasNoOnlineVideo else { return nil }
        let isInUpcoming = upcomingItems.contains(where: { $0.id == detail.item.id })
        if detail.isUnreleased || isInUpcoming {
            return StreamFailureDiagnosis(
                title: "«\(detail.item.title)»: релиз ещё не состоялся",
                reasonDetail: "Видео ещё не вышло, поэтому на зеркале пока нет потоков этой картины. Загляните чуть позже — вернитесь, когда состоится премьера.",
                httpStatusCode: nil,
                hasSessionCookies: true,
                mirrorHost: config.mirror.currentScope.mirrorHost,
                kind: .unreleased
            )
        }
        return StreamFailureDiagnosis(
            title: "«\(detail.item.title)»: видео пока недоступно",
            reasonDetail: "На странице этого тайтла на зеркале пока нет плеера и доступных озвучек. Попробуйте проверить позже.",
            httpStatusCode: nil,
            hasSessionCookies: true,
            mirrorHost: config.mirror.currentScope.mirrorHost,
            kind: .unreleased
        )
    }

    // MARK: - Сохранение настроек

    public func setAutoCheckUpdates(_ enabled: Bool) {
        config.autoCheckUpdates = enabled
        try? config.save()
        updater.configureAutoCheck(enabled: enabled)
    }

    public func saveConfig() {
        try? config.save()
        applyAppKitAppearance(config.appearance.themeMode)
        updater.configureAutoCheck(enabled: config.autoCheckUpdates)
        player.configure(playerConfig: config.player, enhancementConfig: config.enhancements)
        Task {
            await catalogClient.updateConfig(config.mirror)
            await progressStore.switchScope(config.mirror.currentScope)
            await ratingsService.updateConfig(config.ratings)
            await syncPosterCacheHeaders()
            self.isAuthenticated = await catalogClient.isAuthenticated()
            self.hasMirrorSessionCookies = await catalogClient.hasAnySessionCookies()
            await refreshContinueWatching()
        }
    }

    public func updateEnhancementPreset(_ preset: UpscalePreset, rememberForCurrentType: Bool = true) {
        if rememberForCurrentType, let contentType = tabManager.activeTab?.contentType {
            config.enhancements.setPreset(preset, for: contentType)
            try? config.save()
        }
        player.applyEnhancement(preset: preset, interpolation: player.activeInterpolation)
    }

    public func updateInterpolation(_ mode: InterpolationMode) {
        config.enhancements.frameInterpolation = mode
        try? config.save()
        player.applyEnhancement(preset: player.activePreset, interpolation: mode)
    }

    public func updateVideoSharpness(_ value: Double) {
        let clamped = (min(max(value, 0.0), 1.5) * 20).rounded() / 20
        config.enhancements.videoSharpness = clamped
        player.setVideoSharpness(clamped)
        try? config.save()
    }

    public func updateVideoSaturation(_ value: Double) {
        let clamped = min(max(value.rounded(), -50.0), 50.0)
        config.enhancements.videoSaturation = clamped
        player.setVideoSaturation(clamped)
        try? config.save()
    }

    public func resetVideoPictureControls() {
        config.enhancements.videoSharpness = 0.0
        config.enhancements.videoSaturation = 0.0
        player.resetVideoPictureControls()
        try? config.save()
    }

    // MARK: - Дисковый кэш рекомендаций по якорям (TTL 14 дней, бережёт лимиты HDRezka)

    nonisolated private static var recSeedsCacheURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = appSupport.appendingPathComponent("RezkaGlass", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("rec_seeds_cache_v4.json")
    }

    nonisolated private static func loadRecSeedsDiskCache() -> [String: CachedSeedRecommendations] {
        guard let data = try? Data(contentsOf: recSeedsCacheURL),
              let decoded = try? JSONDecoder().decode([String: CachedSeedRecommendations].self, from: data) else {
            return [:]
        }
        return decoded
    }

    nonisolated private static func saveRecSeedsDiskCache(_ cache: [String: CachedSeedRecommendations]) {
        // Ограничиваем размер кэша 150 последними якорями и пишем в фоне (0 мс на MainActor)
        let snapshot = cache
        detailDiskQueue.async {
            let trimmed: [String: CachedSeedRecommendations]
            if snapshot.count > 150 {
                let newestKeys = snapshot.sorted { $0.value.cachedAt > $1.value.cachedAt }.prefix(150).map(\.key)
                trimmed = snapshot.filter { newestKeys.contains($0.key) }
            } else {
                trimmed = snapshot
            }
            guard let data = try? JSONEncoder().encode(trimmed) else { return }
            try? data.write(to: recSeedsCacheURL, options: .atomic)
        }
    }

    // MARK: - Дисковый кэш страниц тайтлов (TTL 24 ч, мгновенное открытие вкладок после перезапуска)

    private struct DiskCachedDetail: Codable {
        let cachedAt: Date
        let detail: MediaDetail
    }

    nonisolated private static func detailDiskURL(for titleId: String) -> URL {
        let safe = titleId.replacingOccurrences(of: "/", with: "_")
        return detailCacheDir.appendingPathComponent("\(safe).json")
    }

    nonisolated private static func loadDetailFromDiskCache(titleId: String, maxAge: TimeInterval = 7 * 86_400) -> MediaDetail? {
        let url = detailDiskURL(for: titleId)
        guard let data = try? Data(contentsOf: url),
              let envelope = try? JSONDecoder().decode(DiskCachedDetail.self, from: data),
              Date().timeIntervalSince(envelope.cachedAt) < maxAge else {
            return nil
        }
        return envelope.detail
    }

    nonisolated private static func saveDetailToDiskCache(_ detail: MediaDetail) {
        let url = detailDiskURL(for: detail.item.id)
        let envelope = DiskCachedDetail(cachedAt: Date(), detail: detail)
        detailDiskQueue.async {
            guard let data = try? JSONEncoder().encode(envelope) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }
}

private struct CachedSeedRecommendations: Codable, Sendable {
    let imdbId: String?
    let imdbRecs: [IMDbRecommendation]
    let aniListRecs: [IMDbRecommendation]
    let cachedAt: Date
}
