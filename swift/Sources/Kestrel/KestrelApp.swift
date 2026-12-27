import AppKit
import SwiftUI

@main
struct KestrelApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var state = AppState()

    var body: some Scene {
        Window("Kestrel", id: "main") {
            MainView()
                .environmentObject(state)
                .frame(minWidth: 640, minHeight: 480)
        }
        .defaultSize(width: 960, height: 700)
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Chat") { state.newChat() }
                    .keyboardShortcut("n")
                    .disabled(state.isRunning)
            }
            CommandMenu("Task") {
                Button(state.isPaused ? "Resume" : "Pause") { state.togglePause() }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                    .disabled(!state.isRunning)
                Button("Stop") { state.stop() }
                    .keyboardShortcut(".", modifiers: .command)
                    .disabled(!state.isRunning)
            }
        }

        Settings {
            SettingsView().environmentObject(state)
        }

        MenuBarExtra {
            MenuBarPopover(speech: state.speech).environmentObject(state)
        } label: {
            Image(systemName: state.isRunning ? (state.isPaused ? "pause.circle.fill" : "bird.fill") : "bird")
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
    }

    // Closing the chat window keeps Kestrel in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
