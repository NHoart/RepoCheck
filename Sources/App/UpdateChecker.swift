import AppKit
import Combine
import Foundation

/// A newer version of RepoCheck published on GitHub.
struct UpdateInfo: Identifiable {
    let version: String
    let notes: String
    let downloadURL: URL
    let pageURL: URL
    let digest: String?

    var id: String { version }

    var isDMG: Bool { downloadURL.pathExtension.lowercased() == "dmg" }
}

/// Result of a manually triggered check.
enum UpdateCheckOutcome {
    case update(UpdateInfo)
    case upToDate
    case busy
    case failed(String)
}

/// Queries the GitHub releases and reports when a newer version is available.
@MainActor
final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()

    static let automaticChecksKey = "automaticUpdateChecks"

    private static let releasesURL = URL(string: "https://api.github.com/repos/NHoart/RepoCheck/releases/latest")!
    private static let lastCheckKey = "lastUpdateCheckDate"
    private static let checkInterval: TimeInterval = 24 * 60 * 60

    @Published var availableUpdate: UpdateInfo?
    @Published private(set) var isChecking = false
    @Published var showsNoUpdate = false
    @Published var errorMessage: String?
    @Published private(set) var isInstalling = false
    @Published private(set) var downloadProgress: Double?
    @Published var installError: String?

    /// Switch from Settings (default: on).
    static var automaticChecksEnabled: Bool {
        UserDefaults.standard.object(forKey: automaticChecksKey) as? Bool ?? true
    }

    nonisolated static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// Checks at launch, but at most once per day and without an error message.
    func checkIfNeeded() async {
        guard Self.automaticChecksEnabled else { return }
        if let lastCheck = UserDefaults.standard.object(forKey: Self.lastCheckKey) as? Date,
           Date().timeIntervalSince(lastCheck) < Self.checkInterval {
            return
        }
        await check(announceResult: false)
    }

    /// Checks on demand via "Nach Updates suchen …" in the app menu.
    func checkManually() async {
        await check(announceResult: true)
    }

    /// Whether the running app can replace itself.
    func canInstall(_ update: UpdateInfo) -> Bool {
        update.isDMG
            && update.digest != nil
            && UpdateInstaller.canReplaceRunningApp(at: Bundle.main.bundleURL)
    }

    /// Downloads the update, verifies it and replaces the installed app.
    func install(_ update: UpdateInfo) async {
        guard !isInstalling else { return }
        isInstalling = true
        installError = nil
        downloadProgress = 0

        do {
            try await UpdateInstaller.install(update) { [weak self] fraction in
                guard let self else { return }
                Task { @MainActor in
                    self.downloadProgress = fraction
                }
            }
            quitForInstall()
        } catch {
            installError = error.localizedDescription
            downloadProgress = nil
        }

        isInstalling = false
    }

    /// Quits the app so the installer can replace it.
    /// `NSApp.terminate` alone is not enough: with the update sheet open
    /// AppKit ignores the request and the installer waits forever.
    private func quitForInstall() {
        NSApp.terminate(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            exit(EXIT_SUCCESS)
        }
    }

    private func check(announceResult: Bool) async {
        switch await checkForUpdates() {
        case .update(let info):
            availableUpdate = info
        case .upToDate:
            if announceResult { showsNoUpdate = true }
        case .busy:
            break
        case .failed(let message):
            if announceResult {
                errorMessage = "Die Update-Suche ist fehlgeschlagen. Bitte später erneut versuchen.\n\n\(message)"
            }
        }
    }

    /// Checks without touching the hints of the main window.
    /// Used from Settings, which shows its own status.
    func checkForUpdates() async -> UpdateCheckOutcome {
        guard !isChecking else { return .busy }
        isChecking = true
        defer { isChecking = false }

        do {
            let release = try await fetchLatestRelease()
            UserDefaults.standard.set(Date(), forKey: Self.lastCheckKey)

            if Self.isVersion(release.version, newerThan: Self.currentVersion) {
                return .update(UpdateInfo(
                    version: Self.displayVersion(release.version),
                    notes: release.notes,
                    downloadURL: release.downloadURL,
                    pageURL: release.pageURL,
                    digest: release.digest
                ))
            }
            return .upToDate
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    // MARK: - GitHub

    private struct GitHubRelease: Decodable {
        struct Asset: Decodable {
            let name: String
            let url: URL
            let digest: String?

            enum CodingKeys: String, CodingKey {
                case name
                case url = "browser_download_url"
                case digest
            }
        }

        let tagName: String
        let htmlURL: URL
        let body: String?
        let assets: [Asset]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case htmlURL = "html_url"
            case body
            case assets
        }
    }

    private struct Release {
        let version: String
        let notes: String
        let downloadURL: URL
        let pageURL: URL
        let digest: String?
    }

    private enum UpdateError: LocalizedError {
        case badResponse
        case noRelease

        var errorDescription: String? {
            switch self {
            case .badResponse:
                return "GitHub hat keine gültige Antwort geliefert."
            case .noRelease:
                return "Es gibt noch kein veröffentlichtes Release."
            }
        }
    }

    private func fetchLatestRelease() async throws -> Release {
        var request = URLRequest(url: Self.releasesURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("RepoCheck/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw UpdateError.badResponse
        }
        if http.statusCode == 404 {
            throw UpdateError.noRelease
        }
        guard http.statusCode == 200 else {
            throw UpdateError.badResponse
        }

        let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
        let dmg = release.assets.first { $0.name.lowercased() == "repocheck.dmg" }
            ?? release.assets.first { $0.name.lowercased().hasSuffix(".dmg") }

        return Release(
            version: release.tagName,
            notes: release.body ?? "",
            // Without a DMG in the release the release page stays the target.
            downloadURL: dmg?.url ?? release.htmlURL,
            pageURL: release.htmlURL,
            digest: dmg?.digest
        )
    }

    // MARK: - Versions

    /// Compares version numbers like `v1.2.0` and `1.1.0` component by component.
    nonisolated static func isVersion(_ version: String, newerThan current: String) -> Bool {
        let new = numericParts(of: version)
        let old = numericParts(of: current)

        for index in 0..<max(new.count, old.count) {
            let newPart = index < new.count ? new[index] : 0
            let oldPart = index < old.count ? old[index] : 0
            if newPart != oldPart {
                return newPart > oldPart
            }
        }
        return false
    }

    nonisolated static func displayVersion(_ version: String) -> String {
        var trimmed = version.trimmingCharacters(in: .whitespaces)
        if trimmed.lowercased().hasPrefix("v") {
            trimmed.removeFirst()
        }
        return trimmed
    }

    nonisolated private static func numericParts(of version: String) -> [Int] {
        let trimmed = displayVersion(version)
        let core = trimmed.split(separator: "-", maxSplits: 1).first.map(String.init) ?? trimmed
        return core.split(separator: ".").map { component in
            Int(component.prefix { $0.isNumber }) ?? 0
        }
    }
}
