import Foundation

/// The `based --wait`s the app owes an answer, by the file each waits on (#101). A `based` sends each path as typed,
/// a link with its own name, and waits on that path; the app opens the file the link resolved to when it arrived
/// (`OutsideFile`), so it keeps the file's key to find the wait by, and answers with the path it was sent.
struct CLIWaits {
    /// A request's token and one path it sent.
    struct Waiter: Hashable {
        var token: String
        var path: String
    }

    /// By `CLIMessage.key` of the file opened. Two `--wait`s can wait on one file.
    private var waiters: [String: Set<Waiter>] = [:]

    var isEmpty: Bool { waiters.isEmpty }

    /// `token` waits on `file`, which it sent as `path`.
    mutating func add(token: String, path: String, file: OutsideFile) {
        waiters[file.key, default: []].insert(Waiter(token: token, path: path))
    }

    /// The file's tab closed, or it could not open: the waits on it, which end. Found first by the path kept when it
    /// arrived, not resolved again: a folder on it made a link since would send `CLIMessage.key` elsewhere and leave
    /// the `based --wait` hanging. Then by `CLIMessage.key`, for a tab whose path is spelled through its project's
    /// own folder (`/tmp` for `/private/tmp`).
    mutating func take(_ url: URL) -> Set<Waiter> {
        waiters.removeValue(forKey: url.path(percentEncoded: false))
            ?? waiters.removeValue(forKey: CLIMessage.key(url)) ?? []
    }

    /// The file's tab is `new` now: it opened under that path, or was renamed or saved under another name. Its waits go
    /// with it, kept by the tab's own path, so the tab's close ends them; left under the old path they would hang
    /// (#136).
    mutating func move(_ old: URL, to new: URL) {
        let moving = take(old)
        guard !moving.isEmpty else { return }
        waiters[new.path(percentEncoded: false), default: []].formUnion(moving)
    }
}
