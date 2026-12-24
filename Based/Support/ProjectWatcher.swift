import CoreServices
import Foundation

/// Reports changes anywhere under a project folder (FSEvents), batched over a
/// short delay so a `git checkout` or a build arrives as one callback.
final class ProjectWatcher {
    /// What a batch of file events changed.
    struct Change {
        /// Something the tree, Find in Project or the file index list, the project folder itself, or the
        /// repository's ignore rules: all of it is read again.
        var isListed = false
        /// The folders whose entries changed, as paths from the project folder ("" for the folder itself),
        /// dependency and build folders included.
        var folders: Set<String> = []

        mutating func merge(_ other: Change) {
            isListed = isListed || other.isListed
            folders.formUnion(other.folders)
        }
    }

    private var stream: FSEventStreamRef?
    private let onChange: (Change) -> Void
    private let onGitChange: () -> Void
    /// The repository's folder when it's outside the project: the project is a
    /// linked worktree, or a folder inside a bigger repository.
    private let outsideGitDirectory: String?
    /// The repository's `info` folder, whose `exclude` rules dim files in the tree. A linked worktree's is in
    /// the main repository's folder (`commonDirectory`), outside both the project and its own git folder.
    private let infoDirectory: String?
    /// The project's real path, as events name it, to tell a change in a dependency or build folder.
    private let realRoot: String
    /// When `onChange` last ran, the call waiting for the throttle to end and what it will report.
    private var lastChange = Date.distantPast
    private var pendingChange: DispatchWorkItem?
    private var pending = Change()
    /// At most one call this often, so a running build or `npm install` does not redo the tree every 0.3 s.
    private static let changeInterval: TimeInterval = 1

    /// `onChange` is for changes to the project's files. `onGitChange` is for
    /// those that only touch the repository (a commit, staging a file), which leave
    /// the files alone but change their git status. Both run on the main queue.
    init(url: URL, onChange: @escaping (Change) -> Void, onGitChange: @escaping () -> Void) {
        self.onChange = onChange
        self.onGitChange = onGitChange
        let root = url.path(percentEncoded: false)
        realRoot = GitRepository.canonicalPath(root).trimmingTrailingSlash
        var watched = [root]
        let repository = GitRepository.locate(containing: url)
        if let directory = repository?.gitDirectory, !directory.hasPrefix(realRoot + "/") {
            watched.append(directory)
            outsideGitDirectory = directory
        } else {
            outsideGitDirectory = nil
        }
        infoDirectory = repository.map { $0.commonDirectory + "/info" }
        if let infoDirectory, !isInside(infoDirectory, realRoot), !isInside(infoDirectory, outsideGitDirectory) {
            watched.append(infoDirectory)
        }

        var context = FSEventStreamContext(
            version: 0,
            // Released in `stop()`, so the stream never outlives its watcher.
            info: Unmanaged.passRetained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let watcher = Unmanaged<ProjectWatcher>.fromOpaque(info).takeUnretainedValue()
            let changed = (unsafeBitCast(paths, to: NSArray.self) as? [String]) ?? []
            let rootChanged = (0..<count).contains {
                flags[$0] & FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged) != 0
            }
            MainActor.assumeIsolated { watcher.handle(changed, rootChanged: rootChanged) }
        }
        guard let stream = FSEventStreamCreate(
            nil, callback, &context,
            watched as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.3,
            // WatchRoot: the project folder itself moving or going away arrives as a root-changed event.
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot)
        ) else {
            Unmanaged.passUnretained(self).release()
            return
        }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    func stop() {
        pendingChange?.cancel()
        pendingChange = nil
        pending = Change()
        guard let stream else { return }
        self.stream = nil
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        Unmanaged.passUnretained(self).release()
    }

    private func handle(_ paths: [String], rootChanged: Bool) {
        // Git rewrites its own files constantly (index, locks, logs); the working
        // tree changes a checkout makes arrive as their own events. The repository's
        // `info` folder holds `exclude`, whose rules dim files in the tree, so a change
        // there counts: `.git/info`, or `infoDirectory` for a linked worktree.
        var change = Change(isListed: rootChanged)
        for path in paths {
            if path.contains("/.git/info") || isInside(path, infoDirectory) {
                change.isListed = true
                continue
            }
            guard !path.contains("/.git/"), !path.hasSuffix("/.git"), !isInside(path, outsideGitDirectory) else { continue }
            guard let relative = relativePath(of: path) else {
                change.isListed = true
                continue
            }
            change.folders.insert(relative)
            // A dependency or build folder is not listed, but an open file or a tracked file may be in it.
            if !isInsideSkippedFolder(relative) { change.isListed = true }
        }
        if change.isListed || !change.folders.isEmpty {
            changed(change)
        } else if paths.contains(where: changesGitStatus) {
            onGitChange()
        }
    }

    /// Runs `onChange` now, or when the throttle ends if it ran less than `changeInterval` ago, with every
    /// change since the last call.
    private func changed(_ change: Change) {
        pending.merge(change)
        let wait = Self.changeInterval - Date().timeIntervalSince(lastChange)
        guard wait > 0 else {
            flush()
            return
        }
        guard pendingChange == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingChange = nil
            self.flush()
        }
        pendingChange = item
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: item)
    }

    private func flush() {
        let change = pending
        pending = Change()
        lastChange = Date()
        onChange(change)
    }

    /// `path` from the project folder, "" for the folder itself; `nil` outside it.
    private func relativePath(of path: String) -> String? {
        let path = path.trimmingTrailingSlash
        if path == realRoot { return "" }
        guard path.hasPrefix(realRoot + "/") else { return nil }
        return String(path.dropFirst(realRoot.count + 1))
    }

    /// In a folder Quick Open skips (`node_modules`, `.build`, …). An event names the folder whose entries
    /// changed, so such a folder appearing or going is listed, as an event on its parent.
    private func isInsideSkippedFolder(_ relative: String) -> Bool {
        relative.split(separator: "/").contains { ProjectFileIndex.skippedFolders.contains(String($0)) }
    }

    private func isInside(_ path: String, _ folder: String?) -> Bool {
        guard let folder else { return false }
        return path.trimmingTrailingSlash == folder || path.hasPrefix(folder + "/")
    }

    /// Events name the folder that changed. The index and HEAD are at the top of
    /// the repository's folder and branches under `refs`; the rest (objects, logs)
    /// changes without the status changing.
    private func changesGitStatus(_ path: String) -> Bool {
        let folder = path.trimmingTrailingSlash
        if folder.hasSuffix("/.git") || folder.contains("/.git/refs") { return true }
        guard let outsideGitDirectory else { return false }
        return folder == outsideGitDirectory || folder.hasPrefix(outsideGitDirectory + "/refs")
    }
}
