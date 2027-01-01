import SwiftUI
import AppKit
import RezkaCore
import RezkaPlayer

/// Нативное плавающее окно «Картинка в картинке» (PiP) поверх всех окон и полноэкранных приложений.
/// Переиспользует единственный экземпляр `MPVEngine` без перезапуска видео и без расхода лишней памяти.
@MainActor
final class PiPWindowController: NSObject, NSWindowDelegate {
    private let panel: NSPanel
    private let onExitPiP: (_ restoreMainWindow: Bool, _ pausePlayback: Bool) -> Void
    private var lastSavedFrame: NSRect?

    init(
        appState: AppState,
        tabManager: TabManager,
        onExitPiP: @escaping (_ restoreMainWindow: Bool, _ pausePlayback: Bool) -> Void
    ) {
        self.onExitPiP = onExitPiP

        let defaultWidth: CGFloat = 480
        let defaultHeight: CGFloat = 270
        let screenFrame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = NSPoint(
            x: screenFrame.maxX - defaultWidth - 28,
            y: screenFrame.minY + 28
        )
        let initialRect = NSRect(origin: origin, size: NSSize(width: defaultWidth, height: defaultHeight))

        let panel = PiPPanel(
            contentRect: initialRect,
            styleMask: [.borderless, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.aspectRatio = NSSize(width: 16, height: 9)
        panel.minSize = NSSize(width: 320, height: 180)
        panel.maxSize = NSSize(width: 960, height: 540)
        panel.isReleasedWhenClosed = false
        self.panel = panel

        super.init()
        panel.delegate = self

        let rootView = PiPPlayerView(
            onReturnToMainWindow: { [weak self] in
                self?.closePiP(restoreMainWindow: true, pausePlayback: false)
            },
            onCloseAndPause: { [weak self] in
                self?.closePiP(restoreMainWindow: false, pausePlayback: true)
            }
        )
        .environmentObject(appState)
        .environmentObject(tabManager)
        .environmentObject(appState.player)
        .environmentObject(appState.player.timeline)

        let hostingView = NSHostingView(rootView: rootView)
        hostingView.frame = NSRect(origin: .zero, size: initialRect.size)
        hostingView.autoresizingMask = [.width, .height]
        panel.contentView = hostingView
    }

    func show() {
        if let saved = lastSavedFrame {
            panel.setFrame(saved, display: true)
        }
        panel.orderFrontRegardless()
    }

    func hide() {
        lastSavedFrame = panel.frame
        panel.orderOut(nil)
    }

    private func closePiP(restoreMainWindow: Bool, pausePlayback: Bool) {
        lastSavedFrame = panel.frame
        panel.orderOut(nil)
        onExitPiP(restoreMainWindow, pausePlayback)
    }

    func windowWillClose(_ notification: Notification) {
        lastSavedFrame = panel.frame
        onExitPiP(false, false)
    }
}

private final class PiPPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private struct PiPPlayerView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var tabManager: TabManager
    @EnvironmentObject private var player: MPVEngine
    @EnvironmentObject private var timeline: MPVTimelineState

    let onReturnToMainWindow: () -> Void
    let onCloseAndPause: () -> Void

    @LocalState private var isHovered = false
    @LocalState private var isScrubbing = false
    @LocalState private var scrubValue: Double = 0

    var body: some View {
        ZStack {
            Color.black

            MPVMetalHostView(
                engine: player,
                holdThresholdMs: appState.config.player.holdThresholdMilliseconds,
                holdSpeedMultiplier: appState.config.player.holdToSpeedMultiplier,
                seekStepSeconds: appState.config.player.seekStepSeconds,
                allowsWindowDrag: true,
                onSingleClick: {
                    player.togglePlayPause()
                },
                onDoubleClick: {
                    onReturnToMainWindow()
                },
                onPointerActivity: {
                    if !isHovered {
                        isHovered = true
                    }
                },
                onEscapeKey: {
                    onReturnToMainWindow()
                },
                onToggleFullscreenKey: {
                    onReturnToMainWindow()
                },
                onPreviousEpisodeKey: {
                    appState.selectPreviousEpisode()
                },
                onNextEpisodeKey: {
                    appState.selectNextEpisode()
                }
            )

            // Индикатор 2x при удержании
            if player.isHoldSpeedActive {
                VStack {
                    HStack(spacing: 5) {
                        Text(String(format: "%.1fx", player.playbackSpeed))
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                        Image(systemName: "forward.fill")
                            .font(.system(size: 10, weight: .bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.68), in: Capsule())
                    .padding(.top, 12)
                    Spacer()
                }
                .allowsHitTesting(false)
            }

            // Компактный HUD при наведении мыши (скрывается на время ускорения удержанием)
            if !player.isHoldSpeedActive && (isHovered || !player.isPlaying || isScrubbing) {
                pipControlsOverlay
                    .transition(.opacity.animation(.easeOut(duration: 0.16)))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.22), lineWidth: 1)
        )
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.16)) {
                isHovered = hovering
            }
        }
    }

    private var pipControlsOverlay: some View {
        ZStack {
            // Мягкие верхний и нижний градиенты для читаемости кнопок
            VStack(spacing: 0) {
                LinearGradient(
                    colors: [Color.black.opacity(0.68), Color.clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 54)
                Spacer()
                LinearGradient(
                    colors: [Color.clear, Color.black.opacity(0.75)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 62)
            }
            .allowsHitTesting(false)

            VStack {
                // Верхняя панель: закрыть, вернуть в окно, название
                HStack(spacing: 7) {
                    pipCircleButton(systemName: "xmark", size: 11, help: "Закрыть PiP и поставить на паузу") {
                        onCloseAndPause()
                    }

                    pipCircleButton(systemName: "pip.exit", size: 12, help: "Вернуть в основное окно") {
                        onReturnToMainWindow()
                    }

                    Spacer(minLength: 8)

                    if let tab = tabManager.activeTab {
                        let subtitle: String = tab.contentType.isEpisodic
                            ? "С\(tab.season) · Сер. \(tab.episode)"
                            : ""
                        HStack(spacing: 5) {
                            Text(tab.title)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            if !subtitle.isEmpty {
                                Text(subtitle)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.72))
                                    .lineLimit(1)
                            }
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.black.opacity(0.52), in: Capsule())
                        .allowsHitTesting(false)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 10)

                Spacer()

                // Центральные кнопки транспорта
                HStack(spacing: 18) {
                    pipCircleButton(systemName: "gobackward.10", size: 15, diameter: 34, help: "Назад на 10 с") {
                        player.seekRelative(-appState.config.player.seekStepSeconds)
                    }

                    Button {
                        player.togglePlayPause()
                    } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(.white)
                            .offset(x: player.isPlaying ? 0 : 1.5)
                            .frame(width: 44, height: 44)
                            .background(Color.black.opacity(0.60), in: Circle())
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.28), lineWidth: 1))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Воспроизведение / Пауза")

                    pipCircleButton(systemName: "goforward.10", size: 15, diameter: 34, help: "Вперёд на 10 с") {
                        player.seekRelative(appState.config.player.seekStepSeconds)
                    }
                }

                Spacer()

                // Нижняя полоска таймлайна + громкость
                let totalDuration = max(timeline.duration, 1)
                let displayedTime = isScrubbing ? scrubValue : timeline.currentTime
                let progress = min(max(displayedTime / totalDuration, 0), 1)

                HStack(spacing: 8) {
                    Text(formatTime(displayedTime))
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.90))

                    GeometryReader { geo in
                        let w = max(1, geo.size.width)
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.white.opacity(0.26))
                                .frame(height: 4)
                            Capsule()
                                .fill(Color.white)
                                .frame(width: CGFloat(progress) * w, height: 4)
                        }
                        .frame(height: 18)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { val in
                                    isScrubbing = true
                                    let frac = min(max(val.location.x / w, 0), 1)
                                    scrubValue = Double(frac) * totalDuration
                                }
                                .onEnded { val in
                                    let frac = min(max(val.location.x / w, 0), 1)
                                    isScrubbing = false
                                    player.seek(to: Double(frac) * totalDuration)
                                }
                        )
                    }
                    .frame(height: 18)

                    Text(formatTime(timeline.duration))
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.70))

                    Button {
                        player.toggleMute()
                    } label: {
                        Image(systemName: player.isMuted || player.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.88))
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Выключить / включить звук")
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            }
        }
    }

    private func pipCircleButton(
        systemName: String,
        size: CGFloat,
        diameter: CGFloat = 28,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: diameter, height: diameter)
                .background(Color.black.opacity(0.56), in: Circle())
                .overlay(Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.8))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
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
