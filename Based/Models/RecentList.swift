/// Which projects Open Recent keeps, by id. A project whose window is open always stays: the next launch finds the window,
/// and the unsaved text hot exit kept for it, through this list (#156).
nonisolated enum RecentList {
    /// Where a project's folder was before, most recent first, after it moved from `old` to `new`: its session and the
    /// unsaved text kept for it are found by those paths (#137).
    static func formerPaths(_ former: [String], movedFrom old: String, to new: String) -> [String] {
        guard old != new else { return former }
        return Array(([old] + former.filter { $0 != old && $0 != new }).prefix(5))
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
