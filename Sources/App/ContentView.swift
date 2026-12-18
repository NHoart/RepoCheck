import AppKit
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showAddSheet = false

    var body: some View {
        NavigationSplitView {
            SidebarView(showAddSheet: $showAddSheet)
                .navigationSplitViewColumnWidth(min: 240, ideal: 270, max: 340)
        } detail: {
            DetailView(showAddSheet: $showAddSheet)
        }
        .frame(minWidth: 940, minHeight: 580)
        .sheet(isPresented: $showAddSheet) {
            AddSourceSheet()
                .environmentObject(model)
        }
        .task {
            await model.start()
        }
        .onReceive(NotificationCenter.default.publisher(for: .repocheckAddSource)) { _ in
            showAddSheet = true
        }
    }
}

// MARK: - Sidebar

struct SidebarView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var showAddSheet: Bool
    @State private var errorHelp: SourceErrorHelp?

    private var repositories: [TrackedSource] {
        model.visibleSources.filter { model.isOrganizationRepository($0) }
    }

    private var accounts: [TrackedSource] {
        model.visibleSources.filter { model.isAccountSource($0) }
    }

    private var organizations: [TrackedSource] {
        model.visibleSources.filter { $0.kind == .organization && !model.isAccountSource($0) }
    }

    var body: some View {
        List(selection: $model.selection) {
            Section("Übersicht") {
                overviewRow(.all, title: "Alle Pull Requests", icon: "tray.full", count: model.snapshot.openCount)
                overviewRow(.ready, title: "Bereit zum Mergen", icon: "checkmark.seal", count: model.snapshot.readyCount)
            }

            if !repositories.isEmpty {
                Section("Repositories") {
                    ForEach(repositories) { source in
                        sourceRow(source)
                    }
                }
            }

            if !accounts.isEmpty {
                Section("Konten") {
                    ForEach(accounts) { source in
                        sourceRow(source)
                    }
                }
            }

            if !organizations.isEmpty {
                Section("Organisationen") {
                    ForEach(organizations) { source in
                        sourceRow(source)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            footer
        }
        .sheet(item: $errorHelp) { help in
            SourceErrorHelpSheet(help: help, model: model) {
                Task { await model.refresh() }
            }
        }
    }

    private func overviewRow(_ selection: SidebarSelection, title: String, icon: String, count: Int) -> some View {
        Label(title, systemImage: icon)
            .badge(count)
            .tag(selection)
    }

    private func sourceRow(_ source: TrackedSource) -> some View {
        let summary = model.summary(for: source)
        return HStack(spacing: 7) {
            Image(systemName: source.kind == .organization
                  ? (model.isAccountSource(source) ? "person.crop.circle" : "building.2")
                  : "shippingbox")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(source.title)
                    .lineLimit(1)
                if source.kind == .organization {
                    Text("\(summary?.repoCount ?? 0) Repos")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            if let error = summary?.error {
                Button {
                    errorHelp = SourceErrorHelpBuilder.help(
                        for: error,
                        source: source,
                        isAccount: model.isAccountSource(source)
                    )
                } label: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                        .padding(2)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help(error)
                .accessibilityLabel("Fehler beheben")
            }
            if let ready = summary?.readyCount, ready > 0 {
                Circle()
                    .fill(.green)
                    .frame(width: 6, height: 6)
            }
            Text("\(summary?.openCount ?? 0)")
                .font(.system(size: 11, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .tag(SidebarSelection.source(source.id))
        .contextMenu {
            Button("Entfernen", role: .destructive) {
                model.removeSource(id: source.id)
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            HStack(spacing: 6) {
                if model.isRefreshing {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: "clock")
                        .font(.system(size: 10))
                }
                Text(model.lastUpdatedText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                SettingsLink {
                    Image(systemName: "gearshape")
                }
                .buttonStyle(.borderless)
                .help("Einstellungen (⌘,)")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .background(.bar)
    }
}

// MARK: - Detail

struct DetailView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var showAddSheet: Bool
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(spacing: 0) {
            if let message = model.message {
                MessageBanner(text: message, isError: model.messageIsError) {
                    model.dismissMessage()
                }
            }

            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        .navigationTitle(model.selectionTitle)
        .navigationSubtitle("\(model.filteredPulls.count) offen · \(model.readyCountInSelection) bereit")
        .searchable(text: $model.searchText, placement: .toolbar, prompt: "Pull Requests durchsuchen")
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Toggle(isOn: $model.onlyReady) {
                    Label("Nur bereit zum Mergen", systemImage: "checkmark.seal")
                }
                .toggleStyle(.button)
                .help("Nur Pull Requests anzeigen, die bereit zum Mergen sind")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    Task { await model.refresh() }
                } label: {
                    if model.isRefreshing {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Label("Aktualisieren", systemImage: "arrow.clockwise")
                    }
                }
                .help("Jetzt aktualisieren")
                .disabled(model.isRefreshing)

                Button {
                    showAddSheet = true
                } label: {
                    Label("Quelle hinzufügen", systemImage: "plus")
                }
                .help("Repository oder Organisation hinzufügen")

                SettingsLink {
                    Label("Einstellungen", systemImage: "gearshape")
                }
                .help("Einstellungen – Token, Intervall und Quellen (⌘,)")
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.snapshot.sources.isEmpty {
            OnboardingView(
                title: "Repositories hinzufügen",
                message: model.hasToken
                    ? "Trage ein Repository (owner/repo) oder eine ganze Organisation ein. RepoCheck prüft dann stündlich, ob neue Pull Requests zum Mergen bereit sind."
                    : "Trage ein öffentliches Repository (owner/repo) ein – das funktioniert auch ohne Login. Für private Repositories und Organisationen hinterlege einen GitHub-Token.",
                primaryTitle: "Repository hinzufügen",
                primaryAction: { showAddSheet = true },
                secondaryTitle: model.hasToken ? nil : "Token hinterlegen",
                secondaryAction: model.hasToken ? nil : { openSettings() }
            )
        } else if model.filteredPulls.isEmpty {
            emptyState
        } else {
            pullList
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(.green)
            Text(model.snapshot.lastRefreshFailed ? "Keine Daten" : "Alles erledigt")
                .font(.title3.weight(.semibold))
            Text(emptyMessage)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyMessage: String {
        if model.snapshot.lastRefreshFailed {
            return "Die letzte Aktualisierung ist fehlgeschlagen. Prüfe Token, Netzwerk und Token-Rechte."
        }
        if !model.searchText.isEmpty {
            return "Kein Pull Request passt zur Suche."
        }
        if model.onlyReady || model.selection == .ready {
            return "Momentan ist kein Pull Request bereit zum Mergen."
        }
        return "In den ausgewählten Quellen gibt es gerade keine offenen Pull Requests."
    }

    private var pullList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                ForEach(model.groupedPulls) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: "shippingbox")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Text(group.repo)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("\(group.pulls.count) offen")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        ForEach(group.pulls) { pull in
                            PullRequestRow(pull: pull)
                        }
                    }
                }
            }
            .padding(20)
        }
    }
}

// MARK: - Onboarding

struct OnboardingView: View {
    let title: String
    let message: String
    let primaryTitle: String
    let primaryAction: () -> Void
    let secondaryTitle: String?
    let secondaryAction: (() -> Void)?

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "arrow.triangle.pull")
                .font(.system(size: 42, weight: .light))
                .foregroundStyle(.tint)

            Text(title)
                .font(.title2.weight(.semibold))

            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)

            VStack(alignment: .leading, spacing: 10) {
                step(1, "Optional: Token für private Repos und Organisationen")
                step(2, "Repository oder Organisation hinzufügen")
                step(3, "RepoCheck prüft stündlich und meldet neue Pull Requests")
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
            .padding(.top, 4)

            HStack(spacing: 10) {
                Button(primaryTitle, action: primaryAction)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                if let secondaryTitle, let secondaryAction {
                    Button(secondaryTitle, action: secondaryAction)
                }
            }
            .padding(.top, 4)
        }
        .padding(44)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Text("\(number)")
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: 17, height: 17)
                .background(Circle().fill(Color.accentColor))
            Text(text)
                .font(.callout)
        }
    }
}

// MARK: - Banner

struct MessageBanner: View {
    let text: String
    let isError: Bool
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? .orange : .green)
            Text(text)
                .font(.callout)
                .lineLimit(2)
            Spacer()
            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(isError ? Color.orange.opacity(0.12) : Color.green.opacity(0.12))
        .overlay(alignment: .bottom) { Divider() }
    }
}
