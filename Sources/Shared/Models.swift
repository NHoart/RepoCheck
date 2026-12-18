import Foundation

// MARK: - Tracked sources

enum SourceKind: String, Codable, CaseIterable, Identifiable {
    case repository
    case organization

    var id: String { rawValue }

    var label: String {
        switch self {
        case .repository: return "Repository"
        case .organization: return "Organisation"
        }
    }
}

struct TrackedSource: Codable, Identifiable, Hashable {
    var id: UUID
    var kind: SourceKind
    var owner: String
    var repo: String
    var addedAt: Date
    /// True when the owner is an organization, false for a user account, nil while unknown.
    var ownerIsOrganization: Bool?

    init(
        id: UUID = UUID(),
        kind: SourceKind,
        owner: String,
        repo: String = "",
        addedAt: Date = Date(),
        ownerIsOrganization: Bool? = nil
    ) {
        self.id = id
        self.kind = kind
        self.owner = owner
        self.repo = repo
        self.addedAt = addedAt
        self.ownerIsOrganization = ownerIsOrganization
    }

    var title: String {
        kind == .organization ? owner : "\(owner)/\(repo)"
    }

    /// True when the given "owner/repo" belongs to this source.
    func matchesRepoFullName(_ fullName: String) -> Bool {
        let candidate = fullName.lowercased()
        switch kind {
        case .repository:
            return candidate == "\(owner)/\(repo)".lowercased()
        case .organization:
            return candidate.hasPrefix(owner.lowercased() + "/")
        }
    }
}

// MARK: - Double sources

/// A source that is already covered by a parent source (organization or account).
struct CoveredSource: Identifiable, Hashable {
    var source: TrackedSource
    var coveredBy: TrackedSource

    var id: UUID { source.id }
}

/// Finds sources that another source already covers, so every repository is shown once.
/// A repository source that an organization or account source covers is a duplicate.
/// Two sources for the same organization, account or repository are duplicates too.
/// A failed organization or account does not cover its repositories: they stay visible.
enum SourceDeduplicator {
    static func coveredSources(in sources: [TrackedSource], failedSourceIDs: Set<UUID> = []) -> [CoveredSource] {
        let ordered = sources.sorted { $0.addedAt < $1.addedAt }

        // The oldest source per organization or account login wins.
        var parents: [String: TrackedSource] = [:]
        for source in ordered where source.kind == .organization {
            let key = source.owner.lowercased()
            if parents[key] == nil { parents[key] = source }
        }

        var covered: [CoveredSource] = []
        var seenRepositories: [String: TrackedSource] = [:]
        for source in ordered {
            switch source.kind {
            case .organization:
                let key = source.owner.lowercased()
                if let parent = parents[key], parent.id != source.id {
                    covered.append(CoveredSource(source: source, coveredBy: parent))
                }
            case .repository:
                let fullName = "\(source.owner)/\(source.repo)".lowercased()
                if let parent = parents[source.owner.lowercased()], !failedSourceIDs.contains(parent.id) {
                    // Organization or account wins: show the repository only there.
                    covered.append(CoveredSource(source: source, coveredBy: parent))
                } else if let first = seenRepositories[fullName] {
                    covered.append(CoveredSource(source: source, coveredBy: first))
                } else {
                    seenRepositories[fullName] = source
                }
            }
        }
        return covered
    }

    /// Sources to show. Every repository appears once, under its organization or account.
    /// When the parent source failed, its repositories appear on their own.
    static func visibleSources(_ sources: [TrackedSource], failedSourceIDs: Set<UUID> = []) -> [TrackedSource] {
        let covered = Set(coveredSources(in: sources, failedSourceIDs: failedSourceIDs).map(\.id))
        return sources.filter { !covered.contains($0.id) }
    }

    /// The source that covers this source, if any.
    static func parent(of source: TrackedSource, in sources: [TrackedSource], failedSourceIDs: Set<UUID> = []) -> TrackedSource? {
        coveredSources(in: sources, failedSourceIDs: failedSourceIDs).first { $0.source.id == source.id }?.coveredBy
    }
}

// MARK: - Pull requests

enum MergeReadiness: String, Codable, CaseIterable {
    case ready
    case draft
    case conflicts
    case blocked
    case behind
    case checksFailed
    case unknown

    var label: String {
        switch self {
        case .ready: return "Bereit zum Mergen"
        case .draft: return "Entwurf"
        case .conflicts: return "Konflikte"
        case .blocked: return "Blockiert"
        case .behind: return "Branch veraltet"
        case .checksFailed: return "Checks fehlgeschlagen"
        case .unknown: return "Status unklar"
        }
    }
}

struct PullRequestInfo: Codable, Identifiable, Hashable {
    struct Author: Codable, Hashable {
        var login: String
        var avatarURL: URL?
    }

    var id: Int
    var number: Int
    var title: String
    var author: Author
    var repoFullName: String
    var url: URL
    var isDraft: Bool
    var createdAt: Date
    var updatedAt: Date
    var mergeable: Bool?
    var mergeState: String?
    var sourceIDs: Set<UUID>

    init(
        id: Int,
        number: Int,
        title: String,
        author: Author,
        repoFullName: String,
        url: URL,
        isDraft: Bool,
        createdAt: Date,
        updatedAt: Date,
        mergeable: Bool? = nil,
        mergeState: String? = nil,
        sourceIDs: Set<UUID> = []
    ) {
        self.id = id
        self.number = number
        self.title = title
        self.author = author
        self.repoFullName = repoFullName
        self.url = url
        self.isDraft = isDraft
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.mergeable = mergeable
        self.mergeState = mergeState
        self.sourceIDs = sourceIDs
    }

    var readiness: MergeReadiness {
        if isDraft { return .draft }
        if mergeable == false { return .conflicts }

        switch (mergeState ?? "").lowercased() {
        case "clean":
            return .ready
        case "dirty", "conflicted":
            return .conflicts
        case "blocked", "has_hooks":
            return .blocked
        case "behind":
            return .behind
        case "unstable":
            return .checksFailed
        default:
            return .unknown
        }
    }

    /// Ready first, then most recently updated.
    static func sortedForDisplay(_ pulls: [PullRequestInfo]) -> [PullRequestInfo] {
        pulls.sorted { lhs, rhs in
            let lhsReady = lhs.readiness == .ready
            let rhsReady = rhs.readiness == .ready
            if lhsReady != rhsReady { return lhsReady }
            return lhs.updatedAt > rhs.updatedAt
        }
    }
}

// MARK: - Aggregated per-source numbers (shown in app sidebar and widget)

struct SourceSummary: Codable, Identifiable, Hashable {
    var id: UUID
    var kind: SourceKind
    var title: String
    var openCount: Int
    var readyCount: Int
    var repoCount: Int
    var error: String?
}

// MARK: - Snapshot shared with the widget

struct RepoCheckSnapshot: Codable {
    var version: Int
    var updatedAt: Date
    var sources: [TrackedSource]
    var summaries: [SourceSummary]
    var pulls: [PullRequestInfo]
    var newPullIDs: [Int]
    var errorMessage: String?
    var lastRefreshFailed: Bool

    init(
        version: Int = 1,
        updatedAt: Date = .distantPast,
        sources: [TrackedSource] = [],
        summaries: [SourceSummary] = [],
        pulls: [PullRequestInfo] = [],
        newPullIDs: [Int] = [],
        errorMessage: String? = nil,
        lastRefreshFailed: Bool = false
    ) {
        self.version = version
        self.updatedAt = updatedAt
        self.sources = sources
        self.summaries = summaries
        self.pulls = pulls
        self.newPullIDs = newPullIDs
        self.errorMessage = errorMessage
        self.lastRefreshFailed = lastRefreshFailed
    }

    var openCount: Int { pulls.count }
    var readyCount: Int { pulls.filter { $0.readiness == .ready }.count }
    var hasData: Bool { updatedAt != .distantPast }
}

// MARK: - Persisted "already seen" bookkeeping

struct SeenState: Codable {
    var pullIDs: Set<Int>
    var readyIDs: Set<Int>
    var hasSynced: Bool

    init(pullIDs: Set<Int> = [], readyIDs: Set<Int> = [], hasSynced: Bool = false) {
        self.pullIDs = pullIDs
        self.readyIDs = readyIDs
        self.hasSynced = hasSynced
    }
}

// MARK: - Input parsing

enum SourceInputError: Error {
    case invalid(String)

    var message: String {
        switch self {
        case .invalid(let text): return text
        }
    }
}

enum SourceInputParser {
    /// Accepts "owner/repo", "https://github.com/owner/repo(.git)" or a bare organization login.
    static func parse(kind: SourceKind, input: String) throws -> TrackedSource {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            throw SourceInputError.invalid("Bitte eine Quelle eingeben.")
        }

        for prefix in ["https://", "http://"] {
            if text.lowercased().hasPrefix(prefix) {
                text = String(text.dropFirst(prefix.count))
            }
        }
        for prefix in ["www.github.com/", "github.com/"] {
            if text.lowercased().hasPrefix(prefix) {
                text = String(text.dropFirst(prefix.count))
            }
        }
        if text.lowercased().hasSuffix(".git") {
            text = String(text.dropLast(4))
        }
        if text.lowercased().hasPrefix("orgs/") {
            text = String(text.dropFirst(5))
        }
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        text = text.split(separator: "?").first.map(String.init) ?? text
        text = text.split(separator: "#").first.map(String.init) ?? text

        let parts = text.split(separator: "/").map(String.init).filter { !$0.isEmpty }
        guard let first = parts.first, isValidLoginOrName(first) else {
            throw SourceInputError.invalid("Ungültige Eingabe. Beispiel: owner/repository")
        }

        switch kind {
        case .repository:
            guard parts.count == 2, isValidLoginOrName(parts[1]) else {
                throw SourceInputError.invalid("Bitte im Format owner/repository eingeben.")
            }
            return TrackedSource(kind: .repository, owner: first, repo: parts[1])
        case .organization:
            guard parts.count == 1 else {
                throw SourceInputError.invalid("Bitte nur den Namen der Organisation eingeben.")
            }
            return TrackedSource(kind: .organization, owner: first)
        }
    }

    private static func isValidLoginOrName(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 100 else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        return value.unicodeScalars.allSatisfy { allowed.contains($0) }
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
