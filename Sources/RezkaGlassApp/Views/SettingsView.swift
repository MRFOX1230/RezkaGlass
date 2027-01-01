import SwiftUI
import AppKit
import UniformTypeIdentifiers
import RezkaCore
import RezkaPlayer

struct SettingsView: View {
    private enum SettingsTab: String, CaseIterable, Identifiable {
        case general = "Основные"
        case network = "Аккаунт и сеть"
        case player = "Плеер"
        case recommendations = "Рекомендации"
        case system = "Система"

        var id: String { rawValue }

        var iconName: String {
            switch self {
            case .general: return "slider.horizontal.3"
            case .network: return "person.crop.circle"
            case .player: return "play.circle"
            case .recommendations: return "sparkles"
            case .system: return "gearshape.2"
            }
        }
    }

    @Environment(\.themePalette) private var palette
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var updater: AppUpdater

    @LocalState private var activeTab: SettingsTab = .general
    @LocalState private var showMirrorWarning: Bool = false
    @LocalState private var showAdvancedRatingKeys: Bool = false
    @LocalState private var showSavedToast: Bool = false
    @LocalState private var reactionsBackupMessage: String?
    @LocalState private var reactionsBackupIsError: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            headerBar
                .padding(.horizontal, 28)
                .padding(.top, 22)
                .padding(.bottom, 16)

            Divider().overlay(palette.divider)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch activeTab {
                    case .general:
                        generalSection
                    case .network:
                        accountAndNetworkSection
                    case .player:
                        playerSection
                    case .recommendations:
                        recommendationsSection
                    case .system:
                        systemSection
                    }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 22)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .animation(.easeInOut(duration: 0.16), value: activeTab)
        .animation(.easeInOut(duration: 0.16), value: showAdvancedRatingKeys)
        .animation(.easeInOut(duration: 0.16), value: showSavedToast)
    }

    // MARK: - Шапка и навигация по вкладкам

    private var headerBar: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 10) {
                Text("Настройки")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(palette.primaryText)

                Text("v\(updater.currentVersion)")
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.secondaryText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(palette.subtleFill, in: Capsule())
                    .overlay(Capsule().strokeBorder(palette.border, lineWidth: 0.6))

                Spacer()

                if showSavedToast {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12))
                        Text("Сохранено")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(.green)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.green.opacity(0.14), in: Capsule())
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                }
            }

            HStack(spacing: 6) {
                ForEach(SettingsTab.allCases) { tab in
                    let isSelected = activeTab == tab
                    Button {
                        activeTab = tab
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: tab.iconName)
                                .font(.system(size: 12.5, weight: .semibold))
                            Text(tab.rawValue)
                                .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                        }
                        .foregroundStyle(isSelected ? .white : palette.secondaryText)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 7)
                        .background(
                            Capsule().fill(isSelected ? palette.accent : palette.subtleFill.opacity(0.75))
                        )
                        .overlay(
                            Capsule().strokeBorder(isSelected ? Color.clear : palette.border, lineWidth: 0.6)
                        )
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: 760, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .center)
    }

    // MARK: - 1. Основные

    private var generalSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            settingsGroup(title: "Внешний вид") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Тема интерфейса")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(palette.primaryText)

                    HStack(spacing: 8) {
                        ForEach(AppThemeMode.allCases) { mode in
                            let selected = appState.config.appearance.themeMode == mode
                            Button {
                                appState.setThemeMode(mode)
                            } label: {
                                HStack(spacing: 7) {
                                    Image(systemName: mode.iconName)
                                        .font(.system(size: 13.5, weight: .semibold))
                                    Text(shortThemeTitle(mode))
                                        .font(.system(size: 13, weight: selected ? .semibold : .medium))
                                }
                                .foregroundStyle(selected ? .white : palette.primaryText)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(selected ? palette.accent : palette.subtleFill)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(selected ? Color.clear : palette.border, lineWidth: 0.7)
                                )
                                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)

                groupDivider

                settingsRow(
                    title: "Сортировка каталога по умолчанию",
                    subtitle: "Применяется при открытии приложения"
                ) {
                    Picker("", selection: Binding(
                        get: { appState.config.defaultCatalogSort },
                        set: { appState.setDefaultCatalogSort($0) }
                    )) {
                        ForEach(CatalogSort.allCases) { sort in
                            Text(sort.displayName).tag(sort)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 170)
                }

                groupDivider

                settingsRow(
                    title: "Закрывать вкладки при выходе",
                    subtitle: "История просмотра и закладки сохранятся"
                ) {
                    Toggle("", isOn: Binding(
                        get: { appState.config.closeTabsOnQuit },
                        set: { appState.setCloseTabsOnQuit($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }
            }

            settingsGroup(title: "Офлайн-загрузки") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "folder")
                            .font(.system(size: 13))
                            .foregroundStyle(palette.secondaryText)
                        Text(appState.config.resolvedDownloadsDirectoryURL.path)
                            .font(.system(size: 12.5, design: .monospaced))
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(palette.border, lineWidth: 0.7))

                    HStack(spacing: 8) {
                        Button("Выбрать папку…") {
                            let panel = NSOpenPanel()
                            panel.canChooseFiles = false
                            panel.canChooseDirectories = true
                            panel.canCreateDirectories = true
                            panel.allowsMultipleSelection = false
                            panel.prompt = "Выбрать"
                            panel.directoryURL = appState.config.resolvedDownloadsDirectoryURL
                            if panel.runModal() == .OK, let picked = panel.url {
                                appState.setDownloadDirectory(picked)
                                flashSavedToast()
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)

                        Button("Открыть в Finder") {
                            let dir = appState.config.resolvedDownloadsDirectoryURL
                            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                            NSWorkspace.shared.open(dir)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)

                        if appState.config.downloadDirectoryPath != nil {
                            Button("По умолчанию") {
                                appState.setDownloadDirectory(nil)
                                flashSavedToast()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.regular)
                        }
                        Spacer()
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
        }
    }

    // MARK: - 2. Аккаунт и сеть

    private var accountAndNetworkSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            settingsGroup(title: "Аккаунт HDRezka") {
                HStack(spacing: 14) {
                    ZStack {
                        Circle()
                            .fill(appState.isAuthenticated ? Color.green.opacity(0.16) : palette.subtleFill)
                            .frame(width: 42, height: 42)
                        Image(systemName: appState.isAuthenticated ? "person.crop.circle.fill" : "person.crop.circle")
                            .font(.system(size: 22))
                            .foregroundStyle(appState.isAuthenticated ? .green : palette.secondaryText)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 7) {
                            Text(accountHeadline)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(palette.primaryText)

                            if appState.isPremiumAccount {
                                Text("PREMIUM")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(palette.accent, in: Capsule())
                            }
                        }

                        Text(appState.isAuthenticated
                             ? "Сессия активна · \(MirrorConfig.displayHost(of: appState.config.mirror.baseURL))"
                             : "Войдите для доступа к закладкам и 1080p Ultra / 4K")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.secondaryText)
                    }

                    Spacer()

                    HStack(spacing: 8) {
                        Button(appState.isAuthenticated ? "Сменить" : "Войти") {
                            appState.presentNativeLoginScreen()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)

                        Button {
                            appState.presentWebAuth(forAntiBot: false)
                        } label: {
                            Image(systemName: "safari")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        .help("Открыть встроенный браузер (антибот / ручной вход)")

                        if appState.isAuthenticated || appState.hasMirrorSessionCookies {
                            Button("Выйти") {
                                Task { await appState.logoutSession() }
                            }
                            .buttonStyle(.bordered)
                            .tint(.red)
                            .controlSize(.regular)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)

                if appState.pendingSyncCount > 0 {
                    groupDivider
                    settingsRow(
                        title: "Ожидает синхронизации",
                        subtitle: "\(appState.pendingSyncCount) записей прогресса в офлайн-очереди"
                    ) {
                        Button("Синхронизировать") {
                            Task { await appState.flushOfflineProgressQueue() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }

            settingsGroup(title: "Зеркало и прокси") {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        HStack(spacing: 4) {
                            Image(systemName: "globe")
                                .font(.system(size: 12.5))
                                .foregroundStyle(palette.mutedText)
                            TextField("https://rezka.ag", text: $appState.config.mirror.baseURL)
                                .textFieldStyle(.plain)
                                .font(.system(size: 13.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(palette.primaryText)
                                .onChange(of: appState.config.mirror.baseURL) { _, _ in
                                    showMirrorWarning = true
                                }
                                .onSubmit {
                                    applyMirrorChanges()
                                }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(palette.border, lineWidth: 0.7))

                        Menu {
                            ForEach(MirrorConfig.builtInMirrors, id: \.self) { m in
                                Button(MirrorConfig.displayHost(of: m)) {
                                    if m != appState.config.mirror.baseURL {
                                        appState.config.mirror.baseURL = m
                                        showMirrorWarning = true
                                        applyMirrorChanges()
                                    }
                                }
                            }
                        } label: {
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 11.5, weight: .semibold))
                                .frame(width: 28, height: 28)
                        }
                        .menuStyle(.borderlessButton)
                        .frame(width: 32)
                        .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .help("Известные зеркала")

                        Button {
                            applyMirrorChanges()
                        } label: {
                            if appState.isCheckingConnection || appState.isSolvingMirrorChallenge {
                                ProgressView().controlSize(.mini)
                                    .frame(width: 68)
                            } else {
                                Text(showMirrorWarning ? "Применить" : "Проверить")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                        .disabled(appState.isCheckingConnection || appState.isSolvingMirrorChallenge)
                    }

                    HStack(spacing: 10) {
                        Button {
                            Task { await appState.probeWorkingMirrors() }
                        } label: {
                            HStack(spacing: 5) {
                                if appState.isProbingMirrors {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Image(systemName: "sparkle.magnifyingglass")
                                        .font(.system(size: 12))
                                }
                                Text(appState.isProbingMirrors ? "Поиск зеркал…" : "Найти рабочее зеркало")
                                    .font(.system(size: 12.5, weight: .semibold))
                            }
                            .foregroundStyle(palette.accent)
                        }
                        .buttonStyle(.plain)
                        .disabled(appState.isProbingMirrors)

                        Spacer()

                        if appState.isSolvingMirrorChallenge {
                            Text("Автообход защиты…")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(palette.secondaryText)
                        } else if let status = appState.mirrorStatus {
                            statusBadge(status)
                        }
                    }

                    if !appState.discoveredWorkingMirrors.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(appState.discoveredWorkingMirrors, id: \.self) { found in
                                    Button(MirrorConfig.displayHost(of: found)) {
                                        _ = appState.applyMirrorAddress(found)
                                        showMirrorWarning = false
                                        Task { await appState.checkMirrorConnection() }
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                        }
                    }

                    if showMirrorWarning {
                        HStack(spacing: 8) {
                            Image(systemName: "info.circle.fill")
                                .foregroundStyle(.orange)
                                .font(.system(size: 13))
                            Text("Нажмите «Применить» для перехода на новое зеркало. Сессия и закладки изолируются по домену.")
                                .font(.system(size: 12))
                                .foregroundStyle(.orange)
                        }
                        .padding(9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.11), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)

                groupDivider

                settingsRow(
                    title: "Прокси-сервер",
                    subtitle: "HTTP, HTTPS или SOCKS5 для запросов к зеркалу"
                ) {
                    Toggle("", isOn: Binding(
                        get: { appState.config.mirror.proxy.enabled },
                        set: { newValue in
                            appState.config.mirror.proxy.enabled = newValue
                            appState.saveConfig()
                            flashSavedToast()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }

                if appState.config.mirror.proxy.enabled {
                    HStack(spacing: 8) {
                        Picker("", selection: $appState.config.mirror.proxy.type) {
                            ForEach(ProxyConfig.ProxyType.allCases, id: \.self) { t in
                                Text(t.rawValue.uppercased()).tag(t)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 96)

                        cleanTextField("Хост (например, 127.0.0.1)", text: $appState.config.mirror.proxy.host)

                        TextField("Порт", value: $appState.config.mirror.proxy.port, format: .number)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13, design: .monospaced))
                            .foregroundStyle(palette.primaryText)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .frame(width: 82)
                            .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.border, lineWidth: 0.7))

                        Button("Применить") {
                            appState.saveConfig()
                            flashSavedToast()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 14)
                }
            }
        }
    }

    // MARK: - 3. Плеер

    private var playerSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            settingsGroup(title: "Воспроизведение") {
                settingsRow(
                    title: "Качество видео по умолчанию",
                    subtitle: "«Авто» выбирает максимум (4K / 2K / 1080p Ultra)"
                ) {
                    Picker("", selection: Binding(
                        get: { appState.config.player.preferredQuality },
                        set: { newValue in
                            appState.config.player.preferredQuality = newValue
                            appState.saveConfig()
                            flashSavedToast()
                        }
                    )) {
                        ForEach(StreamQuality.allCases) { q in
                            Text(q == .auto ? "Авто (макс.)" : q.rawValue).tag(q)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 165)
                }

                groupDivider

                settingsRow(
                    title: "Автопереход к следующей серии",
                    subtitle: "Включая переход на следующий сезон"
                ) {
                    Toggle("", isOn: Binding(
                        get: { appState.config.player.autoPlayNextEpisode },
                        set: { newValue in
                            appState.config.player.autoPlayNextEpisode = newValue
                            appState.saveConfig()
                            flashSavedToast()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }

                groupDivider

                settingsRow(
                    title: "Скрывать завершённые с полки «Продолжить»",
                    subtitle: "Убирать просмотренные фильмы и серии с главной"
                ) {
                    Toggle("", isOn: Binding(
                        get: { appState.config.player.autoHideCompleted },
                        set: { newValue in
                            appState.config.player.autoHideCompleted = newValue
                            appState.saveConfig()
                            flashSavedToast()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }
            }

            settingsGroup(title: "Управление и перемотка") {
                sliderRow(
                    title: "Откат при продолжении просмотра",
                    valueLabel: "−\(Int(appState.config.player.resumeRollbackSeconds)) с",
                    value: Binding(
                        get: { appState.config.player.resumeRollbackSeconds },
                        set: {
                            appState.config.player.resumeRollbackSeconds = $0
                            appState.saveConfig()
                        }
                    ),
                    range: 0...15,
                    step: 1
                )

                groupDivider

                sliderRow(
                    title: "Ускорение при удержании (ЛКМ / Пробел)",
                    valueLabel: String(format: "%.2gx", appState.config.player.holdToSpeedMultiplier),
                    value: Binding(
                        get: { appState.config.player.holdToSpeedMultiplier },
                        set: {
                            appState.config.player.holdToSpeedMultiplier = $0
                            appState.saveConfig()
                        }
                    ),
                    range: 1.5...3.0,
                    step: 0.25
                )

                groupDivider

                sliderRow(
                    title: "Порог распознавания удержания",
                    valueLabel: "\(appState.config.player.holdThresholdMilliseconds) мс",
                    value: Binding(
                        get: { Double(appState.config.player.holdThresholdMilliseconds) },
                        set: {
                            appState.config.player.holdThresholdMilliseconds = Int($0)
                            appState.saveConfig()
                        }
                    ),
                    range: 140...300,
                    step: 10
                )
            }
        }
    }

    // MARK: - 4. Рекомендации и рейтинги

    private var recommendationsSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            settingsGroup(title: "Нейросеть рекомендаций (EmbeddingGemma 2)") {
                SemanticEmbeddingsSettingsCard(
                    service: appState.semanticEmbeddings,
                    isEnabled: Binding(
                        get: { appState.config.ratings.semanticEmbeddingsEnabled },
                        set: { newValue in
                            appState.config.ratings.semanticEmbeddingsEnabled = newValue
                            appState.saveConfig()
                            flashSavedToast()
                            if newValue && appState.semanticEmbeddings.isModelDownloaded {
                                appState.refreshPersonalizedRecommendations(force: true)
                            }
                        }
                    ),
                    palette: palette,
                    onModelReady: {
                        appState.refreshPersonalizedRecommendations(force: true)
                    }
                )
            }

            settingsGroup(title: "Рекомендации и рейтинги") {
                settingsRow(
                    title: "Сессия IMDb + AniList",
                    subtitle: "Обновляется автоматически в фоне; ручное окно только при CAPTCHA"
                ) {
                    Button {
                        appState.presentIMDbVerification()
                    } label: {
                        HStack(spacing: 6) {
                            if appState.isAutoRefreshingIMDb {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "shield.lefthalf.filled")
                                    .font(.system(size: 12))
                            }
                            Text(appState.isAutoRefreshingIMDb
                                 ? "Обновление…"
                                 : (appState.needsIMDbVerificationForHome ? "Подключить IMDb" : "Обновить IMDb"))
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                    }
                    .disabled(appState.isAutoRefreshingIMDb)
                    .buttonStyle(.borderedProminent)
                    .tint(Color(red: 0.88, green: 0.68, blue: 0.08))
                    .controlSize(.regular)
                }

                groupDivider

                settingsRow(
                    title: "Кинопоиск (аккаунт Яндекса)",
                    subtitle: appState.isKinopoiskConnected
                        ? "Подключён · рецензии Кинопоиска доступны на странице тайтлов"
                        : "Войдите во встроенном браузере, чтобы читать рецензии Кинопоиска без API-ключа"
                ) {
                    HStack(spacing: 8) {
                        Button {
                            appState.presentKinopoiskAuth()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: appState.isKinopoiskConnected ? "checkmark.circle.fill" : "person.crop.circle.badge.plus")
                                    .font(.system(size: 12))
                                Text(appState.isKinopoiskConnected ? "Обновить" : "Войти через Яндекс")
                                    .font(.system(size: 12.5, weight: .semibold))
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color(red: 0.96, green: 0.36, blue: 0.08))
                        .controlSize(.regular)

                        if appState.isKinopoiskConnected {
                            Button("Выйти") {
                                Task { await appState.logoutKinopoiskSession() }
                            }
                            .buttonStyle(.bordered)
                            .tint(.red)
                            .controlSize(.regular)
                        }
                    }
                }

                groupDivider

                settingsRow(
                    title: "Фоновая подгрузка рейтингов КП и IMDb",
                    subtitle: "Отображение оценок на карточках и страницах тайтлов"
                ) {
                    Toggle("", isOn: Binding(
                        get: { appState.config.ratings.enabled },
                        set: { newValue in
                            appState.config.ratings.enabled = newValue
                            appState.saveConfig()
                            flashSavedToast()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }

                groupDivider

                VStack(alignment: .leading, spacing: 10) {
                    Button {
                        showAdvancedRatingKeys.toggle()
                    } label: {
                        HStack {
                            Text("Дополнительные API-ключи (необязательно)")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(palette.secondaryText)
                            Spacer()
                            Image(systemName: showAdvancedRatingKeys ? "chevron.up" : "chevron.down")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(palette.mutedText)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if showAdvancedRatingKeys {
                        VStack(spacing: 9) {
                            cleanTextField("API-ключ Kinopoisk Unofficial", text: $appState.config.ratings.kinopoiskUnofficialAPIKey)
                            cleanTextField("API-ключ OMDb (IMDb)", text: $appState.config.ratings.omdbAPIKey)
                            HStack {
                                Spacer()
                                Button("Сохранить ключи") {
                                    appState.saveConfig()
                                    flashSavedToast()
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                        }
                        .transition(.opacity)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }

            settingsGroup(title: "Резервная копия оценок и реакций") {
                VStack(alignment: .leading, spacing: 11) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Экспорт и импорт оценок (JSON)")
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(palette.primaryText)
                            Text("Нравится: \(appState.likedReactionTitles.count) · Не моё: \(appState.dislikedReactionTitles.count) · Оценок 1–10: \(appState.userVotedScoresByTitleId.count)")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.secondaryText)
                        }
                        Spacer()

                        Button {
                            exportReactionsBackup()
                        } label: {
                            Label("Экспорт…", systemImage: "square.and.arrow.up")
                                .font(.system(size: 12.5, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)

                        Button {
                            importReactionsBackup()
                        } label: {
                            Label("Импорт…", systemImage: "square.and.arrow.down")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                    }

                    if let msg = reactionsBackupMessage {
                        HStack(spacing: 6) {
                            Image(systemName: reactionsBackupIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                .font(.system(size: 12))
                            Text(msg)
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundStyle(reactionsBackupIsError ? Color.orange : Color.green)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
        }
    }

    // MARK: - 5. Система

    private var systemSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            settingsGroup(title: "Обновления") {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Text("RezkaGlass \(updater.currentVersion)")
                                    .font(.system(size: 14.5, weight: .semibold))
                                    .foregroundStyle(palette.primaryText)
                                Text("сборка \(updater.currentBuildNumber)")
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(palette.mutedText)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(palette.subtleFill, in: Capsule())
                            }
                            Text("Автоматическое скачивание и установка новых версий с GitHub")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.secondaryText)
                        }

                        Spacer()

                        Button {
                            Task { await updater.checkForUpdates(manual: true) }
                        } label: {
                            HStack(spacing: 6) {
                                if updater.state.isBusy {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                        .font(.system(size: 12))
                                }
                                Text(updater.state.isBusy ? "Обновление…" : "Проверить")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                        .disabled(updater.state.isBusy)
                    }

                    updateStatusView
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)

                groupDivider

                settingsRow(
                    title: "Автоматические обновления",
                    subtitle: "Проверять и устанавливать обновления в фоне"
                ) {
                    Toggle("", isOn: Binding(
                        get: { appState.config.autoCheckUpdates },
                        set: { appState.setAutoCheckUpdates($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }
            }

            settingsGroup(title: "Движок libmpv и диагностика") {
                MPVDiagnosticsSettingsSection(
                    customLibMPVPath: $appState.config.player.customLibMPVPath,
                    onSavePath: {
                        appState.saveConfig()
                        flashSavedToast()
                    }
                )
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
        }
    }

    // MARK: - Статус обновлений

    @ViewBuilder
    private var updateStatusView: some View {
        switch updater.state {
        case .idle:
            EmptyView()
        case .checking:
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini)
                Text("Проверка обновлений на GitHub…")
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.secondaryText)
            }
        case .upToDate(let checkedAt):
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.system(size: 12.5))
                Text("Актуальная версия · проверено в \(Self.timeFormatter.string(from: checkedAt))")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.green)
            }
        case .downloading(let version, let progress):
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Скачивание RezkaGlass \(version)…")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.accent)
                    Spacer()
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(palette.secondaryText)
                }
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
            }
        case .installing(let version):
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini)
                Text("Установка RezkaGlass \(version)…")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(palette.accent)
            }
        case .relaunching(let version):
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini)
                Text("Обновление \(version) установлено — перезапуск…")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.green)
            }
        case .error(let message):
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.system(size: 12.5))
                Text(message)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.orange)
            }
        }
    }

    // MARK: - Переиспользуемые компоненты

    private func settingsGroup<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.5)
                .foregroundStyle(palette.mutedText)
                .padding(.leading, 4)

            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidGlass(cornerRadius: 14, material: .hudWindow, tintOpacity: 0.045)
        }
    }

    private func settingsRow<Trailing: View>(
        title: String,
        subtitle: String? = nil,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(palette.primaryText)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.secondaryText)
                }
            }
            Spacer(minLength: 12)
            trailing()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func sliderRow(
        title: String,
        valueLabel: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(title)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(palette.primaryText)
                Spacer()
                Text(valueLabel)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(palette.accent.opacity(0.14), in: Capsule())
            }
            Slider(value: value, in: range, step: step)
                .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func cleanTextField(_ placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .foregroundStyle(palette.primaryText)
            .padding(.horizontal, 10)
            .padding(.vertical, 7.5)
            .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.border, lineWidth: 0.7))
    }

    private var groupDivider: some View {
        Divider()
            .overlay(palette.divider)
            .padding(.leading, 16)
    }

    private func statusBadge(_ status: MirrorConnectionStatus) -> some View {
        let color: Color = {
            switch status {
            case .ok: return .green
            case .antiBotRequired: return .orange
            case .blocked: return .red
            }
        }()
        return HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(status.label)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(color.opacity(0.14), in: Capsule())
    }

    private var accountHeadline: String {
        if let nick = appState.accountNickname, !nick.isEmpty {
            return nick
        }
        return appState.isAuthenticated ? "Аккаунт подключён" : "Вход не выполнен"
    }

    private func shortThemeTitle(_ mode: AppThemeMode) -> String {
        switch mode {
        case .darkGlass: return "Тёмная"
        case .lightClean: return "Светлая"
        case .system: return "Системная"
        }
    }

    private func applyMirrorChanges() {
        showMirrorWarning = false
        appState.saveConfig()
        flashSavedToast()
        Task {
            await appState.checkMirrorConnection()
            await appState.refreshCatalog()
        }
    }

    private func flashSavedToast() {
        showSavedToast = true
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            showSavedToast = false
        }
    }

    private func exportReactionsBackup() {
        let panel = NSSavePanel()
        panel.title = "Экспорт оценок и реакций RezkaGlass"
        panel.nameFieldStringValue = "RezkaGlass-Reactions.json"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try appState.exportReactionsData()
            try data.write(to: url, options: .atomic)
            reactionsBackupIsError = false
            reactionsBackupMessage = "Сохранено в \(url.lastPathComponent)"
            flashSavedToast()
        } catch {
            reactionsBackupIsError = true
            reactionsBackupMessage = "Не удалось сохранить файл: \(error.localizedDescription)"
        }
    }

    private func importReactionsBackup() {
        let panel = NSOpenPanel()
        panel.title = "Импорт оценок и реакций RezkaGlass"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            let stats = try appState.importReactions(from: data)
            reactionsBackupIsError = false
            reactionsBackupMessage = "Импортировано · Нравится: \(stats.likedCount), Не моё: \(stats.dislikedCount), Оценок: \(stats.scoresCount)"
            flashSavedToast()
        } catch {
            reactionsBackupIsError = true
            reactionsBackupMessage = "Некорректный файл резервной копии: \(error.localizedDescription)"
        }
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()
}

/// Изолированная карточка управления локальной нейросетью EmbeddingGemma 2 (Metal GPU) в Настройках → Рекомендации.
private struct SemanticEmbeddingsSettingsCard: View {
    @ObservedObject var service: SemanticEmbeddingService
    @Binding var isEnabled: Bool
    let palette: ThemePalette
    let onModelReady: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 7) {
                        Image(systemName: "cpu.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.accent)
                        Text("Семантический анализ вкусов · EmbeddingGemma 2")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(palette.primaryText)
                    }
                    Text("Локальная модель Google на Metal GPU: понимает атмосферу, сюжет и стиль фильмов, усиливает точность рекомендаций и убирает однотипные карточки (векторный MMR).")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 10)

                if service.isModelDownloaded {
                    Toggle("", isOn: $isEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
            }

            switch service.state {
            case .notDownloaded:
                HStack(spacing: 10) {
                    Text("Модель не установлена · 100% локально, без облака (~310 МБ)")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.mutedText)
                    Spacer()
                    Button {
                        service.downloadModel(onComplete: onModelReady)
                    } label: {
                        Label("Скачать модель (~310 МБ)", systemImage: "arrow.down.circle.fill")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                }

            case .downloading(let progress):
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        ProgressView().controlSize(.mini)
                        Text("Загрузка embeddinggemma-2-Q8_0.gguf… \(Int((progress * 100).rounded()))%")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(palette.primaryText)
                        Spacer()
                        Button("Отменить") {
                            service.cancelDownload()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                }

            case .loadingModel:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini)
                    Text("Загрузка EmbeddingGemma 2 на Metal GPU…")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.secondaryText)
                }

            case .embedding(let done, let total):
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        ProgressView().controlSize(.mini)
                        Text("Индексация тайтлов на Metal GPU: \(done) / \(total)")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(palette.primaryText)
                    }
                    ProgressView(value: Double(done), total: Double(max(1, total)))
                        .progressViewStyle(.linear)
                }

            case .ready(let cachedCount):
                HStack(spacing: 10) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(isEnabled ? Color.green : palette.mutedText)
                            .frame(width: 7, height: 7)
                        Text(isEnabled
                             ? "Активна · \(service.modelFileSizeMB) МБ · в кэше \(cachedCount) тайтлов"
                             : "Отключена · \(service.modelFileSizeMB) МБ на диске")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(palette.secondaryText)
                    }
                    Spacer()
                    Button(role: .destructive) {
                        service.deleteModelAndCache()
                    } label: {
                        Label("Удалить", systemImage: "trash")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

            case .error(let msg):
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.system(size: 12))
                    Text(msg)
                        .font(.system(size: 12))
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                    Spacer()
                    Button("Повторить") {
                        service.downloadModel(onComplete: onModelReady)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }
}

private struct MPVDiagnosticsSettingsSection: View {
    @Environment(\.themePalette) private var palette
    @EnvironmentObject private var player: MPVEngine
    @EnvironmentObject private var metrics: MPVMetricsState
    @Binding var customLibMPVPath: String
    let onSavePath: () -> Void
    @LocalState private var showDiagnostics: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                Circle()
                    .fill(player.isLibMPVAvailable ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text(player.libMPVStatusMessage)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(palette.primaryText)
                Spacer()
                Button(showDiagnostics ? "Скрыть логи" : "Логи (\(metrics.diagnosticLogs.count))") {
                    showDiagnostics.toggle()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            HStack(spacing: 8) {
                TextField("Путь к libmpv.dylib (пусто = автопоиск Homebrew)", text: $customLibMPVPath)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(palette.primaryText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.border, lineWidth: 0.7))
                    .onSubmit(onSavePath)

                Button("Применить", action: onSavePath)
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
            }

            if showDiagnostics {
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(metrics.diagnosticLogs.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(palette.primaryText.opacity(0.85))
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 150)
                .padding(10)
                .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(palette.border, lineWidth: 0.6))
            }
        }
    }
}
