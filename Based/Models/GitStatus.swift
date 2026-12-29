import Foundation

/// How a file differs from the last commit, as the explorer tree shows it.
nonisolated enum GitFileStatus: Sendable, Equatable {
    case modified
    case added
    case renamed
    case untracked
    case deleted
    case conflicted

    /// Which status a folder takes from the files inside it: the one most worth
    /// a look.
    fileprivate var weight: Int {
        switch self {
        case .conflicted: 3
        case .modified, .deleted: 2
        case .added, .renamed, .untracked: 1
        }
    }

    /// Whether an unstaged change of this kind can be thrown away from the Changes
    /// panel: an edit or a deletion is undone, an untracked file goes to the Trash.
    /// A conflict has to be settled, not discarded.
    var isDiscardable: Bool {
        self == .modified || self == .deleted || self == .untracked
    }
}

/// The repository a project folder belongs to: its own, or one further up.
nonisolated struct GitRepository: Sendable, Equatable {
    /// Where this working tree's index and HEAD are: `.git` itself, or for a linked
    /// worktree or a submodule, the folder its `.git` file points to. Canonical, as
    /// file system events report paths.
    let gitDirectory: String
    /// The project folder's path inside the working tree, ending in "/", or ""
    /// when the project is the working tree's root.
    let prefix: String

    static func locate(containing root: URL) -> GitRepository? {
        if case .repository(let repository) = place(of: root) { repository } else { nil }
    }

    enum Place {
        case none
        case repository(GitRepository)
        /// git may find a repository here that Based does not use, and why.
        case unusable(String)
    }

    /// What git finds from `root` up: at each level `.git` first, then whether the folder is a git folder itself.
    static func place(of root: URL) -> Place {
        let files = FileManager.default
        // From where the folder really is, as git looks from there too: reached
        // through a symlink, its place in the repository is the one git names
        // its files by, not the symlink's.
        var folder = canonicalPath(root.path(percentEncoded: false)).trimmingTrailingSlash
        var below: [String] = []
        while true {
            let dotGit = (folder as NSString).appendingPathComponent(".git")
            var isDirectory: ObjCBool = false
            if files.fileExists(atPath: dotGit, isDirectory: &isDirectory) {
                let directory = isDirectory.boolValue ? dotGit : linkedGitDirectory(in: dotGit, of: folder)
                guard let directory else { return .unusable("\(dotGit) doesn’t name its git folder") }
                return .repository(GitRepository(
                    gitDirectory: canonicalPath(directory),
                    prefix: below.isEmpty ? "" : below.joined(separator: "/") + "/"
                ))
            }
            if resemblesGitDirectory(folder) {
                return .unusable("\(folder) is a git folder itself, which Based doesn’t open as a project")
            }
            let parent = (folder as NSString).deletingLastPathComponent
            guard parent != folder, !parent.isEmpty else { return .none }
            below.insert((folder as NSString).lastPathComponent, at: 0)
            folder = parent
        }
    }

    /// The folder a `.git` file names ("gitdir: <path>"), relative to its own folder, read as git reads it.
    static func linkedGitDirectory(in file: String, of folder: String) -> String? {
        guard let path = pointer(in: file, after: "gitdir: ") else { return nil }
        return path.hasPrefix("/") ? path : (folder as NSString).appendingPathComponent(path)
    }

    /// What a one-line pointer file of git's (`.git`, `commondir`) says after `prefix`: all up to the line ends at its
    /// end or the first NUL. `nil` when it does not start with `prefix`, says nothing, or is not UTF-8.
    static func pointer(in file: String, after prefix: String) -> String? {
        var info = stat()
        // Reading a pipe would wait for ever.
        guard stat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              var bytes = FileManager.default.contents(atPath: file), bytes.starts(with: Data(prefix.utf8)) else { return nil }
        bytes = bytes.dropFirst(prefix.utf8.count)
        while let last = bytes.last, last == 0x0A || last == 0x0D { bytes.removeLast() }
        let path = bytes.prefix { $0 != 0 }
        return path.isEmpty ? nil : String(data: Data(path), encoding: .utf8)
    }

    /// Whether git could take `folder` for a repository's folder. Looser than git, where `isGitDirectory` is stricter:
    /// each errs on the side of no git.
    static func resemblesGitDirectory(_ folder: String) -> Bool {
        func has(_ name: String) -> Bool {
            var info = stat()
            return lstat((folder as NSString).appendingPathComponent(name), &info) == 0
        }
        return has("HEAD") && (has("commondir") || (has("objects") && has("refs")))
    }

    /// Whether `directory` is complete enough for git to use it as a repository's folder.
    static func isGitDirectory(_ directory: String) -> Bool {
        let files = FileManager.default
        let directory = directory as NSString
        var common = directory as String
        let commonFile = directory.appendingPathComponent("commondir")
        if files.fileExists(atPath: commonFile) {
            guard let path = pointer(in: commonFile, after: "") else { return false }
            common = path.hasPrefix("/") ? path : directory.appendingPathComponent(path)
        }
        for part in ["objects", "refs"] {
            var isFolder: ObjCBool = false
            let path = (common as NSString).appendingPathComponent(part)
            guard files.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue,
                  files.isExecutableFile(atPath: path) else { return false }
        }
        let head = directory.appendingPathComponent("HEAD")
        // The old form, a link to the branch's file.
        if let target = try? files.destinationOfSymbolicLink(atPath: head) { return target.hasPrefix("refs/") }
        guard let text = files.contents(atPath: head) else { return false }
        if text.starts(with: Data("ref: refs/".utf8)) { return true }
        let hash = text.prefix { $0 != 0x0A && $0 != 0x0D }
        return (hash.count == 40 || hash.count == 64) && hash.allSatisfy { Character(UnicodeScalar($0)).isHexDigit }
    }

    /// With symlinks resolved the way the kernel does (`/tmp` to `/private/tmp`,
    /// which `resolvingSymlinksInPath` undoes).
    static func canonicalPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

/// Something git stopped in the middle of so that conflicts can be settled: it
/// goes on once they are, or is called off.
nonisolated struct GitPendingOperation: Sendable, Equatable {
    enum Kind: Sendable {
        case merge, rebase, cherryPick, revert

        /// The git command that continues or aborts it.
        var command: String {
            switch self {
            case .merge: "merge"
            case .rebase: "rebase"
            case .cherryPick: "cherry-pick"
            case .revert: "revert"
            }
        }
    }

    var kind: Kind
    /// For a rebase: the branch being rebased (HEAD is detached meanwhile), and
    /// which of its commits is being applied, out of how many.
    var branch: String?
    var step: Int?
    var stepCount: Int?

    /// Reads what git leaves in its directory while one is under way.
    static func find(in gitDirectory: String) -> GitPendingOperation? {
        let files = FileManager.default
        func path(_ name: String) -> String { (gitDirectory as NSString).appendingPathComponent(name) }
        func text(_ name: String) -> String? {
            (try? String(contentsOfFile: path(name), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // A rebase first: it applies commits as cherry-picks, and leaves their
        // mark too. Its two ways of working keep their notes in different places.
        for (folder, step, count) in [("rebase-merge", "msgnum", "end"), ("rebase-apply", "next", "last")]
        where files.fileExists(atPath: path(folder)) {
            // `git am` keeps the patches it is applying in "rebase-apply" as well,
            // marked "applying". That is no rebase: `rebase --continue` and
            // `--abort` would find nothing to go on with or call off.
            if folder == "rebase-apply", files.fileExists(atPath: path(folder + "/applying")) { continue }
            var branch = text(folder + "/head-name")
            if let name = branch, name.hasPrefix("refs/heads/") { branch = String(name.dropFirst("refs/heads/".count)) }
            return GitPendingOperation(
                kind: .rebase, branch: branch,
                step: text(folder + "/" + step).flatMap(Int.init), stepCount: text(folder + "/" + count).flatMap(Int.init)
            )
        }
        if files.fileExists(atPath: path("MERGE_HEAD")) { return GitPendingOperation(kind: .merge) }
        if files.fileExists(atPath: path("CHERRY_PICK_HEAD")) { return GitPendingOperation(kind: .cherryPick) }
        if files.fileExists(atPath: path("REVERT_HEAD")) { return GitPendingOperation(kind: .revert) }
        return nil
    }
}

/// A file git reports as changed: in the index, staged for the next commit, or
/// in the working tree. A file with both kinds of change is listed once for each.
nonisolated struct GitChange: Sendable, Equatable, Identifiable {
    /// Path from the project root.
    let path: String
    let status: GitFileStatus
    let isStaged: Bool

    var id: String { (isStaged ? "staged:" : "changed:") + path }
}

/// What HEAD points to and how it stands against the branch it pushes to.
nonisolated struct GitBranch: Sendable, Equatable {
    /// `nil` when HEAD is detached.
    var name: String?
    /// False in a new repository, before its first commit.
    var hasCommits = true
    /// The commit HEAD is at.
    var head: String?
    /// The branch this one pushes to and pulls from ("origin/main"), if it has one.
    var upstream: String?
    /// Commits here that the upstream lacks, and the other way round; `nil`
    /// without an upstream, or when the upstream isn't there any more.
    var ahead: Int?
    var behind: Int?
    /// Without an upstream, the remote to fetch from and to publish the branch
    /// to: "origin", or the first remote there is.
    var remote: String?

    /// Whether there is something to push and somewhere to push it.
    var canPush: Bool {
        guard name != nil, hasCommits else { return false }
        if upstream != nil { return ahead.map { $0 > 0 } ?? true }
        return remote != nil
    }

    /// Whether there is a remote to ask for new commits.
    var canFetch: Bool { upstream != nil || remote != nil }

    /// Whether the branch has an upstream to take new commits from. How many
    /// there are is only known after a fetch, so not whether there are any.
    var canPull: Bool { name != nil && upstream != nil }
}

/// Reads what `git status` reports for a project folder.
nonisolated enum GitStatus {
    struct Snapshot: Sendable, Equatable {
        /// Changed files by project-relative path. A submodule or a nested
        /// repository is listed as a whole, under its folder's path.
        var files: [String: GitFileStatus] = [:]
        /// Every folder above a changed file, with the status that stands for them.
        var folders: [String: GitFileStatus] = [:]
        /// Where renamed files were in the last commit, by the path they have now.
        var renamedFrom: [String: String] = [:]
        /// The changes staged for the next commit and those that aren't, each in
        /// path order, as the Changes list shows them.
        var staged: [GitChange] = []
        var unstaged: [GitChange] = []
        /// Staged files in the repository but outside the project folder, which a
        /// commit takes along.
        var stagedElsewhere = 0
        var branch = GitBranch()
        /// The repository's branches, most recently committed to first, and the
        /// remotes' branches ("origin/main") that have no local branch of their name.
        var localBranches: [String] = []
        var remoteBranches: [String] = []
        /// Changes put aside with `git stash`, newest first.
        var stashes: [GitStash] = []
        /// A merge or rebase that stopped for conflicts and hasn't been finished.
        var pending: GitPendingOperation?
        /// While one is paused, the files with conflicts in the repository but outside the project folder, which it
        /// waits on too. Only counted: no list here shows them (#135).
        var conflictsElsewhere = 0

        /// Files with conflicts still to settle in the project folder.
        var conflictCount: Int { unstaged.count { $0.status == .conflicted } }
        /// Every file with conflicts that a commit, or going on with a paused merge or rebase, waits on.
        var allConflicts: Int { conflictCount + conflictsElsewhere }
    }

    /// What one run of `git status` says.
    struct Report {
        /// Each changed file's status against the last commit, whether staged or not.
        var files: [String: GitFileStatus] = [:]
        var renamedFrom: [String: String] = [:]
        var staged: [String: GitFileStatus] = [:]
        var unstaged: [String: GitFileStatus] = [:]
        var stagedElsewhere = 0
        var branch = GitBranch()
        var stashCount = 0
    }

    /// `nil` when the folder isn't in a repository or git isn't installed.
    static func load(root: URL) -> Snapshot? {
        guard let repository = GitRepository.locate(containing: root) else { return nil }
        // Without optional locks, `status` leaves the index alone: rewriting it
        // would look like a change to the repository and start the next refresh.
        // Every untracked file is listed, not just its folder, so each has a path
        // to match its row in the tree. Only the project folder is looked at: in a
        // folder of a larger repository (a home folder kept in git, a monorepo),
        // the rest can be very many files.
        guard let output = Git.run([
            "--no-optional-locks", "-C", root.path(percentEncoded: false),
            "status", "--porcelain=v2", "--branch", "--show-stash", "-z", "--untracked-files=all", "--", ".",
        ]) else { return nil }
        var report = parse(output, prefix: repository.prefix)
        // What is staged elsewhere in the repository, which a commit takes along,
        // is in the index: no files need looking at to count it.
        if !repository.prefix.isEmpty, let staged = Git.run([
            "--no-optional-locks", "-C", root.path(percentEncoded: false), "diff", "--cached", "--name-only", "-z",
        ]) {
            report.stagedElsewhere = staged.split(separator: 0).count {
                !String(decoding: $0, as: UTF8.self).hasPrefix(repository.prefix)
            }
        }
        if report.branch.upstream == nil,
           let remotes = Git.run(["-C", root.path(percentEncoded: false), "remote"]) {
            let names = String(decoding: remotes, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init)
            report.branch.remote = names.contains("origin") ? "origin" : names.first
        }
        var snapshot = snapshot(of: report)
        (snapshot.localBranches, snapshot.remoteBranches) = branches(root: root)
        // Listed only when status says there are any, which is seldom.
        if report.stashCount > 0 { snapshot.stashes = GitHistory.stashes(root: root) }
        snapshot.pending = GitPendingOperation.find(in: repository.gitDirectory)
        // A paused merge or rebase waits on every conflict in the repository, also those outside the project folder,
        // which status above did not look at. The index lists them; the names are only counted. Through Git.run, like
        // every read here: the trust gate first (a diff refreshes the index, which can start an fsmonitor), then the
        // same config overrides. `--no-relative`: a repository's `diff.relative` would leave out what is outside.
        if !repository.prefix.isEmpty, snapshot.pending != nil, let unmerged = Git.run([
            "--no-optional-locks", "-C", root.path(percentEncoded: false),
            "diff", "--no-relative", "--name-only", "--diff-filter=U", "-z",
        ]) {
            // With its slash, so that a folder "sub" does not take in "sub2/x".
            let folder = repository.prefix.hasSuffix("/") ? repository.prefix : repository.prefix + "/"
            snapshot.conflictsElsewhere = Set(unmerged.split(separator: 0)).count { !String(decoding: $0, as: UTF8.self).hasPrefix(folder) }
        }
        return snapshot
    }

    private static func branches(root: URL) -> (local: [String], remote: [String]) {
        guard let output = Git.run([
            "-C", root.path(percentEncoded: false),
            "for-each-ref", "--sort=-committerdate", "--format=%(refname)", "refs/heads", "refs/remotes",
        ]) else { return ([], []) }
        var local: [String] = []
        var remote: [String] = []
        for line in String(decoding: output, as: UTF8.self).split(whereSeparator: \.isNewline) {
            if line.hasPrefix("refs/heads/") {
                local.append(String(line.dropFirst("refs/heads/".count)))
            } else if line.hasPrefix("refs/remotes/"), !line.hasSuffix("/HEAD") {
                remote.append(String(line.dropFirst("refs/remotes/".count)))
            }
        }
        // "origin/topic" is how to get a "topic" there isn't one of yet. A remote's
        // name is taken to be the part before the first slash.
        let known = Set(local)
        remote.removeAll { name in
            name.firstIndex(of: "/").map { known.contains(String(name[name.index(after: $0)...])) } ?? false
        }
        return (local, remote)
    }

    /// Reads porcelain v2 output with NUL separators. Paths are relative to the
    /// working tree's root; only those under `prefix` are kept, with it removed.
    static func parse(_ output: Data, prefix: String) -> Report {
        var report = Report()
        var records = output.split(separator: 0).makeIterator()
        while let record = records.next() {
            let line = String(decoding: record, as: UTF8.self)
            let status: GitFileStatus
            // The change in the index and the one in the working tree, where
            // there is one.
            var staged: GitFileStatus?
            var unstaged: GitFileStatus?
            let path: Substring
            var original: String?
            switch line.first {
            case "#":
                // "# stash 2", among the lines about the branch.
                if line.hasPrefix("# stash ") {
                    report.stashCount = Int(line.dropFirst("# stash ".count)) ?? 0
                } else {
                    readHeader(line, into: &report.branch)
                }
                continue
            case "1":
                // 1 XY sub mH mI mW hH hI path
                let fields = line.split(separator: " ", maxSplits: 8)
                guard fields.count == 9 else { continue }
                status = Self.status(index: fields[1].first, workTree: fields[1].last)
                staged = Self.change(fields[1].first)
                unstaged = Self.change(fields[1].last)
                path = fields[8]
            case "2":
                // 2 XY sub mH mI mW hH hI Xscore path, then the old path as a record
                // of its own.
                let fields = line.split(separator: " ", maxSplits: 9)
                original = records.next().map { String(decoding: $0, as: UTF8.self) }
                guard fields.count == 10 else { continue }
                status = fields[1].last == "D" ? .deleted : .renamed
                staged = Self.change(fields[1].first)
                unstaged = Self.change(fields[1].last)
                path = fields[9]
            case "u":
                // u XY sub m1 m2 m3 mW h1 h2 h3 path
                let fields = line.split(separator: " ", maxSplits: 10)
                guard fields.count == 11 else { continue }
                status = .conflicted
                unstaged = .conflicted
                path = fields[10]
            case "?":
                status = .untracked
                unstaged = .untracked
                path = line.dropFirst(2)
            default:
                continue
            }
            guard path.hasPrefix(prefix) else { continue }
            // A nested repository is listed as a folder, with a trailing slash.
            let relative = String(path.dropFirst(prefix.count)).trimmingTrailingSlash
            guard !relative.isEmpty else { continue }
            report.files[relative] = status
            report.staged[relative] = staged
            report.unstaged[relative] = unstaged
            if let original, original.hasPrefix(prefix) {
                report.renamedFrom[relative] = String(original.dropFirst(prefix.count))
            }
        }
        return report
    }

    /// The "# branch.…" lines that come before the files.
    private static func readHeader(_ line: String, into branch: inout GitBranch) {
        let fields = line.split(separator: " ")
        guard fields.count >= 3 else { return }
        switch fields[1] {
        case "branch.oid":
            branch.hasCommits = fields[2] != "(initial)"
            branch.head = branch.hasCommits ? String(fields[2]) : nil
        case "branch.head":
            branch.name = fields[2] == "(detached)" ? nil : String(fields[2])
        case "branch.upstream":
            branch.upstream = String(fields[2])
        case "branch.ab":
            // +<ahead> -<behind>
            guard fields.count == 4 else { return }
            branch.ahead = Int(fields[2].dropFirst())
            branch.behind = Int(fields[3].dropFirst())
        default:
            break
        }
    }

    /// One side of XY as a change of its own; "." is no change.
    private static func change(_ code: Character?) -> GitFileStatus? {
        switch code {
        case ".", nil: nil
        case "A": .added
        case "D": .deleted
        case "R", "C": .renamed
        default: .modified
        }
    }

    /// X is the change staged in the index and Y the change in the working tree,
    /// each "." when there is none.
    private static func status(index: Character?, workTree: Character?) -> GitFileStatus {
        if index == "D" || workTree == "D" { return .deleted }
        // "A" in the working tree is a file added with `git add --intent-to-add`:
        // nothing of it is staged, and the last commit doesn't have it either.
        if index == "A" || workTree == "A" { return .added }
        if index == "R" || index == "C" { return .renamed }
        return .modified
    }

    private static func snapshot(of report: Report) -> Snapshot {
        var folders: [String: GitFileStatus] = [:]
        for (path, file) in report.files {
            // A folder that lost a file has changed; it isn't itself deleted.
            let status = file == .deleted ? .modified : file
            var folder = path[...]
            while let slash = folder.lastIndex(of: "/") {
                folder = folder[..<slash]
                let key = String(folder)
                if let known = folders[key], known.weight >= status.weight { break }
                folders[key] = status
            }
        }
        func changes(_ files: [String: GitFileStatus], isStaged: Bool) -> [GitChange] {
            files
                .map { GitChange(path: $0.key, status: $0.value, isStaged: isStaged) }
                .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        }
        return Snapshot(
            files: report.files, folders: folders, renamedFrom: report.renamedFrom,
            staged: changes(report.staged, isStaged: true), unstaged: changes(report.unstaged, isStaged: false),
            stagedElsewhere: report.stagedElsewhere, branch: report.branch
        )
    }
}

/// A process as it was when it was recorded: its pid and the time it started. A pid alone can name another process
/// by the time it is used; the pair cannot, so a signal goes only to the process that was recorded.
nonisolated struct ProcessIdentity: Sendable, Hashable {
    let pid: pid_t
    /// Microseconds since the epoch, from the kernel's record of when the process started.
    let startTime: UInt64

    /// The process `pid` names now, or nil if there is none.
    static func of(_ pid: pid_t) -> ProcessIdentity? { lookUp(pid)?.identity }

    /// What the kernel says of `pid` now: the process, its parent and its process group.
    private static func lookUp(_ pid: pid_t) -> (identity: ProcessIdentity, parent: pid_t, group: pid_t)? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        let identity = ProcessIdentity(pid: pid, startTime: info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec)
        return (identity, pid_t(bitPattern: info.pbi_ppid), pid_t(bitPattern: info.pbi_pgid))
    }

    /// Whether the process that was recorded is the one running under that pid.
    func isCurrent() -> Bool { Self.of(pid) == self }

    /// The process group the recorded process is in now, or nil when it is gone.
    func currentGroup() -> pid_t? {
        guard let now = Self.lookUp(pid), now.identity == self else { return nil }
        return now.group
    }

    /// The children of `roots`, their children and so on, each recorded with its start time when it is found. A
    /// process is walked from only while it is still the one recorded, checked before and after its children are
    /// listed, so a pid given to another process since leads nowhere; a child counts only if the kernel names that
    /// process as its parent.
    static func descendants(of roots: [ProcessIdentity]) -> [ProcessIdentity] {
        var seen = Set(roots)
        var found: [ProcessIdentity] = []
        var queue = roots
        while let parent = queue.popLast() {
            guard parent.isCurrent() else { continue }
            let children = childPids(of: parent.pid)
            guard parent.isCurrent() else { continue }
            for child in children {
                guard let now = lookUp(child), now.parent == parent.pid, seen.insert(now.identity).inserted else { continue }
                found.append(now.identity)
                queue.append(now.identity)
            }
        }
        return found
    }

    /// The pids the kernel lists as `parent`'s children now, however many. Asked with no buffer,
    /// `proc_listchildpids` gives only a size hint, and the unit of the hint and of its result (bytes or pids) has
    /// changed across macOS versions: the buffer is made larger than the hint, and larger again while the result fills
    /// it in either unit.
    private static func childPids(of parent: pid_t) -> [pid_t] {
        var capacity = max(Int(proc_listchildpids(parent, nil, 0)), 0) + 64
        while true {
            var pids = [pid_t](repeating: 0, count: capacity)
            let result = Int(proc_listchildpids(parent, &pids, Int32(capacity * MemoryLayout<pid_t>.size)))
            guard result > 0 else { return [] }
            // Short of the capacity counted in pids, the list is whole in either unit.
            if result < capacity || capacity >= 1 << 20 { return pids.prefix(min(result, capacity)).filter { $0 > 0 } }
            capacity *= 2
        }
    }
}

/// Lets whoever started git commands stop them: the one running is ended with the hooks and programs it started,
/// and none after it starts. It reaches the commands through the task they run in.
nonisolated final class GitCancellation: @unchecked Sendable {
    @TaskLocal static var current: GitCancellation?

    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let running = process
        lock.unlock()
        if let running, running.isRunning { Self.terminateTree(of: running) }
    }

    /// How long a process gets to end on SIGTERM before it is killed.
    nonisolated static let killDelay: TimeInterval = 5

    /// Stops git and everything it started: SIGTERM to git, then to each descendant, all recorded first (git's
    /// SIGTERM handling alone leaves a hook running, and a one-level kill misses a grandchild). `killDelay` seconds
    /// later the tree is walked again from each recorded process that is still the same one, for what it started
    /// meanwhile, and all of them get SIGKILL. Each signal goes to a process only after its pid and start time are
    /// checked again. Process makes git the leader of a process group of its own, and what git starts stays in it
    /// unless it leaves: the group gets each signal too, which reaches a process orphaned before a walk. A hook that
    /// calls `setsid` or leaves the group, and was orphaned, escapes; so does a pinentry that gpg-agent started.
    static func terminateTree(of process: Process) {
        let pid = process.processIdentifier
        guard let root = ProcessIdentity.of(pid) else { return }
        let tree = [root] + ProcessIdentity.descendants(of: [root])
        // Only a group git leads: were git in Based's own, signalling it would stop Based.
        let group = root.currentGroup() == root.pid ? root.pid : nil
        send(SIGTERM, to: tree, group: group)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + killDelay) {
            // A walk leaves out the processes it starts from, so this adds only what the first one did not record.
            send(SIGKILL, to: tree + ProcessIdentity.descendants(of: tree), group: group)
        }
    }

    /// Sends `number` to each of `processes` that is still the one recorded, and to `group` while one of them is
    /// still in it: a group's number is not given to another while it has a member, so it is still git's. Never
    /// group 1 or below: `kill(-1)` signals every process the user has.
    private static func send(_ number: Int32, to processes: [ProcessIdentity], group: pid_t?) {
        if let group, group > 1, processes.contains(where: { $0.currentGroup() == group }) { kill(-group, number) }
        for identity in processes where identity.isCurrent() { kill(identity.pid, number) }
    }

    /// Takes note of a command that has started; ends it if this was cancelled
    /// just before.
    fileprivate func started(_ process: Process) {
        lock.lock()
        self.process = process
        let stop = cancelled
        lock.unlock()
        if stop, process.isRunning { Self.terminateTree(of: process) }
    }

    fileprivate func finished() {
        lock.lock()
        process = nil
        lock.unlock()
    }
}

/// What a command has written so far, gathered as it comes.
private nonisolated final class GitOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        lock.lock()
        data.append(chunk)
        lock.unlock()
    }

    var value: Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}

/// Runs the git command line tool.
nonisolated enum Git {
    /// `/usr/bin/git` is a stub that puts up the system's "install the command
    /// line developer tools" dialog on a Mac without them, so it's only run where
    /// they're installed; failing that, a Homebrew git.
    private static let executable: String? = {
        if run("/usr/bin/xcode-select", ["-p"]) != nil { return "/usr/bin/git" }
        return ["/opt/homebrew/bin/git", "/usr/local/bin/git"].first {
            FileManager.default.isExecutableFile(atPath: $0)
        }
    }()

    /// Put before every command. A folder's own `.git/config` is not trusted to run programs: Based runs git in any
    /// folder it opens, including one another process asked it to open, and `core.fsmonitor` would run a command on
    /// the first `status`; the `ext::` transport runs one on a fetch.
    static let hardening = [
        "-c", "core.fsmonitor=false", "-c", "protocol.ext.allow=never",
        // A submodule's own config is gated too (`configFiles`); not going into submodules is a second layer.
        "-c", "submodule.recurse=false", "-c", "fetch.recurseSubmodules=false",
        // Only the repository `locate` finds.
        "-c", "safe.bareRepository=explicit",
    ]

    /// Hooks off, for what Based runs on its own (reads, the quiet fetch): a fetch runs `reference-transaction`, and
    /// nobody asked for that. Commands the user runs (Commit, Push…) keep the repository's hooks, as in a terminal.
    static let noHooks = ["-c", "core.hooksPath=/dev/null"]

    /// git's output, or `nil` if there's no git to run, the folder after `-C` is one Based doesn't run git in
    /// (`untrustedReason`), or it ended with a status outside `success` (`diff` ends with 1 when it found differences).
    static func run(_ arguments: [String], success: ClosedRange<Int32> = 0...0) -> Data? {
        if let index = arguments.firstIndex(of: "-C"), index + 1 < arguments.count,
           untrustedReason(for: URL(filePath: arguments[index + 1])) != nil { return nil }
        return executable.flatMap { run($0, hardening + noHooks + arguments, success: success) }
    }

    // MARK: Folders whose git config runs programs

    /// Why Based runs no git in `folder`, or nil when it may: the repository's own config sets something git would
    /// run as a program (a clean filter re-hashing a file on `status`, a hooks folder, an include that could add one).
    /// `-c` can't switch all of those off, so such a folder gets no git at all. Read without running
    /// anything: `git config --file` follows no includes. The user's own (global, system) config is theirs and is
    /// not looked at.
    static func untrustedReason(for folder: URL) -> String? {
        let repository: GitRepository
        switch GitRepository.place(of: folder) {
        case .none: return nil
        case .unusable(let reason): return reason
        case .repository(let found): repository = found
        }
        guard GitRepository.isGitDirectory(repository.gitDirectory) else {
            return "\(repository.gitDirectory) is not a complete git folder"
        }
        let (files, problem) = configFiles(of: repository, folder: folder)
        if let problem { return problem }
        let stamp = files.map { (try? FileManager.default.attributesOfItem(atPath: $0)[.modificationDate] as? Date) ?? .distantPast }
        trustLock.lock()
        defer { trustLock.unlock() }
        if let known = trustCache[repository.gitDirectory], known.stamp == stamp { return known.reason }
        var reason: String?
        for file in files where FileManager.default.fileExists(atPath: file) {
            guard let executable,
                  let data = run(executable, hardening + ["config", "--file", file, "--null", "--list"]) else {
                reason = "\(file) can’t be read"
                break
            }
            for entry in data.split(separator: 0) {
                let text = String(decoding: entry, as: UTF8.self)
                let key = String(text.prefix { $0 != "\n" })
                let value = text.contains("\n") ? String(text.drop { $0 != "\n" }.dropFirst()) : ""
                if runsProgram(key: key, value: value) {
                    reason = "\(key) in \(file) can run a program"
                    break
                }
            }
            if reason != nil { break }
        }
        trustCache[repository.gitDirectory] = (stamp, reason)
        return reason
    }

    /// Where a new shell starts: in `folder`, or in `home` when the gate refuses it. A prompt that shows git status
    /// (starship, powerlevel10k) runs git as the shell starts.
    static func shellFolder(for folder: URL, home: URL) -> URL {
        untrustedReason(for: folder) == nil ? folder : home
    }

    private static let trustLock = NSLock()
    nonisolated(unsafe) private static var trustCache: [String: (stamp: [Date], reason: String?)] = [:]

    /// The repository's own config files: its git folder's, the shared one of a linked worktree (`commondir`), the
    /// per-worktree one, and every submodule's, since status and diff go into submodules: the ones git keeps under
    /// `modules/` and, for a submodule cloned in place, its own `.git`.
    private static func configFiles(of repository: GitRepository, folder: URL) -> (files: [String], problem: String?) {
        let files = FileManager.default
        let directory = repository.gitDirectory as NSString
        var configs = [directory.appendingPathComponent("config"), directory.appendingPathComponent("config.worktree")]
        var gitDirectories = [repository.gitDirectory]
        var shared = repository.gitDirectory
        if let common = GitRepository.pointer(in: directory.appendingPathComponent("commondir"), after: "") {
            let path = common.hasPrefix("/") ? common : directory.appendingPathComponent(common)
            configs.append((path as NSString).appendingPathComponent("config"))
            gitDirectories.append(path)
            shared = path
        }
        for gitDirectory in gitDirectories {
            configs += moduleConfigs(in: (gitDirectory as NSString).appendingPathComponent("modules"))
        }
        // The working tree's top: the folder without its path inside the tree.
        var top = GitRepository.canonicalPath(folder.path(percentEncoded: false)).trimmingTrailingSlash
        for _ in repository.prefix.split(separator: "/") { top = (top as NSString).deletingLastPathComponent }
        if let problem = disagreement(at: top, of: repository.gitDirectory, shared: shared) { return (configs, problem) }
        let allowed = gitDirectories.map { GitRepository.canonicalPath(($0 as NSString).appendingPathComponent("modules")) }
        if let problem = submodules(in: top, of: repository.gitDirectory, allowed: allowed, depth: 0, configs: &configs) {
            return (configs, problem)
        }
        return (configs, nil)
    }

    /// What git takes for the working tree at `top`, when it is not what the gate looks at: `gitDirectory` as its git
    /// folder, `shared` as the one it shares (itself, but for a linked worktree), and `top` as the working tree
    /// (`core.worktree`). git is asked, as many things can move them; it reads no index for this and runs no hook. Folders
    /// are compared as files, not by the way they are spelled. An answer is kept until one of the files that decide it
    /// changes; no answer (git was cancelled, or refuses the folder's owner) is not kept.
    private static func disagreement(at top: String, of gitDirectory: String, shared: String) -> String? {
        let key = top + "\0" + gitDirectory + "\0" + shared
        let stamp = [
            top + "/.git", gitDirectory + "/commondir", gitDirectory + "/config", gitDirectory + "/config.worktree",
            shared + "/config",
        ].map(FileStamp.init(path:))
        if let known = trustLock.withLock({ placeCache[key] }), known.stamp == stamp { return known.problem }
        var status: Int32 = -1
        // The last line is missing, with status 128, for a repository without a working tree.
        guard let executable, let data = run(
            executable,
            hardening + noHooks + ["-C", top, "rev-parse", "--path-format=absolute", "--is-bare-repository", "--git-dir",
                                   "--git-common-dir", "--show-toplevel"],
            success: 0...128, status: &status
        ), status == 0 || status == 128 else { return "git can’t read the repository at \(top)" }
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.count >= 4 else { return "git can’t read the repository at \(top)" }
        var problem: String?
        if !isSameFolder(lines[1], gitDirectory) || !isSameFolder(lines[2], shared) {
            problem = "git uses another git folder at \(top) than the one there"
        } else if lines[0] != "true", !isSameFolder(lines[3], top) {
            problem = "core.worktree for \(top) names another folder"
        }
        trustLock.withLock { placeCache[key] = (stamp, problem) }
        return problem
    }

    private static func isSameFolder(_ one: String, _ other: String) -> Bool {
        var first = stat(), second = stat()
        return stat(one, &first) == 0 && stat(other, &second) == 0 && first.st_dev == second.st_dev && first.st_ino == second.st_ino
    }

    nonisolated(unsafe) private static var placeCache: [String: (stamp: [FileStamp], problem: String?)] = [:]

    /// The config files of the submodules git keeps under `modules`.
    private static func moduleConfigs(in modules: String) -> [String] {
        guard let walk = FileManager.default.enumerator(atPath: modules) else { return [] }
        var configs: [String] = []
        while let path = walk.nextObject() as? String {
            if ["config", "config.worktree"].contains((path as NSString).lastPathComponent) {
                configs.append((modules as NSString).appendingPathComponent(path))
            }
        }
        return configs
    }

    /// Every submodule of the working tree at `top`, whose git folder is `gitDirectory`, and theirs in turn: a submodule
    /// cloned in place adds its own config (and its `modules/`); one whose `.git` file points anywhere but a `modules/`
    /// folder the gate reads, or whose path leaves the working tree, is a problem, as its config would be read by git
    /// and not by the gate. Both the index and `.gitmodules` say where submodules are.
    private static func submodules(
        in top: String, of gitDirectory: String, allowed: [String], depth: Int, configs: inout [String]
    ) -> String? {
        let files = FileManager.default
        guard let linked = gitlinks(in: top, of: gitDirectory) else { return "the index of \(top) can’t be read" }
        var paths = linked
        let gitmodules = (top as NSString).appendingPathComponent(".gitmodules")
        if files.fileExists(atPath: gitmodules) {
            guard let executable,
                  let data = run(executable, hardening + ["config", "--file", gitmodules, "--null", "--list"]) else {
                return "\(gitmodules) can’t be read"
            }
            for entry in data.split(separator: 0) {
                let text = String(decoding: entry, as: UTF8.self)
                let key = String(text.prefix { $0 != "\n" }).lowercased()
                guard key.hasPrefix("submodule."), key.hasSuffix(".path"), text.contains("\n") else { continue }
                paths.append(String(text.drop { $0 != "\n" }.dropFirst()))
            }
        }
        guard paths.isEmpty || depth < 8 else { return "submodules nest deeper than Based reads" }
        let inside = top + "/"
        var seen = Set<String>()
        for value in paths where seen.insert(value).inserted {
            // A path that isn't there can't be resolved, so `..` would stay in it and pass the check below.
            guard !value.hasPrefix("/"), !value.split(separator: "/").contains("..") else {
                return "the submodule path “\(value)” leaves the working tree"
            }
            let path = GitRepository.canonicalPath((top as NSString).appendingPathComponent(value))
            guard path.hasPrefix(inside) else { return "the submodule path “\(value)” leaves the working tree" }
            let dotGit = (path as NSString).appendingPathComponent(".git")
            var isDirectory: ObjCBool = false
            guard files.fileExists(atPath: dotGit, isDirectory: &isDirectory) else { continue }  // not checked out
            var nestedAllowed = allowed
            var directory = dotGit
            if isDirectory.boolValue {
                let modules = (dotGit as NSString).appendingPathComponent("modules")
                configs += ["config", "config.worktree"].map { (dotGit as NSString).appendingPathComponent($0) }
                configs += moduleConfigs(in: modules)
                nestedAllowed.append(GitRepository.canonicalPath(modules))
            } else {
                guard let linked = GitRepository.linkedGitDirectory(in: dotGit, of: path) else {
                    return "\(dotGit) doesn’t name its git folder"
                }
                directory = GitRepository.canonicalPath(linked)
                guard allowed.contains(where: { directory.hasPrefix($0 + "/") }) else {
                    return "the submodule at “\(value)” keeps its git folder outside the repository (\(directory))"
                }
            }
            guard !files.fileExists(atPath: (directory as NSString).appendingPathComponent("commondir")) else {
                return "the submodule at “\(value)” shares another git folder (commondir)"
            }
            if let problem = disagreement(at: path, of: directory, shared: directory) { return problem }
            if let problem = submodules(in: path, of: directory, allowed: nestedAllowed, depth: depth + 1, configs: &configs) {
                return problem
            }
        }
        return nil
    }

    /// The submodules the index of the working tree at `top` holds, by path; `nil` when it can't be told. Kept until the
    /// index changes: the gate is asked before every command.
    private static func gitlinks(in top: String, of gitDirectory: String) -> [String]? {
        let index = (gitDirectory as NSString).appendingPathComponent("index")
        let stamp = FileStamp(path: index)
        if stamp.number == nil { return FileManager.default.fileExists(atPath: index) ? nil : [] }  // nothing added yet
        if let known = trustLock.withLock({ gitlinkCache[index] }), known.stamp == stamp { return known.paths }
        guard let executable, let data = run(
            executable, hardening + noHooks + ["--no-optional-locks", "-C", top, "ls-files", "--stage", "-z"]
        ) else { return nil }
        var paths: [String] = []
        for entry in data.split(separator: 0) where entry.starts(with: Data("160000 ".utf8)) {
            guard let tab = entry.firstIndex(of: 0x09),
                  let path = String(data: Data(entry[entry.index(after: tab)...]), encoding: .utf8) else { return nil }
            paths.append(path)
        }
        trustLock.withLock { gitlinkCache[index] = (stamp, paths) }
        return paths
    }

    /// Tells a file that changed or was replaced; all `nil` for one that isn't there.
    private struct FileStamp: Equatable {
        let date: Date?
        let size: Int?
        let number: Int?

        init(path: String) {
            let attributes = try? FileManager.default.attributesOfItem(atPath: path)
            date = attributes?[.modificationDate] as? Date
            size = attributes?[.size] as? Int
            number = attributes?[.systemFileNumber] as? Int
        }
    }

    nonisolated(unsafe) private static var gitlinkCache: [String: (stamp: FileStamp, paths: [String])] = [:]

    /// Config sections only `git difftool` and `git mergetool` read.
    static let toolOnlySections: Set<String> = ["difftool", "mergetool"]

    /// A config key git runs as a program, or that could pull in one. Keys come lowercased from `git config --list`,
    /// except for a subsection (`filter.<Name>.clean`).
    static func runsProgram(key: String, value: String) -> Bool {
        let parts = key.lowercased().split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, let section = parts.first, let variable = parts.last else { return false }
        // `difftool.<tool>.*` and `mergetool.<tool>.*` (Tower writes them) are read only by `git difftool` and
        // `git mergetool`, which Based never runs; the trust suite fails if it ever does (#121, security f337176).
        if parts.count == 3, toolOnlySections.contains(section) { return false }
        // `*.command`, `core.alternateRefsCommand`, and every other `*.cmd`.
        if variable.hasSuffix("command") || variable == "cmd" { return true }
        let hasSubsection = parts.count >= 3
        // Not a name git gives a remote.
        if section == "remote", hasSubsection, parts[1].hasPrefix("-") { return true }
        switch (section, variable) {
        case ("core", "fsmonitor"):
            // true is git's own daemon, which runs no program of the repository's.
            return !["true", "false", "yes", "no", "on", "off", "1", "0", ""].contains(value.lowercased())
        case ("core", "hookspath"), ("core", "sshcommand"), ("core", "pager"), ("core", "askpass"), ("core", "gitproxy"),
             ("core", "editor"), ("sequence", "editor"), ("diff", "external"), ("uploadpack", "packobjectshook"),
             ("include", "path"), ("includeif", "path"), ("credential", "helper"), ("gpg", "program"),
             ("remote", "uploadpack"), ("remote", "receivepack"), ("remote", "vcs"), ("gc", "recentobjectshook"):
            return true
        case ("filter", "clean"), ("filter", "smudge"), ("filter", "process"):
            // Git LFS's own filter, as `git lfs install --local` writes it, runs Git LFS from PATH, not a program the
            // repository names.
            let lfs = ["git-lfs clean -- %f", "git-lfs smudge -- %f", "git-lfs filter-process"]
            return !(parts.count == 3 && parts[1] == "lfs" && lfs.contains(value))
        case ("diff", "textconv"), ("merge", "driver"):
            return hasSubsection
        case ("pager", _), ("alias", _):
            // `pager.<command>` is a program; an alias starting with "!" is a shell command.
            return section == "pager" || value.hasPrefix("!")
        default:
            return false
        }
    }

    /// How a command that changes the repository went.
    struct Outcome: Sendable {
        let succeeded: Bool
        /// Everything git, and any hook it ran, had to say.
        let output: String
    }

    /// Runs a command for what it does, not what it prints, in `root`. Paths in
    /// `arguments` are taken as they are: a file may be named "*.txt".
    /// With `timeout`, git is stopped if it's still running after that many seconds.
    static func perform(_ arguments: [String], in root: URL, timeout: TimeInterval? = nil) -> Outcome {
        guard let executable else { return Outcome(succeeded: false, output: "git isn’t installed.") }
        if let reason = untrustedReason(for: root) {
            return Outcome(succeeded: false, output: "Based runs no git in this folder: \(reason).")
        }
        var status: Int32 = -1
        let data = run(
            executable, hardening + ["--literal-pathspecs", "-C", root.path(percentEncoded: false)] + arguments,
            success: 0...0, mergingErrors: true, status: &status, timeout: timeout
        )
        let output = String(decoding: data ?? Data(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return Outcome(succeeded: status == 0, output: output)
    }

    /// What git and the hooks it runs see. An app opened from the Finder has only
    /// the system's folders in PATH, so Homebrew's are added: that's where a hook's
    /// tools (git-lfs, node) tend to be. There is no terminal to answer a question
    /// in, so git doesn't ask for a password there; it fails instead.
    static let environment: [String: String] = {
        var environment = ProcessInfo.processInfo.environment
        // Based says where the repository is (`-C`). Started from a git hook or alias, it would inherit another one's.
        for name in ["DIR", "WORK_TREE", "COMMON_DIR", "INDEX_FILE", "OBJECT_DIRECTORY", "ALTERNATE_OBJECT_DIRECTORIES",
                     "PREFIX", "NAMESPACE", "CEILING_DIRECTORIES"] {
            environment["GIT_" + name] = nil
        }
        let path = (environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":").map(String.init)
        let added = ["/opt/homebrew/bin", "/usr/local/bin"].filter { !path.contains($0) }
        environment["PATH"] = (path + added).joined(separator: ":")
        environment["GIT_TERMINAL_PROMPT"] = "0"
        // Nor is there anywhere to show an editor: a pull that merges takes the
        // message git wrote for it.
        environment["GIT_MERGE_AUTOEDIT"] = "no"
        environment["GIT_EDITOR"] = "true"
        return environment
    }()

    /// Set around the commands of a commit or amend Based makes: git writes it into HEAD's reflog entry for that
    /// commit (`GIT_REFLOG_ACTION`) in place of "commit", so a commit made meanwhile in a terminal, which has none, is
    /// told apart (#138). Only into the environment of the git being started, and the hooks it runs.
    @TaskLocal static var reflogAction: String?

    /// The command's output, or `nil` if it couldn't start or failed. With
    /// `mergingErrors`, what it wrote as errors is part of the output, in order,
    /// and the output is returned however it ended.
    private static func run(
        _ executable: String, _ arguments: [String], success: ClosedRange<Int32> = 0...0,
        mergingErrors: Bool = false, status: UnsafeMutablePointer<Int32>? = nil, timeout: TimeInterval? = nil
    ) -> Data? {
        let process = Process()
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        process.environment = reflogAction.map { environment.merging(["GIT_REFLOG_ACTION": $0]) { $1 } } ?? environment
        let output = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = mergingErrors ? output : FileHandle.nullDevice
        let cancellation = GitCancellation.current
        guard cancellation?.isCancelled != true else { return nil }
        // Read as it comes: a long status fills the pipe, and git would block on
        // it forever.
        let collected = GitOutput()
        let reachedEnd = DispatchSemaphore(value: 0)
        let reading = output.fileHandleForReading
        reading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                reachedEnd.signal()
            } else {
                collected.append(chunk)
            }
        }
        do { try process.run() } catch {
            reading.readabilityHandler = nil
            return nil
        }
        cancellation?.started(process)
        defer { cancellation?.finished() }
        // For what nobody is waiting on: a connection that never answers shouldn't
        // keep git, and what waits for it, going without end.
        var deadline: DispatchWorkItem?
        if let timeout {
            let stop = DispatchWorkItem { if process.isRunning { GitCancellation.terminateTree(of: process) } }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: stop)
            deadline = stop
        }
        defer { deadline?.cancel() }
        process.waitUntilExit()
        // git is done when it has exited, not when the pipe closes: something it
        // started (a hook, a connection being torn down after a cancel) can hold
        // the pipe open long after. What's left in it comes at once.
        if reachedEnd.wait(timeout: .now() + 0.5) == .timedOut { reading.readabilityHandler = nil }
        let data = collected.value
        status?.pointee = process.terminationStatus
        return mergingErrors || success.contains(process.terminationStatus) ? data : nil
    }
}
