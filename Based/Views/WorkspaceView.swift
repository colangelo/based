import AppKit
import SwiftUI

/// Window root for a workspace: resolves the project bookmark, then shows the editor.
struct WorkspaceWindow: View {
    var projectID: RecentProject.ID?
    /// Set instead of `projectID` for a reader window (see `WorkspaceModel.readerFile`).
    var readerFile: URL?
    /// A window from New Window (⇧⌘N): untitled tabs and no folder (see `WorkspaceModel.Kind.scratch`).
    /// Becomes a project window when its first tab is saved.
    var isScratch = false

    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.dismiss) private var dismiss
    @State private var workspace: WorkspaceModel?
    @State private var errorMessage: String?

    @MainActor private static var openCount = 0

    var body: some View {
        Group {
            if let workspace {
                // Rebuilt when a scratch window turns into a project window: nothing of the old model's views stays.
                WorkspaceView(workspace: workspace)
                    .id(ObjectIdentifier(workspace))
            } else if let errorMessage {
                ContentUnavailableView {
                    Label("Can’t Open Project", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("Open Project…") { ProjectOpener(openWindow: openWindow).chooseAndOpen() }
                        .glassButtonStyle(prominent: true)
                }
                .frame(minWidth: 500, minHeight: 360)
            } else {
                // Must be a real view: onAppear doesn't fire on an empty Group.
                ProgressView()
                    .frame(minWidth: 500, minHeight: 360)
            }
        }
        .onAppear {
            ExternalOpener.shared.openWindow = openWindow
            Self.openCount += 1
            dismissWindow(id: WindowID.welcome)
            load()
        }
        .onDisappear {
            if workspace == nil {
                // One that showed an error: files still on their way to it never open (#136).
                if let projectID {
                    ExternalOpener.shared.workspaceDidCloseUnloaded(projectID: projectID)
                } else if let readerFile {
                    ExternalOpener.shared.readerDidCloseUnloaded(file: readerFile)
                }
            }
            if let workspace, KeyWorkspace.shared.current === workspace {
                KeyWorkspace.shared.current = nil
            }
            if let workspace { ExternalOpener.shared.workspaceDidClose(workspace) }
            workspace?.close()
            Self.openCount -= 1
            if Self.openCount == 0 {
                openWindow(id: WindowID.welcome)
            }
        }
    }

    private func load() {
        guard workspace == nil else { return }
        if isScratch {
            let scratch = WorkspaceModel.scratch()
            scratch.promoteScratch = { [weak scratch] file in
                if let scratch { promote(scratch, saving: file) }
            }
            scratch.openFolderInScratch = { [weak scratch] folder in
                if let scratch { promote(scratch, toFolder: folder) }
            }
            workspace = scratch
            return
        }
        if let readerFile {
            guard FileManager.default.fileExists(atPath: readerFile.path(percentEncoded: false)) else {
                errorMessage = "“\(readerFile.lastPathComponent)” may have been moved, renamed or deleted."
                // Opened again, SwiftUI brings this window forward instead of making one: it loads again then (#136).
                ExternalOpener.shared.readerDidFail(file: readerFile) { load() }
                return
            }
            let workspace = WorkspaceModel(
                rootURL: ExternalOpener.projectFolder(for: readerFile), kind: .reader(readerFile),
                reading: OpenWindowsStore.shared.reading(for: .reader(readerFile.path(percentEncoded: false))))
            self.workspace = workspace
            errorMessage = nil
            ExternalOpener.shared.readerDidOpen(workspace, file: readerFile)
            return
        }
        guard let projectID else {
            // e.g. a restored window that never had a project: just close it, once AppKit is
            // done showing it. Closing a window while it's still being ordered in can throw
            // inside AppKit (issue #39, a new window tab).
            DispatchQueue.main.async { dismiss() }
            return
        }
        do {
            let url = try RecentProjectsStore.shared.resolveURL(for: projectID)
            let workspace = WorkspaceModel(rootURL: url, reading: OpenWindowsStore.shared.reading(for: .project(projectID)))
            self.workspace = workspace
            errorMessage = nil
            ExternalOpener.shared.workspaceDidOpen(workspace, projectID: projectID)
        } catch {
            errorMessage = error.localizedDescription
            ExternalOpener.shared.workspaceDidFail(projectID: projectID) { load() }
        }
    }
}

extension WorkspaceWindow {
    /// The first tab of a scratch window was saved to `file`. If a window already has that folder open the file
    /// goes there as a tab, and this window closes once it has no tabs left. Otherwise this very window becomes the
    /// project window of the file's folder: the same window, so the same place and size, with the saved file and
    /// the other tabs, the sidebar still hidden (⌘B brings the folder's tree, with the file selected).
    fileprivate func promote(_ scratch: WorkspaceModel, saving file: URL) {
        guard workspace === scratch else { return }
        if ExternalOpener.shared.openInOpenProject(file) {
            scratch.closeTab(file)
            if scratch.openTabs.isEmpty { scratch.window?.close() }
            return
        }
        let folder = file.deletingLastPathComponent()
        promote(scratch, toFolder: folder, forFile: !ExternalOpener.isRepository(folder))
    }

    /// This scratch window becomes the project window of `folder`, with its tabs, in the same place and size, the
    /// sidebar as it was (showing the folder's tree once it's open). A folder already open in a window: that window
    /// comes forward, and this one stays as it is.
    fileprivate func promote(_ scratch: WorkspaceModel, toFolder folder: URL, forFile: Bool = false) {
        guard workspace === scratch else { return }
        if let open = ExternalOpener.shared.openWorkspace(at: folder) {
            open.window?.makeKeyAndOrderFront(nil)
            return
        }
        do {
            let project = try RecentProjectsStore.shared.register(folder, forFile: forFile)
            let root = (try? RecentProjectsStore.shared.resolveURL(for: project.id)) ?? folder
            // The same window: its reading choices stay.
            let model = WorkspaceModel(rootURL: root, restoresSession: false, reading: scratch.reading.choices)
            model.window = scratch.window
            model.keepsWindowFrame = true
            model.adoptTabs(of: scratch)
            model.isSidebarVisible = scratch.isSidebarVisible
            model.isRightSidebarVisible = scratch.isRightSidebarVisible
            model.rightSidebarMode = scratch.rightSidebarMode
            model.rightSidebarWidth = scratch.rightSidebarWidth
            let wasKey = KeyWorkspace.shared.current === scratch
            scratch.close()
            workspace = model
            if wasKey { KeyWorkspace.shared.current = model }
            ExternalOpener.shared.workspaceDidOpen(model, projectID: project.id)
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}

enum WorkspaceLayout {
    /// Height of the title bar row that holds the traffic lights and the tabs.
    static let titleBarHeight: CGFloat = 36
    /// Room for the traffic lights when the sidebar is hidden.
    static let trafficLightsWidth: CGFloat = 78
    /// The terminal's and the right sidebar's buttons, in the window's other top corner. A reader window has no terminal.
    static func trailingButtonsWidth(isReader: Bool) -> CGFloat { isReader ? 26 : 52 }
    /// Smallest corner radius of the editor card; corners near the window's are concentric with it.
    static let cardCornerRadius: CGFloat = 10
    static let cardInset: CGFloat = 6
    /// How much of the sidebar list's built-in top inset to hide.
    static let sidebarListTopTrim: CGFloat = 8
    static let sidebarWidthRange: ClosedRange<Double> = 220...480
    /// The width last set in any window, where a new window's sidebar starts.
    static let lastSidebarWidthKey = "sidebarWidth"
    static let rightSidebarWidthRange: ClosedRange<Double> = 220...480
    static let lastRightSidebarWidthKey = "rightSidebarWidth"
    static let editorMinWidth: CGFloat = 420
    /// Fits the narrowest sidebar beside the narrowest editor, and the right sidebar
    /// too while it's shown.
    static func windowMinWidth(withRightSidebar: Bool) -> CGFloat {
        sidebarWidthRange.lowerBound + editorMinWidth + (withRightSidebar ? rightSidebarWidthRange.lowerBound : 0)
    }
    /// From this width on, both sidebars can be as wide as they get.
    static let roomyWidth: CGFloat = editorMinWidth + sidebarWidthRange.upperBound + rightSidebarWidthRange.upperBound
    static let terminalHeightRange: ClosedRange<Double> = 100...1200
    /// What the terminal card leaves of the editor card at the least.
    static let minimumEditorHeight: CGFloat = 120
    /// The least a pane of a split editor keeps: its tab row and a few lines under it.
    static let paneMinimumSize = CGSize(width: 220, height: titleBarHeight + minimumEditorHeight)
    /// Between two panes: the card inset side by side, as between the editor and the
    /// terminal. One above another has the lower one's tab row between the cards.
    static let paneSpacing = PaneLayout.Spacing(horizontal: cardInset, vertical: 0)
    /// How panes come, go and change size when one is opened, closed or evened out:
    /// a spring without bounce, so the cards glide to their places.
    static let paneAnimation = Animation.smooth(duration: 0.3)
}

struct WorkspaceView: View {
    @Bindable var workspace: WorkspaceModel
    @State private var dragStartWidth: Double?
    @State private var dragStartRightWidth: Double?
    /// The window's width, up to where the sidebars have all the room they can take: wider than that it changes
    /// nothing here, and a resize doesn't have the window's views laid out twice at each step (#177).
    @State private var windowWidth: CGFloat = 0

    var body: some View {
        HStack(spacing: 0) {
            if workspace.isSidebarVisible {
                Group {
                    if workspace.isScratch {
                        NoFolderSidebar(workspace: workspace)
                    } else {
                        FileTreeView(workspace: workspace)
                    }
                }
                    .frame(width: shownSidebarWidth)
                    .overlay(alignment: .trailing) { WindowColorSidebarDivider(workspace: workspace) }
                    .overlay(alignment: .trailing) { resizeHandle }
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            EditorArea(workspace: workspace)
            if workspace.isRightSidebarVisible {
                RightSidebar(workspace: workspace)
                    .frame(width: shownRightSidebarWidth)
                    // The outline is read while the sidebar slides in: its rows join in
                    // where the sidebar is by then, not where it's going.
                    .geometryGroup()
                    // Below the title bar row, where the window's buttons are.
                    .padding(.top, WorkspaceLayout.titleBarHeight)
                    .overlay(alignment: .leading) { WindowColorSidebarDivider(workspace: workspace) }
                    .overlay(alignment: .leading) { rightResizeHandle }
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .background(alignment: .top) {
            TitleBarDoubleClick {
                workspace.isQuickOpenVisible || workspace.isCommandPaletteVisible || workspace.isMovePickerVisible
            }
            .frame(height: WorkspaceLayout.titleBarHeight)
        }
        // Over the editor's tab row or the right sidebar, whichever is in the corner, so
        // that they stay in place when the sidebar comes and goes.
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 0) {
                // A reader window has no terminal.
                if !workspace.isReader { TerminalToggleButton(workspace: workspace) }
                RightSidebarToggleButton(workspace: workspace)
            }
            .frame(width: WorkspaceLayout.trailingButtonsWidth(isReader: workspace.isReader), height: WorkspaceLayout.titleBarHeight)
            .padding(.trailing, WorkspaceLayout.cardInset + 4)
        }
        .ignoresSafeArea(.container, edges: .top)
        .overlay {
            if workspace.isQuickOpenVisible {
                QuickOpenOverlay(workspace: workspace)
            }
            if workspace.isCommandPaletteVisible {
                CommandPaletteOverlay(workspace: workspace)
            }
            if workspace.isMovePickerVisible {
                MovePickerOverlay(workspace: workspace)
            }
        }
        .frame(
            minWidth: WorkspaceLayout.windowMinWidth(withRightSidebar: workspace.isRightSidebarVisible), minHeight: 400
        )
        .windowColorDecoration(workspace)
        .onGeometryChange(for: CGFloat.self) { min($0.size.width, WorkspaceLayout.roomyWidth) } action: { windowWidth = $0 }
        .containerBackground(for: .window) {
            WindowBackgroundView()
        }
        // Based's accent for controls and selections, as a VS Code theme's accent.
        .tint(Color(nsColor: EditorSettings.shared.accentColor))
        .navigationTitle(workspace.name)
        .background(KeyWindowTracker(workspace: workspace))
        .background(UnsavedChangesGuard(workspace: workspace, hasUnsavedChanges: workspace.hasUnsavedChanges))
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            workspace.basedCameToFront()
        }
    }

    /// The widest the sidebar can be while the editor keeps its minimum width, and the
    /// right sidebar its own.
    private var widestSidebar: Double {
        widest(
            WorkspaceLayout.sidebarWidthRange,
            beside: workspace.isRightSidebarVisible ? WorkspaceLayout.rightSidebarWidthRange.lowerBound : 0
        )
    }

    private var widestRightSidebar: Double {
        widest(WorkspaceLayout.rightSidebarWidthRange, beside: workspace.isSidebarVisible ? shownSidebarWidth : 0)
    }

    private func widest(_ range: ClosedRange<Double>, beside other: Double) -> Double {
        // Before the first layout pass there's no width to go by.
        guard windowWidth > 0 else { return range.upperBound }
        return min(max(windowWidth - WorkspaceLayout.editorMinWidth - other, range.lowerBound), range.upperBound)
    }

    /// The stored width, narrowed while the window is too small for it. The stored
    /// width is kept, so the sidebar grows back when the window does.
    private var shownSidebarWidth: Double {
        min(max(workspace.sidebarWidth, WorkspaceLayout.sidebarWidthRange.lowerBound), widestSidebar)
    }

    private var shownRightSidebarWidth: Double {
        min(max(workspace.rightSidebarWidth, WorkspaceLayout.rightSidebarWidthRange.lowerBound), widestRightSidebar)
    }

    /// The same strip as the sidebar's, on the right sidebar's leading edge.
    private var rightResizeHandle: some View {
        Color.clear
            .frame(width: 8)
            .contentShape(.rect)
            .titleBarControl()
            .offset(x: -4)
            .pointerStyle(.frameResize(position: .leading))
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let start = dragStartRightWidth ?? shownRightSidebarWidth
                        dragStartRightWidth = start
                        let proposed = start - value.translation.width
                        workspace.rightSidebarWidth = min(
                            max(proposed, WorkspaceLayout.rightSidebarWidthRange.lowerBound), widestRightSidebar
                        )
                    }
                    .onEnded { _ in
                        dragStartRightWidth = nil
                        UserDefaults.standard.set(workspace.rightSidebarWidth, forKey: WorkspaceLayout.lastRightSidebarWidthKey)
                    }
            )
    }

    /// Invisible strip on the sidebar's trailing edge that resizes it.
    private var resizeHandle: some View {
        Color.clear
            .frame(width: 8)
            .contentShape(.rect)
            .titleBarControl()
            .offset(x: 4)
            .pointerStyle(.frameResize(position: .trailing))
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let start = dragStartWidth ?? shownSidebarWidth
                        dragStartWidth = start
                        let proposed = start + value.translation.width
                        workspace.sidebarWidth = min(max(proposed, WorkspaceLayout.sidebarWidthRange.lowerBound), widestSidebar)
                    }
                    .onEnded { _ in
                        dragStartWidth = nil
                        UserDefaults.standard.set(workspace.sidebarWidth, forKey: WorkspaceLayout.lastSidebarWidthKey)
                    }
            )
    }
}

/// Settings, from the sidebar's title bar row, beside the sidebar toggle.
struct SettingsButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button {
            // A second press closes Settings again.
            if let settings = Self.openSettingsWindow {
                settings.performClose(nil)
            } else {
                openWindow(id: WindowID.settings)
            }
        } label: {
            Image(systemName: "gearshape")
        }
        .buttonStyle(.titleBarIcon)
        .foregroundStyle(.secondary)
        .hint(KeybindSettings.shared.help("Settings", for: FixedKeyCommand.settings))
        .accessibilityLabel("Settings")
    }

    /// The Settings window while it's on screen (SwiftUI names a `Window` scene's window after its id).
    private static var openSettingsWindow: NSWindow? {
        NSApp.windows.first { window in
            guard window.isVisible else { return false }
            let id = window.identifier?.rawValue ?? ""
            return id == WindowID.settings || id.hasPrefix(WindowID.settings + "-")
        }
    }
}

struct SidebarToggleButton: View {
    let workspace: WorkspaceModel

    var body: some View {
        Button {
            workspace.toggleSidebar()
        } label: {
            Image(systemName: "sidebar.left")
        }
        // Same icon style as the Collapse and Search buttons in the sidebar header.
        .buttonStyle(.titleBarIcon)
        .foregroundStyle(.secondary)
        .hint(KeybindSettings.shared.help(workspace.isSidebarVisible ? "Hide Sidebar" : "Show Sidebar", for: .toggleSidebar))
    }
}

struct RightSidebarToggleButton: View {
    let workspace: WorkspaceModel

    var body: some View {
        Button {
            if workspace.isRightSidebarVisible {
                workspace.hideRightSidebar()
            } else {
                workspace.showRightSidebar(workspace.rightSidebarMode)
            }
        } label: {
            Image(systemName: "sidebar.right")
        }
        .buttonStyle(.titleBarIcon)
        .foregroundStyle(.secondary)
        .hint(KeybindSettings.shared.help(
            workspace.isRightSidebarVisible ? "Hide Right Sidebar" : "Show Right Sidebar", for: .toggleRightSidebar
        ))
        .accessibilityLabel("Right Sidebar")
    }
}

/// A plain icon button for the title bar row that shows a soft rounded fill under
/// the pointer, darker while pressed, like the toolbar buttons of system apps.
struct TitleBarIconButtonStyle: ButtonStyle {
    /// Whether what the button switches to is what's showing: it keeps the fill, which
    /// gets a little darker under the pointer.
    var isOn = false
    /// The size of the button and of the fill under the pointer.
    var size = CGSize(width: 26, height: 22)
    var cornerRadius: CGFloat = 6

    func makeBody(configuration: Configuration) -> some View {
        IconLabel(configuration: configuration, isOn: isOn, size: size, cornerRadius: cornerRadius)
    }

    private struct IconLabel: View {
        let configuration: Configuration
        let isOn: Bool
        let size: CGSize
        let cornerRadius: CGFloat
        @State private var isHovering = false

        private var fillOpacity: Double {
            if configuration.isPressed { return isOn ? 0.17 : 0.14 }
            if isHovering { return isOn ? 0.12 : 0.08 }
            return isOn ? 0.08 : 0
        }

        var body: some View {
            configuration.label
                .frame(width: size.width, height: size.height)
                .background(
                    Color.primary.opacity(fillOpacity),
                    in: .rect(cornerRadius: cornerRadius, style: .continuous)
                )
                .contentShape(.rect(cornerRadius: cornerRadius, style: .continuous))
                .titleBarControl()
                .onHover { isHovering = $0 }
                .animation(.easeOut(duration: 0.12), value: isHovering)
        }
    }
}

extension ButtonStyle where Self == TitleBarIconButtonStyle {
    static var titleBarIcon: TitleBarIconButtonStyle { TitleBarIconButtonStyle() }

    /// The same, for a button that shows whether it's on.
    static func titleBarIcon(isOn: Bool) -> TitleBarIconButtonStyle { TitleBarIconButtonStyle(isOn: isOn) }

    /// The same, at the size of the status bar's text.
    static var statusBarIcon: TitleBarIconButtonStyle {
        TitleBarIconButtonStyle(size: CGSize(width: 22, height: 18), cornerRadius: 5)
    }
}
