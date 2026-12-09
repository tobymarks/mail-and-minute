import Foundation
import Observation
import MailMinuteAccount
import MailMinuteMail
import MailMinuteStore

@Observable @MainActor
final class Inbox {
    private(set) var messages: [MailSummary] = []
    private(set) var detail: MailDetail?
    var selection: String? {
        didSet { if selection != oldValue { detail = nil } }
    }
    var query = "" {
        didSet { if oldValue != query { limit = Self.pageSize } }
    }
    private(set) var hasMore = false
    private(set) var syncing = false
    private(set) var syncError: String?
    private(set) var searchError: String?
    private(set) var readerVersion = 0

    private static let pageSize = 50
    private let samples: [MailDetail]
    private let store: MailStore?
    private let client: GraphMailClient?
    @ObservationIgnored private var limit = pageSize
    @ObservationIgnored private var listedQuery = ""
    @ObservationIgnored private var listRevision = 0
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var lastAttempt: Date?
    @ObservationIgnored private var retryAfter: Date?
    @ObservationIgnored private var retired = false

    init(samples: [MailDetail]) {
        self.samples = samples
        store = nil
        client = nil
        messages = samples.map(\.summary)
        selection = messages.first?.id
        detail = samples.first
    }

    init(store: MailStore, client: GraphMailClient) {
        samples = []
        self.store = store
        self.client = client
    }

    func showMore() async {
        guard hasMore, listedQuery == query else { return }
        await fetchList(append: true)
    }

    func refreshList() async { await fetchList(append: false) }

    private func fetchList(append: Bool) async {
        listRevision += 1
        let revision = listRevision
        let filter = query
        let offset = append ? messages.count : 0
        let count = append ? Self.pageSize : limit
        do {
            let rows: [MailSummary]
            if let store {
                rows = try await store.list(query: filter, limit: count + 1, offset: offset)
            } else {
                let words = filter.split(whereSeparator: \.isWhitespace)
                let matches = samples.filter { mail in
                    let fields = [mail.summary.subject, mail.summary.senderName, mail.summary.senderAddress,
                                  mail.summary.preview, mail.body].joined(separator: " ")
                    return words.allSatisfy { fields.localizedStandardContains(String($0)) }
                }
                rows = matches.dropFirst(offset).prefix(count + 1).map(\.summary)
            }
            guard !retired, listRevision == revision, query == filter else { return }
            searchError = nil
            listedQuery = filter
            hasMore = rows.count > count
            if append {
                var ids = Set(messages.map(\.id))
                messages.append(contentsOf: rows.prefix(count).filter { ids.insert($0.id).inserted })
                limit = max(Self.pageSize, messages.count)
            } else {
                messages = Array(rows.prefix(count))
            }
            if !messages.contains(where: { $0.id == selection }) { selection = messages.first?.id }
        } catch {
            if !retired, listRevision == revision { searchError = error.localizedDescription }
        }
    }

    func refresh(force: Bool = false) async {
        guard !retired, let store, let client else { return }
        if let operation {
            await operation.value
            if operation.isCancelled, !Task.isCancelled, !retired { await refresh(force: force) }
            return
        }
        if let retryAfter, retryAfter > Date() { return }
        if !force, let lastAttempt, Date().timeIntervalSince(lastAttempt) < 60 { return }
        lastAttempt = Date()
        syncing = true
        syncError = nil
        let task = Task {
            defer { syncing = false; operation = nil }
            await refreshList()
            do {
                try await synchronize(store: store, client: client)
            } catch {
                guard !retired, !Task.isCancelled else { return }
                let cause: Error
                if case InboxDeltaError.summaryUnavailable(let underlying) = error { cause = underlying }
                else { cause = error }
                if case let AccountError.throttled(seconds) = cause, let seconds {
                    retryAfter = Date().addingTimeInterval(TimeInterval(seconds))
                }
                syncError = Self.isOffline(cause) ? "Keine Verbindung zu Microsoft 365. Angezeigt wird der lokale Stand." : cause.localizedDescription
            }
        }
        operation = task
        await task.value
    }

    private func synchronize(store: MailStore, client: GraphMailClient) async throws {
        var cursor = try await store.cursor()
        var visited = Set<URL>()
        var restarted = false
        while !retired {
            try Task.checkCancellation()
            if let cursor, !visited.insert(cursor).inserted { throw InboxError.repeatedPage }
            let page: InboxDeltaPage
            do {
                page = try await client.inboxDelta(from: cursor) { error in
                    if case AccountError.graph(404, let code) = error {
                        return ["erroritemnotfound", "itemnotfound", "resourcenotfound", "request_resourcenotfound"]
                            .contains(code?.lowercased() ?? "")
                    }
                    return false
                }
            } catch {
                guard !retired, !restarted, cursor != nil, Self.shouldReset(error) else { throw error }
                try await store.reset(expected: cursor)
                restarted = true
                visited.removeAll()
                cursor = nil
                continue
            }
            try Task.checkCancellation()
            guard !retired else { return }
            if case .next(let next) = page.cursor, visited.contains(next) { throw InboxError.repeatedPage }
            try await store.apply(page, expected: cursor)
            if let selection, page.changes.contains(where: { change in
                switch change {
                case .upsert(let summary): return summary.id == selection
                case .remove(let id): return id == selection
                }
            }) {
                detail = nil
                readerVersion += 1
            }
            await refreshList()
            switch page.cursor {
            case .delta: return
            case .next(let next): cursor = next
            }
        }
    }

    func read(_ id: String) async throws {
        guard !retired, selection == id else { return }
        guard let store, let client else { detail = samples.first { $0.summary.id == id }; return }
        let version = readerVersion
        guard let state = try await store.detailState(id: id) else { throw InboxError.messageChanged }
        let message: MailDetail
        if let cached = state.detail {
            message = cached
        } else {
            do {
                message = try await client.message(id: id)
            } catch {
                if Self.isOffline(error) { throw InboxError.bodyUnavailable }
                throw error
            }
            try Task.checkCancellation()
            guard !retired, version == readerVersion else { return }
            guard try await store.save(detail: message, ifRevision: state.revision) else { throw InboxError.messageChanged }
        }
        try Task.checkCancellation()
        if !retired, selection == id, version == readerVersion { detail = message }
    }

    func pause() {
        guard let operation else { return }
        lastAttempt = nil
        operation.cancel()
    }

    func retire() {
        retired = true
        operation?.cancel()
        detail = nil
        selection = nil
        messages = []
    }

    func purge() async throws { try await store?.purge() }

    private static func shouldReset(_ error: Error) -> Bool {
        if case AccountError.graph(let status, let code) = error {
            return GraphMailClient.requiresInboxDeltaReset(status: status, code: code)
        }
        if case InboxDeltaError.invalidCursor = error { return true }
        return false
    }

    private static func isOffline(_ error: Error) -> Bool {
        guard let error = error as? URLError else { return false }
        return [.notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost,
                .dnsLookupFailed, .timedOut].contains(error.code)
    }
}

private enum InboxError: LocalizedError {
    case repeatedPage, messageChanged, bodyUnavailable
    var errorDescription: String? {
        switch self {
        case .repeatedPage: "Microsoft hat dieselbe Ergebnisseite erneut geliefert. Bitte aktualisiere den Posteingang."
        case .messageChanged: "Die Nachricht hat sich geändert. Bitte aktualisiere den Posteingang."
        case .bodyUnavailable: "Dieser Nachrichtentext wurde noch nicht gespeichert. Öffne die Nachricht erneut, sobald eine Verbindung besteht."
        }
    }
}
