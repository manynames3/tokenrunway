// Siri and Shortcuts: "How much TokenRunway is left?" answers with what's
// left on Claude's and Codex's tightest limits. App Intents need no Siri
// entitlement, so this works on a free Apple ID.

import AppIntents
import Foundation

struct LimitsLeftIntent: AppIntent {
    static var title: LocalizedStringResource = "Limits left"
    static var description = IntentDescription("Says how much is left on your Claude and Codex limits.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let snap = (try? await Relay.fetch()) ?? Store.snapshot
        return .result(dialog: IntentDialog(stringLiteral: Self.spoken(snap)))
    }

    /// One sentence per service: what's left on the limit that binds it
    /// first, and when it resets. Old readings say how old they are.
    static func spoken(_ snap: Snapshot?, now: Date = .now) -> String {
        guard Store.token != nil else { return "TokenRunway isn't paired yet. Open the app and enter the code from your Mac." }
        guard let snap else { return "There's no reading from your Mac yet." }
        let lines = snap.ordered.compactMap { s -> String? in
            guard let l = s.binding else { return nil }
            let window = l.label == "5h" ? "5-hour" : l.label == "Week" ? "weekly" : l.label
            if l.out { return "\(s.name) is out until \(resetText(l.resetDate)), in \(countdown(to: l.resetDate, from: now))." }
            return "\(s.name) has \(100 - Int(l.pct ?? 0)) percent left on its \(window) limit, resetting \(resetText(l.resetDate))."
        }
        var text = lines.isEmpty ? "No limits have been read yet." : lines.joined(separator: " ")
        if now.timeIntervalSince(snap.updated) > 30 * 60 {
            text += " This is from \(countdown(to: now, from: snap.updated)) ago, when your Mac last sent."
        }
        return text
    }
}

struct TokenRunwayShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: LimitsLeftIntent(),
            phrases: [
                "How much \(.applicationName) is left",
                "\(.applicationName) limits",
                "Check my \(.applicationName) limits",
                "How much Claude and Codex is left in \(.applicationName)",
            ],
            shortTitle: "Limits left",
            systemImageName: "gauge.with.needle"
        )
    }
}
