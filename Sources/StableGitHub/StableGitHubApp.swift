import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct StableGitHubApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var appState = AppState()

    var body: some Scene {
        WindowGroup {
            BrowserView()
                .environmentObject(appState)
                .frame(minWidth: 900, minHeight: 600)
                .task { await appState.startup() }
        }
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("导航") {
                Button("后退") { appState.goBack() }
                    .keyboardShortcut("[", modifiers: .command)
                    .disabled(!appState.canGoBack)
                Button("前进") { appState.goForward() }
                    .keyboardShortcut("]", modifiers: .command)
                    .disabled(!appState.canGoForward)
                Button("刷新") { appState.reload() }
                    .keyboardShortcut("r", modifiers: .command)
                Button("GitHub 首页") { appState.goHome() }
                    .keyboardShortcut("h", modifiers: [.command, .shift])
                Divider()
                Button("重新测速") { Task { await appState.runProbe() } }
                    .keyboardShortcut("t", modifiers: [.command, .shift])
            }
        }
    }
}