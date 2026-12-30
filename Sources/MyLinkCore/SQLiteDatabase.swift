import Foundation
import SQLite3

private let SQLITE_TRANSIENT_DESTRUCTOR = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum DatabaseError: Error, LocalizedError {
    case openFailed(String)
    case executionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let msg): return "SQLite 打开失败: \(msg)"
        case .executionFailed(let msg): return "SQLite 执行失败: \(msg)"
        }
    }
}

/// Thread-safe, multi-process WAL-enabled SQLite storage engine for MyLink items, edges, and local bookmarks.
public final class SQLiteDatabase {
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    public let dbPath: String

    public init(path: String) throws {
        self.dbPath = path
        self.encoder = JSONEncoder()
        self.decoder = JSONDecoder()

        let dir = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &handle, flags, nil)
        guard rc == SQLITE_OK, let handle = handle else {
            let err = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "code \(rc)"
            if let h = handle { sqlite3_close(h) }
            throw DatabaseError.openFailed(err)
        }
        self.db = handle
        sqlite3_busy_timeout(handle, 5000)

        try executeRaw("PRAGMA journal_mode = WAL;")
        try executeRaw("PRAGMA synchronous = NORMAL;")
        try executeRaw("PRAGMA foreign_keys = ON;")
        try migrateSchema()
    }

    deinit {
        if let db = db {
            sqlite3_close(db)
        }
    }

    private func migrateSchema() throws {
        try executeRaw("""
        CREATE TABLE IF NOT EXISTS items (
            id TEXT PRIMARY KEY,
            kind TEXT NOT NULL,
            title TEXT NOT NULL,
            is_custom_title INTEGER NOT NULL DEFAULT 0,
            raw_uri TEXT NOT NULL,
            portable_path TEXT,
            xattr_id TEXT,
            content_fingerprint TEXT,
            source_app TEXT,
            tags_json TEXT NOT NULL DEFAULT '[]',
            notes TEXT NOT NULL DEFAULT '',
            is_pinned INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            last_accessed_at REAL NOT NULL,
            is_deleted INTEGER NOT NULL DEFAULT 0,
            updated_by_device TEXT NOT NULL DEFAULT ''
        );

        CREATE INDEX IF NOT EXISTS idx_items_raw_uri ON items(raw_uri);
        CREATE INDEX IF NOT EXISTS idx_items_portable_path ON items(portable_path);
        CREATE INDEX IF NOT EXISTS idx_items_xattr_id ON items(xattr_id);
        CREATE INDEX IF NOT EXISTS idx_items_deleted_updated ON items(is_deleted, updated_at DESC);

        CREATE TABLE IF NOT EXISTS edges (
            id TEXT PRIMARY KEY,
            item_a_id TEXT NOT NULL,
            item_b_id TEXT NOT NULL,
            label TEXT NOT NULL DEFAULT '',
            notes TEXT NOT NULL DEFAULT '',
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            is_deleted INTEGER NOT NULL DEFAULT 0,
            updated_by_device TEXT NOT NULL DEFAULT ''
        );

        CREATE INDEX IF NOT EXISTS idx_edges_item_a ON edges(item_a_id, is_deleted);
        CREATE INDEX IF NOT EXISTS idx_edges_item_b ON edges(item_b_id, is_deleted);

        CREATE TABLE IF NOT EXISTS local_bookmarks (
            item_id TEXT PRIMARY KEY,
            bookmark_data BLOB NOT NULL,
            updated_at REAL NOT NULL
        );

        CREATE TABLE IF NOT EXISTS kv_meta (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
        );
        """)
    }

    private func executeRaw(_ sql: String) throws {
        lock.lock()
        defer { lock.unlock() }
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "SQLite error \(rc)"
            if let errMsg = errMsg { sqlite3_free(errMsg) }
            throw DatabaseError.executionFailed(msg)
        }
    }

    // MARK: - Key-Value Metadata

    public func getMeta(_ key: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        let sql = "SELECT value FROM kv_meta WHERE key = ? LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: key)
        if sqlite3_step(stmt) == SQLITE_ROW {
            return columnText(stmt, index: 0)
        }
        return nil
    }

    public func setMeta(_ key: String, value: String?) throws {
        lock.lock()
        defer { lock.unlock() }
        if let value = value {
            let sql = "INSERT INTO kv_meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw DatabaseError.executionFailed(lastErrorMessage())
            }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: key)
            bindText(stmt, index: 2, value: value)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw DatabaseError.executionFailed(lastErrorMessage())
            }
        } else {
            let sql = "DELETE FROM kv_meta WHERE key = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: key)
            _ = sqlite3_step(stmt)
        }
    }

    // MARK: - Local Bookmarks (Machine-specific APFS BookmarkData)

    public func saveBookmark(itemID: String, data: Data) throws {
        lock.lock()
        defer { lock.unlock() }
        let sql = """
        INSERT INTO local_bookmarks (item_id, bookmark_data, updated_at)
        VALUES (?, ?, ?)
        ON CONFLICT(item_id) DO UPDATE SET bookmark_data = excluded.bookmark_data, updated_at = excluded.updated_at;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.executionFailed(lastErrorMessage())
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: itemID)
        data.withUnsafeBytes { buf in
            _ = sqlite3_bind_blob(stmt, 2, buf.baseAddress, Int32(data.count), SQLITE_TRANSIENT_DESTRUCTOR)
        }
        sqlite3_bind_double(stmt, 3, Date().timeIntervalSince1970)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DatabaseError.executionFailed(lastErrorMessage())
        }
    }

    public func getBookmark(itemID: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        let sql = "SELECT bookmark_data FROM local_bookmarks WHERE item_id = ? LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: itemID)
        if sqlite3_step(stmt) == SQLITE_ROW {
            let bytes = sqlite3_column_blob(stmt, 0)
            let count = Int(sqlite3_column_bytes(stmt, 0))
            if let bytes = bytes, count > 0 {
                return Data(bytes: bytes, count: count)
            }
        }
        return nil
    }

    public func allBookmarks() -> [(itemID: String, data: Data)] {
        lock.lock()
        defer { lock.unlock() }
        let sql = "SELECT item_id, bookmark_data FROM local_bookmarks;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var results: [(String, Data)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let itemID = columnText(stmt, index: 0),
               let bytes = sqlite3_column_blob(stmt, 1) {
                let count = Int(sqlite3_column_bytes(stmt, 1))
                if count > 0 {
                    results.append((itemID, Data(bytes: bytes, count: count)))
                }
            }
        }
        return results
    }

    // MARK: - Items CRUD & LWW CRDT Merge

    public func upsertItem(_ item: LinkItem) throws {
        lock.lock()
        defer { lock.unlock() }
        let sql = """
        INSERT INTO items (
            id, kind, title, is_custom_title, raw_uri, portable_path, xattr_id,
            content_fingerprint, source_app, tags_json, notes, is_pinned,
            created_at, updated_at, last_accessed_at, is_deleted, updated_by_device
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            kind = excluded.kind,
            title = excluded.title,
            is_custom_title = excluded.is_custom_title,
            raw_uri = excluded.raw_uri,
            portable_path = excluded.portable_path,
            xattr_id = excluded.xattr_id,
            content_fingerprint = excluded.content_fingerprint,
            source_app = excluded.source_app,
            tags_json = excluded.tags_json,
            notes = excluded.notes,
            is_pinned = excluded.is_pinned,
            created_at = MIN(items.created_at, excluded.created_at),
            updated_at = excluded.updated_at,
            last_accessed_at = MAX(items.last_accessed_at, excluded.last_accessed_at),
            is_deleted = excluded.is_deleted,
            updated_by_device = excluded.updated_by_device;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.executionFailed(lastErrorMessage())
        }
        defer { sqlite3_finalize(stmt) }

        let tagsJSON = (try? String(data: encoder.encode(item.tags), encoding: .utf8)) ?? "[]"
        bindText(stmt, index: 1, value: item.id)
        bindText(stmt, index: 2, value: item.kind.rawValue)
        bindText(stmt, index: 3, value: item.title)
        sqlite3_bind_int(stmt, 4, item.isCustomTitle ? 1 : 0)
        bindText(stmt, index: 5, value: item.rawURI)
        bindOptionalText(stmt, index: 6, value: item.portablePath)
        bindOptionalText(stmt, index: 7, value: item.xattrID)
        bindOptionalText(stmt, index: 8, value: item.contentFingerprint)
        bindOptionalText(stmt, index: 9, value: item.sourceApp)
        bindText(stmt, index: 10, value: tagsJSON)
        bindText(stmt, index: 11, value: item.notes)
        sqlite3_bind_int(stmt, 12, item.isPinned ? 1 : 0)
        sqlite3_bind_double(stmt, 13, item.createdAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 14, item.updatedAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 15, item.lastAccessedAt.timeIntervalSince1970)
        sqlite3_bind_int(stmt, 16, item.isDeleted ? 1 : 0)
        bindText(stmt, index: 17, value: item.updatedByDevice)

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DatabaseError.executionFailed(lastErrorMessage())
        }
    }

    /// Merges remote item using Last-Write-Wins (`updatedAt` timestamp comparison)
    @discardableResult
    public func mergeRemoteItem(_ remote: LinkItem) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let local = getItem(byID: remote.id, includeDeleted: true) {
            // Only apply if remote is strictly newer (or tie-break deterministically by deviceID)
            if remote.updatedAt.timeIntervalSince1970 < local.updatedAt.timeIntervalSince1970 - 0.0001 {
                return false
            }
            if abs(remote.updatedAt.timeIntervalSince1970 - local.updatedAt.timeIntervalSince1970) <= 0.0001 {
                if remote == local || remote.updatedByDevice <= local.updatedByDevice {
                    return false
                }
            }
        }
        try upsertItem(remote)
        return true
    }

    public func getItem(byID id: String, includeDeleted: Bool = false) -> LinkItem? {
        lock.lock()
        defer { lock.unlock() }
        let sql = includeDeleted
            ? "SELECT * FROM items WHERE id = ? LIMIT 1;"
            : "SELECT * FROM items WHERE id = ? AND is_deleted = 0 LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: id)
        if sqlite3_step(stmt) == SQLITE_ROW {
            return parseItemRow(stmt)
        }
        return nil
    }

    public func findItem(byXattrID xattrID: String) -> LinkItem? {
        lock.lock()
        defer { lock.unlock() }
        let sql = "SELECT * FROM items WHERE (xattr_id = ? OR id = ?) AND is_deleted = 0 LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: xattrID)
        bindText(stmt, index: 2, value: xattrID)
        if sqlite3_step(stmt) == SQLITE_ROW {
            return parseItemRow(stmt)
        }
        return nil
    }

    public func findItem(byRawURI uri: String) -> LinkItem? {
        lock.lock()
        defer { lock.unlock() }
        let sql = "SELECT * FROM items WHERE raw_uri = ? AND is_deleted = 0 LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: uri)
        if sqlite3_step(stmt) == SQLITE_ROW {
            return parseItemRow(stmt)
        }
        return nil
    }

    public func findItem(byPortablePath portablePath: String) -> LinkItem? {
        lock.lock()
        defer { lock.unlock() }
        let sql = "SELECT * FROM items WHERE portable_path = ? AND is_deleted = 0 LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: portablePath)
        if sqlite3_step(stmt) == SQLITE_ROW {
            return parseItemRow(stmt)
        }
        return nil
    }

    public func listItems(
        query: String? = nil,
        kind: ItemKind? = nil,
        pinnedOnly: Bool = false,
        includeDeleted: Bool = false,
        limit: Int = 500
    ) -> [LinkItem] {
        lock.lock()
        defer { lock.unlock() }

        var clauses: [String] = []
        var bindings: [String] = []

        if !includeDeleted {
            clauses.append("is_deleted = 0")
        }
        if pinnedOnly {
            clauses.append("is_pinned = 1")
        }
        if let kind = kind {
            clauses.append("kind = ?")
            bindings.append(kind.rawValue)
        }
        if let q = query?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
            let tokens = q.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            for token in tokens {
                clauses.append("(title LIKE ? OR raw_uri LIKE ? OR tags_json LIKE ? OR notes LIKE ? OR COALESCE(portable_path, '') LIKE ?)")
                let pat = "%\(token)%"
                bindings.append(contentsOf: [pat, pat, pat, pat, pat])
            }
        }

        let whereSQL = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        let sql = "SELECT * FROM items \(whereSQL) ORDER BY is_pinned DESC, updated_at DESC LIMIT \(max(1, limit));"

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }

        for (idx, val) in bindings.enumerated() {
            bindText(stmt, index: Int32(idx + 1), value: val)
        }

        var items: [LinkItem] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let item = parseItemRow(stmt) {
                items.append(item)
            }
        }
        return items
    }

    public func allItemsForSync(deviceID: String? = nil) -> [LinkItem] {
        lock.lock()
        defer { lock.unlock() }
        let sql: String
        if deviceID != nil {
            sql = "SELECT * FROM items WHERE updated_by_device = ? ORDER BY updated_at ASC;"
        } else {
            sql = "SELECT * FROM items ORDER BY updated_at ASC;"
        }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        if let deviceID = deviceID {
            bindText(stmt, index: 1, value: deviceID)
        }
        var items: [LinkItem] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let item = parseItemRow(stmt) {
                items.append(item)
            }
        }
        return items
    }

    // MARK: - Edges CRUD & LWW CRDT Merge

    public func upsertEdge(_ edge: LinkEdge) throws {
        lock.lock()
        defer { lock.unlock() }
        let sql = """
        INSERT INTO edges (
            id, item_a_id, item_b_id, label, notes, created_at, updated_at, is_deleted, updated_by_device
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            label = excluded.label,
            notes = excluded.notes,
            created_at = MIN(edges.created_at, excluded.created_at),
            updated_at = excluded.updated_at,
            is_deleted = excluded.is_deleted,
            updated_by_device = excluded.updated_by_device;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.executionFailed(lastErrorMessage())
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: edge.id)
        bindText(stmt, index: 2, value: edge.itemAID)
        bindText(stmt, index: 3, value: edge.itemBID)
        bindText(stmt, index: 4, value: edge.label)
        bindText(stmt, index: 5, value: edge.notes)
        sqlite3_bind_double(stmt, 6, edge.createdAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 7, edge.updatedAt.timeIntervalSince1970)
        sqlite3_bind_int(stmt, 8, edge.isDeleted ? 1 : 0)
        bindText(stmt, index: 9, value: edge.updatedByDevice)

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DatabaseError.executionFailed(lastErrorMessage())
        }
    }

    @discardableResult
    public func mergeRemoteEdge(_ remote: LinkEdge) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let local = getEdge(byID: remote.id, includeDeleted: true) {
            if remote.updatedAt.timeIntervalSince1970 < local.updatedAt.timeIntervalSince1970 - 0.0001 {
                return false
            }
            if abs(remote.updatedAt.timeIntervalSince1970 - local.updatedAt.timeIntervalSince1970) <= 0.0001 {
                if remote == local || remote.updatedByDevice <= local.updatedByDevice {
                    return false
                }
            }
        }
        try upsertEdge(remote)
        return true
    }

    public func getEdge(byID id: String, includeDeleted: Bool = false) -> LinkEdge? {
        lock.lock()
        defer { lock.unlock() }
        let sql = includeDeleted
            ? "SELECT * FROM edges WHERE id = ? LIMIT 1;"
            : "SELECT * FROM edges WHERE id = ? AND is_deleted = 0 LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: id)
        if sqlite3_step(stmt) == SQLITE_ROW {
            return parseEdgeRow(stmt)
        }
        return nil
    }

    public func edgesForItem(_ itemID: String, includeDeleted: Bool = false) -> [LinkEdge] {
        lock.lock()
        defer { lock.unlock() }
        let delClause = includeDeleted ? "" : "AND is_deleted = 0"
        let sql = """
        SELECT * FROM edges
        WHERE (item_a_id = ? OR item_b_id = ?) \(delClause)
        ORDER BY updated_at DESC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: itemID)
        bindText(stmt, index: 2, value: itemID)
        var results: [LinkEdge] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let edge = parseEdgeRow(stmt) {
                results.append(edge)
            }
        }
        return results
    }

    public func allActiveEdgeCounts() -> [String: Int] {
        lock.lock()
        defer { lock.unlock() }
        let sql = """
        SELECT e.item_a_id, e.item_b_id
        FROM edges e
        JOIN items ia ON ia.id = e.item_a_id AND ia.is_deleted = 0
        JOIN items ib ON ib.id = e.item_b_id AND ib.is_deleted = 0
        WHERE e.is_deleted = 0;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [:] }
        defer { sqlite3_finalize(stmt) }
        var counts: [String: Int] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let a = columnText(stmt, index: 0), let b = columnText(stmt, index: 1) {
                counts[a, default: 0] += 1
                counts[b, default: 0] += 1
            }
        }
        return counts
    }

    public func allEdgesForSync(deviceID: String? = nil) -> [LinkEdge] {
        lock.lock()
        defer { lock.unlock() }
        let sql: String
        if deviceID != nil {
            sql = "SELECT * FROM edges WHERE updated_by_device = ? ORDER BY updated_at ASC;"
        } else {
            sql = "SELECT * FROM edges ORDER BY updated_at ASC;"
        }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        if let deviceID = deviceID {
            bindText(stmt, index: 1, value: deviceID)
        }
        var edges: [LinkEdge] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let edge = parseEdgeRow(stmt) {
                edges.append(edge)
            }
        }
        return edges
    }

    public func counts() -> (activeItems: Int, activeEdges: Int) {
        lock.lock()
        defer { lock.unlock() }
        var itemCount = 0
        var edgeCount = 0
        var stmt1: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM items WHERE is_deleted = 0;", -1, &stmt1, nil) == SQLITE_OK {
            if sqlite3_step(stmt1) == SQLITE_ROW {
                itemCount = Int(sqlite3_column_int64(stmt1, 0))
            }
            sqlite3_finalize(stmt1)
        }
        var stmt2: OpaquePointer?
        let edgeSQL = """
        SELECT COUNT(*) FROM edges e
        JOIN items ia ON ia.id = e.item_a_id AND ia.is_deleted = 0
        JOIN items ib ON ib.id = e.item_b_id AND ib.is_deleted = 0
        WHERE e.is_deleted = 0;
        """
        if sqlite3_prepare_v2(db, edgeSQL, -1, &stmt2, nil) == SQLITE_OK {
            if sqlite3_step(stmt2) == SQLITE_ROW {
                edgeCount = Int(sqlite3_column_int64(stmt2, 0))
            }
            sqlite3_finalize(stmt2)
        }
        return (itemCount, edgeCount)
    }

    // MARK: - SQLite Row Helpers

    private func parseItemRow(_ stmt: OpaquePointer?) -> LinkItem? {
        guard let id = columnText(stmt, index: 0),
              let kindRaw = columnText(stmt, index: 1),
              let title = columnText(stmt, index: 2),
              let rawURI = columnText(stmt, index: 4) else {
            return nil
        }
        let kind = ItemKind(rawValue: kindRaw) ?? .customURL
        let isCustomTitle = sqlite3_column_int(stmt, 3) != 0
        let portablePath = columnText(stmt, index: 5)
        let xattrID = columnText(stmt, index: 6)
        let fingerprint = columnText(stmt, index: 7)
        let sourceApp = columnText(stmt, index: 8)
        let tagsStr = columnText(stmt, index: 9) ?? "[]"
        let tags = (try? decoder.decode([String].self, from: Data(tagsStr.utf8))) ?? []
        let notes = columnText(stmt, index: 10) ?? ""
        let isPinned = sqlite3_column_int(stmt, 11) != 0
        let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 12))
        let updatedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 13))
        let lastAccessedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 14))
        let isDeleted = sqlite3_column_int(stmt, 15) != 0
        let updatedByDevice = columnText(stmt, index: 16) ?? ""

        return LinkItem(
            id: id,
            kind: kind,
            title: title,
            isCustomTitle: isCustomTitle,
            rawURI: rawURI,
            portablePath: portablePath,
            xattrID: xattrID,
            contentFingerprint: fingerprint,
            sourceApp: sourceApp,
            tags: tags,
            notes: notes,
            isPinned: isPinned,
            createdAt: createdAt,
            updatedAt: updatedAt,
            lastAccessedAt: lastAccessedAt,
            isDeleted: isDeleted,
            updatedByDevice: updatedByDevice
        )
    }

    private func parseEdgeRow(_ stmt: OpaquePointer?) -> LinkEdge? {
        guard let itemA = columnText(stmt, index: 1),
              let itemB = columnText(stmt, index: 2) else {
            return nil
        }
        let label = columnText(stmt, index: 3) ?? ""
        let notes = columnText(stmt, index: 4) ?? ""
        let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5))
        let updatedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 6))
        let isDeleted = sqlite3_column_int(stmt, 7) != 0
        let updatedByDevice = columnText(stmt, index: 8) ?? ""

        return LinkEdge(
            itemA: itemA,
            itemB: itemB,
            label: label,
            notes: notes,
            createdAt: createdAt,
            updatedAt: updatedAt,
            isDeleted: isDeleted,
            updatedByDevice: updatedByDevice
        )
    }

    private func bindText(_ stmt: OpaquePointer?, index: Int32, value: String) {
        sqlite3_bind_text(stmt, index, (value as NSString).utf8String, -1, SQLITE_TRANSIENT_DESTRUCTOR)
    }

    private func bindOptionalText(_ stmt: OpaquePointer?, index: Int32, value: String?) {
        if let value = value {
            bindText(stmt, index: index, value: value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func columnText(_ stmt: OpaquePointer?, index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let cStr = sqlite3_column_text(stmt, index) else {
            return nil
        }
        return String(cString: cStr)
    }

    private func lastErrorMessage() -> String {
        db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown SQLite error"
    }
}
