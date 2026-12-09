import AppKit
import AusguckKit
import SwiftUI

// Ausguck
//   Ausguck                      the app
//   APP_SNAPSHOT=<dir> Ausguck   save a PNG of every window state and Settings tab in light and dark mode, then quit
//   Ausguck --selftest           run the self-test and quit with 0 or 1 (tools/selftest.sh)
//   Ausguck --testbild           send a test picture and tone instead of the camera (see TestSignal)
//   APP_ACCENT=<id> Ausguck      run with another accent from Theme.all (UI/Theme.swift)
//   APP_GRID=1 Ausguck           draw the grid and the layout probes over the window
//   APP_MEDIA_PATH, APP_MEDIA_UUID   another media folder and volume (tests)
//
// Snapshot and self-test runs use a throwaway key and a random port. They
// never read the keychain, never open the camera, and never change settings.

@main
struct AusguckApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel(
        testing: TestSignal.setup ?? (SelfTest.requested || Snapshot.requested || TestSignal.requested
                                      ? .init(key: Pairing.makeKey()) : nil))

    var body: some Scene {
        Window("Ausguck", id: "main") {
            MainWindow()
                .environment(model)
                .themed()
                .overlay { if GridOverlay.enabled { GridOverlay() } }
                .frame(minWidth: 880, minHeight: 520)
        }
        .defaultSize(width: 1100, height: 760)
        .windowToolbarStyle(.unified)
        .commands {
            ToolbarCommands()
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Sitzung") {
                Button(model.isLive ? "Live-Sitzung stoppen" : "Live-Sitzung starten") {
                    Task { await model.toggleLive() }
                }
                .keyboardShortcut(.return)
                Button(model.micMuted ? "Mikrofon einschalten" : "Mikrofon stummschalten") {
                    Task { await model.setMicMuted(!model.micMuted) }
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                Divider()
                Button("Standbild sichern") { model.saveStill() }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(!model.isLive)
                Button("Gerät koppeln …") { model.showsPairing = true }
                    .keyboardShortcut("k", modifiers: [.command, .shift])
            }
        }

        Settings {
            SettingsView()
                .environment(model)
                .themed()
        }
        .windowResizability(.contentSize)
    }
}

/// Starts the test modes once the window exists.
private struct MainWindow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        ContentView()
            .task {
                SelfTest.runIfRequested(model: model)
                TestSignal.runIfRequested(model: model)
                Snapshot.runIfRequested(model: model, openSettings: openSettings)
            }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Started from a terminal, the process is not a foreground app yet.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    /// Closing the window ends the app, and with it camera, microphone, and remote access.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// The self-test's result becomes the exit code, after a normal quit.
    func applicationWillTerminate(_ notification: Notification) {
        if SelfTest.requested { exit(SelfTest.exitCode) }
    }
}
