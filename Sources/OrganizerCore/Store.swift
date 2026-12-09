import Foundation
import SQLite3

public enum StoreError: LocalizedError {
    case sqlite(String)
    public var errorDescription: String? { if case .sqlite(let m) = self { return "Database error: \(m)" }; return nil }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Versioned SQLite store for config, review queue, reports, processed identities, the move journal, and Quark history.
public final class Store: @unchecked Sendable, MoveJournal {
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()
    public let url: URL

    static let migrations: [String] = [
        // v1
        """
        CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
        CREATE TABLE queue (id TEXT PRIMARY KEY, json TEXT NOT NULL);
        CREATE TABLE reports (id INTEGER PRIMARY KEY AUTOINCREMENT, time REAL NOT NULL, type TEXT NOT NULL, detail TEXT NOT NULL, state TEXT NOT NULL);
        CREATE TABLE processed (id TEXT PRIMARY KEY, time REAL NOT NULL);
        CREATE TABLE move_journal (plan_id TEXT PRIMARY KEY, json TEXT NOT NULL, completed_steps INTEGER NOT NULL DEFAULT 0,
                                   state TEXT NOT NULL, note TEXT NOT NULL DEFAULT '', started REAL NOT NULL, finished REAL);
        CREATE TABLE quark_seen (name_key TEXT PRIMARY KEY, name TEXT NOT NULL, first_seen REAL NOT NULL, status TEXT NOT NULL);
        """,
        // v2: what a downloaded share folder contained, and Quark's modified time for it, so a folder
        // that later gains episodes (same name, more files) is downloaded again.
        """
        ALTER TABLE quark_seen ADD COLUMN contents TEXT;
        ALTER TABLE quark_seen ADD COLUMN share_time TEXT;
        """,
    ]

    public init(url: URL) throws {
        self.url = url
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open(url.path, &db) == SQLITE_OK else { throw StoreError.sqlite("cannot open \(url.path)") }
        try exec("PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON;")
        try migrate()
    }

    deinit { sqlite3_close(db) }

    public static func defaultURL() -> URL {
        // Override for test runs so a trial launch never touches the real database.
        if let dir = ProcessInfo.processInfo.environment["AUTO_ORGANIZER_DATA_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: dir).appendingPathComponent("organizer.sqlite")
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("AutoOrganizer/organizer.sqlite")
    }

    private func errmsg() -> String { String(cString: sqlite3_errmsg(db)) }

    private func exec(_ sql: String) throws {
        lock.lock(); defer { lock.unlock() }
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let m = err.map { String(cString: $0) } ?? errmsg()
            sqlite3_free(err)
            throw StoreError.sqlite(m)
        }
    }

    enum Value { case text(String), real(Double), int(Int64), null }

    @discardableResult
    private func run(_ sql: String, _ params: [Value] = [], row: ((OpaquePointer) -> Void)? = nil) throws -> Int {
        lock.lock(); defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw StoreError.sqlite(errmsg()) }
        defer { sqlite3_finalize(stmt) }
        for (i, p) in params.enumerated() {
            let idx = Int32(i + 1)
            switch p {
            case .text(let s): sqlite3_bind_text(stmt, idx, s, -1, SQLITE_TRANSIENT)
            case .real(let d): sqlite3_bind_double(stmt, idx, d)
            case .int(let n): sqlite3_bind_int64(stmt, idx, n)
            case .null: sqlite3_bind_null(stmt, idx)
            }
        }
        var rows = 0
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW { rows += 1; row?(stmt!) }
            else if rc == SQLITE_DONE { break }
            else { throw StoreError.sqlite(errmsg()) }
        }
        return rows
    }

    private static func text(_ s: OpaquePointer, _ i: Int32) -> String {
        sqlite3_column_text(s, i).map { String(cString: $0) } ?? ""
    }

    private func migrate() throws {
        var version: Int64 = 0
        try run("PRAGMA user_version") { version = sqlite3_column_int64($0, 0) }
        for (i, sql) in Self.migrations.enumerated() where i >= version {
            try transaction {
                try exec(sql)
                try exec("PRAGMA user_version = \(i + 1)")
            }
        }
    }

    public func transaction(_ body: () throws -> Void) throws {
        lock.lock(); defer { lock.unlock() }
        try exec("BEGIN IMMEDIATE")
        do { try body(); try exec("COMMIT") } catch { try? exec("ROLLBACK"); throw error }
    }

    private static let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970; return e }()
    private static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970; return d }()

    // MARK: Meta / config

    public func meta(_ key: String) -> String? {
        var v: String?
        _ = try? run("SELECT value FROM meta WHERE key = ?", [.text(key)]) { v = Self.text($0, 0) }
        return v
    }

    public func setMeta(_ key: String, _ value: String?) throws {
        if let value { try run("INSERT INTO meta(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", [.text(key), .text(value)]) }
        else { try run("DELETE FROM meta WHERE key = ?", [.text(key)]) }
    }

    public func loadConfig() -> AppConfig? {
        guard let s = meta("config"), let d = s.data(using: .utf8) else { return nil }
        return try? Self.decoder.decode(AppConfig.self, from: d)
    }

    public func saveConfig(_ config: AppConfig) throws {
        try setMeta("config", String(decoding: try Self.encoder.encode(config), as: UTF8.self))
    }

    // MARK: Queue

    public func queue() -> [QueueItem] {
        var items: [QueueItem] = []
        _ = try? run("SELECT json FROM queue") { s in
            if let d = Self.text(s, 0).data(using: .utf8), let item = try? Self.decoder.decode(QueueItem.self, from: d) { items.append(item) }
        }
        return items.sorted { $0.modified > $1.modified }
    }

    public func replaceQueue(_ items: [QueueItem]) throws {
        try transaction {
            try run("DELETE FROM queue")
            for item in items {
                try run("INSERT OR REPLACE INTO queue(id, json) VALUES(?, ?)", [.text(item.id), .text(String(decoding: try Self.encoder.encode(item), as: UTF8.self))])
            }
        }
    }

    // MARK: Processed identities

    public func processedIDs() -> Set<String> {
        var ids = Set<String>()
        _ = try? run("SELECT id FROM processed") { ids.insert(Self.text($0, 0)) }
        return ids
    }

    public func markProcessed(_ id: String) throws {
        try run("INSERT OR IGNORE INTO processed(id, time) VALUES(?, ?)", [.text(id), .real(Date().timeIntervalSince1970)])
        try run("DELETE FROM processed WHERE id NOT IN (SELECT id FROM processed ORDER BY time DESC LIMIT 20000)")
    }

    // MARK: Reports

    public func addReport(_ r: Report) throws {
        try run("INSERT INTO reports(time, type, detail, state) VALUES(?, ?, ?, ?)",
                [.real(r.time.timeIntervalSince1970), .text(r.type), .text(r.detail), .text(r.state.rawValue)])
        try run("DELETE FROM reports WHERE id NOT IN (SELECT id FROM reports ORDER BY id DESC LIMIT 500)")
    }

    /// Reports still marked Downloading (a Quark check that started transfers).
    public func downloadingReportCount() -> Int {
        var n = 0
        _ = try? run("SELECT COUNT(*) FROM reports WHERE state = ?", [.text(ReportState.downloading.rawValue)]) { n = Int(sqlite3_column_int64($0, 0)) }
        return n
    }

    /// Mark every Downloading report finished, appending `note` to its detail. Returns how many changed.
    @discardableResult
    public func finishDownloadingReports(note: String) -> Int {
        let n = downloadingReportCount()
        guard n > 0 else { return 0 }
        _ = try? run("UPDATE reports SET state = ?, detail = detail || ? WHERE state = ?",
                     [.text(ReportState.complete.rawValue), .text(" " + note), .text(ReportState.downloading.rawValue)])
        return n
    }

    public func reports(limit: Int = 100) -> [Report] {
        var out: [Report] = []
        _ = try? run("SELECT id, time, type, detail, state FROM reports ORDER BY id DESC LIMIT ?", [.int(Int64(limit))]) { s in
            out.append(Report(id: sqlite3_column_int64(s, 0), time: Date(timeIntervalSince1970: sqlite3_column_double(s, 1)),
                              type: Self.text(s, 2), detail: Self.text(s, 3), state: ReportState(rawValue: Self.text(s, 4)) ?? .complete))
        }
        return out
    }

    // MARK: Move journal

    public func begin(_ plan: MovePlan) throws {
        try run("INSERT INTO move_journal(plan_id, json, state, started) VALUES(?, ?, 'running', ?)",
                [.text(plan.id.uuidString), .text(String(decoding: try Self.encoder.encode(plan), as: UTF8.self)), .real(Date().timeIntervalSince1970)])
    }

    public func stepCompleted(planID: UUID, index: Int) throws {
        try run("UPDATE move_journal SET completed_steps = ? WHERE plan_id = ?", [.int(Int64(index + 1)), .text(planID.uuidString)])
    }

    public func finish(planID: UUID, succeeded: Bool, note: String) throws {
        try run("UPDATE move_journal SET state = ?, note = ?, finished = ? WHERE plan_id = ?",
                [.text(succeeded ? "done" : "rolled back"), .text(note), .real(Date().timeIntervalSince1970), .text(planID.uuidString)])
    }

    /// Plans that started but never finished (app crash or power loss mid-move).
    public func interruptedPlans() -> [(plan: MovePlan, completedSteps: Int)] {
        var out: [(MovePlan, Int)] = []
        _ = try? run("SELECT json, completed_steps FROM move_journal WHERE state = 'running'") { s in
            if let d = Self.text(s, 0).data(using: .utf8), let p = try? Self.decoder.decode(MovePlan.self, from: d) {
                out.append((p, Int(sqlite3_column_int64(s, 1))))
            }
        }
        return out
    }

    public func acknowledgeInterrupted(_ planID: UUID) throws {
        try finish(planID: planID, succeeded: false, note: "Interrupted; reported for manual inspection.")
    }

    // MARK: Quark history

    public func quarkSeen() -> [String: String] {
        var out: [String: String] = [:]
        _ = try? run("SELECT name_key, status FROM quark_seen") { out[Self.text($0, 0)] = Self.text($0, 1) }
        return out
    }

    /// Everything remembered about past share rows, by normalized name.
    public func quarkMemory() -> [String: QuarkMemory] {
        var out: [String: QuarkMemory] = [:]
        _ = try? run("SELECT name_key, name, status, contents, share_time FROM quark_seen") { s in
            let contents: [String]? = sqlite3_column_type(s, 3) == SQLITE_NULL ? nil
                : (try? JSONDecoder().decode([String].self, from: Data(Self.text(s, 3).utf8)))
            let time: String? = sqlite3_column_type(s, 4) == SQLITE_NULL ? nil : Self.text(s, 4)
            out[Self.text(s, 0)] = QuarkMemory(name: Self.text(s, 1), status: Self.text(s, 2), contents: contents, shareTime: time)
        }
        return out
    }

    /// Record a download (or a re-check) with the folder's contents and Quark's modified time.
    /// Both are replaced: nil contents means "unknown", and the next check records a fresh baseline.
    public func rememberQuark(name: String, status: String, contents: [String]?, shareTime: String?) throws {
        let json = contents.flatMap { try? JSONEncoder().encode($0.sorted()) }.flatMap { String(data: $0, encoding: .utf8) }
        try run("""
            INSERT INTO quark_seen(name_key, name, first_seen, status, contents, share_time) VALUES(?, ?, ?, ?, ?, ?)
            ON CONFLICT(name_key) DO UPDATE SET status = excluded.status,
              contents = excluded.contents, share_time = excluded.share_time
            """, [.text(QuarkNames.key(name)), .text(name), .real(Date().timeIntervalSince1970), .text(status),
                  json.map { .text($0) } ?? .null, shareTime.map { .text($0) } ?? .null])
    }

    public func recordQuarkSeen(name: String, status: String) throws {
        try run("INSERT INTO quark_seen(name_key, name, first_seen, status) VALUES(?, ?, ?, ?) ON CONFLICT(name_key) DO UPDATE SET status = excluded.status",
                [.text(QuarkNames.key(name)), .text(name), .real(Date().timeIntervalSince1970), .text(status)])
    }
}

public struct QuarkMemory: Sendable, Hashable {
    public var name: String
    /// "started" (downloaded), "approved" (download anyway), "ignored" (never download).
    public var status: String
    /// Item keys inside the folder when it was last downloaded or checked; nil = not recorded (older versions).
    public var contents: [String]?
    /// Quark's modified time for the row, normalized ("2026-11-13 12:32"), when last checked.
    public var shareTime: String?
    public init(name: String, status: String, contents: [String]? = nil, shareTime: String? = nil) {
        self.name = name; self.status = status; self.contents = contents; self.shareTime = shareTime
    }
}

/// Name normalization shared by the Quark adapter and the store.
public enum QuarkNames {
    static let badges = PyRegex(#"\s*(?:更新|新|NEW|HOT)\s*$"#, ignoreCase: true)
    static let transferID = PyRegex(#"-[0-9a-fA-F]{8,}(?=\.[^.]+$)"#)

    /// Strip trailing status badges and Quark's in-progress markers / transfer ids.
    public static func clean(_ name: String) -> String {
        var n = name.trimmed
        for marker in MediaFS.downloadMarkers where n.casefolded.hasSuffix(marker) { n = String(n.dropLast(marker.count)) }
        n = badges.sub("", in: n)
        n = transferID.sub("", in: n)
        return n.trimmed
    }

    public static func key(_ name: String) -> String {
        let c = clean(name)
        let ext = (c as NSString).pathExtension.lowercased()
        let base = MediaFS.mediaExtensions.contains(ext) ? (c as NSString).deletingPathExtension : c
        return MovieGuesser.aliasKey(base)
    }
}
