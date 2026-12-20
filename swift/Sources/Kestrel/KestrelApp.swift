import AppKit
import SwiftUI

@main
struct KestrelApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var state = AppState()

    var body: some Scene {
        Window("Kestrel", id: "main") {
            ChatView(speech: state.speech, permissions: state.permissions)
                .environmentObject(state)
                .frame(minWidth: 380, minHeight: 480)
        }
        .defaultSize(width: 440, height: 640)

        Settings {
            SettingsView().environmentObject(state)
        }

        MenuBarExtra {
            MenuContent().environmentObject(state)
        } label: {
            Image(systemName: state.isRunning ? "stop.circle.fill" : "bird")
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
    }

    // Closing the chat window keeps Kestrel in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
