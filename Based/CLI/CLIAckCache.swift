import Foundation

/// The acks the app sent lately, by request token, to send again to a copy of the same request (#136). A `based`
/// sends its request again until an ack arrives (`CLIMessage.resendWindow`); when the first ack was lost, the copies
/// that followed were refused as already taken and got none, and the CLI said Based did not answer though the file had
/// opened. A copy is answered with the ack already sent, and nothing is done again.
///
/// Only for the same request: equal in every field and in its signature. A taken token in any other request gets
/// nothing. Kept for `lifetime` after the request was taken and at most `capacity` at once, the oldest dropped first.
struct CLIAckCache<Request: Equatable, Ack> {
    let capacity: Int
    let lifetime: TimeInterval

    private struct Entry {
        var token: String
        var request: Request
        var ack: Ack
        var taken: Date
    }

    /// Oldest first.
    private var entries: [Entry] = []

    init(capacity: Int, lifetime: TimeInterval) {
        self.capacity = capacity
        self.lifetime = lifetime
    }

    var count: Int { entries.count }

    /// `request`, taken `now` under `token`, was answered with `ack`.
    mutating func remember(token: String, request: Request, ack: Ack, now: Date) {
        drop(before: now)
        entries.removeAll { $0.token == token }
        entries.append(Entry(token: token, request: request, ack: ack, taken: now))
        if entries.count > capacity { entries.removeFirst(entries.count - capacity) }
    }

    /// The ack to send again for `request`, whose token was taken already: only when it is the very request taken,
    /// within `lifetime` of when it was. Nil for anything else.
    mutating func ack(token: String, request: Request, now: Date) -> Ack? {
        drop(before: now)
        guard let entry = entries.first(where: { $0.token == token }), entry.request == request else { return nil }
        return entry.ack
    }

    private mutating func drop(before now: Date) {
        entries.removeAll { now.timeIntervalSince($0.taken) > lifetime || $0.taken > now }
    }
}
