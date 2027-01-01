import Foundation

/// The disk behind a file link in the terminal. A network volume that went away can take a long time to answer, so
/// none of it is asked on the main thread (#103).
nonisolated enum TerminalFile {
    /// What a link to a file leads to.
    enum Target: Equatable, Sendable {
        case file(File)
        case folder(URL)
        /// A device, a FIFO, a socket or nothing at all: never opened, as a read of it could block or never end.
        case other
    }

    /// A file to open in a tab.
    struct File: Equatable, Sendable {
        let url: URL
        /// The name to title its tab with, when it came by a link that has another one.
        var name: String?
        /// `true` for a file from outside the project, whose preview has limits (`EditorBuffer.isRestricted`).
        var isRestricted = false
    }

    /// What the link to `url` leads to, for the window on the folder `root` with the tabs `tabs`.
    static func target(of url: URL, root: URL, tabs: [URL]) -> Target {
        // Followed to what it points at: `attributesOfItem` reports a link as a link.
        let destination = resolved(url)
        switch try? FileManager.default.attributesOfItem(atPath: destination.path)[.type] as? FileAttributeType {
        case .typeRegular: return .file(file(at: url, leadingTo: destination, root: root, tabs: tabs))
        case .typeDirectory: return .folder(url)
        default: return .other
        }
    }

    /// The tab to open for the link `url` to the file `destination`. A file from outside the project opens with the
    /// limits such files get (#170), and under the path they were decided on, as `OutsideFile` says.
    private static func file(at url: URL, leadingTo destination: URL, root: URL, tabs: [URL]) -> File {
        // A tab already on the file keeps the limits it has, and is the file's tab by whatever path (#136).
        if tabs.contains(url) { return File(url: url) }
        if let tab = tabs.first(where: { $0.isFileURL && resolved($0) == destination }) { return File(url: tab) }
        let folder = resolved(root)
        guard FileTarget.isInside(destination, root: folder) else {
            let name = url.lastPathComponent
            return File(url: destination, name: name == destination.lastPathComponent ? nil : name, isRestricted: true)
        }
        // Spelled as the project spells its files, as the tree's rows and the other tabs are. Not with a ".." left in
        // it, which reads one way as text and another on disk.
        if FileTarget.isInside(url, root: root), !url.pathComponents.contains("..") { return File(url: url) }
        let below = destination.pathComponents.dropFirst(folder.pathComponents.count)
        return File(url: below.reduce(root) { $0.appending(path: $1, directoryHint: .notDirectory) })
    }

    /// `url` with its links followed as the disk follows them: `resolvingSymlinksInPath` alone takes a ".." after a
    /// linked folder for the folder the link is in.
    private static func resolved(_ url: URL) -> URL {
        guard let path = realpath(url.path, nil) else { return OutsideFile(url).url }
        defer { free(path) }
        return OutsideFile(URL(filePath: String(cString: path), directoryHint: .notDirectory)).url
    }

    /// What `work` answers, for a caller on the main thread that needs it now. `work` runs off it, and is waited for
    /// `seconds` at most: a disk that answers, as nearly always, is answered here, and one that does not is left to
    /// finish, its answer going to `late`.
    static func answer<Answer: Sendable>(
        within seconds: Double, from work: @escaping @Sendable () -> Answer, late: @escaping @MainActor (Answer) -> Void
    ) -> Answer? {
        let pending = Pending<Answer>()
        let done = DispatchSemaphore(value: 0)
        // A thread of its own rather than a task: one stuck on a dead volume must not take a place in Swift's pool.
        DispatchQueue.global(qos: .userInitiated).async {
            let answer = work()
            pending.lock.lock()
            let isLate = pending.isGivenUp
            if !isLate { pending.answer = answer }
            pending.lock.unlock()
            guard isLate else {
                done.signal()
                return
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { late(answer) } }
        }
        _ = done.wait(timeout: .now() + seconds)
        pending.lock.lock()
        defer { pending.lock.unlock() }
        if pending.answer == nil { pending.isGivenUp = true }
        return pending.answer
    }

    /// Runs `work` off the main thread, and `then` on it with the answer.
    static func ask<Answer: Sendable>(_ work: @escaping @Sendable () -> Answer, then: @escaping @MainActor (Answer) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let answer = work()
            DispatchQueue.main.async { MainActor.assumeIsolated { then(answer) } }
        }
    }

    /// An answer on its way from one thread to another, `lock` held to look at it.
    private final class Pending<Answer>: @unchecked Sendable {
        let lock = NSLock()
        var answer: Answer?
        var isGivenUp = false
    }
}
