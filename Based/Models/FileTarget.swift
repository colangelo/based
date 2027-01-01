import Foundation

/// A file or folder renamed or moved, and where that takes the open tabs: its own, or those of what is inside it.
nonisolated struct FileMove {
    /// Paths without a slash at the end.
    let from: String
    let to: String

    init(from: String, to: String) {
        self.from = from.count > 1 && from.hasSuffix("/") ? String(from.dropLast()) : from
        self.to = to.count > 1 && to.hasSuffix("/") ? String(to.dropLast()) : to
    }

    /// Where `path` is after the move, `nil` when it stays where it is.
    func target(of path: String) -> String? {
        guard path == from || path.hasPrefix(from + "/") else { return nil }
        return to + path.dropFirst(from.count)
    }

    /// The tab, of those in `open`, that a moved tab would land on and replace. It has no file (the move is refused
    /// where there is one), so its text is only there: that of a file deleted while it was open (#152).
    func covered(open: [String]) -> String? {
        let staying = Set(open.filter { target(of: $0) == nil })
        return open.compactMap(target).first(where: staying.contains)
    }
}

/// The item the File menu's file commands act on, and so the command palette's (#118, #120): the tree's selected
/// item when the tree has the keyboard, else the active tab's file. The palette takes the keyboard from the tree,
/// so `WorkspaceModel` fixes the target when the palette opens.
struct FileTarget: Equatable {
    var item: URL?

    /// Each command then takes the item only if it can act on it.
    static func current(treeHasKeyboard: Bool, selection: URL?, activeTab: URL?) -> FileTarget {
        FileTarget(item: treeHasKeyboard ? selection : activeTab)
    }

    /// The items a command may get, whichever has the keyboard: the menu enables a command when one of them will do.
    static func candidates(selection: URL?, activeTab: URL?) -> [FileTarget] {
        [selection, activeTab].compactMap { $0 }.map { FileTarget(item: $0) }
    }

    /// Rename…, Duplicate, Move… and Move to Trash: an item inside the project, never the project folder itself,
    /// and none in a scratch window.
    func projectItem(root: URL, isScratch: Bool) -> URL? {
        guard !isScratch, let item, Self.isInside(item, root: root) else { return nil }
        return item
    }

    /// Show in Finder and Copy Path: a file or folder on disk, which may be outside the project (a tab after Save As).
    /// An untitled tab has none.
    var diskItem: URL? {
        guard let item, item.isFileURL else { return nil }
        return item
    }

    /// Copy Relative Path: an item on disk inside the project.
    func relativeItem(root: URL) -> URL? {
        guard let item = diskItem, Self.isInside(item, root: root) else { return nil }
        return item
    }

    /// Show File History: a file on disk, not a folder.
    var historyItem: URL? {
        guard let item = diskItem, !item.hasDirectoryPath else { return nil }
        return item
    }

    /// Whether `url` is inside the folder `root`, where the tree can show it. The folder itself is not.
    nonisolated static func isInside(_ url: URL, root: URL) -> Bool {
        url.isFileURL && url.standardizedFileURL.pathComponents.dropLast()
            .starts(with: root.standardizedFileURL.pathComponents)
    }
}
