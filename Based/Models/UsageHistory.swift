import Foundation

/// How much each thing has been used lately (frecency): every use adds 1, and the total halves for every `halfLife`
/// that passes without a use. A file opened every day outranks one opened ten times last month, with one number and
/// one date per entry. Keys are a command's menu path or a file's path.
nonisolated struct UsageHistory: Equatable {
    struct Entry: Codable, Equatable {
        var weight: Double
        var last: Date
    }

    let halfLife: TimeInterval
    let limit: Int
    private(set) var entries: [String: Entry]

    /// Below this weight an entry has not been used for so long that it no longer counts as recent.
    static let recentWeight = 0.05
    /// Below this it is dropped when the history is written.
    static let forgottenWeight = 0.01

    init(halfLife: TimeInterval, limit: Int, entries: [String: Entry] = [:]) {
        self.halfLife = halfLife
        self.limit = limit
        self.entries = entries
    }

    func weight(of key: String, at now: Date = .now) -> Double {
        guard let entry = entries[key] else { return 0 }
        return entry.weight * pow(0.5, max(0, now.timeIntervalSince(entry.last)) / halfLife)
    }

    mutating func noteUse(of key: String, at now: Date = .now) {
        entries[key] = Entry(weight: weight(of: key, at: now) + 1, last: now)
        trim(at: now)
    }

    /// Follows renamed or moved keys; a key the transform returns nil for stays as it is.
    mutating func rename(_ transform: (String) -> String?) {
        var renamed: [String: Entry] = [:]
        for (key, entry) in entries {
            let target = transform(key) ?? key
            if let other = renamed[target], other.last > entry.last { continue }
            renamed[target] = entry
        }
        entries = renamed
    }

    /// The keys that count as recent, as an empty picker lists them: the last one used first (so Return goes back to
    /// it, as in VS Code), then the others by weight. `excluding` (the file already in front) is left out.
    func recentKeys(at now: Date = .now, excluding: String? = nil, where include: (String) -> Bool = { _ in true }) -> [String] {
        let candidates = entries.keys.filter { $0 != excluding && include($0) }
        guard let last = candidates.max(by: { entries[$0]!.last < entries[$1]!.last }) else { return [] }
        let rest = candidates
            .filter { $0 != last && weight(of: $0, at: now) >= Self.recentWeight }
            .sorted { weight(of: $0, at: now) > weight(of: $1, at: now) }
        return [last] + rest
    }

    /// A bonus for a typed match, in the units of `FuzzyMatcher`'s score: none for an unused key, then growing with
    /// the log of the weight up to about what a match at the start of a word earns, so use breaks ties between
    /// close matches but never lifts a poor match above a good one.
    func matchBonus(of key: String, at now: Date = .now) -> Int {
        let weight = weight(of: key, at: now)
        guard weight > 0 else { return 0 }
        return min(30, Int((10 * log2(1 + weight)).rounded()))
    }

    private mutating func trim(at now: Date) {
        entries = entries.filter { weight(of: $0.key, at: now) >= Self.forgottenWeight || $0.value.last == now }
        guard entries.count > limit else { return }
        let kept = Set(entries.keys.sorted { lhs, rhs in
            let l = weight(of: lhs, at: now), r = weight(of: rhs, at: now)
            return l != r ? l > r : entries[lhs]!.last > entries[rhs]!.last
        }.prefix(limit))
        entries = entries.filter { kept.contains($0.key) }
    }
}

/// A `UsageHistory` kept in the user defaults and shared by every window: each change reads it, changes it and writes
/// it back, so two windows never overwrite each other's uses.
nonisolated struct StoredUsageHistory {
    let defaultsKey: String
    let halfLife: TimeInterval
    let limit: Int
    var defaults: UserDefaults = .standard

    /// The command palette's: menu paths, global.
    static let commands = StoredUsageHistory(defaultsKey: "usage.commands", halfLife: 7 * 86_400, limit: 300)
    /// Quick Open's: file paths of every project (each project reads those under its own folder).
    static let files = StoredUsageHistory(defaultsKey: "usage.files", halfLife: 3 * 86_400, limit: 2_000)

    func read() -> UsageHistory {
        let stored = defaults.data(forKey: defaultsKey)
            .flatMap { try? JSONDecoder().decode([String: UsageHistory.Entry].self, from: $0) } ?? [:]
        return UsageHistory(halfLife: halfLife, limit: limit, entries: stored)
    }

    func change(_ body: (inout UsageHistory) -> Void) {
        var history = read()
        body(&history)
        if let data = try? JSONEncoder().encode(history.entries) {
            defaults.set(data, forKey: defaultsKey)
        }
    }
}
