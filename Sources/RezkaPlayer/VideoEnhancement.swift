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

    public static let highResUpscalerBypassMinHeight: Int64 = 1440
    public static let highResUpscalerBypassMinWidth: Int64 = 2560

    /// Возвращает `true`, если разрешение исходного видео >= 1440p (2K / QHD / 4K / UHD),
    /// включая широкоформатное кино (например, 2560×1066 или 3840×1600).
    public static func shouldBypassUpscaler(videoWidth: Int64, videoHeight: Int64) -> Bool {
        videoHeight >= highResUpscalerBypassMinHeight || videoWidth >= highResUpscalerBypassMinWidth
    }

    /// Эффективный пресет апскейла с учётом автоматического отключения на видео >= 1440p.
    public static func effectivePreset(
        requested: UpscalePreset,
        videoWidth: Int64,
        videoHeight: Int64
    ) -> UpscalePreset {
        shouldBypassUpscaler(videoWidth: videoWidth, videoHeight: videoHeight) ? .off : requested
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

        case .ssimSuperRes:
            // Официальный igv SSimSuperRes: сверхбыстрый SSIM-апскейл без артефактов (идеален с ML 2x/3x кадрами)
            let candidates = [
                path("SSimSuperRes.glsl")
            ].filter { FileManager.default.fileExists(atPath: $0) }
            return MPVShaderDirective(
                scale: "ewa_lanczossharp",
                cscale: "spline36",
                dscale: "mitchell",
                glslShaders: candidates,
                estimatedGPULoadPercent: 18
            )

        case .simple2x:
            // Настоящий нейросетевой апскейл 2x для фильмов и сериалов (FSRCNNX 8-0-4-1 CNN на LUMA) + мягкий CAS
            let candidates = [
                path("FSRCNNX_x2_8-0-4-1.glsl"),
                path("Simple2x_CAS.glsl")
            ].filter { FileManager.default.fileExists(atPath: $0) }
            return MPVShaderDirective(
                scale: "ewa_lanczossharp",
                cscale: "spline36",
                dscale: "mitchell",
                glslShaders: candidates,
                estimatedGPULoadPercent: 28
            )

        case .fsrcnnx16:
            // Официальная 16-канальная нейросеть FSRCNNX_x2_16-0-4-1 + SSimSuperRes (эталон качества для кино и сериалов)
            let candidates = [
                path("FSRCNNX_x2_16-0-4-1.glsl"),
                path("SSimSuperRes.glsl")
            ].filter { FileManager.default.fileExists(atPath: $0) }
            return MPVShaderDirective(
                scale: "ewa_lanczossharp",
                cscale: "ewa_lanczossharp",
                dscale: "mitchell",
                glslShaders: candidates,
                estimatedGPULoadPercent: 52
            )

        case .anime4kFast:
            // Официальный Anime4K v4 CNN-S (быстрый для M1): Clamp + Restore CNN S + Upscale CNN x2 S
            let candidates = [
                path("Anime4K_Clamp_Highlights.glsl"),
                path("Anime4K_Restore_CNN_S.glsl"),
                path("Anime4K_Upscale_CNN_x2_S.glsl")
            ].filter { FileManager.default.fileExists(atPath: $0) }
            return MPVShaderDirective(
                scale: "spline36",
                cscale: "spline36",
                dscale: "mitchell",
                glslShaders: candidates,
                estimatedGPULoadPercent: 38
            )

        case .anime4kModeA:
            // Официальный Anime4K v4 Mode A: Clamp + Restore CNN M + Upscale x2 M + AutoDownscale + Upscale x2 S
            let candidates = [
                path("Anime4K_Clamp_Highlights.glsl"),
                path("Anime4K_Restore_CNN_M.glsl"),
                path("Anime4K_Upscale_CNN_x2_M.glsl"),
                path("Anime4K_AutoDownscalePre_x2.glsl"),
                path("Anime4K_AutoDownscalePre_x4.glsl"),
                path("Anime4K_Upscale_CNN_x2_S.glsl")
            ].filter { FileManager.default.fileExists(atPath: $0) }
            return MPVShaderDirective(
                scale: "ewa_lanczossharp",
                cscale: "spline36",
                dscale: "mitchell",
                glslShaders: candidates,
                estimatedGPULoadPercent: 58
            )

        case .anime4kModeAA:
            // Официальный Anime4K v4 Mode A+A: двойное CNN-восстановление + двойной апскейл 2x (M1 Pro / Max)
            let candidates = [
                path("Anime4K_Clamp_Highlights.glsl"),
                path("Anime4K_Restore_CNN_M.glsl"),
                path("Anime4K_Upscale_CNN_x2_M.glsl"),
                path("Anime4K_Restore_CNN_M.glsl"),
                path("Anime4K_AutoDownscalePre_x2.glsl"),
                path("Anime4K_AutoDownscalePre_x4.glsl"),
                path("Anime4K_Upscale_CNN_x2_S.glsl")
            ].filter { FileManager.default.fileExists(atPath: $0) }
            return MPVShaderDirective(
                scale: "ewa_lanczossharp",
                cscale: "ewa_lanczossharp",
                dscale: "mitchell",
                glslShaders: candidates,
                estimatedGPULoadPercent: 76
            )

        case .anime4kModeAHQ:
            // Официальный Anime4K v4 Mode A (HQ / Very Large): глубокая нейросеть CNN-VL для максимальной чёткости контуров аниме
            let candidates = [
                path("Anime4K_Clamp_Highlights.glsl"),
                path("Anime4K_Restore_CNN_VL.glsl"),
                path("Anime4K_Upscale_CNN_x2_VL.glsl"),
                path("Anime4K_AutoDownscalePre_x2.glsl"),
                path("Anime4K_AutoDownscalePre_x4.glsl"),
                path("Anime4K_Upscale_CNN_x2_M.glsl")
            ].filter { FileManager.default.fileExists(atPath: $0) }
            return MPVShaderDirective(
                scale: "ewa_lanczossharp",
                cscale: "ewa_lanczossharp",
                dscale: "mitchell",
                glslShaders: candidates,
                estimatedGPULoadPercent: 88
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
