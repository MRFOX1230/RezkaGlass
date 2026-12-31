import Foundation
import Testing
@testable import RezkaCore
@testable import RezkaPlayer

@Suite("Apple Silicon Adaptive Performance Governor")
struct PerformanceGovernorTests {
    @Test("Steps down interpolation first, then heavy shaders on sustained frame drops")
    func sustainedFrameDropsStepDownInterpolationThenShaders() {
        let gov = PerformanceGovernor(isEnabled: true, maxDroppedFramesPerWindow: 6, cooldownSeconds: 1.0)
        let t0 = Date()

        let d1 = gov.evaluate(
            droppedFramesTotal: 8,
            thermalState: .nominal,
            currentPreset: .anime4kModeAA,
            currentInterpolation: .mitchell,
            now: t0
        )
        #expect(d1 == nil)

        let d2 = gov.evaluate(
            droppedFramesTotal: 18,
            thermalState: .nominal,
            currentPreset: .anime4kModeAA,
            currentInterpolation: .mitchell,
            now: t0.addingTimeInterval(2.0)
        )
        #expect(d2?.newInterpolation == .off)
        #expect(d2?.newPreset == .anime4kModeAA)

        _ = gov.evaluate(
            droppedFramesTotal: 28,
            thermalState: .nominal,
            currentPreset: .anime4kModeAA,
            currentInterpolation: .off,
            now: t0.addingTimeInterval(4.0)
        )
        let d3 = gov.evaluate(
            droppedFramesTotal: 38,
            thermalState: .nominal,
            currentPreset: .anime4kModeAA,
            currentInterpolation: .off,
            now: t0.addingTimeInterval(6.0)
        )
        #expect(d3?.newPreset == .anime4kModeA)
    }

    @Test("Steps down immediately under serious thermal pressure")
    func thermalPressureImmediateStepDown() {
        let gov = PerformanceGovernor(isEnabled: true, maxDroppedFramesPerWindow: 10, cooldownSeconds: 5.0)
        let decision = gov.evaluate(
            droppedFramesTotal: 0,
            thermalState: .serious,
            currentPreset: .anime4kModeA,
            currentInterpolation: .off,
            now: Date()
        )
        #expect(decision?.newPreset == .anime4kFast)
    }
}
