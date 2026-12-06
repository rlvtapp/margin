import Foundation
import SQLite3

/// The live card events (`LiveCardEvent`) in their own SQLite file, `live-cards.sqlite`. Not
/// in `mail.sqlite`, which is a cache kept out of backups because all of it can be downloaded
/// again: these are what the person's assistant made of their mail, so they're backed up.
///
/// One row per event, written once; only `replaced_by` changes later. The event itself is kept
/// whole as JSON (the model's input untouched), with columns beside it for putting events in
/// order, and tables of order numbers and message ids to find events by. A row this version
/// can't read (a newer version's) is left as it is and passed over, never written over.
///
/// Small and quick enough to use from the main actor: an event is a few KB, written in one
/// transaction. SQLite is opened in serialized mode.
public final class LiveCardEventStore: @unchecked Sendable {
    nonisolated(unsafe) private let db: OpaquePointer?
    static let version = 1

    /// `nil` keeps everything in memory (previews and tests).
    public init(url: URL?) {
        if let url { try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true) }
        var handle: OpaquePointer?
        let opened = sqlite3_open_v2(url?.path ?? ":memory:", &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        db = opened == SQLITE_OK ? handle : nil
        if let db { sqlite3_busy_timeout(db, 5000) }
        run("""
        PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL;
        CREATE TABLE IF NOT EXISTS events (
            id TEXT PRIMARY KEY, seq INTEGER NOT NULL, action TEXT NOT NULL, mail_date REAL NOT NULL, parsed_at REAL NOT NULL,
            target TEXT, run TEXT, by TEXT, instructions INTEGER, replaced_by TEXT, json BLOB NOT NULL);
        CREATE INDEX IF NOT EXISTS events_in_order ON events (mail_date, seq) WHERE replaced_by IS NULL;
        CREATE TABLE IF NOT EXISTS event_refs (ref TEXT NOT NULL, event TEXT NOT NULL, PRIMARY KEY (ref, event)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS event_messages (message TEXT NOT NULL, event TEXT NOT NULL, PRIMARY KEY (message, event)) WITHOUT ROWID;
        PRAGMA user_version = \(Self.version);
        """)
    }

    deinit { sqlite3_close_v2(db) }

    public var isEmpty: Bool { lock.withLock { scalar("SELECT count(*) FROM events", []) == 0 } }

    /// Every event this version can read, in the order saved.
    public func all() -> [LiveCardEvent] {
        lock.withLock {
            query("SELECT json, replaced_by FROM events ORDER BY seq, rowid", []) { row in
                guard var event = row.blob(0).flatMap({ try? Self.decoder.decode(LiveCardEvent.self, from: $0) }) else { return nil }
                event.replacedBy = row.text(1)
                return event
            }.compactMap { $0 }
        }
    }

    /// Saves new events, each with its order numbers and messages, in one transaction.
    public func add(_ events: [LiveCardEvent]) {
        guard !events.isEmpty else { return }
        transaction {
            for event in events {
                guard let json = try? Self.encoder.encode(event) else { continue }
                execute("""
                INSERT OR IGNORE INTO events (id, seq, action, mail_date, parsed_at, target, run, by, instructions, replaced_by, json)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, [.text(event.id), .int(event.sequence), .text(event.action.rawValue), .real(event.mailDate.timeIntervalSince1970),
                      .real(event.parsedAt.timeIntervalSince1970), Self.optional(event.target), Self.optional(event.run), Self.optional(event.by),
                      .int(event.instructions), Self.optional(event.replacedBy), .blob(json)])
                let references = Set(event.references + (event.card?.allReferences ?? []))
                for reference in references { execute("INSERT OR IGNORE INTO event_refs (ref, event) VALUES (?, ?)", [.text(reference), .text(event.id)]) }
                for message in Set(event.messages) { execute("INSERT OR IGNORE INTO event_messages (message, event) VALUES (?, ?)", [.text(message), .text(event.id)]) }
            }
        }
    }

    /// Marks events as replaced by a later reading of the same mail; they stay.
    public func markReplaced(_ ids: [String], by replacement: String) {
        guard !ids.isEmpty else { return }
        transaction {
            for id in ids { execute("UPDATE events SET replaced_by = ? WHERE id = ?", [.text(replacement), .text(id)]) }
        }
    }

    /// Ids of the events about an order or booking number (normalized, `LiveCard.normalized`).
    public func eventIDs(reference: String) -> Set<String> {
        lock.withLock {
            Set(query("SELECT event FROM event_refs WHERE ref = ?", [.text(LiveCard.normalized(reference))]) { $0.text(0) }.compactMap { $0 })
        }
    }

    /// Which of these messages were read into events already.
    public func read(_ messages: [String]) -> Set<String> {
        lock.withLock {
            var found = Set<String>()
            for message in Set(messages) where scalar("SELECT count(*) FROM event_messages WHERE message = ?", [.text(message)]) > 0 {
                found.insert(message)
            }
            return found
        }
    }

    /// Every message read into events.
    public func allRead() -> Set<String> {
        lock.withLock {
            Set(query("SELECT DISTINCT message FROM event_messages", []) { $0.text(0) }.compactMap { $0 })
        }
    }

    // MARK: SQLite

    enum Value { case text(String), blob(Data), real(Double), int(Int), null }

    static func optional(_ text: String?) -> Value { text.map(Value.text) ?? .null }

    // Dates as numbers, so nothing is rounded away.
    private static let encoder = JSONEncoder()
    private static let decoder = JSONDecoder()

    struct Row {
        let statement: OpaquePointer
        func text(_ column: Int32) -> String? { sqlite3_column_text(statement, column).map { String(cString: $0) } }
        func blob(_ column: Int32) -> Data? {
            guard let bytes = sqlite3_column_blob(statement, column) else { return nil }
            return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column)))
        }
    }

    private let lock = NSLock()

    private func transaction(_ body: () -> Void) {
        lock.lock(); defer { lock.unlock() }
        guard run("BEGIN IMMEDIATE") else { return }
        body()
        if !run("COMMIT") {
            run("ROLLBACK")
        }
    }

    @discardableResult
    private func run(_ sql: String) -> Bool { sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK }

    @discardableResult
    private func execute(_ sql: String, _ values: [Value]) -> Bool {
        guard let statement = prepare(sql, values) else { return false }
        defer { sqlite3_finalize(statement) }
        return sqlite3_step(statement) == SQLITE_DONE
    }

    private func query<T>(_ sql: String, _ values: [Value], _ map: (Row) -> T) -> [T] {
        guard let statement = prepare(sql, values) else { return [] }
        defer { sqlite3_finalize(statement) }
        var results: [T] = []
        while sqlite3_step(statement) == SQLITE_ROW { results.append(map(Row(statement: statement))) }
        return results
    }

    private func scalar(_ sql: String, _ values: [Value]) -> Int {
        query(sql, values) { Int(sqlite3_column_int64($0.statement, 0)) }.first ?? 0
    }

    private func prepare(_ sql: String, _ values: [Value]) -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return nil }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case .text(let text): sqlite3_bind_text(statement, index, text, -1, transient)
            case .blob(let data): _ = data.withUnsafeBytes { sqlite3_bind_blob(statement, index, $0.baseAddress, Int32(data.count), transient) }
            case .real(let number): sqlite3_bind_double(statement, index, number)
            case .int(let number): sqlite3_bind_int64(statement, index, Int64(number))
            case .null: sqlite3_bind_null(statement, index)
            }
        }
        return statement
    }
}
