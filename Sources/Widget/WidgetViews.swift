import SwiftUI

// MARK: - Small

struct SmallWidgetView: View {
    let snapshot: RepoCheckSnapshot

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

    private var rows: [SourceSummary] {
        snapshot.summaries.sorted { $0.openCount > $1.openCount }.prefix(4).map { $0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

            Divider().opacity(0.18).padding(.vertical, 7)

            if rows.isEmpty {
                Text("Noch keine Daten")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 5) {
                    ForEach(rows) { row in
                        WidgetSourceRow(summary: row)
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

    private var rows: [SourceSummary] {
        snapshot.summaries.sorted { $0.openCount > $1.openCount }.prefix(9).map { $0 }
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
                WidgetStat(value: snapshot.sources.count, label: "Quellen", tint: .secondary)
            }
            .padding(.vertical, 10)

            Divider().opacity(0.18)

            VStack(spacing: 5) {
                ForEach(rows) { row in
                    WidgetSourceRow(summary: row)
                }
            }
            .padding(.top, 8)

            Spacer(minLength: 0)

            if snapshot.lastRefreshFailed {
                Label("Letzte Aktualisierung fehlgeschlagen", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(.orange)
            }
        }
    }
}

// MARK: - Shared pieces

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

struct WidgetSourceRow: View {
    let summary: SourceSummary

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: summary.kind == .organization ? "building.2" : "shippingbox")
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                .frame(width: 12)

            Text(summary.title)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .lineLimit(1)

            if summary.kind == .organization {
                Text("\(summary.repoCount) Repos")
                    .font(.system(size: 8))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if summary.error != nil {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(.orange)
            }

            if summary.readyCount > 0 {
                Circle()
                    .fill(.green)
                    .frame(width: 5, height: 5)
            }

            Text("\(summary.openCount)")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(summary.openCount > 0 ? .primary : .tertiary)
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
