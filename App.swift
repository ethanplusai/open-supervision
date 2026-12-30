import SwiftUI

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main struct OpenSupervisionApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = Supervision()
    var body: some Scene {
        Window("Open Supervision", id: "dashboard") {
            Dashboard()
                .environmentObject(model)
                .onAppear { model.start() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) {
                    _ in model.shutDown()
                }
        }
        .defaultSize(width: 1080, height: 672)
        .windowResizability(.contentMinSize)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Ask locally") { show(.chat) }.keyboardShortcut("k", modifiers: .command)
            }
            CommandGroup(after: .newItem) {
                Button(model.paused ? "Resume Monitoring" : "Pause Monitoring") { model.togglePause() }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .appSettings) {
                Button("Agent Settings…") { show(.agents) }.keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(replacing: .help) { Button("How Monitoring Works") { show(.agents) } }
        }
        MenuBarExtra {
            Button("Open Supervision") { show(.monitor) }
            Text(model.status)
            if model.checked != nil {
                Text("\(model.report.actions) tool calls  ·  \(model.report.sessions) sessions")
            }
            Divider()
            Button("Review recent alerts (\(model.pending.count))") {
                model.setScope(.recent)
                show(.review)
            }
            Button("Activity") { show(.activity) }
            Button("Ask locally") { show(.chat) }
            Divider()
            Button(model.paused ? "Resume Monitoring" : "Pause Monitoring") { model.togglePause() }
            Button("Quit Open Supervision") { NSApp.terminate(nil) }.keyboardShortcut("q")
        } label: {
            let icon =
                model.paused
                ? "pause.circle"
                : model.failure != nil ? "exclamationmark.triangle" : model.pending.isEmpty ? "eye" : "flag.fill"
            Label("Open Supervision", systemImage: icon)
        }
    }
    @Environment(\.openWindow) private var openWindow
    func show(_ page: Page) {
        model.visit(page)
        openWindow(id: "dashboard")
        NSApp.activate(ignoringOtherApps: true)
    }
}
