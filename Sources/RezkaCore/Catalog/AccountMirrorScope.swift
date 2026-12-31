import Foundation

/// Deterministic isolation key for `(account, mirror)` pairs.
/// Ensures cookies, User-Agent, bookmarks, local progress, and sync queues
/// never collide when switching HDRezka mirrors or accounts.
public struct AccountMirrorScope: Hashable, Codable, Sendable {
    public let accountId: String
    public let mirrorHost: String

    public init(accountId: String, mirrorURL: URL) {
        self.accountId = Self.sanitize(accountId.isEmpty ? "guest" : accountId)
        self.mirrorHost = Self.normalizeHost(mirrorURL)
    }

    public init(accountId: String, mirrorString: String) {
        let url = URL(string: mirrorString) ?? URL(string: "https://rezka.ag")!
        self.init(accountId: accountId, mirrorURL: url)
    }

    /// Unique key used for Keychain account entries.
    public var keychainCookieAccount: String {
        "rezka.cookie.\(accountId)@\(mirrorHost)"
    }

    /// Unique key used for storing the matching WKWebView User-Agent in Keychain.
    public var keychainUserAgentAccount: String {
        "rezka.ua.\(accountId)@\(mirrorHost)"
    }

    /// Filesystem-safe folder name under `Application Support/RezkaGlass/Scopes/`.
    public var storageDirectoryName: String {
        "\(accountId)__\(mirrorHost)"
    }

    public func storageDirectoryURL(baseDirectory: URL? = nil) -> URL {
        let base = baseDirectory
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
                .appendingPathComponent("RezkaGlass/Scopes", isDirectory: true)
        return base.appendingPathComponent(storageDirectoryName, isDirectory: true)
    }

    public static func normalizeHost(_ url: URL) -> String {
        let rawHost = (url.host ?? "rezka.ag").lowercased()
        let stripped = rawHost.hasPrefix("www.") ? String(rawHost.dropFirst(4)) : rawHost
        if let port = url.port, port != 80 && port != 443 {
            return sanitize("\(stripped)_\(port)")
        }
        return sanitize(stripped)
    }

    private static func sanitize(_ input: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_"))
        let scalars = input.lowercased().unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let joined = String(scalars).trimmingCharacters(in: CharacterSet(charactersIn: "._"))
        return joined.isEmpty ? "default" : joined
    }
}
