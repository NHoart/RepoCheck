import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showTokenField = false
    @State private var confirmRemoveToken = false
    @State private var collapsedRepositoryOwners: Set<String> = []

    @AppStorage(UpdateChecker.automaticChecksKey) private var automaticUpdateChecks = true
    @ObservedObject private var updates = UpdateChecker.shared
    @State private var manualUpdate: UpdateInfo?
    @State private var manualUpdateStatus: String?
    @State private var errorHelp: SourceErrorHelp?

    var body: some View {
        Form {
            Section("GitHub") {
                if model.hasToken {
                    LabeledContent("Status") {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                            Text(model.accountLogin.map { "Verbunden als @\($0)" } ?? "Token hinterlegt")
                        }
                    }
                } else {
                    LabeledContent("Status") {
                        HStack(spacing: 6) {
                            Image(systemName: "info.circle.fill")
                                .foregroundStyle(.orange)
                            Text("Kein Token – nur öffentliche Repositories")
                        }
                    }
                }

                if showTokenField || !model.hasToken {
                    SecureField("Personal Access Token", text: $model.tokenDraft)
                        .textFieldStyle(.roundedBorder)
                }

                HStack(spacing: 10) {
                    Button(showTokenField || !model.hasToken ? "Token speichern" : "Token ersetzen") {
                        if showTokenField || !model.hasToken {
                            Task { await model.saveToken() }
                        } else {
                            showTokenField = true
                        }
                    }
                    .disabled(model.isVerifyingToken || (showTokenField && model.tokenDraft.trimmed.isEmpty))

                    if model.isVerifyingToken {
                        ProgressView()
                            .controlSize(.small)
                    }

                    if model.hasToken {
                        Button("Token entfernen", role: .destructive) {
                            confirmRemoveToken = true
                        }
                        .help("Token aus dem Schlüsselbund löschen")
                    }

                    Spacer()

                    Link("Token erstellen", destination: URL(string: "https://github.com/settings/tokens/new?scopes=repo,read:org&description=RepoCheck")!)
                }

                Text("Ohne Token liest RepoCheck öffentliche Repositories (60 Anfragen/Stunde). Mit Token sind private Repositories und Organisationen möglich – benötigte Rechte: repo und read:org. Der Token wird im macOS-Schlüsselbund gespeichert.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let error = model.settingsError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Section("Aktualisierung") {
                Picker("Intervall", selection: $model.refreshIntervalMinutes) {
                    Text("Alle 15 Minuten").tag(15)
                    Text("Alle 30 Minuten").tag(30)
                    Text("Stündlich").tag(60)
                    Text("Alle 2 Stunden").tag(120)
                }

                Toggle("Benachrichtigung bei neuen Pull Requests", isOn: $model.notificationsEnabled)

                LabeledContent("Letzte Aktualisierung", value: model.lastUpdatedText)

                Button("Jetzt aktualisieren") {
                    Task { await model.refresh() }
                }
                .disabled(model.isRefreshing || model.snapshot.sources.isEmpty)

                Text("RepoCheck prüft automatisch, solange die App läuft – auch nach dem Aufwachen des Macs.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Quellen") {
                if model.snapshot.sources.isEmpty {
                    Text("Noch keine Repositories oder Organisationen hinzugefügt.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.visibleSources) { source in
                        sourceRow(source)
                    }

                    if let note = model.duplicateSourcesNote {
                        Label(note, systemImage: "arrow.triangle.merge")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            Section("Sichtbare Repositories") {
                Text("Alle Repositories, die der hinterlegte Token lesen darf – eigene, freigegebene und die von Organisationen. Mit dem Knopf in jeder Zeile fügst du ein Repository als Quelle hinzu oder entfernst es wieder.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if !model.hasToken {
                    Label("Ohne Token kennt RepoCheck nur die manuell hinzugefügten öffentlichen Repositories.", systemImage: "key")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if model.isLoadingVisibleRepositories && model.visibleRepositories.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Lade Repositories …")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                } else if let error = model.visibleRepositoriesError {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Erneut laden") {
                            Task { await model.loadVisibleRepositories(force: true) }
                        }
                    }
                } else if model.visibleRepositories.isEmpty {
                    Text(model.visibleRepositoriesLoaded ? "Der Token sieht keine Repositories." : "Noch nicht geladen.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    LabeledContent("Repositories", value: "\(model.visibleRepositories.count)")

                    ForEach(visibleRepositoryGroups) { group in
                        DisclosureGroup(isExpanded: expansion(for: group.id)) {
                            ForEach(group.repositories) { repository in
                                repositoryRow(repository)
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: group.isOrganization ? "building.2" : "person.crop.circle")
                                    .foregroundStyle(.secondary)
                                Text(group.owner)
                                Text(group.isOrganization ? "Organisation" : "Konto")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                if group.trackedCount > 0 {
                                    Label("\(group.trackedCount)", systemImage: "checkmark.circle.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.green)
                                }
                                Text("\(group.repositories.count)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                if model.hasToken {
                    HStack(spacing: 10) {
                        Button("Neu laden") {
                            Task { await model.loadVisibleRepositories(force: true) }
                        }
                        .disabled(model.isLoadingVisibleRepositories)

                        if model.isLoadingVisibleRepositories && !model.visibleRepositories.isEmpty {
                            ProgressView()
                                .controlSize(.small)
                        }

                        Spacer()

                        Link("Auf GitHub öffnen", destination: URL(string: "https://github.com/settings/repositories")!)
                    }
                }
            }

            Section("App-Updates") {
                LabeledContent("Version", value: UpdateChecker.currentVersion)

                Toggle("Automatisch nach Updates suchen", isOn: $automaticUpdateChecks)

                HStack(spacing: 10) {
                    Button("Jetzt nach Updates suchen") {
                        Task { await checkForUpdates() }
                    }
                    .disabled(updates.isChecking)

                    if updates.isChecking {
                        ProgressView()
                            .controlSize(.small)
                    }
                }

                if let manualUpdateStatus {
                    Text(manualUpdateStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text("RepoCheck prüft beim Start höchstens einmal pro Tag auf eine neue Version. Liegt die App in den Anwendungen, lädt sie das Update, prüft Prüfsumme und Signatur und ersetzt sich selbst.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .padding(.horizontal, 6)
        .frame(minWidth: 500, idealWidth: 520, minHeight: 520, idealHeight: 620)
        .sheet(item: $manualUpdate) { update in
            UpdateSheet(update: update)
        }
        .sheet(item: $errorHelp) { help in
            SourceErrorHelpSheet(help: help, model: model) {
                Task { await model.refresh() }
            }
        }
        .confirmationDialog("GitHub-Token entfernen?", isPresented: $confirmRemoveToken) {
            Button("Token entfernen", role: .destructive) {
                model.removeToken()
                showTokenField = !model.hasToken
            }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Der Token wird aus dem macOS-Schlüsselbund gelöscht. Danach liest RepoCheck nur noch öffentliche Repositories; du kannst jederzeit einen neuen Token hinterlegen.")
        }
        .onAppear {
            showTokenField = !model.hasToken
        }
        .task {
            await model.loadVisibleRepositories()
        }
    }

    // MARK: Updates

    private func checkForUpdates() async {
        manualUpdateStatus = nil
        switch await UpdateChecker.shared.checkForUpdates() {
        case .update(let update):
            manualUpdate = update
        case .upToDate:
            manualUpdateStatus = "Du nutzt bereits die neueste Version (\(UpdateChecker.currentVersion))."
        case .busy:
            manualUpdateStatus = "Eine Update-Suche läuft bereits."
        case .failed(let message):
            manualUpdateStatus = "Die Update-Suche ist fehlgeschlagen: \(message)"
        }
    }

    // MARK: Visible repositories

    private struct RepositoryOwnerGroup: Identifiable {
        var owner: String
        var isOrganization: Bool
        var repositories: [VisibleRepository]
        var trackedCount: Int

        var id: String { owner.lowercased() }
    }

    private var visibleRepositoryGroups: [RepositoryOwnerGroup] {
        Dictionary(grouping: model.visibleRepositories) { $0.owner.lowercased() }
            .compactMap { _, repositories -> RepositoryOwnerGroup? in
                guard let first = repositories.first else { return nil }
                return RepositoryOwnerGroup(
                    owner: first.owner,
                    isOrganization: repositories.contains { $0.ownerIsOrganization },
                    repositories: repositories,
                    trackedCount: repositories.filter { model.isTracked(repoFullName: $0.fullName) }.count
                )
            }
            .sorted { $0.owner.localizedCaseInsensitiveCompare($1.owner) == .orderedAscending }
    }

    private func expansion(for owner: String) -> Binding<Bool> {
        Binding(
            get: { !collapsedRepositoryOwners.contains(owner) },
            set: { isExpanded in
                if isExpanded {
                    collapsedRepositoryOwners.remove(owner)
                } else {
                    collapsedRepositoryOwners.insert(owner)
                }
            }
        )
    }

    private func repositoryRow(_ repository: VisibleRepository) -> some View {
        let directSource = model.repositorySource(repoFullName: repository.fullName)
        let organization = model.organizationSource(repoFullName: repository.fullName)

        return HStack(spacing: 8) {
            Image(systemName: repository.isPrivate ? "lock.fill" : "globe")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .help(repository.isPrivate ? "Privates Repository" : "Öffentliches Repository")
            Text(repository.name)
                .lineLimit(1)
                .truncationMode(.middle)
            if repository.isArchived {
                Text("archiviert")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if let organization {
                Label("über \(organization.owner)", systemImage: "checkmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(.green)
                    .help("Wird über \(organization.title) beobachtet")
            } else if directSource != nil {
                Label("Quelle", systemImage: "checkmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(.green)
            }
            if organization == nil {
                Button {
                    if directSource != nil {
                        model.removeRepositorySource(repository)
                    } else {
                        model.addRepositorySource(repository)
                    }
                } label: {
                    Image(systemName: directSource == nil ? "plus.circle" : "minus.circle")
                }
                .buttonStyle(.borderless)
                .help(directSource == nil ? "Als Quelle hinzufügen" : "Als Quelle entfernen")
                .accessibilityLabel(directSource == nil ? "Als Quelle hinzufügen" : "Als Quelle entfernen")
            }
        }
    }

    private func sourceRow(_ source: TrackedSource) -> some View {
        let summary = model.summary(for: source)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Image(systemName: source.kind == .organization
                      ? (model.isAccountSource(source) ? "person.crop.circle" : "building.2")
                      : "shippingbox")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(source.title)
                    Text(source.kind == .organization && model.isAccountSource(source)
                         ? "Konto"
                         : source.kind.label)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let summary {
                    Text(source.kind == .organization
                         ? "\(summary.repoCount) Repos · \(summary.openCount) offen"
                         : "\(summary.openCount) offen")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button {
                    model.removeSource(id: source.id)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("Quelle entfernen")
            }

            if let error = summary?.error {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Lösen") {
                        errorHelp = SourceErrorHelpBuilder.help(
                            for: error,
                            source: source,
                            isAccount: model.isAccountSource(source)
                        )
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .help("Anleitung zum Beheben des Fehlers")
                }
            }
        }
    }
}

// MARK: - Source error help

/// A short guide that tells the user what is wrong with a source and how to fix it.
struct SourceErrorHelp: Identifiable {
    let id = UUID()
    var sourceTitle: String
    var error: String
    var title: String
    var problem: String
    var steps: [String]
    var linkTitle: String?
    var linkURL: URL?
    var offersTokenReplace: Bool
}

enum SourceErrorHelpBuilder {
    static func help(for error: String, source: TrackedSource, isAccount: Bool) -> SourceErrorHelp {
        let text = error.lowercased()
        let tokenURL = URL(string: "https://github.com/settings/tokens")!
        let newTokenURL = URL(string: "https://github.com/settings/tokens/new?scopes=repo,read:org&description=RepoCheck")!
        let statusURL = URL(string: "https://www.githubstatus.com")!

        func make(_ title: String, _ problem: String, _ steps: [String], link: String? = nil, url: URL? = nil, tokenField: Bool = false) -> SourceErrorHelp {
            SourceErrorHelp(
                sourceTitle: source.title,
                error: error,
                title: title,
                problem: problem,
                steps: steps,
                linkTitle: link,
                linkURL: url,
                offersTokenReplace: tokenField
            )
        }

        if text.contains("token ungültig") || text.contains("abgelaufen") {
            return make(
                "Token ungültig",
                "GitHub hat den Token abgelehnt. Der Token ist abgelaufen oder wurde gelöscht.",
                [
                    "Öffne die Token-Seite auf GitHub.",
                    "Erstelle einen neuen Token mit den Rechten repo und read:org.",
                    "Füge den neuen Token unten ein und klicke auf „Token speichern“."
                ],
                link: "Token auf GitHub erstellen",
                url: newTokenURL,
                tokenField: true
            )
        }

        if text.contains("api-limit") {
            return make(
                "GitHub-Limit erreicht",
                "GitHub hat zu viele Anfragen von dieser Adresse bekommen. Ohne Token erlaubt GitHub nur 60 Anfragen pro Stunde.",
                [
                    "Warte bis zur nächsten Stunde.",
                    "Oder füge unten einen Token ein. Mit Token erlaubt GitHub 5000 Anfragen pro Stunde.",
                    "Klicke auf „Token speichern“."
                ],
                link: "Token auf GitHub erstellen",
                url: newTokenURL,
                tokenField: true
            )
        }

        if text.contains("keine repositories sichtbar") {
            if isAccount {
                return make(
                    "Konto nicht lesbar",
                    "GitHub liefert keine Repositories für dein Konto. Meist fehlt dem Token das Recht repo.",
                    [
                        "Öffne den Token auf GitHub und prüfe das Recht repo.",
                        "Füge unten einen Token mit dem Recht repo ein.",
                        "Klicke auf „Token speichern“."
                    ],
                    link: "Token auf GitHub öffnen",
                    url: tokenURL,
                    tokenField: true
                )
            }
            return make(
                "Organisation nicht lesbar",
                "GitHub liefert keine Repositories für \(source.title). Meist fehlt dem Token das Recht read:org. Bei Organisationen mit SAML SSO muss der Token zusätzlich für die Organisation freigegeben sein.",
                [
                    "Öffne den Token auf GitHub und prüfe das Recht read:org.",
                    "Gib den Token für die Organisation frei, wenn die Organisation SAML SSO nutzt.",
                    "Prüfe, ob dein Konto Mitglied der Organisation ist.",
                    "Füge unten einen Token mit dem Recht read:org ein und klicke auf „Token speichern“."
                ],
                link: "Token auf GitHub öffnen",
                url: tokenURL,
                tokenField: true
            )
        }

        if text.contains("keine öffentlichen repositories") {
            return make(
                "Token nötig",
                "Ohne Token sieht GitHub nur öffentliche Repositories. Für diese Quelle brauchst du einen Token.",
                [
                    "Erstelle einen Token mit den Rechten repo und read:org.",
                    "Füge den Token unten ein.",
                    "Klicke auf „Token speichern“."
                ],
                link: "Token auf GitHub erstellen",
                url: newTokenURL,
                tokenField: true
            )
        }

        if text.contains("netzwerkfehler") {
            return make(
                "Netzwerkfehler",
                "RepoCheck konnte GitHub nicht erreichen.",
                [
                    "Prüfe die Internetverbindung.",
                    "Prüfe VPN und Firewall. Beide können GitHub blockieren.",
                    "Klicke auf „Jetzt aktualisieren“."
                ],
                link: "GitHub-Status öffnen",
                url: statusURL
            )
        }

        if text.contains("nicht gefunden") {
            return make(
                "Quelle nicht gefunden",
                "GitHub findet \(source.title) nicht. Der Name ist falsch, oder der Token hat keinen Zugriff.",
                [
                    "Prüfe den Namen der Quelle.",
                    "Prüfe, ob der Token Zugriff auf die Quelle hat.",
                    "Klicke auf „Jetzt aktualisieren“."
                ],
                link: "Quelle auf GitHub öffnen",
                url: URL(string: "https://github.com/\(source.owner)\(source.kind == .repository ? "/\(source.repo)" : "")")
            )
        }

        if text.contains("http") {
            return make(
                "GitHub antwortet mit einem Fehler",
                "GitHub hat die Anfrage mit einem HTTP-Fehler beantwortet. Oft ist der Dienst gerade gestört.",
                [
                    "Prüfe den GitHub-Status.",
                    "Warte kurz und klicke dann auf „Jetzt aktualisieren“.",
                    "Bleibt der Fehler, prüfe den Token."
                ],
                link: "GitHub-Status öffnen",
                url: statusURL
            )
        }

        return make(
            "Quelle konnte nicht geladen werden",
            "RepoCheck konnte die Quelle nicht laden.",
            [
                "Klicke auf „Jetzt aktualisieren“.",
                "Prüfe den Token und seine Rechte.",
                "Prüfe den Namen der Quelle."
            ],
            link: "Token auf GitHub öffnen",
            url: tokenURL
        )
    }
}

struct SourceErrorHelpSheet: View {
    let help: SourceErrorHelp
    @ObservedObject var model: AppModel
    let onRefresh: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var tokenSaved = false

    init(help: SourceErrorHelp, model: AppModel, onRefresh: @escaping () -> Void) {
        self.help = help
        self.model = model
        self.onRefresh = onRefresh
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(help.title)
                    .font(.title3.weight(.semibold))
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(help.sourceTitle)
                    .font(.callout.weight(.medium))
                Text(help.error)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text(help.problem)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 8) {
                Text("So behebst du den Fehler")
                    .font(.headline)
                ForEach(Array(help.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(index + 1)")
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .frame(width: 17, height: 17)
                            .background(Circle().fill(Color.accentColor))
                        Text(step)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if help.offersTokenReplace {
                tokenSection
            }

            if let linkTitle = help.linkTitle, let linkURL = help.linkURL {
                Link(linkTitle, destination: linkURL)
                    .font(.callout)
            }

            HStack {
                Spacer()
                Button("Schließen") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("Jetzt aktualisieren") {
                    dismiss()
                    onRefresh()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 480)
    }

    private var tokenSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Text("Token direkt ersetzen")
                .font(.headline)
            SecureField("Neuer Personal Access Token", text: $model.tokenDraft)
                .textFieldStyle(.roundedBorder)
            HStack(spacing: 10) {
                Button("Token speichern") {
                    tokenSaved = false
                    Task {
                        await model.saveToken()
                        tokenSaved = model.settingsError == nil && model.hasToken
                    }
                }
                .disabled(model.isVerifyingToken || model.tokenDraft.trimmed.isEmpty)

                if model.isVerifyingToken {
                    ProgressView()
                        .controlSize(.small)
                }

                Spacer()
            }
            if let error = model.settingsError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if tokenSaved {
                Label("Token gespeichert. RepoCheck lädt die Quelle jetzt neu.", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
