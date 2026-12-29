import Foundation

/// Which folders `ProjectWatcher` watches for a project's repository besides the project itself, and which changes in
/// them can change the git status. A linked worktree has its index and HEAD in a git folder of its own, and its
/// branches in the main repository's (`GitRepository.commonDirectory`): a push from a terminal is recorded only there.
nonisolated struct GitWatch {
    /// The project's real path, without a slash at the end.
    let root: String
    /// The project's own git folder, and the one all worktrees of the repository share: the same but for a worktree.
    private let directories: [String]
    /// The repository's `info` folder, whose `exclude` rules dim files in the tree.
    let infoDirectory: String?

    init(root: String, repository: GitRepository?) {
        self.root = root
        let common = repository?.commonDirectory
        directories = [repository?.gitDirectory, common].compactMap(\.self).reduce(into: []) { found, folder in
            if !found.contains(folder) { found.append(folder) }
        }
        infoDirectory = common.map { $0 + "/info" }
    }

    /// The folders to watch besides the project: those that are not in it, nor in one another.
    var outside: [String] {
        directories.filter { folder in
            !Self.isInside(folder, root) && !directories.contains { $0 != folder && Self.isInside(folder, $0) }
        }
    }

    /// The change is one of the repository's own files, not of the project's.
    func isGitFile(_ path: String) -> Bool {
        path.contains("/.git/") || path.hasSuffix("/.git") || directories.contains { Self.isInside(path, $0) }
    }

    func isIgnoreRules(_ path: String) -> Bool {
        path.contains("/.git/info") || infoDirectory.map { Self.isInside(path, $0) } == true
    }

    /// Events name the folder that changed. The index and HEAD are at the top of the git folder, a fetch or a push with
    /// packed branches writes at the top too, and branches are under `refs`; the rest (objects, logs, the other
    /// worktrees) changes without the status changing.
    func changesStatus(_ path: String) -> Bool {
        let folder = path.trimmingTrailingSlash
        if folder.hasSuffix("/.git") || folder.contains("/.git/refs") { return true }
        return directories.contains { folder == $0 || folder == $0 + "/refs" || folder.hasPrefix($0 + "/refs/") }
    }

    static func isInside(_ path: String, _ folder: String) -> Bool {
        path.trimmingTrailingSlash == folder || path.hasPrefix(folder + "/")
    }
}
