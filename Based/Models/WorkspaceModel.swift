import AppKit
import Foundation
import Observation
import SwiftUI

/// State for one open project window: the explorer tree and the open editor tabs.
@Observable
final class WorkspaceModel {
    /// What the window is for.
    enum Kind: Equatable {
        /// A folder: the tree, Quick Open, search, git and the saved session of that folder.
        case project
        /// Markdown or HTML files from one folder opened from outside (Finder, `open`), shown as previews with
        /// the sidebar hidden and no terminal. Its root is the project the first file belongs to, as for any file
        /// opened from outside, but it keeps no session and isn't a recent project, so it never changes how that
        /// project opens. The URL is its first file.
        case reader(URL)
        /// New Window (⇧⌘N): untitled tabs and no folder, as a new Sublime Text window. Its `rootURL` is a path
        /// that does not exist, only there to be a root: nothing indexes, watches or runs git on it. The first
        /// save turns the window into a project window (`promoteScratch` in `WorkspaceWindow`).
        case scratch
    }

    let kind: Kind
    let rootURL: URL
    /// This window's Markdown preview theme, font, size and width (the preview's Aa menu; #124).
    let reading: ReadingStyle
    let root: FileNode
    var readerFile: URL? {
        if case .reader(let file) = kind { file } else { nil }
    }
    var isReader: Bool { readerFile != nil }
    var isScratch: Bool { kind == .scratch }
    /// A window with no folder to remember a session or a frame for.
    private var keepsNoSession: Bool { kind != .project }

    /// Set by the window of a scratch workspace: runs once the first tab is saved to `file`.
    @ObservationIgnored var promoteScratch: ((URL) -> Void)?
    /// Opens a folder in a scratch window, which becomes that folder's project window (`WorkspaceWindow`).
    @ObservationIgnored var openFolderInScratch: ((URL) -> Void)?

    /// Open Folder in a scratch window's sidebar: the folder panel, then this window becomes the folder's.
    func chooseFolderForScratch() {
        guard isScratch else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Open"
        panel.message = "Choose a folder to open in this window"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        openFolderInScratch?(folder)
    }
    /// A scratch window that became a project keeps the frame it had, not the one this folder was last at.
    @ObservationIgnored var keepsWindowFrame = false

    var selection: URL?
    /// The last file asked to be shown in the tree; `revealCount` changes on every
    /// request so the tree scrolls even when the same file is revealed twice.
    private(set) var revealedURL: URL?
    private(set) var revealCount = 0
    /// The row the keys passed over in the tree, for a click on it.
    @ObservationIgnored private var treeSelection = TreeSelection()
    var isSidebarVisible = true
    /// This window's sidebar width, saved with the project's session. A new window starts at the width last set in
    /// any window (`WorkspaceLayout.lastSidebarWidthKey`).
    var sidebarWidth = UserDefaults.standard.object(forKey: WorkspaceLayout.lastSidebarWidthKey) as? Double ?? 260 {
        didSet { if sidebarWidth != oldValue { scheduleSessionSave() } }
    }
    /// What the sidebar shows: the file tree, Find in Project or the changed files.
    var sidebarMode: SidebarMode = .explorer
    private var isSearchShown: Bool { isSidebarVisible && sidebarMode == .search }
    var isRightSidebarVisible = false
    /// What the right sidebar shows about the file in the focused pane.
    var rightSidebarMode: RightSidebarMode = .outline
    /// As `sidebarWidth`.
    var rightSidebarWidth = UserDefaults.standard.object(forKey: WorkspaceLayout.lastRightSidebarWidthKey) as? Double ?? 260 {
        didSet { if rightSidebarWidth != oldValue { scheduleSessionSave() } }
    }
    /// Goes up when the project is read from disk again, for what the File Info shows
    /// that no open tab keeps track of: a file's tags, or who may write to it.
    private(set) var refreshCount = 0
    let search: ProjectSearchModel
    /// The project's git status: the badges on the tree's rows and the Changes list.
    let git: GitModel
    /// A rename or new file/folder name being typed in the tree.
    var treeEdit: TreeEdit?

    /// Text in the explorer's filter field; the tree shows only matching names.
    var treeFilter = "" {
        didSet { if treeFilter != oldValue { scheduleTreeFilter() } }
    }
    /// Project-relative paths the filtered tree shows; `nil` when not filtering.
    private(set) var treeFilterResult: TreeFilter.Result?
    /// The project folder was moved or deleted since it was opened, so the tree is empty. The window stays
    /// open, and the tree comes back if the folder does.
    private(set) var isRootMissing = false
    /// Where in the sidebar the keyboard should go next (⌥⌘J, ⇧⌘F, ⇧⌘E).
    enum SidebarFocus {
        case filter, search, tree
        /// Find in Project's Replace field.
        case replace
        /// Source Control's commit message.
        case commit
        /// Source Control's list of changes, stashes and history.
        case changes
        /// The right sidebar, whichever part it shows.
        case right
    }
    /// Bumped with each request, for views that are already there.
    var sidebarFocusRequest = 0
    /// Kept until its view takes it: with the sidebar hidden, or in the other mode, the view
    /// does not exist yet when the shortcut asks, so it takes the request when it appears.
    @ObservationIgnored private var pendingSidebarFocus: SidebarFocus?
    /// The pages links were followed from (#147).
    @ObservationIgnored private var trail = ReadingTrail<ReadingPlace>()
    /// The page a link is being followed from, until it has led somewhere.
    @ObservationIgnored private var pageLeft: ReadingPlace?
    @ObservationIgnored private var treeFilterItems: ProjectFileIndex.Listing?
    @ObservationIgnored private var treeFilterTask: Task<Void, Never>?
    private(set) var isQuickOpenVisible = false
    private(set) var isCommandPaletteVisible = false
    let commandPalette = CommandPaletteModel()
    /// What had the keyboard before Quick Open, the palette or Move… opened, to give it back; the palette then runs its
    /// command there.
    @ObservationIgnored private weak var responderBeforePanel: NSResponder?
    let quickOpen: QuickOpenModel
    private(set) var isMovePickerVisible = false
    let movePicker: MovePickerModel
    /// The item the File menu's file commands act on, fixed when the palette opens: the palette takes the keyboard
    /// from the tree, so asking later would not know which of the tree or the tab it came from.
    @ObservationIgnored private var paletteFileTarget = FileTarget(item: nil)
    @ObservationIgnored private var isRunningFromPalette = false
    /// The file or folder dragged from this tree while the drag lasts, and the folder it is over (for the
    /// highlight). Only a drag that started here is accepted as a move.
    @ObservationIgnored var treeDragURL: URL?
    var dropTargetFolder: URL?
    /// How the editor area is divided into panes. Each pane has its own tabs, and
    /// a text file can have a tab in several of them.
    private(set) var layout = PaneLayout() {
        didSet {
            scheduleSessionSave()
            // A pane or divider that's gone no longer keeps the window from moving.
            windowHolds.prune(for: layout)
            window?.isMovable = windowHolds.isEmpty
        }
    }
    private var paneTabs: [PaneLayout.PaneID: PaneTabs] = [:] {
        didSet {
            scheduleSessionSave()
            // A pane that lost a file's tab has no more use for its editor on it.
            for (url, buffer) in buffers { buffer.keepEditors(in: panes(holding: url)) }
            showPreferredViews()
            // A tab opened, closed, saved under a new name or renamed: its copy follows at once.
            scheduleBackup(soon: true)
        }
    }
    /// The pane that menu commands act on and files open in: the one last clicked
    /// or typed in. Starts as the layout's only pane.
    private(set) var focusedPane: PaneLayout.PaneID = 0 {
        didSet { scheduleSessionSave() }
    }
    /// The pane a tab being dragged would move to if dropped now.
    var tabDropPane: PaneLayout.PaneID?
    /// The room the panes and the terminal share, which the view reports: what
    /// there is to split.
    @ObservationIgnored var editorAreaSize: CGSize = .zero
    private(set) var buffers: [URL: EditorBuffer] = [:]

    /// The project's terminals, in the order of their tabs. They keep running while
    /// their card is hidden.
    private(set) var terminals: [TerminalSession] = []
    /// The terminal the card shows: one of `terminals`, as long as there are any.
    private(set) var terminal: TerminalSession?
    private(set) var isTerminalVisible = false

    /// The project's window, to bring forward when a file is opened in it from outside.
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored private var isAccessingScope: Bool
    @ObservationIgnored private var watcher: ProjectWatcher?
    @ObservationIgnored private var terminationObserver: NSObjectProtocol?
    @ObservationIgnored private var resignActiveObserver: NSObjectProtocol?
    @ObservationIgnored private var isRestoringSession = false
    @ObservationIgnored private var sessionSaveTask: Task<Void, Never>?
    @ObservationIgnored private var wikiLinkTask: Task<Void, Never>?
    /// Where the last Save As put its file, for closing a tab that was saved on the way.
    @ObservationIgnored private var savedAsURL: URL?

    var name: String { isScratch ? "Untitled" : root.name }

    /// The open files, pane by pane in reading order; one that several panes have
    /// a tab for is here once.
    var openTabs: [URL] {
        var seen = Set<URL>()
        return layout.panes.flatMap { tabs(in: $0) }.filter { seen.insert($0).inserted }
    }

    /// The tab the focused pane shows.
    var activeTab: URL? {
        paneTabs[focusedPane]?.active
    }

    /// Each project's window, and each reader file's, reopens at its own last size and place. Based saves the frame
    /// itself, under a key for that folder or file: SwiftUI owns the window's autosave name and kept the default.
    /// Only a first window takes the default size (`BasedApp.placement`).
    private var frameKey: String {
        "windowFrame " + (readerFile.map { "reader \($0.path(percentEncoded: false))" }
            ?? "project \(rootURL.path(percentEncoded: false))")
    }

    func restoreFrame(of window: NSWindow) {
        guard !isScratch, !keepsWindowFrame, let saved = UserDefaults.standard.string(forKey: frameKey) else { return }
        window.setFrame(from: saved)
    }

    func saveFrame(of window: NSWindow) {
        guard !isScratch else { return }
        UserDefaults.standard.set(window.frameDescriptor, forKey: frameKey)
    }

    var activeBuffer: EditorBuffer? {
        activeTab.flatMap { buffers[$0] }
    }

    var hasUnsavedChanges: Bool {
        buffers.values.contains { $0.needsSaving }
    }

    /// A terminal has a program running in front of its shell, which closing the window or quitting would end (#103).
    var hasRunningTerminalJob: Bool {
        terminals.contains { $0.hasRunningJob }
    }

    /// Closing the window or quitting has something to ask about: unsaved files or running terminal programs.
    var needsClosingConfirmation: Bool {
        hasUnsavedChanges || hasRunningTerminalJob
    }

    /// A scratch window's model (see `Kind.scratch`): one empty untitled tab, the sidebar hidden.
    static func scratch() -> WorkspaceModel {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "ac.based.scratch/\(UUID().uuidString)", directoryHint: .isDirectory)
        let model = WorkspaceModel(rootURL: root, kind: .scratch)
        model.newUntitledFile()
        return model
    }

    /// `restoresSession: false` for a project window that takes tabs from somewhere else (a scratch window
    /// that was saved into this folder).
    /// `reading`: the window's reading choices to start from, by default those for a new window (View › Reading).
    init(rootURL: URL, kind: Kind = .project, restoresSession: Bool = true,
         reading: ReadingChoices = EditorSettings.shared.readingDefaults) {
        self.rootURL = rootURL
        self.kind = kind
        self.reading = ReadingStyle(reading)
        if kind != .project { isSidebarVisible = false }
        // A scratch root does not exist: no scope to take, no folder to read or watch.
        self.isAccessingScope = kind == .scratch ? false : rootURL.startAccessingSecurityScopedResource()
        self.root = FileNode(root: rootURL)
        self.quickOpen = QuickOpenModel(rootURL: rootURL)
        self.movePicker = MovePickerModel(rootURL: rootURL)
        self.search = ProjectSearchModel(rootURL: rootURL)
        self.git = GitModel(rootURL: rootURL, isActive: kind != .scratch, fetchesQuietly: kind == .project)
        root.isExpanded = true
        root.loadChildrenIfNeeded()
        search.unsavedTexts = { [weak self] in
            guard let self else { return [:] }
            var texts: [URL: String] = [:]
            for (url, buffer) in self.buffers where buffer.isDirty && !buffer.isUntitled {
                texts[url] = buffer.textController?.textView.string
            }
            return texts
        }
        // Keep the tree and open files in step with changes made by other apps.
        if kind != .scratch {
            watcher = ProjectWatcher(url: rootURL) { [weak self] change in
                self?.filesChanged(change)
            } onGitChange: { [weak self] in
                self?.filesChanged(ProjectChange(isGit: true))
            }
        }
        git.onChange = { [weak self] in
            guard let self else { return }
            self.refreshShownChanges()
            // The button that leaves the Changes list goes away with the repository.
            if !self.git.isRepository, self.sidebarMode == .changes { self.sidebarMode = .explorer }
        }
        git.onFailure = { [weak self] failure in
            self?.present(failure)
        }
        git.onCancelled = { [weak self] report in self?.presentCancelled(report) }
        git.onLeavingCommits = { [weak self] leaving in self?.presentLeavingCommits(leaving) }
        git.workspaceDrop = { [weak self] stash in self?.dropStash(stash) }
        if kind == .project, restoresSession { restoreSession() }
        // Not in a window taking a scratch window's tabs: the tabs it takes would replace the ones put back.
        if kind == .project, restoresSession { restoreBackups() }
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveSession() }
        }
        // Switching to another app is when a Mac is most often put to sleep or loses power: the copies are written now.
        if kind == .project {
            resignActiveObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { _ = self?.syncBackups() }
            }
        }
    }

    func close() {
        saveSession()
        settleBackups()
        if let resignActiveObserver {
            NotificationCenter.default.removeObserver(resignActiveObserver)
            self.resignActiveObserver = nil
        }
        for url in openTabs { CLIBridge.shared.tabClosed(url) }
        // A video left playing would still be heard with its window gone.
        for buffer in buffers.values { buffer.pausePlayback() }
        if let terminationObserver {
            NotificationCenter.default.removeObserver(terminationObserver)
            self.terminationObserver = nil
        }
        replaceTask?.cancel()
        wikiLinkTask?.cancel()
        watcher?.stop()
        watcher = nil
        git.stop()
        for terminal in terminals { terminal.close() }
        terminals = []
        terminal = nil
        if isAccessingScope {
            rootURL.stopAccessingSecurityScopedResource()
            isAccessingScope = false
        }
    }

    // MARK: Explorer

    /// What moved the tree's selection.
    enum SelectionSource {
        /// ↑ / ↓ or typing a name in the list, ⌃N / ⌃P, or ↑ / ↓ in the Filter field.
        case keyboard
        case click
        /// A click with ⌥ and no other modifier, which opens a file in a new pane once the button comes up.
        case optionClick
        /// Not the list itself: another tab was selected, or a file revealed.
        case elsewhere
    }

    func handleSelectionChange(from source: SelectionSource) {
        guard let url = selection else {
            treeSelection.reset()
            return
        }
        // A key that changed the selection from outside the tree (a tab chosen, a file revealed) asked for nothing
        // in it.
        if source == .elsewhere, EditorFocus.isKeyboardEvent {
            treeSelection.reset()
            return
        }
        switch treeSelection.select(
            url, withKeyboard: source == .keyboard, previewsFiles: EditorSettings.shared.previewsFilesWithArrowKeys,
            opensInNewPane: source == .optionClick
        ) {
        case .toggleFolder:
            if let node = node(for: url) { toggleExpansion(of: node) }
        case .openFile:
            // The selection following the active tab isn't a request for the file.
            if source != .elsewhere || url != activeTab { open(url) }
        case .showFile:
            open(url, isPassing: true)
        case nil:
            break
        }
    }

    /// A click on a row of the tree. Most only select it; on the row the keys went to, which is selected already,
    /// it does what selecting it with a click does.
    func treeRowWasClicked(_ url: URL) {
        guard selection == url else { return }
        keepTab(url, in: focusedPane)
        guard treeSelection.passedRow == url else { return }
        let node = url.hasDirectoryPath ? node(for: url) : nil
        let wasExpanded = node?.isExpanded
        // Once the click has been through the list: on the folder's chevron, it has toggled the folder by then.
        DispatchQueue.main.async { [self] in
            guard selection == url else { return }
            switch treeSelection.click(url) {
            case .toggleFolder:
                if let node, node.isExpanded == wasExpanded { toggleExpansion(of: node) }
            case .openFile:
                open(url)
                // A file the keys showed already: no new editor appears to take the keyboard.
                focusEditor()
            case .showFile, nil:
                break
            }
        }
    }

    func toggleExpansion(of node: FileNode) {
        withAnimation(.snappy(duration: 0.2)) { node.isExpanded.toggle() }
    }

    /// Expands or collapses the selected folder; returns `false` if nothing changed.
    func setSelectedFolderExpanded(_ expanded: Bool) -> Bool {
        guard let url = selection, url.hasDirectoryPath, let node = node(for: url),
              node.isExpanded != expanded else { return false }
        toggleExpansion(of: node)
        return true
    }

    func toggleSidebar() {
        // Hiding takes away the view that has the keyboard (the tree, Open Folder), and then no view would have it
        // until a click: it goes back to what the focused pane shows.
        let hadKeyboard = isSidebarVisible && isSidebarFocused
        withAnimation(.snappy) { isSidebarVisible.toggle() }
        if isSearchShown { search.refreshIfStale() }
        // A scratch window's sidebar is one button, Open Folder: the keyboard goes to it.
        if isScratch, isSidebarVisible { requestSidebarFocus(.tree) }
        if hadKeyboard { focusPaneContent() }
        // Its views may go before they report the keyboard leaving.
        if !isSidebarVisible {
            isTreeFocused = false; isOpenFolderFocused = false; isSidebarFieldFocused = false; isSidebarListFocused = false
        }
    }

    // MARK: Right sidebar

    enum RightSidebarMode: String {
        case outline, info
    }

    /// The right sidebar has the keyboard.
    @ObservationIgnored var isRightSidebarFocused = false

    /// The Right Sidebar, Outline and File Info commands: shows the sidebar, with `mode` in it unless it's to stay as
    /// it is, and puts the keyboard there. From there, hides it and goes back to the editor, as ⌃` does from the terminal.
    func toggleRightSidebar(_ mode: RightSidebarMode? = nil) {
        if isRightSidebarVisible, isRightSidebarFocused, mode == nil || mode == rightSidebarMode {
            hideRightSidebar()
        } else {
            showRightSidebar(mode ?? rightSidebarMode)
        }
    }

    func showRightSidebar(_ mode: RightSidebarMode) {
        rightSidebarMode = mode
        if !isRightSidebarVisible {
            withAnimation(.snappy) { isRightSidebarVisible = true }
        }
        requestSidebarFocus(.right)
    }

    func hideRightSidebar() {
        guard isRightSidebarVisible else { return }
        let hadKeyboard = isRightSidebarFocused
        withAnimation(.snappy) { isRightSidebarVisible = false }
        isRightSidebarFocused = false
        if hadKeyboard { focusPaneContent() }
    }

    /// Goes to something in the outline, in what the focused pane shows of the file:
    /// its text, its preview, or both. The keyboard goes there too.
    func goToOutlineItem(_ item: OutlineItem, in buffer: EditorBuffer) {
        guard buffer === activeBuffer, let controller = buffer.textController else { return }
        if buffer.previewFormat == .markdown, viewMode(of: buffer, in: focusedPane) == .preview,
           !showsChanges(buffer, in: focusedPane) {
            // The cursor goes along, for the outline to show where that is, and for
            // the text to be there when it's gone back to.
            controller.restorePosition(cursor: controller.offset(ofLine: item.line), topLine: item.line)
            buffer.preview?.scroll(toLine: item.line)
            focusPaneContent()
            return
        }
        showText(of: buffer)
        // Beside the text, it follows there only if the heading isn't folded away.
        if buffer.previewFormat == .markdown { buffer.preview?.revealHeading(atLine: item.line) }
        DispatchQueue.main.async { controller.goToSection(atLine: item.line) }
    }

    // MARK: Terminal

    /// ⌃`: shows the terminal and gives it the keyboard. From the terminal, hides it
    /// and goes back to the editor.
    func toggleTerminal() {
        if isTerminalVisible, terminal?.isFocused == true {
            hideTerminal()
        } else {
            showTerminal()
        }
    }

    func showTerminal() {
        guard !isReader else { return }
        let terminal = terminal ?? makeTerminal()
        if !isTerminalVisible {
            withAnimation(.snappy(duration: 0.2)) { isTerminalVisible = true }
        }
        terminal.view.focus()
    }

    /// Hides the card. The shells and whatever runs in them carry on.
    func hideTerminal() {
        guard isTerminalVisible else { return }
        let hadFocus = terminal?.isFocused == true
        withAnimation(.snappy(duration: 0.2)) { isTerminalVisible = false }
        if hadFocus { focusEditor() }
    }

    /// New Terminal (⌃⇧`): another shell, in a tab after the ones there are.
    func newTerminal() {
        guard !isReader else { return }
        makeTerminal()
        showTerminal()
    }

    /// Brings a terminal's tab forward and gives it the keyboard.
    func selectTerminal(_ terminal: TerminalSession) {
        guard terminals.contains(where: { $0 === terminal }) else { return }
        self.terminal = terminal
        showTerminal()
    }

    /// The terminal `offset` tabs along from the one that's showing, going round
    /// from either end to the other.
    func selectTerminal(offsetBy offset: Int) {
        let count = terminals.count
        guard count > 1, let index = terminals.firstIndex(where: { $0 === terminal }) else { return }
        selectTerminal(terminals[((index + offset) % count + count) % count])
    }

    /// Puts a terminal's tab at another place in the row (dragging it there).
    func moveTerminal(_ terminal: TerminalSession, to index: Int) {
        guard let current = terminals.firstIndex(where: { $0 === terminal }) else { return }
        let target = min(max(index, 0), terminals.count - 1)
        guard target != current else { return }
        var moved = terminals
        moved.remove(at: current)
        moved.insert(terminal, at: target)
        terminals = moved
    }

    /// Select Next Tab / Select Previous Tab: through the terminal's tabs when the
    /// terminal has the keyboard and others beside it, and the editor's otherwise.
    func selectTab(offsetBy offset: Int) {
        if terminals.count > 1, isTerminalVisible, terminal?.isFocused == true {
            selectTerminal(offsetBy: offset)
        } else {
            activateTab(offsetBy: offset)
        }
    }

    /// Select Tab 1 to 8 and Select Last Tab (9), as in browsers: the focused pane's tab at that place, and
    /// the keyboard in it. A number past the last tab does nothing.
    func selectTab(number: Int) {
        let tabs = tabs(in: focusedPane)
        guard let url = number >= 9 ? tabs.last : tabs.indices.contains(number - 1) ? tabs[number - 1] : nil else { return }
        EditorFocus.grantNext()
        activate(url)
        focusEditor()
    }

    /// Whether Select Next Tab and Select Previous Tab have another tab to go to.
    var canSelectOtherTab: Bool {
        tabs(in: focusedPane).count > 1 || (terminals.count > 1 && isTerminalVisible && terminal?.isFocused == true)
    }

    /// The user closes a terminal (a key, the trash button, a tab's close): asks first, in a sheet, when a program
    /// is running in it, since the shell's end hangs up on it (a build, `ssh`, a REPL) (#103).
    func requestCloseTerminal(_ closing: TerminalSession? = nil) {
        guard let closing = closing ?? terminal else { return }
        guard closing.hasRunningJob, let window else { return closeTerminal(closing) }
        let alert = NSAlert()
        alert.messageText = "Close “\(closing.name)” and end the program running in it?"
        alert.informativeText = "The program is stopped, and what it has not saved is lost."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Close Terminal").makeDestructiveChoice()
        alert.beginSheetModal(for: window) { [weak self, weak closing] response in
            guard response == .alertSecondButtonReturn, let closing else { return }
            self?.closeTerminal(closing)
        }
    }

    /// Ends a terminal's shell and closes its tab: the one that's showing, unless
    /// another is named. Its neighbor takes its place; without one the card goes,
    /// and the next ⌃` starts a new shell.
    func closeTerminal(_ closing: TerminalSession? = nil) {
        guard let closing = closing ?? terminal,
              let index = terminals.firstIndex(where: { $0 === closing }) else { return }
        let hadFocus = closing.isFocused
        terminals.remove(at: index)
        if closing === terminal {
            terminal = terminals.isEmpty ? nil : terminals[min(index, terminals.count - 1)]
            if let terminal {
                if hadFocus { terminal.view.focus() }
            } else {
                withAnimation(.snappy(duration: 0.2)) { isTerminalVisible = false }
                if hadFocus { focusEditor() }
            }
        }
        closing.close()
    }

    /// Starts a terminal in a new last tab, and makes it the one the card shows.
    @discardableResult
    private func makeTerminal() -> TerminalSession {
        // Home for a folder the git gate refuses; the window has said why it runs no git.
        let home = URL(filePath: RealHome.path, directoryHint: .isDirectory)
        let terminal = TerminalSession(directory: isScratch ? home : Git.shellFolder(for: rootURL, home: home))
        bind(terminal)
        terminals.append(terminal)
        self.terminal = terminal
        return terminal
    }

    /// Wires a terminal's events to this window.
    private func bind(_ terminal: TerminalSession) {
        // The shell was exited, with "exit" or ⌃D.
        terminal.onExit = { [weak self, weak terminal] in
            if let terminal { self?.closeTerminal(terminal) }
        }
        // Links to files open here, like Quick Open's results.
        terminal.windowFiles = { [weak self] in
            guard let self else { return nil }
            return (rootURL, openTabs)
        }
        terminal.onOpenFile = { [weak self] file, line in
            guard let self else { return }
            // A tab opened on it while the disk was asked keeps its limits too.
            open(file.url, preferSource: line != nil, named: file.name,
                 isRestricted: file.isRestricted && buffers[file.url] == nil)
            reveal(file.url)
            if let line { goToLine(line) }
        }
    }

    func requestSidebarFocus(_ focus: SidebarFocus) {
        pendingSidebarFocus = focus
        sidebarFocusRequest += 1
    }

    /// For the view that is `focus`: `true` if a request for it is pending, which it now owns.
    /// The editor's text view lets go first; the caller focuses itself on the next pass, since
    /// SwiftUI focus set while an AppKit view holds the keyboard leaves no one typing.
    func takeSidebarFocus(_ focus: SidebarFocus) -> Bool {
        guard pendingSidebarFocus == focus else { return false }
        pendingSidebarFocus = nil
        window?.makeFirstResponder(nil)
        return true
    }

    /// The project is in a git working tree and Tower is installed: the Tower actions show.
    @ObservationIgnored private(set) lazy var isInTowerRepository = Tower.canOpen(rootURL)

    /// The tree has the keyboard: ⌘O then opens its selection instead of the Open panel.
    @ObservationIgnored var isTreeFocused = false

    /// A scratch window's Open Folder button has the keyboard.
    @ObservationIgnored var isOpenFolderFocused = false

    /// The sidebar's Filter or Search field has the keyboard.
    @ObservationIgnored var isSidebarFieldFocused = false

    /// Source Control's list has the keyboard. Apart from `isTreeFocused`, which ⌘O reads to open the tree's selection.
    @ObservationIgnored var isSidebarListFocused = false

    /// The keyboard is in the sidebar: its tree, its Filter or Search field, its Source Control list, or its Open Folder button.
    var isSidebarFocused: Bool { isTreeFocused || isOpenFolderFocused || isSidebarFieldFocused || isSidebarListFocused }

    /// Opens what the sidebar has selected and moves the keyboard into it (⌘O, ⌘↓, Return):
    /// moving through the sidebar only selects. A folder opens or closes instead.
    func openSelection(_ url: URL? = nil) {
        guard let url = url ?? selection else { return }
        if url.hasDirectoryPath {
            if let node = node(for: url) { toggleExpansion(of: node) }
            return
        }
        EditorFocus.grantNext()
        open(url)
        focusEditor()
    }

    /// Typing goes back to the active tab (⌘1, Return or Escape from the sidebar): its text in the focused pane,
    /// or its preview, changes or PDF, as clicking the pane would. It took the text view only, and the buffer's
    /// first one, so ⌘1 did nothing on a preview or a PDF and could land in the other pane of a split (#15).
    /// With nothing there to take the keyboard (an image), it stays where it was.
    func focusEditor() {
        guard let window else { return }
        _ = focusActiveTabContent(in: window)
    }

    /// The Editor command (⌥⌘1): `focusEditor`, and with the text beside its preview, from the text on to the preview,
    /// to scroll it or Tab through its links. The same key, Escape or typing goes back.
    func focusEditorOrPreview() {
        if let window, let buffer = activeBuffer, viewMode(of: buffer, in: focusedPane) == .sideBySide,
           !showsChanges(buffer, in: focusedPane), let preview = buffer.preview, preview.webView.window === window,
           let textView = buffer.editor(in: focusedPane)?.textView, window.firstResponder === textView {
            window.makeFirstResponder(preview.webView)
            return
        }
        focusEditor()
    }

    /// Views in the title bar that take drags themselves (a tab, the divider
    /// between two panes). The window server moves the window on any drag there,
    /// whatever gesture or view is under the pointer, so the window stops being
    /// movable while the pointer is over one of them.
    @ObservationIgnored private var windowHolds = WindowHolds()

    func setWindowHeld(_ isHeld: Bool, by holder: WindowHolds.Holder) {
        windowHolds.set(isHeld, by: holder, in: layout)
        window?.isMovable = windowHolds.isEmpty
    }

    // MARK: Sidebar modes

    enum SidebarMode {
        case explorer, search, changes
    }

    func showExplorer() {
        if !isSidebarVisible { toggleSidebar() }
        guard !isScratch else { return }
        sidebarMode = .explorer
    }

    /// Explorer (⇧⌘E): the whole tree again, without a filter, with the keyboard in it. From the explorer, as in
    /// VS Code, it hides the sidebar and the keyboard goes back to the editor.
    func focusExplorer() {
        if isSidebarVisible, isSidebarFocused, isScratch || sidebarMode == .explorer {
            toggleSidebar()
            return
        }
        showExplorer()
        treeFilter = ""
        requestSidebarFocus(.tree)
    }

    /// Source Control: shows the files git reports as changed.
    /// Source Control: the panel, with the keyboard in the commit message, as VS Code's (#15). A file's history
    /// shows it without moving the keyboard.
    func showChanges(focusingMessage: Bool = true) {
        guard git.isRepository, !isScratch else { return }
        if !isSidebarVisible { toggleSidebar() }
        sidebarMode = .changes
        if focusingMessage { requestSidebarFocus(.commit) }
    }

    /// From the Changes list: opens the file showing what changed in it. A deleted
    /// file gets a tab too, with the lines it had.
    func openChanges(_ change: GitChange) {
        let url = url(forRelativePath: change.path)
        // A submodule is listed as a whole; there is no file to compare.
        if Self.isDirectory(url) { return }
        open(url, preferSource: true)
        // A conflict is settled in the editor, where the conflict bar is, so
        // that's what selecting it shows: the text with git's markers.
        if change.status == .conflicted {
            if let buffer = buffers[url] { showText(of: buffer) }
            return
        }
        buffers[url]?.setAuxiliaryPane(focusedPane)
        showChanges(in: url, comparison: change.isStaged ? .staged : .unstaged)
    }

    /// How many edited files in the project aren't saved: a commit takes files as
    /// they are on disk.
    var unsavedFileCount: Int {
        buffers.values.count { $0.isDirty && !$0.isUntitled }
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    // MARK: Discarding changes

    /// From the Changes panel: asks, then undoes the unstaged changes. Edited and
    /// deleted files go back to how they are staged or were last committed, for
    /// good; untracked files, which git has no copy of, go to the Trash.
    func discardChanges(_ changes: [GitChange]) {
        let changes = changes.filter { change in
            guard !change.isStaged, change.status.isDiscardable else { return false }
            // A nested repository is listed as one untracked folder; that's more
            // than a file's changes to throw away.
            return change.status != .untracked || !Self.isDirectory(url(forRelativePath: change.path))
        }
        guard !changes.isEmpty, git.activity == nil else { return }
        let untracked = changes.filter { $0.status == .untracked }
        let tracked = changes.filter { $0.status != .untracked }

        let alert = NSAlert()
        alert.alertStyle = .warning
        let name = (changes[0].path as NSString).lastPathComponent
        var details: [String] = []
        if changes.count == 1 {
            alert.messageText = tracked.isEmpty ? "Move “\(name)” to the Trash?" : "Discard the changes in “\(name)”?"
        } else {
            alert.messageText = "Discard the changes in \(changes.count.formatted()) files?"
        }
        if !tracked.isEmpty {
            let files = changes.count == 1 ? "The file goes" : (tracked.count == 1 ? "1 file goes" : "\(tracked.count.formatted()) files go")
            details.append("\(files) back to how \(tracked.count == 1 ? "it was" : "they were") staged or last committed. This can’t be undone.")
        }
        if !untracked.isEmpty {
            let files = changes.count == 1 ? "It isn’t" : (untracked.count == 1 ? "1 file isn’t" : "\(untracked.count.formatted()) files aren’t")
            details.append("\(files) tracked by git, so \(untracked.count == 1 ? "it moves" : "they move") to the Trash.")
        }
        alert.informativeText = details.joined(separator: " ")
        let discard = alert.addButton(withTitle: tracked.isEmpty ? "Move to Trash" : "Discard Changes")
        discard.hasDestructiveAction = true
        // Not what Return does: this is the one thing here that can't be taken back.
        discard.makeDestructiveChoice()
        alert.addButton(withTitle: "Cancel")

        let proceed: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.discard(tracked: tracked, untracked: untracked)
        }
        if let window {
            alert.beginSheetModal(for: window, completionHandler: proceed)
        } else {
            proceed(alert.runModal())
        }
    }

    private func discard(tracked: [GitChange], untracked: [GitChange]) {
        // All of it or none: not the untracked files to the Trash and then no
        // room for git to undo the rest, if something began while the sheet was up.
        guard git.isIdle else {
            git.reportBusy()
            return
        }
        var failure: Error?
        for change in untracked {
            let url = url(forRelativePath: change.path)
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            } catch {
                failure = failure ?? error
                continue
            }
            // As when a file is moved to the Trash in the tree: a tab with unsaved
            // edits stays, so nothing typed is lost.
            if buffers[url]?.isDirty != true { closeTab(url) }
            if selection == url { selection = nil }
        }
        if let failure { NSAlert(error: failure).runModal() }
        guard !tracked.isEmpty else {
            refresh()
            return
        }
        git.discard(tracked.map(\.path)) { [weak self] in
            guard let self else { return }
            // Unsaved edits to a file are changes to it too. An open file without
            // any is read again as the tree refreshes.
            for change in tracked {
                if let buffer = self.buffers[self.url(forRelativePath: change.path)], buffer.isDirty {
                    buffer.revertToDisk()
                }
            }
            self.refresh()
        }
    }

    /// Asks before something that can't be taken back, in a sheet on the window.
    /// Return doesn't choose it; ⌘⌫ does, or a click.
    private func confirm(
        _ title: String, _ text: String, button: String, then proceed: @escaping () -> Void, ended: (() -> Void)? = nil
    ) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = text
        let action = alert.addButton(withTitle: button)
        action.hasDestructiveAction = true
        action.makeDestructiveChoice()
        alert.addButton(withTitle: "Cancel")
        let respond: (NSApplication.ModalResponse) -> Void = { response in
            ended?()
            if response == .alertFirstButtonReturn { proceed() }
        }
        if let window {
            alert.beginSheetModal(for: window, completionHandler: respond)
        } else {
            respond(alert.runModal())
        }
    }

    /// Before leaving a detached HEAD whose commits are on no branch: Create Branch Here… is the default (Return),
    /// Switch Anyway is the destructive choice (⌘⌫), Escape cancels.
    private func presentLeavingCommits(_ leaving: GitModel.LeavingCommits) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = leaving.title
        alert.informativeText = leaving.text
        alert.addButton(withTitle: "Create Branch Here…")
        let anyway = alert.addButton(withTitle: "Switch Anyway")
        anyway.hasDestructiveAction = true
        anyway.makeDestructiveChoice()
        alert.addButton(withTitle: "Cancel")
        let respond: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            switch response {
            case .alertFirstButtonReturn: self?.askBranchName(for: leaving)
            case .alertSecondButtonReturn: leaving.switchAnyway()
            default: leaving.dismiss()
            }
        }
        if let window {
            alert.beginSheetModal(for: window, completionHandler: respond)
        } else {
            respond(alert.runModal())
        }
    }

    /// `Name a branch for 1a75756`: the field has the keyboard, Return creates and switches, Escape cancels.
    private func askBranchName(for leaving: GitModel.LeavingCommits) {
        let alert = NSAlert()
        alert.messageText = "Name a branch for \(leaving.head.short)"
        alert.informativeText = ""
        // The field, and under it why the name can't be used: git refuses a branch there is, and the switch would
        // then have to be asked for again (#100).
        let field = NSTextField(frame: NSRect(x: 0, y: 20, width: 260, height: 24))
        field.placeholderString = "Branch name"
        let note = NSTextField(labelWithString: "")
        note.frame = NSRect(x: 0, y: 0, width: 260, height: 16)
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        note.lineBreakMode = .byTruncatingMiddle
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 44))
        accessory.addSubview(field)
        accessory.addSubview(note)
        alert.accessoryView = accessory
        let create = alert.addButton(withTitle: "Create and Switch")
        create.isEnabled = false
        alert.addButton(withTitle: "Cancel")
        let watcher = BranchNameWatcher(button: create, note: note, problem: leaving.nameProblem)
        field.delegate = watcher
        alert.window.initialFirstResponder = field
        let respond: (NSApplication.ModalResponse) -> Void = { response in
            _ = watcher
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if response == .alertFirstButtonReturn, !name.isEmpty, leaving.nameProblem(name) == nil { leaving.createBranch(name) } else { leaving.dismiss() }
        }
        if let window {
            alert.beginSheetModal(for: window, completionHandler: respond)
        } else {
            respond(alert.runModal())
        }
    }

    /// After a Cancel that left something behind: what git left, and its own ways out. Return takes the first way
    /// out; Escape is Leave As Is.
    private func presentCancelled(_ report: GitModel.CancelReport) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = report.title
        alert.informativeText = report.text
        var exits: [CancelExit] = []
        for exit in report.exits {
            let title: String
            switch exit {
            case .unstageAll: title = "Unstage All Changes"
            case .undoMergeChanges: title = "Undo the Merge’s Changes"
            case .finishSwitch(let target): title = "Finish Switching to “\(target)”"
            case .pull: title = "Pull"
            case .fetch: title = "Fetch"
            case .dropStash: title = "Drop Stash…"
            case .banner: continue
            }
            alert.addButton(withTitle: title)
            exits.append(exit)
        }
        let leave = alert.addButton(withTitle: "Leave As Is")
        if !exits.isEmpty { leave.keyEquivalent = "\u{1b}" }
        let respond: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            if exits.indices.contains(index) { self?.git.perform(exit: exits[index]) }
        }
        if let window {
            alert.beginSheetModal(for: window, completionHandler: respond)
        } else {
            respond(alert.runModal())
        }
    }

    /// Lists the commits that changed a file, in the Changes panel's history.
    func showFileHistory(_ url: URL) {
        guard git.isRepository, !url.isUntitled else { return }
        git.historyFile = relativePath(of: url)
        git.isHistoryExpanded = true
        showChanges(focusingMessage: false)
    }

    /// From the bar over a conflicted file: saves it and stages it, which is how
    /// git is told its conflicts are settled.
    func markResolved(_ buffer: EditorBuffer) {
        guard !buffer.isDirty || save(buffer) else { return }
        git.stage([GitChange(path: relativePath(of: buffer.url), status: .conflicted, isStaged: false)])
    }

    /// Stages a file from the Changes list. Staging a file in conflict tells git
    /// the conflict is settled, so one that still has git's markers in it is asked
    /// about first.
    func stage(_ change: GitChange) {
        let url = url(forRelativePath: change.path)
        // What's staged is the file on disk, and so is what's checked for
        // markers: a conflict settled in the tab but not saved yet is saved
        // first, as the conflict bar's own Save and Stage does.
        if change.status == .conflicted, let buffer = buffers[url], buffer.isDirty, !save(buffer) { return }
        guard change.status == .conflicted,
              let data = try? Data(contentsOf: url),
              !ConflictMarkers.regions(in: String(decoding: data, as: UTF8.self) as NSString).isEmpty else {
            git.stage([change])
            return
        }
        confirm(
            "“\(url.lastPathComponent)” still has conflict markers.",
            "Staging it tells git the conflict is settled, and the <<<<<<< and >>>>>>> lines would be committed as they are.",
            button: "Stage Anyway"
        ) { [weak self] in
            self?.git.stage([change])
        }
    }

    /// Whether git has the file down as in conflict.
    func isConflicted(_ buffer: EditorBuffer) -> Bool {
        !buffer.isUntitled && git.snapshot?.files[relativePath(of: buffer.url)] == .conflicted
    }

    /// The same, going by the markers in the text until git has answered: a session
    /// is restored before it has.
    private func mayBeConflicted(_ buffer: EditorBuffer) -> Bool {
        git.snapshot == nil ? !buffer.conflicts.isEmpty : isConflicted(buffer)
    }

    // MARK: Branches

    /// From the branch picker: asks, then deletes a local branch.
    func deleteBranch(_ name: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete the branch “\(name)”?"
        alert.informativeText = "Only the branch here is deleted, not one of its name on a remote. git refuses if it has commits that aren’t merged anywhere, unless you tick the box."
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Delete it even with unmerged commits"
        let delete = alert.addButton(withTitle: "Delete Branch")
        delete.hasDestructiveAction = true
        delete.makeDestructiveChoice()
        alert.addButton(withTitle: "Cancel")
        let respond: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.git.deleteBranch(name, force: alert.suppressionButton?.state == .on)
        }
        if let window {
            alert.beginSheetModal(for: window, completionHandler: respond)
        } else {
            respond(alert.runModal())
        }
    }

    /// From the branch picker: asks for the new name.
    func renameBranch(_ name: String) {
        let alert = NSAlert()
        alert.messageText = "Rename the branch “\(name)”"
        alert.informativeText = "A branch of this name on a remote keeps its name."
        let field = NSTextField(string: name)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 22)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        let respond: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.git.renameBranch(name, to: field.stringValue)
        }
        if let window {
            alert.beginSheetModal(for: window, completionHandler: respond)
        } else {
            respond(alert.runModal())
        }
    }

    /// Amend Last Commit and Undo Last Commit, from the Changes panel. Changing a
    /// commit that has been pushed is asked about first.
    func amendLastCommit() {
        rewritingLastCommit(named: "Amend") { [weak self] commit in self?.git.amend(checked: commit) }
    }

    func undoLastCommit() {
        rewritingLastCommit(named: "Undo") { [weak self] commit in self?.git.undoLastCommit(checked: commit) }
    }

    /// `act` gets the commit that was checked, which is the one changed: a newer HEAD the history shows by the time
    /// the sheet is answered was never checked, and git refuses it as a HEAD that moved (#100).
    private func rewritingLastCommit(named name: String, _ act: @escaping (GitCommit) -> Void) {
        guard let last = git.lastCommits.first, let shown = CommitID(last.hash) else { return }
        let proceed = { act(last) }
        guard git.beginConfirm() else {
            git.reportBusy()
            return
        }
        // Read when the user acts, from the remote-tracking refs: a push from a terminal counts (D12).
        Task { [weak self] in
            guard let self else { return }
            let git = self.git
            let sentence = "After changing it here, the branch can only be pushed by forcing, which Based doesn’t do."
            switch await self.git.pushedCheck(of: shown) {
            case .notOnRemote:
                git.endConfirm()
                proceed()
            case .onRemote(let remote):
                self.confirm(
                    "\(name) a commit that has been pushed?", "\(remote) has this commit. \(sentence)",
                    button: "\(name) Commit", then: proceed, ended: { git.endConfirm() }
                )
            case .unknown:
                self.confirm(
                    "\(name) the last commit?", "Based couldn’t check whether this commit is on a remote. \(sentence)",
                    button: "\(name) Commit", then: proceed, ended: { git.endConfirm() }
                )
            }
        }
    }

    /// From the Changes panel: asks, then calls off the merge or rebase in progress.
    func abortPendingOperation() {
        guard let pending = git.snapshot?.pending else { return }
        let name = pending.kind.command
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Abort the \(name)?"
        alert.informativeText = "The files go back to how they were before the \(name) began. Conflicts settled since are lost."
        let abort = alert.addButton(withTitle: "Abort \(name.prefix(1).uppercased() + name.dropFirst())")
        abort.hasDestructiveAction = true
        abort.makeDestructiveChoice()
        alert.addButton(withTitle: "Cancel")
        let proceed: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.git.abortPending { [weak self] in self?.refresh() }
        }
        if let window {
            alert.beginSheetModal(for: window, completionHandler: proceed)
        } else {
            proceed(alert.runModal())
        }
    }

    /// From the Changes panel: asks, then deletes the stash and the changes in it.
    func dropStash(_ stash: GitStash) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Drop the stash “\(stash.commit.subject)”?"
        alert.informativeText = "The changes in it are deleted. This can’t be undone."
        let drop = alert.addButton(withTitle: "Drop Stash")
        drop.hasDestructiveAction = true
        drop.makeDestructiveChoice()
        alert.addButton(withTitle: "Cancel")
        let proceed: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            if response == .alertFirstButtonReturn { self?.git.drop(stash) }
        }
        if let window {
            alert.beginSheetModal(for: window, completionHandler: proceed)
        } else {
            proceed(alert.runModal())
        }
    }

    /// git refused or failed at something the Changes panel asked for.
    private func present(_ failure: GitModel.Failure) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = failure.title
        // The end of what git and its hooks said, which is where the reason is.
        let details = failure.details.isEmpty ? "git gave no reason." : failure.details
        alert.informativeText = details.count > 1_200 ? "…" + details.suffix(1_200) : details
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    /// Whether the tab can switch to its changes: a file git reports as changed.
    func hasChanges(_ buffer: EditorBuffer) -> Bool {
        !buffer.isUntitled && git.snapshot?.files[relativePath(of: buffer.url)] != nil
    }

    /// Show Changes / Hide Changes, for the active tab.
    func toggleChanges() {
        guard let buffer = activeBuffer else { return }
        if showsChanges(buffer, in: focusedPane) {
            buffer.hideChanges()
        } else if hasChanges(buffer) {
            // In this pane, wherever they were showing.
            buffer.setAuxiliaryPane(focusedPane)
            showChanges(in: buffer.url, comparison: .all)
            // Asked for from the tab, the changes take the keyboard, as the editor
            // they replace had it: arrows scroll them, typing goes back to the text.
            buffer.changesPreview?.focus()
        }
    }

    /// Shows a file's changes, or brings them up to date: all of them, or with
    /// `comparison`, only the staged or the unstaged ones.
    private func showChanges(in url: URL, comparison: GitDiff.Request.Comparison) {
        let path = relativePath(of: url)
        let snapshot = git.snapshot
        // What git says of the file for that comparison; a rename is staged.
        let status: GitFileStatus? = switch comparison {
        case .all: snapshot?.files[path]
        case .unstaged: snapshot?.unstaged.first { $0.path == path }?.status
        case .staged: snapshot?.staged.first { $0.path == path }?.status
        }
        buffers[url]?.showChanges(
            path: path, status: status, originalPath: comparison == .unstaged ? nil : snapshot?.renamedFrom[path],
            comparison: comparison
        )
    }

    /// Compares again in the tabs that show their changes: the file or what git
    /// says of it has changed.
    private func refreshShownChanges() {
        // What a commit changed stays as it is.
        for (url, buffer) in buffers where buffer.isShowingChanges && buffer.shownCommit == nil {
            // A file that has come into conflict has no staged or unstaged
            // changes to show, only a conflict to settle, in the editor: as when
            // it's selected in the Changes list.
            let path = relativePath(of: url)
            if buffer.shownComparison != .all, git.snapshot?.files[path] == .conflicted {
                buffer.hideChanges()
                continue
            }
            // The changes shown are gone (committed, unstaged, discarded): show what's left of the
            // file's changes, or the file itself, rather than "Nothing staged in this file" for good
            // (after a commit from the Changes panel the tab stayed on it, even when shown again).
            let snapshot = git.snapshot
            let isStaged = snapshot?.staged.contains { $0.path == path } == true
            let isUnstaged = snapshot?.unstaged.contains { $0.path == path } == true
            var comparison = buffer.shownComparison
            switch comparison {
            case .staged where !isStaged: comparison = .unstaged
            case .unstaged where !isUnstaged: comparison = .staged
            default: break
            }
            guard snapshot?.files[path] != nil, comparison != .staged || isStaged, comparison != .unstaged || isUnstaged else {
                buffer.hideChanges()
                continue
            }
            showChanges(in: url, comparison: comparison)
        }
    }

    /// From the history: opens the file showing what the commit changed in it.
    /// A file that has since been deleted or moved gets a tab too.
    func openChanges(_ file: GitCommitFile, in commit: GitCommit) {
        let url = url(forRelativePath: file.path)
        if Self.isDirectory(url) { return }
        open(url, preferSource: true)
        buffers[url]?.setAuxiliaryPane(focusedPane)
        buffers[url]?.showChanges(
            path: file.path, status: file.status, originalPath: file.originalPath, commit: commit
        )
    }

    /// The file at `path` from the project root, as the tree's rows name it.
    func url(forRelativePath path: String) -> URL {
        let rootPath = rootURL.path(percentEncoded: false).trimmingTrailingSlash
        return URL(filePath: rootPath + "/" + path, directoryHint: .notDirectory)
    }


    /// Find in Project: shows the search sidebar and focuses its field (or the Replace field).
    func showSearch(focusing focus: SidebarFocus = .search) {
        guard !isScratch else { return }
        if !isSidebarVisible { toggleSidebar() }
        sidebarMode = .search
        search.refreshIfStale()
        requestSidebarFocus(focus)
    }

    /// Opens a search result with the match selected.
    func openSearchMatch(_ url: URL, range: NSRange) {
        open(url, preferSource: true)
        guard let buffer = buffers[url] else { return }
        showText(of: buffer)
        // Once the editor for the file is in the window.
        DispatchQueue.main.async {
            buffer.textController?.reveal(range)
        }
    }

    // MARK: Replace in Project

    @ObservationIgnored private var replaceTask: Task<Void, Never>?

    /// Shows Find in Project with its Replace field, and focuses what's missing: something to search for comes
    /// first.
    func showReplace() {
        guard !isScratch else { return }
        search.showsReplace = true
        showSearch(focusing: search.query.isEmpty ? .search : .replace)
    }

    /// Replaces one match from the search results, in its file's editor, where it can be undone. The file is
    /// opened if it isn't yet, as it is by selecting the match.
    func replaceSearchMatch(_ match: SearchMatch, in url: URL) {
        guard let request = search.replaceListedRequest else { return }
        guard let buffer = openForReplacing(url), buffer.replaceMatch(at: match.range, request) else {
            // The file has changed since it was searched: look again.
            NSSound.beep()
            search.refresh()
            return
        }
        search.removeReplaced(match, in: url)
        showReplacement(request, at: match.range, in: url)
        search.refresh()
    }

    /// Replaces every match in one file, in its editor too.
    func replaceSearchMatches(in url: URL) {
        guard let request = search.replaceListedRequest else { return }
        if let first = openForReplacing(url)?.replaceAll(request).first {
            showReplacement(request, at: first, in: url)
        } else {
            NSSound.beep()
        }
        search.refresh()
    }

    /// Opens a file's text, not its preview, to replace in.
    private func openForReplacing(_ url: URL) -> EditorBuffer? {
        open(url)
        guard let buffer = buffers[url] else { return nil }
        showText(of: buffer)
        return buffer
    }

    /// Selects what a match was replaced with. The editor takes the keyboard, so ⌘Z takes the replacement back,
    /// and not what was typed in the sidebar's fields.
    private func showReplacement(_ request: ProjectReplace.Request, at range: NSRange, in url: URL) {
        EditorFocus.grantNext()
        openSearchMatch(url, range: NSRange(location: range.location, length: (request.replacement as NSString).length))
    }

    /// Replaces every match in the project, once asked: files open in a tab in their editors, left unsaved, and
    /// the others on disk.
    func replaceAllInProject() {
        guard let request = search.replaceAllRequest else { return }
        // What another app has just changed counts, in open files too.
        syncOpenFilesWithDisk()
        search.isReplacing = true
        let root = rootURL
        let overrides = search.unsavedTexts()
        let openFiles = Set(buffers.filter { $0.value.textController != nil }.keys)
        replaceTask = Task { [weak self] in
            // Counted afresh: the results list stops at a number of matches, and may be behind what was typed last.
            let plan = await runDetached {
                ProjectReplace.plan(root: root, request: request, overrides: overrides, openFiles: openFiles)
            }
            guard let self, !Task.isCancelled else { return }
            self.search.isReplacing = false
            guard !plan.files.isEmpty else {
                self.search.notice = "Nothing to replace"
                self.search.refresh()
                return
            }
            self.confirm(plan.question, plan.explanation(of: request), button: "Replace All") { [weak self] in
                self?.replaceAll(request, in: plan.files)
            }
        }
    }

    private func replaceAll(_ request: ProjectReplace.Request, in files: [ProjectReplace.File]) {
        search.isReplacing = true
        var edited = ProjectReplace.Outcome()
        var closedFiles: [ProjectReplace.File] = []
        for file in files {
            // By what is open now, which can have changed while the question was up.
            if let buffer = buffers[file.url], buffer.textController != nil {
                edited.add(matches: buffer.replaceAll(request).count)
            } else {
                closedFiles.append(file)
            }
        }
        let root = rootURL
        // Not `replaceTask`, which closing the window cancels: the files are all written.
        Task { [weak self, closedFiles, edited] in
            let written = await Task.detached(priority: .userInitiated) {
                ProjectReplace.write(closedFiles, request: request, root: root)
            }.value
            guard let self else { return }
            self.search.isReplacing = false
            let fileCount = edited.fileCount + written.fileCount
            self.search.notice = fileCount == 0 ? nil : ProjectReplace.summary(
                matchCount: edited.matchCount + written.matchCount, fileCount: fileCount
            )
            self.refresh()
            guard !written.failures.isEmpty else { return }
            let count = written.failures.count
            var lines = written.failures.prefix(5).map { "\($0.path): \($0.reason)" }
            if count > 5 { lines.append("And \((count - 5).formatted()) more.") }
            self.showAlert(
                count == 1 ? "1 file couldn’t be changed." : "\(count.formatted()) files couldn’t be changed.",
                info: lines.joined(separator: "\n")
            )
        }
    }

    // MARK: Quick Open

    func toggleQuickOpen() {
        // Quick Open lists the project's files; Go to Line (⌘L) is the same panel and stays.
        guard !isScratch else { return }
        if isQuickOpenVisible {
            hideQuickOpen()
        } else {
            showQuickOpen(query: "")
        }
    }

    /// Go to Line (⌘L): Quick Open with ":" typed, as in VS Code.
    func showGoToLine() {
        guard activeBuffer?.textController != nil else { return }
        showQuickOpen(query: ":")
    }

    private func showQuickOpen(query: String) {
        hideCommandPalette()
        hideMovePicker()
        quickOpen.prepareForPresentation(activeFile: activeTab, query: query)
        if !isQuickOpenVisible {
            responderBeforePanel = window?.firstResponder
            withAnimation(.snappy(duration: 0.18)) { isQuickOpenVisible = true }
        }
    }

    /// Lines in the active file, for the Go to Line prompt.
    var activeLineCount: Int? {
        activeBuffer?.textController?.lineCount
    }

    func goToLineFromQuickOpen(_ line: Int) {
        hideQuickOpen()
        focusEditor()
        goToLine(line)
    }

    func goToLine(_ line: Int) {
        guard let buffer = activeBuffer, let controller = buffer.textController else { return }
        showText(of: buffer)
        DispatchQueue.main.async { controller.goToLine(line) }
    }

    // MARK: Move…, and the tree's other file actions in the File menu

    /// What the File menu's file commands act on: the tree's selected item when the tree has the keyboard, else the
    /// active tab's file, as it was when the palette opened while the palette runs one.
    var currentFileTarget: FileTarget {
        if isCommandPaletteVisible || isRunningFromPalette { return paletteFileTarget }
        return .current(treeHasKeyboard: isTreeFocused, selection: selection, activeTab: activeTab)
    }

    /// What Rename…, Duplicate, Move… and Move to Trash act on; nil when it is not inside the project.
    var fileTarget: URL? { currentFileTarget.projectItem(root: rootURL, isScratch: isScratch) }

    /// Rename… from the File menu or the palette: the name field in the item's row, revealed first.
    func renameFileTarget() {
        guard let url = fileTarget else { return }
        reveal(url)
        beginRename(url)
    }

    /// Move… (File menu, palette, the tree's menu): opens the folder picker for `url`, by default `fileTarget`.
    func showMovePicker(for url: URL? = nil) {
        guard let url = url ?? fileTarget, contains(url) else { return }
        hideQuickOpen()
        hideCommandPalette()
        treeEdit = nil
        responderBeforePanel = window?.firstResponder
        movePicker.prepare(item: url)
        withAnimation(.snappy(duration: 0.18)) { isMovePickerVisible = true }
    }

    func hideMovePicker() {
        guard isMovePickerVisible else { return }
        withAnimation(.snappy(duration: 0.18)) { isMovePickerVisible = false }
        giveKeyboardBack()
    }

    /// Return in the picker: moves the item into the chosen folder.
    func moveFromPicker(into folder: URL) {
        guard let item = movePicker.item else { return }
        hideMovePicker()
        move(item, into: folder)
    }

    /// Command Palette (⇧⌘P): every menu command, searchable, with its shortcut.
    func toggleCommandPalette() {
        if isCommandPaletteVisible {
            hideCommandPalette()
            return
        }
        hideQuickOpen()
        hideMovePicker()
        paletteFileTarget = currentFileTarget
        responderBeforePanel = window?.firstResponder
        commandPalette.prepare()
        withAnimation(.snappy(duration: 0.18)) { isCommandPaletteVisible = true }
    }

    func hideCommandPalette() {
        guard isCommandPaletteVisible else { return }
        withAnimation(.snappy(duration: 0.18)) { isCommandPaletteVisible = false }
        giveKeyboardBack()
    }

    /// Runs a command once the keyboard is back where it was, so an editor command acts on the editor.
    func runFromCommandPalette(_ command: PaletteCommand) {
        CommandPaletteModel.noteRun(command)
        hideCommandPalette()
        isRunningFromPalette = true
        DispatchQueue.main.async { [weak self] in
            defer { self?.isRunningFromPalette = false }
            guard let menu = command.item.menu else { return }
            let index = menu.index(of: command.item)
            guard index >= 0 else { return }
            menu.performActionForItem(at: index)
        }
    }

    func hideQuickOpen() {
        guard isQuickOpenVisible else { return }
        withAnimation(.snappy(duration: 0.18)) { isQuickOpenVisible = false }
        giveKeyboardBack()
    }

    /// As Quick Open, the palette or Move… goes: the keyboard is back where it was when the panel opened, else in the
    /// active tab. Each panel closes the others before it notes where the keyboard is.
    private func giveKeyboardBack() {
        if let responder = responderBeforePanel, responder !== window {
            window?.makeFirstResponder(responder)
        } else {
            focusEditor()
        }
        responderBeforePanel = nil
    }

    /// Opens a Quick Open result; "name:42" also jumps to line 42.
    func openFromQuickOpen(_ url: URL, line: Int? = nil) {
        hideQuickOpen()
        // An explicit open: the file's editor takes the keyboard, though Quick Open's field may still have it.
        EditorFocus.grantNext()
        open(url, preferSource: line != nil)
        // A file already open in a tab shows no new editor to take the grant.
        focusEditor()
        reveal(url)
        if let line { goToLine(line) }
    }

    /// Expands the folders above `url` so its row exists, selects it and asks the
    /// tree to scroll to it.
    func reveal(_ url: URL) {
        // A file opened from outside is revealed before its window comes to the front.
        catchUp()
        let rootComponents = rootURL.standardizedFileURL.pathComponents
        let components = url.standardizedFileURL.pathComponents
        guard components.starts(with: rootComponents) else { return }
        var current = root
        for name in components.dropFirst(rootComponents.count).dropLast() {
            var next = current.children?.first { $0.name == name }
            if next == nil {
                // The folder may have appeared since the tree last read the disk.
                current.reload()
                next = current.children?.first { $0.name == name }
            }
            guard let folder = next, folder.isDirectory else { return }
            if !folder.isExpanded { folder.isExpanded = true }
            current = folder
        }
        if current.children?.contains(where: { $0.url == url }) == false {
            current.reload()
        }
        selection = url
        revealedURL = url
        revealCount += 1
    }

    /// Whether `url` is inside the project folder, where the tree can show it. A
    /// tab can be outside it after Save As.
    func contains(_ url: URL) -> Bool {
        FileTarget.isInside(url, root: rootURL)
    }

    /// Reveal in Explorer, from a tab's menu: `reveal`, after bringing the tree
    /// into view and clearing a filter that hides the file.
    func revealInTree(_ url: URL) {
        // The tree's selection is the active tab, and the tree isn't there to
        // open what's selected in it while the sidebar is hidden.
        activate(url)
        showExplorer()
        if isFilteringTree, treeFilterResult?.visiblePaths.contains(relativePath(of: url)) != true {
            treeFilter = ""
        }
        reveal(url)
    }

    /// Re-reads the tree and every folder icon, and checks open files against the disk.
    func refresh() {
        refreshCount &+= 1
        guard !isScratch else { return }
        _ = unseen.catchUp()  // all of it is read below
        // A folder's icon may have been changed in Finder: asked for, or as Based comes back to the front.
        FolderIcons.shared.reload()
        reread()
    }

    /// Re-reads the tree, or only its folders that changed, and checks open files against the disk.
    private func reread(only folders: Set<String>? = nil) {
        var isFolder: ObjCBool = false
        let rootPath = rootURL.path(percentEncoded: false)
        isRootMissing = !(FileManager.default.fileExists(atPath: rootPath, isDirectory: &isFolder) && isFolder.boolValue)
        if let folders { root.reload(folders: folders) } else { root.reload() }
        syncOpenFilesWithDisk()
        // A hidden search panel searches again when it's shown (showSearch, toggleSidebar).
        if isSearchShown { search.refresh() } else { search.markStale() }
        git.refresh()
        refreshShownChanges()
        // Files may have come or gone: filter a fresh list.
        treeFilterItems = nil
        if treeFilterResult != nil { scheduleTreeFilter(after: .milliseconds(300)) }
    }

    /// What changed on disk while nobody could see the window.
    @ObservationIgnored private var unseen = UnseenChanges()

    /// Files or the repository changed on disk (`ProjectWatcher`). Open files follow at once in any window, as their
    /// text may be saved or kept; the tree, search and git status wait until the window can be seen.
    private func filesChanged(_ change: ProjectChange) {
        let rootPath = rootURL.path(percentEncoded: false).trimmingTrailingSlash
        FolderIcons.shared.forget(Set(change.folders.map { $0.isEmpty ? rootPath : rootPath + "/" + $0 }))
        if let change = unseen.follow(change, isSeen: isSeen) { follow(change) } else { syncOpenFilesWithDisk() }
    }

    /// Without a window yet, it is about to be shown.
    private var isSeen: Bool { window.map { $0.occlusionState.contains(.visible) } ?? true }

    /// Another app may have changed anything meanwhile, folder icons too: all is read again, in a window nobody can see
    /// once it is seen.
    func basedCameToFront() {
        guard !isSeen, !isScratch else { return refresh() }
        syncOpenFilesWithDisk()
        _ = unseen.follow(ProjectChange(isListed: true, isWhole: true), isSeen: false)
    }

    /// The window can be seen again, or became key. Both are asked for: a window that is key is in use, whatever macOS
    /// last said of what covers it.
    func catchUp() {
        if let change = unseen.catchUp() { follow(change) }
    }

    private func follow(_ change: ProjectChange) {
        if change.isListed || change.isWhole {
            reread(only: change.isWhole ? nil : change.folders)
        } else if change.folders.isEmpty {
            git.refresh()
        } else {
            // Only inside dependency or build folders, which search and the file index skip: read again just those
            // folders, and check open files and git status.
            root.reload(folders: change.folders)
            syncOpenFilesWithDisk()
            git.refresh()
            refreshShownChanges()
        }
    }

    // MARK: Tree filter

    var isFilteringTree: Bool {
        !treeFilter.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Filter Files (⌥⌘J): shows the explorer and focuses its filter field.
    func focusTreeFilter() {
        showExplorer()
        requestSidebarFocus(.filter)
    }

    private func scheduleTreeFilter(after delay: Duration = .milliseconds(120)) {
        treeFilterTask?.cancel()
        let query = treeFilter.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else {
            treeFilterResult = nil
            return
        }
        let root = rootURL
        let cached = treeFilterItems
        treeFilterTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            let (listing, result) = await runDetached {
                let listing = cached ?? ProjectFileIndex.scan(root: root)
                return (listing, TreeFilter.filter(listing, by: query))
            }
            guard let self, !Task.isCancelled else { return }
            self.treeFilterItems = listing
            self.loadFolders(in: result.visiblePaths)
            self.treeFilterResult = result
        }
    }

    /// Reads the folders a filtered tree passes through, without expanding them, so
    /// clearing the filter brings back the tree as it was.
    private func loadFolders(in paths: Set<String>) {
        for path in paths.sorted(by: { $0.count < $1.count }) {
            var current = root
            for name in path.split(separator: "/") {
                current.loadChildrenIfNeeded()
                guard let next = current.children?.first(where: { $0.name == name }) else { break }
                current = next
            }
            if current.isDirectory { current.loadChildrenIfNeeded() }
        }
    }

    /// Whether `url` is open and still on disk, so Reload from Disk has something to read.
    func canReloadFromDisk(_ url: URL) -> Bool {
        guard !url.isUntitled, let buffer = buffers[url] else { return false }
        return !buffer.isMissingOnDisk && FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    /// Reads an open file again from disk, whatever Based thinks of it: text replaces the buffer's, unsaved
    /// edits included, as one change that ⌘Z takes back; an image, a PDF or a video is opened again.
    func reloadFromDisk(_ url: URL) {
        guard canReloadFromDisk(url), let buffer = buffers[url] else { return }
        if buffer.textController != nil {
            buffer.revertToDisk()
        } else {
            buffers[url] = makeBuffer(for: url, named: buffer.name, isRestricted: buffer.isRestricted)
        }
    }

    private func syncOpenFilesWithDisk() {
        for url in openTabs {
            guard let buffer = buffers[url], buffer.syncWithDisk() else { continue }
            // An image or other non-text file changed: read it again.
            buffers[url] = makeBuffer(for: url, named: buffer.name, isRestricted: buffer.isRestricted)
        }
    }

    func collapseAll() {
        root.collapseAll()
    }

    func relativePath(of url: URL) -> String {
        let rootPath = rootURL.path(percentEncoded: false).trimmingTrailingSlash
        let path = url.path(percentEncoded: false)
        guard path.hasPrefix(rootPath + "/") else { return path }
        return String(path.dropFirst(rootPath.count + 1))
    }

    private func node(for url: URL) -> FileNode? {
        let rootComponents = rootURL.standardizedFileURL.pathComponents
        let components = url.standardizedFileURL.pathComponents
        guard components.starts(with: rootComponents) else { return nil }
        var current = root
        for name in components.dropFirst(rootComponents.count) {
            guard let next = current.children?.first(where: { $0.name == name }) else { return nil }
            current = next
        }
        return current
    }

    // MARK: Tabs

    func tabs(in pane: PaneLayout.PaneID) -> [URL] {
        paneTabs[pane]?.tabs ?? []
    }

    /// The tab a pane shows.
    func activeTab(in pane: PaneLayout.PaneID) -> URL? {
        paneTabs[pane]?.active
    }

    func buffer(in pane: PaneLayout.PaneID) -> EditorBuffer? {
        activeTab(in: pane).flatMap { buffers[$0] }
    }

    /// The panes that have a tab for the file, in reading order.
    func panes(holding url: URL) -> [PaneLayout.PaneID] {
        layout.panes.filter { paneTabs[$0]?.contains(url) == true }
    }

    /// The pane to go by for a file when none is named: the focused one if it has
    /// the file's tab, or else the first that does.
    private func pane(for url: URL) -> PaneLayout.PaneID? {
        paneTabs[focusedPane]?.contains(url) == true ? focusedPane : panes(holding: url).first
    }

    /// Opens a file in the focused pane, whichever other panes have it open. What
    /// has a single view (an image, a PDF, a video) is gone to in the pane it's in.
    ///
    /// Markdown opens as it was last chosen to be shown in this window, unless
    /// `preferSource` is set: something in the text is about to be gone to, or typed.
    /// A file the keys are passing in the tree (`isPassing`) goes in the pane's preview tab, the next such file's
    /// unless something keeps it; the keyboard stays in the tree (`EditorFocus`).
    /// A file not open yet is titled `name` when one is given: the link it came by from outside (#101).
    func open(
        _ url: URL, preferSource: Bool = false, isPassing: Bool = false, named name: String? = nil, isRestricted: Bool = false
    ) {
        if buffers[url] == nil {
            let buffer = makeBuffer(for: url, named: name)
            buffer.awaitsPreferredView = true
            buffers[url] = buffer
        }
        // Before it is shown: a preview made without the limits would be dropped again.
        if isRestricted { buffers[url]?.restrictForOutsideOpen() }
        if preferSource { buffers[url]?.awaitsPreferredView = false }
        if paneTabs[focusedPane]?.contains(url) != true,
           buffers[url]?.allowsSeveralPanes == true || panes(holding: url).isEmpty {
            if isPassing {
                insertPassingTab(url)
            } else {
                paneTabs[focusedPane, default: PaneTabs()].insert(url)
            }
        }
        activate(url, keepsTab: !isPassing, isPassing: isPassing)
    }

    private func insertPassingTab(_ url: URL) {
        // Edits made in another pane, whose tab has closed since: this one has them now.
        if let last = paneTabs[focusedPane]?.passing, buffers[last]?.needsSaving == true {
            keepTab(last, in: focusedPane)
        }
        guard let replaced = paneTabs[focusedPane, default: PaneTabs()].insertPassing(url),
              panes(holding: replaced).isEmpty else { return }
        buffers[replaced] = nil
        CLIBridge.shared.tabClosed(replaced)
    }

    /// The tab a pane reuses for the next file the keys reach in the tree.
    func passingTab(in pane: PaneLayout.PaneID) -> URL? {
        paneTabs[pane]?.passing
    }

    /// The file is wanted: its tab in the pane isn't reused.
    private func keepTab(_ url: URL, in pane: PaneLayout.PaneID) {
        if paneTabs[pane]?.passing == url { paneTabs[pane]?.keep(url) }
    }

    /// A click landed on what the pane shows, under its tabs.
    func paneContentWasClicked(_ pane: PaneLayout.PaneID) {
        if let url = activeTab(in: pane) { keepTab(url, in: pane) }
    }

    /// Gives the tabs that panes show for the first time the window's last chosen view.
    /// Not before then: a session can bring back many tabs, and each preview is a web view.
    private func showPreferredViews() {
        for pane in layout.panes {
            guard let buffer = buffer(in: pane), buffer.awaitsPreferredView else { continue }
            buffer.awaitsPreferredView = false
            // A conflict is settled in the source, where the conflict bar is.
            guard buffer.previewFormat == .markdown, reading.markdownMode != .source,
                  !mayBeConflicted(buffer) else { continue }
            buffer.setAuxiliaryPane(pane)
            buffer.setViewMode(reading.markdownMode)
        }
    }

    private func makeBuffer(for url: URL, named name: String? = nil, isRestricted: Bool = false) -> EditorBuffer {
        let buffer = wire(EditorBuffer(url: url, named: name))
        if isRestricted { buffer.restrictForOutsideOpen() }
        return buffer
    }

    /// What a file's tab asks of its window: saving before staging, opening linked files, keeping its tab once edited,
    /// a copy of its unsaved text.
    private func wire(_ buffer: EditorBuffer) -> EditorBuffer {
        watchKeptText(of: buffer)
        buffer.projectURL = rootURL
        buffer.reading = reading
        buffer.setIndexContent = { [weak self, weak buffer] path, content, savesFirst in
            guard let self, let buffer else { return }
            // The same save as ⌘S: it asks before writing over a file another app
            // has changed, and says so if it fails. No save, no staging.
            if savesFirst, buffer.isDirty, !self.save(buffer) { return }
            self.git.setIndexContent(of: path, to: content)
        }
        // Links in a preview open other project files here, like Quick Open. A link in a file from outside opens its
        // target under the same limits: otherwise a restricted README's link to demo.html would run its scripts with
        // the project as its read root.
        buffer.openFile = { [weak self, weak buffer] target in
            guard let self else { return }
            self.noteLeftPage()
            self.open(target, isRestricted: buffer?.isRestricted == true)
            self.reveal(target)
        }
        buffer.openWikiLink = { [weak self, weak buffer] link in
            if let buffer { self?.openWikiLink(link, from: buffer) }
        }
        buffer.leavePage = { [weak self, weak buffer] place in
            if let buffer { self?.pageLeft = ReadingPlace(url: buffer.url, place: place, isRestricted: buffer.isRestricted) }
        }
        buffer.jumpInPage = { [weak self] in self?.noteLeftPage() }
        buffer.readingKey = { [weak self] key in self?.performReadingKey(key) }
        buffer.onEdit = { [weak self, weak buffer] in
            guard let self, let url = buffer?.url else { return }
            for pane in self.panes(holding: url) { self.keepTab(url, in: pane) }
        }
        return buffer
    }

    /// Shows a file's tab in a pane, and goes to that pane: the pane named, or the
    /// focused one if it has the tab, or the first that does. Asking for a file keeps its tab (`keepsTab`);
    /// `isPassing` is the tree's keys passing over it, which leaves the tree's row to a later click.
    func activate(_ url: URL, in pane: PaneLayout.PaneID? = nil, keepsTab: Bool = true, isPassing: Bool = false) {
        guard let pane = pane ?? self.pane(for: url), paneTabs[pane]?.contains(url) == true else { return }
        if keepsTab { keepTab(url, in: pane) }
        if !isPassing { treeSelection.reset() }
        if paneTabs[pane]?.active != url { paneTabs[pane]?.activate(url) }
        if pane != focusedPane {
            focusedPane = pane
            // Not while the keyboard is in a sidebar field or list (↑ / ↓ there open files).
            if EditorFocus.mayTake(in: window) { focusPaneContent() }
        }
        noteActiveTab()
    }

    /// The tree's selection and Quick Open's recent files follow the tab the
    /// focused pane shows, and that file's commands go to the editor in this pane.
    private func noteActiveTab() {
        activeBuffer?.setCurrentPane(focusedPane)
        // An untitled file has no row in the tree or place in Quick Open.
        guard let url = activeTab, !url.isUntitled else {
            if selection != nil { selection = nil }
            return
        }
        quickOpen.noteOpened(url)
        if selection != url {
            selection = url
        }
    }

    /// Select Next Tab / Select Previous Tab: the tab `offset` places along the bar from the
    /// active one, going round from either end to the other.
    func activateTab(offsetBy offset: Int) {
        if let url = paneTabs[focusedPane]?.tab(offsetBy: offset) { activate(url, keepsTab: false) }
    }

    /// New File (⌘N): an empty "Untitled-N" tab, saved somewhere only when asked.
    func newUntitledFile() {
        let taken = Set(openTabs.filter(\.isUntitled).map(\.lastPathComponent))
        var number = 1
        while taken.contains("Untitled-\(number)") { number += 1 }
        let buffer = EditorBuffer(untitledName: "Untitled-\(number)")
        buffer.reading = reading
        watchKeptText(of: buffer)
        buffers[buffer.url] = buffer
        paneTabs[focusedPane, default: PaneTabs()].insert(buffer.url)
        activate(buffer.url)
    }

    /// Puts a tab at another place in its pane's tab bar (dragging it there).
    func moveTab(_ url: URL, to index: Int, in pane: PaneLayout.PaneID) {
        paneTabs[pane]?.move(url, to: index)
    }

    /// Move Tab Left / Right: the active tab one place along the bar, stopping at either end.
    func moveActiveTab(by offset: Int) {
        guard let activeTab, let index = tabs(in: focusedPane).firstIndex(of: activeTab) else { return }
        moveTab(activeTab, to: index + offset, in: focusedPane)
    }

    private var closedTabs = ClosedTabs()

    var canReopenClosedTab: Bool { !closedTabs.isEmpty }

    /// Reopen Closed Tab (⇧⌘T): the most recently closed file that still exists and isn't open.
    func reopenClosedTab() {
        guard let tab = closedTabs.reopen(where: {
            !openTabs.contains($0) && FileManager.default.fileExists(atPath: $0.path(percentEncoded: false))
        }) else { return }
        EditorFocus.grantNext()
        open(tab.url, isRestricted: tab.isRestricted)
    }

    func closeActiveTab() {
        if let activeTab { closeTab(activeTab, in: focusedPane) }
    }

    /// Closes the other tabs of a pane.
    func closeOtherTabs(than url: URL, in pane: PaneLayout.PaneID) {
        for other in tabs(in: pane) where other != url {
            closeTab(other, in: pane)
        }
    }

    /// Closes a file's tab in a pane or, with no pane named, in every pane that
    /// has one (the file is gone). Unsaved edits are asked about when the last of
    /// the file's tabs is closing: until then they're still open in another pane.
    func closeTab(_ url: URL, in pane: PaneLayout.PaneID? = nil) {
        let holders = panes(holding: url)
        guard !holders.isEmpty, pane.map(holders.contains) ?? true else { return }
        var closing = url
        if pane == nil || holders.count == 1, let buffer = buffers[url], buffer.needsSaving {
            savedAsURL = nil
            guard confirmDiscardOrSave(buffer) else { return }
            // Saving an untitled file gave its tab the new file, which is what closes.
            if panes(holding: url).isEmpty, let savedAsURL { closing = savedAsURL }
        }
        for holder in pane.map({ [$0] }) ?? panes(holding: closing) where paneTabs[holder]?.contains(closing) == true {
            removeTab(closing, from: holder)
        }
        guard panes(holding: closing).isEmpty else { return }
        let wasRestricted = buffers[closing]?.isRestricted == true
        buffers[closing] = nil
        CLIBridge.shared.tabClosed(closing)
        if !closing.isUntitled {
            closedTabs.add(closing, isRestricted: wasRestricted)
        }
    }

    /// Takes a tab off its pane. A pane left without tabs goes too, unless it's
    /// the only one.
    private func removeTab(_ url: URL, from pane: PaneLayout.PaneID) {
        paneTabs[pane]?.remove(url)
        if layout.isSplit, paneTabs[pane]?.isEmpty != false {
            closePane(pane)
        } else if pane == focusedPane {
            noteActiveTab()
        }
    }

    // MARK: Panes

    /// Whether there is room to divide the pane (the focused one, unless another
    /// is named) with every pane keeping its minimum size.
    func canSplit(_ pane: PaneLayout.PaneID? = nil, along axis: PaneLayout.Axis) -> Bool {
        var divided = layout
        guard divided.split(pane ?? focusedPane, along: axis) != nil else { return false }
        // Before the first layout pass there's no size to go by.
        guard editorAreaSize != .zero else { return true }
        let needed = divided.minimumSize(spacing: WorkspaceLayout.paneSpacing, minimum: WorkspaceLayout.paneMinimumSize)
        // The terminal gives up its height down to its own minimum.
        let terminal = isTerminalVisible ? WorkspaceLayout.terminalHeightRange.lowerBound + WorkspaceLayout.cardInset : 0
        return needed.width <= editorAreaSize.width && needed.height <= editorAreaSize.height - terminal
    }

    /// Split Right / Split Down: divides a pane (the focused one, unless another is
    /// named) and goes to the new one, which shows the same file: the pane's
    /// active tab, or the one named. A file that has a single view (an image, a
    /// PDF, a video) moves there instead when the pane has other tabs to keep, and
    /// otherwise stays, the new pane starting empty.
    func splitPane(_ axis: PaneLayout.Axis, from pane: PaneLayout.PaneID? = nil, showing url: URL? = nil) {
        let source = pane ?? focusedPane
        guard canSplit(source, along: axis) else {
            NSSound.beep()
            return
        }
        withAnimation(WorkspaceLayout.paneAnimation) {
            guard let new = layout.split(source, along: axis) else { return }
            var tabs = paneTabs
            var shown = PaneTabs()
            if let url = url ?? activeTab(in: source), tabs[source]?.contains(url) == true {
                tabs[source]?.keep(url)
                if buffers[url]?.allowsSeveralPanes == true {
                    shown.insert(url)
                } else if self.tabs(in: source).count > 1 {
                    tabs[source]?.remove(url)
                    shown.insert(url)
                    buffers[url]?.movePane(from: source, to: new)
                }
            }
            tabs[new] = shown
            paneTabs = tabs
            focusedPane = new
        }
        noteActiveTab()
        focusPaneContent()
    }

    /// ⌥-click in the tree, Open in New Pane: opens a file in a new pane to the right
    /// of the focused one, which keeps what it shows. Without room for another
    /// pane, or with nothing open to keep, the file opens in the focused pane.
    func openInNewPane(_ url: URL) {
        guard !tabs(in: focusedPane).isEmpty, canSplit(along: .horizontal) else {
            open(url)
            return
        }
        if buffers[url] == nil {
            let buffer = makeBuffer(for: url)
            buffer.awaitsPreferredView = true
            buffers[url] = buffer
        }
        // A file that has a single view (an image, a PDF, a video) comes over from the pane it's open in,
        // which mustn't be left empty for it: alone in its pane, it's only shown there.
        let holder = buffers[url]?.allowsSeveralPanes == false ? panes(holding: url).first : nil
        if let holder, tabs(in: holder).count == 1 {
            activate(url, in: holder)
            return
        }
        let source = focusedPane
        guard let new = withAnimation(WorkspaceLayout.paneAnimation, { layout.split(source, along: .horizontal) }) else {
            return
        }
        withAnimation(WorkspaceLayout.paneAnimation) {
            if let holder {
                paneTabs[new] = PaneTabs()
                focusedPane = new
                moveTab(url, from: holder, toPane: new)
            } else {
                // Straight into the new pane, already open elsewhere or not: text gets an editor per pane.
                paneTabs[new] = PaneTabs(tabs: [url], active: url)
                focusedPane = new
            }
        }
        noteActiveTab()
        focusPaneContent()
    }

    /// Close Pane: the pane goes (the focused one, unless another is named) and its
    /// tabs join the pane that takes its room, so no file is closed.
    func closePane(_ pane: PaneLayout.PaneID? = nil) {
        let closing = pane ?? focusedPane
        guard layout.isSplit, layout.contains(closing) else { return }
        let moved = paneTabs[closing] ?? PaneTabs()
        let wasFocused = closing == focusedPane
        var next = layout
        guard let heir = next.remove(closing) else { return }
        // At once, not animated, even from a caller's animation (`changePanes`, #83).
        changePanes(to: next) {
            layout = next
            var tabs = paneTabs
            tabs[closing] = nil
            let kept = tabs[heir] ?? PaneTabs()
            // A file both panes had open keeps the one tab; the others bring their
            // editors along.
            for url in moved.tabs {
                if kept.contains(url) {
                    buffers[url]?.moveAuxiliaryPane(from: closing, to: heir)
                } else {
                    buffers[url]?.movePane(from: closing, to: heir)
                }
            }
            // What was being looked at stays in view.
            let active = wasFocused ? (moved.active ?? kept.active) : kept.active
            tabs[heir] = PaneTabs(tabs: kept.tabs + moved.tabs, active: active, passing: kept.passing)
            paneTabs = tabs
            if wasFocused { focusedPane = heir }
        }
        if tabDropPane == closing { tabDropPane = nil }
        if wasFocused {
            noteActiveTab()
            focusPaneContent()
        }
    }

    /// Close Other Panes: every pane but one goes (the focused one stays, unless
    /// another is named), and their tabs join it, so no file is closed. A file the
    /// pane has open already keeps the one tab.
    func closeOtherPanes(than pane: PaneLayout.PaneID? = nil) {
        let kept = pane ?? focusedPane
        guard layout.isSplit, layout.contains(kept) else { return }
        var next = layout
        for other in layout.panes where other != kept { next.remove(other) }
        // At once, as Close Pane.
        changePanes(to: next) {
            var tabs = paneTabs
            let own = tabs[kept] ?? PaneTabs()
            var joined = own.tabs
            for other in layout.panes where other != kept {
                for url in tabs[other]?.tabs ?? [] {
                    if joined.contains(url) {
                        buffers[url]?.moveAuxiliaryPane(from: other, to: kept)
                    } else {
                        // The first pane to bring a file brings its editor along.
                        buffers[url]?.movePane(from: other, to: kept)
                        joined.append(url)
                    }
                }
                tabs[other] = nil
            }
            layout = next
            // The pane goes on showing what it showed.
            tabs[kept] = PaneTabs(tabs: joined, active: own.active, passing: own.passing)
            paneTabs = tabs
            focusedPane = kept
        }
        tabDropPane = nil
        noteActiveTab()
        focusPaneContent()
    }

    /// Makes a change of the panes that ends in the layout `next`, in the transaction `PaneLayout.animatesChange`
    /// picks for it, whatever animation the caller runs it in. A pane that goes, goes at once: animated, the
    /// closing pane stayed on screen and the other kept its old size until the window was resized (seen in 0.19.2 and
    /// 0.19.3, ⌘D then ⌘W). The rest of the window had been redrawn, so only the animation stood still. 0.20.0
    /// stopped animating Close Pane itself, but the tab's close button and a middle click close a tab inside an
    /// animation of their own, which then went on to close its pane (#83).
    private func changePanes(to next: PaneLayout, _ change: () -> Void) {
        guard !layout.animatesChange(to: next) else { return change() }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction, change)
    }

    /// Moves a tab from one pane to the end of another's bar (dragging it there)
    /// and shows it there. A pane left without tabs goes.
    func moveTab(_ url: URL, from source: PaneLayout.PaneID, toPane target: PaneLayout.PaneID) {
        guard source != target, layout.contains(target), paneTabs[source]?.contains(url) == true else { return }
        withAnimation(WorkspaceLayout.paneAnimation) {
            var tabs = paneTabs
            tabs[source]?.remove(url)
            if tabs[target]?.contains(url) == true {
                // The pane has the file open already, and goes on with its own editor.
                tabs[target]?.activate(url)
                buffers[url]?.moveAuxiliaryPane(from: source, to: target)
            } else {
                tabs[target, default: PaneTabs()].insert(url, at: .max)
                buffers[url]?.movePane(from: source, to: target)
            }
            paneTabs = tabs
            focusedPane = target
        }
        // Outside the animation, as every pane that closes (`closePane`).
        if paneTabs[source]?.isEmpty != false { closePane(source) }
        noteActiveTab()
        focusPaneContent()
    }

    /// Goes to a pane and gives what it shows the keyboard.
    func focusPane(_ pane: PaneLayout.PaneID) {
        guard layout.contains(pane) else { return }
        if pane != focusedPane {
            focusedPane = pane
            noteActiveTab()
        }
        focusPaneContent()
    }

    /// Focus Next Pane / Focus Previous Pane, in reading order and round again.
    func focusPane(offsetBy offset: Int) {
        guard let pane = layout.pane(from: focusedPane, offsetBy: offset), pane != focusedPane else { return }
        focusPane(pane)
    }

    /// A click landed in the pane: it's the focused one now. The click itself
    /// decides what gets the keyboard.
    func paneWasClicked(_ pane: PaneLayout.PaneID) {
        guard layout.contains(pane), pane != focusedPane else { return }
        focusedPane = pane
        noteActiveTab()
    }

    /// Dragging the divider between two panes.
    func setSplitFraction(_ fraction: Double, of split: PaneLayout.SplitID) {
        layout.setFraction(fraction, of: split)
    }

    /// Gives the keyboard to what the focused pane shows. A pane with nothing to
    /// type in takes it away from the others, so keys don't go on editing a pane
    /// that isn't the focused one.
    func focusPaneContent() {
        guard let window else { return }
        if !focusActiveTabContent(in: window) {
            // A view that isn't in the window yet takes the keyboard when it gets there.
            window.makeFirstResponder(nil)
        }
    }

    /// Gives the keyboard to what the focused pane's active tab shows: its changes, its preview, its text or its
    /// PDF. False when none of them is in the window (an image, a video, a view still on its way).
    private func focusActiveTabContent(in window: NSWindow) -> Bool {
        guard let buffer = activeBuffer else { return false }
        if showsChanges(buffer, in: focusedPane), let changes = buffer.changesPreview {
            changes.focus()
            return true
        }
        // Beside the preview, the keyboard is the text's.
        if viewMode(of: buffer, in: focusedPane) == .preview {
            if let preview = buffer.preview, preview.webView.window === window {
                return window.makeFirstResponder(preview.webView)
            }
        } else if let textView = buffer.editor(in: focusedPane)?.textView, textView.window === window {
            return window.makeFirstResponder(textView)
        }
        if case .pdf(let file) = buffer.content, !file.isLocked, file.view.window === window {
            return window.makeFirstResponder(file.view)
        }
        return false
    }

    // MARK: Preview and changes in a pane

    /// Whether a pane is the one that shows a file's preview or changes. A file
    /// has one view of each, so it's in the pane that asked for it, and any other
    /// pane with the file open shows its text.
    func hostsAuxiliaryView(of buffer: EditorBuffer, in pane: PaneLayout.PaneID) -> Bool {
        let holders = panes(holding: buffer.url)
        if let owner = buffer.auxiliaryPane, holders.contains(owner) { return owner == pane }
        return holders.first == pane
    }

    /// Whether a pane shows a file's text, its preview, or the two together.
    func viewMode(of buffer: EditorBuffer, in pane: PaneLayout.PaneID) -> PreviewMode {
        hostsAuxiliaryView(of: buffer, in: pane) ? buffer.viewMode : .source
    }

    /// The preview is in the pane, alone or beside the text.
    func showsPreview(_ buffer: EditorBuffer, in pane: PaneLayout.PaneID) -> Bool {
        viewMode(of: buffer, in: pane) != .source
    }

    func showsChanges(_ buffer: EditorBuffer, in pane: PaneLayout.PaneID) -> Bool {
        buffer.isShowingChanges && hostsAuxiliaryView(of: buffer, in: pane)
    }

    /// Switches a pane between a file's source, its preview and both. A preview that's
    /// showing in another pane comes over to this one.
    func setViewMode(_ mode: PreviewMode, of buffer: EditorBuffer, in pane: PaneLayout.PaneID) {
        if buffer.previewFormat == .markdown {
            reading.markdownMode = mode
        }
        switchView(of: buffer, to: mode, in: pane)
    }

    /// `setViewMode`, without taking it for the user's choice of view for other files.
    private func switchView(of buffer: EditorBuffer, to mode: PreviewMode, in pane: PaneLayout.PaneID) {
        if mode != .source {
            let wasElsewhere = buffer.isShowingPreview && !hostsAuxiliaryView(of: buffer, in: pane)
            buffer.setAuxiliaryPane(pane)
            // This pane has been showing the text, which stays where it is.
            buffer.setViewMode(mode, keepingPlace: !wasElsewhere)
        } else if hostsAuxiliaryView(of: buffer, in: pane) {
            // The keyboard goes from the preview beside the text to the text, which stays: nothing else gives it over.
            if buffer.viewMode == .sideBySide, let webView = buffer.preview?.webView, let window = webView.window,
               (window.firstResponder as? NSView)?.isDescendant(of: webView) == true {
                window.makeFirstResponder(buffer.textController?.textView)
            }
            buffer.setViewMode(.source)
        }
    }

    /// Show Preview / Show Markdown, for the focused pane's tab. From side by side it goes to the preview alone, as
    /// Side by Side goes back to the text: each of the three views is one key from the others.
    func togglePreview() {
        guard let buffer = activeBuffer, buffer.previewFormat != nil else { return }
        setViewMode(viewMode(of: buffer, in: focusedPane) == .preview ? .source : .preview, of: buffer, in: focusedPane)
    }

    /// Text and Preview Side by Side, for the focused pane's tab. Turned off, it leaves the text.
    func toggleSideBySidePreview() {
        guard let buffer = activeBuffer, buffer.previewFormat?.allowsSideBySide == true else { return }
        let isSideBySide = viewMode(of: buffer, in: focusedPane) == .sideBySide && !showsChanges(buffer, in: focusedPane)
        setViewMode(isSideBySide ? .source : .sideBySide, of: buffer, in: focusedPane)
    }

    /// The active tab was opened from outside to be read: the preview is in view, without that being the window's
    /// choice for the files after it.
    func showPreview() {
        guard let buffer = activeBuffer else { return }
        buffer.setViewMode(buffer.viewMode == .sideBySide ? .sideBySide : .preview)
    }

    /// Makes the focused pane show a file's text, if it's showing the file's
    /// preview or changes in its place: a line or a match is about to be gone to.
    func showText(of buffer: EditorBuffer) {
        guard hostsAuxiliaryView(of: buffer, in: focusedPane) else { return }
        buffer.hideChanges()
        if buffer.viewMode == .preview { buffer.setViewMode(.source, keepingPlace: false) }
    }

    // MARK: Reading keys

    /// A page a link was followed from, and how far down it was.
    struct ReadingPlace: Equatable {
        let url: URL
        let place: Double
        /// Opened from outside: it comes back under the same limits.
        let isRestricted: Bool
    }

    /// Whether the focused pane shows a preview alone, which is what the reading keys are for.
    var isReading: Bool {
        guard let buffer = activeBuffer, buffer.preview != nil, !showsChanges(buffer, in: focusedPane) else { return false }
        return viewMode(of: buffer, in: focusedPane) == .preview
    }

    /// A reading key, from the preview or from View › Read Preview.
    func performReadingKey(_ key: ReadingKey) {
        guard isReading, let buffer = activeBuffer, let preview = buffer.preview else { return }
        switch key {
        case .back, .forward:
            preview.place { [weak self] place in self?.goAlongTrail(key, from: buffer, at: place) }
        case .edit: setViewMode(.source, of: buffer, in: focusedPane)
        default:
            // From the menu or the palette, the keyboard goes to the page, where the next key belongs.
            window?.makeFirstResponder(preview.webView)
            preview.perform(key)
        }
    }

    /// The link did lead somewhere: the page it was in is one to go back to.
    private func noteLeftPage() {
        guard let pageLeft else { return }
        self.pageLeft = nil
        trail.follow(from: pageLeft)
    }

    private func goAlongTrail(_ key: ReadingKey, from buffer: EditorBuffer, at place: Double) {
        guard activeBuffer === buffer else { return }
        let here = ReadingPlace(url: buffer.url, place: place, isRestricted: buffer.isRestricted)
        guard let target = key == .back ? trail.goBack(from: here) : trail.goForward(from: here) else {
            NSSound.beep()
            return
        }
        if target.url != buffer.url {
            // Its tab may have been closed since, and the file deleted.
            guard buffers[target.url] != nil || FileManager.default.fileExists(atPath: target.url.path(percentEncoded: false)) else {
                NSSound.beep()
                return
            }
            // Not for a tab that is there: what has been allowed in it since stays so.
            let isNew = buffers[target.url] == nil
            open(target.url, preferSource: true, isRestricted: isNew && target.isRestricted)
            reveal(target.url)
        }
        guard let page = buffers[target.url], page.previewFormat != nil, !mayBeConflicted(page) else { return }
        if !showsPreview(page, in: focusedPane) { switchView(of: page, to: .preview, in: focusedPane) }
        page.preview?.restore(place: target.place)
    }

    // MARK: Wikilinks

    /// Follows a `[[wikilink]]` clicked in a file's preview. One that leads nowhere beeps.
    private func openWikiLink(_ link: WikiLink, from buffer: EditorBuffer) {
        wikiLinkTask?.cancel()
        let document = buffer.url
        guard let root = buffer.wikiLinkRoot else { return }
        // Not all of the home folder, or of the disk, for a file that lies right in it.
        // Nor all of Downloads, say, for a file opened from outside: only what is named from its own folder.
        let searchesBelow = !buffer.isRestricted && !WikiLink.holdsHome(root, home: RealHome.path)
        wikiLinkTask = Task { [weak self, weak buffer] in
            // Off the main actor, as it may have to look through the whole project.
            let target: URL? = link.path.isEmpty ? document : await runDetached {
                link.file(from: document, in: root, searchingBelow: searchesBelow)
            }
            // Not if the preview has been left in the meantime.
            guard let self, let buffer, !Task.isCancelled, let pane = pane(showingPreviewOf: buffer) else { return }
            guard let target else {
                NSSound.beep()
                return
            }
            noteLeftPage()
            if target == buffer.url {
                await goToHeading(of: link, in: buffer, pane: pane)
            } else {
                let wasInView = buffers[target].flatMap { self.pane(showingPreviewOf: $0) } != nil
                openLinkedFile(target, from: buffer, in: pane)
                guard let linked = buffers[target], linked.previewFormat == .markdown else { return }
                await goToHeading(of: link, in: linked, pane: focusedPane, comesIntoView: !wasInView)
            }
        }
    }

    private func pane(showingPreviewOf buffer: EditorBuffer) -> PaneLayout.PaneID? {
        layout.panes.first { self.buffer(in: $0) === buffer && showsPreview(buffer, in: $0) }
    }

    /// Goes to the heading a link names, if it does name one, in the preview, or in the text when that's what shows.
    /// `comesIntoView`: its tab was only just brought there.
    private func goToHeading(of link: WikiLink, in buffer: EditorBuffer, pane: PaneLayout.PaneID, comesIntoView: Bool = false) async {
        guard let heading = link.heading, let text = buffer.textController?.textView.string else { return }
        let line = await MarkdownHTMLRenderer.line(ofHeading: heading, in: text)
        // The tab may have been left, or closed, while a long note was read.
        guard !Task.isCancelled, self.buffer(in: pane) === buffer else { return }
        guard let line else {
            NSSound.beep()
            return
        }
        if showsPreview(buffer, in: pane) {
            let isPageLoaded = buffer.preview?.scroll(toLine: line) ?? false
            guard viewMode(of: buffer, in: pane) == .sideBySide, !isPageLoaded || comesIntoView else { return }
            // The two sides are put beside each other as the tab comes into view, and the preview then goes to where
            // the text is: that has to be there too (#145).
            buffer.textController?.goToSection(atLine: line, takesFocus: false)
            guard isPageLoaded else { return }
            // The text places the preview by how far down the file it is, which can leave the heading just out of
            // view: there once more, when the two have settled (`PreviewScrollSync` takes up to a quarter second).
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, self.buffer(in: pane) === buffer, viewMode(of: buffer, in: pane) == .sideBySide else { return }
            buffer.preview?.scroll(toLine: line)
        } else {
            buffer.textController?.goToLine(line)
        }
    }

    /// Opens the file a wikilink led to, beside the tab the link is in or in its place, as chosen in Settings.
    private func openLinkedFile(_ target: URL, from source: EditorBuffer, in pane: PaneLayout.PaneID) {
        let settings = EditorSettings.shared
        // As the link's own file is shown: the preview alone, or beside the text.
        let mode = settings.opensWikiLinksAsText ? .source : viewMode(of: source, in: pane)
        // Gone to if it's there already, and both tabs stay.
        let isNewTab = paneTabs[pane]?.contains(target) != true
        activate(source.url, in: pane)
        // The limits of a file from outside go along, as with any link in one (see `wire`).
        open(target, preferSource: true, isRestricted: source.isRestricted)
        reveal(target)
        if let buffer = buffers[target], buffer.previewFormat == .markdown {
            showLinkedNote(buffer, as: mode, in: focusedPane)
        }
        // Unsaved edits aren't asked about for following a link; their tab stays.
        guard settings.opensWikiLinksInCurrentTab, isNewTab, activeTab(in: pane) == target,
              !source.needsSaving || panes(holding: source.url).count > 1 else { return }
        closeTab(source.url, in: pane)
    }

    private func showLinkedNote(_ buffer: EditorBuffer, as mode: PreviewMode, in pane: PaneLayout.PaneID) {
        if hostsAuxiliaryView(of: buffer, in: pane) { buffer.hideChanges() }
        // A conflict is settled in the source, where the conflict bar is.
        guard mode != .source, !mayBeConflicted(buffer) else {
            if hostsAuxiliaryView(of: buffer, in: pane), buffer.isShowingPreview {
                buffer.setViewMode(.source)
            }
            return
        }
        // One that's there already stays as it is, alone or beside the text.
        if !showsPreview(buffer, in: pane) { switchView(of: buffer, to: mode, in: pane) }
    }

    // MARK: File operations

    enum TreeEdit: Equatable {
        case rename(URL)
        case create(in: URL, isDirectory: Bool)
    }

    /// Starts naming a new file or folder in the tree: inside the selected folder,
    /// next to the selected file, or at the top of the project.
    func beginNewItem(isDirectory: Bool, in folder: URL? = nil) {
        let target = folder ?? selection.map { $0.hasDirectoryPath ? $0 : $0.deletingLastPathComponent() } ?? rootURL
        let node = node(for: target) ?? root
        if !node.isExpanded { node.isExpanded = true }
        showExplorer()
        treeEdit = .create(in: node.url, isDirectory: isDirectory)
    }

    func beginRename(_ url: URL) {
        showExplorer()
        treeEdit = .rename(url)
    }

    func cancelTreeEdit() {
        treeEdit = nil
    }

    /// Creates the file or folder named in the tree. A name with slashes creates the
    /// folders in between, as in VS Code.
    func createItem(named rawName: String, in folder: URL, isDirectory: Bool) {
        treeEdit = nil
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let url = Self.normalized(folder.appending(path: name), isDirectory: isDirectory)
        guard !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
            showAlert("“\(url.lastPathComponent)” already exists.", info: "Choose a different name.")
            return
        }
        do {
            let fileManager = FileManager.default
            if isDirectory {
                try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
            } else {
                try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data().write(to: url, options: .withoutOverwriting)
            }
        } catch {
            NSAlert(error: error).runModal()
            return
        }
        refresh()
        reveal(url)
        // It's empty: there's nothing to preview, only text to type.
        if !isDirectory { open(url, preferSource: true) }
    }

    /// Renames in place; open tabs for the item (or anything inside a renamed folder)
    /// follow it, keeping their edits.
    func rename(_ url: URL, to rawName: String) {
        treeEdit = nil
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != url.lastPathComponent else { return }
        guard !name.contains("/"), !name.contains(":") else {
            showAlert("“\(name)” can’t be used as a name.", info: "Names can’t contain “/” or “:”.")
            return
        }
        let isDirectory = url.hasDirectoryPath
        let destination = Self.normalized(url.deletingLastPathComponent().appending(path: name), isDirectory: isDirectory)
        // A case-only change is the same file on a case-insensitive disk.
        let isCaseChange = name.lowercased() == url.lastPathComponent.lowercased()
        guard isCaseChange || !FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)) else {
            showAlert("“\(name)” already exists.", info: "Choose a different name.")
            return
        }
        guard !coversOpenTab(from: url, to: destination) else { return }
        do {
            try FileManager.default.moveItem(at: url, to: destination)
        } catch {
            NSAlert(error: error).runModal()
            return
        }
        retargetBuffers(from: url, to: destination)
        refresh()
        reveal(destination)
    }

    enum MoveVerdict { case allowed, outsideProject, alreadyThere, intoItself }

    func moveVerdict(_ url: URL, into folder: URL) -> MoveVerdict {
        let path = url.path(percentEncoded: false).trimmingTrailingSlash
        let folderPath = folder.path(percentEncoded: false).trimmingTrailingSlash
        let rootPath = rootURL.path(percentEncoded: false).trimmingTrailingSlash
        // Both ends stay in the project, and a move into the folder the item is in does nothing.
        guard path.hasPrefix(rootPath + "/"), Self.url(folder, isInside: rootURL) else { return .outsideProject }
        guard (path as NSString).deletingLastPathComponent != folderPath else { return .alreadyThere }
        if url.hasDirectoryPath, folderPath == path || folderPath.hasPrefix(path + "/") { return .intoItself }
        return .allowed
    }

    /// Moves a file or folder of the project into another folder of it, from a drag in the tree,
    /// the Move… picker or the palette. Open tabs for it follow, keeping their edits. Moving a
    /// folder into itself or below itself is refused, a move into its own folder does nothing, and
    /// a name already taken in the target is an alert: nothing is ever overwritten.
    func move(_ url: URL, into folder: URL) {
        treeEdit = nil
        switch moveVerdict(url, into: folder) {
        case .outsideProject, .alreadyThere:
            return
        case .intoItself:
            showAlert("“\(url.lastPathComponent)” can’t be moved into itself.", info: "Choose a folder outside of it.")
            return
        case .allowed:
            break
        }
        let isDirectory = url.hasDirectoryPath
        let destination = Self.normalized(folder.appending(path: url.lastPathComponent), isDirectory: isDirectory)
        guard !FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)) else {
            showAlert("“\(url.lastPathComponent)” already exists in “\(folder.lastPathComponent)”.",
                      info: "Rename one of them first.")
            return
        }
        guard !coversOpenTab(from: url, to: destination) else { return }
        do {
            try FileManager.default.moveItem(at: url, to: destination)
        } catch {
            NSAlert(error: error).runModal()
            return
        }
        retargetBuffers(from: url, to: destination)
        refresh()
        reveal(destination)
    }

    /// Copies the item next to itself as "name copy", like Finder.
    func duplicate(_ url: URL) {
        let isDirectory = url.hasDirectoryPath
        let folder = url.deletingLastPathComponent()
        let ext = isDirectory ? "" : url.pathExtension
        let base = ext.isEmpty ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
        var copy: URL
        var number = 1
        repeat {
            let suffix = number == 1 ? " copy" : " copy \(number)"
            let name = base + suffix + (ext.isEmpty ? "" : "." + ext)
            copy = Self.normalized(folder.appending(path: name), isDirectory: isDirectory)
            number += 1
        } while FileManager.default.fileExists(atPath: copy.path(percentEncoded: false))
        do {
            try FileManager.default.copyItem(at: url, to: copy)
        } catch {
            NSAlert(error: error).runModal()
            return
        }
        refresh()
        reveal(copy)
    }

    /// Moves the item to the Trash. Unedited tabs for it close; edited ones stay
    /// open, marked as deleted, so nothing typed is lost.
    func moveToTrash(_ url: URL) {
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        } catch {
            NSAlert(error: error).runModal()
            return
        }
        for tab in openTabs where Self.url(tab, isInside: url) && buffers[tab]?.isDirty != true {
            closeTab(tab)
        }
        if let selection, Self.url(selection, isInside: url) { self.selection = nil }
        refresh()
    }

    /// Save As (⇧⌘S): writes the text to a new file, which takes the tab's place. The
    /// original file keeps what was last saved.
    func saveActiveAs() {
        guard let buffer = activeBuffer, buffer.textController != nil,
              let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        let panel = savePanel(for: buffer)
        panel.canCreateDirectories = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.save(buffer, as: url)
        }
    }

    /// Starts in the file's folder, or the project for an untitled file.
    private func savePanel(for buffer: EditorBuffer) -> NSSavePanel {
        let panel = NSSavePanel()
        // A scratch window has no folder to start in: the panel goes where it was last.
        panel.directoryURL = buffer.isUntitled ? (isScratch ? nil : rootURL) : buffer.url.deletingLastPathComponent()
        panel.nameFieldStringValue = buffer.name
        panel.canCreateDirectories = true
        return panel
    }

    /// The second half of Save As, once a destination is chosen. Returns `true` if
    /// the file was written.
    @discardableResult
    func save(_ buffer: EditorBuffer, as url: URL) -> Bool {
        let destination = Self.normalized(url, isDirectory: false)
        let source = buffer.url
        guard destination != source else {
            return save(buffer)
        }
        // The system's Replace sheet is about the file on disk, not about a tab on it: a tab with unsaved edits
        // would close below and take them with it.
        // So would one whose file was deleted: its text is only there.
        if let open = buffers[destination], open.needsSaving {
            showAlert("“\(destination.lastPathComponent)” is open with unsaved changes.",
                      info: "Save or close it first, then use Save As again.")
            return false
        }
        do {
            try buffer.write(to: destination)
        } catch {
            NSAlert(error: error).runModal()
            return false
        }
        // A tab already open on the destination now shows stale text; drop it.
        if buffers[destination] != nil {
            buffers[destination] = nil
            for pane in panes(holding: destination) { removeTab(destination, from: pane) }
        }
        buffers[source] = nil
        let saved = makeBuffer(for: destination, isRestricted: buffer.isRestricted)
        keepPosition(of: buffer, in: saved)
        buffers[destination] = saved
        // The tab is on the new file now: a `based --wait` on it ends when that tab closes (#136).
        CLIBridge.shared.tabMoved(source, to: destination)
        let holders = panes(holding: source)
        if holders.isEmpty {
            paneTabs[focusedPane, default: PaneTabs()].insert(destination)
        } else {
            var tabs = paneTabs
            for pane in holders { tabs[pane]?.retarget { $0 == source ? destination : nil } }
            paneTabs = tabs
        }
        savedAsURL = destination
        activate(destination)
        refresh()
        reveal(destination)
        if isScratch { promoteAfterSave(destination) }
        return true
    }

    /// The cursor and the lines on show stay where they were when a new buffer takes a tab's place, as Save As does.
    private func keepPosition(of old: EditorBuffer, in new: EditorBuffer) {
        guard let controller = old.textController else { return }
        new.textController?.restorePosition(cursor: controller.cursorLocation, topLine: controller.savedTopLine)
    }

    /// The first save in a scratch window: once the save that did it has finished with this model (it may be
    /// closing the tab it saved), the window becomes the project window of the file's folder. A tab closed on
    /// the way leaves the window as it is.
    private func promoteAfterSave(_ file: URL) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isScratch, self.openTabs.contains(file) else { return }
            self.promoteScratch?(file)
        }
    }

    /// A scratch window's tabs, panes, focus and terminals, taken over by the project window it became: the saved file
    /// opens afresh from disk, with the edits it had, the untitled tabs keep their text (new buffers: the old ones' editors belong to
    /// the old window's views, so undo history and cursor are not carried).
    func adoptTabs(of scratch: WorkspaceModel) {
        for (url, old) in scratch.buffers {
            if url.isUntitled {
                let buffer = EditorBuffer(untitledName: url.lastPathComponent)
                buffer.textController?.textView.string = old.textController?.textView.string ?? ""
                buffer.reading = reading
                watchKeptText(of: buffer)
                buffers[url] = buffer
            } else {
                buffers[url] = adopted(old, at: url)
            }
        }
        // The shells keep running: a first save must not end what the user started in the terminal.
        terminals = scratch.terminals
        terminal = scratch.terminal
        isTerminalVisible = scratch.isTerminalVisible
        terminals.forEach(bind)
        scratch.terminals = []
        scratch.terminal = nil
        layout = scratch.layout
        paneTabs = scratch.paneTabs
        focusedPane = scratch.focusedPane
        if let active = activeTab {
            activate(active)
            reveal(active)
        }
    }

    /// A scratch window's tab on a saved file, opened afresh, with the unsaved edits it had on top (#153): put back as
    /// hot exit puts them back at launch, so a file that changed or went meanwhile is said to have.
    private func adopted(_ old: EditorBuffer, at url: URL) -> EditorBuffer {
        guard old.needsSaving, let text = old.textController?.textView.string else {
            let buffer = makeBuffer(for: url, named: old.name, isRestricted: old.isRestricted)
            keepPosition(of: old, in: buffer)
            return buffer
        }
        let disk = try? Data(contentsOf: url)
        guard let disk else {
            let buffer = wire(EditorBuffer(recovering: url, text: text, encoding: old.encoding, hasByteOrderMark: old.hasByteOrderMark))
            if old.isRestricted { buffer.restrictForOutsideOpen() }
            keepPosition(of: old, in: buffer)
            return buffer
        }
        let buffer = makeBuffer(for: url, named: old.name, isRestricted: old.isRestricted)
        buffer.restoreEdits(text, encoding: old.encoding, hasByteOrderMark: old.hasByteOrderMark, basedOn: old.baseDigest,
                            changedOnDisk: old.baseDigest.map(HotExit.hex) != HotExit.digest(of: disk))
        keepPosition(of: old, in: buffer)
        return buffer
    }

    /// Whether renaming or moving `old` to `new` would put one of its tabs in the place of another tab, whose text is
    /// then lost; says so.
    private func coversOpenTab(from old: URL, to new: URL) -> Bool {
        let move = FileMove(from: old.path(percentEncoded: false), to: new.path(percentEncoded: false))
        guard let covered = move.covered(open: buffers.keys.filter { !$0.isUntitled }.map { $0.path(percentEncoded: false) })
        else { return false }
        showAlert("“\((covered as NSString).lastPathComponent)” is open, and its file was deleted.",
                  info: "Its text is only in that tab. Save or close it first.")
        return true
    }

    /// Points tabs at their new location after a rename.
    private func retargetBuffers(from old: URL, to new: URL) {
        let move = FileMove(from: old.path(percentEncoded: false), to: new.path(percentEncoded: false))
        func moved(_ url: URL) -> URL? {
            move.target(of: url.path(percentEncoded: false)).map {
                Self.normalized(URL(filePath: $0), isDirectory: url.hasDirectoryPath)
            }
        }
        for (url, buffer) in buffers {
            guard let target = moved(url) else { continue }
            buffers[url] = nil
            buffers[target] = buffer
            buffer.move(to: target)
            // A `based --wait` on it ends when the tab closes under its new name (#136).
            CLIBridge.shared.tabMoved(url, to: target)
        }
        // In one go: a pane whose tabs still had the old name would lose its editors.
        var tabs = paneTabs
        for pane in layout.panes { tabs[pane]?.retarget(moved) }
        paneTabs = tabs
        if let selection, let target = moved(selection) { self.selection = target }
        quickOpen.noteMoved { moved($0) }
    }

    /// The tree's form of a URL: a plain file path, with a trailing slash for folders.
    private static func normalized(_ url: URL, isDirectory: Bool) -> URL {
        // Not `standardizedFileURL`: it turns /private/tmp into /tmp, and the tree keeps
        // paths as listed.
        URL(filePath: url.path(percentEncoded: false).trimmingTrailingSlash,
            directoryHint: isDirectory ? .isDirectory : .notDirectory)
    }

    private static func url(_ url: URL, isInside container: URL) -> Bool {
        let path = url.path(percentEncoded: false).trimmingTrailingSlash
        let containerPath = container.path(percentEncoded: false).trimmingTrailingSlash
        return path == containerPath || path.hasPrefix(containerPath + "/")
    }

    private func showAlert(_ message: String, info: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = info
        alert.runModal()
    }

    // MARK: Session

    /// Reopens the tabs the project had last time, with their cursor and scroll
    /// positions (unless turned off in Settings).
    private func restoreSession() {
        guard EditorSettings.shared.restoresTabs,
              let session = ProjectSessionStore.session(for: rootURL)
                ?? formerRoots.lazy.compactMap({ ProjectSessionStore.session(for: URL(filePath: $0, directoryHint: .isDirectory)) }).first
        else { return }
        isRestoringSession = true
        defer { isRestoringSession = false }

        isSidebarVisible = session.isSidebarVisible
        if let width = session.sidebarWidth { sidebarWidth = width }
        isRightSidebarVisible = session.isRightSidebarVisible ?? false
        rightSidebarMode = session.rightSidebarMode.flatMap(RightSidebarMode.init(rawValue:)) ?? .outline
        if let width = session.rightSidebarWidth { rightSidebarWidth = width }
        // The files that are still there, by the path they were saved under.
        var reopened: [String: URL] = [:]
        var order: [URL] = []
        for tab in session.tabs {
            let url = sessionURL(for: tab.path)
            var isDirectory: ObjCBool = false
            guard buffers[url] == nil,
                  FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory),
                  !isDirectory.boolValue else { continue }
            let buffer = makeBuffer(for: url, isRestricted: tab.isRestricted == true)
            buffer.awaitsPreferredView = true
            buffers[url] = buffer
            reopened[tab.path] = url
            order.append(url)
            buffer.textController?.restorePosition(cursor: tab.cursor, topLine: tab.topLine)
        }

        var layout = PaneLayout()
        var tabs: [PaneLayout.PaneID: PaneTabs] = [:]
        var focused = layout.panes[0]
        if let split = session.split, split.layout.isSplit, split.layout.isConsistent {
            layout = split.layout
            var placed = Set<URL>()
            for pane in split.panes where layout.contains(pane.id) && tabs[pane.id] == nil {
                // Text can be open in several panes; an image, a PDF or a video in one.
                let urls = pane.tabs.compactMap { reopened[$0] }.filter {
                    placed.insert($0).inserted || buffers[$0]?.allowsSeveralPanes == true
                }
                tabs[pane.id] = PaneTabs(
                    tabs: urls, active: pane.activeTab.flatMap { reopened[$0] },
                    passing: pane.passingTab.flatMap { reopened[$0] }
                )
            }
            // A pane none of whose files are left has nothing to come back with.
            for pane in layout.panes where tabs[pane]?.isEmpty != false {
                if layout.remove(pane) != nil { tabs[pane] = nil }
            }
            if layout.contains(split.focused) { focused = split.focused } else { focused = layout.panes[0] }
            // A tab no pane was saved with goes in the focused one.
            let rest = order.filter { !placed.contains($0) }
            if !rest.isEmpty {
                let kept = tabs[focused] ?? PaneTabs()
                tabs[focused] = PaneTabs(tabs: kept.tabs + rest, active: kept.active, passing: kept.passing)
            }
        } else {
            tabs[focused] = PaneTabs(
                tabs: order, active: session.activeTab.map(sessionURL(for:)),
                passing: session.passingTab.map(sessionURL(for:))
            )
        }
        self.layout = layout
        paneTabs = tabs
        focusedPane = focused
        if let active = activeTab {
            activate(active, keepsTab: false)
            reveal(active)
        }
    }

    /// Remembers the open tabs; called on changes (batched), on close and on quit.
    func saveSession() {
        sessionSaveTask?.cancel()
        sessionSaveTask = nil
        guard !keepsNoSession else { return }
        // Untitled tabs have nothing on disk to reopen.
        let tabs = openTabs.filter { !$0.isUntitled }.map { url in
            let controller = buffers[url]?.textController
            return ProjectSession.Tab(
                path: relativePath(of: url),
                cursor: controller?.cursorLocation,
                topLine: controller?.savedTopLine,
                isRestricted: buffers[url]?.isRestricted == true ? true : nil
            )
        }
        func path(_ url: URL?) -> String? {
            url.flatMap { $0.isUntitled ? nil : relativePath(of: $0) }
        }
        // A single pane is saved as the tabs alone, as it was before there were panes.
        let split = layout.isSplit ? ProjectSession.Split(
            layout: layout,
            panes: layout.panes.map { pane in
                .init(
                    id: pane, tabs: self.tabs(in: pane).compactMap { path($0) },
                    activeTab: path(activeTab(in: pane)), passingTab: path(passingTab(in: pane))
                )
            },
            focused: focusedPane
        ) : nil
        let session = ProjectSession(
            tabs: tabs,
            activeTab: path(activeTab),
            passingTab: layout.isSplit ? nil : path(passingTab(in: focusedPane)),
            isSidebarVisible: isSidebarVisible,
            sidebarWidth: sidebarWidth,
            isRightSidebarVisible: isRightSidebarVisible,
            rightSidebarMode: rightSidebarMode.rawValue,
            rightSidebarWidth: rightSidebarWidth,
            split: split,
            savedAt: .now
        )
        ProjectSessionStore.save(session, for: rootURL)
    }

    private func scheduleSessionSave() {
        guard !isRestoringSession, !keepsNoSession else { return }
        sessionSaveTask?.cancel()
        sessionSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.saveSession()
        }
    }

    /// A saved path: relative to the project, or absolute.
    private func sessionURL(for path: String) -> URL {
        let absolute = path.hasPrefix("/") ? path : rootURL.path(percentEncoded: false).trimmingTrailingSlash + "/" + path
        return URL(filePath: absolute, directoryHint: .notDirectory)
    }

    // MARK: Hot exit (#97)

    /// Which buffer, at which revision of its text, a copy was written from.
    private struct BackupStamp: Equatable {
        let buffer: ObjectIdentifier
        let revision: Int
        /// The version of the file the text is based on: Keep My Edits changes it, not the text (#137).
        let base: Data?

        /// A write that failed: the copy on disk, if any, is older than any revision, and still this window's to delete.
        var failed: BackupStamp { BackupStamp(buffer: buffer, revision: .min, base: base) }
    }

    /// The copies this window wrote or took back at launch: the only ones it ever deletes.
    @ObservationIgnored private var backupLedger = HotExit.Ledger<BackupStamp>()
    @ObservationIgnored private var backupTask: Task<Void, Never>?
    /// The first edit not copied yet, so a long run of typing is copied too (`HotExit.writeDelay`).
    @ObservationIgnored private var firstPendingEdit: ContinuousClock.Instant?
    /// Don't Save was chosen when the window closed or Based quit: the copies go with the edits.
    @ObservationIgnored private var discardsUnsavedEdits = false

    /// Don't Save holds for the quit or close it was given in. A quit cancelled in another window leaves it set, and
    /// the next quit, which asks nothing when every edit is kept, would delete this window's copies (#137).
    func forgetDontSave() { discardsUnsavedEdits = false }
    /// Every unsaved tab had its copy as it is when quitting last looked (`syncBackups(wait: true)`).
    @ObservationIgnored private(set) var keepsAllUnsavedEdits = false
    @ObservationIgnored private var isRestoringBackups = false

    private var backupRoot: String { rootURL.path(percentEncoded: false).trimmingTrailingSlash }
    /// Where the project's folder was before it was moved or renamed.
    private var formerRoots: [String] { RecentProjectsStore.shared.formerPaths(ofProjectAt: backupRoot) }

    private func watchKeptText(of buffer: EditorBuffer) {
        buffer.onKeptTextChange = { [weak self, weak buffer] in
            guard let self, let buffer else { return }
            self.scheduleBackup(soon: !buffer.needsSaving)
        }
    }

    /// The tabs whose text is kept now, by copy name (none with hot exit off, or outside a project window).
    private func keptBuffers() -> [String: EditorBuffer] {
        guard kind == .project, EditorSettings.shared.keepsUnsavedEdits else { return [:] }
        var kept: [String: EditorBuffer] = [:]
        for url in openTabs {
            guard let buffer = buffers[url], let controller = buffer.textController, buffer.needsSaving else { continue }
            // The storage's length, without a copy of the text.
            let length = controller.textView.textStorage?.length ?? (controller.textView.string as NSString).length
            guard HotExit.keeps(needsSaving: true, isText: true, textLength: length) else { continue }
            kept[backupName(of: buffer)] = buffer
        }
        return kept
    }

    private func backupName(of buffer: EditorBuffer) -> String {
        buffer.isUntitled
            ? HotExit.fileName(kind: .untitled, path: buffer.url.lastPathComponent)
            : HotExit.fileName(kind: .file, path: buffer.url.path(percentEncoded: false))
    }

    private func stamp(of buffer: EditorBuffer) -> BackupStamp {
        BackupStamp(buffer: ObjectIdentifier(buffer), revision: buffer.textRevision, base: buffer.baseDigest)
    }

    private func backupEntry(of buffer: EditorBuffer) -> HotExit.Entry? {
        guard let controller = buffer.textController else { return nil }
        return HotExit.Entry(
            kind: buffer.isUntitled ? .untitled : .file,
            path: buffer.isUntitled ? buffer.url.lastPathComponent : buffer.url.path(percentEncoded: false),
            text: controller.textView.string,
            encoding: buffer.encoding.rawValue,
            hasByteOrderMark: buffer.hasByteOrderMark,
            baseDigest: buffer.baseDigest.map(HotExit.hex),
            cursor: controller.cursorLocation,
            topLine: controller.savedTopLine,
            savedAt: .now, isRestricted: buffer.isRestricted ? true : nil
        )
    }

    /// After an edit: the copies are written once typing pauses. `soon`: at once (a tab closed, saved or reverted).
    private func scheduleBackup(soon: Bool) {
        guard kind == .project, !isRestoringSession, !isRestoringBackups else { return }
        let now = ContinuousClock.now
        let first = firstPendingEdit ?? now
        firstPendingEdit = first
        let delay = HotExit.writeDelay(sinceFirstPendingEdit: now - first, soon: soon)
        backupTask?.cancel()
        backupTask = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            self?.syncBackups()
        }
    }

    /// Brings the window's copies in step with its tabs: writes the ones whose text changed, deletes those of tabs
    /// saved, reverted or closed. `wait` (quitting): every kept tab is written again, before this returns, and
    /// `keepsAllUnsavedEdits` says whether each unsaved tab has its copy.
    @discardableResult
    func syncBackups(wait: Bool = false) -> Bool {
        backupTask?.cancel()
        backupTask = nil
        firstPendingEdit = nil
        guard kind == .project, let store = HotExit.Store.shared else { return false }
        let root = backupRoot
        let kept = keptBuffers()
        let wanted = kept.mapValues(stamp(of:))
        if wait {
            store.drain()
            for name in backupLedger.written.keys where wanted[name] == nil { deleteBackup(name, now: true) }
            for (name, buffer) in kept {
                guard let stamp = wanted[name], let entry = backupEntry(of: buffer) else { continue }
                backupLedger.written[name] = store.writeNow(entry, named: name, root: root) ? stamp : stamp.failed
            }
        } else {
            let plan = backupLedger.plan(wanted: wanted)
            for name in plan.delete { deleteBackup(name, now: false) }
            for name in plan.write {
                guard let buffer = kept[name], let stamp = wanted[name], let entry = backupEntry(of: buffer) else { continue }
                // Counted as written at once, so a tab closed meanwhile has its copy deleted after it.
                backupLedger.written[name] = stamp
                store.write(entry, named: name, root: root) { [weak self] ok in
                    if !ok, self?.backupLedger.written[name] == stamp { self?.backupLedger.written[name] = stamp.failed }
                }
            }
        }
        let current = unsavedBuffers.allSatisfy { buffer in
            backupLedger.written[backupName(of: buffer)] == stamp(of: buffer)
        }
        if wait { keepsAllUnsavedEdits = current }
        return current
    }

    private func deleteBackup(_ name: String, now: Bool) {
        guard let store = HotExit.Store.shared else { return }
        if now { store.deleteNow(named: name, root: backupRoot) } else { store.delete(named: name, root: backupRoot) }
        backupLedger.written[name] = nil
    }

    /// Set once quitting is certain: the windows closing on the way out keep their copies.
    static var isQuitting = false

    /// The window is closing: on the way out of a quit its copies are what the next launch brings back; closed by the
    /// user, or after Don't Save, they go (closing asked about every unsaved tab first).
    func settleBackups() {
        guard kind == .project else { return }
        if Self.isQuitting, !discardsUnsavedEdits {
            syncBackups(wait: true)
        } else {
            backupTask?.cancel()
            backupTask = nil
            for name in backupLedger.written.keys { deleteBackup(name, now: true) }
        }
    }

    /// At launch, after the session's tabs: each unsaved tab hot exit kept comes back with its text, edited and
    /// unsaved, at its cursor. Files on disk are never written. A file another app changed since gets the edits on
    /// top, flagged, so Save asks; a deleted file comes back as one; a copy that is no longer needed goes; one that
    /// can't be put back stays for a later launch.
    private func restoreBackups() {
        guard let store = HotExit.Store.shared else { return }
        for former in formerRoots { store.adopt(from: former, to: backupRoot) }
        let found = store.entries(root: backupRoot).sorted { $0.entry.savedAt < $1.entry.savedAt }
        guard !found.isEmpty else { return }
        isRestoringBackups = true
        defer { isRestoringBackups = false }
        var added: [URL] = []
        for (name, entry) in found {
            let encoding = String.Encoding(rawValue: entry.encoding)
            let buffer: EditorBuffer
            switch entry.kind {
            case .untitled:
                let url = URL.untitled(entry.path)
                guard buffers[url] == nil else { continue }
                buffer = EditorBuffer(untitledName: entry.path)
                buffer.reading = reading
                watchKeptText(of: buffer)
                buffer.textController?.textView.string = entry.text
            case .file:
                let url = URL(filePath: entry.path, directoryHint: .notDirectory)
                let disk = try? Data(contentsOf: url)
                // There but not readable (a folder now, no permission): left for a later launch.
                if disk == nil, FileManager.default.fileExists(atPath: entry.path) { continue }
                let restoration = HotExit.restoration(of: entry, disk: disk)
                switch restoration {
                case .leave:
                    continue
                case .redundant:
                    store.deleteNow(named: name, root: backupRoot)
                    continue
                case .missingFile:
                    guard buffers[url] == nil else { continue }
                    buffer = wire(EditorBuffer(recovering: url, text: entry.text, encoding: encoding,
                                               hasByteOrderMark: entry.hasByteOrderMark))
                    if entry.isRestricted == true { buffer.restrictForOutsideOpen() }
                case .edits, .editsOverChangedFile:
                    buffer = buffers[url] ?? makeBuffer(for: url, isRestricted: entry.isRestricted == true)
                    guard buffer.textController != nil else { continue }
                    buffer.restoreEdits(entry.text, encoding: encoding, hasByteOrderMark: entry.hasByteOrderMark,
                                        basedOn: entry.baseDigest.flatMap(HotExit.data(fromHex:)),
                                        changedOnDisk: restoration == .editsOverChangedFile)
                }
            }
            if buffers[buffer.url] == nil {
                buffers[buffer.url] = buffer
                added.append(buffer.url)
            }
            buffer.textController?.restorePosition(cursor: entry.cursor, topLine: entry.topLine)
            backupLedger.written[name] = stamp(of: buffer)
        }
        guard !added.isEmpty else { return }
        // Tabs the session did not have go at the end of the focused pane, and the last of them shows.
        var tabs = paneTabs[focusedPane, default: PaneTabs()]
        for url in added { tabs.insert(url, at: tabs.tabs.count) }
        paneTabs[focusedPane] = tabs
        if let active = activeTab { activate(active, keepsTab: false) }
    }

    // MARK: Saving

    /// A saved Justfile, formatted by `just --dump` and saved again when that changes it. `just` reads the file
    /// itself, so its imports resolve from the file's own folder; one undo brings the unformatted text back.
    private func formatAfterSaving(_ buffer: EditorBuffer) throws {
        guard buffer.language == .just, EditorSettings.shared.formatsJustfilesOnSave,
              let controller = buffer.textController,
              var formatted = JustFormatter.format(buffer.url.resolvingSymlinksInPath()) else { return }
        // `just --dump` prints LF; a file that uses CRLF or CR keeps its line endings.
        let lineEnding = controller.lineEnding
        if lineEnding != "\n" { formatted = formatted.replacingOccurrences(of: "\n", with: lineEnding) }
        guard formatted != controller.textView.string else { return }
        controller.replaceText(with: formatted, actionName: "Format")
        do {
            try buffer.save()
        } catch {
            // replaceText leaves dirtiness alone (it is for text that matches the file); this text doesn't.
            buffer.textDidChange(to: controller.textView.string as NSString)
            throw error
        }
    }

    func saveActive() {
        guard let buffer = activeBuffer else { return }
        if buffer.isUntitled {
            saveActiveAs()
        } else {
            save(buffer)
        }
    }

    /// Saves every edited file. Untitled ones are left for their own Save, since each
    /// needs a name.
    func saveAll() {
        // `needsSaving`: also a tab whose file was deleted on disk, which ⌘S and closing treat as unsaved (#94).
        for buffer in buffers.values where buffer.needsSaving && !buffer.isUntitled {
            save(buffer)
        }
    }

    @discardableResult
    private func save(_ buffer: EditorBuffer) -> Bool {
        // Untitled: ask where, in a panel of its own (this runs inside other prompts).
        if buffer.isUntitled {
            let panel = savePanel(for: buffer)
            guard panel.runModal() == .OK, let url = panel.url else { return false }
            return save(buffer, as: url)
        }
        if DiskSync.asksBeforeSaving(buffer.diskChange()), !confirmOverwrite(buffer) {
            return false
        }
        do {
            try buffer.save()
            try formatAfterSaving(buffer)
            return true
        } catch {
            NSAlert(error: error).runModal()
            return false
        }
    }

    /// The file changed on disk while it had unsaved edits here. Returns `true` to
    /// write Based's version over it.
    private func confirmOverwrite(_ buffer: EditorBuffer) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "“\(buffer.name)” was changed by another app."
        alert.informativeText = "Saving replaces those changes with yours. Revert discards your unsaved edits and shows the file as it is on disk (you can undo it)."
        alert.addButton(withTitle: "Save Anyway")
        alert.addButton(withTitle: "Revert")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return true
        case .alertSecondButtonReturn:
            buffer.revertToDisk()
            return false
        default:
            return false
        }
    }

    /// Returns `true` if the tab may be closed.
    private func confirmDiscardOrSave(_ buffer: EditorBuffer) -> Bool {
        let alert = NSAlert()
        (alert.messageText, alert.informativeText) = savePrompt(for: buffer)
        alert.addButton(withTitle: "Save")
        addDontSaveButton(to: alert)
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return save(buffer)
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }

    // MARK: Closing the window

    /// Edited files, in tab order.
    var unsavedBuffers: [EditorBuffer] {
        openTabs.compactMap { buffers[$0] }.filter(\.needsSaving)
    }

    /// Asks, in sheets on `window`, whether to save edited files and whether to end the
    /// programs running in its terminals before the window closes or the app quits.
    /// `completion(true)` means go ahead: everything was saved, or the user chose not
    /// to save, and no program runs or the user chose to end them.
    func confirmClosing(in window: NSWindow, completion: @escaping (Bool) -> Void) {
        let completion: (Bool) -> Void = { [weak self] proceed in
            // Cancelled after Don't Save: the window stays, and so do its edits and their copies.
            if !proceed { self?.discardsUnsavedEdits = false }
            completion(proceed)
        }
        confirmSaving(in: window) { [weak self] proceed in
            guard proceed, let self else { return completion(proceed) }
            self.confirmEndingTerminalJobs(in: window, completion: completion)
        }
    }

    /// Quitting asks about unsaved files only when hot exit has not kept them all (see `syncBackups(wait:)`), and
    /// about running terminal programs as closing does.
    var needsQuittingConfirmation: Bool {
        (hasUnsavedChanges && !keepsAllUnsavedEdits) || hasRunningTerminalJob
    }

    /// What quitting asks in this window: as closing it, without the question about unsaved files when hot exit has
    /// kept them all.
    func confirmQuitting(in window: NSWindow, completion: @escaping (Bool) -> Void) {
        guard keepsAllUnsavedEdits else { return confirmClosing(in: window, completion: completion) }
        confirmEndingTerminalJobs(in: window, completion: completion)
    }

    /// Asks whether to end the programs running in this window's terminals, which closing or quitting does (#103).
    private func confirmEndingTerminalJobs(in window: NSWindow, completion: @escaping (Bool) -> Void) {
        // Looked at again here: a program may have ended while the first sheet was up.
        let running = terminals.filter(\.hasRunningJob)
        guard !running.isEmpty else { return completion(true) }
        let alert = NSAlert()
        alert.messageText = running.count == 1
            ? "A program is still running in “\(running[0].name)”. End it?"
            : "Programs are still running in \(running.count) terminals of “\(name)”. End them?"
        alert.informativeText = "Closing stops them, and what they have not saved is lost."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "End and Close").makeDestructiveChoice()
        alert.beginSheetModal(for: window) { completion($0 == .alertSecondButtonReturn) }
    }

    private func confirmSaving(in window: NSWindow, completion: @escaping (Bool) -> Void) {
        let unsaved = unsavedBuffers
        guard !unsaved.isEmpty else {
            completion(true)
            return
        }
        hideQuickOpen()

        let alert = NSAlert()
        if unsaved.count == 1 {
            (alert.messageText, alert.informativeText) = savePrompt(for: unsaved[0])
            alert.addButton(withTitle: "Save")
        } else {
            alert.messageText = "Do you want to save the changes you made to \(unsaved.count) files in “\(name)”?"
            let names = unsaved.prefix(5).map(\.name).formatted(.list(type: .and))
            let more = unsaved.count > 5 ? " and \(unsaved.count - 5) more" : ""
            alert.informativeText = "\(names)\(more)\n\nYour changes will be lost if you don’t save them."
            alert.addButton(withTitle: "Save All")
        }
        addDontSaveButton(to: alert)
        alert.addButton(withTitle: "Cancel")

        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return completion(true) }
            switch response {
            case .alertFirstButtonReturn:
                // Stop at the first file that fails to save (or whose save is cancelled).
                let saved = unsaved.allSatisfy { !$0.needsSaving || self.save($0) }
                completion(saved)
            case .alertSecondButtonReturn:
                // Don't Save: hot exit must not bring the edits back either.
                self.discardsUnsavedEdits = true
                completion(true)
            default:
                completion(false)
            }
        }
    }

    /// What closing asks about one file: its edits or, for a file deleted on disk with none, the text only its tab
    /// still has (#94).
    private func savePrompt(for buffer: EditorBuffer) -> (message: String, information: String) {
        if !buffer.isDirty, buffer.isMissingOnDisk {
            return ("“\(buffer.name)” was deleted from disk. Do you want to save it again?",
                    "Its text is only in this tab, and will be lost if you don’t save it.")
        }
        return ("Do you want to save the changes you made to “\(buffer.name)”?",
                "Your changes will be lost if you don’t save them.")
    }

    private func addDontSaveButton(to alert: NSAlert) {
        let button = alert.addButton(withTitle: "Don’t Save")
        button.keyEquivalent = "d"
        button.keyEquivalentModifierMask = .command
    }
}

extension NSButton {
    /// A button that can't be taken back: Return doesn't press it (Cancel takes Escape), ⌘⌫ does.
    func makeDestructiveChoice() {
        hasDestructiveAction = true
        keyEquivalent = "\u{8}"
        keyEquivalentModifierMask = .command
    }
}

/// Keeps the Create and Switch button off while the name field is empty or names a branch there is, and says why
/// under the field.
private final class BranchNameWatcher: NSObject, NSTextFieldDelegate {
    let button: NSButton
    let note: NSTextField
    let problem: (String) -> String?
    init(button: NSButton, note: NSTextField, problem: @escaping (String) -> String?) {
        self.button = button
        self.note = note
        self.problem = problem
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        let problem = problem(field.stringValue)
        button.isEnabled = !field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && problem == nil
        note.stringValue = problem ?? ""
    }
}
