import SwiftUI
import UserNotifications
import WidgetKit

enum Sync {
    /// Fetch, tell the complications, and notify about what changed.
    @discardableResult
    static func run() async -> Result<Snapshot?, Error> {
        let before = Store.snapshot
        do {
            let snap = try await Relay.fetch()
            WidgetCenter.shared.reloadAllTimelines()
            if let before, let snap { Alerts.compare(before, snap) }
            return .success(snap)
        } catch {
            return .failure(error)
        }
    }
}

/// Heads-up and fire as a limit crosses them, and "back" only once a fresh,
/// lower reading shows the budget really returned (a reset time passing
/// alone proves nothing).
enum Alerts {
    static func compare(_ old: Snapshot, _ new: Snapshot) {
        for s in new.services {
            guard s.stale != true, let was = old.services.first(where: { $0.id == s.id }) else { continue }
            for l in s.limits {
                guard let p = l.pct, let before = was.limits.first(where: { $0.label == l.label })?.pct else { continue }
                if before >= 100 && p < 100 {
                    send("\(s.name) is back", "\(l.title(s)) is at \(Int(p))%.")
                } else if before < fireAt && p >= fireAt && p < 100 {
                    send("\(l.title(s)) at \(Int(p))%", "Resets \(resetText(l.resetDate)).")
                } else if before < warnAt && p >= warnAt && p < fireAt {
                    send("\(l.title(s)) at \(Int(p))%", "Heads-up: resets \(resetText(l.resetDate)).")
                } else if before < 100 && p >= 100 {
                    let next = new.fallback.map { " \($0.name) has \(100 - Int($0.pct))% left." } ?? ""
                    send("\(s.name) is out", "Back \(resetText(l.resetDate)).\(next)")
                }
            }
        }
    }

    static func send(_ title: String, _ body: String) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
}

struct RootView: View {
    @State private var snap = Store.snapshot
    @State private var paired = Store.token != nil
    @State private var note: String?
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if !paired {
                PairView { paired = true; Task { await refresh() } }
            } else if let snap {
                #if os(watchOS)
                TabView {
                    FaceView(snap: snap)
                    ScrollView { ListView(snap: snap) }
                }
                .tabViewStyle(.verticalPage)
                #else
                ScrollView {
                    VStack(spacing: 24) {
                        DuoView(snap: snap)
                        ListView(snap: snap).frame(maxWidth: 520)
                    }
                    .padding()
                }
                .refreshable { await refresh() }
                #endif
            } else {
                VStack(spacing: 8) {
                    Image("codex-idle").resizable().interpolation(.none).frame(width: 70, height: 70)
                    Text(note ?? "Loading…").font(.footnote).multilineTextAlignment(.center).foregroundStyle(Palette.muted)
                }
            }
        }
        .task(id: phase) { if phase == .active && paired { await refresh() } }
    }

    func refresh() async {
        switch await Sync.run() {
        case .success(let s): snap = s ?? snap; note = nil
        case .failure(let e): note = e.localizedDescription
        }
    }
}

struct PairView: View {
    var done: () -> Void
    @State private var code = ""
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Image("claude-idle").resizable().interpolation(.none).frame(width: 56, height: 56)
                Text("On the Mac: TokenRunway menu › Apple Watch & iPhone sync. Enter the code it shows here.")
                    .font(.footnote).multilineTextAlignment(.center).foregroundStyle(Palette.muted)
                TextField("8-digit code", text: $code)
                    .textContentType(.oneTimeCode)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    .font(.title2.monospacedDigit())
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 240)
                    #endif
                Button(busy ? "Pairing…" : "Pair") {
                    let digits = code.filter(\.isNumber)
                    guard digits.count == 8 else { error = "The code has 8 digits."; return }
                    busy = true
                    Task {
                        do { try await Relay.claim(digits); done() } catch { self.error = error.localizedDescription }
                        busy = false
                    }
                }
                .disabled(busy)
                if let error { Text(error).font(.footnote).foregroundStyle(Palette.red).multilineTextAlignment(.center) }
            }
        }
    }
}

/// The face: the limit that binds first, with its service's pet in a ring,
/// and every other service one chip away. When it's out, a countdown and
/// where you can keep working instead.
struct FaceView: View {
    let snap: Snapshot

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            if let lead = snap.leader, let l = lead.binding {
                if l.out { out(lead, l, ctx.date) } else { face(lead, l) }
            } else {
                Text("No limits yet").foregroundStyle(Palette.muted)
            }
        }
    }

    func face(_ s: Service, _ l: Limit) -> some View {
        VStack(spacing: 4) {
            ZStack {
                Circle().stroke(Palette.track, lineWidth: 9)
                Circle().trim(from: 0, to: (l.pct ?? 0) / 100)
                    .stroke(Palette.tint(s), style: StrokeStyle(lineWidth: 9, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                VStack(spacing: 0) {
                    Image(s.pet()).resizable().interpolation(.none).frame(width: 62, height: 62)
                    Text("\(Int(l.pct ?? 0))%").font(.system(size: 22, weight: .bold, design: .rounded)).foregroundStyle(Palette.tint(s))
                }
            }
            .frame(width: 120, height: 120)
            Text("\(l.title(s)) · resets \(resetText(l.resetDate))").font(.caption2).foregroundStyle(Palette.muted).lineLimit(1).minimumScaleFactor(0.7)
            HStack(spacing: 6) { ForEach(snap.others) { chip($0) } }
            Seen(snap: snap)
        }
    }

    func out(_ s: Service, _ l: Limit, _ now: Date) -> some View {
        VStack(spacing: 4) {
            Text("\(s.name.uppercased()) IS OUT").font(.caption2.weight(.bold)).foregroundStyle(Palette.red)
            Image(s.pet("sleeping")).resizable().interpolation(.none).frame(width: 46, height: 46)
            Text(countdown(to: l.resetDate, from: now)).font(.system(size: 30, weight: .bold, design: .rounded))
            Text("back at \(resetText(l.resetDate))").font(.caption2).foregroundStyle(Palette.muted)
            if let f = snap.fallback {
                HStack(spacing: 6) {
                    Image(f.pet("working")).resizable().interpolation(.none).frame(width: 30, height: 30)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("\(f.name) has \(100 - Int(f.pct))% left").font(.caption.weight(.bold)).foregroundStyle(Palette.green)
                        Text("keep going with \(f.name)").font(.caption2).foregroundStyle(Palette.muted)
                    }
                }
                .padding(6)
                .background(Palette.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
            }
            Seen(snap: snap)
        }
    }

    func chip(_ s: Service) -> some View {
        HStack(spacing: 3) {
            Image(s.pet()).resizable().interpolation(.none).frame(width: 22, height: 22)
            Text("\(s.name) \(Int(s.pct))%").font(.caption2.weight(.semibold)).foregroundStyle(Palette.tint(s))
        }
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(Color.white.opacity(0.08), in: Capsule())
    }
}

/// Every limit of every service, each with its own pet.
struct ListView: View {
    let snap: Snapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("All limits").font(.headline)
            ForEach(snap.services) { s in
                ForEach(s.limits.filter { $0.pct != nil }, id: \.self) { l in
                    HStack(spacing: 8) {
                        Image(s.pet()).resizable().interpolation(.none).frame(width: 28, height: 28)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(l.title(s)).font(.footnote.weight(.semibold))
                                Spacer()
                                Text("\(Int(l.pct ?? 0))%").font(.footnote.weight(.bold)).foregroundStyle(Palette.tint(s, l.pct))
                            }
                            ProgressView(value: min(l.pct ?? 0, 100), total: 100).tint(Palette.tint(s, l.pct))
                            Text(resetText(l.resetDate)).font(.caption2).foregroundStyle(Palette.muted)
                        }
                    }
                }
            }
            Seen(snap: snap)
        }
    }
}

/// Says so when the Mac hasn't sent anything for a while (asleep, offline).
struct Seen: View {
    let snap: Snapshot

    var body: some View {
        let ago = Date.now.timeIntervalSince(snap.updated)
        if ago > 30 * 60 {
            Text("Mac last seen \(countdown(to: .now, from: snap.updated)) ago").font(.caption2).foregroundStyle(Palette.amber)
        }
    }
}

/// iPhone and iPad: Claude and Codex side by side, the same size, each with
/// the limit that binds it first.
struct DuoView: View {
    let snap: Snapshot

    var body: some View {
        let shown = snap.services.filter { $0.binding != nil }.sorted { ($0.id == "claude" ? 0 : $0.id == "codex" ? 1 : 2) < ($1.id == "claude" ? 0 : $1.id == "codex" ? 1 : 2) }
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            VStack(spacing: 12) {
                HStack(alignment: .top, spacing: 16) {
                    ForEach(shown.prefix(2)) { s in half(s, s.binding!, ctx.date) }
                }
                Seen(snap: snap)
            }
        }
    }

    func half(_ s: Service, _ l: Limit, _ now: Date) -> some View {
        VStack(spacing: 6) {
            ZStack {
                Circle().stroke(Palette.track, lineWidth: 12)
                Circle().trim(from: 0, to: min(l.pct ?? 0, 100) / 100)
                    .stroke(Palette.tint(s, l.pct), style: StrokeStyle(lineWidth: 12, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(s.pet()).resizable().interpolation(.none).scaledToFit().padding(28)
            }
            .frame(maxWidth: 170).aspectRatio(1, contentMode: .fit)
            Text(l.out ? "out · \(countdown(to: l.resetDate, from: now))" : "\(Int(l.pct ?? 0))%")
                .font(.system(size: 30, weight: .bold, design: .rounded)).foregroundStyle(Palette.tint(s, l.pct))
            Text(l.title(s)).font(.subheadline.weight(.semibold))
            Text(l.out ? "back at \(resetText(l.resetDate))" : "resets \(resetText(l.resetDate))").font(.caption).foregroundStyle(Palette.muted)
        }
        .frame(maxWidth: .infinity)
    }
}
