// iPhone and iPad: a one-line verdict first (can I keep coding?), then
// Claude and Codex given the same room, then each service's limits with a
// pace mark. Compiled for every target; only the iOS app shows it.

import SwiftUI

enum Verdict {
    case clear, pace, slow, out

    var title: String {
        switch self {
        case .clear: "All clear"
        case .pace: "Watch your pace"
        case .slow: "Slow down"
        case .out: "Out"
        }
    }

    var tint: Color {
        switch self {
        case .clear: Palette.green
        case .pace: Palette.amber
        case .slow, .out: Palette.red
        }
    }
}

extension Snapshot {
    /// Claude first, then Codex, then anything else: each gets the same room.
    var ordered: [Service] {
        let rank = ["claude": 0, "codex": 1]
        return services.filter { $0.binding != nil }.sorted { (rank[$0.id] ?? 2) < (rank[$1.id] ?? 2) }
    }

    /// The headline and the line under it, as on the wall display.
    func verdict(_ now: Date = .now) -> (Verdict, String, Service?) {
        guard let lead = leader, let b = lead.binding else { return (.clear, "Waiting for a reading", nil) }
        let p = b.pct ?? 0
        if b.out {
            let other = fallback.map { " \($0.name) has \(100 - Int($0.pct))% left, keep going there." } ?? ""
            return (.out, "\(lead.name) is out until \(resetText(b.resetDate)), \(countdown(to: b.resetDate, from: now)) from now.\(other)", lead)
        }
        if p >= warnAt {
            return (.slow, "\(b.title(lead)) is at \(Int(p))%. It resets \(resetText(b.resetDate)).", lead)
        }
        for s in ordered {
            for l in s.limits {
                if let at = l.runsOut(now) {
                    return (.pace, "At this pace \(l.title(s)) runs out in ~\(countdown(to: at, from: now)), before it resets.", s)
                }
            }
        }
        return (.clear, ordered.map { "\($0.name) \(Int($0.pct))%" }.joined(separator: " · "), lead)
    }
}

struct HomeView: View {
    let snap: Snapshot
    let note: String?
    let refresh: () async -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header(ctx.date)
                    verdict(ctx.date)
                    HStack(spacing: 14) {
                        ForEach(snap.ordered.prefix(2)) { ring($0, ctx.date) }
                    }
                    ForEach(snap.ordered) { card($0, ctx.date) }
                    Text(note ?? "From your Mac · pull down to refresh")
                        .font(.footnote).foregroundStyle(Palette.muted).frame(maxWidth: .infinity)
                }
                .padding(20)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .refreshable { await refresh() }
            .background(Color.black)
        }
    }

    func header(_ now: Date) -> some View {
        let ago = now.timeIntervalSince(snap.updated)
        return HStack(alignment: .firstTextBaseline) {
            Text("TokenRunway").font(.system(size: 34, weight: .bold, design: .rounded))
            Spacer()
            Label(ago < 90 ? "now" : "\(countdown(to: now, from: snap.updated)) ago", systemImage: ago > 30 * 60 ? "exclamationmark.triangle.fill" : "desktopcomputer")
                .font(.footnote.weight(.medium)).foregroundStyle(ago > 30 * 60 ? Palette.amber : Palette.muted)
        }
    }

    func verdict(_ now: Date) -> some View {
        let (v, line, s) = snap.verdict(now)
        return HStack(alignment: .top, spacing: 14) {
            if let s { Image(s.pet()).resizable().interpolation(.none).frame(width: 52, height: 52) }
            VStack(alignment: .leading, spacing: 4) {
                Text(v == .out ? "\(s?.name ?? "") is out" : v.title).font(.title2.weight(.bold)).foregroundStyle(v.tint)
                Text(line).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(v.tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(v.tint.opacity(0.25)))
    }

    /// The service's binding limit as a ring with its pet, both the same size.
    func ring(_ s: Service, _ now: Date) -> some View {
        let l = s.binding!
        return VStack(spacing: 8) {
            ZStack {
                Circle().stroke(Palette.track, lineWidth: 12)
                Circle().trim(from: 0, to: min(l.pct ?? 0, 100) / 100)
                    .stroke(Palette.tint(s, l.pct), style: StrokeStyle(lineWidth: 12, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(s.pet()).resizable().interpolation(.none).scaledToFit().padding(30)
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: 160)
            Text(l.out ? countdown(to: l.resetDate, from: now) : "\(Int(l.pct ?? 0))%")
                .font(.system(size: 28, weight: .bold, design: .rounded)).foregroundStyle(Palette.tint(s, l.pct))
            Text(l.title(s)).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    func card(_ s: Service, _ now: Date) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(s.pet()).resizable().interpolation(.none).frame(width: 36, height: 36)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(s.name).font(.headline)
                        if let plan = s.plan {
                            Text(plan).font(.caption2.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color.white.opacity(0.10), in: Capsule()).foregroundStyle(.secondary)
                        }
                    }
                    Text(s.working ? "working now" : s.stale == true ? "reading is old" : "idle")
                        .font(.caption).foregroundStyle(s.working ? Palette.green : s.stale == true ? Palette.amber : Palette.muted)
                }
                Spacer()
            }
            ForEach(s.limits.filter { $0.pct != nil }, id: \.self) { row(s, $0, now) }
        }
        .padding(16)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    /// A limit: what it is, how much is used, a bar with the even-pace mark,
    /// and when it resets (or runs out first).
    func row(_ s: Service, _ l: Limit, _ now: Date) -> some View {
        let tint = Palette.tint(s, l.pct)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(l.label == "5h" ? "5-hour" : l.label == "Week" ? "Weekly" : l.label).font(.subheadline.weight(.medium))
                Spacer()
                Text("\(Int(l.pct ?? 0))%").font(.system(.title3, design: .rounded).weight(.bold)).foregroundStyle(tint)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.track)
                    Capsule().fill(tint).frame(width: g.size.width * min(l.pct ?? 0, 100) / 100)
                    if let el = l.elapsed(now) {
                        Capsule().fill(Color.white.opacity(0.85)).frame(width: 2, height: 14)
                            .offset(x: g.size.width * el / 100 - 1)
                    }
                }
            }
            .frame(height: 8)
            HStack {
                Text(l.out ? "Back in \(countdown(to: l.resetDate, from: now))" : "Resets in \(countdown(to: l.resetDate, from: now))")
                Spacer()
                if let at = l.runsOut(now) {
                    Text("out in ~\(countdown(to: at, from: now)) at this pace").foregroundStyle(Palette.amber)
                } else {
                    Text(resetText(l.resetDate))
                }
            }
            .font(.caption).foregroundStyle(Palette.muted)
        }
        .accessibilityElement(children: .combine)
    }
}
