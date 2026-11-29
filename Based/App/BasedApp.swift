import SwiftUI

enum WindowID {
    static let welcome = "welcome"
    static let workspace = "workspace"
    /// A reader window for one Markdown file, keyed by its URL.
    static let reader = "reader"
    /// A New Window (⇧⌘N): untitled tabs and no folder. Keyed by a fresh UUID each time, so the group never opens
    /// a window of its own at launch or reopen, as the workspace group does not.
    static let scratch = "scratch"
    static let settings = "settings"
}

/// One executable for the app and the `based` command line tool: started as `based` (the link in
/// ~/.local/bin), it runs the command and exits before any window exists.
@main
enum Entry {
    static func main() {
        if BasedCLI.isInvoked { exit(BasedCLI.run(Array(CommandLine.arguments.dropFirst()))) }
        BasedApp.main()
    }
}

struct BasedApp: App {
    /// A new project or reader window: half the screen's width (at least 1180 points, or 90% of a screen narrower
    /// than that) and five sixths of its height. On a wide or ultrawide display that is half of it; on a
    /// laptop it stays a usable editor. macOS then remembers each window's own frame.
    static func placement(on display: DisplayProxy) -> WindowPlacement {
        let visible = display.visibleRect
        let width = min(max(visible.width / 2, 1180), visible.width * 0.9)
        let height = visible.height * 5 / 6
        // No position: macOS centers the first window and cascades the next ones.
        return WindowPlacement(size: CGSize(width: width, height: height))
    }

    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate

    init() {
        EditorSettings.shared.installKeyboardShortcuts()
        MenuShortcutRefresh.install()
        KeyWorkspace.shared.installKeyboardShortcuts()
        // Starts Sparkle (if UpdatePolicy allows), which schedules the daily check.
        _ = AppUpdater.shared
    }

    var body: some Scene {
        Window("Welcome to Based", id: WindowID.welcome) {
            WelcomeView()
                .frame(width: 780, height: 480)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .windowBackgroundDragBehavior(.enabled)
        .defaultPosition(.center)
        .restorationBehavior(.disabled)
        // Files and folders from Finder go to AppDelegate/ExternalOpener; without
        // this, SwiftUI also brings up this window for each of them.
        .handlesExternalEvents(matching: [])

        WindowGroup("Workspace", id: WindowID.workspace, for: RecentProject.ID.self) { $projectID in
            WorkspaceWindow(projectID: projectID)
        }
        .defaultWindowPlacement { _, context in Self.placement(on: context.defaultDisplay) }
        // Based reopens these itself (OpenWindowsStore): macOS's own restoration is off
        // whenever "Close windows when quitting an application" is, which is the default.
        .restorationBehavior(.disabled)
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.enabled)
        .handlesExternalEvents(matching: [])
        .commands {
            TextEditingCommands()
            AppCommands()
            WindowColorCommands()
            StatsCommands()
        }

        WindowGroup("Reader", id: WindowID.reader, for: URL.self) { $fileURL in
            WorkspaceWindow(readerFile: fileURL)
        }
        .defaultWindowPlacement { _, context in Self.placement(on: context.defaultDisplay) }
        .restorationBehavior(.disabled)
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.enabled)
        .handlesExternalEvents(matching: [])

        WindowGroup("Untitled", id: WindowID.scratch, for: UUID.self) { _ in
            WorkspaceWindow(isScratch: true)
        }
        .defaultWindowPlacement { _, context in Self.placement(on: context.defaultDisplay) }
        // Never reopened: it has no folder (and OpenWindowsStore does not record it).
        .restorationBehavior(.disabled)
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.enabled)
        .handlesExternalEvents(matching: [])

        // A regular window rather than a Settings scene: SwiftUI keeps Settings windows a
        // fixed size. AppCommands opens it from ⌘, and About Based.
        Window("Settings", id: WindowID.settings) {
            SettingsView()
                .windowMinimizeBehavior(.disabled)
        }
        // Tall enough for About with all its licenses, with no scrolling.
        .defaultSize(width: 760, height: 680)
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.enabled)
        .windowResizability(.contentMinSize)
        .restorationBehavior(.disabled)
        .handlesExternalEvents(matching: [])
        .commandsRemoved()
    }
}
