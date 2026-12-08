import SwiftUI
import WidgetKit

// MARK: - Timeline

struct RepoCheckEntry: TimelineEntry {
    let date: Date
    let snapshot: RepoCheckSnapshot?
}

struct RepoCheckProvider: TimelineProvider {
    func placeholder(in context: Context) -> RepoCheckEntry {
        RepoCheckEntry(date: Date(), snapshot: .sample)
    }

    func getSnapshot(in context: Context, completion: @escaping (RepoCheckEntry) -> Void) {
        let snapshot = SharedStore.loadSnapshot()
        completion(RepoCheckEntry(date: Date(), snapshot: snapshot ?? .sample))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<RepoCheckEntry>) -> Void) {
        let entry = RepoCheckEntry(date: Date(), snapshot: SharedStore.loadSnapshot())
        let next = Calendar.current.date(byAdding: .minute, value: 30, to: Date())
            ?? Date().addingTimeInterval(1800)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

// MARK: - Widget

struct RepoCheckWidget: Widget {
    let kind = "RepoCheckWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: RepoCheckProvider()) { entry in
            RepoCheckWidgetView(entry: entry)
        }
        .configurationDisplayName("RepoCheck")
        .description("Offene Pull Requests deiner Repositories und Organisationen.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

@main
struct RepoCheckWidgetBundle: WidgetBundle {
    var body: some Widget {
        RepoCheckWidget()
    }
}

struct RepoCheckWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: RepoCheckEntry

    var body: some View {
        Group {
            if let snapshot = entry.snapshot, !snapshot.sources.isEmpty {
                switch family {
                case .systemSmall:
                    SmallWidgetView(snapshot: snapshot)
                case .systemMedium:
                    MediumWidgetView(snapshot: snapshot)
                default:
                    LargeWidgetView(snapshot: snapshot)
                }
            } else {
                EmptyWidgetView()
            }
        }
        .environment(\.colorScheme, .dark)
        .containerBackground(for: .widget) {
            WidgetBackground()
        }
    }
}
