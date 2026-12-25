import Foundation

// What the Changes panel asks of git, and how a run is judged (Based #100): the operations, the state read before one
// starts, and `GitRunner.classify`, which decides from the repository, not from how git exited, whether a Cancelled
// or failed run took effect.

/// A commit's full hash (40 or 64 hex digits).
nonisolated struct CommitID: Sendable, Hashable {
    let hash: String
    init?(_ text: some StringProtocol) {
        let hash = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard hash.count == 40 || hash.count == 64, hash.allSatisfy(\.isHexDigit) else { return nil }
        self.hash = hash
    }

    var short: String { String(hash.prefix(7)) }
}

/// A tree's full hash.
nonisolated struct TreeID: Sendable, Hashable {
    let hash: String
    init?(_ text: some StringProtocol) {
        let hash = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard hash.count == 40 || hash.count == 64, hash.allSatisfy(\.isHexDigit) else { return nil }
        self.hash = hash
    }
}

/// What the repository was like just before a run: HEAD, its parent, the newest stash and the status.
nonisolated struct GitStart: Sendable {
    var head: CommitID?
    var headParent: CommitID?
    var stashTop: CommitID?
    var snapshot: GitStatus.Snapshot?
    /// The `GIT_REFLOG_ACTION` a commit or amend runs with ("based-<uuid>"), which git writes into the reflog entry
    /// of the commit it makes: nil for the other operations.
    var reflogAction: String?
}

/// What is read after a run that the snapshot does not hold.
nonisolated struct GitAfterFacts: Sendable {
    /// HEAD's first parent.
    var headParent: CommitID?
    /// The newest stash's first parent: the HEAD it was made on.
    var stashParent: CommitID?
    /// The index as a tree, read after a merge or pull stopped.
    var indexTree: TreeID?
    /// The branch a merge in progress is merging, read from MERGE_HEAD, for the words after a stopped Continue.
    var mergeHeadName: String?
    /// The newest entry of HEAD's reflog: the commit it moved HEAD to and its message ("based-<uuid>: one"). With no
    /// reflog for HEAD, or one git did not write to, the commit is not HEAD's.
    var reflogHead: CommitID?
    var reflogSubject: String?
    /// A pop got as far as dropping the stash.
    var reachedDropping = false
}

nonisolated enum OrphanCheck: Sendable, Equatable { case count(Int), unknown(String), untrusted(String) }
nonisolated enum PushedCheck: Sendable, Equatable { case onRemote(String), notOnRemote, unknown(String) }

nonisolated enum GitRunResult: Sendable, Equatable {
    /// Also a Cancel that came after the effect landed.
    case succeeded(output: String)
    case failed(output: String)
    /// HEAD was not where the run needed it, or moved during it.
    case headMoved(expected: CommitID, found: CommitID?)
    /// A stopped or failed commit or amend after which HEAD is a new commit on the right parent, but HEAD's reflog
    /// did not record the move, so whether that commit is Based's or one made meanwhile can't be told.
    case landedUnknown(found: CommitID?)
    case cancelled(LeftState, lockLeft: Bool)

    var isSuccess: Bool {
        if case .succeeded = self { return true }
        return false
    }
}

/// What a Cancel that did not land left behind: one case per row of the spec's table.
nonisolated enum LeftState: Sendable, Equatable {
    /// `committedNothing`: a Commit All that stopped after staging; `stagedAll` when nothing in the folder is left
    /// unstaged (a hook can edit a file after `add -A`).
    case nothingChanged, staging, discarding, committedNothing(stagedAll: Bool)
    case mergeUnrecorded(from: String, index: TreeID), mergeInProgress(from: String), pullFetchedOnly
    case switchPartway(to: String, from: String)
    case stashMadeFilesKept(stash: String), stashPartway(stash: String), stashNotMade
    case applyPartway(stash: String), appliedStillListed(stash: String)
    /// A merge, rebase, cherry-pick or revert still waiting; `onto` names where a pull was rebasing to.
    case stillPaused(GitPendingOperation.Kind, onto: String?), abortPartway(GitPendingOperation.Kind), pushUnknown
}

/// A way out that a sheet after a Cancel offers: an ordinary git operation of its own, with its own Cancel.
nonisolated enum CancelExit: Sendable, Equatable {
    case unstageAll, undoMergeChanges(TreeID), finishSwitch(String), pull, fetch, dropStash(String)
    /// The merge or rebase banner's own buttons are the way out.
    case banner
}

extension LeftState {
    /// The caption that says nothing needs doing; a state that has a `report` gets a sheet instead.
    nonisolated static let stoppedCaption = "Stopped. Nothing changed in this folder."

    /// The sheet's title (the first sentence of its words), the rest of its words and the exits. nil means caption
    /// only (`stoppedCaption`). The words are the spec's table, "What Cancel leaves", with the names put in.
    nonisolated var report: (title: String, text: String, exits: [CancelExit])? {
        switch self {
        case .nothingChanged:
            return nil
        case .staging:
            return ("Staging stopped.", "Some changes in this folder may be staged now. The Changes list shows each file as it is.", [])
        case .discarding:
            return ("Discarding stopped partway.", "Some files may already be back as staged or last committed.", [])
        case .committedNothing(let stagedAll):
            guard stagedAll else {
                return (
                    "Committing stopped.",
                    "Nothing was committed. Commit All stages every change first, and some changes in this folder are staged now. The Changes list shows each file as it is.",
                    [.unstageAll]
                )
            }
            return ("Committing stopped.", "Nothing was committed. Every change in this folder is now staged, as Commit All does first.", [.unstageAll])
        case .mergeUnrecorded(let from, let index):
            return (
                "Merging stopped.",
                "git stopped before it recorded the merge of “\(from)”. Its changes are staged, and Abort can’t undo them because git has no merge in progress.",
                [.undoMergeChanges(index)]
            )
        case .mergeInProgress(let from):
            return ("Merging stopped.", "The merge of “\(from)” is still in progress.", [.banner])
        case .pullFetchedOnly:
            return ("Pulling stopped after fetching.", "Your branch and files are unchanged.", [.pull])
        case .switchPartway(let to, let from):
            return (
                "Switching stopped partway.",
                "Some files are already as on “\(to)”, but \(from.isEmpty ? "HEAD is still detached" : "the branch is still “\(from)”"). Finish Switching runs git switch --merge, and files edited since may come out in conflict. If they do, git keeps your edits in a stash entry named “autostash”.",
                [.finishSwitch(to)]
            )
        case .stashMadeFilesKept(let stash):
            return ("Stashing stopped.", "git made the stash “\(stash)” (stash@{0}), and your changes are also still in the files.", [])
        case .stashPartway(let stash):
            return (
                "Stashing stopped partway.",
                "All your changes are in the stash “\(stash)” (stash@{0}). Some files are back as last committed, and some still have their changes.",
                []
            )
        case .stashNotMade:
            return ("Stashing stopped before git made a stash.", "Some changes in this folder may be staged now.", [])
        case .applyPartway(let stash):
            return ("Applying stopped partway.", "The stash “\(stash)” is still in the list, and some of its changes may be in the files.", [])
        case .appliedStillListed(let stash):
            return ("The changes were applied, but the stash “\(stash)” is still in the list.", "", [.dropStash(stash)])
        case .stillPaused(let kind, let onto):
            if let onto { return ("Pulling stopped.", "The \(kind.command) onto “\(onto)” is still paused.", [.banner]) }
            return ("Continuing stopped.", "The \(kind.command) is still paused.", [.banner])
        case .abortPartway(let kind):
            return ("Aborting stopped partway.", "The \(kind.command) is still in progress.", [.banner])
        case .pushUnknown:
            return ("Pushing stopped.", "The remote may already have the commits.", [.fetch])
        }
    }

    /// What is added after SIGKILL when git left its lock.
    nonisolated static let lockWords = "git was stopped by force and left .git/index.lock. Delete it once no other git is running."
}

/// One sheet or confirmation at a time: the second request is refused until the first has ended.
nonisolated final class GitConfirmGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false

    func begin() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if isOpen { return false }
        isOpen = true
        return true
    }

    func end() {
        lock.lock()
        isOpen = false
        lock.unlock()
    }
}

/// Something the Changes panel does to the repository.
nonisolated enum GitOperation: Sendable {
    /// Adds the files' changes, deletions included, to the index.
    case stage([String])
    /// Takes the files' changes out of the index, leaving the files as they are.
    case unstage([String], hasCommits: Bool)
    /// Commits what is staged; with `stagingAll`, everything in the project folder.
    case commit(message: String, stagingAll: Bool)
    /// Pushes the branch to its upstream, or with `publishing`, to a branch of
    /// its name on that remote, which becomes its upstream.
    case push(publishing: (remote: String, branch: String)?)
    /// Asks the branch's remote, or `remote`, for its new commits, changing no file.
    case fetch(remote: String?)
    /// Fetches, then merges or rebases as the repository is set up to.
    case pull
    /// Checks out a local branch. `leaving` is the commit a detached HEAD is at when it is asked for, so a HEAD that
    /// moved meanwhile is noticed.
    case switchTo(String, leaving: CommitID?)
    /// Makes a local branch of a remote's ("origin/topic" gives "topic"), tracking
    /// it, and checks that out.
    case track(String, leaving: CommitID?)
    /// Finishes a switch that stopped partway: `git switch --merge`, which keeps the edits carried along.
    case finishSwitch(String)
    /// Takes back the changes of a merge that stopped before it was recorded: `git reset --merge`, once the index
    /// still holds the tree the sheet described.
    case undoMergeChanges(expecting: TreeID)
    /// Makes a branch at a commit, without switching to it.
    case branchAt(String, CommitID)
    /// Makes a branch from where HEAD is and checks it out, taking along any
    /// uncommitted changes.
    case create(String)
    /// Deletes a local branch; `force` even with commits that are nowhere else.
    case deleteBranch(String, force: Bool)
    case renameBranch(String, to: String)
    /// Merges a branch into the current one.
    case merge(String)
    /// Puts tracked files back as they are in the index: as staged, or else as
    /// last committed. What was changed in them since is lost.
    case discard([String])
    /// Puts every change in the project folder aside, untracked files included,
    /// leaving the files as last committed.
    case stash(message: String?)
    /// Brings a stash's changes back, keeping the stash.
    case applyStash(hash: String)
    /// Brings a stash's changes back and, unless that ran into a conflict,
    /// deletes the stash.
    case popStash(GitStash)
    /// Deletes a stash and the changes in it.
    case dropStash(GitStash)
    /// Makes the index hold `content` for a file it already has, leaving the file
    /// itself alone: how one change in a file is staged or unstaged.
    case setIndexContent(path: String, content: Data)
    /// Replaces the last commit with one that also has what is staged, under a
    /// new message if one is given.
    case amend(message: String?, expecting: CommitID)
    /// Takes the last commit back, leaving what it changed staged. Its parent is read as `<H>^1`.
    case undoLastCommit(expecting: CommitID)
    /// Goes on with a merge or rebase whose conflicts have been settled and staged.
    case continuePending(GitPendingOperation.Kind)
    /// Calls a merge or rebase off, putting the files back as they were before it.
    case abortPending(GitPendingOperation.Kind)

    /// The commit HEAD must be at for this to run at all.
    var expectedHead: CommitID? {
        switch self {
        case .switchTo(_, let leaving), .track(_, let leaving): leaving
        case .amend(_, let expecting), .undoLastCommit(let expecting): expecting
        default: nil
        }
    }

    func run(in root: URL, phase: (GitRunner.Phase) -> Void = { _ in }) -> Git.Outcome {
        switch self {
        case .stage(let paths):
            return Git.perform(["add", "-A", "--"] + paths, in: root)
        case .unstage(let paths, let hasCommits):
            // Before the first commit there is nothing to restore the index from,
            // so the entry is removed. Forced: git otherwise refuses a file edited
            // since it was staged. With `--cached` the file itself is left alone.
            return Git.perform((hasCommits ? ["restore", "--staged", "--"] : ["rm", "--cached", "-f", "-q", "--"]) + paths, in: root)
        case .commit(let message, let stagingAll):
            if stagingAll {
                let staging = Git.perform(["add", "-A", "--", "."], in: root)
                guard staging.succeeded else { return staging }
            }
            let committing = Git.perform(["commit", "-m", message], in: root)
            if stagingAll, !committing.succeeded {
                // Not left staged: the files were only added for this commit (#100).
                // Before the first commit there is no HEAD to reset the index to.
                let hasCommits = Git.perform(["rev-parse", "--verify", "--quiet", "HEAD"], in: root).succeeded
                _ = Git.perform(hasCommits ? ["reset", "-q", "--", "."] : ["rm", "-r", "--cached", "-f", "-q", "--", "."], in: root)
            }
            return committing
        case .push(let publishing):
            if let publishing {
                return Git.perform(["push", "-u", publishing.remote, publishing.branch], in: root)
            }
            return Git.perform(["push"], in: root)
        case .fetch(let remote):
            return Git.perform(["fetch"] + (remote.map { [$0] } ?? []), in: root)
        case .pull:
            return Git.perform(["pull"], in: root)
        case .switchTo(let branch, _):
            return Git.perform(["switch", branch], in: root)
        case .track(let branch, _):
            return Git.perform(["switch", "--track", branch], in: root)
        case .finishSwitch(let branch):
            return Git.perform(["switch", "--merge", branch], in: root)
        case .undoMergeChanges(let expecting):
            let tree = Git.perform(["write-tree"], in: root)
            guard tree.succeeded, TreeID(tree.output) == expecting else {
                return Git.Outcome(
                    succeeded: false,
                    output: "The staged changes have changed since Based showed them, so nothing was undone."
                )
            }
            return Git.perform(["reset", "--merge"], in: root)
        case .branchAt(let name, let commit):
            return Git.perform(["branch", name, commit.hash], in: root)
        case .create(let branch):
            return Git.perform(["switch", "-c", branch], in: root)
        case .deleteBranch(let branch, let force):
            return Git.perform(["branch", force ? "-D" : "-d", branch], in: root)
        case .renameBranch(let branch, let name):
            // A renamed branch keeps its upstream, which still names the old branch
            // on the remote: dropped, so the panel offers Publish Branch (#100).
            let tracked = Git.perform(["rev-parse", "--abbrev-ref", "--symbolic-full-name", branch + "@{upstream}"], in: root).succeeded
            let renaming = Git.perform(["branch", "-m", branch, name], in: root)
            guard tracked, renaming.succeeded else { return renaming }
            let unsetting = Git.perform(["branch", "--unset-upstream", name], in: root)
            guard unsetting.succeeded else {
                return Git.Outcome(succeeded: false, output: "The branch was renamed, but it still tracks the old one. \(unsetting.output)")
            }
            return unsetting
        case .merge(let branch):
            // The branch itself: a bare name finds a tag of the same name first.
            return Git.perform(["merge", "refs/heads/" + branch], in: root)
        case .discard(let paths):
            return Git.perform(["restore", "--worktree", "--"] + paths, in: root)
        case .stash(let message):
            return Git.perform(
                ["stash", "push", "--include-untracked"] + (message.map { ["-m", $0] } ?? []) + ["--", "."], in: root
            )
        case .applyStash(let hash):
            return Git.perform(["stash", "apply", hash], in: root)
        case .popStash(let stash):
            let applying = Git.perform(["stash", "apply", stash.commit.hash], in: root)
            guard applying.succeeded else { return applying }
            phase(.dropping)
            let dropping = Self.drop(stash, in: root)
            guard dropping.succeeded else {
                // Applying again would meet its own changes: say they are in.
                return Git.Outcome(succeeded: false, output: "The changes were applied, but the stash is still in the list. \(dropping.output)")
            }
            return dropping
        case .dropStash(let stash):
            return Self.drop(stash, in: root)
        case .setIndexContent(let path, let content):
            return Self.setIndexContent(of: path, to: content, in: root)
        case .amend(let message, _):
            return Git.perform(["commit", "--amend"] + (message.map { ["-m", $0] } ?? ["--no-edit"]), in: root)
        case .undoLastCommit(let commit):
            return Self.undo(commit, in: root)
        case .continuePending(let kind):
            // The commit it makes takes the message git wrote: see the editor in
            // `Git.environment`.
            return Git.perform([kind.command, "--continue"], in: root)
        case .abortPending(let kind):
            return Git.perform([kind.command, "--abort"], in: root)
        }
    }

    /// `reset --soft` to the commit's first parent, as three commands: the parent is read as `<H>^1` (the history
    /// list is in date order, so its second entry can be a merged branch's tip), ORIG_HEAD is written first as reset
    /// writes it, and the move is a compare-and-swap against `<H>`, so a HEAD that moved meanwhile is left alone.
    private static func undo(_ commit: CommitID, in root: URL) -> Git.Outcome {
        let parent = Git.perform(["rev-parse", "--verify", "--quiet", commit.hash + "^1"], in: root)
        guard parent.succeeded, let parentID = CommitID(parent.output) else {
            return Git.Outcome(succeeded: false, output: "The commit has no parent to go back to.")
        }
        // A failure here is ignored: ORIG_HEAD is a convenience for redoing the commit.
        _ = Git.perform(["update-ref", "ORIG_HEAD", commit.hash], in: root)
        return Git.perform(
            ["update-ref", "-m", "reset: moving to \(parentID.hash)", "HEAD", parentID.hash, commit.hash], in: root
        )
    }

    private static func setIndexContent(of path: String, to content: Data, in root: URL) -> Git.Outcome {
        guard let repository = GitRepository.locate(containing: root) else {
            return Git.Outcome(succeeded: false, output: "This folder isn’t in a git repository.")
        }
        // "100644 <hash> 0<tab><path>": the entry keeps its mode.
        let entry = Git.perform(["ls-files", "--stage", "--", path], in: root)
        guard entry.succeeded, let mode = entry.output.split(separator: " ").first, mode.count == 6, mode.allSatisfy(\.isNumber) else {
            return Git.Outcome(succeeded: false, output: "The file isn’t in the index.")
        }
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "silica-index-" + UUID().uuidString)
        defer { try? files.removeItem(at: folder) }
        let file = folder.appending(path: "content")
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            try content.write(to: file)
        } catch {
            return Git.Outcome(succeeded: false, output: error.localizedDescription)
        }
        // As `git add` would store the file at that path: line endings converted,
        // filters applied.
        let stored = Git.perform(["hash-object", "-w", "--path", path, file.path(percentEncoded: false)], in: root)
        // The hash is the last line; a warning about line endings may come before it.
        guard stored.succeeded, let hash = stored.output.split(whereSeparator: \.isNewline).last,
              hash.count >= 40, hash.allSatisfy(\.isHexDigit) else {
            return Git.Outcome(succeeded: false, output: stored.output)
        }
        return Git.perform(["update-index", "--cacheinfo", "\(mode),\(hash),\(repository.prefix)\(path)"], in: root)
    }

    /// A stash can only be dropped by its place in the list, which a stash made or
    /// dropped in a terminal meanwhile would have moved: checked first, so it's
    /// never another stash that goes.
    private static func drop(_ stash: GitStash, in root: URL) -> Git.Outcome {
        let name = "stash@{\(stash.index)}"
        let found = Git.perform(["rev-parse", "--verify", "--quiet", name], in: root)
        guard found.succeeded, found.output == stash.commit.hash else {
            return Git.Outcome(succeeded: false, output: "The list of stashes has changed. Try again.")
        }
        return Git.perform(["stash", "drop", "--quiet", name], in: root)
    }
}

nonisolated enum GitRunner {
    enum Phase: Sendable {
        case running
        /// A pop's second command: the stash is dropped once its changes are applied.
        case dropping
        case stopping
    }

    /// Runs `op` and judges it from the repository.
    static func run(
        _ op: GitOperation, in root: URL, cancellation: GitCancellation, phase: @Sendable (Phase) -> Void
    ) -> GitRunResult {
        var start = readStart(root)
        if let expected = op.expectedHead, start.head != expected {
            return .headMoved(expected: expected, found: start.head)
        }
        if op.isCommit { start.reflogAction = "based-" + UUID().uuidString.lowercased() }
        phase(.running)
        // The reads before and after go through no cancellation: a Cancel must not stop them.
        nonisolated(unsafe) var reachedDropping = false
        let outcome = GitCancellation.$current.withValue(cancellation) {
            Git.$reflogAction.withValue(start.reflogAction) {
                op.run(in: root) { next in
                    if next == .dropping { reachedDropping = true }
                    phase(next)
                }
            }
        }
        let after = GitStatus.load(root: root)
        let headAfter = commit("HEAD", in: root)
        var facts = GitAfterFacts()
        facts.headParent = commit("HEAD^1", in: root)
        facts.stashParent = commit("refs/stash^1", in: root)
        (facts.reflogHead, facts.reflogSubject) = reflogTop(in: root)
        facts.reachedDropping = reachedDropping
        if cancellation.isCancelled, after?.pending?.kind == .merge {
            let named = Git.perform(["name-rev", "--name-only", "--no-undefined", "--refs=refs/heads/*", "MERGE_HEAD"], in: root)
            facts.mergeHeadName = named.succeeded ? named.output : nil
        }
        if cancellation.isCancelled, case .merge = op {
            facts.indexTree = indexTree(in: root)
        } else if cancellation.isCancelled, case .pull = op {
            facts.indexTree = indexTree(in: root)
        }
        let result = classify(
            op, exit: outcome.succeeded ? 0 : 1, cancelled: cancellation.isCancelled, start: start, after: after,
            headAfter: headAfter, stashes: after?.stashes ?? [], facts: facts, output: outcome.output
        )
        if case .cancelled(let state, _) = result {
            let lock = GitRepository.locate(containing: root).map { $0.gitDirectory + "/index.lock" }
            return .cancelled(state, lockLeft: lock.map { FileManager.default.fileExists(atPath: $0) } ?? false)
        }
        return result
    }

    static func readStart(_ root: URL) -> GitStart {
        GitStart(
            head: commit("HEAD", in: root), headParent: commit("HEAD^1", in: root),
            stashTop: commit("refs/stash", in: root), snapshot: GitStatus.load(root: root)
        )
    }

    /// HEAD's newest reflog entry: the commit and the message, split at the first space ("<hash> <message>").
    private static func reflogTop(in root: URL) -> (CommitID?, String?) {
        let found = Git.perform(["reflog", "show", "-1", "--format=%H %gs", "HEAD", "--"], in: root)
        guard found.succeeded, let space = found.output.firstIndex(of: " ") else { return (nil, nil) }
        return (CommitID(found.output[..<space]), String(found.output[found.output.index(after: space)...]))
    }

    private static func commit(_ name: String, in root: URL) -> CommitID? {
        let found = Git.perform(["rev-parse", "--verify", "--quiet", name], in: root)
        return found.succeeded ? CommitID(found.output) : nil
    }

    private static func indexTree(in root: URL) -> TreeID? {
        let tree = Git.perform(["write-tree"], in: root)
        return tree.succeeded ? TreeID(tree.output) : nil
    }

    /// Decides what a run came to. `exit` is git's (0 or not), `cancelled` whether Cancel was pressed. Whether the
    /// effect landed is read from the repository (the `landed` column of the spec), so a git that died of the signal
    /// after it finished, or one that exited 1 because its hook was killed, is judged by what it left.
    static func classify(
        _ op: GitOperation, exit: Int32, cancelled: Bool, start: GitStart, after: GitStatus.Snapshot?,
        headAfter: CommitID?, stashes: [GitStash], facts: GitAfterFacts = GitAfterFacts(), output: String = ""
    ) -> GitRunResult {
        let landed = landed(op, start: start, after: after, headAfter: headAfter, stashes: stashes, facts: facts)
        // A commit or amend whose HEAD moved some other way is never a success. Only after a Cancel or a failure: a
        // git that finished (exit 0, no Cancel) made its own commit, whatever the reflog says.
        if cancelled || exit != 0, let expected = op.rewrittenHead(start: start), !landed, headAfter != start.head {
            // On the right parent, with no reflog entry for the move: Based's commit, or one made meanwhile.
            if headAfter != nil, facts.headParent == op.landingParent(start: start), facts.reflogHead != headAfter {
                return .landedUnknown(found: headAfter)
            }
            return .headMoved(expected: expected, found: headAfter)
        }
        if cancelled {
            if landed { return .succeeded(output: output) }
            return .cancelled(left(op, start: start, after: after, headAfter: headAfter, stashes: stashes, facts: facts), lockLeft: false)
        }
        if exit == 0 { return .succeeded(output: output) }
        return .failed(output: output)
    }

    private static func landed(
        _ op: GitOperation, start: GitStart, after: GitStatus.Snapshot?, headAfter: CommitID?, stashes: [GitStash],
        facts: GitAfterFacts
    ) -> Bool {
        let moved = headAfter != nil && headAfter != start.head
        let local = Set(after?.localBranches ?? [])
        switch op {
        case .commit, .amend:
            // On the parent it was made on (the start HEAD, or for an amend the start HEAD's parent), and the newest
            // reflog entry moved HEAD to it under this run's own reflog action: a commit made on the side, in a
            // terminal, has the same parent but not the action. Not the tree or the subject: a pre-commit hook can
            // stage more files, a commit-msg hook can rewrite the message (#138).
            guard moved, facts.headParent == op.landingParent(start: start), let action = start.reflogAction else { return false }
            return facts.reflogHead == headAfter && facts.reflogSubject?.hasPrefix(action + ":") == true
        case .undoLastCommit:
            return moved && headAfter == start.headParent
        case .branchAt(let name, _), .create(let name):
            return local.contains(name)
        case .deleteBranch(let name, _):
            return after != nil && !local.contains(name)
        case .renameBranch(let name, let new):
            return local.contains(new) && !local.contains(name)
        case .merge, .pull:
            return moved && after?.pending == nil
        case .switchTo(let name, _), .finishSwitch(let name):
            return after?.branch.name == name
        case .track(let name, _):
            return after?.branch.name == name.firstIndex(of: "/").map { String(name[name.index(after: $0)...]) }
        case .stash:
            guard let after else { return false }
            return stashes.count > (start.snapshot?.stashes.count ?? 0) && facts.stashParent == start.head
                && after.staged.isEmpty && after.unstaged.isEmpty
        case .dropStash(let stash), .popStash(let stash):
            return !stashes.contains { $0.commit.hash == stash.commit.hash } && (after != nil)
        case .continuePending, .abortPending:
            return after != nil && after?.pending == nil
        case .undoMergeChanges:
            return after != nil && after?.staged.isEmpty == true && start.snapshot?.staged.isEmpty == false
        case .stage, .unstage, .setIndexContent, .discard, .applyStash, .push, .fetch:
            return false
        }
    }

    /// What a Cancel that did not land left, from the operation and the two snapshots (D6).
    private static func left(
        _ op: GitOperation, start: GitStart, after: GitStatus.Snapshot?, headAfter: CommitID?, stashes: [GitStash],
        facts: GitAfterFacts
    ) -> LeftState {
        let unchanged = sameFolder(start.snapshot, after)
        switch op {
        case .stage, .unstage, .setIndexContent:
            return unchanged ? .nothingChanged : .staging
        case .discard:
            return unchanged ? .nothingChanged : .discarding
        case .commit(_, let stagingAll):
            guard stagingAll, !unchanged else { return .nothingChanged }
            return .committedNothing(stagedAll: after?.unstaged.isEmpty == true)
        case .merge(let name):
            return unfinishedMerge(from: name, start: start, after: after, facts: facts)
        case .pull:
            let upstream = start.snapshot?.branch.upstream ?? "the upstream"
            if after?.pending?.kind == .rebase { return .stillPaused(.rebase, onto: upstream) }
            let state = unfinishedMerge(from: upstream, start: start, after: after, facts: facts)
            return state == .nothingChanged ? .pullFetchedOnly : state
        case .switchTo(let name, _), .finishSwitch(let name):
            return unchanged ? .nothingChanged : .switchPartway(to: name, from: start.snapshot?.branch.name ?? "")
        case .track(let name, _):
            let local = name.firstIndex(of: "/").map { String(name[name.index(after: $0)...]) } ?? name
            return unchanged ? .nothingChanged : .switchPartway(to: local, from: start.snapshot?.branch.name ?? "")
        case .stash:
            let grown = stashes.count > (start.snapshot?.stashes.count ?? 0)
            let name = stashes.first?.commit.subject ?? ""
            if grown { return unchanged ? .stashMadeFilesKept(stash: name) : .stashPartway(stash: name) }
            return unchanged ? .nothingChanged : .stashNotMade
        case .applyStash(let hash):
            let name = (stashes + (start.snapshot?.stashes ?? [])).first { $0.commit.hash == hash }?.commit.subject ?? ""
            return unchanged ? .nothingChanged : .applyPartway(stash: name)
        case .popStash(let stash):
            if facts.reachedDropping { return .appliedStillListed(stash: stash.commit.subject) }
            return unchanged ? .nothingChanged : .applyPartway(stash: stash.commit.subject)
        case .continuePending(let kind):
            let now = after?.pending?.kind ?? kind
            if now == .merge { return .mergeInProgress(from: facts.mergeHeadName ?? "the other branch") }
            return .stillPaused(now, onto: nil)
        case .abortPending(let kind):
            return .abortPartway(after?.pending?.kind ?? kind)
        case .push:
            return .pushUnknown
        case .fetch, .create, .branchAt, .deleteBranch, .renameBranch, .undoLastCommit, .amend, .dropStash,
             .undoMergeChanges:
            return .nothingChanged
        }
    }

    /// Whether the folder and HEAD are as before: the files, the index, a pending operation and where HEAD is. A new
    /// stash or a fetched upstream changes the snapshot but not these.
    private static func sameFolder(_ a: GitStatus.Snapshot?, _ b: GitStatus.Snapshot?) -> Bool {
        guard let a, let b else { return false }
        return a.files == b.files && a.staged == b.staged && a.unstaged == b.unstaged && a.stagedElsewhere == b.stagedElsewhere
            && a.pending == b.pending && a.branch.head == b.branch.head && a.branch.name == b.branch.name
    }

    /// A merge (or the merge half of a pull) that git stopped: still in progress, or never recorded.
    private static func unfinishedMerge(from name: String, start: GitStart, after: GitStatus.Snapshot?, facts: GitAfterFacts) -> LeftState {
        if after?.pending?.kind == .merge { return .mergeInProgress(from: name) }
        // The merge's changes are staged, and none were before: a fetch alone changes only the branch's counts.
        if let after, after.staged != start.snapshot?.staged, let tree = facts.indexTree {
            return .mergeUnrecorded(from: name, index: tree)
        }
        return .nothingChanged
    }

    // MARK: Stopped for conflicts

    /// The words for a merge, pull or Continue that git stopped for conflicts. That is no failure: the repository is
    /// paused as meant, and the banner over the changes has the ways on. nil when the run failed for another reason,
    /// such as local changes the merge would overwrite or a hook that refused, which leave no conflicted file.
    static func conflictStop(_ op: GitOperation, after: GitStatus.Snapshot?, output: String) -> (title: String, text: String)? {
        guard let after, let pending = after.pending, after.allConflicts > 0 else { return nil }
        let title: String
        switch op {
        case .merge(let name): title = "Merging “\(name)” stopped for conflicts."
        case .pull: title = "Pulling stopped for conflicts."
        case .continuePending: title = "The \(pending.kind.command) stopped for conflicts."
        default: return nil
        }
        let text = "\(conflictsLeft(after)), then Continue, or Abort the \(pending.kind.command) to go back."
        return (title, output.isEmpty ? text : text + "\n\n" + output)
    }

    /// "2 files have conflicts, 1 outside this folder. Fix them and stage them": what is left to settle, for the
    /// sheet above and the banner over the changes. Files outside the project folder are in no list here, so the
    /// words say where they are (#135). For a snapshot with conflicts.
    static func conflictsLeft(_ snapshot: GitStatus.Snapshot) -> String {
        let count = snapshot.allConflicts, outside = snapshot.conflictsElsewhere
        var words = count == 1 ? "1 file has conflicts" : "\(count.formatted()) files have conflicts"
        if outside > 0 {
            words += outside == count ? (count == 1 ? ", outside this folder" : ", all outside this folder")
                : ", \(outside.formatted()) outside this folder"
        }
        return words + (count == 1 ? ". Fix it and stage it" : ". Fix them and stage them")
    }

    // MARK: Leaving a detached HEAD (D1)

    /// A detached HEAD that is no rebase's: switching away from it can orphan commits.
    static func needsOrphanCheck(_ snapshot: GitStatus.Snapshot?) -> Bool {
        guard let snapshot else { return false }
        return snapshot.branch.name == nil && snapshot.pending == nil && snapshot.branch.head != nil
    }

    /// How many commits reachable from `head` are on no branch, remote-tracking branch or tag (one held only by a
    /// stash, a note, another worktree's HEAD or a superproject counts as orphaned). A failed count is `unknown`, so
    /// the check fails closed; an untrusted folder gets the gate's own message.
    static func orphanCheck(of head: CommitID, in root: URL) -> OrphanCheck {
        if let reason = Git.untrustedReason(for: root) { return .untrusted("Based runs no git in this folder: \(reason).") }
        let counted = Git.perform(["rev-list", "--count", head.hash, "--not", "--branches", "--remotes", "--tags"], in: root)
        guard counted.succeeded, let count = Int(counted.output) else { return .unknown(counted.output) }
        return .count(count)
    }

    /// The sheet that asks before leaving commits behind: its title and text.
    static func leaveWords(_ check: OrphanCheck, head: CommitID, target: String) -> (title: String, text: String) {
        let tail = "After switching to “\(target)” only git’s reflog keeps them, and git deletes them from there after about 30 days."
        switch check {
        case .count(let count) where count > 0:
            let commits = count == 1 ? "its last commit isn’t" : "its last \(count) commits aren’t"
            return (
                count == 1 ? "Leave 1 commit behind?" : "Leave \(count) commits behind?",
                "HEAD is detached at \(head.short), and \(commits) on any branch, tag or remote. " + tail
            )
        default:
            return (
                "Leave commits behind?",
                "Based couldn’t check whether commits at \(head.short) are on a branch. If they aren’t, " + tail.prefix(1).lowercased() + tail.dropFirst()
            )
        }
    }

    // MARK: Is a commit on a remote (D12)

    /// Reads the remote-tracking refs when the user acts, not when the history was loaded: the refs holding
    /// `commit`, without the symbolic ones (`origin/HEAD` sorts first in a real clone and would be named). The
    /// upstream is named when it holds the commit, else the first ref by name; a commit on `fork/main` counts too.
    static func pushedCheck(of commit: CommitID, upstream: String?, in root: URL) -> PushedCheck {
        let found = Git.perform(
            ["for-each-ref", "--format=%(refname:short)%1f%(symref)", "--contains", commit.hash, "refs/remotes"], in: root
        )
        guard found.succeeded else { return .unknown(found.output) }
        let holders = found.output.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let fields = line.split(separator: "\u{1F}", omittingEmptySubsequences: false)
            guard fields.count == 2, fields[1].isEmpty else { return nil }
            return String(fields[0])
        }
        if let upstream, holders.contains(upstream) { return .onRemote(upstream) }
        return holders.first.map { .onRemote($0) } ?? .notOnRemote
    }

    // MARK: Words for a HEAD that moved (D13)

    /// The sheet's title and text when a stopped commit or amend may have landed but the reflog can't say (#138).
    static func landedUnknownWords(found: CommitID?, action: String) -> (title: String, text: String) {
        let what = action == "amended" ? "the commit was amended" : "the commit was made"
        let now = found.map { "at \($0.short)" } ?? "somewhere Based can’t read"
        return (
            "Based can’t tell whether \(what).",
            "HEAD is now \(now), a new commit on the one Based started from, but this repository keeps no reflog for HEAD, so Based can’t tell whether that commit is its own or one made meanwhile, perhaps from a terminal. Check the history before you commit again."
        )
    }

    /// The sheet's title and text when HEAD is not where the panel showed it. `shown` is the subject of the commit
    /// Based showed as the last one, if it has it.
    static func headMovedWords(shown subject: String?, expected: CommitID, found: CommitID?, action: String) -> (title: String, text: String) {
        let was = subject.map { "“\($0)” (\(expected.short))" } ?? expected.short
        let now = found.map { "at \($0.short)" } ?? "somewhere Based can’t read"
        return (
            "The last commit has changed.",
            "Based showed \(was) as the last commit, but HEAD is now \(now), perhaps from a terminal. Nothing was \(action)."
        )
    }
}

extension GitOperation {
    /// The HEAD a commit or amend started from, which must still be its parent's child after: nil for the others.
    nonisolated func rewrittenHead(start: GitStart) -> CommitID? {
        switch self {
        case .commit: start.head
        case .amend(_, let expecting): expecting
        default: nil
        }
    }

    /// The parent a commit or amend that landed has: the start HEAD, or for an amend that HEAD's parent.
    nonisolated func landingParent(start: GitStart) -> CommitID? {
        if case .amend = self { return start.headParent }
        return start.head
    }

    /// A commit or amend: it runs under a reflog action of its own (`GitStart.reflogAction`).
    nonisolated var isCommit: Bool {
        switch self {
        case .commit, .amend: true
        default: false
        }
    }

    /// The word for what did not happen when HEAD has moved.
    nonisolated var headMovedAction: String {
        switch self {
        case .commit: "committed"
        case .amend: "amended"
        case .undoLastCommit: "undone"
        default: "switched"
        }
    }
}
