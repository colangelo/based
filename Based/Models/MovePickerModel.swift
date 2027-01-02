import Foundation
import Observation

/// One row of the Move… picker: a folder of the project (or the project itself).
struct MoveFolderResult: Identifiable {
    let item: QuickOpenItem
    let positions: [Int]
    let isRoot: Bool

    var id: URL { item.url }
}

/// State behind the Move… picker (#118): the project's folders, a query that filters them as in Quick Open,
/// and the keyboard selection. The item's own folder, the item itself and, for a folder, everything below it
/// are left out, since `WorkspaceModel.move` would refuse them.
@Observable
final class MovePickerModel {
    static let resultLimit = 60

    let rootURL: URL
    /// The file or folder being moved.
    private(set) var item: URL?

    var query = "" {
        // Only on a real change, as in Quick Open: Return must move into the row that is selected.
        didSet { if query != oldValue { updateResults() } }
    }
    private(set) var results: [MoveFolderResult] = []
    var selectedIndex = 0
    private(set) var isIndexing = false

    @ObservationIgnored private var folders: [QuickOpenItem] = []
    @ObservationIgnored private var indexTask: Task<Void, Never>?

    init(rootURL: URL) {
        self.rootURL = rootURL
    }

    var selectedResult: MoveFolderResult? {
        results.indices.contains(selectedIndex) ? results[selectedIndex] : nil
    }

    /// Starts a pick for `item`: clears the query and scans the project's folders.
    func prepare(item: URL) {
        self.item = item
        query = ""
        folders = []
        updateResults()
        indexTask?.cancel()
        isIndexing = true
        let root = rootURL
        indexTask = Task { [weak self] in
            let folders = await runDetached {
                ProjectFileIndex.scanFolders(root: root)
            }
            guard let self, !Task.isCancelled else { return }
            self.folders = folders
            self.isIndexing = false
            self.updateResults()
        }
    }

    func moveSelection(by offset: Int) {
        guard !results.isEmpty else { return }
        selectedIndex = (selectedIndex + offset + results.count) % results.count
    }

    private func updateResults() {
        guard let item else {
            results = []
            return
        }
        let itemPath = item.path(percentEncoded: false).trimmingTrailingSlash
        let ownFolder = (itemPath as NSString).deletingLastPathComponent
        let movesFolder = item.hasDirectoryPath
        func isOffered(_ url: URL) -> Bool {
            let path = url.path(percentEncoded: false).trimmingTrailingSlash
            if path == ownFolder { return false }
            return !(movesFolder && (path == itemPath || path.hasPrefix(itemPath + "/")))
        }

        let root = QuickOpenItem(url: rootURL, path: rootURL.lastPathComponent)
        let query = FuzzyMatcher.prepare(query)
        var offered: [MoveFolderResult] = []
        if query.isEmpty {
            if isOffered(rootURL) { offered.append(MoveFolderResult(item: root, positions: [], isRoot: true)) }
            offered += folders.lazy.filter { isOffered($0.url) }
                .prefix(Self.resultLimit).map { MoveFolderResult(item: $0, positions: [], isRoot: false) }
        } else {
            var matches: [(QuickOpenItem, FuzzyMatch, Bool)] = []
            for candidate in [root] + folders where isOffered(candidate.url) {
                if let match = FuzzyMatcher.match(query, in: candidate) {
                    matches.append((candidate, match, candidate.url == rootURL))
                }
            }
            matches.sort { lhs, rhs in
                if lhs.1.score != rhs.1.score { return lhs.1.score > rhs.1.score }
                if lhs.0.path.count != rhs.0.path.count { return lhs.0.path.count < rhs.0.path.count }
                return lhs.0.path < rhs.0.path
            }
            offered = matches.prefix(Self.resultLimit).map { MoveFolderResult(item: $0.0, positions: $0.1.positions, isRoot: $0.2) }
        }
        results = Array(offered.prefix(Self.resultLimit))
        selectedIndex = 0
    }
}

extension ProjectFileIndex {
    /// The project's folders for the Move… picker, by relative path, skipping what Quick Open skips: the
    /// version-control, dependency and build folders, gitignored folders, and symbolic links (a link to a folder
    /// could lead out of the project).
    nonisolated static func scanFolders(root: URL) -> [QuickOpenItem] {
        let rootPath = root.path(percentEncoded: false).trimmingTrailingSlash
        // The real folder, named from the project's own path below: see `scan(root:)`.
        let walkedPath = GitRepository.canonicalPath(rootPath)
        guard let enumerator = FileManager().enumerator(
            at: URL(filePath: walkedPath, directoryHint: .isDirectory),
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [],
            errorHandler: { _, _ in true }
        ) else { return [] }

        let rootRules = GitIgnoreStack.project(at: root)
            .adding(GitIgnoreFile(base: "", url: root.appending(path: ".gitignore")))
        var rulesByFolder: [String: GitIgnoreStack] = ["": rootRules]

        var folders: [QuickOpenItem] = []
        for case let url as URL in enumerator {
            if Task.isCancelled { return [] }
            let path = url.path(percentEncoded: false).trimmingTrailingSlash
            guard path.hasPrefix(walkedPath + "/") else { continue }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values?.isSymbolicLink != true, values?.isDirectory == true else { continue }
            let relative = String(path.dropFirst(walkedPath.count + 1))
            let parent = relative.lastIndex(of: "/").map { String(relative[..<$0]) } ?? ""
            let rules = rulesByFolder[parent] ?? rootRules
            if skippedFolders.contains(url.lastPathComponent) || isPrivate(path, home: home) || rules.isIgnored(relative, isDirectory: true) {
                enumerator.skipDescendants()
                continue
            }
            rulesByFolder[relative] = rules.adding(GitIgnoreFile(base: relative, url: url.appending(path: ".gitignore")))
            // The tree's form of a folder URL: a trailing slash.
            folders.append(QuickOpenItem(url: URL(filePath: rootPath + "/" + relative, directoryHint: .isDirectory), path: relative))
            if folders.count >= maxFiles { break }
        }
        folders.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return folders
    }
}
