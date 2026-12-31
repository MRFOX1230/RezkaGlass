import Foundation
import RezkaCore

/// Translates `UpscalePreset` and `InterpolationMode` into concrete `libmpv`
/// shader chains and scaling/sync properties optimized for Apple Silicon.
public struct VideoEnhancementPipeline: Sendable {
    public let shaderDirectory: URL

    public init(shaderDirectory: URL? = nil) {
        if let shaderDirectory {
            self.shaderDirectory = shaderDirectory
        } else {
            self.shaderDirectory = Self.discoverShaderDirectory()
        }
    }

    public static func discoverShaderDirectory() -> URL {
        // 1. SwiftPM / App bundle Shaders directory
        if let bundleURL = Bundle.main.resourceURL?.appendingPathComponent("Shaders"),
           FileManager.default.fileExists(atPath: bundleURL.path) {
            return bundleURL
        }
        // 2. Development checkout relative to executable or CWD
        let cwdURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Shaders")
        if FileManager.default.fileExists(atPath: cwdURL.path) {
            return cwdURL
        }
        return cwdURL
    }

    public struct MPVShaderDirective: Sendable, Equatable {
        public let scale: String
        public let cscale: String
        public let dscale: String
        public let glslShaders: [String]
        public let estimatedGPULoadPercent: Int
    }

    public func directive(for preset: UpscalePreset) -> MPVShaderDirective {
        let path: (String) -> String = { filename in
            shaderDirectory.appendingPathComponent(filename).path
        }

        switch preset {
        case .off:
            return MPVShaderDirective(
                scale: "bilinear",
                cscale: "bilinear",
                dscale: "mitchell",
                glslShaders: [],
                estimatedGPULoadPercent: 8
            )

        case .simple2x:
            // Ultra-lightweight Apple Silicon preset: ewa_lanczossharp + single-pass CAS
            let cas = path("Simple2x_CAS.glsl")
            let shaders = FileManager.default.fileExists(atPath: cas) ? [cas] : []
            return MPVShaderDirective(
                scale: "ewa_lanczossharp",
                cscale: "spline36",
                dscale: "mitchell",
                glslShaders: shaders,
                estimatedGPULoadPercent: 18
            )

        case .anime4kFast:
            // M1 Base safe Anime4K: Highlight clamp + Fast Lite single-pass edge restoration
            let candidates = [
                path("Anime4K_Clamp_Highlights.glsl"),
                path("Anime4K_Fast_Lite.glsl")
            ].filter { FileManager.default.fileExists(atPath: $0) }
            return MPVShaderDirective(
                scale: "spline36",
                cscale: "spline36",
                dscale: "mitchell",
                glslShaders: candidates,
                estimatedGPULoadPercent: 32
            )

        case .anime4kModeA:
            // Anime4K Mode A: Clamp + Restore + Upscale x2
            let candidates = [
                path("Anime4K_Clamp_Highlights.glsl"),
                path("Anime4K_Restore_CNN_M.glsl"),
                path("Anime4K_Upscale_CNN_x2_M.glsl")
            ].filter { FileManager.default.fileExists(atPath: $0) }
            return MPVShaderDirective(
                scale: "ewa_lanczossharp",
                cscale: "spline36",
                dscale: "mitchell",
                glslShaders: candidates,
                estimatedGPULoadPercent: 54
            )

        case .anime4kModeAA:
            // Anime4K Mode A+A: Double restoration + Upscale x2 (M1 Pro / Max recommended)
            let candidates = [
                path("Anime4K_Clamp_Highlights.glsl"),
                path("Anime4K_Restore_CNN_M.glsl"),
                path("Anime4K_Upscale_CNN_x2_M.glsl"),
                path("Anime4K_Restore_CNN_M.glsl")
            ].filter { FileManager.default.fileExists(atPath: $0) }
            return MPVShaderDirective(
                scale: "ewa_lanczossharp",
                cscale: "ewa_lanczossharp",
                dscale: "mitchell",
                glslShaders: candidates,
                estimatedGPULoadPercent: 72
            )
        }
    }

    public struct InterpolationDirective: Sendable, Equatable {
        public let videoSync: String
        public let interpolation: Bool
        public let tscale: String
        public let interpolationThreshold: Double
        public let additionalGPULoadPercent: Int
    }

    public func interpolationDirective(for mode: InterpolationMode) -> InterpolationDirective {
        switch mode {
        case .off:
            return InterpolationDirective(
                videoSync: "audio",
                interpolation: false,
                tscale: "oversample",
                interpolationThreshold: 0.01,
                additionalGPULoadPercent: 0
            )
        case .oversample:
            // `linear` + `interpolation-threshold=-1` гарантирует плавную генерацию промежуточных кадров
            // на GPU даже на 120 Гц ProMotion (где 120/24 = 5.0 и обычный `oversample` ничего не делает).
            return InterpolationDirective(
                videoSync: "display-resample",
                interpolation: true,
                tscale: "linear",
                interpolationThreshold: -1.0,
                additionalGPULoadPercent: 12
            )
        case .mitchell:
            // Бикубическая темпоральная интерполяция Mitchell — более чёткие контуры и киношная плавность.
            return InterpolationDirective(
                videoSync: "display-resample",
                interpolation: true,
                tscale: "mitchell",
                interpolationThreshold: -1.0,
                additionalGPULoadPercent: 18
            )
        }
    }

    /// Checks whether Homebrew VapourSynth is available for the optional experimental ML path.
    public static func isVapourSynthAvailable() -> Bool {
        let paths = [
            "/opt/homebrew/lib/libvapoursynth.dylib",
            "/usr/local/lib/libvapoursynth.dylib"
        ]
        return paths.contains { FileManager.default.fileExists(atPath: $0) }
    }
}
