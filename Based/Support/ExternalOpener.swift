import AppKit
import SwiftUI

/// Opens what's handed to Based from outside the project tree: Finder's Open With,
/// files dropped on the Dock icon or the welcome window, the Open panel, `open -a`.
///
/// A folder opens as a project. A file opens as a tab in the open project that
/// contains it; otherwise in a window for the recent project or git repository it
/// belongs to, or else for the folder it's in. A Markdown or HTML file no open
/// project contains opens in a reader window instead, rooted where a project
/// window would be: the open reader that contains it if there is one, so two
/// documents of one repository share a window as tabs.
///
/// Each comes as an `OutsideFile`, its symlinks resolved once: everything here is
/// decided on the file it resolved to, and that file opens, under the name it came by (#101).
///
/// Observable for its list of open project windows only, which Settings › Fonts & Colors › Window Color lists: it
/// missed a window opened or closed while Settings was open.
@Observable
final class ExternalOpener {
    static let shared = ExternalOpener()
    private init() {}

    /// SwiftUI's window opener, handed over by the menu commands (which exist even
    /// with no window open, as when Finder launches Based with a file) and by the
    /// windows: the app delegate, where Finder's requests arrive, has no environment
    /// to read it from.
    @ObservationIgnored var openWindow: OpenWindowAction? {
        // Later, as this can be set while SwiftUI is building the menus.
        didSet { DispatchQueue.main.async { self.reopenLastWindows(); self.flush() } }
    }

    /// At launch, once: the project and reader windows open at the last quit.
    @ObservationIgnored private var hasReopened = false

    private func reopenLastWindows() {
        guard !hasReopened, let openWindow else { return }
        hasReopened = true
        let reopensAll = EditorSettings.shared.reopensWindows
        for window in OpenWindowsStore.shared.lastSession {
            switch window {
            case .project(let id):
                guard let project = RecentProjectsStore.shared.project(withID: id) else { continue }
                // A window that holds unsaved text hot exit kept reopens even so: losing the text from view is
                // worse than not following the setting (#97).
                guard reopensAll || HotExit.Store.shared?.hasEntries(root: project.path) == true else { continue }
                openWindow(id: WindowID.workspace, value: id)
            case .reader(let path):
                guard reopensAll else { continue }
                let url = URL(filePath: path)
                guard FileManager.default.fileExists(atPath: path) else { continue }
                pendingReaderFiles[Self.readerKey(for: url)] = []
                openWindow(id: WindowID.reader, value: url.standardizedFileURL)
            }
        }
    }

    /// For the menu commands, whose body runs on every update: sets the opener
    /// only the first time.
    func provide(_ openWindow: OpenWindowAction) {
        if self.openWindow == nil { self.openWindow = openWindow }
    }

    /// Requests that came in before any window could open others (at launch).
    @ObservationIgnored private var queued: [OutsideFile] = []
    /// Files to open once their project's window has loaded.
    @ObservationIgnored private var pendingFiles: [RecentProject.ID: [URL]] = [:]
    private var workspaces: [WeakWorkspace] = []

    private struct WeakWorkspace {
        weak var workspace: WorkspaceModel?
    }

    /// Finder, the Dock, the Open panel and the rest: each resolved here, once.
    func open(_ urls: [URL]) {
        open(urls.map(OutsideFile.init))
    }

    /// `based`, whose paths `CLIBridge` resolved as they arrived.
    func open(_ files: [OutsideFile]) {
        queued += files
        flush()
    }

    /// Lines to go to once these files open (`based file:line`), by `OutsideFile.key`.
    @ObservationIgnored private var pendingLines: [String: Int] = [:]
    /// The names files that came by a link open under, by `OutsideFile.key`.
    @ObservationIgnored private var pendingNames: [String: String] = [:]

    func setLine(_ line: Int, for file: OutsideFile) {
        pendingLines[file.key] = line
    }

    // MARK: Project windows

    /// Called by a project window once its workspace has loaded; opens the files
    /// that were waiting for it.
    func workspaceDidOpen(_ workspace: WorkspaceModel, projectID: RecentProject.ID) {
        workspaces.removeAll { $0.workspace == nil }
        workspaces.append(WeakWorkspace(workspace: workspace))
        OpenWindowsStore.shared.add(.project(projectID), for: workspace)
        for url in pendingFiles.removeValue(forKey: projectID) ?? [] {
            open(url, in: workspace)
        }
    }

    /// The open project windows, by the folder they show (no scratch windows, no readers).
    var openProjectWorkspaces: [WorkspaceModel] {
        workspaces.compactMap(\.workspace).filter { !$0.isScratch }
    }

    /// A project window that couldn't load its folder: the files waiting for it never open.
    func workspaceDidFail(projectID: RecentProject.ID) {
        didNotOpen(pendingFiles.removeValue(forKey: projectID) ?? [])
    }

    func workspaceDidClose(_ workspace: WorkspaceModel) {
        workspaces.removeAll { $0.workspace == nil || $0.workspace === workspace }
        OpenWindowsStore.shared.remove(workspace)
        readers = readers.filter { $0.value.workspace != nil && $0.value.workspace !== workspace }
    }

    /// A file just saved from a scratch window: opens as a tab in the open project that contains it and brings
    /// that window forward. `false` if no open project does.
    func openInOpenProject(_ url: URL) -> Bool {
        workspaces.removeAll { $0.workspace == nil }
        guard let workspace = openWorkspace(containing: url) else { return false }
        open(url, in: workspace, fromOutside: false)
        workspace.window?.makeKeyAndOrderFront(nil)
        return true
    }

    // MARK: Reader windows

    /// Reader windows by their root (`projectFolder(for:)` of their first file).
    @ObservationIgnored private var readers: [String: WeakWorkspace] = [:]
    /// More files for a reader window that is still opening.
    @ObservationIgnored private var pendingReaderFiles: [String: [URL]] = [:]

    /// Called by a reader window once its workspace exists (also when macOS restores
    /// one at launch): shows its file, and any others from its folder that came in
    /// while it opened.
    func readerDidOpen(_ workspace: WorkspaceModel, file: URL) {
        let key = Self.readerKey(for: file)
        readers[key] = WeakWorkspace(workspace: workspace)
        OpenWindowsStore.shared.add(.reader(file.path(percentEncoded: false)), for: workspace)
        openInReader(file, workspace)
        for url in pendingReaderFiles.removeValue(forKey: key) ?? [] {
            openInReader(url, workspace)
        }
    }

    /// A reader window that couldn't load its file (moved or deleted).
    func readerDidFail(file: URL) {
        didNotOpen([file] + (pendingReaderFiles.removeValue(forKey: Self.readerKey(for: file)) ?? []))
    }

    /// Markdown, and HTML pages, which the preview shows as a browser would.
    private static func opensInReader(_ url: URL) -> Bool {
        switch PreviewFormat(url: url) {
        case .markdown, .html: true
        default: false
        }
    }

    /// The root a reader window for `file` gets, symlinks resolved, as `/tmp` and `/private/tmp` are one place.
    private static func readerKey(for file: URL) -> String {
        components(projectFolder(for: file)).joined(separator: "/")
    }

    /// The open reader with the deepest root above `url`.
    private func openReader(containing url: URL) -> WorkspaceModel? {
        readers.values
            .compactMap(\.workspace)
            .filter { Self.relativeComponents(of: url, in: $0.rootURL) != nil }
            .max { Self.components($0.rootURL).count < Self.components($1.rootURL).count }
    }

    /// A tab in the reader, showing the preview, and the file shown in the tree
    /// (which the sidebar shows when it's brought out). Not the preview when a line was asked for: it would hide it.
    private func openInReader(_ url: URL, _ workspace: WorkspaceModel) {
        if !open(url, in: workspace) { workspace.activeBuffer?.setShowingPreview(true) }
    }

    // MARK: Opening

    /// New Window (⇧⌘N, `based` with no arguments): a window of untitled tabs and no folder. Asked before any window
    /// can open others (at launch), it waits like the files do.
    func openScratchWindow() {
        queuedScratchWindows += 1
        flush()
    }

    @ObservationIgnored private var queuedScratchWindows = 0

    private func flush() {
        guard let openWindow else { return }
        for _ in 0..<queuedScratchWindows { openWindow(id: WindowID.scratch, value: UUID()) }
        queuedScratchWindows = 0
        guard !queued.isEmpty else { return }
        let files = queued
        queued = []
        for file in files {
            open(file, openWindow: openWindow)
        }
    }

    private func open(_ file: OutsideFile, openWindow: OpenWindowAction) {
        // Only `url` from here on: the link it may have come by is never looked at again (#101).
        let url = file.url
        // Resolved, so a symlink to a folder is a folder (the key itself doesn't follow links).
        let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        if isDirectory {
            ProjectOpener(openWindow: openWindow).open(url: url)
            return
        }
        if let name = file.linkName { pendingNames[file.key] = name }
        // By the name the tab will show, as its buffer picks Markdown or HTML by it: a `README.md` that links to a
        // page is read as Markdown, not run as HTML.
        let isReadable = Self.opensInReader(url.deletingLastPathComponent().appending(path: file.name))
        if let workspace = openWorkspace(containing: url) {
            let wentToLine = open(url, in: workspace)
            // Markdown and HTML from outside are opened to be read, so they show as
            // a preview, but the project window keeps its own sidebar and terminal.
            // Not when a line was asked for: the preview would hide it (#101).
            if isReadable, !wentToLine { workspace.activeBuffer?.setShowingPreview(true) }
            workspace.window?.makeKeyAndOrderFront(nil)
            return
        }
        // Not in an open project: a reader window (see `WorkspaceModel.readerFile`),
        // one per repository, so its documents share a window as tabs.
        if isReadable {
            let key = Self.readerKey(for: url)
            if let reader = openReader(containing: url) {
                openInReader(url, reader)
                reader.window?.makeKeyAndOrderFront(nil)
            } else if pendingReaderFiles[key] != nil {
                // Its window is on the way (several files opened at once).
                pendingReaderFiles[key]?.append(url)
            } else {
                pendingReaderFiles[key] = []
                openWindow(id: WindowID.reader, value: url.standardizedFileURL)
            }
            return
        }
        do {
            let project = try RecentProjectsStore.shared.register(Self.projectFolder(for: url))
            pendingFiles[project.id, default: []].append(url)
            openWindow(id: WindowID.workspace, value: project.id)
        } catch {
            didNotOpen([url])
            NSAlert(error: error).runModal()
        }
    }

    /// Files that will never get a tab: their line is dropped, and a `based --wait` on one fails (#101, #132).
    private func didNotOpen(_ urls: [URL]) {
        for url in urls {
            pendingLines[CLIMessage.key(url)] = nil
            pendingNames[CLIMessage.key(url)] = nil
            CLIBridge.shared.openFailed(url)
        }
    }

    /// Opens `url` as a tab, its folder spelled the way the project spells its own
    /// files (e.g. `/tmp` vs `/private/tmp`) so it matches the tree's rows and other
    /// tabs. A file that came by a link is titled with the link's name, which also picks
    /// how it is shown: a `README.md` that is a symlink to a page is shown as Markdown,
    /// not run as HTML. Being from outside, its
    /// preview gets no scripts, web or files beyond its folder until allowed. `true` if it went to a line
    /// (`based file:line`).
    @discardableResult
    private func open(_ url: URL, in workspace: WorkspaceModel, fromOutside: Bool = true) -> Bool {
        let root = workspace.rootURL
        let folder = url.deletingLastPathComponent()
        var target = url
        if Self.components(folder) == Self.components(root) {
            target = root.appending(path: url.lastPathComponent, directoryHint: .notDirectory)
        } else if let relative = Self.relativeComponents(of: folder, in: root) {
            target = relative.reduce(root) { $0.appending(path: $1, directoryHint: .isDirectory) }
                .appending(path: url.lastPathComponent, directoryHint: .notDirectory)
        }
        let line = pendingLines.removeValue(forKey: CLIMessage.key(url))
        let name = pendingNames.removeValue(forKey: CLIMessage.key(url))
        workspace.open(target, preferSource: line != nil, named: name)
        if fromOutside { workspace.buffers[target]?.restrictForOutsideOpen() }
        workspace.reveal(target)
        if let line { workspace.goToLine(line) }
        return line != nil
    }

    /// The open project window whose folder is exactly `folder`.
    func openWorkspace(at folder: URL) -> WorkspaceModel? {
        workspaces.removeAll { $0.workspace == nil }
        return workspaces.compactMap(\.workspace).first {
            !$0.isScratch && Self.components($0.rootURL) == Self.components(folder)
        }
    }

    /// The open project with the deepest root above `url`.
    private func openWorkspace(containing url: URL) -> WorkspaceModel? {
        workspaces
            .compactMap(\.workspace)
            .filter { Self.relativeComponents(of: url, in: $0.rootURL) != nil }
            .max { Self.components($0.rootURL).count < Self.components($1.rootURL).count }
    }

    /// The folder to open a project window on for a file no open project contains:
    /// the deepest recent project above it, else the nearest git repository below
    /// the home folder, else the file's own folder.
    static func projectFolder(for url: URL) -> URL {
        let recent = RecentProjectsStore.shared.projects
            .map { URL(filePath: $0.path, directoryHint: .isDirectory) }
            .filter { relativeComponents(of: url, in: $0) != nil }
            .max { components($0).count < components($1).count }
        if let recent { return recent }

        let folder = url.deletingLastPathComponent()
        let home = components(URL(filePath: RealHome.path, directoryHint: .isDirectory))
        // Only below the home folder: a file elsewhere (/tmp, a mounted disk) gets its
        // own folder, not whatever repository happens to be above it.
        guard components(folder).starts(with: home) else { return folder }
        var candidate = folder
        while components(candidate).count > home.count {
            let git = candidate.appending(path: ".git").path(percentEncoded: false)
            if FileManager.default.fileExists(atPath: git) { return candidate }
            candidate = candidate.deletingLastPathComponent()
        }
        return folder
    }

    private static func components(_ url: URL) -> [String] {
        url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
    }

    /// Path components of `url` below `root`, or `nil` if it isn't inside it.
    private static func relativeComponents(of url: URL, in root: URL) -> [String]? {
        let rootComponents = components(root)
        let urlComponents = components(url)
        guard urlComponents.count > rootComponents.count, urlComponents.starts(with: rootComponents) else { return nil }
        return Array(urlComponents.dropFirst(rootComponents.count))
    }
}
