import SwiftUI
import AppKit
import RezkaCore
import RezkaPlayer

struct SettingsView: View {
    @Environment(\.themePalette) private var palette
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var updater: AppUpdater

    @LocalState private var showMirrorWarning: Bool = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("Настройки")
                        .font(.system(size: 26, weight: .bold))
                        .foregroundStyle(palette.primaryText)

                    Text("v\(updater.currentVersion)")
                        .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(palette.secondaryText)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(palette.subtleFill, in: Capsule())
                        .overlay(Capsule().strokeBorder(palette.border, lineWidth: 0.7))

                    Spacer()
                }

                // 0. Тема оформления
                settingsCard(title: "Тема оформления и внешний вид", icon: "paintbrush.pointed.fill") {
                    Text("Выберите визуальный стиль интерфейса (плеер всегда сохраняет кинематографическое тёмное окружение):")
                        .font(.system(size: 13.5))
                        .foregroundStyle(palette.secondaryText)

                    HStack(spacing: 12) {
                        ForEach(AppThemeMode.allCases) { mode in
                            let selected = appState.config.appearance.themeMode == mode
                            Button {
                                appState.setThemeMode(mode)
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: mode.iconName)
                                        .font(.system(size: 15))
                                    Text(mode.displayName)
                                        .font(.system(size: 14, weight: selected ? .bold : .medium))
                                }
                                .foregroundStyle(selected ? .white : palette.primaryText)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .frame(maxWidth: .infinity)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(selected ? palette.accent : palette.subtleFill)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(selected ? palette.accent : palette.border, lineWidth: 0.8)
                                )
                                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Divider()
                        .padding(.vertical, 4)

                    Text("Сортировка каталога по умолчанию (после перезапуска приложения):")
                        .font(.system(size: 13.5))
                        .foregroundStyle(palette.secondaryText)

                    HStack(spacing: 10) {
                        ForEach(CatalogSort.allCases) { sort in
                            let selected = appState.config.defaultCatalogSort == sort
                            Button {
                                appState.setDefaultCatalogSort(sort)
                            } label: {
                                Text(sort.displayName)
                                    .font(.system(size: 13.5, weight: selected ? .bold : .medium))
                                    .foregroundStyle(selected ? .white : palette.primaryText)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 9)
                                    .frame(maxWidth: .infinity)
                                    .background(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(selected ? palette.accent : palette.subtleFill)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .strokeBorder(selected ? palette.accent : palette.border, lineWidth: 0.8)
                                    )
                                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Divider()
                        .padding(.vertical, 4)

                    HStack(alignment: .center, spacing: 14) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Закрывать вкладки при выходе из приложения")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(palette.primaryText)
                            Text("При следующем запуске открытые вкладки плеера не будут восстанавливаться (история просмотра и закладки сохранятся).")
                                .font(.system(size: 12.5))
                                .foregroundStyle(palette.secondaryText)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { appState.config.closeTabsOnQuit },
                            set: { appState.setCloseTabsOnQuit($0) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }
                }

                // 0.5 Папка загрузок (офлайн-режим)
                settingsCard(title: "Загрузки (офлайн-просмотр)", icon: "arrow.down.circle.fill") {
                    Text("Скачанные одиночные серии, фильмы, постеры и субтитры сохраняются в выбранную папку:")
                        .font(.system(size: 13.5))
                        .foregroundStyle(palette.secondaryText)

                    HStack(spacing: 10) {
                        Text(appState.config.resolvedDownloadsDirectoryURL.path)
                            .font(.system(size: 13, design: .monospaced))
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(palette.border, lineWidth: 0.7))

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
                            }
                        }
                        .buttonStyle(.borderedProminent)

                        Button("Открыть") {
                            let dir = appState.config.resolvedDownloadsDirectoryURL
                            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                            NSWorkspace.shared.open(dir)
                        }
                        .buttonStyle(.bordered)

                        if appState.config.downloadDirectoryPath != nil {
                            Button("Сбросить") {
                                appState.setDownloadDirectory(nil)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }

                // 1. Зеркала HDRezka и прокси
                settingsCard(title: "Зеркало HDRezka и соединение", icon: "globe") {
                    HStack(spacing: 12) {
                        Picker("Встроенные зеркала", selection: Binding(
                            get: {
                                MirrorConfig.builtInMirrors.contains(appState.config.mirror.baseURL)
                                    ? appState.config.mirror.baseURL
                                    : MirrorConfig.builtInMirrors[0]
                            },
                            set: { newMirror in
                                if newMirror != appState.config.mirror.baseURL {
                                    appState.config.mirror.baseURL = newMirror
                                    showMirrorWarning = true
                                }
                            }
                        )) {
                            ForEach(MirrorConfig.builtInMirrors, id: \.self) { m in
                                Text(m).tag(m)
                            }
                        }
                        .frame(maxWidth: 300)

                        Button(appState.isCheckingConnection ? "Проверка..." : "Проверить соединение") {
                            appState.saveConfig()
                            Task { await appState.checkMirrorConnection() }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(appState.isCheckingConnection)

                        Button(appState.isProbingMirrors ? "Поиск..." : "Найти рабочее зеркало") {
                            Task { await appState.probeWorkingMirrors() }
                        }
                        .buttonStyle(.bordered)
                        .disabled(appState.isProbingMirrors)

                        if let status = appState.mirrorStatus {
                            statusBadge(status)
                        }
                    }

                    if !appState.discoveredWorkingMirrors.isEmpty {
                        HStack(spacing: 8) {
                            Text("Доступные зеркала:")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(palette.secondaryText)
                            ForEach(appState.discoveredWorkingMirrors, id: \.self) { found in
                                Button(MirrorConfig.displayHost(of: found)) {
                                    _ = appState.applyMirrorAddress(found)
                                    Task { await appState.checkMirrorConnection() }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }

                    TextField("Своё HTTPS-зеркало (например, https://rezka.ag)", text: $appState.config.mirror.baseURL)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 14))
                        .onChange(of: appState.config.mirror.baseURL) { _, _ in
                            showMirrorWarning = true
                        }

                    if showMirrorWarning {
                        HStack(spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text("При смене зеркала данные (cookies, закладки и прогресс) изолируются по паре (аккаунт, зеркало) — может потребоваться повторный вход.")
                                .font(.system(size: 13))
                                .foregroundStyle(.orange)
                        }
                        .padding(10)
                        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    }

                    Toggle("Использовать HTTP / SOCKS5-прокси", isOn: $appState.config.mirror.proxy.enabled)
                        .font(.system(size: 14))
                    if appState.config.mirror.proxy.enabled {
                        HStack {
                            Picker("Тип", selection: $appState.config.mirror.proxy.type) {
                                ForEach(ProxyConfig.ProxyType.allCases, id: \.self) { t in
                                    Text(t.rawValue.uppercased()).tag(t)
                                }
                            }
                            .frame(width: 120)
                            TextField("Хост", text: $appState.config.mirror.proxy.host)
                                .textFieldStyle(.roundedBorder)
                            TextField("Порт", value: $appState.config.mirror.proxy.port, format: .number)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 90)
                        }
                    }
                }

                // 2. Вход в аккаунт и антибот строго внутри приложения
                settingsCard(title: "Аккаунт HDRezka и антибот-сессия (внутри приложения)", icon: "person.crop.circle.badge.checkmark") {
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(appState.isAuthenticated
                                 ? "Вы вошли в аккаунт · Cookies и User-Agent сохранены локально"
                                 : (appState.hasMirrorSessionCookies
                                    ? "Антибот-сессия сохранена (гостевой режим)"
                                    : "Сессия не открыта (войдите или пройдите проверку во встроенном окне)"))
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(appState.isAuthenticated ? .green : palette.primaryText)
                            Text("Контейнер изоляции: \(appState.config.mirror.currentScope.storageDirectoryName)")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(palette.mutedText)
                        }
                        Spacer()
                        Button("Экран входа (Логин / Пароль)") {
                            appState.presentNativeLoginScreen()
                        }
                        .buttonStyle(.borderedProminent)

                        Button("Встроенное окно (Антибот)") {
                            appState.presentWebAuth(forAntiBot: false)
                        }
                        .buttonStyle(.bordered)

                        if appState.isAuthenticated || appState.hasMirrorSessionCookies {
                            Button("Выйти") {
                                Task { await appState.logoutSession() }
                            }
                            .buttonStyle(.bordered)
                        }
                    }

                    if appState.pendingSyncCount > 0 {
                        HStack {
                            Text("В офлайн-очереди синхронизации прогресса: \(appState.pendingSyncCount)")
                                .font(.system(size: 13))
                                .foregroundStyle(palette.accent)
                            Spacer()
                            Button("Синхронизировать сейчас") {
                                Task { await appState.flushOfflineProgressQueue() }
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }

                // 3. Воспроизведение и прогресс
                settingsCard(title: "Плеер, качество Premium и удержание 2x", icon: "play.circle") {
                    HStack(spacing: 12) {
                        Text("Предпочитаемое качество по умолчанию:")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(palette.primaryText)
                        Spacer()
                        Picker("", selection: $appState.config.player.preferredQuality) {
                            ForEach(StreamQuality.allCases) { q in
                                Text(q == .auto ? "Авто (максимальное Premium: 4K / 2K / 1080p Ultra)" : q.rawValue)
                                    .tag(q)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 370)
                    }

                    Divider().overlay(palette.divider)

                    HStack {
                        Text("Откат при продолжении просмотра: −\(Int(appState.config.player.resumeRollbackSeconds)) с")
                            .font(.system(size: 14))
                            .foregroundStyle(palette.primaryText)
                        Slider(value: $appState.config.player.resumeRollbackSeconds, in: 0...15, step: 1)
                    }

                    Toggle("Автоматически скрывать завершённые с полки «Продолжить просмотр»", isOn: $appState.config.player.autoHideCompleted)
                        .font(.system(size: 14))
                    Toggle("Автопереход к следующей серии (включая смену сезона)", isOn: $appState.config.player.autoPlayNextEpisode)
                        .font(.system(size: 14))

                    Divider().overlay(palette.divider)

                    HStack {
                        Text("Ускорение при удержании (ЛКМ / Пробел): \(String(format: "%.2gx", appState.config.player.holdToSpeedMultiplier))")
                            .font(.system(size: 14))
                            .foregroundStyle(palette.primaryText)
                        Slider(value: $appState.config.player.holdToSpeedMultiplier, in: 1.5...3.0, step: 0.25)
                    }

                    HStack {
                        Text("Порог удержания: \(appState.config.player.holdThresholdMilliseconds) мс")
                            .font(.system(size: 14))
                            .foregroundStyle(palette.primaryText)
                        Slider(
                            value: Binding(
                                get: { Double(appState.config.player.holdThresholdMilliseconds) },
                                set: { appState.config.player.holdThresholdMilliseconds = Int($0) }
                            ),
                            in: 140...300,
                            step: 10
                        )
                    }
                }

                // 4. Рейтинги КП, IMDb и источник рекомендаций
                settingsCard(title: "Рейтинги и рекомендации («Смотрите также»)", icon: "star.bubble") {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Источники рекомендаций: IMDb + AniList")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(palette.primaryText)
                            Text("Сессия IMDb обновляется автоматически в фоне; ручное окно откроется только при CAPTCHA.")
                                .font(.system(size: 12.5))
                                .foregroundStyle(palette.secondaryText)
                        }
                        Spacer()
                        Button {
                            appState.presentIMDbVerification()
                        } label: {
                            HStack(spacing: 6) {
                                if appState.isAutoRefreshingIMDb {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Image(systemName: "shield.lefthalf.filled")
                                }
                                Text(appState.isAutoRefreshingIMDb
                                     ? "Обновление IMDb..."
                                     : (appState.needsIMDbVerificationForHome ? "Подключить IMDb" : "Обновить сессию IMDb"))
                            }
                            .font(.system(size: 12.5, weight: .semibold))
                        }
                        .disabled(appState.isAutoRefreshingIMDb)
                        .buttonStyle(.borderedProminent)
                        .tint(Color(red: 0.90, green: 0.70, blue: 0.08))
                    }

                    Divider().overlay(palette.divider)

                    Toggle("Фоновая подгрузка рейтингов КП и IMDb", isOn: $appState.config.ratings.enabled)
                        .font(.system(size: 14))
                    TextField("API-ключ Kinopoisk Unofficial (необязательно)", text: $appState.config.ratings.kinopoiskUnofficialAPIKey)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 13.5))
                    TextField("API-ключ OMDb для IMDb (необязательно)", text: $appState.config.ratings.omdbAPIKey)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 13.5))
                }

                // 5. Обновления приложения и версия
                settingsCard(title: "Обновления и версия приложения", icon: "arrow.triangle.2.circlepath.circle.fill") {
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text("RezkaGlass \(updater.currentVersion)")
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(palette.primaryText)
                                Text("сборка \(updater.currentBuildNumber)")
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(palette.mutedText)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(palette.subtleFill, in: Capsule())
                            }
                            Text("При выходе новой версии на GitHub приложение автоматически скачает обновление, заменит сборку и перезапустится.")
                                .font(.system(size: 13))
                                .foregroundStyle(palette.secondaryText)
                        }

                        Spacer()

                        Button {
                            Task { await updater.checkForUpdates(manual: true) }
                        } label: {
                            HStack(spacing: 6) {
                                if updater.state.isBusy {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                }
                                Text(updater.state.isBusy ? "Обновление…" : "Проверить обновления")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(updater.state.isBusy)
                    }

                    updateStatusView

                    Divider().overlay(palette.divider)

                    Toggle(
                        "Автоматически проверять и устанавливать обновления",
                        isOn: Binding(
                            get: { appState.config.autoCheckUpdates },
                            set: { appState.setAutoCheckUpdates($0) }
                        )
                    )
                    .font(.system(size: 14))
                }

                // 6. Диагностика libmpv (изолирована в отдельный subview, чтобы тики плеера не перерисовывали все Настройки)
                settingsCard(title: "Диагностика движка libmpv", icon: "wrench.and.screwdriver") {
                    MPVDiagnosticsSettingsSection(customLibMPVPath: $appState.config.player.customLibMPVPath)
                }

                HStack {
                    Spacer()
                    Button("Сохранить и применить") {
                        showMirrorWarning = false
                        appState.saveConfig()
                        Task { await appState.refreshCatalog() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
            }
            .padding(28)
            .frame(maxWidth: 840)
        }
    }

    @ViewBuilder
    private var updateStatusView: some View {
        switch updater.state {
        case .idle:
            EmptyView()
        case .checking:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Проверка обновлений на GitHub…")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
            }
            .padding(.top, 2)
        case .upToDate(let checkedAt):
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("Установлена актуальная версия (\(updater.currentVersion)) · проверено в \(Self.timeFormatter.string(from: checkedAt))")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.green)
            }
            .padding(.top, 2)
        case .downloading(let version, let progress):
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Скачивание RezkaGlass \(version)…")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.accent)
                    Spacer()
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(palette.secondaryText)
                }
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
            }
            .padding(.top, 2)
        case .installing(let version):
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Установка RezkaGlass \(version) без открытия DMG…")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.accent)
            }
            .padding(.top, 2)
        case .relaunching(let version):
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Обновление \(version) установлено — перезапуск приложения…")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.green)
            }
            .padding(.top, 2)
        case .error(let message):
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.system(size: 13))
                    .foregroundStyle(.orange)
            }
            .padding(.top, 2)
        }
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private func statusBadge(_ status: MirrorConnectionStatus) -> some View {
        let color: Color = {
            switch status {
            case .ok: return .green
            case .antiBotRequired: return .orange
            case .blocked: return .red
            }
        }()
        return Text(status.label)
            .font(.system(size: 12.5, weight: .bold))
            .foregroundStyle(color)
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(color.opacity(0.15), in: Capsule())
    }

    private func settingsCard<Content: View>(title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: icon)
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(palette.primaryText)
            content()
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlass(cornerRadius: 15, material: .hudWindow, tintOpacity: 0.05)
    }
}

private struct MPVDiagnosticsSettingsSection: View {
    @Environment(\.themePalette) private var palette
    @EnvironmentObject private var player: MPVEngine
    @EnvironmentObject private var metrics: MPVMetricsState
    @Binding var customLibMPVPath: String
    @LocalState private var showDiagnostics: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Circle()
                    .fill(player.isLibMPVAvailable ? Color.green : Color.orange)
                    .frame(width: 9, height: 9)
                Text(player.libMPVStatusMessage)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(palette.primaryText)
                Spacer()
                Button(showDiagnostics ? "Скрыть логи" : "Показать логи (\(metrics.diagnosticLogs.count))") {
                    showDiagnostics.toggle()
                }
                .buttonStyle(.bordered)
            }

            TextField("Пользовательский путь к libmpv.dylib (пусто = автопоиск Homebrew)", text: $customLibMPVPath)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13.5))

            if showDiagnostics {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(metrics.diagnosticLogs.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(palette.primaryText.opacity(0.85))
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 150)
                .padding(10)
                .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }
}
