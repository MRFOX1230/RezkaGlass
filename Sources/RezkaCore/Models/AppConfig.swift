import Foundation

public enum AppThemeMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case darkGlass = "darkGlass"
    case lightClean = "lightClean"
    case system = "system"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .darkGlass: return "Тёмная (Liquid Glass)"
        case .lightClean: return "Светлая"
        case .system: return "Системная"
        }
    }

    public var iconName: String {
        switch self {
        case .darkGlass: return "moon.stars.fill"
        case .lightClean: return "sun.max.fill"
        case .system: return "circle.lefthalf.filled"
        }
    }
}

public struct AppearanceConfig: Codable, Hashable, Sendable {
    public var themeMode: AppThemeMode

    public init(themeMode: AppThemeMode = .darkGlass) {
        self.themeMode = themeMode
    }
}

public struct ProxyConfig: Codable, Hashable, Sendable {
    public var enabled: Bool
    public var type: ProxyType
    public var host: String
    public var port: Int

    public enum ProxyType: String, Codable, CaseIterable, Sendable {
        case http, https, socks5
    }

    public init(enabled: Bool = false, type: ProxyType = .socks5, host: String = "127.0.0.1", port: Int = 1080) {
        self.enabled = enabled
        self.type = type
        self.host = host
        self.port = port
    }
}

public struct MirrorConfig: Codable, Hashable, Sendable {
    public static let builtInMirrors: [String] = [
        "https://rezka.ag",
        "https://hdrezka.ag",
        "https://rezka.fi",
        "https://hdrezka.cm",
        "https://hdrezka.co",
        "https://hdrezka.me",
        "https://rezka-ua.tv"
    ]

    public static let knownProbeMirrors: [String] = [
        "rezka.ag", "hdrezka.ag", "rezka.fi", "hdrezka.cm", "standby-rezka.tv",
        "hdrezka.co", "hdrezka.me", "hdrezka.website", "hdrezka.sh",
        "hdrezka.kim", "hdrezka.name", "hdrezka.club", "rezka-ua.tv", "rezka-ua.co"
    ]

    /// Нормализует ввод вида `rezka.fi` или `https://rezka.ag/films/` в чистый адрес `https://rezka.fi`.
    public static func normalizeMirrorURLString(_ input: String) -> String? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") {
            text = "https://" + text
        }
        guard let components = URLComponents(string: text),
              let host = components.host?.lowercased(),
              host.contains("."),
              !host.contains(where: { $0.isWhitespace || $0 == "%" }) else {
            return nil
        }
        let scheme = (components.scheme ?? "https").lowercased()
        if let port = components.port {
            return "\(scheme)://\(host):\(port)"
        }
        return "\(scheme)://\(host)"
    }

    public static func displayHost(of urlString: String) -> String {
        if let norm = normalizeMirrorURLString(urlString),
           let url = URL(string: norm),
           let host = url.host {
            return host
        }
        return urlString
            .replacingOccurrences(of: "https://", with: "")
            .replacingOccurrences(of: "http://", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
    }

    public var baseURL: String
    public var fallbackMirrors: [String]
    public var customHeaders: [String: String]
    public var proxy: ProxyConfig
    public var requestTimeoutSeconds: TimeInterval
    public var activeAccountId: String

    public init(
        baseURL: String = "https://rezka.ag",
        fallbackMirrors: [String] = ["https://hdrezka.ag", "https://hdrezka.co", "https://hdrezka.me", "https://rezka-ua.tv"],
        customHeaders: [String: String] = [
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_5) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15",
            "Accept-Language": "ru-RU,ru;q=0.9,en-US;q=0.5"
        ],
        proxy: ProxyConfig = ProxyConfig(),
        requestTimeoutSeconds: TimeInterval = 15,
        activeAccountId: String = "guest"
    ) {
        self.baseURL = baseURL
        self.fallbackMirrors = fallbackMirrors
        self.customHeaders = customHeaders
        self.proxy = proxy
        self.requestTimeoutSeconds = requestTimeoutSeconds
        self.activeAccountId = activeAccountId
    }

    public var resolvedBaseURL: URL {
        if let normalized = Self.normalizeMirrorURLString(baseURL),
           let url = URL(string: normalized) {
            return url
        }
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed), url.scheme != nil, url.host != nil {
            return url
        }
        return URL(string: "https://rezka.ag")!
    }

    public var currentScope: AccountMirrorScope {
        AccountMirrorScope(accountId: activeAccountId, mirrorURL: resolvedBaseURL)
    }
}

public enum RecommendationsSource: String, Codable, CaseIterable, Identifiable, Sendable {
    case imdb = "imdb"
    case hdrezka = "hdrezka"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .imdb: return "IMDb (открытие на HDRezka)"
        case .hdrezka: return "HDRezka (с сайта)"
        }
    }
}

public struct RatingsConfig: Codable, Hashable, Sendable {
    public var enabled: Bool
    public var cacheTTLHours: Int
    public var kinopoiskUnofficialAPIKey: String
    public var omdbAPIKey: String
    public var maxConcurrentRequests: Int
    public var recommendationsSource: RecommendationsSource
    public var semanticEmbeddingsEnabled: Bool

    public init(
        enabled: Bool = true,
        cacheTTLHours: Int = 168,
        kinopoiskUnofficialAPIKey: String = "",
        omdbAPIKey: String = "",
        maxConcurrentRequests: Int = 3,
        recommendationsSource: RecommendationsSource = .imdb,
        semanticEmbeddingsEnabled: Bool = true
    ) {
        self.enabled = enabled
        self.cacheTTLHours = cacheTTLHours
        self.kinopoiskUnofficialAPIKey = kinopoiskUnofficialAPIKey
        self.omdbAPIKey = omdbAPIKey
        self.maxConcurrentRequests = maxConcurrentRequests
        self.recommendationsSource = recommendationsSource
        self.semanticEmbeddingsEnabled = semanticEmbeddingsEnabled
    }

    enum CodingKeys: String, CodingKey {
        case enabled, cacheTTLHours, kinopoiskUnofficialAPIKey, omdbAPIKey, maxConcurrentRequests, recommendationsSource, semanticEmbeddingsEnabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? true
        self.cacheTTLHours = (try? c.decode(Int.self, forKey: .cacheTTLHours)) ?? 168
        self.kinopoiskUnofficialAPIKey = (try? c.decode(String.self, forKey: .kinopoiskUnofficialAPIKey)) ?? ""
        self.omdbAPIKey = (try? c.decode(String.self, forKey: .omdbAPIKey)) ?? ""
        self.maxConcurrentRequests = (try? c.decode(Int.self, forKey: .maxConcurrentRequests)) ?? 3
        self.recommendationsSource = (try? c.decode(RecommendationsSource.self, forKey: .recommendationsSource)) ?? .imdb
        self.semanticEmbeddingsEnabled = (try? c.decode(Bool.self, forKey: .semanticEmbeddingsEnabled)) ?? true
    }
}

public struct PlayerConfig: Codable, Hashable, Sendable {
    public var preferredQuality: StreamQuality
    public var holdToSpeedMultiplier: Double
    public var holdThresholdMilliseconds: Int
    public var volumeBoostMaxPercent: Int
    public var hardwareDecoding: String
    public var videoOutput: String
    public var customLibMPVPath: String
    public var seekStepSeconds: Double
    public var bufferSizeMiB: Int
    public var resumeRollbackSeconds: Double
    public var autoHideCompleted: Bool
    public var autoPlayNextEpisode: Bool

    public init(
        preferredQuality: StreamQuality = .auto,
        holdToSpeedMultiplier: Double = 2.0,
        holdThresholdMilliseconds: Int = 200,
        volumeBoostMaxPercent: Int = 150,
        hardwareDecoding: String = "videotoolbox",
        videoOutput: String = "gpu-next",
        customLibMPVPath: String = "",
        seekStepSeconds: Double = 10,
        bufferSizeMiB: Int = 64,
        resumeRollbackSeconds: Double = 5,
        autoHideCompleted: Bool = true,
        autoPlayNextEpisode: Bool = true
    ) {
        self.preferredQuality = preferredQuality
        self.holdToSpeedMultiplier = holdToSpeedMultiplier
        self.holdThresholdMilliseconds = holdThresholdMilliseconds
        self.volumeBoostMaxPercent = volumeBoostMaxPercent
        self.hardwareDecoding = hardwareDecoding
        self.videoOutput = videoOutput
        self.customLibMPVPath = customLibMPVPath
        self.seekStepSeconds = seekStepSeconds
        self.bufferSizeMiB = bufferSizeMiB
        self.resumeRollbackSeconds = resumeRollbackSeconds
        self.autoHideCompleted = autoHideCompleted
        self.autoPlayNextEpisode = autoPlayNextEpisode
    }
}

public enum UpscalePreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case off = "off"
    case ssimSuperRes = "ssimSuperRes"
    case simple2x = "simple2x"
    case fsrcnnx16 = "fsrcnnx16"
    case anime4kFast = "anime4kFast"
    case anime4kModeA = "anime4kModeA"
    case anime4kModeAA = "anime4kModeAA"
    case anime4kModeAHQ = "anime4kModeAHQ"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .off: return "Выкл (оригинал)"
        case .ssimSuperRes: return "SSimSuperRes (Кино / Лёгкий)"
        case .simple2x: return "FSRCNNX 8 (Кино 2x)"
        case .fsrcnnx16: return "FSRCNNX 16 Ultra (Кино HQ)"
        case .anime4kFast: return "Anime 4K (Быстрый / M1)"
        case .anime4kModeA: return "Anime 4K (Режим A)"
        case .anime4kModeAA: return "Anime 4K (Режим A+A)"
        case .anime4kModeAHQ: return "Anime 4K HQ (CNN-VL)"
        }
    }

    public var shortName: String {
        switch self {
        case .off: return "Выкл"
        case .ssimSuperRes: return "SSIM"
        case .simple2x: return "FSR 8"
        case .fsrcnnx16: return "FSR 16"
        case .anime4kFast: return "Anime 4K"
        case .anime4kModeA: return "A4K A"
        case .anime4kModeAA: return "A4K A+A"
        case .anime4kModeAHQ: return "A4K HQ"
        }
    }

    public var gpuWeight: Int {
        switch self {
        case .off: return 0
        case .ssimSuperRes: return 1
        case .simple2x: return 2
        case .anime4kFast: return 2
        case .fsrcnnx16: return 3
        case .anime4kModeA: return 3
        case .anime4kModeAA: return 4
        case .anime4kModeAHQ: return 5
        }
    }

    public var steppedDown: UpscalePreset {
        switch self {
        case .anime4kModeAHQ: return .anime4kModeAA
        case .anime4kModeAA: return .anime4kModeA
        case .anime4kModeA: return .anime4kFast
        case .anime4kFast: return .simple2x
        case .fsrcnnx16: return .simple2x
        case .simple2x: return .ssimSuperRes
        case .ssimSuperRes: return .off
        case .off: return .off
        }
    }
}

public enum InterpolationMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case off = "off"
    case oversample = "oversample"
    case mitchell = "mitchell"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .off: return "Выкл"
        case .oversample: return "2x Кадры"
        case .mitchell: return "Макс. Гц"
        }
    }
}

public struct EnhancementConfig: Codable, Hashable, Sendable {
    public var defaultPresetsByContentType: [String: UpscalePreset]
    public var frameInterpolation: InterpolationMode
    public var experimentalVapourSynth: Bool
    public var governorEnabled: Bool
    public var maxDroppedFramesPerWindow: Int
    public var videoSharpness: Double
    public var videoSaturation: Double

    public init(
        defaultPresetsByContentType: [String: UpscalePreset] = [
            ContentType.movie.rawValue: .simple2x,
            ContentType.series.rawValue: .simple2x,
            ContentType.anime.rawValue: .anime4kFast,
            ContentType.cartoon.rawValue: .anime4kFast
        ],
        frameInterpolation: InterpolationMode = .off,
        experimentalVapourSynth: Bool = false,
        governorEnabled: Bool = true,
        maxDroppedFramesPerWindow: Int = 8,
        videoSharpness: Double = 0.0,
        videoSaturation: Double = 0.0
    ) {
        self.defaultPresetsByContentType = defaultPresetsByContentType
        self.frameInterpolation = frameInterpolation
        self.experimentalVapourSynth = experimentalVapourSynth
        self.governorEnabled = governorEnabled
        self.maxDroppedFramesPerWindow = maxDroppedFramesPerWindow
        self.videoSharpness = videoSharpness
        self.videoSaturation = videoSaturation
    }

    enum CodingKeys: String, CodingKey {
        case defaultPresetsByContentType, frameInterpolation, experimentalVapourSynth, governorEnabled, maxDroppedFramesPerWindow, videoSharpness, videoSaturation
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.defaultPresetsByContentType = (try? container.decode([String: UpscalePreset].self, forKey: .defaultPresetsByContentType)) ?? [
            ContentType.movie.rawValue: .simple2x,
            ContentType.series.rawValue: .simple2x,
            ContentType.anime.rawValue: .anime4kFast,
            ContentType.cartoon.rawValue: .anime4kFast
        ]
        self.frameInterpolation = (try? container.decode(InterpolationMode.self, forKey: .frameInterpolation)) ?? .off
        self.experimentalVapourSynth = (try? container.decode(Bool.self, forKey: .experimentalVapourSynth)) ?? false
        self.governorEnabled = (try? container.decode(Bool.self, forKey: .governorEnabled)) ?? true
        self.maxDroppedFramesPerWindow = (try? container.decode(Int.self, forKey: .maxDroppedFramesPerWindow)) ?? 8
        self.videoSharpness = (try? container.decode(Double.self, forKey: .videoSharpness)) ?? 0.0
        self.videoSaturation = (try? container.decode(Double.self, forKey: .videoSaturation)) ?? 0.0
    }

    public func preset(for contentType: ContentType) -> UpscalePreset {
        defaultPresetsByContentType[contentType.rawValue] ?? .simple2x
    }

    public mutating func setPreset(_ preset: UpscalePreset, for contentType: ContentType) {
        defaultPresetsByContentType[contentType.rawValue] = preset
    }
}

public struct AppConfig: Codable, Hashable, Sendable {
    public var appearance: AppearanceConfig
    public var mirror: MirrorConfig
    public var ratings: RatingsConfig
    public var player: PlayerConfig
    public var enhancements: EnhancementConfig
    public var onboardingCompleted: Bool
    public var downloadDirectoryPath: String?
    public var autoCheckUpdates: Bool
    public var defaultCatalogSort: CatalogSort
    public var closeTabsOnQuit: Bool

    public init(
        appearance: AppearanceConfig = AppearanceConfig(),
        mirror: MirrorConfig = MirrorConfig(),
        ratings: RatingsConfig = RatingsConfig(),
        player: PlayerConfig = PlayerConfig(),
        enhancements: EnhancementConfig = EnhancementConfig(),
        onboardingCompleted: Bool = false,
        downloadDirectoryPath: String? = nil,
        autoCheckUpdates: Bool = true,
        defaultCatalogSort: CatalogSort = .popular,
        closeTabsOnQuit: Bool = false
    ) {
        self.appearance = appearance
        self.mirror = mirror
        self.ratings = ratings
        self.player = player
        self.enhancements = enhancements
        self.onboardingCompleted = onboardingCompleted
        self.downloadDirectoryPath = downloadDirectoryPath
        self.autoCheckUpdates = autoCheckUpdates
        self.defaultCatalogSort = defaultCatalogSort
        self.closeTabsOnQuit = closeTabsOnQuit
    }

    enum CodingKeys: String, CodingKey {
        case appearance, mirror, ratings, player, enhancements, onboardingCompleted, downloadDirectoryPath, autoCheckUpdates, defaultCatalogSort, closeTabsOnQuit
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.appearance = (try? container.decode(AppearanceConfig.self, forKey: .appearance)) ?? AppearanceConfig()
        self.mirror = (try? container.decode(MirrorConfig.self, forKey: .mirror)) ?? MirrorConfig()
        self.ratings = (try? container.decode(RatingsConfig.self, forKey: .ratings)) ?? RatingsConfig()
        self.player = (try? container.decode(PlayerConfig.self, forKey: .player)) ?? PlayerConfig()
        self.enhancements = (try? container.decode(EnhancementConfig.self, forKey: .enhancements)) ?? EnhancementConfig()
        self.onboardingCompleted = (try? container.decode(Bool.self, forKey: .onboardingCompleted)) ?? false
        self.downloadDirectoryPath = try? container.decodeIfPresent(String.self, forKey: .downloadDirectoryPath)
        self.autoCheckUpdates = (try? container.decode(Bool.self, forKey: .autoCheckUpdates)) ?? true
        self.defaultCatalogSort = (try? container.decode(CatalogSort.self, forKey: .defaultCatalogSort)) ?? .popular
        self.closeTabsOnQuit = (try? container.decode(Bool.self, forKey: .closeTabsOnQuit)) ?? false
    }

    public static var defaultDownloadsDirectoryURL: URL {
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies", isDirectory: true)
        return movies.appendingPathComponent("RezkaGlass", isDirectory: true)
    }

    public var resolvedDownloadsDirectoryURL: URL {
        if let custom = downloadDirectoryPath?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        return Self.defaultDownloadsDirectoryURL
    }

    public static var defaultConfigURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport.appendingPathComponent("RezkaGlass/config.json")
    }

    public static func load(from url: URL = defaultConfigURL) -> AppConfig {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(AppConfig.self, from: data) else {
            return AppConfig()
        }
        return decoded
    }

    public func save(to url: URL = defaultConfigURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        try data.write(to: url, options: .atomic)
    }
}
