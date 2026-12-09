import CSQLite
import Foundation

public enum MailStoreError: LocalizedError, Equatable {
    case sqlite(Int32)
    case unsupportedSchema(Int64)
    case invalidData
    case invalidRange
    case cursorChanged
    case closed

    public var errorDescription: String? {
        switch self {
        case .sqlite(let code): "Der lokale Mailspeicher meldet einen Datenbankfehler (\(code))."
        case .unsupportedSchema(let version): "Diese Version kann den lokalen Mailspeicher im Format \(version) nicht öffnen."
        case .invalidData: "Der lokale Mailspeicher enthält ungültige Daten."
        case .invalidRange: "Der angeforderte Bereich im Posteingang ist ungültig."
        case .cursorChanged: "Der Posteingang wurde zwischenzeitlich abgeglichen."
        case .closed: "Der lokale Mailspeicher ist geschlossen."
        }
    }
}

/// Each connection and its statements are confined to the owning MailStore actor.
final class SQLite {
    private let handle: OpaquePointer

    init(at file: URL) throws {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW
        let result = sqlite3_open_v2(file.path, &db, flags, nil)
        guard result == SQLITE_OK, let db else {
            sqlite3_close_v2(db)
            throw MailStoreError.sqlite(result)
        }
        handle = db
        sqlite3_busy_timeout(db, 3_000)
    }

    deinit { sqlite3_close_v2(handle) }

    var changedRows: Int { Int(sqlite3_changes(handle)) }

    func execute(_ sql: String) throws {
        let result = sqlite3_exec(handle, sql, nil, nil, nil)
        guard result == SQLITE_OK else { throw MailStoreError.sqlite(result) }
    }

    func transaction<T>(_ work: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let value = try work()
            try execute("COMMIT")
            return value
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func prepare(_ sql: String) throws -> Statement {
        var statement: OpaquePointer?
        let result = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard result == SQLITE_OK, let statement else { throw MailStoreError.sqlite(result) }
        return Statement(statement)
    }
}

final class Statement {
    private let handle: OpaquePointer

    init(_ handle: OpaquePointer) { self.handle = handle }
    deinit { sqlite3_finalize(handle) }

    enum Value {
        case text(String), integer(Int64), number(Double), null

        static func optionalText(_ string: String?) -> Self { string.map(Self.text) ?? .null }
    }

    func bind(_ values: [Value]) throws {
        sqlite3_reset(handle)
        precondition(values.count == sqlite3_bind_parameter_count(handle))
        for (index, value) in values.enumerated() {
            let position = Int32(index + 1)
            let result: Int32
            switch value {
            case .text(let string):
                // Explicit UTF-8 byte lengths preserve embedded NULs in message text.
                result = string.utf8CString.withUnsafeBufferPointer {
                    sqlite3_bind_text64(handle, position, $0.baseAddress, UInt64($0.count - 1),
                                        unsafeBitCast(-1, to: sqlite3_destructor_type.self), UInt8(SQLITE_UTF8))
                }
            case .integer(let number): result = sqlite3_bind_int64(handle, position, number)
            case .number(let number): result = sqlite3_bind_double(handle, position, number)
            case .null: result = sqlite3_bind_null(handle, position)
            }
            guard result == SQLITE_OK else { throw MailStoreError.sqlite(result) }
        }
    }

    func step() throws -> Bool {
        switch sqlite3_step(handle) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        case let code: throw MailStoreError.sqlite(code)
        }
    }

    func run(_ values: [Value]) throws {
        try bind(values)
        _ = try step()
    }

    func text(_ column: Int32) -> String? {
        guard let pointer = sqlite3_column_text(handle, column) else { return nil }
        let bytes = UnsafeBufferPointer(start: pointer, count: Int(sqlite3_column_bytes(handle, column)))
        return String(decoding: bytes, as: UTF8.self)
    }

    func integer(_ column: Int32) -> Int64 { sqlite3_column_int64(handle, column) }
    func number(_ column: Int32) -> Double { sqlite3_column_double(handle, column) }
}
