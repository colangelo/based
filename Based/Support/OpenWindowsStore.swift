import Foundation

/// The project and reader windows that are open, in the order they opened, kept in UserDefaults so the next
/// launch can reopen them (`ExternalOpener.reopenLastWindows`); each project then restores its own tabs. With
/// them, each window's reading choices (#124), which a reopened window starts from.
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
    /// Its own key, so a Based from before it still reads the list of windows.
    private static let readingsKey = "openWindowReadings"

    /// What was open when Based last quit, read once at launch.
    let lastSession: [Window]
    private var lastReadings: LastSessionReadings<Window>
    private var open: [(workspace: ObjectIdentifier, window: Window, reading: ReadingStyle)] = []
    /// Set once quitting is certain: the windows closing on the way out must not empty the list.
    private var isFrozen = false

    private init() {
        lastSession = UserDefaults.standard.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode([Window].self, from: $0) } ?? []
        lastReadings = LastSessionReadings(data: UserDefaults.standard.data(forKey: Self.readingsKey))
    }

    /// The launch has reopened these windows of `lastSession`: only they start from their saved choices.
    func didReopen(_ windows: [Window]) {
        lastReadings.keep(only: windows)
    }

    /// The reading choices a window opening now starts from: its own if the launch reopened it, else the defaults
    /// (View › Reading). Given once: the same window opened again later is a new window.
    func reading(for window: Window) -> ReadingChoices {
        lastReadings.take(for: window, defaults: EditorSettings.shared.readingDefaults)
    }

    func add(_ window: Window, for workspace: WorkspaceModel) {
        guard !isFrozen else { return }
        open.removeAll { $0.workspace == ObjectIdentifier(workspace) }
        open.append((ObjectIdentifier(workspace), window, workspace.reading))
        workspace.reading.onChange = { [weak self] in self?.saveReadings() }
        save()
    }

    func remove(_ workspace: WorkspaceModel) {
        guard !isFrozen else { return }
        open.removeAll { $0.workspace == ObjectIdentifier(workspace) }
        save()
    }

    /// The projects with a window open.
    var openProjects: Set<RecentProject.ID> {
        Set(open.compactMap { if case .project(let id) = $0.window { id } else { nil } })
    }

    func freeze() {
        isFrozen = true
    }

    private func save() {
        var windows: [Window] = []
        for entry in open where !windows.contains(entry.window) { windows.append(entry.window) }
        guard let data = try? JSONEncoder().encode(windows) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
        saveReadings()
    }

    private func saveReadings() {
        guard !isFrozen,
              let data = LastSessionReadings<Window>.data(for: open.map { ($0.window, $0.reading.choices) }) else { return }
        UserDefaults.standard.set(data, forKey: Self.readingsKey)
    }
}
