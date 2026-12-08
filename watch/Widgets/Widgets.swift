// Widgets for the watch (complications, Smart Stack) and for iPhone and iPad
// (home screen in three sizes, lock screen). Same timeline on both.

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
        let now = Date.now.timeIntervalSince1970
        return Snapshot(updated_at: now * 1000, services: [
            Service(id: "claude", working: true, limits: [
                Limit(label: "5h", pct: 46, reset_at: (now + 7200) * 1000, window_ms: nil),
                Limit(label: "Week", pct: 84, reset_at: (now + 3 * 86400) * 1000, window_ms: nil),
            ]),
            Service(id: "codex", working: false, limits: [
                Limit(label: "5h", pct: 12, reset_at: (now + 9000) * 1000, window_ms: nil),
                Limit(label: "Week", pct: 28, reset_at: (now + 5 * 86400) * 1000, window_ms: nil),
            ]),
        ])
    }
}

/// A limit's ring with its service's pet inside, like the Batteries widget.
struct PetRing: View {
    let service: Service
    let limit: Limit
    var line: CGFloat = 7

    var body: some View {
        let tint = Palette.tint(service, limit.pct)
        ZStack {
            Circle().stroke(Palette.track, lineWidth: line)
            Circle().trim(from: 0, to: min(limit.pct ?? 0, 100) / 100)
                .stroke(tint, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(service.pet(limit.out ? "sleeping" : nil)).resizable().interpolation(.none).scaledToFit().padding(line * 1.6)
        }
    }
}

struct WidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: Entry

    var body: some View {
        if let snap = entry.snap, let lead = snap.leader, let l = lead.binding {
            content(snap, lead, l)
        } else {
            Text("Open TokenRunway to pair").font(.caption2).multilineTextAlignment(.center)
        }
    }

    /// every limit that has a reading, most urgent first
    func rings(_ snap: Snapshot) -> [(Service, Limit)] {
        snap.services.flatMap { s in s.limits.filter { $0.pct != nil }.map { (s, $0) } }.sorted { $0.1.weight > $1.1.weight }
    }

    @ViewBuilder
    func content(_ snap: Snapshot, _ lead: Service, _ l: Limit) -> some View {
        switch family {
        #if os(watchOS)
        case .accessoryCorner:
            Image(lead.pet()).resizable().interpolation(.none)
                .widgetLabel { Gauge(value: min(l.pct ?? 0, 100), in: 0...100) { Text(lead.name) }.tint(Palette.tint(lead)) }
        #endif
        case .accessoryCircular:
            Gauge(value: min(l.pct ?? 0, 100), in: 0...100) {
                Image(lead.pet()).resizable().interpolation(.none)
            } currentValueLabel: {
                Text("\(Int(l.pct ?? 0))")
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .tint(Palette.tint(lead))
        case .accessoryInline:
            Text(l.out ? "\(lead.name) back \(resetText(l.resetDate))" : "\(l.title(lead)) \(Int(l.pct ?? 0))%")
        case .accessoryRectangular:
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
        #if os(iOS)
        case .systemSmall:
            VStack(spacing: 4) {
                PetRing(service: lead, limit: l, line: 8).frame(width: 92, height: 92)
                Text(l.out ? "out · \(countdown(to: l.resetDate))" : "\(Int(l.pct ?? 0))%")
                    .font(.system(.title3, design: .rounded).weight(.bold)).foregroundStyle(Palette.tint(lead, l.pct))
                Text(l.title(lead)).font(.caption2).foregroundStyle(Palette.muted)
            }
        case .systemMedium:
            HStack(spacing: 10) {
                ForEach(Array(rings(snap).prefix(4).enumerated()), id: \.offset) { _, r in
                    VStack(spacing: 6) {
                        PetRing(service: r.0, limit: r.1).frame(width: 62, height: 62)
                        Text("\(Int(r.1.pct ?? 0))%").font(.system(.title3, design: .rounded).weight(.semibold)).foregroundStyle(Palette.tint(r.0, r.1.pct))
                        Text(r.1.title(r.0)).font(.caption2).foregroundStyle(Palette.muted).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        case .systemLarge, .systemExtraLarge:
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    PetRing(service: lead, limit: l, line: 8).frame(width: 84, height: 84)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(l.out ? "\(lead.name) is out" : "\(l.title(lead)) \(Int(l.pct ?? 0))%")
                            .font(.headline).foregroundStyle(Palette.tint(lead, l.pct))
                        Text(l.out ? "back in \(countdown(to: l.resetDate))" : "resets \(resetText(l.resetDate))").font(.caption).foregroundStyle(Palette.muted)
                        if l.out, let f = snap.fallback {
                            Text("\(f.name) has \(100 - Int(f.pct))% left").font(.caption.weight(.semibold)).foregroundStyle(Palette.green)
                        }
                    }
                }
                ForEach(Array(rings(snap).prefix(6).enumerated()), id: \.offset) { _, r in
                    HStack(spacing: 8) {
                        Image(r.0.pet()).resizable().interpolation(.none).frame(width: 22, height: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(r.1.title(r.0)).font(.caption.weight(.semibold))
                                Spacer()
                                Text("\(Int(r.1.pct ?? 0))% · \(resetText(r.1.resetDate))").font(.caption2).foregroundStyle(Palette.muted)
                            }
                            ProgressView(value: min(r.1.pct ?? 0, 100), total: 100).tint(Palette.tint(r.0, r.1.pct))
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        #endif
        default:
            PetRing(service: lead, limit: l)
        }
    }
}

@main
struct TokenRunwayWidgets: Widget {
    var families: [WidgetFamily] {
        #if os(watchOS)
        [.accessoryCircular, .accessoryCorner, .accessoryInline, .accessoryRectangular]
        #else
        [.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryInline, .accessoryRectangular]
        #endif
    }

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "TokenRunway", provider: Provider()) { entry in
            WidgetView(entry: entry).containerBackground(.black, for: .widget)
        }
        .configurationDisplayName("TokenRunway")
        .description("Your Claude and Codex limits, the one running out first up front.")
        .supportedFamilies(families)
    }
}
