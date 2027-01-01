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
            url: url, name: url.lastPathComponent, isDirectory: true, link: .none, relativePath: "", isIgnored: false,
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
        url: URL, name: String, isDirectory: Bool, link: LinkState, relativePath: String, isIgnored: Bool,
        dimsDotfiles: Bool, inheritedRules: GitIgnoreStack
    ) {
        self.url = url
        self.name = name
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
        children = contents(keeping: [])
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
        let fresh = contents(keeping: old)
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

    /// The folder's entries in the tree's order. One that `old` already has a node for keeps it, and its place:
    /// only what is new is made and sorted, as a reload of a large folder happens at every change in it.
    private func contents(keeping old: [FileNode]) -> [FileNode] {
        // By path, not by URL: a link to a folder is read through the link, and the children belong under the
        // link's own path either way.
        let folder = url.absoluteURL
        let rules = rulesForChildren()
        let existing = Dictionary(old.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        var kept: Set<ObjectIdentifier> = []
        var folders: [FileNode] = []
        var files: [FileNode] = []
        for entry in Self.entries(atPath: folder.path(percentEncoded: false)) where !Self.hiddenNames.contains(entry.name) {
            // The listing already says what an entry is: only a link (or an entry of a file system that doesn't
            // say) is looked at again.
            var link = LinkState.none
            var isDir = entry.type == DT_DIR
            if entry.type == DT_LNK || entry.type == DT_UNKNOWN {
                (link, isDir) = LinkState.read(folder.appending(path: entry.name, directoryHint: .notDirectory))
            }
            // A URL spells a name decomposed, as `lastPathComponent` gives it back; ASCII has one spelling.
            let name = entry.name.utf8.allSatisfy { $0 < 0x80 }
                ? entry.name
                : folder.appending(path: entry.name, directoryHint: .notDirectory).lastPathComponent
            let path = relativePath.isEmpty ? name : relativePath + "/" + name
            // git sees a link as a file, so a `dir/` rule doesn't match it.
            let ignored = isIgnored || rules.isIgnored(path, isDirectory: isDir && !link.isLink)
            // A link that now leads elsewhere (or nowhere) is a different node.
            if let node = existing[name], node.link == link, node.isDirectory == isDir {
                if node.isIgnored != ignored { node.isIgnored = ignored }
                node.inheritedRules = rules
                if node.dimsDotfiles != dimsDotfiles { node.dimsDotfiles = dimsDotfiles }
                kept.insert(ObjectIdentifier(node))
                continue
            }
            let node = FileNode(
                url: folder.appending(path: entry.name, directoryHint: isDir ? .isDirectory : .notDirectory),
                name: name,
                isDirectory: isDir,
                link: link,
                relativePath: path,
                isIgnored: ignored,
                dimsDotfiles: dimsDotfiles,
                inheritedRules: rules
            )
            if isDir { folders.append(node) } else { files.append(node) }
        }
        return Self.merged(
            old.filter { kept.contains(ObjectIdentifier($0)) },
            Self.sortedByName(folders) + Self.sortedByName(files)
        )
    }

    /// Two lists in the tree's order (folders first, then by name) as one, comparing only where the new ones go.
    private static func merged(_ old: [FileNode], _ new: [FileNode]) -> [FileNode] {
        if old.isEmpty { return new }
        var result: [FileNode] = []
        result.reserveCapacity(old.count + new.count)
        var taken = 0
        for node in new {
            var low = taken
            var high = old.count
            while low < high {
                let middle = (low + high) / 2
                let other = old[middle]
                let isBefore = other.isDirectory == node.isDirectory
                    ? other.name.localizedStandardCompare(node.name) == .orderedAscending
                    : other.isDirectory
                if isBefore { low = middle + 1 } else { high = middle }
            }
            result += old[taken..<low]
            result.append(node)
            taken = low
        }
        result += old[taken...]
        return result
    }

    /// The names in the folder at `path` and what `readdir` says each one is; none when it can't be read.
    private static func entries(atPath path: String) -> [(name: String, type: Int32)] {
        guard let stream = opendir(path) else { return [] }
        defer { closedir(stream) }
        var entries: [(name: String, type: Int32)] = []
        while let entry = readdir(stream) {
            let length = Int(entry.pointee.d_namlen)
            let name = withUnsafeBytes(of: entry.pointee.d_name) { String(decoding: $0.prefix(length), as: UTF8.self) }
            // Without the regular `._` files, as Foundation lists a folder: macOS keeps other file systems' metadata in them.
            if name == "." || name == ".." || (entry.pointee.d_type == DT_REG && name.hasPrefix("._")) { continue }
            entries.append((name, Int32(entry.pointee.d_type)))
        }
        return entries
    }

    /// `nodes` in Finder's order of names. Sorted as Foundation strings by their own method: a Swift closure
    /// bridges both names at every comparison, which takes twice as long.
    private static func sortedByName(_ nodes: [FileNode]) -> [FileNode] {
        let names = nodes.map { $0.name as NSString }
        // By object: two spellings of one name are equal as Swift strings.
        let byName = Dictionary(zip(names.map(ObjectIdentifier.init), nodes), uniquingKeysWith: { first, _ in first })
        return (names as NSArray).sortedArray(using: #selector(NSString.localizedStandardCompare(_:)))
            .compactMap { byName[ObjectIdentifier($0 as AnyObject)] }
    }
}
