import Foundation

/// The project and reader windows that are open, in the order they opened, kept in UserDefaults so the next
/// launch can reopen them (`ExternalOpener.reopenLastWindows`); each project then restores its own tabs.
///
/// Based keeps this itself because macOS restores windows only when "Close windows when quitting an
/// application" (System Settings › Desktop & Dock) is off, and it is on by default.
final class OpenWindowsStore {
    static let shared = OpenWindowsStore()

    enum Window: Codable, Equatable {
        case project(RecentProject.ID)
        /// A reader window, by the file it opened on.
        case reader(String)
    }

    private static let key = "openWindows"

    /// What was open when Based last quit, read once at launch.
    let lastSession: [Window]
    private var open: [(workspace: ObjectIdentifier, window: Window)] = []
    /// Set once quitting is certain: the windows closing on the way out must not empty the list.
    private var isFrozen = false

    private init() {
        lastSession = UserDefaults.standard.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode([Window].self, from: $0) } ?? []
    }

    func add(_ window: Window, for workspace: WorkspaceModel) {
        guard !isFrozen else { return }
        open.removeAll { $0.workspace == ObjectIdentifier(workspace) }
        open.append((ObjectIdentifier(workspace), window))
        save()
    }

    func remove(_ workspace: WorkspaceModel) {
        guard !isFrozen else { return }
        open.removeAll { $0.workspace == ObjectIdentifier(workspace) }
        save()
    }

    func freeze() {
        isFrozen = true
    }

    private func save() {
        var windows: [Window] = []
        for entry in open where !windows.contains(entry.window) { windows.append(entry.window) }
        guard let data = try? JSONEncoder().encode(windows) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
    }
}
