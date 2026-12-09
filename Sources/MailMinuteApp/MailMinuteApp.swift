import AppKit
import SwiftUI

@main
struct MailMinuteApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = Workspace()

    var body: some Scene {
        Window("Mail & Minute", id: "workspace") {
            WorkspaceView(model: model)
                .environment(\.locale, Locale(identifier: "de"))
        }
        .defaultSize(width: 1110, height: 700)
        .commands {
            CommandGroup(after: .toolbar) {
                Divider()
                Button("Posteingang") { model.section = .inbox }.keyboardShortcut("1")
                Button("Kalender") { model.section = .calendar }.keyboardShortcut("2")
                Divider()
                Button("Aktualisieren") { Task { await model.load(force: true) } }.keyboardShortcut("r")
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
