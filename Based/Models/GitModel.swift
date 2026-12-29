import AppKit
import Observation

/// A project's repository as the sidebar shows it: its status, kept up to date
/// for the explorer tree's badges and the Changes panel, and the panel's staging,
/// commits, pushes, fetches, pulls and branch switches.
@Observable
final class GitModel {
    enum Activity {
        case staging
        case committing
        case pushing
        case fetching
        case pulling
        case switching
        case discarding
        case stashing
        case continuing
        case aborting

        /// The Source Control menu's item for stopping it: "Stop Committing".
        var stopTitle: String {
            switch self {
            case .staging: "Stop Staging"
            case .committing: "Stop Committing"
            case .pushing: "Stop Pushing"
            case .fetching: "Stop Fetching"
            case .pulling: "Stop Pulling"
            case .switching: "Stop Switching"
            case .discarding: "Stop Discarding"
            case .stashing: "Stop Stashing"
            case .continuing: "Stop Continuing"
            case .aborting: "Stop Aborting"
            }
        }
    }

    /// What the panel is doing to the repository, and since when: one thing at a time.
    struct Running {
        let activity: Activity
        let startedAt: Date
        var phase: GitRunner.Phase
        let cancellation: GitCancellation
    }

    /// What a Cancel that did not land left: the words for a sheet, and the ways out it offers (D6).
    struct CancelReport {
        let title: String
        let text: String
        let exits: [CancelExit]
    }

    /// An operation git refused or failed at, with what it said.
    struct Failure {
        let title: String
        let details: String
    }

    /// `nil` when the project isn't in a git repository (or git isn't installed).
    private(set) var snapshot: GitStatus.Snapshot?
    /// The operation under way, if any.
    private(set) var running: Running?
    var activity: Activity? { running?.activity }
    /// The message for the next commit. Kept here so it's still there after the
    /// sidebar has shown something else.
    var commitMessage = ""
    /// The current branch's latest commits, newest first.
    private(set) var history: [GitCommit] = []
    /// The commit HEAD is at and the one before it, whatever `history` lists: with
    /// one file's history shown, that isn't the branch's last commits.
    private(set) var lastCommits: [GitCommit] = []
    /// The files of the commits that have been opened in the history, by hash.
    private(set) var commitFiles: [String: [GitCommitFile]] = [:]
    /// Commits whose files git couldn't list; opening one again asks again (#87).
    private(set) var commitFilesFailed: Set<String> = []
    /// To list only the commits that changed one file: its path in the project.
    var historyFile: String? {
        didSet {
            guard historyFile != oldValue else { return }
            historyLimit = Self.historyPage
            reloadHistoryIfNeeded()
        }
    }
    /// What the history shows opened, kept while the sidebar shows something else.
    var isHistoryExpanded = true
    /// The branch picker's popover is open; the Switch Branch command opens it.
    var isPickingBranch = false
    var expandedCommits: Set<String> = []
    /// Called after `snapshot` changes.
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored var onFailure: ((Failure) -> Void)?
    /// Called after a Cancel that left something to say; the window shows it as a sheet.
    @ObservationIgnored var onCancelled: ((CancelReport) -> Void)?
    /// Said under the branch for a few seconds after a Cancel that changed nothing.
    private(set) var caption: String?
    @ObservationIgnored private var captionTask: Task<Void, Never>?
    /// The branch a switch that was stopped partway was going to, while HEAD is unchanged and the folder still has
    /// changes: Finish Switching offers `git switch --merge` for it (D7).
    private(set) var interruptedSwitch: String?
    @ObservationIgnored private var interruptedHead: String?

    @ObservationIgnored private let rootURL: URL
    @ObservationIgnored private var hasReportedUntrusted = false
    /// Off for a window with no folder: nothing here runs git.
    @ObservationIgnored private let isActive: Bool
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    /// The project changed again while git was running.
    @ObservationIgnored private var isStale = false

    /// What the history depends on: it's read again when any of this changes.
    private struct HistoryKey: Equatable {
        var head: String?
        var upstream: String?
        var ahead: Int?
        var limit: Int
        var file: String?
    }

    private static let historyPage = 50
    @ObservationIgnored private var historyLimit = GitModel.historyPage
    @ObservationIgnored private var historyKey: HistoryKey?
    @ObservationIgnored private var historyTask: Task<Void, Never>?

    var isRepository: Bool { snapshot != nil }

    /// `isActive: false` for a window with no folder: it never runs git. `fetchesQuietly: false` for a window with
    /// no Source Control panel (a reader): it reads the status but leaves the periodic fetch to the project's window.
    init(rootURL: URL, isActive: Bool = true, fetchesQuietly: Bool = true) {
        self.rootURL = rootURL
        self.isActive = isActive
        guard isActive else { return }
        refresh()
        guard fetchesQuietly else { return }
        fetchTask = Task { [weak self] in
            // Soon after the project opens, then every few minutes.
            var wait = Duration.seconds(15)
            while !Task.isCancelled {
                // Cancelling ends the sleep at once, and a fetch mustn't follow it:
                // the window this was for has closed.
                try? await Task.sleep(for: wait)
                wait = .seconds(300)
                guard !Task.isCancelled, let self else { return }
                self.fetchQuietly()
            }
        }
    }

    /// When the project's window closes.
    func stop() {
        fetchTask?.cancel()
        fetchTask = nil
        // git doesn't go on pushing or fetching for a window that's gone. Only
        // that: a commit waiting on its hook, a stash or a rebase step was asked
        // for and is left to finish, not cut off halfway.
        if activity == .pushing || activity == .pulling || activity == .fetching { cancelActivity() }
        quietFetchCancellation?.cancel()
    }

    /// For the periodic fetch.
    @ObservationIgnored private var quietFetchCancellation: GitCancellation?
    @ObservationIgnored private var quietFetchTask: Task<Void, Never>?

    /// Whether what git is doing can be called off: any operation, once. A hook may wait for a prompt, and a
    /// connection that has died never answers.
    var canCancel: Bool { running.map { $0.phase != .stopping } ?? false }

    /// Stops the operation under way: git and everything it started. What it left is then said (D6).
    func cancelActivity() {
        guard let running, running.phase != .stopping else { return }
        self.running?.phase = .stopping
        running.cancellation.cancel()
    }

    @ObservationIgnored private var fetchTask: Task<Void, Never>?

    /// The periodic fetch: only while Based is in front and nothing else is
    /// going on, and without a word if the remote can't be reached.
    /// It isn't an `activity`: a fetch nobody asked for mustn't be why a click
    /// on Stage or a confirmed Discard does nothing. It only changes what is known
    /// of the remote, so the panel's other work can go on beside it; Fetch, Pull
    /// and Push, which do the same, wait for it.
    private func fetchQuietly() {
        guard EditorSettings.shared.fetchesAutomatically, NSApp.isActive, canFetch,
              snapshot?.pending == nil, let branch = snapshot?.branch else { return }
        isFetchingQuietly = true
        let root = rootURL
        let remote = branch.upstream == nil ? branch.remote : nil
        let cancellation = GitCancellation()
        quietFetchCancellation = cancellation
        quietFetchTask = Task { [weak self] in
            // Given up on after a minute: Fetch, Pull and Push wait for this.
            _ = await Task.detached(priority: .utility) {
                GitCancellation.$current.withValue(cancellation) {
                    Git.perform(Git.noHooks + ["fetch"] + (remote.map { [$0] } ?? []), in: root, timeout: Self.quietFetchTimeout)
                }
            }.value
            self?.quietFetchCancellation = nil
            self?.isFetchingQuietly = false
            self?.refresh()
        }
    }

    /// The periodic fetch is under way.
    private(set) var isFetchingQuietly = false
    private nonisolated static let quietFetchTimeout: TimeInterval = 60

    /// Nothing the panel asked git for is still running, and no check or sheet
    /// before an operation is open: what that sheet goes on to must find the panel
    /// free, not be refused as busy because something began meanwhile (#100).
    var isIdle: Bool { running == nil && !isConfirming }

    /// Says that what was just asked for can't start yet.
    func reportBusy() {
        onFailure?(Failure(
            title: "git is still busy.",
            details: "Another git operation hasn’t finished. Try again when it has."
        ))
    }

    /// `allowed`, after saying so when it is false because another operation runs
    /// or a sheet waits (#100): any other reason, such as nothing to commit, stays silent.
    private func startable(_ allowed: Bool) -> Bool {
        if !allowed, !isIdle { reportBusy() }
        return allowed
    }

    /// Asks git again, after a short wait so a burst of changes (a build, a
    /// checkout) costs one run. Only one git runs at a time; changes that arrive
    /// meanwhile are picked up by a second run after it.
    func refresh() {
        guard isActive else { return }
        guard refreshTask == nil else {
            isStale = true
            return
        }
        let root = rootURL
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            while true {
                self?.isStale = false
                let (snapshot, untrusted) = await Task.detached(priority: .utility) {
                    (GitStatus.load(root: root), Git.untrustedReason(for: root))
                }.value
                guard let self else { return }
                self.apply(snapshot)
                // Once per window: why the folder shows no git, though it has a repository.
                if let untrusted, !self.hasReportedUntrusted {
                    self.hasReportedUntrusted = true
                    self.onFailure?(Failure(
                        title: "Based runs no git in this folder",
                        details: "Based can't be sure that git starts no program from this folder's own settings: "
                            + "\(untrusted). So Source Control, line blame and the changes view are off in this window, "
                            + "and a new terminal starts in your home folder. If a setting is the reason, remove it once "
                            + "you know what it does, then reopen the window."
                    ))
                }
                if !self.isStale { break }
            }
            self?.refreshTask = nil
        }
    }

    /// Returns whether the snapshot changed, in which case `onChange` was called.
    @discardableResult
    private func apply(_ snapshot: GitStatus.Snapshot?) -> Bool {
        guard snapshot != self.snapshot else { return false }
        self.snapshot = snapshot
        if interruptedSwitch != nil {
            let hasChanges = !(snapshot?.staged.isEmpty ?? true) || !(snapshot?.unstaged.isEmpty ?? true)
            if snapshot?.branch.head != interruptedHead || !hasChanges { interruptedSwitch = nil }
        }
        reloadHistoryIfNeeded()
        onChange?()
        return true
    }

    // MARK: After a Cancel

    /// Says what a Cancel left (D6): a caption when nothing changed, otherwise a sheet with the ways out.
    private func report(_ state: LeftState, lockLeft: Bool, after operation: GitOperation, head: String?) {
        if case .switchPartway(let target, _) = state {
            interruptedSwitch = target
            interruptedHead = head
        }
        let report = state.report
        guard report != nil || lockLeft else {
            caption = LeftState.stoppedCaption
            captionTask?.cancel()
            captionTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled else { return }
                self?.caption = nil
            }
            return
        }
        var exits = report?.exits ?? []
        // The pop that was stopped names the stash by its message; the one to drop is the one that pop applied.
        if case .popStash(let stash) = operation { exits = exits.map { $0 == .dropStash(stash.commit.subject) ? .dropStash(stash.commit.hash) : $0 } }
        var text = report?.text ?? ""
        if lockLeft { text += (text.isEmpty ? "" : " ") + LeftState.lockWords }
        onCancelled?(CancelReport(title: report?.title ?? "Stopped.", text: text, exits: exits))
    }

    /// A way out the sheet offered: an ordinary operation of its own, with its own Cancel.
    func perform(exit: CancelExit) {
        switch exit {
        case .unstageAll: unstage(snapshot?.staged ?? [])
        case .undoMergeChanges(let tree):
            perform(.undoMergeChanges(expecting: tree), as: .aborting, failure: "Couldn’t undo the merge’s changes.")
        case .finishSwitch(let target): finishSwitch(to: target)
        case .pull: pull()
        case .fetch: fetch()
        case .dropStash(let hash):
            if let stash = snapshot?.stashes.first(where: { $0.commit.hash == hash }) { workspaceDrop?(stash) }
        case .banner: break
        }
    }

    /// Asks the window to confirm dropping a stash, as its own Drop does.
    @ObservationIgnored var workspaceDrop: ((GitStash) -> Void)?

    /// Finishes a switch that was stopped partway, with `git switch --merge`.
    func finishSwitch(to target: String) {
        perform(.finishSwitch(target), as: .switching, failure: "Couldn’t finish switching to “\(target)”.")
    }

    // MARK: History

    /// Reads who last changed each line of a file, off the main actor.
    func blame(of path: String) async -> [GitBlameLine] {
        let root = rootURL
        return await Task.detached(priority: .utility) { GitHistory.blame(of: path, root: root) }.value
    }

    /// Whether there may be commits older than those listed.
    var hasMoreHistory: Bool { history.count >= historyLimit }

    func showMoreHistory() {
        historyLimit += Self.historyPage
        reloadHistoryIfNeeded()
    }

    /// Opens or closes a commit in the history, reading its files the first time.
    func toggleExpanded(_ commit: GitCommit) {
        if expandedCommits.contains(commit.hash) {
            expandedCommits.remove(commit.hash)
        } else {
            expand(commit)
        }
    }

    /// Opens or closes a commit as ← and → do; false if it was already so.
    func setExpanded(_ commit: GitCommit, _ expanded: Bool) -> Bool {
        guard expandedCommits.contains(commit.hash) != expanded else { return false }
        toggleExpanded(commit)
        return true
    }

    func expand(_ commit: GitCommit) {
        expandedCommits.insert(commit.hash)
        guard commitFiles[commit.hash] == nil else { return }
        commitFilesFailed.remove(commit.hash)
        let root = rootURL
        let hash = commit.hash
        Task { [weak self] in
            let files = await Task.detached(priority: .userInitiated) { GitHistory.files(of: hash, root: root) }.value
            // A failed read is not kept as "no files": collapsing and opening the commit again asks again.
            if let files { self?.commitFiles[hash] = files } else { self?.commitFilesFailed.insert(hash) }
        }
    }

    /// The commits only change when HEAD moves, and which of them are unpushed
    /// when the branch gets further ahead of its upstream or less far.
    private func reloadHistoryIfNeeded() {
        let branch = snapshot?.branch
        let key = HistoryKey(
            head: branch?.head, upstream: branch?.upstream, ahead: branch?.ahead, limit: historyLimit, file: historyFile
        )
        guard key != historyKey else { return }
        historyKey = key
        historyTask?.cancel()
        guard key.head != nil else {
            history = []
            lastCommits = []
            return
        }
        let root = rootURL
        let limit = historyLimit
        let isAhead = (key.ahead ?? 0) > 0
        let file = historyFile
        historyTask = Task { [weak self] in
            let (commits, last) = await Task.detached(priority: .utility) {
                let commits = GitHistory.load(root: root, limit: limit, markingUnpushed: isAhead, file: file)
                // One file's commits say nothing of where the branch is.
                let last = file == nil ? Array(commits.prefix(2))
                    : GitHistory.load(root: root, limit: 2, markingUnpushed: isAhead)
                return (commits, last)
            }.value
            guard let self, !Task.isCancelled, self.historyKey == key else { return }
            if last != self.lastCommits { self.lastCommits = last }
            if commits != self.history { self.history = commits }
        }
    }

    // MARK: Staging

    func stage(_ changes: [GitChange]) {
        guard !changes.isEmpty else { return }
        perform(.stage(changes.map(\.path)), as: .staging, failure: "Couldn’t stage the changes.")
    }

    func unstage(_ changes: [GitChange]) {
        guard !changes.isEmpty, let snapshot else { return }
        // A renamed file is two changes in the index: one at each path.
        let paths = changes.flatMap { change in
            [change.path] + (change.status == .renamed ? [snapshot.renamedFrom[change.path]].compactMap(\.self) : [])
        }
        perform(
            .unstage(paths, hasCommits: snapshot.branch.hasCommits),
            as: .staging, failure: "Couldn’t unstage the changes."
        )
    }

    /// Stages or unstages one change in a file: `content` is what the index is to
    /// hold for it afterwards.
    func setIndexContent(of path: String, to content: Data) {
        perform(.setIndexContent(path: path, content: content), as: .staging, failure: "Couldn’t stage the change.")
    }

    /// Undoes the unstaged edits to, and deletions of, tracked files. There is no
    /// getting them back, so the caller asks first.
    func discard(_ paths: [String], onSuccess: @escaping () -> Void) {
        guard !paths.isEmpty else { return }
        perform(.discard(paths), as: .discarding, failure: "Couldn’t discard the changes.", onSuccess: onSuccess)
    }

    // MARK: Merge or rebase in progress

    /// Whether a merge or rebase can go on: its conflicts are settled and staged, outside the project folder too.
    var canContinuePending: Bool {
        guard let snapshot, isIdle, snapshot.pending != nil else { return false }
        return snapshot.allConflicts == 0
    }

    /// Finishes the merge, or takes the rebase to its next stop or its end.
    func continuePending() {
        guard canContinuePending, let kind = snapshot?.pending?.kind else { return }
        perform(.continuePending(kind), as: .continuing, failure: "Couldn’t finish the \(kind.command).")
    }

    /// Calls it off. What was settled so far is lost, so the caller asks first.
    func abortPending(onSuccess: @escaping () -> Void) {
        // perform says git is busy if something began while the confirmation was up (#87).
        guard let kind = snapshot?.pending?.kind else { return }
        perform(.abortPending(kind), as: .aborting, failure: "Couldn’t abort the \(kind.command).", onSuccess: onSuccess)
    }

    // MARK: Stashes

    var canStash: Bool {
        guard let snapshot, isIdle, snapshot.branch.hasCommits else { return false }
        return !snapshot.staged.isEmpty || !snapshot.unstaged.isEmpty
    }

    /// Puts every change aside, under `message` if there is one.
    func stash(message: String) {
        guard startable(canStash) else { return }
        let message = message.trimmingCharacters(in: .whitespacesAndNewlines)
        perform(.stash(message: message.isEmpty ? nil : message), as: .stashing, failure: "Couldn’t stash the changes.")
    }

    /// Brings a stash's changes back. `keeping` leaves the stash in the list.
    func apply(_ stash: GitStash, keeping: Bool) {
        perform(
            keeping ? .applyStash(hash: stash.commit.hash) : .popStash(stash),
            as: .stashing, failure: "Couldn’t apply the stash."
        )
    }

    /// Deletes a stash for good, so the caller asks first.
    func drop(_ stash: GitStash) {
        perform(.dropStash(stash), as: .stashing, failure: "Couldn’t drop the stash.")
    }

    // MARK: Commit

    /// Whether `commit()` takes every change in the project: nothing is staged, as
    /// when the index is left alone.
    var commitsAllChanges: Bool {
        guard let snapshot else { return false }
        return snapshot.staged.isEmpty && snapshot.stagedElsewhere == 0
    }

    /// Not while a file is in conflict: committing everything would stage it as
    /// it is, markers and all, and git would take the conflict as settled. Nor in
    /// a paused rebase: Continue commits the step with its own message and author,
    /// where a commit here would take the field's message instead (#100). A conflict outside the project folder
    /// counts too: git refuses the commit until it is settled (#135).
    var canCommit: Bool {
        guard let snapshot, isIdle, snapshot.allConflicts == 0, snapshot.pending?.kind != .rebase else { return false }
        let hasChanges = !snapshot.staged.isEmpty || !snapshot.unstaged.isEmpty || snapshot.stagedElsewhere > 0
        return hasChanges && !commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Commits what is staged, or every change when nothing is.
    func commit() {
        guard startable(canCommit) else { return }
        let message = commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        perform(
            .commit(message: message, stagingAll: commitsAllChanges),
            as: .committing, failure: "Couldn’t commit."
        ) { [weak self] in
            // Unless a new message was begun while the hooks ran.
            if self?.commitMessage.trimmingCharacters(in: .whitespacesAndNewlines) == message {
                self?.commitMessage = ""
            }
        }
    }

    /// One question at a time: the pushed-commit check and its sheet (D12), and the leaving-commits one (D1).
    @ObservationIgnored private let confirmGate = GitConfirmGate()
    /// A check or its sheet is open: Switch Branch… and every other operation wait (`isIdle`).
    private(set) var isConfirming = false

    func beginConfirm() -> Bool {
        guard confirmGate.begin() else { return false }
        isConfirming = true
        return true
    }

    func endConfirm() {
        confirmGate.end()
        isConfirming = false
    }

    /// Whether `commit` is on a remote, read from the remote-tracking refs now.
    func pushedCheck(of commit: CommitID) async -> PushedCheck {
        let root = rootURL
        let upstream = snapshot?.branch.upstream
        return await Task.detached(priority: .userInitiated) {
            GitRunner.pushedCheck(of: commit, upstream: upstream, in: root)
        }.value
    }

    /// The commit the panel shows as the last one is the one HEAD is at: the history is read after HEAD moves, so
    /// for a moment after a commit made in a terminal it is not (D11). Undo and Amend act on that commit only.
    private var showsHead: Bool {
        guard let head = snapshot?.branch.head else { return false }
        return lastCommits.first?.hash == head
    }

    var canAmend: Bool {
        guard let snapshot, isIdle, snapshot.pending == nil, showsHead else { return false }
        return !snapshot.staged.isEmpty || !commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Adds what is staged to the last commit, and gives it the message in the
    /// field if there is one. `checked` is the commit the pushed check read, which
    /// is the one amended: the history may have moved on to a newer HEAD while its
    /// sheet was up, and that one was never checked (#100).
    func amend(checked: GitCommit? = nil) {
        guard startable(canAmend), let commit = checked ?? lastCommits.first, let shown = CommitID(commit.hash) else { return }
        let message = commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        perform(
            .amend(message: message.isEmpty ? nil : message, expecting: shown), as: .committing,
            failure: "Couldn’t amend the commit.", shown: commit
        ) { [weak self] in
            if self?.commitMessage.trimmingCharacters(in: .whitespacesAndNewlines) == message { self?.commitMessage = "" }
        }
    }

    /// The first commit of a repository has nothing before it to go back to.
    var canUndoCommit: Bool {
        isIdle && snapshot?.pending == nil && lastCommits.count >= 2 && showsHead
    }

    /// Takes the last commit back: its changes are staged again, and its message
    /// is in the field unless another has been begun. `checked` as for `amend`.
    func undoLastCommit(checked: GitCommit? = nil) {
        guard startable(canUndoCommit), let commit = checked ?? lastCommits.first, let shown = CommitID(commit.hash) else { return }
        perform(.undoLastCommit(expecting: shown), as: .committing, failure: "Couldn’t undo the commit.", shown: commit) { [weak self] in
            guard let self, self.commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            self.commitMessage = commit.body.isEmpty ? commit.subject : commit.subject + "\n\n" + commit.body
        }
    }

    // MARK: Push

    var canPush: Bool { isIdle && snapshot?.branch.canPush == true }

    func push() {
        guard startable(canPush), let branch = snapshot?.branch, let name = branch.name else { return }
        var publishing: (remote: String, branch: String)?
        if branch.upstream == nil {
            guard let remote = branch.remote else { return }
            publishing = (remote, name)
        }
        perform(.push(publishing: publishing), as: .pushing, failure: "Couldn’t push “\(name)”.")
    }

    // MARK: Fetch and pull

    var canFetch: Bool { isIdle && snapshot?.branch.canFetch == true }

    /// Asks the remote what's new, which is what tells how far behind the branch is.
    func fetch() {
        guard canFetch, let branch = snapshot?.branch else { return }
        perform(.fetch(remote: branch.upstream == nil ? branch.remote : nil), as: .fetching, failure: "Couldn’t fetch.")
    }

    var canPull: Bool { isIdle && snapshot?.branch.canPull == true }

    func pull() {
        guard startable(canPull), let name = snapshot?.branch.name else { return }
        perform(.pull, as: .pulling, failure: "Couldn’t pull “\(name)”.")
    }

    // MARK: Branches

    /// What the sheet that asks before leaving commits behind shows, and what each of its buttons does (D1).
    struct LeavingCommits {
        let title: String
        let text: String
        let head: CommitID
        /// The local branches when the sheet was asked for.
        let branchNames: Set<String>
        /// Makes a branch at HEAD, then switches.
        let createBranch: (String) -> Void
        let switchAnyway: () -> Void
        /// Cancel or Escape.
        let dismiss: () -> Void

        /// Why `name` can't be the new branch's, or nil. git refuses a name a branch has, and the switch would then
        /// have to be asked for again (#100).
        func nameProblem(_ name: String) -> String? {
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            return branchNames.contains(name) ? "A branch named “\(name)” already exists." : nil
        }
    }

    @ObservationIgnored var onLeavingCommits: ((LeavingCommits) -> Void)?

    /// Checks out a local branch. git refuses when that would overwrite
    /// uncommitted changes, and says which.
    func switchTo(_ branch: String) {
        guard branch != snapshot?.branch.name else { return }
        leaving(to: branch) { [weak self] head in
            self?.perform(.switchTo(branch, leaving: head), as: .switching, failure: "Couldn’t switch to “\(branch)”.")
        }
    }

    /// Checks out a remote's branch ("origin/topic") as a new local one that tracks it.
    func track(_ remoteBranch: String) {
        leaving(to: remoteBranch) { [weak self] head in
            self?.perform(.track(remoteBranch, leaving: head), as: .switching, failure: "Couldn’t switch to “\(remoteBranch)”.")
        }
    }

    /// From a detached HEAD, asks first when the commits there are on no branch, tag or remote; fails closed. `start`
    /// gets the HEAD the switch must still find, or nil from a branch.
    private func leaving(to target: String, then start: @escaping (CommitID?) -> Void) {
        guard GitRunner.needsOrphanCheck(snapshot), let head = snapshot?.branch.head.flatMap({ CommitID($0) }) else {
            start(nil)
            return
        }
        guard beginConfirm() else {
            reportBusy()
            return
        }
        let root = rootURL
        Task { [weak self] in
            let check = await Task.detached(priority: .userInitiated) { GitRunner.orphanCheck(of: head, in: root) }.value
            guard let self else { return }
            if case .count(0) = check {
                self.endConfirm()
                start(head)
            } else if case .untrusted(let message) = check {
                self.endConfirm()
                self.onFailure?(Failure(title: "Couldn’t switch to “\(target)”.", details: message))
            } else if let present = self.onLeavingCommits {
                let words = GitRunner.leaveWords(check, head: head, target: target)
                present(LeavingCommits(
                    title: words.title, text: words.text, head: head, branchNames: Set(self.snapshot?.localBranches ?? []),
                    createBranch: { [weak self] name in
                        self?.endConfirm()
                        self?.perform(.branchAt(name, head), as: .switching, failure: "Couldn’t create the branch “\(name)”.") {
                            start(head)
                        }
                    },
                    switchAnyway: { [weak self] in
                        self?.endConfirm()
                        start(head)
                    },
                    dismiss: { [weak self] in self?.endConfirm() }
                ))
            } else {
                self.endConfirm()
            }
        }
    }

    /// Starts a branch here and switches to it.
    func createBranch(_ name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        perform(.create(name), as: .switching, failure: "Couldn’t create the branch “\(name)”.")
    }

    /// Deletes a local branch, which the caller asks about first. Without `force`,
    /// git refuses one whose commits aren't merged anywhere.
    func deleteBranch(_ name: String, force: Bool) {
        perform(.deleteBranch(name, force: force), as: .switching, failure: "Couldn’t delete the branch “\(name)”.")
    }

    func renameBranch(_ name: String, to newName: String) {
        let newName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty, newName != name else { return }
        perform(.renameBranch(name, to: newName), as: .switching, failure: "Couldn’t rename the branch “\(name)”.")
    }

    /// Merges a branch into the current one. Conflicts leave the merge in
    /// progress, for the panel's banner to continue or abort.
    func merge(_ name: String) {
        perform(.merge(name), as: .switching, failure: "Couldn’t finish merging “\(name)”.")
    }

    /// Runs `operation` off the main actor and then reads the status again, so the
    /// panel shows the result as soon as it's no longer busy. `shown` is the commit
    /// the panel showed as the last one, named if HEAD turns out to have moved.
    private func perform(
        _ operation: GitOperation, as activity: Activity, failure title: String, reportsFailure: Bool = true,
        shown: GitCommit? = nil, onSuccess: (() -> Void)? = nil
    ) {
        guard isIdle else {
            // Not dropped without a word: this was asked for, perhaps from the
            // menu bar while a sheet was up or something else ran.
            if reportsFailure { reportBusy() }
            return
        }
        let root = rootURL
        let cancellation = GitCancellation()
        running = Running(activity: activity, startedAt: Date(), phase: .running, cancellation: cancellation)
        let shown = shown ?? lastCommits.first
        // Fetch, Pull and Push don't wait for the periodic fetch: it is stopped, the same way (D14).
        let quiet = activity == .fetching || activity == .pulling || activity == .pushing ? quietFetchTask : nil
        if quiet != nil { quietFetchCancellation?.cancel() }
        Task { [weak self] in
            await quiet?.value
            let model = self
            let (result, snapshot) = await Task.detached(priority: .userInitiated) {
                let result = GitRunner.run(operation, in: root, cancellation: cancellation) { phase in
                    // Stopping is the panel's own word, set when Cancel is pressed.
                    guard phase != .stopping else { return }
                    Task { @MainActor in
                        if model?.running?.phase != .stopping { model?.running?.phase = phase }
                    }
                }
                return (result, GitStatus.load(root: root))
            }.value
            guard let self else { return }
            // The snapshot can come out the same after a real change: a file that
            // was partly staged still is with more of it staged. Whoever shows
            // what's in the index has to look again all the same.
            if !self.apply(snapshot) { self.onChange?() }
            self.running = nil
            switch result {
            case .succeeded:
                onSuccess?()
            case .failed(let output):
                // Called off, it didn't fail: there's nothing to tell.
                guard reportsFailure, !cancellation.isCancelled else { break }
                // Stopped for conflicts is where a merge is meant to pause, not a failure (#100).
                if let stop = GitRunner.conflictStop(operation, after: snapshot, output: output) {
                    self.onFailure?(Failure(title: stop.title, details: stop.text))
                } else {
                    self.onFailure?(Failure(title: title, details: output))
                }
            case .headMoved(let expected, let found):
                let subject = shown?.hash == expected.hash ? shown?.subject : nil
                let words = GitRunner.headMovedWords(shown: subject, expected: expected, found: found, action: operation.headMovedAction)
                self.onFailure?(Failure(title: words.title, details: words.text))
            case .landedUnknown(let found):
                let words = GitRunner.landedUnknownWords(found: found, action: operation.headMovedAction)
                self.onFailure?(Failure(title: words.title, details: words.text))
            case .cancelled(let state, let lockLeft):
                self.report(state, lockLeft: lockLeft, after: operation, head: snapshot?.branch.head)
            }
            // What a refresh already under way read may be from before this.
            self.refresh()
        }
    }
}
