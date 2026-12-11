import CryptoKit
import Foundation
import Security

/// Downloads the release DMG, verifies checksum and signature and replaces the installed app.
enum UpdateInstaller {
    private static let bundleID = "com.repocheck.app"

    private struct InstallError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Cleans up leftovers of interrupted update runs: downloaded images,
    /// unpacked apps and staging and backup bundles. As long as an installer
    /// is running (lock with a live PID), everything stays untouched.
    nonisolated static func cleanUpStaleData() {
        let fm = FileManager.default
        let lock = fm.temporaryDirectory.appendingPathComponent("RepoCheckUpdate.lock", isDirectory: true)
        let lockPID = (try? String(contentsOf: lock.appendingPathComponent("pid"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if let lockPID, let pid = pid_t(lockPID), pid > 0,
           kill(pid, 0) == 0 || errno == EPERM {
            return
        }

        if let entries = try? fm.contentsOfDirectory(at: fm.temporaryDirectory, includingPropertiesForKeys: nil) {
            for entry in entries where entry.lastPathComponent.hasPrefix("RepoCheckUpdate-") {
                try? fm.removeItem(at: entry)
            }
        }

        // Only delete backups when the installed app still exists.
        let appURL = Bundle.main.bundleURL
        let parent = appURL.deletingLastPathComponent()
        if let entries = try? fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil) {
            for entry in entries {
                let name = entry.lastPathComponent
                if name.hasPrefix(".RepoCheck-update-") {
                    try? fm.removeItem(at: entry)
                } else if name.hasPrefix(".RepoCheck-backup-"), fm.fileExists(atPath: appURL.path) {
                    try? fm.removeItem(at: entry)
                }
            }
        }

        if fm.fileExists(atPath: lock.path) {
            try? fm.removeItem(at: lock)
        }
    }

    /// Only apps under /Applications or ~/Applications may replace themselves.
    nonisolated static func canReplaceRunningApp(at appURL: URL) -> Bool {
        // In a sandbox no helper process can be started for the swap.
        guard ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] == nil else {
            return false
        }

        let path = appURL.path
        guard path.hasSuffix(".app") else { return false }
        guard !path.contains("/AppTranslocation/") else { return false }
        guard path.hasPrefix("/Applications/") || path.hasPrefix(NSHomeDirectory() + "/Applications/") else {
            return false
        }
        return FileManager.default.isWritableFile(atPath: appURL.deletingLastPathComponent().path)
    }

    static func install(_ update: UpdateInfo, progress: @escaping @Sendable (Double?) -> Void) async throws {
        guard let digest = update.digest else {
            throw InstallError(message: "Dem Release fehlt die Prüfsumme der Datei.")
        }
        guard update.isDMG else {
            throw InstallError(message: "Das Release enthält kein installierbares DMG.")
        }

        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RepoCheckUpdate-\(UUID().uuidString)", isDirectory: true)

        do {
            try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

            let destination = workDir.appendingPathComponent("RepoCheck.dmg")
            let download = try await download(from: update.downloadURL, to: destination, progress: progress)
            progress(nil)

            try verify(download, sha256: digest)

            let newApp = try extractApp(from: download, into: workDir)
            try validate(newApp, expectedVersion: update.version)
            try scheduleInstall(newApp: newApp, target: Bundle.main.bundleURL)
        } catch {
            progress(nil)
            try? FileManager.default.removeItem(at: workDir)
            throw error
        }
    }

    // MARK: Download

    private static func download(
        from url: URL,
        to destination: URL,
        progress: @escaping @Sendable (Double?) -> Void
    ) async throws -> URL {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            let downloader = DMGDownloader(destination: destination, progress: progress) { result in
                continuation.resume(with: result)
            }
            downloader.start(url)
        }
    }

    private final class DMGDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private let destination: URL
        private let progress: @Sendable (Double?) -> Void
        private let completion: (Result<URL, Error>) -> Void
        private var session: URLSession?
        private var finished = false

        init(
            destination: URL,
            progress: @escaping @Sendable (Double?) -> Void,
            completion: @escaping (Result<URL, Error>) -> Void
        ) {
            self.destination = destination
            self.progress = progress
            self.completion = completion
        }

        func start(_ url: URL) {
            let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
            self.session = session
            session.downloadTask(with: url).resume()
        }

        private func finish(_ result: Result<URL, Error>) {
            guard !finished else { return }
            finished = true
            session?.finishTasksAndInvalidate()
            session = nil
            completion(result)
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didWriteData bytesWritten: Int64,
            totalBytesWritten: Int64,
            totalBytesExpectedToWrite: Int64
        ) {
            guard totalBytesExpectedToWrite > 0 else { return }
            progress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            guard let http = downloadTask.response as? HTTPURLResponse, http.statusCode == 200 else {
                finish(.failure(InstallError(message: "Das Update konnte nicht geladen werden.")))
                return
            }

            do {
                try FileManager.default.copyItem(at: location, to: destination)
                finish(.success(destination))
            } catch {
                finish(.failure(error))
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error {
                finish(.failure(error))
            }
        }
    }

    // MARK: Checks

    private static func verify(_ file: URL, sha256 digest: String) throws {
        let normalized = digest.lowercased()
        guard normalized.hasPrefix("sha256:") else {
            throw InstallError(message: "Unbekanntes Prüfsummenformat im Release.")
        }

        let expected = String(normalized.dropFirst("sha256:".count))
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()

        guard actual == expected else {
            throw InstallError(message: "Die geladene Datei ist beschädigt (Prüfsumme stimmt nicht).")
        }
    }

    /// Checks bundle ID, version and code signature. Also used by `Checks/UpdaterCheck.swift`.
    static func validate(_ app: URL, expectedVersion: String) throws {
        guard let bundle = Bundle(url: app),
              bundle.bundleIdentifier == bundleID,
              let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else {
            throw InstallError(message: "Das DMG enthält nicht die erwartete RepoCheck-App.")
        }

        guard version == UpdateChecker.displayVersion(expectedVersion),
              UpdateChecker.isVersion(version, newerThan: UpdateChecker.currentVersion) else {
            throw InstallError(message: "Die Version im DMG passt nicht zum Release.")
        }

        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &staticCode) == errSecSuccess,
              let staticCode,
              SecStaticCodeCheckValidity(staticCode, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), nil) == errSecSuccess else {
            throw InstallError(message: "Die Signatur der neuen App ist ungültig.")
        }
    }

    // MARK: DMG

    /// Mounts the DMG, copies its single app out and ejects the image.
    /// Also used by `Checks/UpdaterCheck.swift`.
    static func extractApp(from dmg: URL, into workDir: URL) throws -> URL {
        // diskutil braucht einen vorhandenen Mountpunkt.
        let mountPoint = workDir.appendingPathComponent("mnt", isDirectory: true)
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        try run("/usr/sbin/diskutil", ["image", "attach", "-nobrowse", "-readOnly", "-mountPoint", mountPoint.path, dmg.path])
        // The defer belongs to this function, not to a block: the image must stay
        // mounted while its contents are copied.
        defer { try? run("/usr/sbin/diskutil", ["eject", mountPoint.path]) }

        let apps = try FileManager.default
            .contentsOfDirectory(at: mountPoint, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            .filter { $0.pathExtension.lowercased() == "app" }

        guard apps.count == 1, let source = apps.first else {
            throw InstallError(message: "Das DMG enthält nicht genau eine App.")
        }

        let destination = workDir.appendingPathComponent("RepoCheck.app")
        try run("/usr/bin/ditto", [source.path, destination.path])
        return destination
    }

    // MARK: Swap

    private static func scheduleInstall(newApp: URL, target: URL) throws {
        let workDir = newApp.deletingLastPathComponent()
        let script = workDir.appendingPathComponent("install.sh")
        let log = workDir.appendingPathComponent("install.log")
        let pid = ProcessInfo.processInfo.processIdentifier

        // The new app is first copied next to the target and then swapped.
        // On an error the old version is opened again.
        let content = """
        #!/bin/sh
        set -u

        TARGET=\(shellQuoted(target.path))
        SOURCE=\(shellQuoted(newApp.path))
        WORK=\(shellQuoted(workDir.path))
        PID=\(pid)

        exec >>\(shellQuoted(log.path)) 2>&1
        echo "[$(date)] Preparing update."

        # Only one installer at a time – an old, stuck run must not
        # interfere. An orphaned lock is taken over.
        LOCK="${TMPDIR:-/tmp}/RepoCheckUpdate.lock"
        if ! mkdir "$LOCK" 2>/dev/null; then
            OTHER="$(cat "$LOCK/pid" 2>/dev/null || true)"
            if [ -n "$OTHER" ] && kill -0 "$OTHER" 2>/dev/null; then
                echo "Another update is already running (PID $OTHER)."
                exit 0
            fi
            rm -rf "$LOCK"
            mkdir "$LOCK" 2>/dev/null || exit 0
        fi
        echo "$$" > "$LOCK/pid"
        trap 'rm -rf "$LOCK"' EXIT

        # Wait for the running app to end (at most 30 seconds).
        WAITED=0
        while kill -0 "$PID" 2>/dev/null; do
            if [ "$WAITED" -ge 150 ]; then
                echo "The app did not quit; update aborted."
                exit 1
            fi
            WAITED=$((WAITED + 1))
            sleep 0.2
        done

        PARENT="$(dirname "$TARGET")"
        STAGED="$PARENT/.RepoCheck-update-$$.app"
        BACKUP="$PARENT/.RepoCheck-backup-$$.app"

        reopen_target() {
            /usr/bin/open "$TARGET" 2>/dev/null || true
        }

        rm -rf "$STAGED" "$BACKUP" 2>/dev/null || true

        if ! /usr/bin/ditto "$SOURCE" "$STAGED" || [ ! -f "$STAGED/Contents/Info.plist" ]; then
            echo "The new app could not be prepared."
            rm -rf "$STAGED"
            reopen_target
            exit 1
        fi

        /usr/bin/xattr -dr com.apple.quarantine "$STAGED" 2>/dev/null || true

        if ! mv "$TARGET" "$BACKUP"; then
            echo "The old app could not be backed up."
            rm -rf "$STAGED"
            reopen_target
            exit 1
        fi

        if ! mv "$STAGED" "$TARGET"; then
            echo "The new app could not be installed; the old version is being restored."
            mv "$BACKUP" "$TARGET" 2>/dev/null || true
            rm -rf "$STAGED"
            reopen_target
            exit 1
        fi

        rm -rf "$BACKUP" 2>/dev/null || true

        # Restart; LaunchServices sometimes needs a moment.
        ATTEMPTS=0
        until /usr/bin/open "$TARGET" 2>/dev/null; do
            ATTEMPTS=$((ATTEMPTS + 1))
            if [ "$ATTEMPTS" -ge 10 ]; then
                echo "The app could not be opened automatically. Please start it manually."
                exit 1
            fi
            sleep 1
        done

        echo "[$(date)] Update complete."
        rm -rf "$WORK"
        """

        try content.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [script.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            throw InstallError(message: "Der Neustart konnte nicht vorbereitet werden: \(error.localizedDescription)")
        }
    }

    private static func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments

        let errorPipe = Pipe()
        process.standardError = errorPipe
        // stdout wird nicht gelesen. Eine Pipe würde bei viel Ausgabe blockieren.
        process.standardOutput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            throw InstallError(message: "\(tool) konnte nicht gestartet werden: \(error.localizedDescription)")
        }

        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let data = errorPipe.fileHandleForReading.readDataToEndOfFile()
            let message = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw InstallError(message: "\(tool) ist fehlgeschlagen. \(message)")
        }
    }

    private static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
