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
4. Press **⌘1** to return to the inbox.

Demo content resets on restart. The preview loads the most recent 50 inbox items first and fetches each body when opened. Messages display as plain text. Opening a message preserves its server read status. The calendar loads recurring occurrences in the displayed week. Invitations are answered from the agenda. A free/busy check gives the current schedule. Exchange processes the room request and may accept or decline it.

## Connect a development tenant

Use a work or school account with an Exchange Online mailbox in the worldwide Microsoft cloud.

1. In the Microsoft Entra admin center, open **App registrations → New registration**. Select the supported organizational account type for your installation. Record the **Application (client) ID** and, for a single-tenant registration, the **Directory (tenant) ID**.
2. Under **Authentication**, enable **Allow public client flows**. The preview uses device authorization. It needs the public client ID only.
3. Under **API permissions**, configure delegated Microsoft Graph permissions `Mail.Read`, `Mail.Send` and `Calendars.ReadWrite`. Mail & Minute also requests `offline_access` to renew the user's session. Tenant policy determines whether an administrator must consent or approve sign-in.
4. In Mail & Minute, choose **Demokonto → Konto verbinden** using the account button at the bottom of the sidebar. Enter the client ID. Enter the directory ID for a single-tenant app, or leave it empty for a multitenant registration. Start sign-in, open the Microsoft page presented by the app and enter the displayed code there.
5. The inbox switches to live data after sign-in. Sending a message, replying to an invitation or inviting a room now acts on the signed-in mailbox. Use a test recipient and a test room for the first run. **Konto verwalten → Abmelden** removes the local session.

Device authorization can be blocked by an organization's Conditional Access policy. A registered desktop app with system-browser authentication is on the beta roadmap. [Microsoft device authorization](https://learn.microsoft.com/en-us/entra/identity-platform/v2-oauth2-device-code) · [Conditional Access authentication flows](https://learn.microsoft.com/en-us/entra/identity/conditional-access/concept-authentication-flows)

## Architecture and project status

| Module | Responsibility |
| --- | --- |
| MailMinuteApp | SwiftUI workspace, AppKit lifecycle, compose and scheduling forms, in-memory state, synthetic demo |
| MailMinuteAccount | Delegated sign-in, Keychain refresh token storage and authenticated HTTPS transport |
| MailMinuteMail | Inbox paging, on-demand plain-text messages, compose and threaded replies |
| MailMinuteCalendar | Agenda, invitations, room schedule checks, resource responses and RSVP |

The preview has a single inbox and default calendar. Persistent offline storage, attachments, other mail folders, full-text search, directory-based room selection, event editing, and signed public distribution are planned. The app talks directly to Microsoft. Tests use synthetic data and exercise protocol behavior locally. Real delivery, room processing and tenant-specific consent still require a test in a configured tenant. [Product decisions and roadmap](PRODUCT.md) · [Contributing](CONTRIBUTING.md)

Microsoft documents how the server processes sends, creates recurring calendar views and forwards invitations to resource mailboxes. [Send mail](https://learn.microsoft.com/en-us/graph/api/user-sendmail?view=graph-rest-1.0) · [Calendar view](https://learn.microsoft.com/en-us/graph/api/user-list-calendarview?view=graph-rest-1.0) · [Create an event](https://learn.microsoft.com/en-us/graph/api/user-post-events?view=graph-rest-1.0) · [Room availability](https://learn.microsoft.com/en-us/graph/api/calendar-getschedule?view=graph-rest-1.0)

## License

MIT. [License text](LICENSE)
