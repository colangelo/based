import Foundation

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
    static func isInside(_ url: URL, root: URL) -> Bool {
        url.isFileURL && url.standardizedFileURL.pathComponents.dropLast()
            .starts(with: root.standardizedFileURL.pathComponents)
    }
}
