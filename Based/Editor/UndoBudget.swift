/// How much text a tab's undo history may hold in reloads from disk. Each reload is an undo step that keeps the text it
/// replaced and the text that came: a file that another program rewrites all day would grow the history without end
/// (300 reloads of a 185 KB file took 122 MB). Over the limit, the history starts again with the reload that went over
/// it, so the last one can always be undone.
nonisolated struct UndoBudget {
    /// About 20 MB of plain text, in UTF-16 units.
    static let limit = 10_000_000

    private(set) var held = 0

    /// Counts one more reload; whether the steps before it have to go.
    mutating func isSpent(byReplacing old: Int, with new: Int) -> Bool {
        let isSpent = held > 0 && held + old + new > Self.limit
        held = (isSpent ? 0 : held) + old + new
        return isSpent
    }
}
