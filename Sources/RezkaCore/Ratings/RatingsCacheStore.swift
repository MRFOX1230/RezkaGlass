import Foundation
import SQLite3

/// Persistent SQLite3 local cache with TTL for Kinopoisk & IMDb ratings.
public actor RatingsCacheStore {
    private var db: OpaquePointer?
    private let ttlSeconds: TimeInterval

    public init(databaseURL: URL? = nil, ttlHours: Int = 168) throws {
        self.ttlSeconds = TimeInterval(max(1, ttlHours) * 3600)
        let path: String
        if let databaseURL {
            try FileManager.default.createDirectory(
                at: databaseURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            path = databaseURL.path
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            let dir = appSupport.appendingPathComponent("RezkaGlass", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            path = dir.appendingPathComponent("ratings_cache.sqlite").path
        }

        var handle: OpaquePointer?
        guard sqlite3_open(path, &handle) == SQLITE_OK, let handle else {
            throw NSError(domain: "RatingsCacheStore", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unable to open SQLite ratings cache"])
        }
        self.db = handle
        try Self.createTable(in: handle)
    }

    /// In-memory SQLite cache initializer (ideal for unit tests).
    public init(inMemory: Bool, ttlSeconds: TimeInterval = 3600) throws {
        self.ttlSeconds = ttlSeconds
        var handle: OpaquePointer?
        let path = inMemory ? ":memory:" : NSTemporaryDirectory() + "rezka_ratings_\(UUID().uuidString).sqlite"
        guard sqlite3_open(path, &handle) == SQLITE_OK, let handle else {
            throw NSError(domain: "RatingsCacheStore", code: 2, userInfo: [NSLocalizedDescriptionKey: "Unable to open in-memory SQLite ratings cache"])
        }
        self.db = handle
        try Self.createTable(in: handle)
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    private static func createTable(in db: OpaquePointer) throws {
        let sql = """
        CREATE TABLE IF NOT EXISTS ratings_cache (
            cache_key TEXT PRIMARY KEY,
            kp_value REAL,
            kp_votes INTEGER,
            imdb_value REAL,
            imdb_votes INTEGER,
            source TEXT NOT NULL,
            fetched_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_ratings_fetched_at ON ratings_cache(fetched_at);
        """
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw NSError(domain: "RatingsCacheStore", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to create ratings_cache table"])
        }
    }

    public func get(for key: String, now: Date = Date()) -> RatingPair? {
        guard let db else { return nil }
        let sql = "SELECT kp_value, kp_votes, imdb_value, imdb_votes, source, fetched_at FROM ratings_cache WHERE cache_key = ? LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, key, -1, transient)

        guard sqlite3_step(stmt) == SQLITE_ROW else {
            return nil
        }

        let fetchedTimestamp = sqlite3_column_double(stmt, 5)
        let fetchedDate = Date(timeIntervalSince1970: fetchedTimestamp)
        if now.timeIntervalSince(fetchedDate) > ttlSeconds {
            delete(for: key)
            return nil
        }

        let kp: RatingScore? = sqlite3_column_type(stmt, 0) == SQLITE_NULL
            ? nil
            : RatingScore(
                value: sqlite3_column_double(stmt, 0),
                votes: sqlite3_column_type(stmt, 1) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(stmt, 1))
            )

        let imdb: RatingScore? = sqlite3_column_type(stmt, 2) == SQLITE_NULL
            ? nil
            : RatingScore(
                value: sqlite3_column_double(stmt, 2),
                votes: sqlite3_column_type(stmt, 3) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(stmt, 3))
            )

        let source = sqlite3_column_text(stmt, 4).map { String(cString: $0) } ?? "cache"
        return RatingPair(kinopoisk: kp, imdb: imdb, fetchedAt: fetchedDate, source: source)
    }

    public func put(_ rating: RatingPair, for key: String) {
        guard let db else { return }
        let sql = """
        INSERT OR REPLACE INTO ratings_cache
        (cache_key, kp_value, kp_votes, imdb_value, imdb_votes, source, fetched_at)
        VALUES (?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return
        }
        defer { sqlite3_finalize(stmt) }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, key, -1, transient)

        if let kp = rating.kinopoisk {
            sqlite3_bind_double(stmt, 2, kp.value)
            if let votes = kp.votes {
                sqlite3_bind_int64(stmt, 3, Int64(votes))
            } else {
                sqlite3_bind_null(stmt, 3)
            }
        } else {
            sqlite3_bind_null(stmt, 2)
            sqlite3_bind_null(stmt, 3)
        }

        if let imdb = rating.imdb {
            sqlite3_bind_double(stmt, 4, imdb.value)
            if let votes = imdb.votes {
                sqlite3_bind_int64(stmt, 5, Int64(votes))
            } else {
                sqlite3_bind_null(stmt, 5)
            }
        } else {
            sqlite3_bind_null(stmt, 4)
            sqlite3_bind_null(stmt, 5)
        }

        sqlite3_bind_text(stmt, 6, rating.source, -1, transient)
        sqlite3_bind_double(stmt, 7, rating.fetchedAt.timeIntervalSince1970)

        sqlite3_step(stmt)
    }

    public func delete(for key: String) {
        guard let db else { return }
        let sql = "DELETE FROM ratings_cache WHERE cache_key = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, key, -1, transient)
        sqlite3_step(stmt)
    }

    public func purgeExpired(now: Date = Date()) -> Int {
        guard let db else { return 0 }
        let cutoff = now.timeIntervalSince1970 - ttlSeconds
        let sql = "DELETE FROM ratings_cache WHERE fetched_at < ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return 0 }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, cutoff)
        sqlite3_step(stmt)
        return Int(sqlite3_changes(db))
    }

    public func count() -> Int {
        guard let db else { return 0 }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM ratings_cache;", -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return 0
        }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int64(stmt, 0)) : 0
    }
}
