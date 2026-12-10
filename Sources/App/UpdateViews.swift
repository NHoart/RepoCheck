import AppKit
import SwiftUI

/// Menu item for the app menu. It brings the main window up first, because
/// the result is shown there even when the window was closed before.
struct CheckForUpdatesCommand: View {
    @ObservedObject private var checker = UpdateChecker.shared
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Nach Updates suchen …") {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: RepoCheckApp.mainWindowID)
            Task { await checker.checkManually() }
        }
        .disabled(checker.isChecking)
    }
}

/// Attaches the update hint to the window and triggers the check at launch.
struct UpdateCheckModifier: ViewModifier {
    @ObservedObject private var checker = UpdateChecker.shared

    func body(content: Content) -> some View {
        content
            .task { await checker.checkIfNeeded() }
            .sheet(item: $checker.availableUpdate) { update in
                UpdateSheet(update: update)
            }
            .alert("Keine Updates", isPresented: $checker.showsNoUpdate) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Du nutzt bereits die neueste Version (\(UpdateChecker.currentVersion)).")
            }
            .alert(
                "Update-Suche fehlgeschlagen",
                isPresented: Binding(
                    get: { checker.errorMessage != nil },
                    set: { if !$0 { checker.errorMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(checker.errorMessage ?? "")
            }
    }
}

struct UpdateSheet: View {
    let update: UpdateInfo

    @ObservedObject private var checker = UpdateChecker.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Update verfügbar")
                .font(.title2.bold())

            Text("Version \(update.version) ist verfügbar – du nutzt \(UpdateChecker.currentVersion).")
                .font(.callout)
                .foregroundStyle(.secondary)

            if !update.notes.isEmpty {
                ScrollView {
                    Text((try? AttributedString(markdown: update.notes)) ?? AttributedString(update.notes))
                        .font(.callout)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 180)
            }

            Link("Release-Seite auf GitHub öffnen", destination: update.pageURL)
                .font(.footnote)

            if let error = checker.installError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if checker.canInstall(update) {
                Text("RepoCheck lädt die neue Version, ersetzt die installierte App und startet neu.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Button("Später") { dismiss() }
                    .disabled(checker.isInstalling)

                Spacer()

                if checker.isInstalling {
                    if let progress = checker.downloadProgress {
                        ProgressView(value: progress)
                            .frame(width: 180)
                        Text("Lade … \(Int(progress * 100)) %")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                        Text("Installiere …")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                } else if checker.canInstall(update) {
                    Button("Installieren und neu starten") {
                        Task { await checker.install(update) }
                    }
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button("Herunterladen") {
                        openURL(update.downloadURL)
                        dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: 460)
    }
}
