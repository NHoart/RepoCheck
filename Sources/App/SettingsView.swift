import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showTokenField = false
    @State private var confirmRemoveToken = false
    @State private var collapsedRepositoryOwners: Set<String> = []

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
                    ForEach(model.snapshot.sources) { source in
                        HStack(spacing: 8) {
                            Image(systemName: source.kind == .organization ? "building.2" : "shippingbox")
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(source.title)
                                Text(source.kind.label)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let summary = model.summary(for: source) {
                                Text("\(summary.openCount) offen")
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
                    }
                }
            }

            Section("Sichtbare Repositories") {
                Text("Alle Repositories, die der hinterlegte Token lesen darf – eigene, freigegebene und die von Organisationen. Verfolgte Repositories sind markiert.")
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
        }
        .formStyle(.grouped)
        .padding(.horizontal, 6)
        .frame(minWidth: 500, idealWidth: 520, minHeight: 480, idealHeight: 580)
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
        HStack(spacing: 8) {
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
            if model.isTracked(repoFullName: repository.fullName) {
                Label("verfolgt", systemImage: "checkmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(.green)
            }
        }
    }
}
