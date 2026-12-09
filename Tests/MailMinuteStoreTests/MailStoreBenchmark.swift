import Foundation
import MailMinuteMail
import MailMinuteStore
import Testing

struct MailStoreBenchmark {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MAIL_MINUTE_BENCHMARK"] == "1"))
    func warmOpenAndSearchTenThousandMessages() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let namespace = UUID()
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = ContinuousClock()
        do {
            let store = try MailStore(namespace: namespace, baseDirectory: root)
            var cursor: URL?
            for page in 0..<100 {
                let changes = (0..<100).map { offset -> InboxDeltaChange in
                    let i = page * 100 + offset
                    let subject = i.isMultiple(of: 100) ? "Zeitplan der Lieferung" : "Werkstattbericht \(i)"
                    return .upsert(MailSummary(id: String(i), subject: subject, senderName: "Werkstatt",
                                               senderAddress: "team@example.org", receivedAt: Date(timeIntervalSince1970: Double(i)),
                                               preview: "Synthetische Nachricht", isRead: true, changeKey: "v1"))
                }
                let url = URL(string: "https://graph.microsoft.com/v1.0/me/mailFolders/inbox/messages/delta?fixture=\(page)")!
                try await store.apply(InboxDeltaPage(changes: changes, cursor: page == 99 ? .delta(url) : .next(url)), expected: cursor)
                cursor = url
            }
        }

        // Reopen the persisted database each iteration. OS filesystem caches are warm.
        var openTimes: [Duration] = [], searchTimes: [Duration] = []
        for _ in 0..<21 {
            let start = clock.now
            let store = try MailStore(namespace: namespace, baseDirectory: root)
            let page = try await store.list()
            let opened = clock.now
            let matches = try await store.list(query: "zeit liefer")
            let searched = clock.now
            openTimes.append(start.duration(to: opened))
            searchTimes.append(opened.duration(to: searched))
            #expect(page.count == 50 && page.first?.id == "9999")
            #expect(matches.count == 50 && matches.first?.id == "9900")
        }
        let openMedian = openTimes.sorted()[10].formatted(.units(allowed: [.milliseconds], fractionalPart: .show(length: 3)))
        let searchMedian = searchTimes.sorted()[10].formatted(.units(allowed: [.milliseconds], fractionalPart: .show(length: 3)))
        print("10,000 summaries, 21 iterations (median): reopen + first 50 = \(openMedian); FTS first 50 = \(searchMedian)")
    }
}
