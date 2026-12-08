// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Postfach",
    defaultLocalization: "de",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Postfach", targets: ["PostfachApp"])],
    targets: [
        .target(name: "PostfachAccount"),
        .target(name: "PostfachMail"),
        .target(name: "PostfachCalendar"),
        .executableTarget(
            name: "PostfachApp",
            dependencies: ["PostfachAccount", "PostfachMail", "PostfachCalendar"]
        ),
        .testTarget(name: "PostfachAccountTests", dependencies: ["PostfachAccount"]),
        .testTarget(name: "PostfachMailTests", dependencies: ["PostfachMail"]),
        .testTarget(name: "PostfachCalendarTests", dependencies: ["PostfachCalendar"]),
        .testTarget(name: "PostfachAppTests", dependencies: ["PostfachApp"])
    ]
)
