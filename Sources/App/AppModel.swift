import AppKit
import Foundation
import UserNotifications
import WidgetKit

enum SidebarSelection: Hashable {
    case all
    case ready
    case source(UUID)
}

struct PullGroup: Identifiable {
    let repo: String
    let pulls: [PullRequestInfo]
    var id: String { repo }
}

@MainActor
final class AppModel: ObservableObject {
    private enum Keys {
        static let notifications = "notificationsEnabled"
        static let interval = "refreshIntervalMinutes"
        static let account = "accountLogin"
    }

    @Published private(set) var snapshot = RepoCheckSnapshot()
    @Published private(set) var isRefreshing = false
    @Published private(set) var hasToken: Bool
    @Published private(set) var accountLogin: String?
    @Published private(set) var isVerifyingToken = false
    @Published var selection: SidebarSelection? = .all
    @Published var searchText = ""
    @Published var onlyReady = false
    @Published var message: String?
    @Published var messageIsError = false
    @Published var tokenDraft = ""
    @Published var settingsError: String?
    @Published var addErrorMessage: String?
    @Published var isAddingSource = false
    @Published private(set) var visibleRepositories: [VisibleRepository] = []
    @Published private(set) var isLoadingVisibleRepositories = false
    @Published private(set) var visibleRepositoriesLoaded = false
    @Published private(set) var visibleRepositoriesError: String?

    @Published var notificationsEnabled: Bool {
        didSet {
            UserDefaults.standard.set(notificationsEnabled, forKey: Keys.notifications)
            if notificationsEnabled {
                Task { await NotificationManager.shared.requestAuthorization() }
            }
        }
    }

    @Published var refreshIntervalMinutes: Int {
        didSet {
            UserDefaults.standard.set(refreshIntervalMinutes, forKey: Keys.interval)
            scheduleTimer()
        }
    }

    private let client = GitHubClient()
    private var timer: Timer?
    private var messageTask: Task<Void, Never>?
    private var started = false
    private var wakeObserver: NSObjectProtocol?

    init() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Keys.notifications) == nil {
            notificationsEnabled = true
        } else {
            notificationsEnabled = defaults.bool(forKey: Keys.notifications)
        }
        let storedInterval = defaults.integer(forKey: Keys.interval)
        refreshIntervalMinutes = storedInterval == 0 ? 60 : storedInterval
        hasToken = TokenStore.token() != nil
        accountLogin = defaults.string(forKey: Keys.account)
    }

    // MARK: Lifecycle

    func start() async {
        guard !started else { return }
        started = true

        snapshot = SharedStore.loadSnapshot() ?? RepoCheckSnapshot()
        if notificationsEnabled {
            await NotificationManager.shared.requestAuthorization()
        }
        await refresh()

        scheduleTimer()
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
    }

    private func scheduleTimer() {
        timer?.invalidate()
        let interval = TimeInterval(max(5, refreshIntervalMinutes) * 60)
        let newTimer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
        newTimer.tolerance = 30
        RunLoop.main.add(newTimer, forMode: .common)
        timer = newTimer
    }

    // MARK: Refreshing

    func refresh() async {
        guard !isRefreshing else { return }

        // Ein Token ist optional: öffentliche Repositories liefert GitHub auch anonym.
        let token = TokenStore.token()
        hasToken = token != nil
        guard !snapshot.sources.isEmpty else { return }

        isRefreshing = true
        defer { isRefreshing = false }

        let result = await client.fetch(sources: snapshot.sources, token: token)
        apply(result)
    }

    private func apply(_ result: GitHubFetchResult) {
        let seen = SharedStore.loadSeenState()
        let currentIDs = Set(result.pulls.map(\.id))
        let newIDs = currentIDs.subtracting(seen.pullIDs)
        let readyIDs = Set(result.pulls.filter { $0.readiness == .ready }.map(\.id))
        let newlyReady = readyIDs.subtracting(seen.readyIDs)

        var updated = RepoCheckSnapshot()
        updated.updatedAt = Date()
        updated.sources = snapshot.sources
        updated.summaries = makeSummaries(pulls: result.pulls, failures: result.failures)
        updated.pulls = PullRequestInfo.sortedForDisplay(result.pulls)
        // Beim allerersten Sync ist noch nichts "neu" – sonst wäre jedes Badge markiert.
        updated.newPullIDs = seen.hasSynced ? result.pulls.filter { newIDs.contains($0.id) }.map(\.id) : []
        updated.errorMessage = result.failures.values.sorted().first
        updated.lastRefreshFailed = result.pulls.isEmpty && !result.failures.isEmpty
        snapshot = updated
        SharedStore.saveSnapshot(updated)

        var seenState = SeenState()
        seenState.pullIDs = Set(Array(seen.pullIDs.union(currentIDs)).sorted().suffix(5000))
        seenState.readyIDs = readyIDs
        seenState.hasSynced = true
        SharedStore.saveSeenState(seenState)

        if seen.hasSynced && notificationsEnabled && !(newIDs.isEmpty && newlyReady.isEmpty) {
            let relevant = result.pulls.filter { newIDs.contains($0.id) || newlyReady.contains($0.id) }
            NotificationManager.shared.post(pulls: relevant, readyIDs: newlyReady)
        }

        if let error = updated.errorMessage {
            show(error, isError: true)
        }

        WidgetCenter.shared.reloadAllTimelines()
    }

    private func makeSummaries(pulls: [PullRequestInfo], failures: [UUID: String]) -> [SourceSummary] {
        snapshot.sources.map { source in
            let matching = pulls.filter {
                $0.sourceIDs.contains(source.id) || source.matchesRepoFullName($0.repoFullName)
            }
            let repos = Set(matching.map(\.repoFullName))
            return SourceSummary(
                id: source.id,
                kind: source.kind,
                title: source.title,
                openCount: matching.count,
                readyCount: matching.filter { $0.readiness == .ready }.count,
                repoCount: source.kind == .organization ? repos.count : 1,
                error: failures[source.id]
            )
        }
    }

    // MARK: Sources

    func addSource(kind: SourceKind, rawInput: String) async -> Bool {
        addErrorMessage = nil
        let token = TokenStore.token()

        do {
            let parsed = try SourceInputParser.parse(kind: kind, input: rawInput)
            isAddingSource = true
            defer { isAddingSource = false }

            let verified = try await client.verify(parsed, token: token)
            let duplicate = snapshot.sources.contains {
                $0.kind == verified.kind
                    && $0.owner.caseInsensitiveCompare(verified.owner) == .orderedSame
                    && $0.repo.caseInsensitiveCompare(verified.repo) == .orderedSame
            }
            guard !duplicate else {
                addErrorMessage = "Diese Quelle ist bereits hinzugefügt."
                return false
            }

            snapshot.sources.append(verified)
            SharedStore.saveSnapshot(snapshot)
            await refresh()
            return true
        } catch let error as GitHubError {
            addErrorMessage = error.errorDescription
            return false
        } catch let error as SourceInputError {
            addErrorMessage = error.message
            return false
        } catch {
            addErrorMessage = SecretRedaction.redact(error.localizedDescription, secrets: [token].compactMap { $0 })
            return false
        }
    }

    func removeSource(id: UUID) {
        snapshot.sources.removeAll { $0.id == id }
        snapshot.summaries.removeAll { $0.id == id }
        SharedStore.saveSnapshot(snapshot)
        if case .source(let selected) = selection, selected == id {
            selection = .all
        }
        Task { await refresh() }
    }

    /// All repositories the token may read, including the ones of organizations.
    /// Loaded once when the settings appear; `force` fetches the list again.
    func loadVisibleRepositories(force: Bool = false) async {
        guard force || !visibleRepositoriesLoaded else { return }
        guard !isLoadingVisibleRepositories else { return }

        guard let token = TokenStore.token(), !token.isEmpty else {
            visibleRepositoriesError = GitHubError.tokenRequired.errorDescription
            return
        }

        isLoadingVisibleRepositories = true
        defer { isLoadingVisibleRepositories = false }

        do {
            let result = try await client.visibleRepositories(token: token)
            visibleRepositories = result.repositories
            if !result.login.isEmpty {
                accountLogin = result.login
                UserDefaults.standard.set(result.login, forKey: Keys.account)
            }
            visibleRepositoriesLoaded = true
            visibleRepositoriesError = nil
        } catch let error as GitHubError {
            visibleRepositoriesError = error.errorDescription
        } catch {
            visibleRepositoriesError = SecretRedaction.redact(error.localizedDescription, secrets: [token])
        }
    }

    private func resetVisibleRepositories() {
        visibleRepositories = []
        visibleRepositoriesLoaded = false
        visibleRepositoriesError = nil
    }

    /// True when a tracked repository or organization source already covers this repository.
    func isTracked(repoFullName: String) -> Bool {
        snapshot.sources.contains { $0.matchesRepoFullName(repoFullName) }
    }

    // MARK: Token

    func saveToken() async {
        let token = tokenDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            settingsError = "Bitte einen Token eingeben."
            return
        }

        isVerifyingToken = true
        defer { isVerifyingToken = false }

        do {
            let login = try await client.accountLogin(token: token)
            try TokenStore.save(token)
            tokenDraft = ""
            hasToken = true
            resetVisibleRepositories()
            accountLogin = login
            settingsError = nil
            UserDefaults.standard.set(login, forKey: Keys.account)
            await NotificationManager.shared.requestAuthorization()
            await refresh()
            show("Verbunden als @\(login).", isError: false)
        } catch let error as GitHubError {
            settingsError = error.errorDescription
        } catch let error as TokenStoreError {
            settingsError = error.errorDescription
        } catch {
            settingsError = SecretRedaction.redact(error.localizedDescription, secrets: [token])
        }
    }

    func removeToken() {
        do {
            try TokenStore.remove()
        } catch let error as TokenStoreError {
            settingsError = error.errorDescription
            hasToken = TokenStore.token() != nil
            return
        } catch {
            settingsError = error.localizedDescription
            hasToken = TokenStore.token() != nil
            return
        }

        tokenDraft = ""
        hasToken = false
        resetVisibleRepositories()
        accountLogin = nil
        settingsError = nil
        UserDefaults.standard.removeObject(forKey: Keys.account)
        show("GitHub-Token entfernt – RepoCheck liest jetzt nur noch öffentliche Repositories.", isError: false)
        Task { await refresh() }
    }

    // MARK: UI helpers

    var filteredPulls: [PullRequestInfo] {
        var pulls = snapshot.pulls

        switch selection {
        case .ready:
            pulls = pulls.filter { $0.readiness == .ready }
        case .source(let id):
            if let source = snapshot.sources.first(where: { $0.id == id }) {
                pulls = pulls.filter { $0.sourceIDs.contains(id) || source.matchesRepoFullName($0.repoFullName) }
            }
        case .all, .none:
            break
        }

        if onlyReady {
            pulls = pulls.filter { $0.readiness == .ready }
        }

        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        if !query.isEmpty {
            pulls = pulls.filter {
                $0.title.lowercased().contains(query)
                    || $0.author.login.lowercased().contains(query)
                    || $0.repoFullName.lowercased().contains(query)
            }
        }
        return PullRequestInfo.sortedForDisplay(pulls)
    }

    var groupedPulls: [PullGroup] {
        var order: [String] = []
        var buckets: [String: [PullRequestInfo]] = [:]
        for pull in filteredPulls {
            if buckets[pull.repoFullName] == nil { order.append(pull.repoFullName) }
            buckets[pull.repoFullName, default: []].append(pull)
        }
        return order.map { PullGroup(repo: $0, pulls: buckets[$0] ?? []) }
    }

    var selectionTitle: String {
        switch selection {
        case .ready:
            return "Bereit zum Mergen"
        case .source(let id):
            return snapshot.sources.first(where: { $0.id == id })?.title ?? "Quelle"
        case .all, .none:
            return "Alle Pull Requests"
        }
    }

    var readyCountInSelection: Int {
        filteredPulls.filter { $0.readiness == .ready }.count
    }

    var lastUpdatedText: String {
        guard snapshot.hasData else { return "Noch nicht aktualisiert" }
        return "Aktualisiert \(Self.relative(snapshot.updatedAt))"
    }

    func summary(for source: TrackedSource) -> SourceSummary? {
        snapshot.summaries.first { $0.id == source.id }
    }

    func isNew(_ pull: PullRequestInfo) -> Bool {
        snapshot.newPullIDs.contains(pull.id)
    }

    func markSeen(_ pullID: Int) {
        guard snapshot.newPullIDs.contains(pullID) else { return }
        snapshot.newPullIDs.removeAll { $0 == pullID }
        SharedStore.saveSnapshot(snapshot)
    }

    func show(_ text: String, isError: Bool) {
        message = text
        messageIsError = isError
        messageTask?.cancel()
        guard !isError else { return }
        messageTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.message == text else { return }
                self.message = nil
            }
        }
    }

    func dismissMessage() {
        message = nil
        messageTask?.cancel()
    }

    static func relative(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale.current
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}
