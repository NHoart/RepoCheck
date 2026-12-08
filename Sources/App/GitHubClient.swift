import Foundation

struct GitHubFetchResult {
    var pulls: [PullRequestInfo]
    var failures: [UUID: String]
}

/// A repository the stored token is allowed to read (own, collaborator or organization member).
struct VisibleRepository: Identifiable, Hashable {
    var fullName: String
    var name: String
    var owner: String
    var ownerIsOrganization: Bool
    var isPrivate: Bool
    var isArchived: Bool

    var id: String { fullName.lowercased() }
}

struct VisibleRepositoriesResult {
    var repositories: [VisibleRepository]
    var login: String
}

enum GitHubError: LocalizedError, Equatable {
    case unauthorized
    case notFound
    case rateLimited
    case tokenRequired
    case http(Int)
    case network(String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .unauthorized:
            return "GitHub-Token ungültig oder abgelaufen."
        case .notFound:
            return "Nicht gefunden oder kein Zugriff (bei privaten Repos die Token-Rechte prüfen)."
        case .rateLimited:
            return "GitHub-API-Limit erreicht (ohne Token 60 Anfragen/Stunde). Bitte später erneut versuchen oder Token hinterlegen."
        case .tokenRequired:
            return "Für die Liste der sichtbaren Repositories ist ein GitHub-Token nötig."
        case .http(let code):
            return "GitHub antwortete mit HTTP \(code)."
        case .network(let message):
            return "Netzwerkfehler: \(message)"
        case .invalidResponse:
            return "Unerwartete Antwort von GitHub."
        }
    }
}

struct GitHubClient {
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.httpAdditionalHeaders = [
            "User-Agent": "RepoCheck/1.0",
            "Accept": "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28"
        ]
        session = URLSession(configuration: configuration)
    }

    // MARK: Public API

    func accountLogin(token: String?) async throws -> String {
        let user: APIUser = try await fetchObject("/user", token: token)
        return user.login
    }

    /// Confirms that the source exists and returns it with GitHub's canonical casing.
    func verify(_ source: TrackedSource, token: String?) async throws -> TrackedSource {
        switch source.kind {
        case .repository:
            let repo: APIRepo = try await fetchObject("/repos/\(source.owner)/\(source.repo)", token: token)
            let parts = repo.fullName.split(separator: "/", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { throw GitHubError.invalidResponse }
            return TrackedSource(kind: .repository, owner: parts[0], repo: parts[1])
        case .organization:
            let user: APIUser = try await fetchObject("/users/\(source.owner)", token: token)
            return TrackedSource(kind: .organization, owner: user.login)
        }
    }

    /// Every repository the token may read: own, collaborator and organization repositories.
    /// GitHub only exposes this list to authenticated clients.
    func visibleRepositories(token: String?) async throws -> VisibleRepositoriesResult {
        guard let token, !token.isEmpty else { throw GitHubError.tokenRequired }

        var repositories: [APIRepo] = []
        var page = 1
        while page <= 10 {
            let batch: [APIRepo] = try await fetchObject("/user/repos", token: token, query: [
                URLQueryItem(name: "per_page", value: "100"),
                URLQueryItem(name: "page", value: "\(page)"),
                URLQueryItem(name: "affiliation", value: "owner,collaborator,organization_member"),
                URLQueryItem(name: "visibility", value: "all"),
                URLQueryItem(name: "sort", value: "full_name"),
                URLQueryItem(name: "direction", value: "asc")
            ])
            repositories.append(contentsOf: batch)
            if batch.count < 100 { break }
            page += 1
        }

        let login = (try? await accountLogin(token: token)) ?? ""
        let visible = repositories.map { repo -> VisibleRepository in
            let parts = repo.fullName.split(separator: "/", maxSplits: 1).map(String.init)
            return VisibleRepository(
                fullName: repo.fullName,
                name: parts.count == 2 ? parts[1] : repo.fullName,
                owner: repo.owner?.login ?? parts.first ?? "",
                ownerIsOrganization: (repo.owner?.type ?? "").caseInsensitiveCompare("Organization") == .orderedSame,
                isPrivate: repo.isPrivate ?? false,
                isArchived: repo.archived ?? false
            )
        }
        .sorted { $0.fullName.lowercased() < $1.fullName.lowercased() }

        return VisibleRepositoriesResult(repositories: visible, login: login)
    }

    /// Collects all open pull requests for every tracked repository / organization.
    /// A token is optional: without one GitHub only serves public repositories.
    func fetch(sources: [TrackedSource], token: String?) async -> GitHubFetchResult {
        var byID: [Int: PullRequestInfo] = [:]
        var order: [Int] = []
        var failures: [UUID: String] = [:]

        for source in sources {
            do {
                let repoNames = try await repoNames(for: source, token: token)
                guard !repoNames.isEmpty else {
                    failures[source.id] = source.kind == .organization
                        ? "Keine Repositories in dieser Organisation gefunden."
                        : "Repository nicht gefunden."
                    continue
                }

                let batches = await pullsByRepository(repoNames: repoNames, token: token)
                for batch in batches {
                    if let error = batch.error, failures[source.id] == nil {
                        failures[source.id] = batches.count == 1 ? error : "\(batch.repo): \(error)"
                    }
                    for var pull in batch.pulls {
                        if var existing = byID[pull.id] {
                            existing.sourceIDs.insert(source.id)
                            byID[pull.id] = existing
                        } else {
                            pull.sourceIDs = [source.id]
                            if pull.repoFullName.isEmpty { pull.repoFullName = batch.repo }
                            byID[pull.id] = pull
                            order.append(pull.id)
                        }
                    }
                }
            } catch {
                failures[source.id] = message(for: error)
            }
        }

        var pulls = order.compactMap { byID[$0] }
        pulls = await enrichWithMergeStatus(pulls, token: token)
        return GitHubFetchResult(pulls: pulls, failures: failures)
    }

    // MARK: Source resolution

    private func repoNames(for source: TrackedSource, token: String?) async throws -> [String] {
        switch source.kind {
        case .repository:
            return ["\(source.owner)/\(source.repo)"]
        case .organization:
            let repos = try await repositories(inOrganization: source.owner, token: token)
            return repos
                .filter { $0.archived != true && $0.disabled != true }
                .filter { ($0.openIssuesCount ?? 1) > 0 }
                .map(\.fullName)
        }
    }

    private func repositories(inOrganization login: String, token: String?) async throws -> [APIRepo] {
        do {
            return try await pagedRepositories(path: "/orgs/\(login)/repos", token: token)
        } catch GitHubError.notFound {
            // A user account can be tracked like an organization.
            return try await pagedRepositories(path: "/users/\(login)/repos", token: token)
        }
    }

    private func pagedRepositories(path: String, token: String?) async throws -> [APIRepo] {
        var all: [APIRepo] = []
        var page = 1
        while page <= 5 {
            let repos: [APIRepo] = try await fetchObject(path, token: token, query: [
                URLQueryItem(name: "per_page", value: "100"),
                URLQueryItem(name: "page", value: "\(page)"),
                URLQueryItem(name: "type", value: "all"),
                URLQueryItem(name: "sort", value: "updated")
            ])
            all.append(contentsOf: repos)
            if repos.count < 100 { break }
            page += 1
        }
        return all
    }

    private struct RepositoryPullBatch {
        let repo: String
        let pulls: [PullRequestInfo]
        let error: String?
    }

    private func pullsByRepository(repoNames: [String], token: String?) async -> [RepositoryPullBatch] {
        var result: [RepositoryPullBatch] = []
        for chunk in repoNames.chunked(into: 4).map({ Array($0) }) {
            await withTaskGroup(of: RepositoryPullBatch.self) { group in
                for repo in chunk {
                    group.addTask {
                        do {
                            let pulls = try await self.openPulls(repoFullName: repo, token: token)
                            return RepositoryPullBatch(repo: repo, pulls: pulls, error: nil)
                        } catch {
                            return RepositoryPullBatch(repo: repo, pulls: [], error: self.message(for: error))
                        }
                    }
                }
                for await batch in group {
                    result.append(batch)
                }
            }
        }
        return result
    }

    private func openPulls(repoFullName: String, token: String?) async throws -> [PullRequestInfo] {
        let pulls: [APIPull] = try await fetchObject("/repos/\(repoFullName)/pulls", token: token, query: [
            URLQueryItem(name: "state", value: "open"),
            URLQueryItem(name: "per_page", value: "100"),
            URLQueryItem(name: "sort", value: "updated"),
            URLQueryItem(name: "direction", value: "desc")
        ])

        return pulls.map { pull in
            let author = PullRequestInfo.Author(
                login: pull.user?.login ?? "unbekannt",
                avatarURL: pull.user?.avatarUrl.flatMap(URL.init(string:))
            )
            return PullRequestInfo(
                id: pull.id,
                number: pull.number,
                title: pull.title,
                author: author,
                repoFullName: pull.base?.repo.fullName ?? repoFullName,
                url: URL(string: pull.htmlUrl) ?? URL(string: "https://github.com/\(repoFullName)")!,
                isDraft: pull.draft ?? false,
                createdAt: pull.createdAt,
                updatedAt: pull.updatedAt
            )
        }
    }

    /// GitHub only returns the mergeable state on the single-PR endpoint.
    /// Without a token the hourly request budget is 60, so fewer PRs are inspected.
    private func enrichWithMergeStatus(_ pulls: [PullRequestInfo], token: String?) async -> [PullRequestInfo] {
        let hasToken = !(token ?? "").isEmpty
        let limit = hasToken ? 120 : 12
        let candidates = pulls
            .filter { !$0.isDraft }
            .sorted { $0.updatedAt > $1.updatedAt }
            .prefix(limit)
            .map(\.id)
        guard !candidates.isEmpty else { return pulls }

        let byID = Dictionary(uniqueKeysWithValues: pulls.map { ($0.id, $0) })
        var details: [Int: APIPullDetail] = [:]

        for chunk in Array(candidates).chunked(into: 6).map({ Array($0) }) {
            await withTaskGroup(of: (Int, APIPullDetail?).self) { group in
                for id in chunk {
                    guard let pull = byID[id] else { continue }
                    group.addTask {
                        let detail: APIPullDetail? = try? await self.fetchObject(
                            "/repos/\(pull.repoFullName)/pulls/\(pull.number)",
                            token: token
                        )
                        return (id, detail)
                    }
                }
                for await (id, detail) in group {
                    if let detail { details[id] = detail }
                }
            }
        }

        var enriched = pulls
        for index in enriched.indices {
            guard let detail = details[enriched[index].id] else { continue }
            enriched[index].mergeable = detail.mergeable
            enriched[index].mergeState = detail.mergeableState
        }
        return enriched
    }

    // MARK: HTTP

    private func fetchObject<T: Decodable>(_ path: String, token: String?, query: [URLQueryItem] = []) async throws -> T {
        let data = try await getData(path, token: token, query: query)
        do {
            return try SharedStore.apiDecoder.decode(T.self, from: data)
        } catch {
            throw GitHubError.invalidResponse
        }
    }

    private func getData(_ path: String, token: String?, query: [URLQueryItem]) async throws -> Data {
        guard var components = URLComponents(string: "https://api.github.com" + path) else {
            throw GitHubError.invalidResponse
        }
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw GitHubError.invalidResponse }

        var request = URLRequest(url: url)
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw GitHubError.invalidResponse }
            switch http.statusCode {
            case 200..<300:
                return data
            case 401:
                throw GitHubError.unauthorized
            case 403, 429:
                if http.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0" {
                    throw GitHubError.rateLimited
                }
                throw GitHubError.http(http.statusCode)
            case 404:
                throw GitHubError.notFound
            default:
                throw GitHubError.http(http.statusCode)
            }
        } catch let error as GitHubError {
            throw error
        } catch {
            // URLSession errors can quote the request; strip anything that looks
            // like the token before the message reaches the UI or a log.
            let message = SecretRedaction.redact(error.localizedDescription, secrets: [token].compactMap { $0 })
            throw GitHubError.network(message)
        }
    }

    private func message(for error: Error) -> String {
        if let githubError = error as? GitHubError {
            return githubError.errorDescription ?? "Unbekannter Fehler."
        }
        return SecretRedaction.redact(error.localizedDescription)
    }
}

// MARK: - API payloads

private struct APIUser: Decodable {
    let login: String
    let avatarUrl: String?
    let type: String?
}

private struct APIRepo: Decodable {
    let fullName: String
    let archived: Bool?
    let disabled: Bool?
    let openIssuesCount: Int?
    let isPrivate: Bool?
    let owner: APIUser?

    private enum CodingKeys: String, CodingKey {
        case fullName
        case archived
        case disabled
        case openIssuesCount
        case owner
        case isPrivate = "private"
    }
}

private struct APIRepoRef: Decodable {
    let fullName: String
}

private struct APIPullBase: Decodable {
    let repo: APIRepoRef
}

private struct APIPull: Decodable {
    let id: Int
    let number: Int
    let title: String
    let user: APIUser?
    let htmlUrl: String
    let draft: Bool?
    let createdAt: Date
    let updatedAt: Date
    let base: APIPullBase?
}

private struct APIPullDetail: Decodable {
    let mergeable: Bool?
    let mergeableState: String?
}

extension Array {
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0 else { return [self] }
        var chunks: [[Element]] = []
        var index = 0
        while index < count {
            let end = Swift.min(index + size, count)
            chunks.append(Array(self[index..<end]))
            index = end
        }
        return chunks
    }
}
