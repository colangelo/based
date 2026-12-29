import AppKit
import Combine
import SwiftUI

/// The workspace whose window is key, for menu commands and shortcuts to act on.
final class KeyWorkspace: ObservableObject {
    static let shared = KeyWorkspace()
    @Published var current: WorkspaceModel?
    private init() {}

    private var keyMonitor: Any?
    private static let nextTab = Keybind(key: "]", modifiers: [.shift, .command])!
    private static let previousTab = Keybind(key: "[", modifiers: [.shift, .command])!
    /// The file tree's Duplicate, Finder's key, which the tree handles itself.
    private static let duplicateInTree = Keybind(key: "d", modifiers: .command)!

    /// Shortcuts for the key workspace that are handled here as well as in the menus. Each one follows its
    /// command's keybind (Settings › Keybinds), so a keybind changed there moves it here too.
    func installKeyboardShortcuts() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
            // Quick Open's field takes focus a moment after the panel appears; keys typed
            // in between (⌘L then a quick "100") belong in the query, not the editor.
            if let workspace = self?.current, workspace.isQuickOpenVisible,
               !flags.contains(.command), !flags.contains(.control),
               !((event.window?.firstResponder as? NSTextView)?.isFieldEditor ?? false) {
                // Escape and Backspace too, or the panel could not be left or corrected meanwhile.
                switch event.keyCode {
                case 53:
                    workspace.hideQuickOpen()
                    return nil
                case 51:
                    if !workspace.quickOpen.query.isEmpty { workspace.quickOpen.query.removeLast() }
                    return nil
                default: break
                }
            }
            if let workspace = self?.current, workspace.isQuickOpenVisible,
               !flags.contains(.command), !flags.contains(.control),
               !((event.window?.firstResponder as? NSTextView)?.isFieldEditor ?? false),
               let characters = event.characters, !characters.isEmpty,
               characters.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F && $0.value < 0xF700 }) {
                workspace.quickOpen.query += characters
                return nil
            }
            let keybinds = KeybindSettings.shared
            // Keys typed while Settings records a keybind are the recorder's.
            guard !keybinds.isRecorderWindow(event.window), let pressed = Keybind(event: event) else { return event }
            // Close Tab's key in a terminal closes that terminal's tab, here before any menu: the window's own
            // Close item took ⌘W from the menu's Close Tab and closed the whole project window.
            if keybinds.isKeybind(pressed, of: FixedKeyCommand.closeTab),
               let workspace = self?.current, event.window === workspace.window,
               workspace.terminal?.isFocused == true,
               event.window?.attachedSheet == nil, NSApp.modalWindow == nil {
                workspace.requestCloseTerminal()
                return nil
            }
            // A keybind without ⌘ goes to the shell when the terminal has the keyboard, here too (#87).
            let shellTakes = { (command: ConfigKeyCommand) in
                self?.current?.terminal?.isFocused == true && command.leavesToShell(pressed)
            }
            // Welcome Window here too: with ⇧ held the key comes as "!", which the menu's "1" may not match.
            if keybinds.isKeybind(pressed, of: .welcomeWindow), !shellTakes(.welcomeWindow), NSApp.modalWindow == nil,
               let openWindow = ExternalOpener.shared.openWindow {
                openWindow(id: WindowID.welcome)
                return nil
            }
            // New Window from any window kind, or none: no workspace needed.
            if keybinds.isKeybind(pressed, of: .newWindow), !shellTakes(.newWindow), NSApp.modalWindow == nil,
               event.window?.attachedSheet == nil {
                ExternalOpener.shared.openScratchWindow()
                return nil
            }
            guard let workspace = self?.current,
                  // Not while a sheet or alert is up.
                  event.window?.attachedSheet == nil, NSApp.modalWindow == nil else { return event }
            // In the terminal, a keybind without ⌘ goes to the shell; see ConfigKeyCommand.
            let terminalHasFocus = workspace.terminal?.isFocused == true
            func runs(_ command: ConfigKeyCommand) -> Bool {
                keybinds.isKeybind(pressed, of: command) && !(terminalHasFocus && command.leavesToShell(pressed))
            }
            switch pressed {
            // Toggle Sidebar here too, so a preview's web page or the terminal, which see key equivalents
            // before the menu, can't keep it.
            case _ where runs(.toggleSidebar):
                guard event.window === workspace.window else { return event }
                workspace.toggleSidebar()
            // Likewise the right sidebar's.
            case _ where runs(.toggleRightSidebar):
                guard event.window === workspace.window else { return event }
                workspace.toggleRightSidebar()
            case _ where runs(.outline):
                guard event.window === workspace.window else { return event }
                workspace.toggleRightSidebar(.outline)
            case _ where runs(.fileInfo):
                guard event.window === workspace.window else { return event }
                workspace.toggleRightSidebar(.info)
            // The rest are here as well as in the menus because menu items bound to ⇧⌘ + a letter didn't
            // reliably win over the plain ⌘ + letter items (⇧⌘V lost to Paste, ⇧⌘F to Find).
            case _ where runs(.togglePreview):
                guard workspace.activeBuffer?.previewFormat != nil else { return event }
                workspace.togglePreview()
            case _ where runs(.toggleSideBySidePreview):
                guard workspace.activeBuffer?.previewFormat?.allowsSideBySide == true else { return event }
                workspace.toggleSideBySidePreview()
            case _ where runs(.findInProject):
                workspace.showSearch()
            case _ where runs(.replaceInProject):
                workspace.showReplace()
            case _ where runs(.explorer):
                workspace.focusExplorer()
            case _ where keybinds.isKeybind(pressed, of: FixedKeyCommand.saveAs):
                guard workspace.activeBuffer?.textController != nil else { return event }
                workspace.saveActiveAs()
            case _ where keybinds.isKeybind(pressed, of: FixedKeyCommand.closeWindow):
                event.window?.performClose(nil)
            case _ where runs(.commandPalette):
                workspace.toggleCommandPalette()
            case _ where runs(.reopenClosedTab):
                guard workspace.canReopenClosedTab else { return event }
                workspace.reopenClosedTab()
            case _ where runs(.revealInExplorer):
                guard let url = workspace.activeTab, workspace.contains(url) else { return event }
                workspace.revealInTree(url)
                workspace.requestSidebarFocus(.tree)
            // The panes' commands here too: a menu item with Shift can lose its key to one without (⇧⌘D to ⌘D).
            case _ where runs(.splitRight):
                // In the file tree ⌘D stays Duplicate, though Split Right has it too (a choice):
                // done here, since the menu would otherwise take the key before the tree sees it.
                if workspace.isTreeFocused, keybinds.isSameKeystroke(pressed, Self.duplicateInTree) {
                    if workspace.treeEdit == nil, let url = workspace.selection { workspace.duplicate(url) }
                } else {
                    workspace.splitPane(.horizontal)
                }
            case _ where runs(.splitDown):
                workspace.splitPane(.vertical)
            case _ where runs(.focusNextPane):
                guard workspace.layout.isSplit else { return event }
                workspace.focusPane(offsetBy: 1)
            case _ where runs(.focusPreviousPane):
                guard workspace.layout.isSplit else { return event }
                workspace.focusPane(offsetBy: -1)
            case _ where runs(.closePane):
                guard workspace.layout.isSplit else { return event }
                workspace.closePane()
            case _ where runs(.closeOtherPanes):
                guard workspace.layout.isSplit else { return event }
                workspace.closeOtherPanes()
            // ⇧⌘] / ⇧⌘[, the other usual pair for stepping through tabs, next to the menu's keybind, unless
            // a command uses it.
            case _ where keybinds.isSameKeystroke(pressed, Self.nextTab) && !keybinds.isBound(pressed):
                workspace.selectTab(offsetBy: 1)
            case _ where keybinds.isSameKeystroke(pressed, Self.previousTab) && !keybinds.isBound(pressed):
                workspace.selectTab(offsetBy: -1)
            default:
                return event
            }
            return nil
        }
    }
}

/// Invisible view that reports when its window becomes or stops being key.
struct KeyWindowTracker: NSViewRepresentable {
    let workspace: WorkspaceModel

    func makeNSView(context: Context) -> TrackerView {
        TrackerView(workspace: workspace)
    }

    func updateNSView(_ nsView: TrackerView, context: Context) {
        nsView.workspace = workspace
    }

    final class TrackerView: NSView {
        weak var workspace: WorkspaceModel?

        init(workspace: WorkspaceModel) {
            self.workspace = workspace
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        @objc private func windowFrameDidChange() {
            guard let window else { return }
            workspace?.saveFrame(of: window)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window else { return }
            workspace?.window = window
            // After SwiftUI has placed the window, or its placement wins.
            DispatchQueue.main.async { [weak self, weak window] in
                guard let window else { return }
                self?.workspace?.restoreFrame(of: window)
                for name in [NSWindow.didEndLiveResizeNotification, NSWindow.didMoveNotification] {
                    NotificationCenter.default.addObserver(
                        self as Any, selector: #selector(Self.windowFrameDidChange), name: name, object: window
                    )
                }
            }
            NotificationCenter.default.addObserver(
                self, selector: #selector(keyStateDidChange),
                name: NSWindow.didBecomeKeyNotification, object: window
            )
            NotificationCenter.default.addObserver(
                self, selector: #selector(keyStateDidChange),
                name: NSWindow.didResignKeyNotification, object: window
            )
            NotificationCenter.default.addObserver(
                self, selector: #selector(visibilityDidChange),
                name: NSWindow.didChangeOcclusionStateNotification, object: window
            )
            if window.isKeyWindow { keyStateDidChange() }
        }

        /// The window came out from behind others, off the Dock or from another Space, or went.
        @objc private func visibilityDidChange() {
            DispatchQueue.main.async { [weak self] in
                guard let self, window?.occlusionState.contains(.visible) == true else { return }
                workspace?.catchUp()
            }
        }

        /// Published a turn later: this is reached in the middle of a SwiftUI view update
        /// (the view joining a window that is already key, or SwiftUI making the window
        /// key), where changing what `AppCommands` observes isn't allowed.
        @objc private func keyStateDidChange() {
            DispatchQueue.main.async { [weak self] in self?.publishKeyState() }
        }

        /// Reads the window's state now rather than trusting the notification, so a
        /// window that became key and resigned again before this ran isn't published.
        private func publishKeyState() {
            guard let workspace else { return }
            let key = KeyWorkspace.shared
            if window?.isKeyWindow == true {
                workspace.catchUp()
                if key.current !== workspace { key.current = workspace }
            } else if key.current === workspace {
                key.current = nil
            }
        }
    }
}
