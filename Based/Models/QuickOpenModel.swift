import Foundation
import Observation

/// One row in the Quick Open list.
struct QuickOpenResult: Identifiable {
    let item: QuickOpenItem
    /// Matched scalar indices into `item.path`, for highlighting.
    let positions: [Int]
    let isRecent: Bool

    var id: URL { item.url }
}

/// State behind Quick Open (⌘P): a background-built index of the project's files,
/// the query, the ranked results and the keyboard selection.
@Observable
final class QuickOpenModel {
    static let resultLimit = 60

    let rootURL: URL

    var query = "" {
        // Only on a real change: the field writes its unchanged text back on Return, and a refresh then put the
        // selection back on the first row, so Return opened that one instead of the row picked with ⌃N or ↓.
        didSet { if query != oldValue { updateResults() } }
    }
    private(set) var results: [QuickOpenResult] = []
    var selectedIndex = 0
    private(set) var isIndexing = false
    /// The project has more files than the index takes (`ProjectFileIndex.maxFiles`).
    private(set) var isIndexLimited = false

    @ObservationIgnored private var items: [QuickOpenItem] = [] {
        didSet { indexedURLs = Set(items.map(\.url)) }
    }
    @ObservationIgnored private var indexedURLs: Set<URL> = []
    @ObservationIgnored private var indexTask: Task<Void, Never>?
    /// Which files were opened how much lately, kept across launches and shared by every window (read again each
    /// time the panel is shown).
    @ObservationIgnored private var history = StoredUsageHistory.files.read()

    init(rootURL: URL) {
        self.rootURL = rootURL
    }

    var selectedResult: QuickOpenResult? {
        results.indices.contains(selectedIndex) ? results[selectedIndex] : nil
    }

    /// Sets the query (usually empty, ":" for Go to Line) and rescans the project;
    /// the previous index is shown meanwhile.
    func prepareForPresentation(activeFile: URL?, query: String = "") {
        self.activeFile = activeFile
        history = StoredUsageHistory.files.read()
        self.query = query
        updateResults()
        presentationCount += 1
        reindex()
    }

    /// Follows renamed files in the history.
    func noteMoved(_ transform: (URL) -> URL?) {
        StoredUsageHistory.files.change { history in
            history.rename { path in transform(Self.url(path)).map(Self.key) }
        }
    }

    /// From a trailing ":42" in the query: the line to go to.
    private(set) var lineTarget: Int?
    /// The query is only ":" and a number: Go to Line in the current file.
    private(set) var isGoToLine = false
    /// Bumped each time the panel is shown, to put the cursor after any prefilled text.
    private(set) var presentationCount = 0

    func noteOpened(_ url: URL) {
        StoredUsageHistory.files.change { $0.noteUse(of: Self.key(url)) }
    }

    nonisolated private static func key(_ url: URL) -> String { url.path(percentEncoded: false) }
    /// The index's form of a file URL, so a history entry and an indexed file are the same row.
    nonisolated private static func url(_ key: String) -> URL { URL(filePath: key, directoryHint: .notDirectory) }

    private var rootPrefix: String { rootURL.path(percentEncoded: false).trimmingTrailingSlash + "/" }

    /// This project's recently used files, as `UsageHistory.recentKeys` orders them.
    private func recentURLs() -> [URL] {
        let prefix = rootPrefix
        return history.recentKeys(excluding: activeFile.map(Self.key), where: { $0.hasPrefix(prefix) }).map(Self.url)
    }

    func moveSelection(by offset: Int) {
        guard !results.isEmpty else { return }
        selectedIndex = (selectedIndex + offset + results.count) % results.count
    }

    // MARK: Results

    @ObservationIgnored private var activeFile: URL?

    private func updateResults() {
        var text = self.query
        if let suffix = text.range(of: #":\d*$"#, options: .regularExpression) {
            lineTarget = Int(text[suffix].dropFirst())
            text = String(text[..<suffix.lowerBound])
        } else {
            lineTarget = nil
        }
        isGoToLine = text.isEmpty && self.query.hasPrefix(":")
        guard !isGoToLine else {
            results = []
            selectedIndex = 0
            return
        }
        let query = FuzzyMatcher.prepare(text)

        if query.isEmpty {
            results = defaultResults()
        } else {
            var matches: [(QuickOpenItem, FuzzyMatch)] = []
            for item in items + ignoredRecentItems() {
                if let match = FuzzyMatcher.match(query, in: item) {
                    // Files used a lot lately come first among close matches.
                    let bonus = history.matchBonus(of: Self.key(item.url))
                    matches.append((item, FuzzyMatch(score: match.score + bonus, positions: match.positions)))
                }
            }
            matches.sort { lhs, rhs in
                if lhs.1.score != rhs.1.score { return lhs.1.score > rhs.1.score }
                if lhs.0.path.count != rhs.0.path.count { return lhs.0.path.count < rhs.0.path.count }
                return lhs.0.path < rhs.0.path
            }
            results = matches.prefix(Self.resultLimit).map {
                QuickOpenResult(item: $0.0, positions: $0.1.positions, isRecent: false)
            }
        }
        selectedIndex = 0
    }

    /// With no query: the file opened before the current one, then the files used most lately (frecency), then the
    /// rest by path.
    private func defaultResults() -> [QuickOpenResult] {
        let byURL = Dictionary((items + ignoredRecentItems()).map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        let recent = recentURLs().compactMap { byURL[$0] }
        let recentSet = Set(recent.map(\.url))
        let rest = items.lazy.filter { !recentSet.contains($0.url) && $0.url != self.activeFile }
        return (recent.map { QuickOpenResult(item: $0, positions: [], isRecent: true) }
            + rest.prefix(Self.resultLimit).map { QuickOpenResult(item: $0, positions: [], isRecent: false) })
            .prefix(Self.resultLimit)
            .map { $0 }
    }

    /// Recently opened files the index left out (e.g. gitignored), so they can still
    /// be found again, as in VS Code.
    private func ignoredRecentItems() -> [QuickOpenItem] {
        let prefix = rootPrefix
        return recentURLs().prefix(30).compactMap { url in
            guard !indexedURLs.contains(url) else { return nil }
            let path = url.path(percentEncoded: false)
            guard FileManager.default.fileExists(atPath: path) else { return nil }
            return QuickOpenItem(url: url, path: String(path.dropFirst(prefix.count)))
        }
    }

    // MARK: Index

    private func reindex() {
        indexTask?.cancel()
        isIndexing = true
        let root = rootURL
        indexTask = Task { [weak self] in
            let listing = await runDetached {
                ProjectFileIndex.scan(root: root)
            }
            guard let self, !Task.isCancelled else { return }
            self.items = listing.items
            self.isIndexLimited = listing.isLimited
            self.isIndexing = false
            let selected = self.selectedResult?.id
            self.updateResults()
            // Keep the highlighted row if it is still there after the refresh.
            if let selected, let index = self.results.firstIndex(where: { $0.id == selected }) {
                self.selectedIndex = index
            }
        }
    }
}

/// Runs `work` off the calling task, gives its result, and is cancelled with the caller. A bare `Task.detached`
/// is not a child of the task that awaits it, so cancelling the caller left a full-project scan running.
func runDetached<T: Sendable>(priority: TaskPriority = .userInitiated,
                              _ work: @escaping @Sendable () -> T) async -> T {
    let task = Task.detached(priority: priority, operation: work)
    return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
}

/// Lists a project's files for Quick Open, leaving out what git would ignore.
/// Symbolic links are never followed: a link to a folder is left out (it could lead
/// back up the tree or out of the project), and so is a link to a file outside the
/// project or to nothing. A link to a file inside the project stays listed, since it
/// is an entry of the project that the tree shows and opens.
nonisolated enum ProjectFileIndex {
    static let maxFiles = 50_000

    /// What a scan found.
    struct Listing: Sendable {
        var items: [QuickOpenItem] = []
        /// The scan stopped at `maxFiles` with files left, rather than finding exactly that many.
        var isLimited = false
    }

    /// Always skipped, even without a .gitignore: version-control metadata,
    /// dependencies and build output.
    static let skippedFolders: Set<String> = [
        ".git", ".hg", ".svn", "node_modules", ".build", ".swiftpm", "DerivedData", "Pods",
    ]

    static let home = GitRepository.canonicalPath(FileManager().homeDirectoryForCurrentUser.path(percentEncoded: false).trimmingTrailingSlash)

    /// The home folder's own Library and Trash, in a window on the home folder or above it: other apps' data, which
    /// macOS asks the user about when it's read (#182). A window on one of them, or on a folder in it, still lists it.
    static func isPrivate(_ path: String, home: String) -> Bool {
        path == home + "/Library" || path == home + "/.Trash"
    }

    static func scan(root: URL, home: String = home) -> Listing {
        let rootPath = root.path(percentEncoded: false).trimmingTrailingSlash
        // Where a link's target lies is judged on real paths (a project under /tmp is under /private/tmp).
        let realRootPath = root.resolvingSymlinksInPath().path(percentEncoded: false).trimmingTrailingSlash
        // The enumerator lists nothing in a folder that is itself a link, and names what it finds by its real path: so
        // it gets the real folder, and what it finds is named from the project's own path again below.
        let walkedPath = GitRepository.canonicalPath(rootPath)
        guard let enumerator = FileManager().enumerator(
            at: URL(filePath: walkedPath, directoryHint: .isDirectory),
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey],
            options: [],
            errorHandler: { _, _ in true }
        ) else { return Listing() }

        // Ignore rules in effect inside each folder, keyed by project-relative path.
        // The enumerator visits a folder before its contents, so a parent's entry
        // always exists when a child needs it.
        let rootRules = GitIgnoreStack.project(at: root)
            .adding(GitIgnoreFile(base: "", url: root.appending(path: ".gitignore")))
        var rulesByFolder: [String: GitIgnoreStack] = ["": rootRules]

        var listing = Listing()
        for case let url as URL in enumerator {
            if Task.isCancelled { return Listing() }
            // Folder URLs from the enumerator end in "/"; rules and keys expect none.
            let path = url.path(percentEncoded: false).trimmingTrailingSlash
            guard path.hasPrefix(walkedPath + "/") else { continue }
            let relative = String(path.dropFirst(walkedPath.count + 1))
            let name = url.lastPathComponent
            let parent = relative.lastIndex(of: "/").map { String(relative[..<$0]) } ?? ""
            let rules = rulesByFolder[parent] ?? rootRules

            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey])
            if values?.isSymbolicLink == true {
                guard case .file(let target) = LinkState.read(url).state,
                      target.resolvingSymlinksInPath().path(percentEncoded: false).hasPrefix(realRootPath + "/")
                else { continue }
            }
            let isDirectory = values?.isSymbolicLink != true && values?.isDirectory == true
            if isDirectory {
                if skippedFolders.contains(name) || isPrivate(path, home: home) || rules.isIgnored(relative, isDirectory: true) {
                    enumerator.skipDescendants()
                } else {
                    rulesByFolder[relative] = rules.adding(
                        GitIgnoreFile(base: relative, url: url.appending(path: ".gitignore"))
                    )
                }
                continue
            }
            // A FIFO, a socket or a device is no file to list: reading one can block for good.
            if values?.isSymbolicLink != true, values?.isRegularFile != true { continue }
            if name == ".DS_Store" || rules.isIgnored(relative, isDirectory: false) { continue }

            // A file past the cap: the project has more than the index takes.
            guard listing.items.count < maxFiles else {
                listing.isLimited = true
                break
            }
            // Same form as the explorer tree's URLs, so tabs aren't opened twice.
            let normalized = URL(filePath: rootPath + "/" + relative, directoryHint: .notDirectory)
            listing.items.append(QuickOpenItem(url: normalized, path: relative))
        }
        listing.items.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return listing
    }
}
