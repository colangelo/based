import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // The settings file first, then the appearance it may set, before any window shows, so none flashes in
        // the other appearance.
        SettingsFile.shared.start()
        EditorSettings.shared.applyAppearance()
        // No macOS window tabs: files have their own tabs, a new window tab would be a window without a
        // project, and the tab bar would cover the top of the sidebar, which sits in the title bar. This
        // also drops Show Tab Bar and the like from the menus, whatever "Prefer tabs" says in System
        // Settings.
        NSWindow.allowsAutomaticWindowTabbing = false
        // Most of Based's buttons are only an icon, and AppKit takes well over a second
        // to show the hint that says what one does. In milliseconds; as a registered
        // default, it gives way to one set for the whole Mac.
        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 400])
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        CLIBridge.shared.start()
        AppIconChoice.shared.apply()
    }

    /// The `based` command brings Based forward with `open -a` after its request; that reopen must not add the
    /// Welcome window while the project's window is still on its way.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        !CLIBridge.shared.isRightAfterOpen
    }

    /// Files and folders from Finder's Open With, the Dock icon or `open -a`.
    func application(_ application: NSApplication, open urls: [URL]) {
        ExternalOpener.shared.open(urls)
    }

    /// Quitting asks about unsaved files in each project window first, in a sheet,
    /// so the answer comes back later. With hot exit (#97) their text is copied first, and only what could not be
    /// copied is asked about.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        UnsavedChangesGuard.GuardView.prepareForQuitting()
        guard UnsavedChangesGuard.GuardView.needsConfirmation else {
            willQuit()
            return .terminateNow
        }
        UnsavedChangesGuard.GuardView.confirmQuitting { proceed in
            if proceed { self.willQuit() }
            NSApp.reply(toApplicationShouldTerminate: proceed)
        }
        return .terminateLater
    }

    /// This process's `based` key file goes with it (#136).
    func applicationWillTerminate(_ notification: Notification) {
        CLIBridge.shared.stop()
    }

    private func willQuit() {
        WorkspaceModel.isQuitting = true
        OpenWindowsStore.shared.freeze()
        UnsavedChangesGuard.GuardView.settleForQuitting()
    }
}
