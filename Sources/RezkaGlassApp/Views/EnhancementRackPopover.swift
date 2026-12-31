import SwiftUI
import RezkaCore
import RezkaPlayer

struct EnhancementRackPopover: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var player: MPVEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Улучшение видео", systemImage: "wand.and.stars")
                    .font(.system(size: 14, weight: .bold))
                Spacer()
                Text("GPU ~\(player.telemetry.estimatedGPULoadPercent)%")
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
        .frame(width: 340)
    }

    private var gpuLoadColor: Color {
        let load = player.telemetry.estimatedGPULoadPercent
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
        case .simple2x: return "Нейросеть FSRCNNX 2x CNN + CAS (лучше для кино и сериалов)"
        case .anime4kFast: return "Официальный Anime4K v4 CNN-S (быстрый для M1)"
        case .anime4kModeA: return "Официальный Anime4K v4 Mode A (восстановление + 2× CNN)"
        case .anime4kModeAA: return "Официальный Anime4K v4 Mode A+A (максимум деталей, M1 Pro/Max)"
        }
    }
}
