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

    @Published private(set) var snapshot: RepoCheckSnapshot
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
        snapshot = SharedStore.loadSnapshot() ?? RepoCheckSnapshot()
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

        await resolveMissingOwnerTypes(token: token)

        // Hidden duplicates are not fetched twice: the parent source covers them.
        let sources = SourceDeduplicator.visibleSources(snapshot.sources, failedSourceIDs: failedSourceIDs)
        var result = await client.fetch(sources: sources, token: token)

        // A failed organization or account must not hide its repositories.
        // Fetch the repositories it covered, so their pull requests stay visible.
        let fetched = Set(sources)
        let missing = SourceDeduplicator
            .visibleSources(snapshot.sources, failedSourceIDs: Set(result.failures.keys))
            .filter { !fetched.contains($0) }
        if !missing.isEmpty {
            let extra = await client.fetch(sources: missing, token: token)
            result = result.merging(extra)
        }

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
        updated.summaries = makeSummaries(pulls: result.pulls, failures: result.failures, repoCounts: result.repoCounts)
        updated.pulls = PullRequestInfo.sortedForDisplay(result.pulls)
        // Beim allerersten Sync ist noch nichts "neu" – sonst wäre jedes Badge markiert.
        updated.newPullIDs = seen.hasSynced ? result.pulls.filter { newIDs.contains($0.id) }.map(\.id) : []
        updated.errorMessage = result.failures.values.sorted().first
        updated.lastRefreshFailed = result.pulls.isEmpty && !result.failures.isEmpty
        snapshot = updated
        remapSelectionToVisibleSource()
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

    private func makeSummaries(pulls: [PullRequestInfo], failures: [UUID: String], repoCounts: [UUID: Int]) -> [SourceSummary] {
        SourceDeduplicator.visibleSources(snapshot.sources, failedSourceIDs: Set(failures.keys)).map { source in
            let matching = pulls.filter {
                $0.sourceIDs.contains(source.id) || source.matchesRepoFullName($0.repoFullName)
            }
            return SourceSummary(
                id: source.id,
                kind: source.kind,
                title: source.title,
                openCount: matching.count,
                readyCount: matching.filter { $0.readiness == .ready }.count,
                repoCount: repoCounts[source.id] ?? (source.kind == .organization ? 0 : 1),
                error: failures[source.id]
            )
        }
    }

    // MARK: Sources

    /// Sources whose last fetch failed. Their covered repositories become visible again.
    private var failedSourceIDs: Set<UUID> {
        Set(snapshot.summaries.filter { $0.error != nil }.map(\.id))
    }

    /// Sources that the app shows. A repository that an organization or account
    /// already covers appears only once, under that source.
    /// When the parent source has an error, its repositories appear on their own.
    var visibleSources: [TrackedSource] {
        SourceDeduplicator.visibleSources(snapshot.sources, failedSourceIDs: failedSourceIDs)
    }

    /// Sources hidden because a parent source already covers them.
    var coveredSources: [CoveredSource] {
        SourceDeduplicator.coveredSources(in: snapshot.sources, failedSourceIDs: failedSourceIDs)
    }

    /// True when this organization source is the signed-in account.
    func isAccountSource(_ source: TrackedSource) -> Bool {
        guard source.kind == .organization, let login = accountLogin, !login.isEmpty else { return false }
        return source.owner.caseInsensitiveCompare(login) == .orderedSame
    }

    /// True when a repository source belongs to an organization, not to a user account.
    /// Only these repositories are listed under "Repositories" in the sidebar.
    func isOrganizationRepository(_ source: TrackedSource) -> Bool {
        guard source.kind == .repository else { return false }
        if let ownerIsOrganization = source.ownerIsOrganization { return ownerIsOrganization }
        if let login = accountLogin, !login.isEmpty,
           source.owner.caseInsensitiveCompare(login) == .orderedSame {
            return false
        }
        let fullName = "\(source.owner)/\(source.repo)"
        if let visible = visibleRepositories.first(where: {
            $0.fullName.caseInsensitiveCompare(fullName) == .orderedSame
        }) {
            return visible.ownerIsOrganization
        }
        // Unknown until the next refresh checks the owner type.
        return true
    }

    /// Fills the owner type of repository sources saved before the field existed.
    private func resolveMissingOwnerTypes(token: String?) async {
        var changed = false
        for index in snapshot.sources.indices {
            let source = snapshot.sources[index]
            guard source.kind == .repository, source.ownerIsOrganization == nil else { continue }
            guard let verified = try? await client.verify(source, token: token),
                  let ownerIsOrganization = verified.ownerIsOrganization else { continue }
            snapshot.sources[index].ownerIsOrganization = ownerIsOrganization
            changed = true
        }
        if changed {
            SharedStore.saveSnapshot(snapshot)
        }
    }

    /// Short text for the settings when double sources are hidden.
    var duplicateSourcesNote: String? {
        let count = coveredSources.count
        guard count > 0 else { return nil }
        return count == 1
            ? "1 Quelle ist doppelt und wird nur einmal angezeigt – unter ihrer Organisation bzw. ihrem Konto."
            : "\(count) Quellen sind doppelt und werden nur einmal angezeigt – unter ihrer Organisation bzw. ihrem Konto."
    }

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

            // Sources stay stored; duplicates are only hidden in the app.
            let hiddenBefore = Set(coveredSources.map(\.id))
            snapshot.sources.append(verified)
            SharedStore.saveSnapshot(snapshot)
            await refresh()

            let newlyHidden = coveredSources.filter {
                !hiddenBefore.contains($0.id) && $0.coveredBy.id == verified.id
            }
            if !newlyHidden.isEmpty {
                let count = newlyHidden.count
                show(count == 1
                    ? "1 doppelte Quelle wird jetzt nur unter \(verified.title) angezeigt."
                    : "\(count) doppelte Quellen werden jetzt nur unter \(verified.title) angezeigt.", isError: false)
            }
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

    /// Opens a source from a widget link: repocheck://source/<uuid>
    func openURL(_ url: URL) {
        guard url.scheme?.lowercased() == "repocheck",
              url.host?.lowercased() == "source",
              let id = UUID(uuidString: url.lastPathComponent),
              snapshot.sources.contains(where: { $0.id == id }) else { return }
        selection = .source(id)
        remapSelectionToVisibleSource()
    }

    /// Moves the selection from a hidden source to the source that covers it.
    /// A repository without an organization owner is no longer in the sidebar, so the
    /// selection falls back to all pull requests.
    private func remapSelectionToVisibleSource() {
        guard case .source(let id) = selection,
              let source = snapshot.sources.first(where: { $0.id == id })
        else { return }
        if let parent = SourceDeduplicator.parent(of: source, in: snapshot.sources, failedSourceIDs: failedSourceIDs) {
            selection = .source(parent.id)
        } else if source.kind == .repository && !isOrganizationRepository(source) {
            selection = .all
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

    /// The repository source added for exactly this repository, if any.
    func repositorySource(repoFullName: String) -> TrackedSource? {
        snapshot.sources.first { $0.kind == .repository && $0.matchesRepoFullName(repoFullName) }
    }

    /// The organization source that covers this repository, if any.
    func organizationSource(repoFullName: String) -> TrackedSource? {
        snapshot.sources.first { $0.kind == .organization && $0.matchesRepoFullName(repoFullName) }
    }

    /// Adds a repository from the visible list as a source, without a new API check:
    /// the list already carries GitHub's casing and confirms the repository exists.
    func addRepositorySource(_ repository: VisibleRepository) {
        guard repositorySource(repoFullName: repository.fullName) == nil else { return }
        guard organizationSource(repoFullName: repository.fullName) == nil else { return }
        snapshot.sources.append(
            TrackedSource(
                kind: .repository,
                owner: repository.owner,
                repo: repository.name,
                ownerIsOrganization: repository.ownerIsOrganization
            )
        )
        SharedStore.saveSnapshot(snapshot)
        show("\(repository.fullName) wird jetzt beobachtet.", isError: false)
        Task { await refresh() }
    }

    /// Removes the repository source for this repository. An organization source is not touched.
    func removeRepositorySource(_ repository: VisibleRepository) {
        let removedIDs = snapshot.sources
            .filter { $0.kind == .repository && $0.matchesRepoFullName(repository.fullName) }
            .map(\.id)
        guard !removedIDs.isEmpty else { return }
        snapshot.sources.removeAll { removedIDs.contains($0.id) }
        snapshot.summaries.removeAll { removedIDs.contains($0.id) }
        SharedStore.saveSnapshot(snapshot)
        if case .source(let selected) = selection, removedIDs.contains(selected) {
            selection = .all
        }
        show("\(repository.fullName) wird nicht mehr beobachtet.", isError: false)
        Task { await refresh() }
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
