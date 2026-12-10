import SwiftUI

struct AddSourceSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var kind: SourceKind = .repository
    @State private var input = ""
    @State private var localError: String?
    @FocusState private var inputFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Quelle hinzufügen")
                    .font(.title3.weight(.semibold))
                Text("RepoCheck fragt die offenen Pull Requests dieser Quelle ab.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Picker("Typ", selection: $kind) {
                Text("Repository").tag(SourceKind.repository)
                Text("Organisation").tag(SourceKind.organization)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            TextField(kind == .repository ? "owner/repository" : "Organisation", text: $input)
                .textFieldStyle(.roundedBorder)
                .focused($inputFocused)
                .onSubmit(submit)

            Text(hint)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let error = localError ?? model.addErrorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if kind == .organization {
                Label("Alle Repositories der Organisation werden zusammengezählt. RepoCheck nutzt dafür den gespeicherten Token – auch für private Organisationen (Recht read:org). Repositories, die du schon einzeln beobachtest, erscheinen danach nur einmal – unter der Organisation bzw. dem Konto.", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                if model.isAddingSource {
                    ProgressView()
                        .controlSize(.small)
                }
                Spacer()
                Button("Abbrechen") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("Hinzufügen") {
                    submit()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(input.trimmed.isEmpty || model.isAddingSource)
            }
        }
        .padding(22)
        .frame(width: 440)
        .onAppear {
            inputFocused = true
            model.addErrorMessage = nil
        }
    }

    private var hint: String {
        switch kind {
        case .repository:
            return "z. B. apple/swift oder https://github.com/apple/swift"
        case .organization:
            return "z. B. github oder https://github.com/github"
        }
    }

    private func submit() {
        guard !input.trimmed.isEmpty, !model.isAddingSource else { return }
        localError = nil
        model.addErrorMessage = nil
        Task {
            let added = await model.addSource(kind: kind, rawInput: input)
            if added {
                dismiss()
            } else {
                localError = model.addErrorMessage
            }
        }
    }
}
