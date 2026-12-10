import SwiftUI

/// One repository line in the widget.
struct WidgetRow: Identifiable {
    let id: String
    let title: String
    var openCount: Int
    var readyCount: Int
}

extension RepoCheckSnapshot {
    /// One row per repository that has open pull requests. An organization is split
    /// into its repositories, so its row does not hide them.
    /// Repositories with more open pull requests come first, equal counts by name.
    /// Without open pull requests there are no rows, so the widget stays empty.
    var widgetRows: [WidgetRow] {
        var rows: [WidgetRow] = []

        for pull in pulls {
            let key = pull.repoFullName.lowercased()
            if let index = rows.firstIndex(where: { $0.id == key }) {
                rows[index].openCount += 1
                if pull.readiness == .ready { rows[index].readyCount += 1 }
            } else {
                rows.append(WidgetRow(
                    id: key,
                    title: pull.repoFullName,
                    openCount: 1,
                    readyCount: pull.readiness == .ready ? 1 : 0
                ))
            }
        }

        return rows.sorted { lhs, rhs in
            guard lhs.openCount == rhs.openCount else { return lhs.openCount > rhs.openCount }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
    }

    /// Sources whose last fetch failed. Every widget size shows a warning for them.
    var failedSummaries: [SourceSummary] {
        summaries.filter { $0.error != nil }
    }

    /// True when the last refresh failed, even if no single source reports an error.
    var hasWidgetWarning: Bool {
        !failedSummaries.isEmpty || lastRefreshFailed
    }

    /// Link to the app, with the first failed source when there is one.
    var warningURL: URL {
        if let failed = failedSummaries.first {
            return URL(string: "repocheck://source/\(failed.id.uuidString)")!
        }
        return URL(string: "repocheck://open")!
    }
}

// MARK: - Small

struct SmallWidgetView: View {
    let snapshot: RepoCheckSnapshot

    private var warningText: String {
        if let failed = snapshot.failedSummaries.first {
            return snapshot.failedSummaries.count == 1
                ? "Fehler: \(failed.title)"
                : "\(snapshot.failedSummaries.count) Quellen mit Fehler"
        }
        return "Letzte Aktualisierung fehlgeschlagen"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: "arrow.triangle.pull")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.blue)
                Text("RepoCheck")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                Spacer()
                if !snapshot.newPullIDs.isEmpty {
                    Circle()
                        .fill(.blue)
                        .frame(width: 5, height: 5)
                }
            }

            Spacer(minLength: 4)

            Text("\(snapshot.openCount)")
                .font(.system(size: 40, weight: .bold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())

            Text(snapshot.openCount == 1 ? "offener Pull Request" : "offene Pull Requests")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer(minLength: 6)

            if snapshot.hasWidgetWarning {
                Link(destination: snapshot.warningURL) {
                    HStack(spacing: 4) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 9))
                        Text(warningText)
                            .font(.system(size: 9, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(.orange)
                    .padding(.bottom, 4)
                }
            }

            HStack(spacing: 4) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(.green)
                Text("\(snapshot.readyCount) bereit")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(snapshot.updatedAt, format: .dateTime.hour().minute())
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(2)
    }
}

// MARK: - Medium

struct MediumWidgetView: View {
    let snapshot: RepoCheckSnapshot

    private var rows: [WidgetRow] {
        Array(snapshot.widgetRows.prefix(4))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

            if snapshot.hasWidgetWarning {
                Link(destination: snapshot.warningURL) {
                    WidgetErrorBanner(snapshot: snapshot, compact: true)
                }
            } else {
                Divider().opacity(0.18).padding(.vertical, 7)
            }

            if rows.isEmpty {
                Text("Keine offenen Pull Requests")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 5) {
                    ForEach(rows) { row in
                        WidgetRepoRow(row: row)
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                Text("RepoCheck")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text("\(snapshot.openCount)")
                        .font(.system(size: 24, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Text("offen")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            HStack(spacing: 4) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(.green)
                Text("\(snapshot.readyCount) bereit")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(Capsule().fill(.green.opacity(0.14)))
        }
    }
}

// MARK: - Large

struct LargeWidgetView: View {
    let snapshot: RepoCheckSnapshot

    private var rows: [WidgetRow] {
        let limit = snapshot.hasWidgetWarning ? 7 : 9
        return Array(snapshot.widgetRows.prefix(limit))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("RepoCheck")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                    Text("Pull-Request-Übersicht")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                }
                Spacer()
                Text(snapshot.updatedAt, format: .dateTime.hour().minute())
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
            }

            HStack(spacing: 22) {
                WidgetStat(value: snapshot.openCount, label: "offen", tint: .blue)
                WidgetStat(value: snapshot.readyCount, label: "bereit zum Mergen", tint: .green)
                WidgetStat(value: snapshot.widgetRows.count, label: "Repos", tint: .secondary)
            }
            .padding(.vertical, 10)

            Divider().opacity(0.18)

            if snapshot.hasWidgetWarning {
                Link(destination: snapshot.warningURL) {
                    WidgetErrorBanner(snapshot: snapshot, errorLines: 2)
                }
                .padding(.top, 8)
            }

            if rows.isEmpty {
                Text("Keine offenen Pull Requests")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.top, 10)
            } else {
                VStack(spacing: 5) {
                    ForEach(rows) { row in
                        WidgetRepoRow(row: row)
                    }
                }
                .padding(.top, 8)
            }

            Spacer(minLength: 0)
        }
    }
}

// MARK: - Shared pieces

struct WidgetErrorBanner: View {
    let snapshot: RepoCheckSnapshot
    var compact: Bool = false
    var errorLines: Int = 1

    private var failed: [SourceSummary] { snapshot.failedSummaries }

    var body: some View {
        HStack(alignment: .top, spacing: 5) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 9, weight: .semibold))
            if compact {
                Text(compactText)
                    .font(.system(size: 9, weight: .semibold))
                    .lineLimit(1)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 10, weight: .semibold))
                    if let detail = detail {
                        Text(detail)
                            .font(.system(size: 9))
                            .lineLimit(errorLines)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.orange)
        .padding(.horizontal, 6)
        .padding(.vertical, compact ? 2 : 4)
        .background(RoundedRectangle(cornerRadius: 5).fill(.orange.opacity(0.14)))
    }

    private var title: String {
        if failed.isEmpty {
            return "Letzte Aktualisierung fehlgeschlagen"
        }
        return failed.count == 1 ? "1 Quelle mit Fehler" : "\(failed.count) Quellen mit Fehler"
    }

    private var detail: String? {
        if let error = failed.first?.error {
            return error
        }
        return failed.isEmpty ? snapshot.errorMessage : nil
    }

    private var compactText: String {
        if failed.isEmpty {
            return "Letzte Aktualisierung fehlgeschlagen"
        }
        if failed.count > 1 {
            return "\(failed.count) Quellen mit Fehler"
        }
        return failed.first?.error ?? "1 Quelle mit Fehler"
    }
}

struct WidgetStat: View {
    let value: Int
    let label: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("\(value)")
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint)
            Text(label)
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

struct WidgetRepoRow: View {
    let row: WidgetRow

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "shippingbox")
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                .frame(width: 12)

            Text(row.title)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .lineLimit(1)

            Spacer(minLength: 4)

            if row.readyCount > 0 {
                Circle()
                    .fill(.green)
                    .frame(width: 5, height: 5)
            }

            Text("\(row.openCount)")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(row.openCount > 0 ? .primary : .tertiary)
        }
    }
}

struct EmptyWidgetView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "arrow.triangle.pull")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.blue)
                Text("RepoCheck")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
            }
            Spacer()
            Text("Keine Quellen")
                .font(.system(size: 13, weight: .semibold))
            Text("Öffne RepoCheck und füge ein Repository oder eine Organisation hinzu.")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct WidgetBackground: View {
    var body: some View {
        LinearGradient(
            colors: [Color(red: 0.09, green: 0.11, blue: 0.18), Color(red: 0.05, green: 0.06, blue: 0.10)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

// MARK: - Preview data (widget gallery / render check)

extension RepoCheckSnapshot {
    static var sample: RepoCheckSnapshot {
        let repoID = UUID()
        let orgID = UUID()
        let sources = [
            TrackedSource(id: repoID, kind: .repository, owner: "apple", repo: "swift"),
            TrackedSource(id: orgID, kind: .organization, owner: "github")
        ]
        let summaries = [
            SourceSummary(id: repoID, kind: .repository, title: "apple/swift", openCount: 2, readyCount: 1, repoCount: 1, error: nil),
            SourceSummary(id: orgID, kind: .organization, title: "github", openCount: 1, readyCount: 1, repoCount: 4, error: nil)
        ]
        let pulls = [
            PullRequestInfo(
                id: 1,
                number: 42,
                title: "Fix concurrency warning",
                author: .init(login: "octocat", avatarURL: nil),
                repoFullName: "apple/swift",
                url: URL(string: "https://github.com/apple/swift/pull/42")!,
                isDraft: false,
                createdAt: Date(timeIntervalSince1970: 1_700_000_000),
                updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
                mergeable: true,
                mergeState: "clean",
                sourceIDs: [repoID]
            ),
            PullRequestInfo(
                id: 2,
                number: 43,
                title: "Update documentation",
                author: .init(login: "mona", avatarURL: nil),
                repoFullName: "apple/swift",
                url: URL(string: "https://github.com/apple/swift/pull/43")!,
                isDraft: false,
                createdAt: Date(timeIntervalSince1970: 1_700_000_000),
                updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
                mergeable: true,
                mergeState: "blocked",
                sourceIDs: [repoID]
            ),
            PullRequestInfo(
                id: 3,
                number: 7,
                title: "Add widget support",
                author: .init(login: "hubot", avatarURL: nil),
                repoFullName: "github/hub",
                url: URL(string: "https://github.com/github/hub/pull/7")!,
                isDraft: false,
                createdAt: Date(timeIntervalSince1970: 1_700_000_000),
                updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
                mergeable: true,
                mergeState: "clean",
                sourceIDs: [orgID]
            )
        ]
        return RepoCheckSnapshot(
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            sources: sources,
            summaries: summaries,
            pulls: pulls,
            newPullIDs: []
        )
    }
}
