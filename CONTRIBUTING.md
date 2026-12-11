# Contributing to Mail & Minute

The roadmap tracks the workflows we want to support. Open a GitHub issue for a proposed change, or send a focused pull request with a short description of the user-visible behavior. Reports in English or German are welcome. [Roadmap](PRODUCT.md) · [GitHub issues](https://github.com/tobymarks/mail-and-minute/issues)

## Development

1. Build on a Mac with a Swift 6 toolchain. Open the root `Package.swift` in Xcode or use `swift build --product MailMinute`.
2. Run `swift test`. For Graph behavior, inject a transport that returns a synthetic response and verify the resulting request and state.
3. Run `./Scripts/build-app.sh` and then `open '.build/Mail & Minute.app'` to try the workflow as a user would. Include the macOS and Swift versions when reporting issues.

To report a mail or calendar bug, use synthetic names, addresses, message bodies, tenant IDs and event IDs. Keep access tokens, refresh tokens, sign-in codes and mailbox captures private.

## Good first contributions

- Add accessibility coverage for navigating the inbox and agenda by keyboard.
- Design an attachment list with a synthetic Graph fixture and a deliberate download action.
- Prototype a repeatable startup and scroll benchmark using a generated mailbox.

For live validation, use a test tenant with your own app registration. Send a message to another test mailbox and reply from it. Create a meeting with a resource mailbox, check delivery and refresh after Exchange processes the room. Record the expected and observed behavior, including a declined room request and a timezone boundary. [Register your own app](docs/microsoft-365.md#use-your-own-registration)
