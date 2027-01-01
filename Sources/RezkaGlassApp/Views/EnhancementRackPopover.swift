import SwiftUI
import RezkaCore
import RezkaPlayer

struct EnhancementRackPopover: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var player: MPVEngine
    @EnvironmentObject private var metrics: MPVMetricsState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label("Улучшение видео", systemImage: "wand.and.stars")
                        .font(.system(size: 14, weight: .bold))
                    Spacer()
                    Text("GPU ~\(metrics.telemetry.estimatedGPULoadPercent)%")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(gpuLoadColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(gpuLoadColor.opacity(0.16), in: Capsule())
                }

                Divider().opacity(0.16)

                VStack(alignment: .leading, spacing: 6) {
                    Text("АПСКЕЙЛ И ШЕЙДЕРЫ (GLSL)")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white.opacity(0.48))

                    if player.isUpscalerBypassedForHighRes && player.activePreset != .off {
                        HStack(spacing: 6) {
                            Image(systemName: "sparkles.tv")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.cyan)
                            Text("Автоотключение для ≥1440p (2K/4K): выбранный пресет вернётся на 1080p и ниже")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.white.opacity(0.78))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(Color.cyan.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.cyan.opacity(0.28), lineWidth: 0.7)
                        )
                    }

                    ForEach(UpscalePreset.allCases) { preset in
                        let selected = player.activePreset == preset
                        Button {
                            appState.updateEnhancementPreset(preset, rememberForCurrentType: true)
                        } label: {
                            HStack {
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected ? .cyan : .white.opacity(0.35))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(preset.displayName)
                                        .font(.system(size: 12, weight: selected ? .semibold : .regular))
                                    Text(subtitle(for: preset))
                                        .font(.system(size: 10))
                                        .foregroundStyle(.white.opacity(0.5))
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(selected ? Color.cyan.opacity(0.16) : Color.white.opacity(0.04))
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }

                Divider().opacity(0.16)

                // Резкость и насыщенность видео (GPU-фильтры libmpv в реальном времени)
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("КАРТИНКА (РЕЗКОСТЬ И ЦВЕТ)")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white.opacity(0.48))
                        Spacer()
                        if player.videoSharpness > 0.01 || abs(player.videoSaturation) >= 1 {
                            Button("Сбросить") {
                                appState.resetVideoPictureControls()
                            }
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.cyan)
                            .buttonStyle(.plain)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Label("Резкость", systemImage: "triangle.lefthalf.filled")
                                .font(.system(size: 12, weight: .medium))
                            Spacer()
                            Text(player.videoSharpness > 0.01 ? String(format: "+%.2f", player.videoSharpness) : "0 (выкл)")
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(player.videoSharpness > 0.01 ? .cyan : .white.opacity(0.55))
                        }
                        Slider(
                            value: Binding(
                                get: { player.videoSharpness },
                                set: { appState.updateVideoSharpness($0) }
                            ),
                            in: 0.0...1.5,
                            step: 0.05
                        )
                        .controlSize(.small)
                        .tint(.cyan)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Label("Насыщенность", systemImage: "drop.halffull")
                                .font(.system(size: 12, weight: .medium))
                            Spacer()
                            let sat = Int(player.videoSaturation.rounded())
                            Text(sat > 0 ? "+\(sat)%" : "\(sat)%")
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(sat != 0 ? .cyan : .white.opacity(0.55))
                        }
                        Slider(
                            value: Binding(
                                get: { player.videoSaturation },
                                set: { appState.updateVideoSaturation($0) }
                            ),
                            in: -50.0...50.0,
                            step: 1.0
                        )
                        .controlSize(.small)
                        .tint(.cyan)
                    }
                }

                Divider().opacity(0.16)

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("НЕЙРО-ГЕНЕРАЦИЯ КАДРОВ")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if player.activeInterpolation != .off {
                            Text("Apple Neural Engine")
                                .font(.system(size: 10, weight: .bold, design: .rounded))
                                .foregroundStyle(.cyan)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.cyan.opacity(0.16), in: Capsule())
                        }
                    }

                    HStack(spacing: 6) {
                        ForEach(InterpolationMode.allCases) { mode in
                            let isSelected = player.activeInterpolation == mode
                            Button {
                                appState.updateInterpolation(mode)
                            } label: {
                                Text(shortInterpolationLabel(mode))
                                    .font(.system(size: 12, weight: isSelected ? .bold : .medium, design: .rounded))
                                    .foregroundStyle(isSelected ? .black : .white.opacity(0.92))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6.5)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(isSelected ? Color.cyan : Color.white.opacity(0.10))
                                    )
                                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Text(interpolationSubtitle(for: player.activeInterpolation))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                Divider().opacity(0.16)

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Адаптивный контроллер M1 / M1 Pro")
                            .font(.system(size: 12, weight: .semibold))
                        Text("Автоснижение нагрузки при просадках кадров или нагреве")
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { appState.config.enhancements.governorEnabled },
                        set: {
                            appState.config.enhancements.governorEnabled = $0
                            appState.saveConfig()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }
            }
            .padding(14)
        }
        .frame(width: 356, height: 550)
    }

    private var gpuLoadColor: Color {
        let load = metrics.telemetry.estimatedGPULoadPercent
        if load >= 65 { return .orange }
        if load >= 35 { return .cyan }
        return .green
    }

    private func shortInterpolationLabel(_ mode: InterpolationMode) -> String {
        switch mode {
        case .off: return "Выкл"
        case .oversample: return "2x (48 к/с)"
        case .mitchell: return "3x (72 к/с)"
        }
    }

    private func interpolationSubtitle(for mode: InterpolationMode) -> String {
        switch mode {
        case .off: return "Исходная частота кадров видео (24/30 к/с)"
        case .oversample: return "Нейросеть Apple ML (2x: 24→48 / 30→60 к/с, Neural Engine)"
        case .mitchell: return "Нейросеть Apple ML (3x: 24→72 / 30→90 к/с, Neural Engine)"
        }
    }

    private func subtitle(for preset: UpscalePreset) -> String {
        switch preset {
        case .off: return "Минимальное энергопотребление"
        case .ssimSuperRes: return "Сверхбыстрый SSIM-апскейл без артефактов (идеален с ML 2x/3x)"
        case .simple2x: return "Нейросеть FSRCNNX 8 CNN + CAS (баланс для кино и сериалов)"
        case .fsrcnnx16: return "16-канальная FSRCNNX 16 + SSimSuperRes (эталон для кино и сериалов)"
        case .anime4kFast: return "Официальный Anime4K v4 CNN-S (быстрый для M1)"
        case .anime4kModeA: return "Официальный Anime4K v4 Mode A (восстановление + 2× CNN)"
        case .anime4kModeAA: return "Официальный Anime4K v4 Mode A+A (двойная CNN-M, M1 Pro/Max)"
        case .anime4kModeAHQ: return "Официальный Anime4K v4 Mode A HQ (CNN-VL, максимум чёткости контуров)"
        }
    }
}
