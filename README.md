# Mail & Minute for Mac

An open-source native macOS mail and calendar client for Microsoft 365. The developer preview opens with a German-language demo inbox. Read a message, reply, then switch to the calendar and request a room. Connecting an Exchange Online work or school account enables the same workflows against Microsoft Graph.

## Run on your Mac

You need macOS 14 or later and a Swift 6 toolchain with the macOS SDK (Xcode 16 or newer). Clone the repository and build the app.

```sh
git clone https://github.com/tobymarks/mail-and-minute.git
cd mail-and-minute
./Scripts/build-app.sh
open '.build/Mail & Minute.app'
```

Open `Package.swift` in Xcode to work on the project. Its SwiftPM executable product is `MailMinute`. Run `swift test` for offline tests. The packaging script produces a locally signed app for the Mac that builds it. A downloadable notarized release is a later milestone.

## Try it in two minutes

1. Select the first message and choose **Antworten**. Sending in **Demokonto** simulates delivery and stays on your Mac.
2. Press **⌘2** to view the current calendar week. Select **Werkstattrunde** to try responding to an invitation.
3. Press **⌘N** in the calendar. Specify guests and a room such as `studio@example.org`. Check availability and create the event. Refresh a connected calendar with **⌘R** to see a room's response.
4. Press **⌘1** to return to the inbox. Search for `Druckbögen` to find matching demo messages.

Demo content stays in memory and resets on restart. A connected inbox lists the most recent 50 local results first and fetches message bodies on demand. Messages display as plain text. Opening a message preserves its server read status. The calendar loads recurring occurrences in the displayed week. Invitations are answered from the agenda. A free/busy check gives the current schedule. Exchange processes the room request and may accept or decline it.

## Reading and searching offline

After the first sync, the inbox opens from a local SQLite database. Search matches word prefixes in subjects, senders, previews and previously downloaded message bodies. Open a message once while connected to read its full text offline. The calendar, sending and invitations require a connection.

The first sync downloads inbox summaries in pages. Later syncs apply additions, edits and removals. Each page is committed with its Graph continuation so the next launch can resume an interrupted sync. The app checks for changes while active, about every two minutes. Press **⌘R** to refresh immediately. During a network failure the inbox shows the last available local data.

Live mail is stored in a user-private directory under `~/Library/Application Support/Mail & Minute/MailCache/` and excluded from normal macOS backups. The SQLite database stores mail as readable data for the signed-in macOS user. The refresh token stays in Keychain. Signing out removes the current mailbox cache and its search index. Each interactive sign-in starts a separate cache, including two sign-ins using the same Entra registration.

## Connect Microsoft 365

Use a work or school account with an Exchange Online mailbox in Microsoft's worldwide cloud.

1. Choose **Demokonto → Konto verbinden** at the bottom of the sidebar, then **Mit Microsoft anmelden**. Microsoft's sign-in page opens in a browser window provided by macOS. Password and multifactor prompts stay with Microsoft.
2. If your organization requires an administrator's approval, Microsoft refuses the first sign-in. Mail & Minute then offers an approval link for your IT. [Information for IT administrators](docs/microsoft-365.md#for-it-administrators)
3. The inbox switches to live data after sign-in. Sending a message, replying to an invitation or inviting a room now acts on the signed-in mailbox. Use a test recipient and a test room for the first run. **Konto verwalten → Abmelden** removes the local session.

The project's Microsoft registration is being set up. Until the app ships with its client ID, sign in through an app registration in your own tenant. [Register your own app](docs/microsoft-365.md#use-your-own-registration) · [Permissions and sign-in flow](docs/microsoft-365.md)

## Architecture and project status

| Module | Responsibility |
| --- | --- |
| MailMinuteApp | SwiftUI workspace, AppKit lifecycle, compose and scheduling forms, in-memory state, synthetic demo |
| MailMinuteAccount | Browser sign-in with PKCE, Keychain refresh token storage and authenticated HTTPS transport |
| MailMinuteMail | Inbox delta pages, on-demand plain-text messages, compose and threaded replies |
| MailMinuteStore | Per-session SQLite inbox, FTS5 search, cached bodies and atomic sync checkpoints |
| MailMinuteCalendar | Agenda, invitations, room schedule checks, resource responses and RSVP |

The preview has a single inbox and default calendar. Offline drafts, attachments, other mail folders, directory-based room selection, event editing and signed public distribution are planned. The app talks directly to Microsoft. Tests use synthetic data and exercise protocol behavior locally. Real delivery, room processing and tenant-specific consent still require a test in a configured tenant. [Product decisions and roadmap](PRODUCT.md) · [Contributing](CONTRIBUTING.md)

Microsoft documents how the server processes sends, creates recurring calendar views and forwards invitations to resource mailboxes. [Send mail](https://learn.microsoft.com/en-us/graph/api/user-sendmail?view=graph-rest-1.0) · [Calendar view](https://learn.microsoft.com/en-us/graph/api/user-list-calendarview?view=graph-rest-1.0) · [Create an event](https://learn.microsoft.com/en-us/graph/api/user-post-events?view=graph-rest-1.0) · [Room availability](https://learn.microsoft.com/en-us/graph/api/calendar-getschedule?view=graph-rest-1.0)

## License

MIT. [License text](LICENSE)
