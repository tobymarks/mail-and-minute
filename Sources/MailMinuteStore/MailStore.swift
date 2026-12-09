import Darwin
import Foundation
import MailMinuteMail

public struct CachedMailState: Sendable {
    public let revision: String
    public let detail: MailDetail?
}

public actor MailStore {
    private let directory: URL
    private var connection: SQLite?
    private static let columns = "message_id, subject, sender_name, sender_address, received_at, preview, is_read, change_key"

    public init(namespace: UUID, baseDirectory: URL? = nil) throws {
        var folder = try Self.directory(for: namespace, base: baseDirectory)
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let attrs = try fm.attributesOfItem(atPath: folder.path)
        guard attrs[.type] as? FileAttributeType == .typeDirectory else { throw MailStoreError.invalidData }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)

        // macOS presents /private/var as /var even after URL.resolvingSymlinksInPath().
        // Resolve only the base so SQLite still refuses symlinks at both the namespace and database.
        let base = folder.deletingLastPathComponent()
        guard let physicalPath = realpath(base.path, nil) else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { free(physicalPath) }
        let file = URL(fileURLWithPath: String(cString: physicalPath), isDirectory: true)
            .appendingPathComponent(folder.lastPathComponent, isDirectory: true)
            .appendingPathComponent("inbox.sqlite")
        let database = try SQLite(at: file)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        try Self.installSchema(in: database)
        directory = folder
        connection = database
    }

    private static func directory(for namespace: UUID, base: URL?) throws -> URL {
        let root: URL
        if let base { root = base } else {
            root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: false)
                .appendingPathComponent("Mail & Minute/MailCache", isDirectory: true)
        }
        guard root.isFileURL else { throw MailStoreError.invalidData }
        return root.appendingPathComponent(namespace.uuidString.lowercased(), isDirectory: true)
    }

    private static func installSchema(in db: SQLite) throws {
        try db.execute("PRAGMA journal_mode = WAL")
        try db.transaction {
            let version = try db.prepare("PRAGMA user_version")
            guard try version.step() else { throw MailStoreError.invalidData }
            let number = version.integer(0)
            guard number == 0 else {
                if number == 1 { return }
                throw MailStoreError.unsupportedSchema(number)
            }
            try db.execute("""
                CREATE TABLE messages (
                    row_id INTEGER PRIMARY KEY,
                    message_id TEXT NOT NULL UNIQUE,
                    subject TEXT NOT NULL, sender_name TEXT NOT NULL, sender_address TEXT NOT NULL,
                    received_at REAL NOT NULL, preview TEXT NOT NULL, is_read INTEGER NOT NULL,
                    change_key TEXT, revision TEXT NOT NULL DEFAULT (hex(randomblob(16))),
                    body TEXT, recipients TEXT, reply_recipients TEXT,
                    seen INTEGER NOT NULL DEFAULT 1
                );
                CREATE INDEX inbox_order ON messages(received_at DESC, message_id);
                CREATE VIRTUAL TABLE mail_search USING fts5(
                    subject, sender_name, sender_address, preview, body,
                    content='messages', content_rowid='row_id', tokenize='unicode61 remove_diacritics 2'
                );
                CREATE TRIGGER search_insert AFTER INSERT ON messages BEGIN
                    INSERT INTO mail_search(rowid, subject, sender_name, sender_address, preview, body)
                    VALUES (new.row_id, new.subject, new.sender_name, new.sender_address, new.preview, new.body);
                END;
                CREATE TRIGGER search_delete AFTER DELETE ON messages BEGIN
                    INSERT INTO mail_search(mail_search, rowid, subject, sender_name, sender_address, preview, body)
                    VALUES ('delete', old.row_id, old.subject, old.sender_name, old.sender_address, old.preview, old.body);
                END;
                CREATE TRIGGER search_update AFTER UPDATE OF subject, sender_name, sender_address, preview, body ON messages BEGIN
                    INSERT INTO mail_search(mail_search, rowid, subject, sender_name, sender_address, preview, body)
                    VALUES ('delete', old.row_id, old.subject, old.sender_name, old.sender_address, old.preview, old.body);
                    INSERT INTO mail_search(rowid, subject, sender_name, sender_address, preview, body)
                    VALUES (new.row_id, new.subject, new.sender_name, new.sender_address, new.preview, new.body);
                END;
                CREATE TABLE sync_state (id INTEGER PRIMARY KEY CHECK(id=1), cursor TEXT, rebuilding INTEGER NOT NULL);
                INSERT INTO sync_state VALUES (1, NULL, 1);
                PRAGMA user_version = 1;
                """)
        }
    }

    private var db: SQLite {
        get throws {
            guard let connection else { throw MailStoreError.closed }
            return connection
        }
    }

    public func purge() throws {
        connection = nil
        try Self.removeDirectory(directory)
    }

    /// Remove an inactive namespace such as an old session found during application launch.
    public static func purge(namespace: UUID, baseDirectory: URL? = nil) throws {
        try removeDirectory(directory(for: namespace, base: baseDirectory))
    }

    private static func removeDirectory(_ directory: URL) throws {
        do { try FileManager.default.removeItem(at: directory) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { return }
    }

    public func list(query: String = "", limit: Int = 50, offset: Int = 0) throws -> [MailSummary] {
        guard limit >= 0, offset >= 0 else { throw MailStoreError.invalidRange }
        var values: [Statement.Value] = []
        var from = "FROM messages"
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let words = query.split { !$0.isLetter && !$0.isNumber }
            guard !words.isEmpty else { return [] }
            // Each user word is a quoted prefix. Punctuation and FTS operators have no query syntax.
            values.append(.text(words.map { "\"\($0)\"*" }.joined(separator: " ")))
            from += " WHERE row_id IN (SELECT rowid FROM mail_search WHERE mail_search MATCH ?)"
        }
        let query = try db.prepare("SELECT \(Self.columns) \(from) ORDER BY received_at DESC, message_id ASC LIMIT ? OFFSET ?")
        try query.bind(values + [.integer(Int64(limit)), .integer(Int64(offset))])
        var result: [MailSummary] = []
        while try query.step() {
            try Task.checkCancellation()
            result.append(try Self.summary(from: query))
        }
        return result
    }

    private static func summary(from row: Statement) throws -> MailSummary {
        guard let id = row.text(0), let subject = row.text(1), let name = row.text(2),
              let address = row.text(3), let preview = row.text(5) else { throw MailStoreError.invalidData }
        return MailSummary(id: id, subject: subject, senderName: name, senderAddress: address,
                           receivedAt: Date(timeIntervalSinceReferenceDate: row.number(4)), preview: preview,
                           isRead: row.integer(6) != 0, changeKey: row.text(7))
    }

    public func cursor() throws -> URL? {
        let state = try Self.syncState(in: db)
        guard let text = state.cursor else { return nil }
        guard let url = URL(string: text), url.scheme != nil else { throw MailStoreError.invalidData }
        return url
    }

    private static func syncState(in db: SQLite) throws -> (cursor: String?, rebuilding: Bool) {
        let state = try db.prepare("SELECT cursor, rebuilding FROM sync_state WHERE id = 1")
        guard try state.step() else { throw MailStoreError.invalidData }
        return (state.text(0), state.integer(1) != 0)
    }

    /// Mark-and-sweep lets old messages remain readable while a replacement snapshot is being fetched.
    public func reset(expected: URL?) throws {
        let db = try db
        try db.transaction {
            guard try Self.syncState(in: db).cursor == expected?.absoluteString else { throw MailStoreError.cursorChanged }
            try db.execute("UPDATE messages SET seen = 0; UPDATE sync_state SET cursor = NULL, rebuilding = 1 WHERE id = 1")
        }
    }

    /// Each page and its opaque continuation are committed together, in Graph response order.
    public func apply(_ page: InboxDeltaPage, expected: URL?) throws {
        let db = try db
        try db.transaction {
            let state = try Self.syncState(in: db)
            guard state.cursor == expected?.absoluteString else { throw MailStoreError.cursorChanged }
            let unchanged = try db.prepare("UPDATE messages SET seen = 1 WHERE message_id = ? AND change_key = ?")
            let remove = try db.prepare("DELETE FROM messages WHERE message_id = ?")
            let update = try db.prepare("""
                INSERT INTO messages (\(Self.columns)) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(message_id) DO UPDATE SET subject=excluded.subject, sender_name=excluded.sender_name,
                    sender_address=excluded.sender_address, received_at=excluded.received_at, preview=excluded.preview,
                    is_read=excluded.is_read, change_key=excluded.change_key, revision=hex(randomblob(16)),
                    body=NULL, recipients=NULL, reply_recipients=NULL, seen=1
                """)
            for change in page.changes {
                try Task.checkCancellation()
                switch change {
                case .remove(let id):
                    try remove.run([.text(id)])
                case .upsert(let summary):
                    if let key = summary.changeKey {
                        try unchanged.run([.text(summary.id), .text(key)])
                        if db.changedRows != 0 { continue }
                    }
                    try update.run([.text(summary.id)] + Self.fields(of: summary))
                }
            }
            var rebuilding = state.rebuilding
            if rebuilding, case .delta = page.cursor {
                try db.execute("DELETE FROM messages WHERE seen = 0")
                rebuilding = false
            }
            try Task.checkCancellation()
            try db.prepare("UPDATE sync_state SET cursor = ?, rebuilding = ? WHERE id = 1")
                .run([.text(page.cursor.url.absoluteString), .integer(rebuilding ? 1 : 0)])
        }
    }

    private static func fields(of summary: MailSummary) -> [Statement.Value] {
        [.text(summary.subject), .text(summary.senderName), .text(summary.senderAddress),
         .number(summary.receivedAt.timeIntervalSinceReferenceDate), .text(summary.preview), .integer(summary.isRead ? 1 : 0),
         .optionalText(summary.changeKey)]
    }

    public func detailState(id: String) throws -> CachedMailState? {
        let row = try db.prepare("SELECT \(Self.columns), revision, body, recipients, reply_recipients FROM messages WHERE message_id = ?")
        try row.bind([.text(id)])
        guard try row.step() else { return nil }
        guard let revision = row.text(8) else { throw MailStoreError.invalidData }
        guard let body = row.text(9) else { return CachedMailState(revision: revision, detail: nil) }
        guard let recipients = row.text(10), let reply = row.text(11) else { throw MailStoreError.invalidData }
        let decoder = JSONDecoder()
        let detail = try MailDetail(summary: Self.summary(from: row), body: body,
                                    recipients: decoder.decode([String].self, from: Data(recipients.utf8)),
                                    replyRecipients: decoder.decode([String].self, from: Data(reply.utf8)))
        return CachedMailState(revision: revision, detail: detail)
    }

    /// A detail request that finishes after a removal or update cannot revive an outdated message.
    @discardableResult
    public func save(detail: MailDetail, ifRevision revision: String) throws -> Bool {
        let db = try db
        let encoder = JSONEncoder()
        let recipients = String(decoding: try encoder.encode(detail.recipients), as: UTF8.self)
        let reply = String(decoding: try encoder.encode(detail.replyRecipients), as: UTF8.self)
        let update = try db.prepare("""
            UPDATE messages SET subject=?, sender_name=?, sender_address=?, received_at=?, preview=?, is_read=?,
                change_key=?, body=?, recipients=?, reply_recipients=?, revision=hex(randomblob(16))
            WHERE message_id=? AND revision=?
            """)
        try update.run(Self.fields(of: detail.summary) + [.text(detail.body), .text(recipients), .text(reply),
                                                         .text(detail.summary.id), .text(revision)])
        return db.changedRows == 1
    }
}
