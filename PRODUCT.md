# Mail & Minute for Mac

Mail & Minute is a native macOS client for people who use an Exchange Online mailbox throughout the working day. The initial workflow is to read and reply to a message, switch to the calendar, find a time for a room, and send a meeting invitation.

## First milestone

- Open directly into a usable inbox. Load message bodies on selection. Show a week of the default calendar on demand.
- Compose and reply in plain text. Display calendar invitations in the agenda with Accept, Tentative and Decline actions when applicable.
- Add guests by email address. Check a room mailbox for a proposed time, invite it as a resource, and show its response after refresh. A free slot is an observation at the time of the check.
- Make the same workflows explorable with synthetic data before connecting a work account.

## Technology decisions

Swift 6, SwiftUI, AppKit for the application lifecycle, URLSession and macOS Keychain. Microsoft Graph v1.0 supplies the Exchange semantics. One native executable and three independent Swift modules keep the startup path small. The Mac talks directly to Microsoft. Initial platform assumptions are macOS 14+, one work or school account, Exchange Online in Microsoft's global cloud and a German interface.

## Roadmap

| Milestone | Outcome | Acceptance |
| --- | --- | --- |
| Developer preview | Inbox, replies, plain-text compose, week agenda, invitations and resource requests | Contributors can build a Mac app, exercise the demo, and test the Graph contract with fixtures. Validate real invitation delivery and room acceptance in a test tenant. |
| Daily mail | Per-account SQLite cache with FTS5, delta sync per folder, drafts, attachments, search, archive and sent mail | A warm launch can open a cached message offline. Apply updates, removals and invalidated delta tokens safely. A draft survives restart. |
| Daily calendar | Day/week grid, edit/cancel, time zones, series and exceptions, room directory and attendee availability | Rescheduling a recurring occurrence updates the correct guests and room. Surface conflicts, declines and policy limits. |
| Public beta | System-browser sign-in with MSAL, managed-tenant testing, signed and notarized builds, accessibility and performance regression checks | Two independent tenants complete the workflow. VoiceOver and keyboard-only use cover compose, scheduling and account recovery. |

For the first performance baseline, measure cold launch to interactive inbox separately from first network content. Measure warm open, peak memory and scroll responsiveness against a synthetic 10,000-message mailbox on a recorded Mac model and OS version. Proposed warm-start targets after persistent caching are under one second to a usable inbox and under 100 ms to display a cached message. These are engineering targets pending measurement.

## Continuity and privacy

Graph clients receive an authenticated transport from the executable. Mail and calendar modules own endpoint formats, pagination and conversion into UI models. The account module owns credentials and HTTP error handling. The UI owns view state, navigation and synthetic demo content. Message bodies and events in the preview are kept in process memory. Switching account context clears live data. The future disk cache needs per-user identity, schema migration and a tested purge path before rollout.

The inbox uses a single list page per request. Calendar reads cover the visible week, including recurring instances returned by calendarView. For subsequent sync iterations, Graph delta provides per-folder mail changes and calendar changes over a bounded date range. [Message delta](https://learn.microsoft.com/en-us/graph/api/message-delta?view=graph-rest-1.0) · [Calendar delta](https://learn.microsoft.com/en-us/graph/api/event-delta?view=graph-rest-1.0)
