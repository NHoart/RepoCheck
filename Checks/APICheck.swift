import Darwin
import Foundation

/// Runs the real RepoCheck client against the live GitHub REST API and checks
/// the mapped values against the raw JSON of the same responses.
///
///   ./check.sh                       # anonym, öffentliches Repo github/explore
///   ./check.sh cli/cli               # anderes Repository
///   GITHUB_TOKEN=ghp_… ./check.sh    # mit Token (private Repos, höhere Limits)
///
/// Exit-Code 0 = alle Prüfungen bestanden.

@main
struct APICheck {
    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        let environment = ProcessInfo.processInfo.environment
        let repositorySpec = arguments.first
            ?? environment["REPO"]
            ?? "github/explore"
        let token = environment["GITHUB_TOKEN"].flatMap { value -> String? in
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }

        guard let slash = repositorySpec.firstIndex(of: "/") else {
            print("FAIL: Repository muss als owner/repo angegeben werden, war: \(repositorySpec)")
            exit(2)
        }
        let owner = String(repositorySpec[..<slash])
        let repo = String(repositorySpec[repositorySpec.index(after: slash)...])
        guard !owner.isEmpty, !repo.isEmpty else {
            print("FAIL: Repository muss als owner/repo angegeben werden, war: \(repositorySpec)")
            exit(2)
        }

        print("RepoCheck GitHub-API-Check")
        print("  Repository: \(repositorySpec)")
        print("  Auth:       \(token == nil ? "anonym (nur öffentliche Repositories, 60 Anfragen/Stunde)" : "Token aus GITHUB_TOKEN")")
        print("")

        let source = TrackedSource(kind: .repository, owner: owner, repo: repo)
        let client = GitHubClient()
        let start = Date()
        let result = await client.fetch(sources: [source], token: token)
        let duration = Date().timeIntervalSince(start)

        var problems: [String] = []
        print(String(format: "Client: %d offene PRs, %d Quellenfehler, %.2fs", result.pulls.count, result.failures.count, duration))
        for failure in result.failures.values {
            problems.append("Quellenfehler: \(failure)")
        }

        guard !result.pulls.isEmpty else {
            print("FAIL: keine offenen Pull Requests erhalten – ohne Daten ist der Mapper nicht prüfbar.")
            exit(1)
        }

        print("")
        print("Gemappte Pull Requests (RepoCheck-Modell):")
        for pull in result.pulls.sorted(by: { $0.number > $1.number }) {
            let mergeable = pull.mergeable.map { $0 ? "true" : "false" } ?? "nil"
            print("  #\(pull.number)  @\(pull.author.login)  \(pull.repoFullName)  draft=\(pull.isDraft)  mergeable=\(mergeable)  state=\(pull.mergeState ?? "nil")  -> \(pull.readiness.rawValue) (\(pull.readiness.label))")
            print("           \"\(pull.title)\"")
        }

        // 1) Mapped values must be non-empty and structurally plausible.
        for pull in result.pulls {
            if pull.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                problems.append("#\(pull.number): Titel ist leer")
            }
            if pull.author.login.isEmpty || pull.author.login == "unbekannt" {
                problems.append("#\(pull.number): Autor-Login fehlt")
            }
            if !pull.repoFullName.contains("/") {
                problems.append("#\(pull.number): Repo ist '\(pull.repoFullName)', erwartet owner/repo")
            }
            if pull.number <= 0 {
                problems.append("#\(pull.number): ungültige PR-Nummer")
            }
            if pull.url.host != "github.com" {
                problems.append("#\(pull.number): unerwartete URL \(pull.url.absoluteString)")
            }
        }

        // 2) Compare against the raw GitHub JSON of the same list endpoint.
        do {
            let rawPulls = try await rawList(repository: repositorySpec, token: token)
            print("")
            print("Roh-JSON (Liste): \(rawPulls.count) Einträge; Felder pro PR: \(rawPulls.first.map { $0.keys.sorted().joined(separator: ", ") } ?? "-")")

            if rawPulls.count <= 100, rawPulls.count != result.pulls.count {
                problems.append("Anzahl weicht ab: roh \(rawPulls.count), gemappt \(result.pulls.count)")
            }

            var rawByNumber: [Int: [String: Any]] = [:]
            for raw in rawPulls {
                if let number = raw["number"] as? Int { rawByNumber[number] = raw }
            }

            var compared = 0
            for pull in result.pulls {
                guard let raw = rawByNumber[pull.number] else {
                    problems.append("#\(pull.number): fehlt in der rohen Antwort")
                    continue
                }
                compared += 1
                let rawTitle = raw["title"] as? String ?? ""
                let rawLogin = (raw["user"] as? [String: Any])?["login"] as? String ?? ""
                let rawRepo = ((raw["base"] as? [String: Any])?["repo"] as? [String: Any])?["full_name"] as? String ?? ""
                let rawDraft = raw["draft"] as? Bool ?? false
                let rawURL = raw["html_url"] as? String ?? ""

                if rawTitle != pull.title { problems.append("#\(pull.number): Titel '\(pull.title)' != roh '\(rawTitle)'") }
                if rawLogin != pull.author.login { problems.append("#\(pull.number): Autor '\(pull.author.login)' != roh '\(rawLogin)'") }
                if rawRepo != pull.repoFullName { problems.append("#\(pull.number): Repo '\(pull.repoFullName)' != roh '\(rawRepo)'") }
                if rawDraft != pull.isDraft { problems.append("#\(pull.number): draft \(pull.isDraft) != roh \(rawDraft)") }
                if rawURL != pull.url.absoluteString { problems.append("#\(pull.number): URL weicht ab") }

                let expected = expectedReadiness(draft: rawDraft, mergeable: pull.mergeable, state: pull.mergeState)
                if expected != pull.readiness {
                    problems.append("#\(pull.number): readiness \(pull.readiness.rawValue) != erwartet \(expected.rawValue)")
                }
            }
            print("Vergleich Modell <-> Roh-JSON: \(compared) PRs, Abweichungen: \(problems.filter { $0.hasPrefix("#") }.count)")

            // 3) Merge status from the real detail endpoint.
            let withDetails = result.pulls.filter { $0.mergeState != nil }.prefix(3)
            if result.pulls.count > 0 && withDetails.isEmpty {
                print("")
                print("Hinweis: Kein PR mit Merge-Detailstatus – evtl. Rate-Limit oder alle PRs sind Entwürfe.")
            }
            for pull in withDetails {
                let detail = try await rawDetail(repository: repositorySpec, number: pull.number, token: token)
                let rawMergeable = detail["mergeable"] as? Bool
                let rawState = detail["mergeable_state"] as? String
                let rawDraft = detail["draft"] as? Bool ?? false
                print("")
                print("Detail #\(pull.number): mergeable_state=\(rawState ?? "nil"), mergeable=\(rawMergeable.map { "\($0)" } ?? "nil"), draft=\(rawDraft) -> Modell \(pull.mergeState ?? "nil") / \(pull.readiness.rawValue)")
                if rawState != pull.mergeState {
                    problems.append("#\(pull.number): mergeable_state '\(pull.mergeState ?? "nil")' != roh '\(rawState ?? "nil")'")
                }
                if rawMergeable != pull.mergeable {
                    problems.append("#\(pull.number): mergeable '\(String(describing: pull.mergeable))' != roh '\(String(describing: rawMergeable))'")
                }
                let expected = expectedReadiness(draft: rawDraft, mergeable: rawMergeable, state: rawState)
                if expected != pull.readiness {
                    problems.append("#\(pull.number): readiness \(pull.readiness.rawValue) != erwartet \(expected.rawValue)")
                }
            }
        } catch {
            problems.append("Vergleich mit Roh-JSON fehlgeschlagen: \(error)")
        }

        print("")
        if problems.isEmpty {
            print("ERGEBNIS: OK – echte GitHub-Antwort wird korrekt auf Titel, Autor, Repo und Merge-Status abgebildet.")
            exit(0)
        } else {
            print("ERGEBNIS: FEHLER (\(problems.count))")
            for problem in problems {
                print("  - \(problem)")
            }
            exit(1)
        }
    }

    /// The mapping RepoCheck promises, written out independently of Models.swift.
    private static func expectedReadiness(draft: Bool, mergeable: Bool?, state: String?) -> MergeReadiness {
        if draft { return .draft }
        if mergeable == false { return .conflicts }
        switch (state ?? "").lowercased() {
        case "clean": return .ready
        case "dirty", "conflicted": return .conflicts
        case "blocked", "has_hooks": return .blocked
        case "behind": return .behind
        case "unstable": return .checksFailed
        default: return .unknown
        }
    }

    // MARK: Raw GitHub requests

    private static func rawList(repository: String, token: String?) async throws -> [[String: Any]] {
        var components = URLComponents(string: "https://api.github.com/repos/\(repository)/pulls")!
        components.queryItems = [
            URLQueryItem(name: "state", value: "open"),
            URLQueryItem(name: "per_page", value: "100"),
            URLQueryItem(name: "sort", value: "updated"),
            URLQueryItem(name: "direction", value: "desc")
        ]
        let json = try await getJSON(components.url!, token: token)
        return json as? [[String: Any]] ?? []
    }

    private static func rawDetail(repository: String, number: Int, token: String?) async throws -> [String: Any] {
        let url = URL(string: "https://api.github.com/repos/\(repository)/pulls/\(number)")!
        let json = try await getJSON(url, token: token)
        return json as? [String: Any] ?? [:]
    }

    private static func getJSON(_ url: URL, token: String?) async throws -> Any {
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("RepoCheckCheck/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        if let token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw GitHubError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw GitHubError.http(http.statusCode)
        }
        return try JSONSerialization.jsonObject(with: data)
    }
}
