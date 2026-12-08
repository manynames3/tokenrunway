// What the Mac sends through the relay, and how the watch reads it: which
// limit binds first, how worried to be, and where you can keep working.
// Mirrors native/src/web.rs (the wall display) so both screens agree.

import Foundation
import Security
import SwiftUI

let relayURL = URL(string: "https://tokenrunway-relay.hangi87.workers.dev")!
/// shortcut: the Mac's heads-up and fire thresholds aren't sent; these are its defaults.
let warnAt = 75.0
let fireAt = 90.0

struct Limit: Codable, Hashable {
    var label: String
    var pct: Double?
    /// epoch ms
    var reset_at: Double?
    var window_ms: Double?

    var out: Bool { (pct ?? 0) >= 100 }
    var resetDate: Date? { reset_at.map { Date(timeIntervalSince1970: $0 / 1000) } }
    /// how tight it is: out first, then the highest use, then the later reset
    var weight: (Int, Int, Double) { (out ? 1 : 0, Int((pct ?? -1) * 10), reset_at ?? 0) }

    /// How far through its window it is, 0-100: where an even spend would be.
    func elapsed(_ now: Date = .now) -> Double? {
        guard let w = window_ms, w > 0, let r = resetDate else { return nil }
        let left = r.timeIntervalSince(now) * 1000
        return min(max((w - left) / w * 100, 0), 100)
    }

    /// At this pace, when it runs out, if that's before it resets. Only once
    /// 3% of the window has passed and use is clearly ahead of the clock.
    func runsOut(_ now: Date = .now) -> Date? {
        guard let p = pct, p > 0, !out, let el = elapsed(now), el >= 3, p >= el + 5,
              let w = window_ms, let r = resetDate else { return nil }
        let spent = w * el / 100 / 1000
        let at = now + (100 - p) / p * spent
        return at < r ? at : nil
    }
}

struct Service: Codable, Hashable, Identifiable {
    var id: String
    var plan: String?
    var working: Bool
    var stale: Bool?
    var limits: [Limit]

    var name: String { id.prefix(1).uppercased() + id.dropFirst() }
    /// the limit that runs out first
    var binding: Limit? { limits.filter { $0.pct != nil }.max { $0.weight < $1.weight } }
    var pct: Double { binding?.pct ?? 0 }

    /// The pet's mood, as on the Mac: out sleeps, past fire burns, past the
    /// heads-up it's tired, otherwise it works while a turn is open.
    var mood: String {
        if binding?.out == true { return "sleeping" }
        if pct >= fireAt { return "fire" }
        if pct >= warnAt { return "tired" }
        return working ? "working" : "idle"
    }

    /// Only Claude and Codex have pets on the watch; anything else borrows Codex's.
    func pet(_ mood: String? = nil) -> String { "\(id == "claude" ? "claude" : "codex")-\(mood ?? self.mood)" }
}

struct Snapshot: Codable, Hashable {
    var updated_at: Double
    var services: [Service]

    var updated: Date { Date(timeIntervalSince1970: updated_at / 1000) }
    /// the service whose limit binds first leads the face
    var leader: Service? { services.max { ($0.binding?.weight ?? (0, -10, 0)) < ($1.binding?.weight ?? (0, -10, 0)) } }
    var others: [Service] { services.filter { $0.id != leader?.id } }
    /// somewhere to keep working while the leader is out
    var fallback: Service? { others.filter { $0.binding?.out != true }.min { $0.pct < $1.pct } }
}

enum Palette {
    static let coral = Color(red: 0.89, green: 0.63, blue: 0.49)
    static let sage = Color(red: 0.65, green: 0.73, blue: 0.63)
    static let amber = Color(red: 0.90, green: 0.71, blue: 0.36)
    static let red = Color(red: 0.93, green: 0.44, blue: 0.37)
    static let green = Color(red: 0.49, green: 0.78, blue: 0.49)
    static let muted = Color(red: 0.78, green: 0.71, blue: 0.61)
    static let track = Color(red: 0.16, green: 0.14, blue: 0.13)

    static func tint(_ s: Service, _ pct: Double? = nil) -> Color {
        let p = pct ?? s.pct
        if p >= fireAt { return red }
        if p >= warnAt { return amber }
        return s.id == "claude" ? coral : sage
    }
}

extension Limit {
    /// "Claude 5h", "Codex week"
    func title(_ s: Service) -> String { "\(s.name) \(label == "Week" ? "week" : label)" }
}

/// "4:49 PM" today, "Thu 1:42 AM" this week, "Dec 13" further out.
func resetText(_ d: Date?) -> String {
    guard let d else { return "" }
    let days = d.timeIntervalSinceNow / 86400
    let f = DateFormatter()
    f.dateFormat = Calendar.current.isDateInToday(d) ? "h:mm a" : days < 6 ? "EEE h:mm a" : "MMM d"
    return f.string(from: d)
}

/// "1h 12m", "3d 4h", "42m"
func countdown(to d: Date?, from now: Date = .now) -> String {
    guard let d else { return "" }
    let m = max(0, Int(d.timeIntervalSince(now) / 60))
    if m >= 1440 { return "\(m / 1440)d \(m % 1440 / 60)h" }
    if m >= 60 { return "\(m / 60)h \(m % 60)m" }
    return "\(m)m"
}

/// The token and the last reading, shared with the complications through
/// the keychain: both targets list the same access group first, so items
/// land there. (A free Apple ID can't register an App Group.)
enum Store {
    static var token: String? {
        get { read("token").flatMap { String(data: $0, encoding: .utf8) } }
        set { write("token", newValue.map { Data($0.utf8) }) }
    }

    static var snapshot: Snapshot? {
        get { read("snapshot").flatMap { try? JSONDecoder().decode(Snapshot.self, from: $0) } }
        set { write("snapshot", newValue.flatMap { try? JSONEncoder().encode($0) }) }
    }

    private static func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "tokenrunway", kSecAttrAccount as String: key]
    }

    private static func read(_ key: String) -> Data? {
        var q = query(key)
        q[kSecReturnData as String] = true
        var out: AnyObject?
        return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }

    private static func write(_ key: String, _ data: Data?) {
        SecItemDelete(query(key) as CFDictionary)
        guard let data else { return }
        var q = query(key)
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(q as CFDictionary, nil)
    }
}

enum RelayError: LocalizedError {
    case badCode, notYet, http(Int)
    var errorDescription: String? {
        switch self {
        case .badCode: "That code didn't work. Make a new one on the Mac."
        case .notYet: "Paired. Waiting for the Mac's first reading…"
        case .http(let c): "The relay answered \(c)."
        }
    }
}

enum Relay {
    /// Trade the 8-digit code shown on the Mac for the token, once.
    static func claim(_ code: String) async throws {
        var req = URLRequest(url: relayURL.appending(path: "claim"))
        req.httpMethod = "POST"
        req.httpBody = try JSONEncoder().encode(["code": code])
        let (data, res) = try await URLSession.shared.data(for: req)
        guard (res as? HTTPURLResponse)?.statusCode == 200,
              let token = (try? JSONDecoder().decode([String: String].self, from: data))?["token"]
        else { throw RelayError.badCode }
        Store.token = token
    }

    /// The latest reading, saved for the complications too.
    @discardableResult
    static func fetch() async throws -> Snapshot? {
        guard let token = Store.token else { return nil }
        var req = URLRequest(url: relayURL.appending(path: "snapshot"))
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, res) = try await URLSession.shared.data(for: req)
        let code = (res as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { throw RelayError.notYet }
        guard code == 200 else { throw RelayError.http(code) }
        let snap = try JSONDecoder().decode(Snapshot.self, from: data)
        Store.snapshot = snap
        return snap
    }
}
