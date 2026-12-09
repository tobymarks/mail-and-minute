import Foundation

extension GraphMailClient {
    /// Fetches exactly one Inbox delta page. Persist its changes before advancing the cursor.
    /// On a sparse update, the caller can identify its transport's item-not-found errors.
    public func inboxDelta(
        from link: URL? = nil,
        isMissingMessage: @Sendable (any Error) -> Bool = { _ in false }
    ) async throws -> InboxDeltaPage {
        try Task.checkCancellation()
        let url: URL
        if let link {
            guard isInboxDeltaLink(link) else { throw InboxDeltaError.invalidCursor }
            url = link
        } else {
            url = Self.base.appendingPathComponent("mailFolders/inbox/messages/delta").appending(queryItems: [
                URLQueryItem(name: "$select", value: Self.summaryFields),
                URLQueryItem(name: "$orderby", value: "receivedDateTime desc")
            ])
        }
        var request = URLRequest(url: url)
        request.setValue(Self.immutableID + ", odata.maxpagesize=50", forHTTPHeaderField: "Prefer")
        let data = try await transport(request)
        try Task.checkCancellation()
        let page = try Self.decoder().decode(DeltaResponse.self, from: data)
        let cursor: InboxDeltaCursor
        switch (page.nextLink, page.deltaLink) {
        case (let next?, nil) where isInboxDeltaLink(next) && next != url: cursor = .next(next)
        case (nil, let delta?) where isInboxDeltaLink(delta): cursor = .delta(delta)
        default: throw InboxDeltaError.invalidPage
        }

        var changes: [InboxDeltaChange] = []
        changes.reserveCapacity(page.value.count)
        for item in page.value {
            try Task.checkCancellation()
            switch item {
            case .complete(let summary): changes.append(.upsert(summary))
            case .removed(let id): changes.append(.remove(id))
            case .sparse(let id):
                let change = try await fetchInboxChange(id: id, isMissingMessage: isMissingMessage)
                changes.append(change)
            }
        }
        try Task.checkCancellation()
        return InboxDeltaPage(changes: changes, cursor: cursor)
    }

    /// Only classify the HTTP error of a delta request. Other 4xx responses can require user action.
    public static func requiresInboxDeltaReset(status: Int, code: String?) -> Bool {
        if status == 410 { return true }
        let missingState = ["syncstatenotfound", "errorsyncstatenotfound"]
        return (400..<500).contains(status) && missingState.contains(code?.lowercased() ?? "")
    }

    private func fetchInboxChange(
        id: String, isMissingMessage: @Sendable (any Error) -> Bool
    ) async throws -> InboxDeltaChange {
        let url = try messageURL(id, inboxOnly: true).appending(queryItems: [
            URLQueryItem(name: "$select", value: Self.summaryFields)
        ])
        var request = URLRequest(url: url)
        request.setValue(Self.immutableID, forHTTPHeaderField: "Prefer")
        let data: Data
        do {
            data = try await transport(request)
        } catch {
            try Task.checkCancellation()
            if error is CancellationError { throw error }
            if isMissingMessage(error) { return .remove(id) }
            throw InboxDeltaError.summaryUnavailable(error)
        }
        try Task.checkCancellation()
        let message = try Self.decoder().decode(GraphMessage.self, from: data)
        guard message.id == id else { throw InboxDeltaError.invalidPage }
        return .upsert(message.summary)
    }

    private func isInboxDeltaLink(_ url: URL) -> Bool {
        guard (try? validatedPageURL(url)) != nil,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        // Graph may resolve “inbox” to an opaque folder ID or use OData's mailFolders('id') notation.
        // Inspect the destination, never rebuild the opaque continuation URL.
        let path = parts.percentEncodedPath.split(separator: "/").map {
            ($0.removingPercentEncoding ?? String($0)).lowercased()
        }
        let actions = ["delta", "delta()", "microsoft.graph.delta", "microsoft.graph.delta()"]
        guard let action = path.last, actions.contains(action), path.dropLast().last == "messages" else { return false }
        let folder = path.dropLast(2)
        let namedFolder = folder.dropLast().last == "mailfolders"
        let keyedFolder = folder.last.map { $0.hasPrefix("mailfolders('") && $0.hasSuffix("')") } ?? false
        guard namedFolder || keyedFolder else { return false }
        return parts.queryItems?.contains(where: { item in
            ["$skiptoken", "$deltatoken"].contains(item.name.lowercased()) && item.value?.isEmpty == false
        }) == true
    }
}

private struct DeltaResponse: Decodable {
    let value: [DeltaRecord]
    let nextLink: URL?
    let deltaLink: URL?

    enum CodingKeys: String, CodingKey {
        case value
        case nextLink = "@odata.nextLink"
        case deltaLink = "@odata.deltaLink"
    }
}

private enum DeltaRecord: Decodable {
    case complete(MailSummary)
    case removed(String)
    case sparse(String)

    private enum Keys: String, CodingKey {
        case id, subject, from, receivedDateTime, bodyPreview, isRead
        case removed = "@removed"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Keys.self)
        let id = try values.decode(String.self, forKey: .id)
        guard !id.isEmpty else { throw InboxDeltaError.invalidPage }
        if values.contains(.removed) {
            struct Removal: Decodable { let reason: String? }
            _ = try values.decode(Removal.self, forKey: .removed)
            self = .removed(id)
            return
        }
        // Explicit null clears a nullable property. Absent properties in a delta are unknown.
        let fields: [Keys] = [.subject, .from, .receivedDateTime, .bodyPreview, .isRead]
        if fields.allSatisfy(values.contains) {
            self = .complete(try GraphMessage(from: decoder).summary)
        } else {
            self = .sparse(id)
        }
    }
}
