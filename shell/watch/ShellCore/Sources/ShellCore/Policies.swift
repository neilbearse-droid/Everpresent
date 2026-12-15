import Foundation

/// Exponential backoff with a cap, for polling and transient retries.
public struct Backoff: Sendable {
    public var initial: TimeInterval
    public var factor: Double
    public var maximum: TimeInterval
    private var current: TimeInterval?

    public init(initial: TimeInterval = 1, factor: Double = 2, maximum: TimeInterval = 10) {
        self.initial = initial
        self.factor = factor
        self.maximum = maximum
    }

    public mutating func next() -> TimeInterval {
        let value = current.map { min($0 * factor, maximum) } ?? initial
        current = value
        return value
    }

    public mutating func reset() { current = nil }
}

/// How often the watch asks the Mac whether an answer is ready. Every second
/// for the first 30 seconds, when most answers land, so the answer shows up
/// at most about a second after it's ready. Then it slows down to save battery.
public struct PollSchedule: Sendable {
    public var fastFor: TimeInterval = 30
    public var mediumFor: TimeInterval = 90

    public init(fastFor: TimeInterval = 30, mediumFor: TimeInterval = 90) {
        self.fastFor = fastFor
        self.mediumFor = mediumFor
    }

    public func interval(after elapsed: TimeInterval) -> TimeInterval {
        if elapsed < fastFor { return 1 }
        if elapsed < mediumFor { return 2 }
        return 5
    }
}

/// Tap to start, tap to stop. Warn at 80 seconds, stop at 90.
public struct RecordingPolicy: Sendable {
    public enum Signal: Equatable, Sendable { case ok, warn, stop }

    public var warnAt: TimeInterval = 80
    public var stopAt: TimeInterval = 90

    public init() {}

    public func evaluate(elapsed: TimeInterval) -> Signal {
        if elapsed >= stopAt { return .stop }
        if elapsed >= warnAt { return .warn }
        return .ok
    }

    public func remainingLabel(elapsed: TimeInterval) -> String? {
        guard evaluate(elapsed: elapsed) == .warn else { return nil }
        let left = Int((stopAt - elapsed).rounded(.up))
        return "Stops in \(left) s"
    }
}

/// Home screen selection. Favourites come first (Splinter always leads); the
/// Digital Crown steps through that quick list, and the full roster is a list.
public struct Roster: Sendable {
    public private(set) var agents: [AgentDTO]
    public private(set) var quick: [AgentDTO]
    public private(set) var selectedID: String

    public init(agents: [AgentDTO], selected: String = "splinter") {
        self.agents = agents
        self.quick = []
        self.selectedID = selected
        rebuildQuick()
        if self.agents.first(where: { $0.id == selected }) == nil {
            self.selectedID = self.quick.first?.id ?? "splinter"
        }
    }

    private mutating func rebuildQuick() {
        var q = favourites
        if let chosen = agents.first(where: { $0.id == selectedID }), !q.contains(chosen) {
            q.append(chosen)
        }
        quick = q
    }

    private var favourites: [AgentDTO] {
        agents.filter { $0.id == "splinter" } + agents.filter { $0.favourite && $0.id != "splinter" }
    }

    /// Full roster for the list: Splinter, favourites, then the rest in server order.
    public var ordered: [AgentDTO] {
        let f = favourites
        return f + agents.filter { a in !f.contains(where: { $0.id == a.id }) }
    }

    public var selected: AgentDTO? { agents.first { $0.id == selectedID } }

    /// One crown detent. Clamps at both ends rather than wrapping.
    public mutating func step(_ delta: Int) {
        guard !quick.isEmpty else { return }
        let i = quick.firstIndex { $0.id == selectedID } ?? 0
        let j = max(0, min(quick.count - 1, i + delta))
        selectedID = quick[j].id
    }

    public mutating func select(_ id: String) {
        guard agents.contains(where: { $0.id == id }) else { return }
        selectedID = id
        rebuildQuick()
    }

    public mutating func update(agents: [AgentDTO]) {
        self.agents = agents
        if !agents.contains(where: { $0.id == selectedID }) { selectedID = "splinter" }
        rebuildQuick()
    }

    public func name(for id: String?) -> String {
        guard let id else { return "" }
        return agents.first { $0.id == id }?.displayName ?? id.capitalized
    }
}

/// Parses "#RRGGBB" into components for SwiftUI colours.
public func rgb(fromHex hex: String) -> (Double, Double, Double)? {
    var s = hex.trimmingCharacters(in: .whitespaces)
    if s.hasPrefix("#") { s.removeFirst() }
    guard s.count == 6, let v = Int(s, radix: 16) else { return nil }
    return (Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
}

/// What Neil types on the watch keyboard when pairing. Accepts a bare host such
/// as `mac.tailnet.ts.net` and adds `https://`. Refuses plain `http://` and
/// anything that isn't a usable host, so pairing never falls back to an
/// insecure address.
public enum ServiceAddress {
    public static func parse(_ input: String) -> URL? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        guard !text.isEmpty, !text.contains(" ") else { return nil }
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text),
              url.scheme?.lowercased() == "https",
              let host = url.host, host.contains("."), !host.hasPrefix("."), !host.hasSuffix("."),
              url.path.isEmpty, url.query == nil
        else { return nil }
        return url
    }
}
