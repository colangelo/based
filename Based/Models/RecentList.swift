/// Which projects Open Recent keeps, by id. A project whose window is open always stays: the next launch finds the window,
/// and the unsaved text hot exit kept for it, through this list (#156).
nonisolated enum RecentList {
    /// Where a project's folder was before, most recent first, after it moved from `old` to `new`: its session and the
    /// unsaved text kept for it are found by those paths (#137).
    static func formerPaths(_ former: [String], movedFrom old: String, to new: String) -> [String] {
        guard old != new else { return former }
        return Array(([old] + former.filter { $0 != old && $0 != new }).prefix(5))
    }

    /// Whether a folder's entry says it was opened only for a file in it, and so isn't a recent project (#180). Opening
    /// the folder itself makes it one, and a file opened in it later doesn't undo that.
    static func isOpenedForFile(isNew: Bool, before: Bool, nowForFile: Bool) -> Bool {
        nowForFile && (isNew || before)
    }

    /// Whether the window on `root` takes `file`, both as path components. Any file below it, but for a folder opened
    /// only for a file in it: such a window on the home folder would take every file there is (#180).
    static func takes(_ file: [String], root: [String], onlyDirectly: Bool) -> Bool {
        guard file.count > root.count, file.starts(with: root) else { return false }
        return !onlyDirectly || file.count == root.count + 1
    }

    /// Those of `newestFirst` that stay with room for `limit`, in order: every open one, then the newest others.
    static func kept<ID: Hashable>(of newestFirst: [ID], limit: Int, open: Set<ID>) -> [ID] {
        var room = max(0, limit - newestFirst.count(where: open.contains))
        return newestFirst.filter { id in
            if open.contains(id) { return true }
            guard room > 0 else { return false }
            room -= 1
            return true
        }
    }
}
