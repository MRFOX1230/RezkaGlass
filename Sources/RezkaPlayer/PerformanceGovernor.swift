import Foundation
import RezkaCore

public struct GovernorDecision: Equatable, Sendable {
    public let newPreset: UpscalePreset
    public let newInterpolation: InterpolationMode
    public let reason: String

    public init(newPreset: UpscalePreset, newInterpolation: InterpolationMode, reason: String) {
        self.newPreset = newPreset
        self.newInterpolation = newInterpolation
        self.reason = reason
    }
}

/// Адаптивный контроллер производительности для Apple Silicon (M1 / M1 Pro / M2+).
/// Отслеживает просадки кадров и нагрев macOS, автоматически снижая тяжесть эффектов.
public final class PerformanceGovernor: @unchecked Sendable {
    public var isEnabled: Bool
    public var maxDroppedFramesPerWindow: Int
    public var cooldownSeconds: TimeInterval

    private var lastDroppedFrameTotal: Int = 0
    private var consecutiveHighDropWindows: Int = 0
    private var lastStepDownAt: Date = .distantPast

    public init(
        isEnabled: Bool = true,
        maxDroppedFramesPerWindow: Int = 8,
        cooldownSeconds: TimeInterval = 8.0
    ) {
        self.isEnabled = isEnabled
        self.maxDroppedFramesPerWindow = max(2, maxDroppedFramesPerWindow)
        self.cooldownSeconds = cooldownSeconds
    }

    public func reset() {
        lastDroppedFrameTotal = 0
        consecutiveHighDropWindows = 0
        lastStepDownAt = .distantPast
    }

    public func evaluate(
        droppedFramesTotal: Int,
        thermalState: ProcessInfo.ThermalState,
        currentPreset: UpscalePreset,
        currentInterpolation: InterpolationMode,
        now: Date = Date()
    ) -> GovernorDecision? {
        guard isEnabled else { return nil }

        let deltaDrops = max(0, droppedFramesTotal - lastDroppedFrameTotal)
        lastDroppedFrameTotal = droppedFramesTotal

        guard now.timeIntervalSince(lastStepDownAt) >= cooldownSeconds else {
            return nil
        }

        if thermalState == .serious || thermalState == .critical {
            if currentInterpolation != .off {
                lastStepDownAt = now
                consecutiveHighDropWindows = 0
                return GovernorDecision(
                    newPreset: currentPreset,
                    newInterpolation: .off,
                    reason: "Повышенный нагрев — отключена генерация кадров"
                )
            }
            let lower = currentPreset.steppedDown
            if lower != currentPreset {
                lastStepDownAt = now
                consecutiveHighDropWindows = 0
                return GovernorDecision(
                    newPreset: lower,
                    newInterpolation: currentInterpolation,
                    reason: "Повышенный нагрев — пресет снижен до «\(lower.shortName)»"
                )
            }
            return nil
        }

        if deltaDrops >= maxDroppedFramesPerWindow {
            consecutiveHighDropWindows += 1
        } else {
            consecutiveHighDropWindows = 0
            return nil
        }

        guard consecutiveHighDropWindows >= 2 else { return nil }
        consecutiveHighDropWindows = 0

        if currentInterpolation != .off {
            lastStepDownAt = now
            return GovernorDecision(
                newPreset: currentPreset,
                newInterpolation: .off,
                reason: "Просадка кадров (\(deltaDrops)) — отключена генерация кадров"
            )
        }

        let lower = currentPreset.steppedDown
        if lower != currentPreset {
            lastStepDownAt = now
            return GovernorDecision(
                newPreset: lower,
                newInterpolation: currentInterpolation,
                reason: "Просадка кадров (\(deltaDrops)) — пресет снижен до «\(lower.shortName)»"
            )
        }

        return nil
    }
}
