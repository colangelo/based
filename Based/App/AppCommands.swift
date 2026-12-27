import SwiftUI

struct AppCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    /// The project in the key window. Tracked from AppKit key-window changes, since
    /// `focusedSceneValue` came back nil while the editor's NSTextView had focus.
    @ObservedObject private var keyWorkspace = KeyWorkspace.shared
    private var workspace: WorkspaceModel? { keyWorkspace.current }
    @ObservedObject private var updater = AppUpdater.shared

    private var recents: RecentProjectsStore { .shared }
    private var settings: EditorSettings { .shared }
    /// Read so the menus follow a keybind changed in Settings.
    @Bindable private var keybindSettings = KeybindSettings.shared
    private var keybinds: MenuKeybinds {
        MenuKeybinds(settings: keybindSettings, terminalHasFocus: workspace?.terminal?.isFocused == true)
    }
    private var opener: ProjectOpener { ProjectOpener(openWindow: openWindow) }

    /// "Show Markdown", "Show CSV" or "Show HTML" while the preview is up, to go back to the source.
    private var previewToggleTitle: String {
        guard let workspace, let buffer = workspace.activeBuffer, workspace.viewMode(of: buffer, in: workspace.focusedPane) == .preview,
              let format = buffer.previewFormat else { return "Show Preview" }
        return "Show \(format.sourceName)"
    }

    var body: some Commands {
        // Lets Finder's open requests at launch open windows before any exists.
        let _ = ExternalOpener.shared.provide(openWindow)

        // About lives in Settings, next to the open-source licenses.
        CommandGroup(replacing: .appInfo) {
            Button("About Based") {
                UserDefaults.standard.set(SettingsView.Pane.about.rawValue, forKey: SettingsView.paneKey)
                openWindow(id: WindowID.settings)
            }

            Button("Check for Updates…") { updater.checkForUpdates() }
                .disabled(!updater.canCheckForUpdates)
        }

        // Settings is a regular Window scene (so it can resize), which doesn't get
        // the Settings… item on its own.
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { openWindow(id: WindowID.settings) }
                .keybindShortcut(for: .settings, keybinds)
            Button("Open Settings File") { SettingsFile.shared.open() }
        }

        CommandGroup(replacing: .newItem) {
            Button("New File") { workspace?.newUntitledFile() }
                .keybindShortcut(for: .newFile, keybinds)
                .disabled(workspace == nil)

            // Also handled by KeyWorkspace.installKeyboardShortcuts(), where ⇧⌘N could lose to New File's ⌘N.
            Button("New Window") { ExternalOpener.shared.openScratchWindow() }
                .keybindShortcut(for: .newWindow, keybinds)

            Button("New File in Project…") { workspace?.beginNewItem(isDirectory: false) }
                .disabled(workspace == nil)

            Button("New Folder") { workspace?.beginNewItem(isDirectory: true) }
                .keybindShortcut(for: .newFolder, keybinds)
                .disabled(workspace == nil)

            Divider()

            // In the tree, ⌘O opens its selection, as in Finder; elsewhere it is the Open panel.
            Button("Open…") {
                if let workspace, workspace.isTreeFocused, workspace.selection != nil {
                    workspace.openSelection()
                } else {
                    opener.chooseAndOpen()
                }
            }
                .keybindShortcut(for: .open, keybinds)

            Menu("Open Recent") {
                ForEach(recents.projects) { project in
                    Button(project.name) { opener.open(project) }
                }
                Divider()
                Button("Clear Menu") { recents.clear() }
                    .disabled(recents.projects.isEmpty)
            }

            Divider()

            Button("Quick Open…") { workspace?.toggleQuickOpen() }
                .keybindShortcut(for: .quickOpen, keybinds)
                .disabled(workspace == nil)

            // ⇧⌘P is also handled by KeyWorkspace.installKeyboardShortcuts().
            Button(CommandPaletteModel.ownTitle) { workspace?.toggleCommandPalette() }
                .keybindShortcut(for: .commandPalette, keybinds)
                .disabled(workspace == nil)

            Divider()

            Button("Welcome Window") { openWindow(id: WindowID.welcome) }
                .keybindShortcut(for: .welcomeWindow, keybinds)
        }

        // No printing; ⌘P is Quick Open, as in other code editors.
        CommandGroup(replacing: .printItem) {}

        // After .newItem, not replacing .saveItem: on macOS 27.2.1 a replacing .saveItem
        // group showed none of its items, so there was no Save and ⌘S did nothing.
        CommandGroup(after: .newItem) {
            Divider()

            // A file deleted on disk too: saving writes it again, as its tab says (#94).
            Button("Save") { workspace?.saveActive() }
                .keybindShortcut(for: .save, keybinds)
                .disabled(workspace?.activeBuffer.map { $0.needsSaving || $0.isUntitled } != true)

            Button("Save As…") { workspace?.saveActiveAs() }
                .keybindShortcut(for: .saveAs, keybinds)
                .disabled(workspace?.activeBuffer?.textController == nil)

            Button("Save All") { workspace?.saveAll() }
                .keybindShortcut(for: .saveAll, keybinds)
                .disabled(workspace?.hasUnsavedChanges != true)

            // Reload is also the Revert of the bar over a file that changed on disk under unsaved
            // edits, and Keep is its other choice; ⌘S asks the same question, so the keyboard has it both ways.
            Button("Reload from Disk") {
                if let workspace, let url = workspace.activeBuffer?.url { workspace.reloadFromDisk(url) }
            }
            .keybindShortcut(for: .reloadFromDisk, keybinds)
            .disabled(workspace.flatMap { workspace in workspace.activeBuffer.map { workspace.canReloadFromDisk($0.url) } } != true)

            Button("Keep My Edits Over Disk") { workspace?.activeBuffer?.keepEditsOverDisk() }
                .disabled(workspace?.activeBuffer?.isChangedOnDisk != true)

            // The tree's row actions, for the tree's selected item when the tree has the keyboard, else the
            // active tab's file (#118, #120). No key equivalents: the tree's own keys (Return, ⌘D, ⌘⌫) would
            // take the editor's ⌘D and ⌘⌫ from it.
            Button("Rename…") { workspace?.renameFileTarget() }
                .disabled(workspace == nil || workspace?.isScratch == true)

            Button("Duplicate") { if let url = workspace?.fileTarget { workspace?.duplicate(url) } }
                .disabled(workspace == nil || workspace?.isScratch == true)

            Button("Move…") { workspace?.showMovePicker() }
                .disabled(workspace == nil || workspace?.isScratch == true)

            Button("Move to Trash") { if let url = workspace?.fileTarget { workspace?.moveToTrash(url) } }
                .disabled(workspace == nil || workspace?.isScratch == true)

            Divider()

            // As in VS Code: ⌘W closes the tab, a pane that has none left, and the window once the last
            // pane has none. In a terminal it closes that terminal's tab, as ⌃Tab there steps through the terminals.
            // A fixed title: renaming the item while a terminal had focus let ⌘W close the window.
            Button("Close Tab") {
                if let workspace, workspace.terminal?.isFocused == true {
                    workspace.requestCloseTerminal()
                } else if let workspace, workspace.activeTab != nil {
                    workspace.closeActiveTab()
                } else if let workspace, workspace.layout.isSplit {
                    workspace.closePane()
                } else {
                    NSApp.keyWindow?.performClose(nil)
                }
            }
            .keybindShortcut(for: .closeTab, keybinds)

            // ⇧⌘W is also handled by KeyWorkspace.installKeyboardShortcuts().
            Button("Close Window") { NSApp.keyWindow?.performClose(nil) }
                .keybindShortcut(for: .closeWindow, keybinds)
        }

        CommandGroup(replacing: .sidebar) {
            Button(workspace?.isSidebarVisible == false ? "Show Sidebar" : "Hide Sidebar") {
                workspace?.toggleSidebar()
            }
            // ⌘B, as in VS Code; also handled by KeyWorkspace.installKeyboardShortcuts().
            .keybindShortcut(for: .toggleSidebar, keybinds)
            .disabled(workspace == nil)

            // Each shows the right sidebar with the keyboard in it, and from there hides it, so the titles are fixed.
            // Also handled by KeyWorkspace.installKeyboardShortcuts().
            Button("Right Sidebar") { workspace?.toggleRightSidebar() }
                .keybindShortcut(for: .toggleRightSidebar, keybinds)
                .disabled(workspace == nil)

            Button("Outline") { workspace?.toggleRightSidebar(.outline) }
                .keybindShortcut(for: .outline, keybinds)
                .disabled(workspace == nil)

            Button("File Info") { workspace?.toggleRightSidebar(.info) }
                .keybindShortcut(for: .fileInfo, keybinds)
                .disabled(workspace == nil)

            // ⇧⌘E, ⇧⌘F, ⌥⇧⌘F, ⇧⌘S, ⇧⌘T and ⇧⌘J are also handled by KeyWorkspace.installKeyboardShortcuts().
            Button("Explorer") { workspace?.focusExplorer() }
                .keybindShortcut(for: .explorer, keybinds)
                .disabled(workspace == nil)

            // Back to the file from the sidebar or a terminal, which stays open.
            Button("Editor") { workspace?.focusEditorOrPreview() }
                .keybindShortcut(for: .focusEditor, keybinds)
                // Any tab: a preview or a PDF takes the keyboard too (#15).
                .disabled(workspace?.activeBuffer == nil)

            Button("Find in Project") { workspace?.showSearch() }
                .keybindShortcut(for: .findInProject, keybinds)
                .disabled(workspace == nil)

            Button("Replace in Project") { workspace?.showReplace() }
                .keybindShortcut(for: .replaceInProject, keybinds)
                .disabled(workspace == nil)

            Button("Source Control") { workspace?.showChanges() }
                .keybindShortcut(for: .sourceControl, keybinds)
                .disabled(workspace?.git.isRepository != true)

            Button("Filter Files") { workspace?.focusTreeFilter() }
                .keybindShortcut(for: .filterTreeFiles, keybinds)
                .disabled(workspace == nil)

            Button("Refresh Explorer") { workspace?.refresh() }
                .keybindShortcut(for: .refreshExplorer, keybinds)
                .disabled(workspace == nil)

            Divider()

            Button("Terminal") { workspace?.toggleTerminal() }
                .keybindShortcut(for: .toggleTerminal, keybinds)
                .disabled(workspace == nil || workspace?.isReader == true)

            Button("New Terminal") { workspace?.newTerminal() }
                .keybindShortcut(for: .newTerminal, keybinds)
                .disabled(workspace == nil || workspace?.isReader == true)

            Button("Clear Terminal") { workspace?.terminal?.clear() }
                .keybindShortcut(for: .clearTerminal, keybinds)
                .disabled(workspace?.terminal?.isFocused != true)

            Button("Scroll Terminal Up a Page") { workspace?.terminal?.scrollPage(-1) }
                .disabled(workspace?.terminal?.isFocused != true)

            Button("Scroll Terminal Down a Page") { workspace?.terminal?.scrollPage(1) }
                .disabled(workspace?.terminal?.isFocused != true)

            Divider()

            // ⇧⌘V itself is handled by KeyWorkspace.installKeyboardShortcuts().
            Button(previewToggleTitle) {
                workspace?.togglePreview()
            }
            .keybindShortcut(for: .togglePreview, keybinds)
            .disabled(workspace?.activeBuffer?.previewFormat == nil)

            // Likewise.
            Toggle("Text and Preview Side by Side", isOn: Binding(
                get: {
                    guard let workspace, let buffer = workspace.activeBuffer else { return false }
                    return workspace.viewMode(of: buffer, in: workspace.focusedPane) == .sideBySide
                },
                set: { _ in workspace?.toggleSideBySidePreview() }
            ))
            .keybindShortcut(for: .toggleSideBySidePreview, keybinds)
            .disabled(workspace?.activeBuffer?.previewFormat?.allowsSideBySide != true)

            // The preview's shield, from the keyboard and the command palette (#15).
            previewPermissionCommands

            // The preview's Aa menu, from the keyboard and the command palette: this window's reading choices (#124).
            Menu("Reading in This Window") {
                if let workspace {
                    ReadingMenuContent(choices: Bindable(workspace.reading).choices)
                }
            }
            .disabled(workspace == nil)

            // The reading keys (#147). Plain letters, so not as menu shortcuts, which would take them from the text.
            Menu("Read Preview") {
                ForEach(ReadingKey.allCases, id: \.self) { key in
                    Button("\(key.title) (\(String(key.letter)))") { workspace?.performReadingKey(key) }
                }
            }
            .disabled(workspace?.isReading != true)

            // In the focused pane: another pane with the file open may be showing them.
            let showsChanges = workspace.flatMap { workspace in
                workspace.activeBuffer.map { workspace.showsChanges($0, in: workspace.focusedPane) }
            } == true

            Button(showsChanges ? "Hide Changes" : "Show Changes") {
                workspace?.toggleChanges()
            }
            .keybindShortcut(for: .toggleChanges, keybinds)
            .disabled(!showsChanges && workspace?.activeBuffer.map { workspace?.hasChanges($0) == true } != true)

            Toggle("Changes Side by Side", isOn: Binding(
                get: { settings.showsChangesSideBySide },
                set: { settings.showsChangesSideBySide = $0 }
            ))

            // As in the tree row's menu, on its selected file when the tree has the keyboard (#120).
            Button("Show File History") {
                if let url = workspace?.currentFileTarget.historyItem { workspace?.showFileHistory(url) }
            }
            .keybindShortcut(for: .fileHistory, keybinds)
            .disabled(workspace?.git.isRepository != true || !canTarget { $0.historyItem != nil })

            Toggle("Line Blame", isOn: Binding(
                get: { settings.showsLineBlame },
                set: { settings.showsLineBlame = $0 }
            ))
            .keybindShortcut(for: .lineBlame, keybinds)

            Divider()

            // The file tabs: Based's windows don't have macOS window tabs (see AppDelegate), so
            // ⌃Tab is free for them. ⇧⌘] and ⇧⌘[ do the same; see
            // KeyWorkspace.installKeyboardShortcuts().
            // From a terminal with others beside it, they step through the terminals.
            let hasOtherTabs = workspace?.canSelectOtherTab == true

            Button("Select Next Tab") { workspace?.selectTab(offsetBy: 1) }
                .keybindShortcut(for: .selectNextTab, keybinds)
                .disabled(!hasOtherTabs)

            Button("Select Previous Tab") { workspace?.selectTab(offsetBy: -1) }
                .keybindShortcut(for: .selectPreviousTab, keybinds)
                .disabled(!hasOtherTabs)

            // ⌘1 to ⌘9 in the Based preset, as in browsers; ⌃1 to ⌃9 in the VS Code and Xcode ones.
            Menu("Select Tab") {
                let count = workspace.map { $0.tabs(in: $0.focusedPane).count } ?? 0
                ForEach(Array(ConfigKeyCommand.selectTabByNumber.enumerated()), id: \.offset) { index, command in
                    let number = index + 1
                    Button(number == 9 ? "Last Tab" : "Tab \(number)") { workspace?.selectTab(number: number) }
                        .keybindShortcut(for: command, keybinds)
                        .disabled(number == 9 ? count == 0 : number > count)
                }
            }

            let hasTabs = (workspace?.openTabs.count ?? 0) > 1
            Button("Move Tab Left") { workspace?.moveActiveTab(by: -1) }
                .keybindShortcut(for: .moveTabLeft, keybinds)
                .disabled(!hasTabs)

            Button("Move Tab Right") { workspace?.moveActiveTab(by: 1) }
                .keybindShortcut(for: .moveTabRight, keybinds)
                .disabled(!hasTabs)

            Button("Close Other Tabs") { workspace.map { w in w.activeTab.map { w.closeOtherTabs(than: $0, in: w.focusedPane) } } }
                .keybindShortcut(for: .closeOtherTabs, keybinds)
                .disabled(!hasTabs || workspace?.activeTab == nil)

            Button("Reopen Closed Tab") { workspace?.reopenClosedTab() }
                .keybindShortcut(for: .reopenClosedTab, keybinds)
                .disabled(workspace?.canReopenClosedTab != true)

            Divider()

            // The panes' keybinds are also handled by KeyWorkspace.installKeyboardShortcuts().
            let isSplit = workspace?.layout.isSplit == true

            Button("Split Right") { workspace?.splitPane(.horizontal) }
                .keybindShortcut(for: .splitRight, keybinds)
                .disabled(workspace == nil)

            Button("Split Down") { workspace?.splitPane(.vertical) }
                .keybindShortcut(for: .splitDown, keybinds)
                .disabled(workspace == nil)

            Button("Focus Next Pane") { workspace?.focusPane(offsetBy: 1) }
                .keybindShortcut(for: .focusNextPane, keybinds)
                .disabled(!isSplit)

            Button("Focus Previous Pane") { workspace?.focusPane(offsetBy: -1) }
                .keybindShortcut(for: .focusPreviousPane, keybinds)
                .disabled(!isSplit)

            Button("Close Pane") { workspace?.closePane() }
                .keybindShortcut(for: .closePane, keybinds)
                .disabled(!isSplit)

            Button("Close Other Panes") { workspace?.closeOtherPanes() }
                .keybindShortcut(for: .closeOtherPanes, keybinds)
                .disabled(!isSplit)

            // Selects the file in the tree and moves the keyboard there, to act on it (rename, delete…).
            Button("Reveal in Explorer") {
                if let workspace, let url = workspace.activeTab, workspace.contains(url) {
                    workspace.revealInTree(url)
                    workspace.requestSidebarFocus(.tree)
                }
            }
            .keybindShortcut(for: .revealInExplorer, keybinds)
            .disabled(workspace.map { w in w.activeTab.map { w.contains($0) } ?? false } != true)

            // The tab's context menu and the tree row's, for the keyboard (#15, #120): on the tree's selected item
            // when the tree has the keyboard, else on the active tab's file.
            let hasFile = canTarget { $0.diskItem != nil }
            Button("Show in Finder") { if let url = workspace?.currentFileTarget.diskItem { Finder.reveal(url) } }
                .disabled(!hasFile)
            Button("Copy Path") { if let url = workspace?.currentFileTarget.diskItem { Finder.copyPath(url) } }
                .disabled(!hasFile)
            Button("Copy Relative Path") {
                if let workspace, let url = workspace.currentFileTarget.relativeItem(root: workspace.rootURL) {
                    Finder.copyPath(workspace.relativePath(of: url))
                }
            }
            .disabled(!canTarget { target in workspace.map { target.relativeItem(root: $0.rootURL) != nil } == true })
        }

        CommandGroup(after: .sidebar) {
            Divider()

            Toggle("Word Wrap", isOn: Binding(
                get: { settings.wrapsLines },
                set: { settings.wrapsLines = $0 }
            ))
            .keybindShortcut(for: .toggleWordWrap, keybinds)

            Toggle("Minimap", isOn: Binding(
                get: { settings.showsMinimap },
                set: { settings.showsMinimap = $0 }
            ))

            Toggle("Invisible Characters", isOn: Binding(
                get: { settings.showsInvisibles },
                set: { settings.showsInvisibles = $0 }
            ))
            .keybindShortcut(for: .toggleInvisibles, keybinds)

            Menu("Appearance") {
                ForEach(EditorSettings.Appearance.allCases) { appearance in
                    Toggle(appearance.title, isOn: Binding(
                        get: { settings.appearance == appearance },
                        set: { if $0 { settings.appearance = appearance } }
                    ))
                }
                Divider()
                // System, Light, Dark, and round again.
                Button("Next Appearance") { settings.appearance = settings.appearance.next }
                    .keybindShortcut(for: .nextAppearance, keybinds)
            }

            // The Markdown preview's theme, font, size and width a new window starts with (#124, ac 2026-12-19: View ›
            // Reading sets the default for new windows; the preview's Aa menu changes the window it is in).
            Menu("Reading") {
                Text("For New Windows")
                Divider()
                ReadingMenuContent(choices: Bindable(settings).readingDefaults)
                Divider()
                Section("Open Markdown As") {
                    ForEach(PreviewMode.allCases, id: \.self) { mode in
                        Toggle(mode.title, isOn: Binding(
                            get: { settings.markdownMode == mode },
                            set: { if $0 { settings.markdownMode = mode } }
                        ))
                    }
                }
            }

            Divider()

            // ⌘= also zooms in; see EditorSettings.installKeyboardShortcuts().
            // On an HTML page with the keyboard they zoom that instead (#147).
            let showsPage = workspace?.isReading == true && workspace?.activeBuffer?.previewFormat == .html

            Button("Increase Font Size") {
                if !EditorSettings.zoomPage(.larger, in: workspace?.window) { settings.increaseFontSize() }
            }
            .keybindShortcut(for: .increaseFontSize, keybinds)
            .disabled(!settings.canIncreaseFontSize && !showsPage)

            Button("Decrease Font Size") {
                if !EditorSettings.zoomPage(.smaller, in: workspace?.window) { settings.decreaseFontSize() }
            }
            .keybindShortcut(for: .decreaseFontSize, keybinds)
            .disabled(!settings.canDecreaseFontSize && !showsPage)

            Button("Reset Font Size") {
                if !EditorSettings.zoomPage(.reset, in: workspace?.window) { settings.resetFontSize() }
            }
            .keybindShortcut(for: .resetFontSize, keybinds)
            .disabled(settings.isDefaultFontSize && !showsPage)
        }

        // Tower stays a way out of the Source Control panel: these hand it the project or file.
        CommandMenu("Source Control") {
            sourceControlCommands
        }

        CommandMenu("Tower") {
            let hasTower = workspace?.isInTowerRepository == true
            Button("Show in Tower") { workspace.map { Tower.open($0.rootURL) } }
                .keybindShortcut(for: .showInTower, keybinds)
                .disabled(!hasTower)
            Button("History in Tower") { workspace.map { Tower.history($0.rootURL) } }
                .keybindShortcut(for: .historyInTower, keybinds)
                .disabled(!hasTower)
            Button("Blame in Tower") {
                if let url = workspace?.activeTab, !url.isUntitled { Tower.blame(url) }
            }
            .keybindShortcut(for: .blameInTower, keybinds)
            .disabled(!hasTower || workspace?.activeTab?.isUntitled != false)
        }

        CommandMenu("Editor") {
            let hasText = workspace?.activeBuffer?.textController != nil

            Button("Go to Line…") { workspace?.showGoToLine() }
                .keybindShortcut(for: .goToLine, keybinds)
                .disabled(!hasText)

            Divider()

            editorAction("Toggle Comment", #selector(EditorTextView.toggleComment(_:)), .toggleComment)
            editorAction("Indent", #selector(EditorTextView.indentLines(_:)), .indent)
            editorAction("Outdent", #selector(EditorTextView.outdentLines(_:)), .outdent)

            Divider()

            editorAction("Move Line Up", #selector(EditorTextView.moveLinesUp(_:)), .moveLineUp)
            editorAction("Move Line Down", #selector(EditorTextView.moveLinesDown(_:)), .moveLineDown)
            editorAction("Duplicate Line Up", #selector(EditorTextView.duplicateLinesUp(_:)), .duplicateLineUp)
            editorAction("Duplicate Line Down", #selector(EditorTextView.duplicateLinesDown(_:)), .duplicateLineDown)

            Divider()

            editorAction("Add Caret Above", #selector(EditorTextView.addCaretAbove(_:)), .addCaretAbove)
            editorAction("Add Caret Below", #selector(EditorTextView.addCaretBelow(_:)), .addCaretBelow)

            Divider()

            // With the ribbon off nothing can be folded (Settings › Editor).
            Group {
                editorAction("Fold", #selector(EditorTextView.foldCode(_:)), .fold)
                editorAction("Unfold", #selector(EditorTextView.unfoldCode(_:)), .unfold)
                editorAction("Fold All", #selector(EditorTextView.foldAllCode(_:)), .foldAll)
                editorAction("Unfold All", #selector(EditorTextView.unfoldAllCode(_:)), .unfoldAll)
            }
            .disabled(!settings.showsFoldingRibbon)
        }
    }

    /// A menu item that sends `action` to the focused editor through the responder chain.
    /// Whether a file command has something to act on. Which of the tree's selection and the active tab it takes
    /// depends on whether the tree has the keyboard, which the menu does not observe, so it is enabled when either
    /// would do: the palette lists only enabled commands, and it must still list them from the tree.
    private func canTarget(_ acts: (FileTarget) -> Bool) -> Bool {
        guard let workspace else { return false }
        return FileTarget.candidates(selection: workspace.selection, activeTab: workspace.activeTab).contains(where: acts)
    }

    private func editorAction(_ title: String, _ action: Selector, _ command: ConfigKeyCommand) -> some View {
        Button(title) { NSApp.sendAction(action, to: nil, from: nil) }
            .keybindShortcut(for: command, keybinds)
            .disabled(workspace?.activeBuffer?.textController == nil)
    }

    private func editorAction(_ title: String, _ action: Selector, _ command: FixedKeyCommand) -> some View {
        Button(title) { NSApp.sendAction(action, to: nil, from: nil) }
            .keybindShortcut(for: command, keybinds)
            .disabled(workspace?.activeBuffer?.textController == nil)
    }

    // MARK: Keyboard paths for the sidebar's and the bars' buttons (#15)

    /// Source Control's buttons, as commands: so the keyboard and the command palette reach each one. The panel's
    /// own guards and confirmations apply (`GitModel`'s `can…`, `WorkspaceModel`'s discard and amend asks).
    @ViewBuilder private var sourceControlCommands: some View {
        let git = workspace?.git
        let snapshot = git?.snapshot
        let isIdle = git?.isIdle == true
        // Stops whatever git is doing: it has ⌘, so it works with the terminal focused too.
        Button(git?.activity?.stopTitle ?? "Stop Operation") { git?.cancelActivity() }
            .keybindShortcut(for: .cancelGitOperation, keybinds)
            .disabled(git?.canCancel != true)
        Button("Commit") { git?.commit() }
            .disabled(git?.canCommit != true)
        // Opens the branch picker, which the keyboard then has: type to filter, ↑/↓ or ⌃N/⌃P, Return, Escape.
        Button("Switch Branch…") {
            workspace?.showChanges()
            git?.isPickingBranch = true
        }
        .disabled(git?.isRepository != true || git?.activity != nil || git?.isConfirming == true)

        if let target = git?.interruptedSwitch {
            Button("Finish Switching to “\(target)”") { git?.finishSwitch(to: target) }
                .disabled(!isIdle)
        }

        Divider()

        Button("Amend Last Commit") { workspace?.amendLastCommit() }
            .disabled(git?.canAmend != true)
        Button("Undo Last Commit") { workspace?.undoLastCommit() }
            .disabled(git?.canUndoCommit != true)

        Divider()

        let unstaged = snapshot?.unstaged ?? [], staged = snapshot?.staged ?? []
        Button("Stage All Changes") { git?.stage(unstaged.filter { $0.status != .conflicted }) }
            .disabled(!isIdle || !unstaged.contains { $0.status != .conflicted })
        Button("Unstage All Changes") { git?.unstage(staged) }
            .disabled(!isIdle || staged.isEmpty)
        Button("Discard All Changes…") { workspace?.discardChanges(unstaged) }
            .disabled(!isIdle || unstaged.isEmpty)
        Button("Stash Changes") { git?.stash(message: "") }
            .disabled(git?.canStash != true)
        // The newest stash; Return on a chosen stash in the panel applies it too, but popping had only its button.
        let latestStash = snapshot?.stashes.first
        Button("Pop Latest Stash") { if let latestStash { git?.apply(latestStash, keeping: false) } }
            .disabled(!isIdle || latestStash == nil)
        Button("Apply Latest Stash") { if let latestStash { git?.apply(latestStash, keeping: true) } }
            .disabled(!isIdle || latestStash == nil)
        Button("Drop Latest Stash…") { if let latestStash { workspace?.dropStash(latestStash) } }
            .disabled(!isIdle || latestStash == nil)
        // Back from one file's history to the branch's.
        Button("Show the Branch’s History") { git?.historyFile = nil }
            .disabled(git?.historyFile == nil)

        Divider()

        // In the diff of an edited file's staged or unstaged changes: the keyboard's way to the links over each change.
        let buffer = workspace?.activeBuffer
        let hasChanges = buffer?.isShowingChanges == true && buffer?.shownCommit == nil && buffer?.shownComparison != .all
        Button("Next Change") { buffer?.showChange(offsetBy: 1) }
            .disabled(!hasChanges)
        Button("Previous Change") { buffer?.showChange(offsetBy: -1) }
            .disabled(!hasChanges)
        Button("Stage or Unstage Change") { buffer?.actOnCurrentChange() }
            .disabled(!hasChanges || !isIdle)

        Divider()

        Button("Fetch") { git?.fetch() }
            .disabled(git?.canFetch != true)
        Button("Pull") { git?.pull() }
            .disabled(git?.canPull != true)
        Button(snapshot?.branch.upstream == nil ? "Publish Branch" : "Push") { git?.push() }
            .disabled(git?.canPush != true)

        Divider()

        // The box over the changes while git is in the middle of a merge or a rebase: its two buttons.
        let pending = snapshot?.pending?.kind.command
        Button(pending.map { "Continue \($0.prefix(1).uppercased() + $0.dropFirst())" } ?? "Continue Merge or Rebase") {
            git?.continuePending()
        }
        .disabled(git?.canContinuePending != true)
        Button(pending.map { "Abort \($0.prefix(1).uppercased() + $0.dropFirst())…" } ?? "Abort Merge or Rebase…") {
            workspace?.abortPendingOperation()
        }
        .disabled(!isIdle || pending == nil)

        Divider()

        conflictCommands
    }

    /// The conflict bar's buttons, for the active file while git has it in conflict.
    @ViewBuilder private var conflictCommands: some View {
        let buffer = workspace?.activeBuffer
        let isConflicted = buffer.map { workspace?.isConflicted($0) == true } ?? false
        let hasConflicts = isConflicted && buffer?.conflicts.isEmpty == false
        // In a rebase the sides are the other way round, as the bar says.
        let isRebase = workspace?.git.snapshot?.pending?.kind == .rebase
        Button("Next Conflict") { buffer?.showConflict(offsetBy: 1) }
            .disabled(!hasConflicts)
        Button("Previous Conflict") { buffer?.showConflict(offsetBy: -1) }
            .disabled(!hasConflicts)
        Button(isRebase ? "Accept Upstream" : "Accept Current") { buffer?.resolveConflict(taking: .current) }
            .disabled(!hasConflicts)
        Button(isRebase ? "Accept My Commit" : "Accept Incoming") { buffer?.resolveConflict(taking: .incoming) }
            .disabled(!hasConflicts)
        Button("Accept Both") { buffer?.resolveConflict(taking: .both) }
            .disabled(!hasConflicts)
        Button("Save and Stage") { if let buffer { workspace?.markResolved(buffer) } }
            .disabled(!isConflicted || hasConflicts || workspace?.git.isIdle != true)
    }

    /// The preview's shield menu: what an HTML or Markdown preview may do, for the active file.
    @ViewBuilder private var previewPermissionCommands: some View {
        let buffer = workspace?.activeBuffer
        let format = buffer?.previewFormat
        Toggle("Run Scripts in Preview", isOn: Binding(
            get: { buffer?.runsScripts == true }, set: { buffer?.setRunsScripts($0) }
        ))
        .disabled(format != .html)
        Toggle("Load Remote Content in Preview", isOn: Binding(
            get: { buffer?.loadsRemoteContent == true }, set: { buffer?.setLoadsRemoteContent($0) }
        ))
        .disabled(format != .html && format != .markdown)
    }

}

/// The menus' keys: each command's keybind (Settings › Keybinds). While the terminal has
/// focus, a configurable keybind without ⌘ is left to the shell (see ConfigKeyCommand).
private struct MenuKeybinds {
    let settings: KeybindSettings
    let terminalHasFocus: Bool

    func shortcut(for command: FixedKeyCommand) -> KeyboardShortcut? {
        settings.keybind(for: command).shortcut
    }

    func shortcut(for command: ConfigKeyCommand) -> KeyboardShortcut? {
        let keybind = settings.keybind(for: command)
        return terminalHasFocus && command.leavesToShell(keybind) ? nil : keybind.shortcut
    }
}

private extension View {
    func keybindShortcut(for command: FixedKeyCommand, _ keybinds: MenuKeybinds) -> some View {
        keyboardShortcut(keybinds.shortcut(for: command))
    }

    func keybindShortcut(for command: ConfigKeyCommand, _ keybinds: MenuKeybinds) -> some View {
        keyboardShortcut(keybinds.shortcut(for: command))
    }
}
