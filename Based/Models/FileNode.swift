import Foundation
import Observation

/// A file or folder in the explorer tree. Folder contents load lazily on expand.
@Observable
final class FileNode: Identifiable {
    let url: URL
    let name: String
    /// A link to a folder is a folder: this follows the link.
    let isDirectory: Bool
    /// Whether this is a symbolic link, and where it leads.
    let link: LinkState
    /// Path from the project root, "" for the root itself; used to match ignore rules.
    let relativePath: String

    /// Matched by a .gitignore rule, itself or through an ignored parent folder.
    private(set) var isIgnored: Bool
    /// Dims dotfiles. Off in a git repository, where its ignore rules decide what's
    /// dimmed and tracked dotfolders such as `.github` are part of the project.
    private var dimsDotfiles: Bool
    /// Ignore rules in effect for this node's parent folder.
    @ObservationIgnored private var inheritedRules: GitIgnoreStack
    /// Ignore rules for this folder's children: inherited ones plus its own .gitignore.
    @ObservationIgnored private var childRules: GitIgnoreStack?

    /// `nil` until the folder has been expanded for the first time.
    private(set) var children: [FileNode]?
    var isExpanded = false {
        didSet { if isExpanded { loadChildrenIfNeeded() } }
    }

    var id: URL { url }

    /// Shown dimmed in the tree: gitignored items, broken links, and outside a git repository,
    /// dotfiles (which Finder hides).
    var isDimmed: Bool { isIgnored || link.isBroken || (dimsDotfiles && name.hasPrefix(".")) }

    /// The project root, with the repository's rules from outside the project:
    /// `info/exclude`, and the .gitignore files of the folders above it.
    convenience init(root url: URL) {
        let state = Self.rootState(of: url)
        self.init(
            url: url, isDirectory: true, link: .none, relativePath: "", isIgnored: false,
            dimsDotfiles: state.dimsDotfiles, inheritedRules: state.rules
        )
    }

    /// The root's rules from outside the project, and whether it dims dotfiles. Read again on each reload, so
    /// `git init` in an open folder or an edit of `info/exclude` shows without reopening the project.
    private static func rootState(of url: URL) -> (rules: GitIgnoreStack, dimsDotfiles: Bool) {
        let repository = GitRepository.locate(containing: url)
        let rules = GitIgnoreStack.project(at: url, in: repository)
        // Also for a folder inside a repository, or a worktree, whose `.git` is a file;
        // not for one in a folder the repository ignores.
        let isRepository = repository != nil && rules != nil
        return (rules ?? GitIgnoreStack(), !isRepository)
    }

    private init(
        url: URL, isDirectory: Bool, link: LinkState, relativePath: String, isIgnored: Bool,
        dimsDotfiles: Bool, inheritedRules: GitIgnoreStack
    ) {
        self.url = url
        self.name = url.lastPathComponent
        self.isDirectory = isDirectory
        self.link = link
        self.relativePath = relativePath
        self.isIgnored = isIgnored
        self.dimsDotfiles = dimsDotfiles
        self.inheritedRules = inheritedRules
    }

    func loadChildrenIfNeeded() {
        guard isDirectory, children == nil else { return }
        folderNumber = Self.number(of: url)
        children = contents()
    }

    /// Which folder on disk `children` were read from: another one can take its name.
    @ObservationIgnored private var folderNumber: UInt64?

    private static func number(of url: URL) -> UInt64? {
        var info = stat()
        return stat(url.path(percentEncoded: false), &info) == 0 ? info.st_ino : nil
    }

    /// Re-reads every loaded folder, keeping existing nodes (and their expansion state).
    /// Ignore rules are re-read too, so editing a .gitignore updates the dimming.
    func reload() {
        // The project root's rules come from outside it, which may have changed too.
        if isDirectory, relativePath.isEmpty {
            let state = Self.rootState(of: url)
            inheritedRules = state.rules
            dimsDotfiles = state.dimsDotfiles
        }
        guard isDirectory, children != nil else { return }
        childRules = nil
        readEntries().forEach { $0.reload() }
    }

    /// Follows a change in the entries of the folders at `paths` (from the project folder, "" for the folder itself;
    /// this is the project's root): only those are read again, if the tree has them loaded. All below one is too when
    /// its ignore rules changed, as is what leads out of the tree by a link: events name the real folder.
    func reload(folders paths: Set<String>) {
        for path in paths.sorted() {
            var folder: FileNode? = self
            for name in path.split(separator: "/") { folder = folder?.children?.first { $0.name == name } }
            folder?.reloadEntries()
        }
        reloadLinkedFolders()
    }

    private func reloadEntries() {
        guard isDirectory, children != nil else { return }
        if relativePath.isEmpty {
            let state = Self.rootState(of: url)
            guard state.rules == inheritedRules, state.dimsDotfiles == dimsDotfiles else { return reload() }
        }
        let before = childRules
        childRules = nil
        guard before == rulesForChildren() else { return reload() }
        for node in readEntries() where node.children != nil && node.folderNumber != Self.number(of: node.url) {
            node.reload()
        }
    }

    private func reloadLinkedFolders() {
        for node in children ?? [] where node.children != nil {
            if node.link.isLink { node.reload() } else { node.reloadLinkedFolders() }
        }
    }

    /// Reads this folder's own entries again, keeping the nodes that still stand for the same thing.
    private func readEntries() -> [FileNode] {
        let old = children ?? []
        folderNumber = Self.number(of: url)
        let existing = Dictionary(old.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        let fresh = contents().map { node in
            // A link that now leads elsewhere (or nowhere) is a different node.
            guard let kept = existing[node.url], kept.link == node.link, kept.isDirectory == node.isDirectory
            else { return node }
            if kept.isIgnored != node.isIgnored { kept.isIgnored = node.isIgnored }
            kept.inheritedRules = node.inheritedRules
            if kept.dimsDotfiles != node.dimsDotfiles { kept.dimsDotfiles = node.dimsDotfiles }
            return kept
        }
        // Set only when it differs: the views of the whole tree follow it.
        if !old.elementsEqual(fresh, by: ===) { children = fresh }
        return fresh
    }

    func collapseAll() {
        children?.forEach {
            $0.isExpanded = false
            $0.collapseAll()
        }
    }

    private static let hiddenNames: Set<String> = [".DS_Store", ".git"]

    private func rulesForChildren() -> GitIgnoreStack {
        if let childRules { return childRules }
        let rules = inheritedRules.adding(GitIgnoreFile(base: relativePath, url: url.appending(path: ".gitignore")))
        childRules = rules
        return rules
    }

    private func contents() -> [FileNode] {
        // By path, not by URL: the URL form refuses a link to a folder ("Not a directory"),
        // and the children belong under the link's own path either way.
        let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false))) ?? []
        let urls = names.map { url.appending(path: $0, directoryHint: .notDirectory) }
        let rules = rulesForChildren()

        return urls
            .filter { !Self.hiddenNames.contains($0.lastPathComponent) }
            .map { childURL in
                let (link, isDir) = LinkState.read(childURL)
                let normalized = URL(
                    filePath: childURL.path(percentEncoded: false),
                    directoryHint: isDir ? .isDirectory : .notDirectory
                )
                let name = childURL.lastPathComponent
                let path = relativePath.isEmpty ? name : relativePath + "/" + name
                return FileNode(
                    url: normalized,
                    isDirectory: isDir,
                    link: link,
                    relativePath: path,
                    // git sees a link as a file, so a `dir/` rule doesn't match it.
                    isIgnored: isIgnored || rules.isIgnored(path, isDirectory: isDir && !link.isLink),
                    dimsDotfiles: dimsDotfiles,
                    inheritedRules: rules
                )
            }
            .sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }
}
