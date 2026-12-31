import Foundation

public protocol CredentialStoring: Sendable {
    func save(value: String, account: String) throws
    func load(account: String) throws -> String?
    func delete(account: String) throws
}

/// Локальное защищённое хранилище сессий (`0600` только для текущего пользователя macOS)
/// с мгновенным кэшем в памяти. Не вызывает `SecItemCopyMatching` на связке ключей «Вход»,
/// поэтому macOS никогда не показывает навязчивые окна ввода пароля Keychain при пересборках.
public final class KeychainStore: CredentialStoring, @unchecked Sendable {
    public static let shared = KeychainStore()

    private let lock = NSLock()
    private let fileURL: URL
    private var cache: [String: String] = [:]

    public init(service: String = "com.rezkaglass.auth", fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            self.fileURL = appSupport.appendingPathComponent("RezkaGlass/sessions_v2.json")
        }
        if let data = try? Data(contentsOf: self.fileURL),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            self.cache = decoded
        }
    }

    public func save(value: String, account: String) throws {
        lock.lock()
        cache[account] = value
        let snapshot = cache
        lock.unlock()
        try persist(snapshot)
    }

    public func load(account: String) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        return cache[account]
    }

    public func delete(account: String) throws {
        lock.lock()
        cache.removeValue(forKey: account)
        let snapshot = cache
        lock.unlock()
        try persist(snapshot)
    }

    private func persist(_ snapshot: [String: String]) throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(snapshot)
        try data.write(to: fileURL, options: .atomic)
        // Права 0600 — чтение и запись только у владельца учётной записи macOS
        try? FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o600))],
            ofItemAtPath: fileURL.path
        )
    }
}

public final class InMemoryCredentialStore: CredentialStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    public init() {}

    public func save(value: String, account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        storage[account] = value
    }

    public func load(account: String) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage[account]
    }

    public func delete(account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: account)
    }
}
