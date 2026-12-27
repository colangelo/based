import Foundation
import SwiftUI

/// Protocol describing a key command.
protocol KeyCommand: Identifiable, CaseIterable, RawRepresentable where RawValue == String {}

// MARK: FixedKeyCommand

/// A fixed (non-configurable) key command: the File menu's basics and indenting, which
/// keep the keys every Mac app uses. Presets can still bind it to a different key.
enum FixedKeyCommand: String, KeyCommand {

    var id: String {
        self.rawValue
    }

    case settings
    case newFile = "new_file"
    case `open`
    case save
    case saveAs = "save_as"
    case saveAll = "save_all"
    case closeTab = "close_tab"
    case closeWindow = "close_window"
    case indent
    case outdent
}

// MARK: ConfigKeyCommand

/// A configurable key command: every other command in Based's menus that has a key.
/// Its raw value is the id in the `.basedkb` presets and in the saved keybinds.
enum ConfigKeyCommand: String, KeyCommand {

    var id: String {
        self.rawValue
    }

    case newWindow = "new_window"
    case newFolder = "new_folder"
    case quickOpen = "quick_open"
    case commandPalette = "command_palette"
    case welcomeWindow = "welcome_window"
    case toggleSidebar = "toggle_sidebar"
    case explorer
    case focusEditor = "focus_editor"
    case findInProject = "find_in_project"
    case replaceInProject = "replace_in_project"
    case sourceControl = "source_control"
    case filterTreeFiles = "filter_tree_files"
    case refreshExplorer = "refresh_explorer"
    case revealInExplorer = "reveal_in_explorer"
    case toggleRightSidebar = "toggle_right_sidebar"
    case outline
    case fileInfo = "file_info"
    case toggleTerminal = "toggle_terminal"
    case newTerminal = "new_terminal"
    case clearTerminal = "clear_terminal"
    case togglePreview = "toggle_preview"
    case toggleSideBySidePreview = "toggle_side_by_side_preview"
    case toggleChanges = "toggle_changes"
    case fileHistory = "file_history"
    case lineBlame = "line_blame"
    case selectNextTab = "select_next_tab"
    case selectPreviousTab = "select_previous_tab"
    case selectTab1 = "select_tab_1"
    case selectTab2 = "select_tab_2"
    case selectTab3 = "select_tab_3"
    case selectTab4 = "select_tab_4"
    case selectTab5 = "select_tab_5"
    case selectTab6 = "select_tab_6"
    case selectTab7 = "select_tab_7"
    case selectTab8 = "select_tab_8"
    case selectLastTab = "select_last_tab"
    case moveTabLeft = "move_tab_left"
    case moveTabRight = "move_tab_right"
    case closeOtherTabs = "close_other_tabs"
    case reopenClosedTab = "reopen_closed_tab"
    case reloadFromDisk = "reload_from_disk"
    case splitRight = "split_right"
    case splitDown = "split_down"
    case focusNextPane = "focus_next_pane"
    case focusPreviousPane = "focus_previous_pane"
    case closePane = "close_pane"
    case closeOtherPanes = "close_other_panes"
    case goToLine = "go_to_line"
    case toggleComment = "toggle_comment"
    case moveLineUp = "move_line_up"
    case moveLineDown = "move_line_down"
    case duplicateLineUp = "duplicate_line_up"
    case duplicateLineDown = "duplicate_line_down"
    case addCaretAbove = "add_caret_above"
    case addCaretBelow = "add_caret_below"
    case fold
    case unfold
    case foldAll = "fold_all"
    case unfoldAll = "unfold_all"
    case toggleInvisibles = "toggle_invisibles"
    case toggleWordWrap = "toggle_word_wrap"
    case nextAppearance = "next_appearance"
    case increaseFontSize = "increase_font_size"
    case decreaseFontSize = "decrease_font_size"
    case resetFontSize = "reset_font_size"
    case showInTower = "show_in_tower"
    case historyInTower = "history_in_tower"
    case blameInTower = "blame_in_tower"
    /// Stops the git operation under way (Stop Committing, Stop Pushing…); ⌘. in the presets.
    case cancelGitOperation = "cancel_git_operation"

    /// Select Tab 1 to 8 and Select Last Tab, in order: the tab each goes to is its place here (9 for the last).
    static let selectTabByNumber: [ConfigKeyCommand] = [
        .selectTab1, .selectTab2, .selectTab3, .selectTab4, .selectTab5, .selectTab6, .selectTab7, .selectTab8, .selectLastTab,
    ]

    /// Whether the command is for the terminal too, so its keybind still works while the
    /// terminal has focus even without ⌘. Other keybinds without ⌘ are left to the shell.
    var worksInTerminal: Bool {
        switch self {
        case .toggleTerminal, .newTerminal, .clearTerminal, .selectNextTab, .selectPreviousTab: true
        default: false
        }
    }

    /// Whether the keybind, while the terminal has focus, goes to the shell rather than to
    /// this command: it has no ⌘, so it may be a key the shell uses (⌃R, ⌃G).
    func leavesToShell(_ keybind: Keybind) -> Bool {
        !worksInTerminal && !keybind.modifiers.contains(.command)
    }
}

// MARK: SystemKeyCommand

/// A shortcut that doesn't come from `AppCommands`, so it can't change: a menu item
/// from macOS or from SwiftUI's `TextEditingCommands`, a key a view handles itself, or
/// one macOS takes before any app sees it.
/// Listed so a keybind can't take its shortcut. The Window menu's tiling items, bound
/// only with the Globe key, are left out: the recorder can't record that key.
enum SystemKeyCommand: String, CaseIterable, Identifiable {
    
    var id: String {
        self.rawValue
    }
    
    // Based menu
    case hide
    case hideOthers
    case quit
    case quitAndKeepWindows
    // Edit menu
    case undo
    case redo
    case cut
    case copy
    case paste
    case selectAll
    case find
    case findAndReplace
    case findNext
    case findPrevious
    case useSelectionForFind
    case jumpToSelection
    case showSpellingAndGrammar
    case checkDocumentNow
    case emojiAndSymbols
    // View menu
    case showAllTabs
    case enterFullScreen
    // Window menu
    case minimize
    case minimizeAll
    // Apple menu
    case forceQuit
    case forceQuitBased
    case lockScreen
    case logOut
    case logOutNow
    // Help menu
    case help
    // Handled by views, which get keys after the menus do.
    case commit
    // Home-row twins of the arrows (`HomeRowKeys.swift`); a menu key equivalent would take them first.
    case listNext
    case listPrevious
    case treeOpenFolder
    case treeCloseFolder
    // The file tree's own keys, when it has the keyboard (`FileTreeView.swift`).
    case treeRevealInFinder
    case treeCopyPath
    case treeCopyRelativePath
    // macOS's own keys, on by default: a keybind on one would never run.
    case switchApps
    case switchAppsBack
    case nextWindow
    case spotlight
    case finderSearch
    case inputSource
    case nextInputSource
    case missionControl
    case appWindows
    case spaceLeft
    case spaceRight
    case screenshot
    case screenshotArea
    case screenshotToClipboard
    case screenshotAreaToClipboard
    case screenshotTools
    case lookUp
    case dock
    // Keyboard navigation and Accessibility (System Settings › Keyboard › Keyboard Shortcuts), on by default.
    case keyboardAccess
    case focusMenuBar
    case focusDock
    case focusWindow
    case focusToolbar
    case focusFloatingWindow
    case tabFocusMode
    case focusStatusMenus
    case voiceOver
    case accessibilityShortcuts
    
    var title: String {
        switch self {
        case .hide: "Hide Based"
        case .hideOthers: "Hide Others"
        case .quit: "Quit Based"
        case .quitAndKeepWindows: "Quit and Keep Windows"
        case .undo: "Undo"
        case .redo: "Redo"
        case .cut: "Cut"
        case .copy: "Copy"
        case .paste: "Paste"
        case .selectAll: "Select All"
        case .find: "Find"
        case .findAndReplace: "Find and Replace"
        case .findNext: "Find Next"
        case .findPrevious: "Find Previous"
        case .useSelectionForFind: "Use Selection for Find"
        case .jumpToSelection: "Jump to Selection"
        case .showSpellingAndGrammar: "Show Spelling and Grammar"
        case .checkDocumentNow: "Check Document Now"
        // Shown as 🌐E, but ⌃⌘Space still works.
        case .emojiAndSymbols: "Emoji & Symbols"
        case .showAllTabs: "Show All Tabs"
        // Shown as 🌐F, but ⌃⌘F still works.
        case .enterFullScreen: "Enter Full Screen"
        case .minimize: "Minimize"
        case .minimizeAll: "Minimize All"
        case .forceQuit: "Force Quit"
        case .forceQuitBased: "Force Quit Based"
        case .lockScreen: "Lock Screen"
        case .logOut: "Log Out"
        case .logOutNow: "Log Out Without Asking"
        case .help: "Based Help"
        case .commit: "Commit (in the commit message)"
        case .listNext: "Moves down in lists, as ↓"
        case .listPrevious: "Moves up in lists, as ↑"
        case .treeOpenFolder: "Moves in lists, as → (opens a folder in the file tree)"
        case .treeCloseFolder: "Moves in lists, as ← (closes a folder in the file tree)"
        case .treeRevealInFinder: "Reveal in Finder (in the file tree)"
        case .treeCopyPath: "Copy Path (in the file tree), Match Case (in find)"
        case .treeCopyRelativePath: "Copy Relative Path (in the file tree)"
        case .switchApps: "Switch apps (macOS)"
        case .switchAppsBack: "Switch apps backwards (macOS)"
        case .nextWindow: "Next window of the app (macOS)"
        case .spotlight: "Spotlight (macOS)"
        case .finderSearch: "Search in Finder (macOS)"
        case .inputSource: "Previous input source (macOS)"
        case .nextInputSource: "Next input source (macOS)"
        case .missionControl: "Mission Control (macOS)"
        case .appWindows: "Application windows (macOS)"
        case .spaceLeft: "Move a space left (macOS)"
        case .spaceRight: "Move a space right (macOS)"
        case .screenshot: "Screenshot (macOS)"
        case .screenshotArea: "Screenshot of an area (macOS)"
        case .screenshotToClipboard: "Screenshot to the clipboard (macOS)"
        case .screenshotAreaToClipboard: "Screenshot of an area to the clipboard (macOS)"
        case .screenshotTools: "Screenshot and recording options (macOS)"
        case .lookUp: "Look Up (macOS)"
        case .dock: "Hide or show the Dock (macOS)"
        case .keyboardAccess: "Turn keyboard access on or off (macOS)"
        case .focusMenuBar: "Move focus to the menu bar (macOS)"
        case .focusDock: "Move focus to the Dock (macOS)"
        case .focusWindow: "Move focus to the active or next window (macOS)"
        case .focusToolbar: "Move focus to the window toolbar (macOS)"
        case .focusFloatingWindow: "Move focus to the floating window (macOS)"
        case .tabFocusMode: "Change the way Tab moves focus (macOS)"
        case .focusStatusMenus: "Move focus to status menus (macOS)"
        case .voiceOver: "Turn VoiceOver on or off (macOS)"
        case .accessibilityShortcuts: "Accessibility Shortcuts (macOS)"
        }
    }
    
    var keybind: Keybind {
        switch self {
        case .hide: .init(key: "h", modifiers: .command)!
        case .hideOthers: .init(key: "h", modifiers: [.option, .command])!
        case .quit: .init(key: "q", modifiers: .command)!
        case .quitAndKeepWindows: .init(key: "q", modifiers: [.option, .command])!
        case .undo: .init(key: "z", modifiers: .command)!
        case .redo: .init(key: "z", modifiers: [.shift, .command])!
        case .cut: .init(key: "x", modifiers: .command)!
        case .copy: .init(key: "c", modifiers: .command)!
        case .paste: .init(key: "v", modifiers: .command)!
        case .selectAll: .init(key: "a", modifiers: .command)!
        case .find: .init(key: "f", modifiers: .command)!
        case .findAndReplace: .init(key: "f", modifiers: [.option, .command])!
        case .findNext: .init(key: "g", modifiers: .command)!
        case .findPrevious: .init(key: "g", modifiers: [.shift, .command])!
        case .useSelectionForFind: .init(key: "e", modifiers: .command)!
        case .jumpToSelection: .init(key: "j", modifiers: .command)!
        case .showSpellingAndGrammar: .init(key: ":", modifiers: .command)!
        case .checkDocumentNow: .init(key: ";", modifiers: .command)!
        case .emojiAndSymbols: .init(key: .space, modifiers: [.control, .command])!
        case .showAllTabs: .init(key: "\\", modifiers: [.shift, .command])!
        case .enterFullScreen: .init(key: "f", modifiers: [.control, .command])!
        case .minimize: .init(key: "m", modifiers: .command)!
        case .minimizeAll: .init(key: "m", modifiers: [.option, .command])!
        case .forceQuit: .init(key: .escape, modifiers: [.option, .command])!
        case .forceQuitBased: .init(key: .escape, modifiers: [.option, .shift, .command])!
        case .lockScreen: .init(key: "q", modifiers: [.control, .command])!
        case .logOut: .init(key: "q", modifiers: [.shift, .command])!
        case .logOutNow: .init(key: "q", modifiers: [.option, .shift, .command])!
        case .help: .init(key: "?", modifiers: .command)!
        case .commit: .init(key: .return, modifiers: .command)!
        case .listNext: .init(key: "n", modifiers: .control)!
        case .listPrevious: .init(key: "p", modifiers: .control)!
        case .treeOpenFolder: .init(key: "f", modifiers: .control)!
        case .treeCloseFolder: .init(key: "b", modifiers: .control)!
        case .treeRevealInFinder: .init(key: "r", modifiers: .command)!
        case .treeCopyPath: .init(key: "c", modifiers: [.option, .command])!
        case .treeCopyRelativePath: .init(key: "c", modifiers: [.option, .shift, .command])!
        case .switchApps: .init(key: .tab, modifiers: .command)!
        case .switchAppsBack: .init(key: .tab, modifiers: [.shift, .command])!
        case .nextWindow: .init(key: "`", modifiers: .command)!
        case .spotlight: .init(key: .space, modifiers: .command)!
        case .finderSearch: .init(key: .space, modifiers: [.option, .command])!
        case .inputSource: .init(key: .space, modifiers: .control)!
        case .nextInputSource: .init(key: .space, modifiers: [.control, .option])!
        case .missionControl: .init(key: .upArrow, modifiers: .control)!
        case .appWindows: .init(key: .downArrow, modifiers: .control)!
        case .spaceLeft: .init(key: .leftArrow, modifiers: .control)!
        case .spaceRight: .init(key: .rightArrow, modifiers: .control)!
        case .screenshot: .init(key: "3", modifiers: [.shift, .command])!
        case .screenshotArea: .init(key: "4", modifiers: [.shift, .command])!
        case .screenshotToClipboard: .init(key: "3", modifiers: [.control, .shift, .command])!
        case .screenshotAreaToClipboard: .init(key: "4", modifiers: [.control, .shift, .command])!
        case .screenshotTools: .init(key: "5", modifiers: [.shift, .command])!
        case .lookUp: .init(key: "d", modifiers: [.control, .command])!
        case .dock: .init(key: "d", modifiers: [.option, .command])!
        case .keyboardAccess: .init(key: Keybind.SpecialKey.f1.keyEquivalent, modifiers: .control)!
        case .focusMenuBar: .init(key: Keybind.SpecialKey.f2.keyEquivalent, modifiers: .control)!
        case .focusDock: .init(key: Keybind.SpecialKey.f3.keyEquivalent, modifiers: .control)!
        case .focusWindow: .init(key: Keybind.SpecialKey.f4.keyEquivalent, modifiers: .control)!
        case .focusToolbar: .init(key: Keybind.SpecialKey.f5.keyEquivalent, modifiers: .control)!
        case .focusFloatingWindow: .init(key: Keybind.SpecialKey.f6.keyEquivalent, modifiers: .control)!
        case .tabFocusMode: .init(key: Keybind.SpecialKey.f7.keyEquivalent, modifiers: .control)!
        case .focusStatusMenus: .init(key: Keybind.SpecialKey.f8.keyEquivalent, modifiers: .control)!
        case .voiceOver: .init(key: Keybind.SpecialKey.f5.keyEquivalent, modifiers: .command)!
        case .accessibilityShortcuts: .init(key: Keybind.SpecialKey.f5.keyEquivalent, modifiers: [.option, .command])!
        }
    }
}
