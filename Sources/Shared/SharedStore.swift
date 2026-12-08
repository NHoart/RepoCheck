import Darwin
import Foundation

/// On-disk state shared by the app and its widget extension.
///
/// The app writes every snapshot to both the app-group container (used when the
/// builds are sandboxed with a valid team prefix) and Application Support (used
/// for locally signed, unsandboxed builds). Readers pick the newest readable
/// copy, so the widget works in both setups.
enum SharedStore {
    static let groupIdentifier = "group.com.repocheck.shared"

    /// The real home directory. Inside the sandbox `NSHomeDirectory()` points at
    /// the container, but the widget is granted a read exception for the real
    /// `~/Library/Application Support/RepoCheck` folder.
    static var homeDirectory: URL {
        if let password = getpwuid(getuid()), let directory = password.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: directory), isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    static var fallbackDirectory: URL {
        homeDirectory
            .appendingPathComponent("Library/Application Support", isDirectory: true)
            .appendingPathComponent("RepoCheck", isDirectory: true)
    }

    static var groupDirectory: URL {
        homeDirectory
            .appendingPathComponent("Library/Group Containers/\(groupIdentifier)/RepoCheck", isDirectory: true)
    }

    static var snapshotLocations: [URL] {
        [
            groupDirectory.appendingPathComponent("state.json"),
            fallbackDirectory.appendingPathComponent("state.json")
        ]
    }

    static var seenStateURL: URL {
        fallbackDirectory.appendingPathComponent("seen.json")
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    /// Decoder for GitHub API responses (snake_case keys, ISO 8601 dates that
    /// may or may not carry fractional seconds).
    static let apiDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            if let date = withFraction.date(from: raw) ?? plain.date(from: raw) {
                return date
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Ungültiges Datum: \(raw)")
        }
        return decoder
    }()

    static func loadSnapshot() -> RepoCheckSnapshot? {
        var newest: RepoCheckSnapshot?
        for url in snapshotLocations {
            guard let data = try? Data(contentsOf: url),
                  let snapshot = try? decoder.decode(RepoCheckSnapshot.self, from: data) else { continue }
            if newest == nil || snapshot.updatedAt > newest!.updatedAt {
                newest = snapshot
            }
        }
        return newest
    }

    static func saveSnapshot(_ snapshot: RepoCheckSnapshot) {
        guard let data = try? encoder.encode(snapshot) else { return }
        let manager = FileManager.default
        for url in snapshotLocations {
            try? manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: [.atomic])
        }
    }

    static func loadSeenState() -> SeenState {
        guard let data = try? Data(contentsOf: seenStateURL),
              let state = try? decoder.decode(SeenState.self, from: data) else {
            return SeenState()
        }
        return state
    }

    static func saveSeenState(_ state: SeenState) {
        guard let data = try? encoder.encode(state) else { return }
        try? FileManager.default.createDirectory(at: fallbackDirectory, withIntermediateDirectories: true)
        try? data.write(to: seenStateURL, options: [.atomic])
    }
}
