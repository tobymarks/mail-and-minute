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
        .executableTarget(
            name: "MailMinuteApp",
            dependencies: ["MailMinuteAccount", "MailMinuteMail", "MailMinuteCalendar"]
        ),
        .testTarget(name: "MailMinuteAccountTests", dependencies: ["MailMinuteAccount"]),
        .testTarget(name: "MailMinuteMailTests", dependencies: ["MailMinuteMail"]),
        .testTarget(name: "MailMinuteCalendarTests", dependencies: ["MailMinuteCalendar"]),
        .testTarget(name: "MailMinuteAppTests", dependencies: ["MailMinuteApp"])
    ]
)
