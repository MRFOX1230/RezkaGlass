import SwiftUI
import AppKit
import RezkaCore
import RezkaPlayer


/// Изолированный контроллер видимости HUD плеера.
/// Хранит таймеры/таймстемпы и `isHUDVisible` вне SwiftUI-состояния страницы тайтла:
/// движение мыши и автоскрытие HUD перерисовывают только сам оверлей, а не всю страницу с сезонами/отзывами.
@MainActor
final class PlayerHUDController: ObservableObject {
    @Published var isHUDVisible: Bool = true

    weak var appState: AppState?
    private var hideHUDTask: Task<Void, Never>?
    private var lastPointerActivityAt: CFTimeInterval = 0

    func registerPointerActivity(respectPopovers: Bool = false) {
        let now = CFAbsoluteTimeGetCurrent()
        if !isHUDVisible {
            isHUDVisible = true
        }
        NSCursor.setHiddenUntilMouseMoves(false)
        guard now - lastPointerActivityAt >= 0.35 || hideHUDTask == nil else { return }
        lastPointerActivityAt = now
        hideHUDTask?.cancel()
        hideHUDTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled, let self else { return }
            if respectPopovers {
                let hasOpenPopover = NSApp.windows.contains {
                    $0.isVisible && String(describing: type(of: $0)).contains("Popover")
                }
                if hasOpenPopover { return }
            }
            if self.appState?.player.isPlaying == true {
                self.isHUDVisible = false
                NSCursor.setHiddenUntilMouseMoves(true)
            }
        }
    }

    func handlePlayingChange(_ playing: Bool, respectPopovers: Bool = false) {
        if playing {
            // Если HUD уже скрыт (например, после бесшовного перехода на следующую серию по Enter/автопереходу),
            // не будим его при старте воспроизведения.
            if isHUDVisible {
                registerPointerActivity(respectPopovers: respectPopovers)
            }
        } else {
            // Во время кратковременной загрузки/переключения серии не раскрываем HUD как при ручной паузе.
            if appState?.isStartingPlayback == true || appState?.player.isAwaitingNewVideoFrame == true {
                return
            }
            hideHUDTask?.cancel()
            hideHUDTask = nil
            if !isHUDVisible { isHUDVisible = true }
            NSCursor.setHiddenUntilMouseMoves(false)
        }
    }

    func handleHoldSpeedChange(_ active: Bool, respectPopovers: Bool = false) {
        if active {
            hideHUDTask?.cancel()
            hideHUDTask = nil
            if isHUDVisible {
                isHUDVisible = false
            }
            NSCursor.setHiddenUntilMouseMoves(true)
        } else if appState?.player.isPlaying == true {
            if !isHUDVisible {
                // После отпускания ЛКМ (mouseUp) macOS может автоматически вернуть видимость курсора
                // в том же цикле событий: скрываем его сразу и подтверждаем через 60 мс.
                NSCursor.setHiddenUntilMouseMoves(true)
                hideHUDTask?.cancel()
                hideHUDTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 60_000_000)
                    guard !Task.isCancelled, let self else { return }
                    if !self.isHUDVisible && self.appState?.player.isPlaying == true {
                        NSCursor.setHiddenUntilMouseMoves(true)
                    }
                }
            } else {
                registerPointerActivity(respectPopovers: respectPopovers)
            }
        }
    }

    func cancel() {
        hideHUDTask?.cancel()
        hideHUDTask = nil
        lastPointerActivityAt = 0
        NSCursor.setHiddenUntilMouseMoves(false)
    }
}

/// Плавающий стеклянный HUD поверх видеопотока (всегда использует контрастное тёмное стекло `forceDarkCinema`).
struct PlayerOverlayView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var tabManager: TabManager
    @EnvironmentObject private var player: MPVEngine

    let detail: MediaDetail
    @ObservedObject var hud: PlayerHUDController
    @Binding var showStatsOverlay: Bool
    @Binding var isPiPMode: Bool
    let onInteraction: () -> Void

    @LocalState private var showDubbingPopover = false
    @LocalState private var showQualityPopover = false
    @LocalState private var showSpeedPopover = false
    @LocalState private var showEnhancementPopover = false
    @LocalState private var showSubtitlePopover = false
    @LocalState private var showBufferPopover = false
    @LocalState private var showEpisodesDrawer = false
    @LocalState private var drawerSeasonNumber: Int?

    private let speeds: [Double] = [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]

    private var isDockVisible: Bool {
        !player.isHoldSpeedActive && (
            hud.isHUDVisible
            || showEpisodesDrawer
            || showDubbingPopover
            || showQualityPopover
            || showSpeedPopover
            || showEnhancementPopover
            || showSubtitlePopover
            || showBufferPopover
            || (!player.isPlaying && !appState.isStartingPlayback && !player.isAwaitingNewVideoFrame)
        )
    }

    private var dockMaxWidth: CGFloat {
        appState.isPlayerFullscreen ? .infinity : 1040
    }

    private var dockHorizontalPadding: CGFloat {
        appState.isPlayerFullscreen ? 22 : 20
    }

    private var fullscreenTopNotchInset: CGFloat {
        guard appState.isPlayerFullscreen else { return 0 }
        let screen = NSApp.keyWindow?.screen ?? NSScreen.main
        return max(0, screen?.safeAreaInsets.top ?? 0)
    }

    var body: some View {
        ZStack {
            if showStatsOverlay {
                VStack {
                    HStack {
                        PlayerStatsOverlayCard()
                        Spacer()
                    }
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
                .padding(.top, fullscreenTopNotchInset > 0 ? fullscreenTopNotchInset + 14 : 16)
            }

            if player.isHoldSpeedActive {
                VStack {
                    Text(String(format: "%.1fx ⟫", player.playbackSpeed))
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .liquidGlass(cornerRadius: 20, material: .hudWindow, tintOpacity: 0.14, forceDarkCinema: true)
                        .padding(.top, fullscreenTopNotchInset > 0 ? fullscreenTopNotchInset + 14 : 18)
                    Spacer()
                }
                .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }

            // Изолированный оверлей пропуска опенинга/эндинга (чтобы тики currentTime не перерисовывали весь HUD)
            PlayerSkipSegmentBanner(
                detail: detail,
                showEpisodesDrawer: showEpisodesDrawer,
                isDockVisible: isDockVisible,
                dockMaxWidth: dockMaxWidth,
                dockHorizontalPadding: dockHorizontalPadding,
                onInteraction: onInteraction
            )
            .zIndex(20)

            // Изолированный баннер автоперехода: секундный отсчёт перерисовывает только эту карточку,
            // а не HUD, страницу тайтла и остальные разделы приложения.
            NextEpisodeCountdownBanner(
                showEpisodesDrawer: showEpisodesDrawer,
                isDockVisible: isDockVisible,
                dockMaxWidth: dockMaxWidth,
                dockHorizontalPadding: dockHorizontalPadding,
                onInteraction: onInteraction
            )
            .zIndex(25)

            if let toast = player.governorToastMessage {
                VStack {
                    Spacer()
                    HStack(spacing: 8) {
                        Image(systemName: "thermometer.medium")
                            .foregroundStyle(.orange)
                        Text(toast)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .liquidGlass(cornerRadius: 12, material: .hudWindow, tintOpacity: 0.14, forceDarkCinema: true)
                    .padding(.bottom, 112)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            // Центральная кнопка запуска (изолирована от тиков currentTime; скрыта, когда идёт переход на следующую серию)
            if !player.isPlaying
                && appState.nextEpisodeCandidate == nil
                && appState.streamDiagnosis == nil
                && player.lastStreamError == nil
                && player.isLibMPVAvailable {
                PlayerCenterPlayButton(onInteraction: onInteraction)
            }

            if isDockVisible {
                VStack(spacing: 10) {
                    Spacer()

                    if showEpisodesDrawer && !detail.seasons.isEmpty {
                        episodesDrawerPanel
                            .padding(.horizontal, dockHorizontalPadding)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }

                    floatingDock
                        .padding(.horizontal, dockHorizontalPadding)
                        .padding(.bottom, 16)
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(.easeOut(duration: 0.22), value: hud.isHUDVisible)
        .animation(.easeOut(duration: 0.16), value: player.isHoldSpeedActive)
        .animation(.easeOut(duration: 0.22), value: showEpisodesDrawer)
        .animation(.easeInOut(duration: 0.22), value: player.governorToastMessage)
        .onChange(of: detail.item.id) { _, _ in
            showEpisodesDrawer = false
            drawerSeasonNumber = nil
        }
    }

    private var compactQualityBadgeText: String {
        let effective = appState.effectiveSelectedQuality
        if effective == .auto {
            return appState.activeStreamBundle?.maxAvailableQuality?.rawValue ?? "Авто"
        }
        return effective.rawValue
    }

    private var isUltraQualityActive: Bool {
        let effective = appState.effectiveSelectedQuality
        if effective == .auto {
            return appState.activeStreamBundle?.maxAvailableQuality?.isPremiumTier == true
        }
        return effective.isPremiumTier
    }

    private var compactEnhancementText: String {
        let presetPart: String = {
            switch player.effectivePreset {
            case .off: return player.activeInterpolation == .off ? "Видео" : ""
            case .ssimSuperRes: return "SSIM"
            case .simple2x: return "FSR 8"
            case .fsrcnnx16: return "FSR 16"
            case .anime4kFast: return "A4K"
            case .anime4kModeA: return "A4K A"
            case .anime4kModeAA: return "A4K A+"
            case .anime4kModeAHQ: return "A4K HQ"
            }
        }()
        let fgPart: String = {
            switch player.activeInterpolation {
            case .off: return ""
            case .oversample: return "ML 2x"
            case .mitchell: return "ML 3x"
            }
        }()
        if presetPart.isEmpty { return fgPart }
        if fgPart.isEmpty { return presetPart }
        return "\(presetPart) · \(fgPart)"
    }

    private var floatingDock: some View {
        let hasCustomSettingsActive = abs(player.playbackSpeed - 1.0) > 0.01 || player.subtitlesEnabled || showStatsOverlay

        return VStack(spacing: 14) {
            // 1. Изолированная шкала прогресса с маркерами OP/ED, таймкодами и превью кадра:
            // обновляется при тиках currentTime БЕЗ перерисовки остальных кнопок и панели серий!
            PlayerTimelineScrubberRow(
                detail: detail,
                showEpisodesDrawer: showEpisodesDrawer,
                onInteraction: onInteraction
            )

            // 2. Воздушная строка управления: крупные кнопки транспорта + только главные чипы (без перегруза)
            HStack(spacing: 12) {
                // Крупный блок транспорта: [Пред. серия · Пауза · След. серия] | [-10с · +10с]
                HStack(spacing: 10) {
                    HStack(spacing: 6) {
                        if !detail.seasons.isEmpty {
                            let prevEp = appState.previousEpisodeForActiveTab()
                            dockIconButton(
                                systemName: "backward.end.fill",
                                size: 15,
                                tint: prevEp != nil ? .white : .white.opacity(0.28),
                                help: prevEp.map { "Предыдущая серия (С\($0.season) · Сер. \($0.episode)) · [" } ?? "Нет предыдущей серии"
                            ) {
                                onInteraction()
                                appState.selectPreviousEpisode()
                            }
                            .disabled(prevEp == nil)
                        }

                        Button {
                            onInteraction()
                            if player.currentStreamURL == nil {
                                appState.startActiveTabPlayback()
                            } else {
                                player.togglePlayPause()
                            }
                        } label: {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 19, weight: .bold))
                                .foregroundStyle(.white)
                                .offset(x: player.isPlaying ? 0 : 1.5)
                                .frame(width: 44, height: 44)
                                .background(Color.white.opacity(0.18), in: Circle())
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.28), lineWidth: 0.9))
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help("Воспроизведение / Пауза (Пробел / F8)")

                        if !detail.seasons.isEmpty {
                            let nextEp = appState.nextEpisodeForActiveTab()
                            dockIconButton(
                                systemName: "forward.end.fill",
                                size: 15,
                                tint: nextEp != nil ? .white : .white.opacity(0.28),
                                help: nextEp.map { "Следующая серия (С\($0.season) · Сер. \($0.episode)) · ]" } ?? "Нет следующей серии"
                            ) {
                                onInteraction()
                                appState.selectNextEpisode()
                            }
                            .disabled(nextEp == nil)
                        }
                    }

                    Rectangle()
                        .fill(Color.white.opacity(0.18))
                        .frame(width: 1, height: 22)

                    HStack(spacing: 6) {
                        dockIconButton(
                            systemName: "gobackward.10",
                            size: 17,
                            help: "Назад на \(Int(appState.config.player.seekStepSeconds)) с (←)"
                        ) {
                            onInteraction()
                            player.seekRelative(-appState.config.player.seekStepSeconds)
                        }

                        dockIconButton(
                            systemName: "goforward.10",
                            size: 17,
                            help: "Вперёд на \(Int(appState.config.player.seekStepSeconds)) с (→)"
                        ) {
                            onInteraction()
                            player.seekRelative(appState.config.player.seekStepSeconds)
                        }

                        dockIconButton(
                            systemName: "goforward.90",
                            size: 17,
                            help: "Вперёд на 90 с (пропуск заставки)"
                        ) {
                            onInteraction()
                            player.seekRelative(90)
                        }
                    }
                }

                // Громкость
                HStack(spacing: 8) {
                    dockIconButton(
                        systemName: player.isMuted || player.volume == 0
                            ? "speaker.slash.fill"
                            : (player.volume > 100 ? "speaker.wave.3.fill" : "speaker.wave.2.fill"),
                        size: 15.5,
                        tint: player.volume > 100 ? .orange : .white,
                        help: "Звук: \(Int(player.volume))% (M — выкл)"
                    ) {
                        onInteraction()
                        player.toggleMute()
                    }

                    GeometryReader { vGeo in
                        let maxVol = Double(max(100, appState.config.player.volumeBoostMaxPercent))
                        let frac = CGFloat(min(max((player.isMuted ? 0 : player.volume) / maxVol, 0), 1))
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.white.opacity(0.22))
                                .frame(height: 5)
                            Capsule()
                                .fill(player.volume > 100 ? Color.orange : Color.white.opacity(0.95))
                                .frame(width: max(0, frac * vGeo.size.width), height: 5)
                        }
                        .frame(height: 24)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { val in
                                    onInteraction()
                                    let f = min(max(val.location.x / max(1, vGeo.size.width), 0), 1)
                                    player.setVolume(Double(f) * maxVol)
                                }
                        )
                    }
                    .frame(width: 82, height: 24)
                }

                Spacer(minLength: 12)

                // Только 5–6 крупных, понятных кнопок справа — никакого визуального шума
                HStack(spacing: 9) {
                    if !detail.seasons.isEmpty {
                        Button {
                            onInteraction()
                            if drawerSeasonNumber == nil {
                                drawerSeasonNumber = tabManager.activeTab?.season ?? detail.seasons.first?.number
                            }
                            showEpisodesDrawer.toggle()
                        } label: {
                            roomyDockPill(
                                icon: "rectangle.stack.fill",
                                text: "Серии",
                                highlight: showEpisodesDrawer
                            )
                        }
                        .buttonStyle(.plain)
                        .help("Список серий с миниатюрами")
                    }

                    // Озвучка
                    Button {
                        onInteraction()
                        showDubbingPopover.toggle()
                    } label: {
                        let activeDubId = tabManager.activeTab?.selectedDubbingId ?? detail.activeDubbingId ?? detail.dubbings.first?.id
                        let activeDubName = tabManager.activeTab?.selectedDubbingName
                            ?? detail.dubbings.first(where: { $0.id == activeDubId })?.name
                            ?? detail.dubbings.first?.name
                            ?? "Озвучка"
                        roomyDockPill(
                            icon: "waveform",
                            text: activeDubName,
                            maxWidth: 150
                        )
                    }
                    .buttonStyle(.plain)
                    .help("Сменить озвучку")
                    .disabled(detail.dubbings.isEmpty)
                    .popover(isPresented: $showDubbingPopover) {
                        let activeDubId = tabManager.activeTab?.selectedDubbingId ?? detail.activeDubbingId ?? detail.dubbings.first?.id
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Label("Озвучка", systemImage: "waveform")
                                    .font(.system(size: 14.5, weight: .bold))
                                Spacer()
                                Text("\(detail.dubbings.count)")
                                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 4)

                            ScrollView {
                                VStack(alignment: .leading, spacing: 4) {
                                    ForEach(detail.dubbings) { dub in
                                        let isSelected = dub.id == activeDubId
                                        Button {
                                            showDubbingPopover = false
                                            onInteraction()
                                            appState.switchDubbing(dub)
                                        } label: {
                                            HStack(spacing: 8) {
                                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                                    .foregroundStyle(isSelected ? .cyan : .secondary)
                                                Text(dub.name)
                                                    .font(.system(size: 13.5, weight: isSelected ? .bold : .regular))
                                                    .lineLimit(1)
                                                Spacer()
                                                if dub.isOriginal {
                                                    Text("SUB")
                                                        .font(.system(size: 10, weight: .bold))
                                                        .padding(.horizontal, 5)
                                                        .padding(.vertical, 2)
                                                        .background(Color.secondary.opacity(0.2), in: Capsule())
                                                }
                                            }
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 7)
                                            .background(
                                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                    .fill(isSelected ? Color.cyan.opacity(0.16) : Color.clear)
                                            )
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                            .frame(maxHeight: 280)
                        }
                        .padding(14)
                        .frame(width: 290)
                        .playerCinemaPopoverSurface()
                    }

                    // Качество
                    Button {
                        onInteraction()
                        showQualityPopover.toggle()
                    } label: {
                        HStack(spacing: 6) {
                            if isUltraQualityActive {
                                Circle()
                                    .fill(Color.amberGold)
                                    .frame(width: 7, height: 7)
                            }
                            Text(compactQualityBadgeText)
                                .font(.system(size: 13.5, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 13)
                        .frame(height: 36)
                        .background(Color.white.opacity(0.14), in: Capsule())
                        .overlay(
                            Capsule().strokeBorder(
                                isUltraQualityActive ? Color.amberGold.opacity(0.45) : Color.white.opacity(0.20),
                                lineWidth: 0.8
                            )
                        )
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Качество видео (\(appState.displayedQualityPillText))")
                    .popover(isPresented: $showQualityPopover) {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("Качество видео", systemImage: "sparkles.tv")
                                .font(.system(size: 14.5, weight: .bold))
                                .padding(.horizontal, 4)
                            ForEach(appState.availableQualitiesForActiveStream) { q in
                                let isSelected = appState.effectiveSelectedQuality == q
                                let isOfflineDownloaded = (q != .auto) && (appState.activeStreamBundle?.sources.contains(where: {
                                    $0.quality == q && ($0.mp4URL?.isFileURL == true)
                                }) == true)
                                Button {
                                    showQualityPopover = false
                                    onInteraction()
                                    appState.switchQuality(q)
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(isSelected ? .cyan : .secondary)
                                        Text(q == .auto
                                             ? (appState.activeStreamBundle?.maxAvailableQuality.map { "Авто (\($0.rawValue))" } ?? "Авто")
                                             : q.rawValue)
                                            .font(.system(size: 13.5, weight: isSelected ? .bold : .regular))
                                            .lineLimit(1)
                                        Spacer(minLength: 6)
                                        if isOfflineDownloaded {
                                            HStack(spacing: 3.5) {
                                                Image(systemName: "internaldrive.fill")
                                                    .font(.system(size: 8.5, weight: .bold))
                                                Text("ОФЛАЙН")
                                                    .font(.system(size: 9, weight: .heavy, design: .rounded))
                                            }
                                            .foregroundStyle(.green)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.green.opacity(0.16), in: Capsule())
                                            .fixedSize()
                                        }
                                        if q.isPremiumTier || (q == .auto && (appState.activeStreamBundle?.maxAvailableQuality?.isPremiumTier == true)) {
                                            Text("ULTRA")
                                                .font(.system(size: 9.5, weight: .heavy, design: .rounded))
                                                .foregroundStyle(Color.amberGold)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Color.amberGold.opacity(0.16), in: Capsule())
                                                .fixedSize()
                                        }
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(isSelected ? Color.cyan.opacity(0.16) : Color.clear)
                                    )
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(14)
                        .frame(width: 296)
                        .playerCinemaPopoverSurface()
                    }

                    // Улучшение видео (Апскейл + Нейросеть)
                    Button {
                        onInteraction()
                        showEnhancementPopover.toggle()
                    } label: {
                        roomyDockPill(
                            icon: "wand.and.stars",
                            text: compactEnhancementText,
                            highlight: player.activeInterpolation != .off || player.effectivePreset != .off
                        )
                    }
                    .buttonStyle(.plain)
                    .help("Апскейл и нейросетевая генерация кадров")
                    .popover(isPresented: $showEnhancementPopover) {
                        EnhancementRackPopover()
                            .environmentObject(appState)
                            .environmentObject(player)
                            .environmentObject(player.metrics)
                            .playerCinemaPopoverSurface()
                    }

                    // Единое меню настроек: Скорость · Субтитры · Перемотка · PiP · Статистика
                    Button {
                        onInteraction()
                        showBufferPopover.toggle()
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(showBufferPopover ? .cyan : .white)
                                .frame(width: 36, height: 36)
                                .background(
                                    Circle().fill(showBufferPopover ? Color.cyan.opacity(0.20) : Color.white.opacity(0.12))
                                )
                                .overlay(
                                    Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75)
                                )

                            if hasCustomSettingsActive {
                                Circle()
                                    .fill(Color.cyan)
                                    .frame(width: 7, height: 7)
                                    .offset(x: -2, y: 2)
                            }
                        }
                        .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Скорость, субтитры и параметры плеера")
                    .popover(isPresented: $showBufferPopover) {
                        unifiedPlayerSettingsPopover
                            .playerCinemaPopoverSurface()
                    }

                    // Картинка в картинке (PiP)
                    dockIconButton(
                        systemName: isPiPMode ? "pip.exit" : "pip.enter",
                        size: 15.5,
                        tint: isPiPMode ? .cyan : .white,
                        isActive: isPiPMode,
                        help: isPiPMode ? "Вернуть из «Картинки в картинке»" : "Картинка в картинке (PiP)"
                    ) {
                        onInteraction()
                        isPiPMode.toggle()
                    }

                    // Полный экран
                    dockIconButton(
                        systemName: appState.isPlayerFullscreen
                            ? "arrow.down.right.and.arrow.up.left"
                            : "arrow.up.left.and.arrow.down.right",
                        size: 15.5,
                        tint: appState.isPlayerFullscreen ? .cyan : .white,
                        isActive: appState.isPlayerFullscreen,
                        help: appState.isPlayerFullscreen ? "Выйти из полного экрана (Esc)" : "На весь экран (F)"
                    ) {
                        onInteraction()
                        appState.togglePlayerFullscreen()
                    }
                }
            }
        }
        .padding(.horizontal, appState.isPlayerFullscreen ? 26 : 22)
        .padding(.vertical, 15)
        .liquidGlass(cornerRadius: 20, material: .hudWindow, tintOpacity: 0.10, forceDarkCinema: true, clipContent: false)
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: dockMaxWidth)
    }

    /// Единое структурированное меню настроек плеера (Скорость, Субтитры, Перемотка, PiP, Статистика).
    private var unifiedPlayerSettingsPopover: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // 1. Скорость
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Label("Скорость воспроизведения", systemImage: "gauge.with.needle")
                            .font(.system(size: 13.5, weight: .bold))
                        Spacer()
                        Text(String(format: "%.2gx", player.playbackSpeed))
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundStyle(.cyan)
                    }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                        ForEach(speeds, id: \.self) { spd in
                            let isSelected = abs(player.playbackSpeed - spd) < 0.01
                            Button {
                                onInteraction()
                                player.setSpeed(spd)
                            } label: {
                                Text(String(format: "%.2gx", spd))
                                    .font(.system(size: 12.5, weight: isSelected ? .bold : .medium, design: .rounded))
                                    .foregroundStyle(isSelected ? .black : .white.opacity(0.92))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(isSelected ? Color.cyan : Color.white.opacity(0.10))
                                    )
                                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Divider()

                // 2. Субтитры
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(isOn: Binding(
                        get: { player.subtitlesEnabled },
                        set: { player.setSubtitlesEnabled($0) }
                    )) {
                        Label("Субтитры", systemImage: "captions.bubble")
                            .font(.system(size: 13.5, weight: .bold))
                    }

                    if !player.availableSubtitles.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(player.availableSubtitles) { sub in
                                let isSelected = player.subtitlesEnabled && player.activeSubtitleURL == sub.url
                                Button {
                                    player.selectSubtitleTrack(sub)
                                } label: {
                                    HStack(spacing: 7) {
                                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(isSelected ? .cyan : .secondary)
                                        Text(sub.language)
                                            .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                                        Spacer()
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(isSelected ? Color.cyan.opacity(0.14) : Color.secondary.opacity(0.08))
                                    )
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        if player.subtitlesEnabled {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Размер: \(Int(player.subtitleScale * 100))%")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                    Slider(value: Binding(
                                        get: { player.subtitleScale },
                                        set: { player.setSubtitleScale($0) }
                                    ), in: 0.6...2.0)
                                }
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Высота: \(player.subtitlePosition)%")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                    Slider(
                                        value: Binding(
                                            get: { Double(player.subtitlePosition) },
                                            set: { player.setSubtitlePosition(Int($0)) }
                                        ),
                                        in: 55...100,
                                        step: 1
                                    )
                                }
                            }
                        }
                    } else {
                        Text("Для текущей озвучки субтитры не переданы")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                }

                Divider()

                // 3. Перемотка и буфер
                VStack(alignment: .leading, spacing: 8) {
                    Text("Шаг перемотки")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        ForEach([5.0, 10.0, 15.0, 30.0], id: \.self) { step in
                            let isSelected = abs(appState.config.player.seekStepSeconds - step) < 0.5
                            Button {
                                appState.config.player.seekStepSeconds = step
                                appState.saveConfig()
                            } label: {
                                Text("\(Int(step))с")
                                    .font(.system(size: 12.5, weight: isSelected ? .bold : .medium, design: .rounded))
                                    .foregroundStyle(isSelected ? .black : .white.opacity(0.92))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 5.5)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(isSelected ? Color.cyan : Color.white.opacity(0.10))
                                    )
                                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text("Буфер видео: \(appState.config.player.bufferSizeMiB) МБ")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Slider(
                            value: Binding(
                                get: { Double(appState.config.player.bufferSizeMiB) },
                                set: {
                                    appState.config.player.bufferSizeMiB = Int($0)
                                    appState.saveConfig()
                                }
                            ),
                            in: 32...256,
                            step: 16
                        )
                    }
                }

                Divider()

                // 4. Режимы и внешний плеер
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Оверлей статистики GPU / FPS", isOn: $showStatsOverlay)
                        .font(.system(size: 13))

                    Button {
                        player.openInExternalPlayer()
                        showBufferPopover = false
                    } label: {
                        Label("Открыть во внешнем плеере", systemImage: "arrow.up.forward.app")
                            .font(.system(size: 13, weight: .medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(16)
        }
        .frame(width: 310, height: 398)
    }

    private func roomyDockPill(
        icon: String?,
        text: String,
        highlight: Bool = false,
        maxWidth: CGFloat? = nil
    ) -> some View {
        HStack(spacing: 6) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 13.5, weight: .semibold))
            }
            Text(text)
                .font(.system(size: 13.5, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(highlight ? .cyan : .white)
        .padding(.horizontal, 13)
        .frame(height: 36)
        .frame(maxWidth: maxWidth)
        .background(
            highlight ? Color.cyan.opacity(0.18) : Color.white.opacity(0.12),
            in: Capsule()
        )
        .overlay(
            Capsule().strokeBorder(
                highlight ? Color.cyan.opacity(0.42) : Color.white.opacity(0.18),
                lineWidth: 0.8
            )
        )
        .contentShape(Capsule())
    }

    private func dockIconButton(
        systemName: String,
        size: CGFloat,
        tint: Color = .white,
        isActive: Bool = false,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 36, height: 36)
                .background(
                    Circle().fill(isActive ? Color.cyan.opacity(0.20) : Color.white.opacity(0.08))
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    // MARK: - Раскрывающаяся панель серий с миниатюрами (кадр на 30% видео)

    private var episodesDrawerPanel: some View {
        let activeSeasonNum = tabManager.activeTab?.season ?? detail.seasons.first?.number ?? 1
        let activeEpisodeNum = tabManager.activeTab?.episode ?? 1
        let selectedSeasonNum = drawerSeasonNumber ?? activeSeasonNum
        let displayedSeason = detail.seasons.first(where: { $0.number == selectedSeasonNum }) ?? detail.seasons.first

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("Серии", systemImage: "rectangle.stack.fill")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(.white)

                if detail.seasons.count > 1 {
                    PassthroughHorizontalScrollView {
                        HStack(spacing: 6) {
                            ForEach(detail.seasons) { season in
                                let isSelected = season.number == (displayedSeason?.number ?? activeSeasonNum)
                                Button {
                                    onInteraction()
                                    drawerSeasonNumber = season.number
                                } label: {
                                    Text("Сезон \(season.number)")
                                        .font(.system(size: 12, weight: isSelected ? .bold : .medium))
                                        .foregroundStyle(isSelected ? .black : .white.opacity(0.88))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 4)
                                        .background(
                                            isSelected ? Color.cyan : Color.white.opacity(0.12),
                                            in: Capsule()
                                        )
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                } else if let s = displayedSeason {
                    Text("Сезон \(s.number) · \(s.episodes.count) сер.")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.65))
                }

                Spacer()

                Button {
                    onInteraction()
                    showEpisodesDrawer = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(.white.opacity(0.68))
                }
                .buttonStyle(.plain)
                .help("Скрыть панель серий")
            }

            if let season = displayedSeason {
                let episodeNamesByNum: [Int: String] = {
                    var map: [Int: String] = [:]
                    for ep in season.episodes {
                        if let name = episodeSubtitleName(season: ep.season, episode: ep.episode) {
                            map[ep.episode] = name
                        }
                    }
                    return map
                }()
                let hasAnyEpisodeName = !episodeNamesByNum.isEmpty

                HorizontalArrowCarousel(arrowVerticalOffset: -10, forceDarkArrows: true) {
                    LazyHStack(spacing: 11) {
                        ForEach(season.episodes) { ep in
                            let isCurrent = (ep.season == activeSeasonNum && ep.episode == activeEpisodeNum)
                            let isWatched = appState.isEpisodeWatched(titleId: detail.item.id, season: ep.season, episode: ep.episode)
                            PlayerEpisodeThumbnailCard(
                                detail: detail,
                                episode: ep,
                                episodeName: episodeNamesByNum[ep.episode],
                                reserveNameLine: hasAnyEpisodeName,
                                isCurrent: isCurrent,
                                isWatched: isWatched,
                                onSelect: {
                                    onInteraction()
                                    appState.selectEpisode(season: ep.season, episode: ep.episode)
                                }
                            )
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(height: hasAnyEpisodeName ? 136 : 118)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .liquidGlass(cornerRadius: 16, material: .hudWindow, tintOpacity: 0.12, forceDarkCinema: true)
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: dockMaxWidth)
    }

    private func episodeSubtitleName(season: Int, episode: Int) -> String? {
        detail.episodeDisplayName(season: season, episode: episode)
    }

    private func dockPill(icon: String?, text: String, highlight: Bool = false, maxWidth: CGFloat? = nil) -> some View {
        HStack(spacing: 5) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 11.5))
            }
            Text(text)
                .lineLimit(1)
                .frame(maxWidth: maxWidth)
        }
        .font(.system(size: 12.5, weight: .semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(highlight ? Color.white.opacity(0.24) : Color.white.opacity(0.12), in: Capsule())
        .overlay(
            Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6)
        )
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "00:00" }
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }
}

/// Изолированная карточка статистики `libmpv` — подписывается на `MPVMetricsState` только когда реально открыта.
private struct PlayerStatsOverlayCard: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var player: MPVEngine
    @EnvironmentObject private var metrics: MPVMetricsState

    var body: some View {
        let tel = metrics.telemetry
        VStack(alignment: .leading, spacing: 4) {
            Text("ДИАГНОСТИКА MPV · APPLE SILICON")
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .foregroundStyle(.cyan)
            statRow("Вывод / HW", "\(tel.videoOutput) / \(tel.hwdecState)")
            statRow("Разрешение", "\(tel.videoResolution) · \(appState.displayedQualityPillText)")
            statRow("Битрейт / CDN", tel.videoBitrateMbps > 0.05
                    ? String(format: "%.1f Мбит/с · %@", tel.videoBitrateMbps, tel.activeCDNHost)
                    : tel.activeCDNHost)
            statRow("Кадры/с", String(format: "%.1f → %.1f", tel.fps, tel.estimatedOutputFPS))
            statRow("Пропущено", "\(tel.droppedFrames)")
            statRow("Буфер", String(format: "%.1f с", tel.cacheDurationSeconds))
            statRow(
                "Апскейл",
                player.isUpscalerBypassedForHighRes && player.activePreset != .off
                    ? "Выкл (≥1440p)"
                    : tel.activePreset.shortName
            )
            statRow("Интерполяция", tel.interpolation.displayName)
            statRow("GPU / Нагрев", "~\(tel.estimatedGPULoadPercent)% · \(tel.thermalState)")
        }
        .padding(12)
        .liquidGlass(cornerRadius: 12, material: .hudWindow, tintOpacity: 0.14, forceDarkCinema: true)
    }

    private func statRow(_ label: String, _ value: String) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .foregroundStyle(.white.opacity(0.60))
                .frame(width: 92, alignment: .leading)
            Text(value)
                .foregroundStyle(.white)
        }
        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
    }
}

/// Карточка «Следующая серия» с собственным секундным таймером.
/// Не подписана на `player.currentTime` и не заставляет перерисовываться родительский HUD.
private struct NextEpisodeCountdownBanner: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var countdownModel: NextEpisodeCountdownModel

    let showEpisodesDrawer: Bool
    let isDockVisible: Bool
    let dockMaxWidth: CGFloat
    let dockHorizontalPadding: CGFloat
    let onInteraction: () -> Void

    var body: some View {
        if let countdown = countdownModel.secondsRemaining, let next = appState.nextEpisodeCandidate {
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    VStack(alignment: .leading, spacing: 11) {
                        HStack(spacing: 8) {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(Color.cyan)
                                    .frame(width: 6, height: 6)
                                Text("СЛЕДУЮЩАЯ СЕРИЯ · \(countdown) с")
                                    .font(.system(size: 10.5, weight: .heavy, design: .rounded))
                                    .tracking(0.5)
                                    .foregroundStyle(.white.opacity(0.75))
                            }

                            Spacer(minLength: 10)

                            Button {
                                onInteraction()
                                appState.cancelNextEpisodeCountdown()
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10.5, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.72))
                                    .frame(width: 24, height: 24)
                                    .background(Color.white.opacity(0.12), in: Circle())
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                        }

                        Text("Сезон \(next.season) · \(next.title)")
                            .font(.system(size: 15.5, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(2)

                        Button {
                            onInteraction()
                            appState.playNextEpisodeNow()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 12.5, weight: .bold))
                                Text("Смотреть сейчас")
                                    .font(.system(size: 13.5, weight: .bold))
                            }
                            .foregroundStyle(.black)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9.5)
                            .background(Color.white, in: Capsule())
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(16)
                    .frame(width: 268)
                    .liquidGlass(cornerRadius: 20, material: .hudWindow, tintOpacity: 0.10, forceDarkCinema: true)
                    .shadow(color: .black.opacity(0.45), radius: 18, y: 8)
                }
                .frame(maxWidth: dockMaxWidth)
                .padding(.horizontal, dockHorizontalPadding)
                .padding(.bottom, showEpisodesDrawer ? 282 : (isDockVisible ? 146 : 24))
            }
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .animation(.easeOut(duration: 0.22), value: isDockVisible)
        }
    }
}

private struct PlayerEpisodeThumbnailCard: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var downloadManager: DownloadManager
    let detail: MediaDetail
    let episode: EpisodeInfo
    let episodeName: String?
    let reserveNameLine: Bool
    let isCurrent: Bool
    let isWatched: Bool
    let onSelect: () -> Void

    @LocalState private var thumbnail: NSImage?
    @LocalState private var isLoading = false
    @LocalState private var pendingDeleteEpisode: DownloadedEpisodeRecord?

    var body: some View {
        // В онлайн-режиме всегда показываем постер тайтла (единый чистый вид, 0 лишней нагрузки);
        // реальные видеокадры показываем только для скачанных серий в офлайн-режиме.
        let resolvedThumb: NSImage? = appState.isActiveTabOffline
            ? (thumbnail ?? EpisodeThumbnailCache.shared.cachedThumbnail(
                titleId: detail.item.id,
                season: episode.season,
                episode: episode.episode
            ))
            : nil
        let activeDubId = appState.tabManager.activeTab?.selectedDubbingId ?? detail.activeDubbingId ?? detail.dubbings.first?.id ?? "111"
        let isDownloaded = downloadManager.isEpisodeDownloaded(titleId: detail.item.id, season: episode.season, episode: episode.episode, dubbingId: activeDubId)
        let activeJob = downloadManager.activeJob(for: detail.item.id, season: episode.season, episode: episode.episode, dubbingId: activeDubId)

        ZStack(alignment: .topTrailing) {
            Button(action: onSelect) {
                VStack(alignment: .leading, spacing: 5) {
                    ZStack {
                        if let resolvedThumb {
                            Image(nsImage: resolvedThumb)
                                .resizable()
                                .scaledToFill()
                        } else {
                            ZStack {
                                Color.black.opacity(0.45)
                                if let posterURL = detail.item.posterURL {
                                    CachedPosterView(url: posterURL, title: "", cornerRadius: 0, maxPixelSize: 360)
                                        .frame(width: 164, height: 92)
                                        .clipped()
                                        .overlay(Color.black.opacity(0.32))
                                }
                                if isLoading {
                                    ProgressView()
                                        .controlSize(.small)
                                        .tint(.white.opacity(0.85))
                                } else {
                                    Image(systemName: "play.circle.fill")
                                        .font(.system(size: 22))
                                        .foregroundStyle(.white.opacity(0.82))
                                        .shadow(color: .black.opacity(0.55), radius: 4, y: 1)
                                }
                            }
                        }
                    }
                    .frame(width: 164, height: 92)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(isCurrent ? Color.cyan : Color.white.opacity(0.16), lineWidth: isCurrent ? 2 : 0.75)
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            if isCurrent {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.cyan)
                            } else if isWatched {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.green)
                            }
                            Text("Серия \(episode.episode)")
                                .font(.system(size: 12, weight: isCurrent ? .bold : .semibold))
                                .foregroundStyle(isCurrent ? .cyan : .white.opacity(0.92))
                                .lineLimit(1)
                        }

                        if let episodeName {
                            Text(episodeName)
                                .font(.system(size: 11, weight: .regular))
                                .foregroundStyle(.white.opacity(0.50))
                                .lineLimit(1)
                        } else if reserveNameLine {
                            Text(" ")
                                .font(.system(size: 11, weight: .regular))
                                .lineLimit(1)
                        }
                    }
                    .frame(width: 164, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !appState.isActiveTabOffline {
                if let job = activeJob {
                    Button {
                        downloadManager.cancelJob(id: job.id)
                    } label: {
                        ProgressView().controlSize(.mini)
                            .frame(width: 26, height: 26)
                            .background(Color.black.opacity(0.68), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .padding(6)
                } else if isDownloaded {
                    Button {
                        if let record = downloadManager.offlineRecord(for: detail.item.id)?
                            .findDownloadedEpisode(season: episode.season, episode: episode.episode, dubbingId: activeDubId) {
                            pendingDeleteEpisode = record
                        }
                    } label: {
                        Image(systemName: "internaldrive.fill")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(.green)
                            .frame(width: 26, height: 26)
                            .background(Color.black.opacity(0.68), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .padding(6)
                    .help("Серия скачана · нажмите, чтобы удалить")
                } else {
                    Button {
                        appState.downloadSingleEpisode(detail: detail, season: episode.season, episode: episode.episode, episodeTitle: episodeName ?? episode.title)
                    } label: {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                            .frame(width: 26, height: 26)
                            .background(Color.black.opacity(0.64), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .padding(6)
                    .help("Скачать серию \(episode.episode)")
                }
            }
        }
        .alert(
            "Удалить скачанную серию с диска?",
            isPresented: Binding(
                get: { pendingDeleteEpisode != nil },
                set: { if !$0 { pendingDeleteEpisode = nil } }
            )
        ) {
            Button("Удалить", role: .destructive) {
                if let ep = pendingDeleteEpisode {
                    downloadManager.deleteEpisode(ep)
                }
                pendingDeleteEpisode = nil
            }
            Button("Отмена", role: .cancel) {
                pendingDeleteEpisode = nil
            }
        } message: {
            if let ep = pendingDeleteEpisode {
                Text("Сезон \(ep.season) · Серия \(ep.episode) (\(ep.dubbingName)) будет удалена из папки загрузок.")
            }
        }
        .task(id: "\(detail.item.id)-\(episode.season)-\(episode.episode)-\(appState.isActiveTabOffline)") {
            guard appState.isActiveTabOffline else {
                thumbnail = nil
                isLoading = false
                return
            }
            if let cached = EpisodeThumbnailCache.shared.cachedThumbnail(
                titleId: detail.item.id,
                season: episode.season,
                episode: episode.episode
            ) {
                thumbnail = cached
                isLoading = false
                return
            }
            isLoading = true
            let loaded = await appState.fetchEpisodeThumbnail(
                detail: detail,
                season: episode.season,
                episode: episode.episode
            )
            if !Task.isCancelled {
                thumbnail = loaded
                isLoading = false
            }
        }
    }
}

private extension Color {
    static let amberGold = Color(red: 1.0, green: 0.78, blue: 0.25)
}

// MARK: - Изолированные от основного HUD компоненты с подпиской на currentTime (0 лишних перерисовок док-панели)

private func formatPlayerClock(_ seconds: Double) -> String {
    guard seconds.isFinite && seconds >= 0 else { return "00:00" }
    let total = Int(seconds)
    let h = total / 3600
    let m = (total % 3600) / 60
    let s = total % 60
    if h > 0 {
        return String(format: "%d:%02d:%02d", h, m, s)
    }
    return String(format: "%02d:%02d", m, s)
}

private struct PlayerCenterPlayButton: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var player: MPVEngine
    @EnvironmentObject private var timeline: MPVTimelineState
    let onInteraction: () -> Void

    var body: some View {
        Button {
            onInteraction()
            if player.currentStreamURL == nil {
                appState.startActiveTabPlayback()
            } else {
                player.setPaused(false)
            }
        } label: {
            HStack(spacing: 10) {
                if appState.isStartingPlayback && player.currentStreamURL == nil {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                } else {
                    Image(systemName: "play.fill")
                        .font(.system(size: 20, weight: .bold))
                }
                Text(appState.isStartingPlayback && player.currentStreamURL == nil
                     ? "Загрузка видео…"
                     : (timeline.currentTime > 5 ? "Продолжить просмотр" : "Смотреть"))
                    .font(.system(size: 16, weight: .bold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 26)
            .padding(.vertical, 14)
            .liquidGlass(cornerRadius: 28, material: .hudWindow, tintOpacity: 0.16, forceDarkCinema: true)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct PlayerSkipSegmentBanner: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var player: MPVEngine
    @EnvironmentObject private var timeline: MPVTimelineState
    let detail: MediaDetail
    let showEpisodesDrawer: Bool
    let isDockVisible: Bool
    let dockMaxWidth: CGFloat
    let dockHorizontalPadding: CGFloat
    let onInteraction: () -> Void

    @LocalState private var dismissedSkipSegmentIDs: Set<String> = []
    @LocalState private var visibleSkipSegmentID: String?
    @LocalState private var skipAutoHideTask: Task<Void, Never>?

    private var currentSkipSegment: SkipSegment? {
        let segments = !appState.activeSkipSegments.isEmpty
            ? appState.activeSkipSegments
            : (appState.activeStreamBundle?.skipSegments ?? [])
        return segments.first(where: {
            timeline.currentTime >= $0.startSeconds
                && timeline.currentTime < ($0.endSeconds - 4)
                && !dismissedSkipSegmentIDs.contains($0.id)
        })
    }

    private func skipButtonLabel(for segment: SkipSegment) -> String {
        let isAnime = detail.item.contentType == .anime || detail.item.title.contains("[ТВ")
        switch segment.kind {
        case .intro:
            return isAnime ? "Пропустить опенинг" : "Пропустить заставку"
        case .credits:
            return isAnime ? "Пропустить эндинг" : "Пропустить титры"
        }
    }

    private func scheduleSkipButtonAutoHide(for segmentID: String) {
        skipAutoHideTask?.cancel()
        skipAutoHideTask = Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            if visibleSkipSegmentID == segmentID && player.isPlaying {
                visibleSkipSegmentID = nil
            }
        }
    }

    var body: some View {
        ZStack {
            if appState.nextEpisodeCandidate == nil,
               let activeSkip = currentSkipSegment,
               visibleSkipSegmentID == activeSkip.id {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        HStack(spacing: 0) {
                            Button {
                                onInteraction()
                                dismissedSkipSegmentIDs.insert(activeSkip.id)
                                visibleSkipSegmentID = nil
                                skipAutoHideTask?.cancel()
                                let isEndingNearEnd = (activeSkip.kind == .credits
                                    && timeline.duration > 0
                                    && activeSkip.endSeconds >= timeline.duration - 15
                                    && appState.nextEpisodeForActiveTab() != nil)
                                if isEndingNearEnd {
                                    appState.selectNextEpisode()
                                } else {
                                    player.seek(to: activeSkip.endSeconds)
                                }
                            } label: {
                                HStack(spacing: 9) {
                                    Text(skipButtonLabel(for: activeSkip))
                                        .font(.system(size: 13.5, weight: .bold))
                                        .foregroundStyle(.black)
                                    Text(formatPlayerClock(activeSkip.endSeconds))
                                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                                        .foregroundStyle(.black.opacity(0.62))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.black.opacity(0.08), in: Capsule())
                                    Image(systemName: "forward.end.fill")
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundStyle(.black)
                                }
                                .padding(.leading, 16)
                                .padding(.trailing, 12)
                                .padding(.vertical, 10)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Rectangle()
                                .fill(Color.black.opacity(0.14))
                                .frame(width: 1, height: 18)

                            Button {
                                onInteraction()
                                dismissedSkipSegmentIDs.insert(activeSkip.id)
                                visibleSkipSegmentID = nil
                                skipAutoHideTask?.cancel()
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(.black.opacity(0.55))
                                    .padding(.leading, 10)
                                    .padding(.trailing, 13)
                                    .padding(.vertical, 10)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        .background(Color.white.opacity(0.95), in: Capsule())
                        .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
                    }
                    .frame(maxWidth: dockMaxWidth)
                    .padding(.horizontal, dockHorizontalPadding)
                    .padding(.bottom, showEpisodesDrawer ? 282 : (isDockVisible ? 146 : 24))
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: visibleSkipSegmentID)
        .animation(.easeOut(duration: 0.22), value: isDockVisible)
        .onChange(of: detail.item.id) { _, _ in
            dismissedSkipSegmentIDs.removeAll()
            visibleSkipSegmentID = nil
            skipAutoHideTask?.cancel()
        }
        .onChange(of: player.currentStreamURL) { _, _ in
            dismissedSkipSegmentIDs.removeAll()
            visibleSkipSegmentID = nil
            skipAutoHideTask?.cancel()
        }
        .onChange(of: currentSkipSegment?.id, initial: true) { _, newSegID in
            skipAutoHideTask?.cancel()
            guard let newSegID else {
                visibleSkipSegmentID = nil
                return
            }
            visibleSkipSegmentID = newSegID
            if player.isPlaying {
                scheduleSkipButtonAutoHide(for: newSegID)
            }
        }
        .onChange(of: visibleSkipSegmentID, initial: true) { _, newID in
            appState.visibleSkipPromptID = newID
        }
        .onDisappear {
            if appState.visibleSkipPromptID == visibleSkipSegmentID {
                appState.visibleSkipPromptID = nil
            }
        }
        .onChange(of: player.isPlaying) { _, playing in
            guard let segID = currentSkipSegment?.id else { return }
            if playing {
                if visibleSkipSegmentID == nil && !dismissedSkipSegmentIDs.contains(segID) {
                    visibleSkipSegmentID = segID
                }
                if visibleSkipSegmentID == segID {
                    scheduleSkipButtonAutoHide(for: segID)
                }
            } else {
                skipAutoHideTask?.cancel()
            }
        }
    }
}

private struct PlayerTimelineScrubberRow: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var player: MPVEngine
    @EnvironmentObject private var timeline: MPVTimelineState
    let detail: MediaDetail
    let showEpisodesDrawer: Bool
    let onInteraction: () -> Void

    @LocalState private var isScrubbing = false
    @LocalState private var scrubTime: Double = 0
    @LocalState private var hoverTimePreview: Double?
    @LocalState private var hoverFraction: CGFloat = 0
    @LocalState private var hoverPreviewImage: NSImage?
    @LocalState private var hoverPreviewBucket: Int = -1
    @LocalState private var hoverPreviewTask: Task<Void, Never>?
    @LocalState private var hoverPreviewUnavailable: Bool = false
    @LocalState private var isTimelineHovered = false
    @LocalState private var showRemainingTime = false

    private var activeSkipSegmentsForTimeline: [SkipSegment] {
        !appState.activeSkipSegments.isEmpty
            ? appState.activeSkipSegments
            : (appState.activeStreamBundle?.skipSegments ?? [])
    }

    var body: some View {
        let totalDuration = max(timeline.duration, 1)
        let displayedTime = isScrubbing ? scrubTime : timeline.currentTime
        let progress = min(max(displayedTime / totalDuration, 0), 1)

        HStack(spacing: 14) {
            Text(formatPlayerClock(displayedTime))
                .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.95))
                .frame(width: 58, alignment: .trailing)

            GeometryReader { geo in
                let barWidth = max(1, geo.size.width)
                let trackHeight: CGFloat = (isTimelineHovered || isScrubbing) ? 8.5 : 5.5
                let activeFrac = CGFloat(progress)

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.22))
                        .frame(height: trackHeight)

                    if timeline.duration > 0 {
                        ForEach(activeSkipSegmentsForTimeline) { seg in
                            let startF = CGFloat(min(max(seg.startSeconds / totalDuration, 0), 1))
                            let endF = CGFloat(min(max(seg.endSeconds / totalDuration, 0), 1))
                            let segW = max(4, (endF - startF) * barWidth)
                            Capsule()
                                .fill(seg.kind == .intro ? Color.cyan.opacity(0.60) : Color.amberGold.opacity(0.60))
                                .frame(width: segW, height: trackHeight)
                                .offset(x: startF * barWidth)
                        }
                    }

                    Capsule()
                        .fill(Color.white)
                        .frame(width: max(0, activeFrac * barWidth), height: trackHeight)

                    if isTimelineHovered || isScrubbing {
                        Circle()
                            .fill(Color.white)
                            .frame(width: 15, height: 15)
                            .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
                            .offset(x: min(max(0, activeFrac * barWidth - 7.5), barWidth - 15))
                    }
                }
                .frame(height: 26)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let loc):
                        isTimelineHovered = true
                        let frac = min(max(loc.x / barWidth, 0), 1)
                        let target = Double(frac) * totalDuration
                        hoverFraction = frac
                        hoverTimePreview = target
                        requestScrubPreviewFrame(at: target)
                        onInteraction()
                    case .ended:
                        isTimelineHovered = false
                        if !isScrubbing {
                            hoverTimePreview = nil
                            hoverPreviewBucket = -1
                            hoverPreviewTask?.cancel()
                        }
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            onInteraction()
                            let frac = min(max(value.location.x / barWidth, 0), 1)
                            let target = Double(frac) * totalDuration
                            isScrubbing = true
                            scrubTime = target
                            hoverFraction = frac
                            hoverTimePreview = target
                            requestScrubPreviewFrame(at: target)
                        }
                        .onEnded { value in
                            onInteraction()
                            let frac = min(max(value.location.x / barWidth, 0), 1)
                            let target = Double(frac) * totalDuration
                            isScrubbing = false
                            player.seek(to: target)
                            if !isTimelineHovered {
                                hoverTimePreview = nil
                                hoverPreviewBucket = -1
                                hoverPreviewTask?.cancel()
                            }
                        }
                )
            }
            .frame(height: 26)
            .animation(.easeOut(duration: 0.14), value: isTimelineHovered || isScrubbing)

            Button {
                onInteraction()
                showRemainingTime.toggle()
            } label: {
                let remaining = max(0, timeline.duration - displayedTime)
                Text(showRemainingTime && timeline.duration > 0 ? "-\(formatPlayerClock(remaining))" : formatPlayerClock(timeline.duration))
                    .font(.system(size: 13.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.76))
                    .frame(width: 64, height: 26, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Нажмите, чтобы переключить оставшееся / общее время")
        }
        .overlay(alignment: .topLeading) {
            if let preview = hoverTimePreview, !showEpisodesDrawer {
                GeometryReader { rowGeo in
                    let trackLeft: CGFloat = 72
                    let trackRight: CGFloat = 78
                    let trackW = max(1, rowGeo.size.width - trackLeft - trackRight)
                    let rawX = trackLeft + hoverFraction * trackW

                    if hoverPreviewImage != nil || !hoverPreviewUnavailable {
                        let cardW: CGFloat = 176
                        let cardH: CGFloat = 100
                        let clampedX = min(max(cardW / 2 - 14, rawX), max(cardW / 2 - 14, rowGeo.size.width - cardW / 2 + 14))

                        ZStack(alignment: .bottom) {
                            Color.black.opacity(0.92)
                            if let img = hoverPreviewImage {
                                Image(nsImage: img)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: cardW, height: cardH)
                                    .clipped()
                            } else {
                                // Пока кадр превью подгружается — чистый тёмный фон с индикатором (без размытого постера)
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(.white.opacity(0.75))
                                    .frame(width: cardW, height: cardH - 22)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                            }
                            LinearGradient(
                                colors: [Color.clear, Color.black.opacity(0.78)],
                                startPoint: .center,
                                endPoint: .bottom
                            )
                            Text(formatPlayerClock(preview))
                                .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 3)
                                .background(Color.black.opacity(0.80), in: Capsule())
                                .padding(.bottom, 6)
                        }
                        .frame(width: cardW, height: cardH)
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.28), lineWidth: 1)
                        )
                        .shadow(color: .black.opacity(0.55), radius: 14, y: 6)
                        .position(x: clampedX, y: -(cardH / 2 + 27))
                    } else {
                        // Если поток не поддерживает извлечение кадров превью — компактная капсула со временем
                        let pillHalfW: CGFloat = 42
                        let clampedX = min(max(pillHalfW, rawX), max(pillHalfW, rowGeo.size.width - pillHalfW))

                        Text(formatPlayerClock(preview))
                            .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 5)
                            .background(Color.black.opacity(0.84), in: Capsule())
                            .overlay(
                                Capsule()
                                    .strokeBorder(Color.white.opacity(0.26), lineWidth: 0.9)
                            )
                            .shadow(color: .black.opacity(0.45), radius: 10, y: 4)
                            .position(x: clampedX, y: -22)
                    }
                }
                .allowsHitTesting(false)
            }
        }
        .onChange(of: player.currentStreamURL) { _, _ in
            hoverPreviewTask?.cancel()
            hoverPreviewImage = nil
            hoverPreviewBucket = -1
            hoverPreviewUnavailable = false
        }
        .onChange(of: detail.item.id) { _, _ in
            hoverPreviewTask?.cancel()
            hoverPreviewImage = nil
            hoverPreviewBucket = -1
            hoverPreviewUnavailable = false
        }
    }

    private func requestScrubPreviewFrame(at seconds: Double) {
        guard player.duration > 0,
              let url = ScrubPreviewGenerator.previewURL(from: appState.activeStreamBundle, fallbackURL: player.currentStreamURL) else {
            return
        }
        let bucket = ScrubPreviewGenerator.bucketSeconds(for: seconds)
        if let cached = ScrubPreviewGenerator.shared.cachedFrame(for: url, at: seconds) {
            hoverPreviewBucket = bucket
            hoverPreviewImage = cached
            hoverPreviewUnavailable = false
            return
        }
        guard bucket != hoverPreviewBucket else { return }
        hoverPreviewBucket = bucket
        let headers = player.currentStreamHeaders
        let fallbackURL = player.currentStreamURL

        hoverPreviewTask?.cancel()
        hoverPreviewTask = Task {
            try? await Task.sleep(nanoseconds: 40_000_000)
            guard !Task.isCancelled else { return }
            var img = await ScrubPreviewGenerator.shared.frame(for: url, headers: headers, at: seconds)
            if img == nil, let fallbackURL, fallbackURL != url, !Task.isCancelled {
                img = await ScrubPreviewGenerator.shared.frame(for: fallbackURL, headers: headers, at: seconds)
            }
            guard !Task.isCancelled else { return }
            if let img {
                if self.hoverPreviewBucket == bucket {
                    self.hoverPreviewImage = img
                    self.hoverPreviewUnavailable = false
                }
            } else if self.hoverPreviewBucket == bucket {
                self.hoverPreviewBucket = -1
                if self.hoverPreviewImage == nil {
                    self.hoverPreviewUnavailable = true
                }
            }
        }
    }
}
