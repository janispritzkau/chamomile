import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Full-text index of a book's topics, stored as an SQLite FTS5 (trigram) database.
public final class SearchIndex: @unchecked Sendable {
    public struct Hit: Sendable, Hashable {
        public let path: String
        public let title: String
        /// Snippet with matches wrapped in \u{2} … \u{3}.
        public let snippet: String
        /// Lower is better (bm25).
        public let rank: Double

        public func withPath(_ p: String) -> Hit { Hit(path: p, title: title, snippet: snippet, rank: rank) }
    }

    static let schemaVersion = 3
    public static var formatVersion: Int { schemaVersion }
    private var db: OpaquePointer?
    private let lock = NSLock()
    public private(set) var isComplete = false

    private init(path: String) throws {
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            throw ChmError.corrupt("cannot open index at \(path)")
        }
        try exec("PRAGMA journal_mode=WAL")
        try exec("CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT)")
        try exec("CREATE VIRTUAL TABLE IF NOT EXISTS pages USING fts5(path UNINDEXED, title, body, tokenize='trigram remove_diacritics 1')")
        isComplete = metaValue("complete") == "\(Self.schemaVersion)"
    }

    deinit { sqlite3_close(db) }

    /// Opens (or creates) the cached index for a book. The cache key covers path, size and mtime.
    public static func open(for book: ChmBook, directory: URL) throws -> SearchIndex {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let attrs = try? FileManager.default.attributesOfItem(atPath: book.url.path)
        let size = (attrs?[.size] as? Int) ?? 0
        let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        var h: UInt64 = 0xcbf29ce484222325
        for b in "\(book.url.standardizedFileURL.path)|\(size)|\(Int(mtime))|v\(schemaVersion)".utf8 {
            h ^= UInt64(b); h = h &* 0x100000001b3
        }
        let name = book.url.deletingPathExtension().lastPathComponent.prefix(40)
        return try SearchIndex(path: directory.appendingPathComponent("\(name)-\(String(h, radix: 16)).sqlite").path)
    }

    /// Extracts text from every topic and indexes it. Safe to call from a background thread.
    public func build(_ book: ChmBook, isCancelled: () -> Bool = { false }, progress: (Int, Int) -> Void) throws {
        try exec("DELETE FROM pages")
        // Prefer TOC titles; they are usually better than <title>.
        var tocTitles: [String: String] = [:]
        func walk(_ nodes: [TocNode]) {
            for n in nodes {
                if let l = n.local { let k = ChmBook.stripFragment(l).lowercased(); if tocTitles[k] == nil { tocTitles[k] = n.title } }
                walk(n.children)
            }
        }
        walk(book.toc)

        // Sort by offset so the decompressor streams through each block once.
        let topics = book.topics.sorted { ($0.section, $0.offset) < ($1.section, $1.offset) }
        lock.lock(); defer { lock.unlock() }
        try execUnlocked("BEGIN")
        var stmt: OpaquePointer?
        sqlite3_prepare_v2(db, "INSERT INTO pages(path, title, body) VALUES(?, ?, ?)", -1, &stmt, nil)
        defer { sqlite3_finalize(stmt) }
        for (i, e) in topics.enumerated() {
            if isCancelled() { try? execUnlocked("ROLLBACK"); return }
            guard let data = try? book.archive.read(e) else { continue }
            let html = ChmEncoding.decodeHTML(data, fallback: book.charset)
            let (t, extracted) = HTMLScanner.extractText(html)
            let title = tocTitles[e.name.lowercased()] ?? t ?? (e.name as NSString).lastPathComponent
            // Pages usually repeat their title as a heading; keep it out of snippets.
            var text = extracted
            for prefix in [t, title].compactMap({ $0 }) where text.hasPrefix(prefix) {
                text = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                break
            }
            sqlite3_reset(stmt)
            sqlite3_bind_text(stmt, 1, e.name, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 2, title, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 3, text, -1, SQLITE_TRANSIENT)
            sqlite3_step(stmt)
            if i % 50 == 0 || i == topics.count - 1 { progress(i + 1, topics.count) }
        }
        try execUnlocked("INSERT OR REPLACE INTO meta VALUES('complete', '\(Self.schemaVersion)')")
        try execUnlocked("COMMIT")
        isComplete = true
    }

    public func search(_ query: String, limit: Int = 200) throws -> [Hit] {
        let terms = query.split(whereSeparator: { $0.isWhitespace }).map(String.init).filter { !$0.isEmpty }
        guard !terms.isEmpty else { return [] }
        // Trigram FTS needs ≥3 characters per term; shorter ones (common in CJK) use LIKE.
        let long = terms.filter { $0.count >= 3 }
        let short = terms.filter { $0.count < 3 }
        var sql: String
        var binds: [String] = []
        if !long.isEmpty {
            let match = long.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }.joined(separator: " AND ")
            sql = "SELECT path, title, snippet(pages, 2, char(2), char(3), '…', 48), bm25(pages, 0, 8, 1) FROM pages WHERE pages MATCH ?"
            binds.append(match)
        } else {
            sql = "SELECT path, title, substr(body, max(1, instr(body, ?) - 40), 120), 0 FROM pages WHERE 1"
            binds.append(short[0])
        }
        for s in short {
            sql += " AND (title LIKE ? ESCAPE '\\' OR body LIKE ? ESCAPE '\\')"
            let esc = "%" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_") + "%"
            binds.append(esc); binds.append(esc)
        }
        if !long.isEmpty {
            sql += " ORDER BY bm25(pages, 0, 8, 1)"
        } else {
            sql += " ORDER BY (instr(lower(title), lower(?)) = 0), length(body)"
            binds.append(short[0])
        }
        sql += " LIMIT \(limit)"

        lock.lock(); defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw ChmError.corrupt(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        for (i, b) in binds.enumerated() { sqlite3_bind_text(stmt, Int32(i + 1), b, -1, SQLITE_TRANSIENT) }
        var hits: [Hit] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            func col(_ i: Int32) -> String { sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? "" }
            var snippet = col(2)
            if long.isEmpty, let s = short.first {
                snippet = snippet.replacingOccurrences(of: s, with: "\u{2}\(s)\u{3}", options: .caseInsensitive)
            }
            hits.append(Hit(path: col(0), title: col(1), snippet: snippet, rank: sqlite3_column_double(stmt, 3)))
        }
        return hits
    }

    // MARK: helpers

    private func exec(_ sql: String) throws {
        lock.lock(); defer { lock.unlock() }
        try execUnlocked(sql)
    }

    private func execUnlocked(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "sqlite error"
            sqlite3_free(err)
            throw ChmError.corrupt(msg)
        }
    }

    private func metaValue(_ key: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        var stmt: OpaquePointer?
        sqlite3_prepare_v2(db, "SELECT value FROM meta WHERE key = ?", -1, &stmt, nil)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, key, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_ROW, let t = sqlite3_column_text(stmt, 0) else { return nil }
        return String(cString: t)
    }
}
