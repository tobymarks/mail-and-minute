// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MailMinute",
    defaultLocalization: "de",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "MailMinute", targets: ["MailMinuteApp"])],
    targets: [
        .target(name: "MailMinuteAccount"),
        .target(name: "MailMinuteMail"),
        .target(name: "MailMinuteCalendar"),
        .systemLibrary(name: "CSQLite"),
        .target(name: "MailMinuteStore", dependencies: ["CSQLite", "MailMinuteMail"]),
        .executableTarget(
            name: "MailMinuteApp",
            dependencies: ["MailMinuteAccount", "MailMinuteMail", "MailMinuteCalendar", "MailMinuteStore"]
        ),
        .testTarget(name: "MailMinuteAccountTests", dependencies: ["MailMinuteAccount"]),
        .testTarget(name: "MailMinuteMailTests", dependencies: ["MailMinuteMail"]),
        .testTarget(name: "MailMinuteCalendarTests", dependencies: ["MailMinuteCalendar"]),
        .testTarget(name: "MailMinuteStoreTests", dependencies: ["MailMinuteStore", "MailMinuteMail"]),
        .testTarget(name: "MailMinuteAppTests", dependencies: ["MailMinuteApp", "MailMinuteStore", "MailMinuteMail", "MailMinuteAccount"])
    ]
)
