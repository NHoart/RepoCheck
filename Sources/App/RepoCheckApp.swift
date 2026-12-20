import AppKit
import Darwin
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
    /// Holds the single-instance lock for the whole run of the app.
    private static var instanceLockFD: Int32 = -1

    /// Path of the lock file in `~/Library/Application Support/RepoCheck`.
    private static let instanceLockPath: String = {
        let dir = SharedStore.fallbackDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("instance.lock").path
    }()

    /// Takes a non-blocking exclusive lock. Returns false when another
    /// RepoCheck process already holds it. The LaunchAgent starts the binary
    /// directly, so macOS LaunchServices does not stop a second start.
    private static func acquireInstanceLock() -> Bool {
        let fd = open(instanceLockPath, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { return true }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            return false
        }
        instanceLockFD = fd
        return true
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        guard Self.acquireInstanceLock() else {
            // Another RepoCheck already runs: bring it to the front and stop
            // this second process before it opens a window.
            let me = ProcessInfo.processInfo.processIdentifier
            let bundleID = Bundle.main.bundleIdentifier ?? "com.repocheck.app"
            if let existing = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .first(where: { $0.processIdentifier != me }) {
                existing.activate(options: [.activateAllWindows])
            }
            exit(0)
        }
    }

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
