import SwiftUI

struct PullRequestRow: View {
    let pull: PullRequestInfo
    @EnvironmentObject private var model: AppModel
    @State private var isHovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            AvatarView(url: pull.author.avatarURL, login: pull.author.login)

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(pull.title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(2)
                        .help(pull.title)

                    if model.isNew(pull) {
                        Text("NEU")
                            .font(.system(size: 8, weight: .heavy, design: .rounded))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.accentColor))
                    }

                    Spacer(minLength: 6)
                    ReadinessBadge(readiness: pull.readiness)
                }

                HStack(spacing: 5) {
                    Text(pull.author.login)
                        .foregroundStyle(.secondary)
                    Text("·")
                    Text(pull.repoFullName)
                    Text("·")
                    Text("#\(pull.number)")
                    Text("·")
                    Text(AppModel.relative(pull.updatedAt))

                    Spacer(minLength: 8)

                    Link(destination: pull.url) {
                        HStack(spacing: 3) {
                            Text("Öffnen")
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 8, weight: .bold))
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(isHovering ? Color.accentColor : .secondary)
                }
                .font(.caption)
                .lineLimit(1)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.primary.opacity(isHovering ? 0.14 : 0.07), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovering = hovering
        }
        .onTapGesture(count: 2) {
            model.markSeen(pull.id)
            NSWorkspace.shared.open(pull.url)
        }
        .simultaneousGesture(TapGesture(count: 1).onEnded {
            model.markSeen(pull.id)
        })
        .contextMenu {
            Button("Auf GitHub öffnen") {
                NSWorkspace.shared.open(pull.url)
            }
            Button("Link kopieren") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(pull.url.absoluteString, forType: .string)
            }
        }
    }
}

struct AvatarView: View {
    let url: URL?
    let login: String
    var size: CGFloat = 26

    var body: some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image {
                image
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    Circle().fill(Color.accentColor.opacity(0.18))
                    Text(String(login.prefix(1)).uppercased())
                        .font(.system(size: size * 0.42, weight: .semibold, design: .rounded))
                        .foregroundStyle(.tint)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(Color.primary.opacity(0.08)))
    }
}

struct ReadinessBadge: View {
    let readiness: MergeReadiness

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: readiness.symbolName)
                .font(.system(size: 8.5, weight: .bold))
            Text(readiness.label)
                .font(.system(size: 10, weight: .semibold))
        }
        .foregroundStyle(readiness.tint)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Capsule().fill(readiness.tint.opacity(0.14)))
        .fixedSize()
    }
}

extension MergeReadiness {
    var tint: Color {
        switch self {
        case .ready: return .green
        case .draft: return .secondary
        case .conflicts, .checksFailed: return .red
        case .blocked, .behind: return .orange
        case .unknown: return .secondary
        }
    }

    var symbolName: String {
        switch self {
        case .ready: return "checkmark.seal.fill"
        case .draft: return "pencil"
        case .conflicts: return "exclamationmark.triangle.fill"
        case .blocked: return "hand.raised.fill"
        case .behind: return "arrow.triangle.2.circlepath"
        case .checksFailed: return "xmark.octagon.fill"
        case .unknown: return "questionmark.circle"
        }
    }
}
