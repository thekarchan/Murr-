import Foundation
import SQLite3

actor ArchiveStore {
    private let url: URL
    private var connection: Connection?

    init(url: URL = MurrPaths.archive) { self.url = url }

    func append(_ caption: Caption, to session: ArchiveEntry) throws {
        guard caption.start.isFinite, caption.end.isFinite else { return }
        let db = try database()
        try db.transaction {
            try insertSession(session, in: db)
            try insertCaption(caption, session: session.id, in: db)
            try deleteCoveredCheckpoints(session: session.id, start: caption.start, end: caption.end, in: db)
        }
    }

    func replace(_ caption: Caption, in session: ArchiveEntry) throws {
        guard caption.start.isFinite, caption.end.isFinite else { return }
        let db = try database()
        try db.transaction {
            try db.execute("""
                UPDATE captions
                SET end = ?, original = ?, translation = ?, target = ?
                WHERE id = ?
                """, [.number(caption.end), .text(caption.original), .optional(caption.translation),
                      .optional(caption.targetLanguage), .id(caption.id)])
            try deleteCoveredCheckpoints(session: session.id, start: caption.start, end: caption.end, in: db)
        }
    }

    private func deleteCoveredCheckpoints(session: UUID, start: Double, end: Double, in db: Connection) throws {
        try db.execute("""
            DELETE FROM caption_checkpoints
            WHERE session = ? AND ((start >= ? AND end <= ?) OR (? > start + 0.05 AND ? < end - 0.05))
            """, [.id(session), .number(start - 0.10), .number(end + 0.12), .number(end), .number(start)])
    }

    func checkpoint(_ draft: Caption, in session: ArchiveEntry) throws {
        guard draft.start.isFinite, draft.end.isFinite, draft.start >= 0, draft.end > draft.start else { return }
        try database().execute("""
            INSERT INTO caption_checkpoints (id, session, title, source, started, start, end, original, language)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(session) DO UPDATE SET id = excluded.id, start = excluded.start,
                end = excluded.end, original = excluded.original, language = excluded.language
            """, [.id(draft.id), .id(session.id), .text(session.title), .text(session.source),
                  .number(session.started.timeIntervalSince1970), .number(draft.start), .number(draft.end),
                  .text(draft.original), .text(draft.sourceLanguage)])
    }

    func discardCheckpoint(in session: UUID) throws {
        try database().execute("DELETE FROM caption_checkpoints WHERE session = ?", [.id(session)])
    }

    func finish(_ session: UUID, at date: Date) throws {
        try database().execute("UPDATE sessions SET ended = ? WHERE id = ?", [.number(date.timeIntervalSince1970), .id(session)])
    }

    func sessions(matching search: String = "") throws -> [ArchiveEntry] {
        let db = try database()
        let words = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let sql = "SELECT id, title, source, started, ended FROM sessions"
        var entries: [ArchiveEntry] = []
        let literal = words.lowercased()
        let hasTrigram = db.hasTrigramIndex && literal.unicodeScalars.count >= 3
        let phrase = "\"" + words.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        let predicate: String
        let values: [SQLValue]
        if words.isEmpty {
            predicate = ""
            values = []
        } else if hasTrigram {
            predicate = """
                WHERE instr(murr_lower(title), ?) > 0 OR instr(murr_lower(source), ?) > 0
                OR id IN (
                    SELECT c.session FROM captions_fts
                    JOIN captions c ON c.rowid = captions_fts.rowid WHERE captions_fts MATCH ?
                )
                """
            values = [.text(literal), .text(literal), .text(phrase)]
        } else {
            predicate = """
                WHERE instr(murr_lower(title), ?) > 0 OR instr(murr_lower(source), ?) > 0 OR EXISTS (
                    SELECT 1 FROM captions WHERE session = sessions.id
                    AND (instr(murr_lower(original), ?) > 0 OR instr(murr_lower(translation), ?) > 0)
                )
                """
            values = Array(repeating: .text(literal), count: 4)
        }
        try db.query(sql + " " + predicate + " ORDER BY started DESC", values) { row in
            if let session = session(from: row) { entries.append(session) }
        }
        return entries
    }

    func captions(in sessionID: UUID) throws -> [Caption] {
        var captions: [Caption] = []
        try database().query("""
            SELECT id, start, end, original, language, translation, target,
                EXISTS (SELECT 1 FROM recovered_captions WHERE caption = captions.id)
            FROM captions WHERE session = ? ORDER BY start, rowid
            """, [.id(sessionID)]) { row in
                guard let id = row.uuid(0), let original = row.text(3), let language = row.text(4) else { return }
                captions.append(Caption(id: id, start: row.number(1), end: row.number(2), original: original,
                                        sourceLanguage: language, translation: row.text(5), targetLanguage: row.text(6),
                                        recoveredDraft: row.number(7) == 1 ? true : nil))
            }
        return captions
    }

    func rename(_ id: UUID, to title: String) throws {
        try database().execute("UPDATE sessions SET title = ? WHERE id = ?", [.text(title), .id(id)])
    }

    func edit(_ caption: Caption) throws {
        let db = try database()
        try db.transaction {
            try db.execute("""
                DELETE FROM recovered_captions
                WHERE caption = ? AND EXISTS (SELECT 1 FROM captions WHERE id = ? AND original != ?)
                """, [.id(caption.id), .id(caption.id), .text(caption.original)])
            try db.execute("UPDATE captions SET original = ?, translation = ?, target = ? WHERE id = ?",
                           [.text(caption.original), .optional(caption.translation), .optional(caption.targetLanguage), .id(caption.id)])
        }
    }

    func setTranslation(_ translation: String, target: String, for id: UUID, original: String) throws {
        try database().execute("UPDATE captions SET translation = ?, target = ? WHERE id = ? AND original = ? AND translation IS NULL",
                               [.text(translation), .text(target), .id(id), .text(original)])
    }

    func remove(_ id: UUID) throws {
        let db = try database()
        try db.transaction {
            try db.execute("DELETE FROM caption_checkpoints WHERE session = ?", [.id(id)])
            try db.execute("DELETE FROM sessions WHERE id = ?", [.id(id)])
        }
    }

    private func database() throws -> Connection {
        if let connection { return connection }
        let db = try Connection(url: url)
        try db.execute("""
            CREATE TABLE IF NOT EXISTS sessions (
                id TEXT PRIMARY KEY, title TEXT NOT NULL, source TEXT NOT NULL,
                started REAL NOT NULL, ended REAL
            );
            CREATE TABLE IF NOT EXISTS captions (
                id TEXT PRIMARY KEY, session TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
                start REAL NOT NULL, end REAL NOT NULL, original TEXT NOT NULL, language TEXT NOT NULL,
                translation TEXT, target TEXT
            );
            CREATE INDEX IF NOT EXISTS caption_session_start ON captions(session, start);
            CREATE TABLE IF NOT EXISTS caption_checkpoints (
                id TEXT NOT NULL, session TEXT PRIMARY KEY,
                title TEXT NOT NULL, source TEXT NOT NULL, started REAL NOT NULL,
                start REAL NOT NULL, end REAL NOT NULL, original TEXT NOT NULL, language TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS recovered_captions (
                caption TEXT PRIMARY KEY REFERENCES captions(id) ON DELETE CASCADE
            );
            """)
        try db.configureSearch()
        try db.transaction {
            try db.execute("""
                INSERT OR IGNORE INTO sessions (id, title, source, started, ended)
                SELECT session, title, source, started, NULL FROM caption_checkpoints;
                INSERT OR IGNORE INTO captions (id, session, start, end, original, language, translation, target)
                SELECT draft.id, draft.session, draft.start, draft.end, draft.original, draft.language, NULL, NULL
                FROM caption_checkpoints draft WHERE NOT EXISTS (
                    SELECT 1 FROM captions confirmed WHERE confirmed.session = draft.session
                    AND confirmed.end > draft.start + 0.05 AND confirmed.start < draft.end - 0.05
                );
                INSERT OR IGNORE INTO recovered_captions SELECT caption_checkpoints.id
                FROM caption_checkpoints JOIN captions ON captions.id = caption_checkpoints.id;
                DELETE FROM caption_checkpoints;
                UPDATE sessions SET ended = started + coalesce(
                    (SELECT max(end) FROM captions WHERE session = sessions.id), 0
                ) WHERE ended IS NULL;
                """)
        }
        connection = db
        return db
    }

    private func session(from row: Row) -> ArchiveEntry? {
        guard let id = row.uuid(0), let title = row.text(1), let source = row.text(2) else { return nil }
        return ArchiveEntry(id: id, title: title, source: source, started: Date(timeIntervalSince1970: row.number(3)),
                            ended: row.isNull(4) ? nil : Date(timeIntervalSince1970: row.number(4)))
    }

    private func insertSession(_ session: ArchiveEntry, in db: Connection) throws {
        try db.execute("INSERT OR IGNORE INTO sessions VALUES (?, ?, ?, ?, ?)",
                       [.id(session.id), .text(session.title), .text(session.source), .number(session.started.timeIntervalSince1970),
                        session.ended.map { .number($0.timeIntervalSince1970) } ?? .null])
    }

    private func insertCaption(_ caption: Caption, session: UUID, in db: Connection) throws {
        try db.execute("INSERT OR IGNORE INTO captions VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                       [.id(caption.id), .id(session), .number(caption.start), .number(caption.end),
                        .text(caption.original), .text(caption.sourceLanguage), .optional(caption.translation),
                        .optional(caption.targetLanguage)])
        if caption.recoveredDraft == true {
            try db.execute("INSERT OR IGNORE INTO recovered_captions VALUES (?)", [.id(caption.id)])
        }
    }
}

private enum SQLValue {
    case text(String), number(Double), null
    static func id(_ id: UUID) -> Self { .text(id.uuidString) }
    static func optional(_ text: String?) -> Self { text.map(Self.text) ?? .null }

    func bind(to statement: OpaquePointer, at index: Int32) -> Int32 {
        switch self {
        case .text(let value):
            sqlite3_bind_text(statement, index, value, Int32(value.utf8.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        case .number(let value): sqlite3_bind_double(statement, index, value)
        case .null: sqlite3_bind_null(statement, index)
        }
    }
}

private struct Row {
    let statement: OpaquePointer
    func text(_ index: Int32) -> String? {
        guard let value = sqlite3_column_text(statement, index) else { return nil }
        return String(decoding: UnsafeBufferPointer(start: value, count: Int(sqlite3_column_bytes(statement, index))), as: UTF8.self)
    }
    func number(_ index: Int32) -> Double { sqlite3_column_double(statement, index) }
    func uuid(_ index: Int32) -> UUID? { text(index).flatMap(UUID.init(uuidString:)) }
    func isNull(_ index: Int32) -> Bool { sqlite3_column_type(statement, index) == SQLITE_NULL }
}

private final class Connection {
    private let db: OpaquePointer
    private var statements: [String: OpaquePointer] = [:]
    private(set) var hasTrigramIndex = false

    init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var opened: OpaquePointer?
        let status = sqlite3_open_v2(url.path, &opened, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil)
        guard status == SQLITE_OK, let opened else {
            if let opened { sqlite3_close(opened) }
            throw MurrError("Could not open Murr’s archive database (SQLite \(status)).")
        }
        db = opened
        sqlite3_busy_timeout(db, 3000)
        sqlite3_create_function_v2(db, "murr_lower", 1, SQLITE_UTF8 | SQLITE_DETERMINISTIC, nil, { context, argc, argv in
            guard argc == 1, let value = argv?[0],
                  sqlite3_value_type(value) != SQLITE_NULL,
                  let bytes = sqlite3_value_text(value) else {
                sqlite3_result_null(context)
                return
            }
            let text = String(decoding: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_value_bytes(value))), as: UTF8.self).lowercased()
            text.withCString { ptr in
                sqlite3_result_text(context, ptr, Int32(text.utf8.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
        }, nil, nil, nil)
        try execute("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA foreign_keys=ON; PRAGMA secure_delete=ON;")
    }

    func configureSearch() throws {
        do {
            try execute("CREATE VIRTUAL TABLE IF NOT EXISTS captions_fts USING fts5(original, translation, content='captions', content_rowid='rowid', tokenize='trigram');")
        } catch {
            // Older system SQLite builds can still search the original table.
            return
        }
        var indexed = false
        try query("SELECT name FROM sqlite_master WHERE type = 'trigger' AND name = 'murr_fts_insert'", []) { _ in indexed = true }
        if !indexed {
            try transaction {
                try execute("""
                    CREATE TRIGGER IF NOT EXISTS murr_fts_insert AFTER INSERT ON captions BEGIN
                        INSERT INTO captions_fts(rowid, original, translation) VALUES (new.rowid, new.original, new.translation);
                    END;
                    CREATE TRIGGER IF NOT EXISTS murr_fts_remove AFTER DELETE ON captions BEGIN
                        INSERT INTO captions_fts(captions_fts, rowid, original, translation)
                        VALUES ('delete', old.rowid, old.original, old.translation);
                    END;
                    CREATE TRIGGER IF NOT EXISTS murr_fts_update AFTER UPDATE OF original, translation ON captions BEGIN
                        INSERT INTO captions_fts(captions_fts, rowid, original, translation)
                        VALUES ('delete', old.rowid, old.original, old.translation);
                        INSERT INTO captions_fts(rowid, original, translation)
                        VALUES (new.rowid, new.original, new.translation);
                    END;
                    INSERT INTO captions_fts(captions_fts) VALUES ('rebuild');
                    """)
            }
        }
        hasTrigramIndex = true
    }

    deinit {
        for statement in statements.values { sqlite3_finalize(statement) }
        sqlite3_close(db)
    }

    func execute(_ sql: String, _ values: [SQLValue] = []) throws {
        if values.isEmpty {
            try check(sqlite3_exec(db, sql, nil, nil, nil), expected: SQLITE_OK)
        } else {
            try query(sql, values) { _ in }
        }
    }

    func query(_ sql: String, _ values: [SQLValue], row: (Row) -> Void) throws {
        let statement: OpaquePointer
        if let cached = statements[sql] {
            statement = cached
        } else {
            var prepared: OpaquePointer?
            try check(sqlite3_prepare_v2(db, sql, -1, &prepared, nil), expected: SQLITE_OK)
            guard let prepared else { throw MurrError("SQLite could not prepare the database query.") }
            statements[sql] = prepared
            statement = prepared
        }
        defer {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
        }
        for (index, value) in values.enumerated() {
            try check(value.bind(to: statement, at: Int32(index + 1)), expected: SQLITE_OK)
        }
        var step = sqlite3_step(statement)
        while step == SQLITE_ROW {
            row(Row(statement: statement))
            step = sqlite3_step(statement)
        }
        try check(step, expected: SQLITE_DONE)
    }

    func transaction(_ operation: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try operation()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func check(_ actual: Int32, expected: Int32) throws {
        guard actual == expected else { throw MurrError("Archive error: \(String(cString: sqlite3_errmsg(db)))") }
    }
}
