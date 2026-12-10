import AppKit
import SwiftUI
import UserNotifications

@main
struct RepoCheckApp: App {
    static let mainWindowID = "main"

    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("RepoCheck", id: Self.mainWindowID) {
            ContentView()
                .environmentObject(model)
                .modifier(UpdateCheckModifier())
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                .onOpenURL { url in
                    model.openURL(url)
                }
        }
        .defaultSize(width: 1040, height: 660)
        .handlesExternalEvents(matching: ["*"])
        .commands {
            CommandGroup(after: .appInfo) {
                CheckForUpdatesCommand()
            }
            CommandGroup(after: .newItem) {
                Button("Quelle hinzufügen …") {
                    NotificationCenter.default.post(name: .repocheckAddSource, object: nil)
                }
                .keyboardShortcut("n", modifiers: [.command])
            }
            CommandGroup(after: .toolbar) {
                Button("Jetzt aktualisieren") {
                    Task { await model.refresh() }
                }
                .keyboardShortcut("r", modifiers: [.command])
            }
            SettingsCommands()
        }

        Settings {
            SettingsView()
                .environmentObject(model)
        }
    }
}

/// Always gives the app menu a working "Einstellungen …" item with ⌘, –
/// even when the app was started by the LaunchAgent and has no Settings item
/// from the default menu.
struct SettingsCommands: Commands {
    @Environment(\.openSettings) private var openSettings

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Einstellungen …") {
                NSApp.activate(ignoringOtherApps: true)
                openSettings()
            }
            .keyboardShortcut(",", modifiers: [.command])
        }
    }
}

extension Notification.Name {
    static let repocheckAddSource = Notification.Name("repocheck.addSource")
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self

        // Clean up leftovers of interrupted update runs in the background.
        Task.detached(priority: .utility) {
            UpdateInstaller.cleanUpStaleData()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        guard let raw = response.notification.request.content.userInfo["url"] as? String,
              let url = URL(string: raw) else { return }
        _ = await MainActor.run {
            NSWorkspace.shared.open(url)
        }
    }
}
