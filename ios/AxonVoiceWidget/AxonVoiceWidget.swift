import SwiftUI
import WidgetKit

/// Lock-screen shortcut: a static mic that opens Mesh, ready to talk
/// (`axonvoice://listen`). The app shows "Tap to talk" and never starts the microphone
/// from a link on its own. It shows no data, so it never needs a timeline refresh.
struct AskMeshWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "AskMeshWidget", provider: Provider()) { _ in
            AskMeshWidgetView()
                .containerBackground(.clear, for: .widget)
                .widgetURL(URL(string: "axonvoice://listen"))
        }
        .configurationDisplayName("Ask Mesh")
        .description("Opens Mesh, ready to talk.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline])
    }

    struct Provider: TimelineProvider {
        struct Entry: TimelineEntry { let date: Date }
        func placeholder(in context: Context) -> Entry { Entry(date: .now) }
        func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) { completion(Entry(date: .now)) }
        func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
            completion(Timeline(entries: [Entry(date: .now)], policy: .never))
        }
    }
}

struct AskMeshWidgetView: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryRectangular:
            Label("Ask Mesh", systemImage: "mic.fill")
                .font(.headline)
                .widgetAccentable()
        case .accessoryInline:
            Label("Ask Mesh", systemImage: "mic.fill")
        default:
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "mic.fill")
                    .font(.title2.weight(.semibold))
                    .widgetAccentable()
            }
            .accessibilityLabel("Ask Mesh")
        }
    }
}

@main
struct AxonVoiceWidgetBundle: WidgetBundle {
    var body: some Widget { AskMeshWidget() }
}
