import Foundation
import MailMinuteCalendar
import MailMinuteMail

enum Demo {
    static func mail(now: Date) -> [MailDetail] {
        let examples = [
            ("Nora Winter", "nora@example.org", "Entwürfe für die Ausstellung", "Die ersten Druckbögen sind da. Hast du am Donnerstag Zeit für einen Blick ins Atelier?", "Hallo,\n\ndie ersten Druckbögen sind da. Auf Naturpapier wirken die dunklen Flächen viel ruhiger als auf dem Bildschirm.\n\nHast du am Donnerstag Zeit für einen Blick ins Atelier? Wir könnten die drei Varianten nebeneinander auslegen und gemeinsam entscheiden.\n\nViele Grüße\nNora"),
            ("Anton Berg", "anton@example.org", "Welcher Raum passt für Donnerstag?", "Für die große Runde wäre das Studio am Fenster ideal.", "Guten Morgen,\n\nfür die große Runde wäre das Studio am Fenster ideal. Du kannst es unter studio@example.org anfragen.\n\nDanke dir!\nAnton"),
            ("Mina Roth", "mina@example.org", "Notizen aus der Werkstatt", "Ich habe die Ergebnisse vom letzten Treffen zusammengefasst.", "Hallo zusammen,\n\nwir haben uns für das kleinere Format entschieden. Der nächste Probedruck ist für Freitag geplant.\n\nMina"),
            ("Jan Vogel", "jan@example.org", "Die Schlüssel sind da", "Du kannst den zweiten Satz morgen im Büro abholen.", "Hallo,\n\nder zweite Schlüsselsatz liegt im Büro bereit. Ich bin morgen ab neun da.\n\nJan")
        ]
        return examples.enumerated().map { index, item in
            let summary = MailSummary(id: "sample-\(index)", subject: item.2, senderName: item.0,
                                      senderAddress: item.1, receivedAt: now.addingTimeInterval(-Double(index * 4500 + 420)),
                                      preview: item.3, isRead: index > 1)
            return MailDetail(summary: summary, body: item.4, recipients: ["demo@example.org"])
        }
    }

    static func events(now: Date, calendar: Calendar) -> [CalendarEvent] {
        let today = calendar.startOfDay(for: now)
        let morning = calendar.date(bySettingHour: 10, minute: 0, second: 0, of: today) ?? today
        let afternoon = calendar.date(bySettingHour: 14, minute: 30, second: 0, of: today) ?? today
        return [
            CalendarEvent(id: "sample-event-1", subject: "Werkstattrunde", start: morning,
                          end: morning.addingTimeInterval(2700), location: "Studio am Fenster",
                          roomResponse: "accepted", canRespond: true, responseStatus: .notResponded,
                          organizer: "Nora Winter", guests: ["Anton Berg", "Demokonto"],
                          notesPreview: "Wir besprechen die neuen Druckbögen und verteilen die Aufgaben für den Probedruck."),
            CalendarEvent(id: "sample-event-2", subject: "Sichtung der Druckbögen", start: afternoon,
                          end: afternoon.addingTimeInterval(3600), location: "Atelier")
        ]
    }
}
