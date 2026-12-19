import Foundation
import SQLite3

enum Flag: Int, Codable {
    case neutral, pick, reject
}

struct Decision: Codable, Equatable, Sendable {
    var flag: Flag = .neutral
    var stars = 0
}

struct Advice: Codable, Sendable {
    let score: Int
    let reason: String
    let provider: String
}

struct Entry: Sendable {
    var mark = Decision()
    var info: MediaInfo?
    var analysis: Analysis?
    var advice: Advice?
    var score: Int { advice?.score ?? analysis?.score ?? -1 }
}

enum AppPaths {
    static var data: URL {
        if let path = ProcessInfo.processInfo.environment["LUMACULL_TEST_HOME"] {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LumaCull", isDirectory: true)
    }
}

private struct CatalogError: LocalizedError {
    var detail: String
    var errorDescription: String? { "无法保存选片记录 · " + detail }
}

/// All disk access is serialized. Each column has independent updates so background indexing
/// cannot undo a newer keyboard edit. Asset IDs include the source file fingerprints.
final class Catalog: @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.lumacull.catalog", qos: .utility)
    private var db: OpaquePointer?
    static let shared = Catalog(directory: AppPaths.data)
    private let directory: URL
    private let decoder = PropertyListDecoder()
    private let encoder: PropertyListEncoder = {
        let e = PropertyListEncoder()
        e.outputFormat = .binary
        return e
    }()
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    init(directory: URL) { self.directory = directory }
    deinit { if let db { sqlite3_close(db) } }

    private func check(_ result: Int32) throws {
        guard result == SQLITE_OK || result == SQLITE_DONE else {
            throw CatalogError(detail: db.map { String(cString: sqlite3_errmsg($0)) } ?? "数据库不可用")
        }
    }
    private func sql(_ text: String) throws {
        try check(sqlite3_exec(db, text, nil, nil, nil))
    }
    private func prepare(_ text: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        try check(sqlite3_prepare_v2(db, text, -1, &statement, nil))
        guard let statement else { throw CatalogError(detail: "无效查询") }
        return statement
    }
    private func connect() throws {
        if db != nil { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        do {
            try check(sqlite3_open(directory.appendingPathComponent("Catalog.sqlite").path, &db))
            sqlite3_busy_timeout(db, 3000)
            try sql("""
            PRAGMA journal_mode=WAL;
            CREATE TABLE IF NOT EXISTS entry(
                id TEXT PRIMARY KEY, mark BLOB, info BLOB, vision1 BLOB, advice BLOB);
            CREATE TABLE IF NOT EXISTS states(
                id TEXT PRIMARY KEY, value BLOB);
            """)
        } catch {
            sqlite3_close(db)
            db = nil
            throw error
        }
    }
    private func bind(_ key: String, at index: Int32, in stmt: OpaquePointer) throws {
        try check(sqlite3_bind_text(stmt, index, key, -1, transient))
    }
    private func read<T: Decodable>(_ stmt: OpaquePointer, _ column: Int32) -> T? {
        guard let bytes = sqlite3_column_blob(stmt, column) else { return nil }
        let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, column)))
        return try? decoder.decode(T.self, from: data)
    }

    func load(_ ids: [String]) throws -> [String: Entry] {
        try queue.sync {
            try connect()
            var result: [String: Entry] = [:]
            for offset in stride(from: 0, to: ids.count, by: 400) {
                let slice = ids[offset..<min(offset + 400, ids.count)]
                let values = Array(repeating: "?", count: slice.count).joined(separator: ",")
                let st = try prepare("SELECT id,mark,info,vision1,advice FROM entry WHERE id IN (\(values))")
                defer { sqlite3_finalize(st) }
                for (i, key) in slice.enumerated() { try bind(key, at: Int32(i + 1), in: st) }
                while true {
                    let r = sqlite3_step(st)
                    if r == SQLITE_DONE { break }
                    guard r == SQLITE_ROW else { try check(r); break }
                    let id = String(cString: sqlite3_column_text(st, 0))
                    result[id] = Entry(mark: read(st, 1) ?? Decision(), info: read(st, 2), analysis: read(st, 3), advice: read(st, 4))
                }
            }
            return result
        }
    }

    func state<T: Codable>(_ key: String, as type: T.Type) throws -> T? {
        try queue.sync {
            try connect()
            let st = try prepare("SELECT value FROM states WHERE id=?")
            defer { sqlite3_finalize(st) }
            try bind(key, at: 1, in: st)
            let status = sqlite3_step(st)
            if status == SQLITE_ROW { return read(st, 0) }
            try check(status)
            return nil
        }
    }

    enum Field: String { case mark, info, vision1, advice, value }
    func write<T: Encodable & Sendable>(_ field: Field, _ changes: [String:T], onError: @escaping @Sendable (String) -> Void) {
        guard !changes.isEmpty else { return }
        queue.async { [self] in
            do {
                try connect()
                let table = field == .value ? "states" : "entry"
                let col = field.rawValue
                let st = try prepare("INSERT INTO \(table)(id,\(col)) VALUES (?,?) ON CONFLICT(id) DO UPDATE SET \(col)=excluded.\(col)")
                defer { sqlite3_finalize(st) }
                try sql("BEGIN IMMEDIATE")
                for (key, value) in changes {
                    sqlite3_reset(st)
                    try bind(key, at: 1, in: st)
                    let data = try encoder.encode(value)
                    try data.withUnsafeBytes { bytes in
                        try check(sqlite3_bind_blob(st, 2, bytes.baseAddress, Int32(bytes.count), transient))
                    }
                    try check(sqlite3_step(st))
                }
                try sql("COMMIT")
            } catch {
                try? sql("ROLLBACK")
                onError(error.localizedDescription)
            }
        }
    }

    func clearAI() throws {
        try queue.sync {
            try connect()
            try sql("UPDATE entry SET vision1=NULL, advice=NULL")
        }
    }
    func flush() { queue.sync {} }
}

enum Preferences {
    static let store: UserDefaults = ProcessInfo.processInfo.environment["LUMACULL_TEST_HOME"] == nil
        ? UserDefaults.standard
        : (UserDefaults(suiteName:"app.lumacull.ui-tests") ?? UserDefaults.standard)
}
