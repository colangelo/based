import Foundation

/// What a batch of file events changed in a project (`ProjectWatcher`).
nonisolated struct ProjectChange: Equatable {
    /// Something the tree, Find in Project or the file index list.
    var isListed = false
    /// The events don't say which folders: the project folder itself moved, the repository's ignore rules changed, or
    /// macOS dropped events. All of the tree is read again.
    var isWhole = false
    /// The folders whose entries changed, as paths from the project folder ("" for the folder itself),
    /// dependency and build folders included.
    var folders: Set<String> = []
    /// Only the repository changed: a commit, a push, staging a file.
    var isGit = false

    /// Past this many folders, one pass over the whole tree is cheaper than looking each up.
    static let maxFolders = 200

    var isEmpty: Bool { self == ProjectChange() }

    mutating func merge(_ other: ProjectChange) {
        isListed = isListed || other.isListed
        isWhole = isWhole || other.isWhole
        isGit = isGit || other.isGit
        // Nothing to add for a window that is not seen for days.
        if isWhole { folders = [] } else { folders.formUnion(other.folders) }
        if folders.count > Self.maxFolders {
            isWhole = true
            folders = []
        }
        if isWhole { isListed = true }
    }
}

/// The changes a window nobody can see has not followed yet (#161): minimized, behind others or on another Space, it only
/// notes them, and catches up once when it is seen again.
nonisolated struct UnseenChanges {
    private var missed = ProjectChange()

    /// What to follow now, with the window seen or not; `nil` for nothing.
    mutating func follow(_ change: ProjectChange, isSeen: Bool) -> ProjectChange? {
        missed.merge(change)
        guard isSeen, !missed.isEmpty else { return nil }
        defer { missed = ProjectChange() }
        return missed
    }

    /// The window can be seen again.
    mutating func catchUp() -> ProjectChange? { follow(ProjectChange(), isSeen: true) }
}
