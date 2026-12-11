# Mail & Minute for Mac

Mail & Minute is a native macOS client for people who use an Exchange Online mailbox throughout the working day. The initial workflow is to read and reply to a message, switch to the calendar, find a time for a room, and send a meeting invitation.

## First milestone

- Open directly into a usable inbox. Load message bodies on selection. Show a week of the default calendar on demand.
- Compose and reply in plain text. Display calendar invitations in the agenda with Accept, Tentative and Decline actions when applicable.
- Add guests by email address. Check a room mailbox for a proposed time, invite it as a resource, and show its response after refresh. A free slot is an observation at the time of the check.
- Make the same workflows explorable with synthetic data before connecting a work account.

## Technology decisions

Swift 6, SwiftUI, AppKit for the application lifecycle, URLSession and macOS Keychain. Microsoft Graph v1.0 supplies the Exchange semantics. Sign-in uses the OAuth 2.0 authorization code flow with PKCE in the macOS web authentication session and a multitenant registration owned by the project, as other mail clients with their own Microsoft registration do. MSAL with Microsoft's broker remains an option if device-bound Conditional Access requires it. One native executable and four Swift modules keep the startup path small. The Mac talks directly to Microsoft. Initial platform assumptions are macOS 14+, one work or school account, Exchange Online in Microsoft's global cloud and a German interface.

## Roadmap

| Milestone | Outcome | Acceptance |
| --- | --- | --- |
| Developer preview | Inbox, replies, plain-text compose, week agenda, invitations and resource requests | Contributors can build a Mac app, exercise the demo, and test the Graph contract with fixtures. Validate real invitation delivery and room acceptance in a test tenant. |
| Offline inbox (implemented) | Per-session SQLite summaries, previously opened bodies, FTS5 search and Graph inbox delta | Restart offline, find a message by body text, resume an interrupted refresh and remove deleted messages. |
| Daily mail | Drafts, attachments, archive and sent mail; extend delta tracking to additional folders | A draft survives restart. Moving a message updates both affected folders. |
| Daily calendar | Day/week grid, edit/cancel, time zones, series and exceptions, room directory and attendee availability | Rescheduling a recurring occurrence updates the correct guests and room. Surface conflicts, declines and policy limits. |
| Public beta | Published multitenant registration (browser sign-in implemented), verified publisher, managed-tenant testing including Conditional Access, signed and notarized builds, accessibility and performance regression checks | Two independent tenants complete the workflow. VoiceOver and keyboard-only use cover compose, scheduling and account recovery. |

The store benchmark uses a generated 10,000-message inbox. Run `MAIL_MINUTE_BENCHMARK=1 swift test -c release --filter warmOpenAndSearchTenThousandMessages`. In a local release build on an Apple M3 with macOS 27.2.1 and Swift 6.4.2, the median of 21 samples with a warm filesystem cache was 2.6 ms to reopen the database and read the first 50 summaries, and 0.35 ms to run a prefix search and read its first 50 matches. Full application startup, peak memory and scroll responsiveness are separate measurements still to collect.

## Continuity and privacy

Graph clients receive an authenticated transport from the executable. Mail and calendar modules own endpoint formats, pagination and conversion into UI models. The account module owns credentials and HTTP error handling. The UI owns view state, navigation and synthetic demo content. The store owns inbox rows, downloaded message bodies, the FTS5 index and the cursor for the last committed Graph page. A changed message version invalidates its cached body. During a full resync, previously seen messages remain available until the final page reconciles removals.

The Keychain stores a new random cache identifier alongside the refresh token on interactive sign-in. Token rotation preserves the identifier. On restart a matching Keychain session authorizes opening the database offline. Signing out erases that session's cache. Demo mail and calendar events stay in memory. Calendar reads cover the displayed week. [Message delta](https://learn.microsoft.com/en-us/graph/api/message-delta?view=graph-rest-1.0) · [SQLite FTS5](https://www.sqlite.org/fts5.html)
