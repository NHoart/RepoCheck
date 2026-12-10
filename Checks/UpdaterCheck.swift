import Foundation

/// Reproducible check for the updater's riskiest step: it mounts the real
/// release DMG, copies the app out and validates bundle, version and signature.
@main
struct UpdaterCheck {
    static func main() {
        var failures = 0

        // Version comparison: a wrong result would install an older version
        // or never notice a new one.
        let cases: [(String, String, Bool)] = [
            ("v1.1.1", "1.1.0", true),
            ("v1.1.0", "1.1.0", false),
            ("v1.1.0", "1.1", false),
            ("1.10.0", "1.9.9", true),
            ("v2", "1.9.9", true),
            ("v1.0.0", "1.1.0", false),
            ("v1.2.0-beta", "1.1.9", true)
        ]
        for (new, old, expected) in cases {
            let got = UpdateChecker.isVersion(new, newerThan: old)
            if got != expected {
                print("FAIL: \(new) > \(old) ergab \(got), erwartet \(expected)")
                failures += 1
            }
        }

        guard CommandLine.arguments.count >= 3 else {
            print("FAIL: Aufruf: updater-check <RepoCheck.dmg> <Version>")
            exit(1)
        }

        let dmg = URL(fileURLWithPath: CommandLine.arguments[1])
        let expectedVersion = CommandLine.arguments[2]
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("UpdaterCheck-\(UUID().uuidString)", isDirectory: true)

        do {
            try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: workDir) }

            let app = try UpdateInstaller.extractApp(from: dmg, into: workDir)
            try UpdateInstaller.validate(app, expectedVersion: expectedVersion)

            guard let bundle = Bundle(url: app),
                  bundle.bundleIdentifier == "com.repocheck.app" else {
                throw NSError(domain: "UpdaterCheck", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "Die entpackte App hat die falsche Bundle-ID."
                ])
            }
            print("DMG: genau eine RepoCheck.app, Version \(expectedVersion), Signatur gültig.")
        } catch {
            print("FAIL: \(error.localizedDescription)")
            failures += 1
        }

        if failures == 0 {
            print("Updater-Check: OK")
        } else {
            print("Updater-Check: FEHLER – \(failures) Abweichung(en).")
            exit(1)
        }
    }
}
