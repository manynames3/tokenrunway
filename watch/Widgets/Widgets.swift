// Complications and the Smart Stack: the binding limit as a ring with its
// pet, or a line per service.

import SwiftUI
import WidgetKit

struct Entry: TimelineEntry {
    var date: Date
    var snap: Snapshot?
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry(date: .now, snap: sample) }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(Entry(date: .now, snap: context.isPreview ? sample : Store.snapshot))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        Task {
            let snap = (try? await Relay.fetch()) ?? Store.snapshot
            completion(Timeline(entries: [Entry(date: .now, snap: snap)], policy: .after(.now + 15 * 60)))
        }
    }

    var sample: Snapshot {
        Snapshot(updated_at: Date.now.timeIntervalSince1970 * 1000, services: [
            Service(id: "claude", working: true, limits: [Limit(label: "5h", pct: 46, reset_at: (Date.now.timeIntervalSince1970 + 7200) * 1000, window_ms: nil)]),
            Service(id: "codex", working: false, limits: [Limit(label: "Week", pct: 28, reset_at: nil, window_ms: nil)]),
        ])
    }
}

struct ComplicationView: View {
    @Environment(\.widgetFamily) private var family
    let entry: Entry

    var body: some View {
        if let snap = entry.snap, let lead = snap.leader, let l = lead.binding {
            switch family {
            case .accessoryCircular:
                Gauge(value: min(l.pct ?? 0, 100), in: 0...100) {
                    Image(lead.pet()).resizable().interpolation(.none)
                } currentValueLabel: {
                    Text("\(Int(l.pct ?? 0))")
                }
                .gaugeStyle(.accessoryCircularCapacity)
                .tint(Palette.tint(lead))
            case .accessoryCorner:
                Image(lead.pet()).resizable().interpolation(.none)
                    .widgetLabel { Gauge(value: min(l.pct ?? 0, 100), in: 0...100) { Text(lead.name) }.tint(Palette.tint(lead)) }
            case .accessoryInline:
                Text(l.out ? "\(lead.name) back \(resetText(l.resetDate))" : "\(l.title(lead)) \(Int(l.pct ?? 0))%")
            default:
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(snap.services.prefix(3)) { s in
                        HStack(spacing: 4) {
                            Image(s.pet()).resizable().interpolation(.none).frame(width: 16, height: 16)
                            Text(s.name).font(.caption2)
                            Spacer()
                            Text(s.binding?.out == true ? "out · \(resetText(s.binding?.resetDate))" : "\(Int(s.pct))%")
                                .font(.caption2.weight(.bold)).foregroundStyle(Palette.tint(s))
                        }
                    }
                }
            }
        } else {
            Text("Open TokenRunway to pair").font(.caption2)
        }
    }
}

@main
struct TokenRunwayWidgets: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "TokenRunway", provider: Provider()) { entry in
            ComplicationView(entry: entry).containerBackground(.black, for: .widget)
        }
        .configurationDisplayName("TokenRunway")
        .description("The limit that runs out first.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryInline, .accessoryRectangular])
    }
}
