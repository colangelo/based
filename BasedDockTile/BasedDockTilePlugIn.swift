import AppKit

/// Based's Dock tile while Based is closed: the icon chosen in Settings › General › App Icon (`AppIconChoice` in the
/// app). The Dock loads this plug-in from `Contents/PlugIns` (the app's `NSDockTilePlugIn` key), as Rex does for its
/// icons; while Based runs, the app sets its own icon. The choice is read from the app's preferences, and the app
/// posts `ac.based.appIconChanged` when it changes; macOS posts `AppleInterfaceThemeChangedNotification` when the
/// System theme's light or dark changes. The icon is drawn by `AppIconRenderer` (IconRender/), the file the app
/// compiles too, from the masks in the app's resources. Nothing else of the app is linked in.
@objc(BasedDockTilePlugIn)
final class BasedDockTilePlugIn: NSObject, NSDockTilePlugIn {
    private var dockTile: NSDockTile?
    private var observers: [NSObjectProtocol] = []

    func setDockTile(_ dockTile: NSDockTile?) {
        self.dockTile = dockTile
        let center = DistributedNotificationCenter.default()
        observers.forEach(center.removeObserver)
        observers = []
        guard dockTile != nil else { return }
        observers = ["ac.based.appIconChanged", "AppleInterfaceThemeChangedNotification"].map { name in
            center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.update() }
            }
        }
        update()
    }

    private func update() {
        guard let dockTile else { return }
        let app = "ac.based" as CFString
        CFPreferencesAppSynchronize(app)
        func stored<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
            (CFPreferencesCopyAppValue(key as CFString, app) as? String).flatMap(T.init) ?? fallback
        }
        let standard = AppIconStyle.standard
        let style = AppIconStyle(design: stored("appIconDrawing", standard.design),
                                 theme: stored("appIconTheme", standard.theme), cursor: stored("appIconCursor", standard.cursor),
                                 weight: stored("appIconWeight", standard.weight), font: stored("appIconFont", standard.font))
        if let resources = Self.resources,
           let image = AppIconRenderer.image(style, isDark: AppIconRenderer.systemIsDark, resources: resources) {
            let view = NSImageView(image: image)
            view.imageScaling = .scaleProportionallyUpOrDown
            dockTile.contentView = view
        } else {
            // The standard icon: the app's own.
            dockTile.contentView = nil
        }
        dockTile.display()
    }

    /// Based.app/Contents/Resources of a copy of Based that is still there, looked up at every draw. Not only the
    /// copy this plug-in was loaded from: the Dock's tile process lives for days and may have loaded it from the copy
    /// Sparkle unpacked for an update, which is deleted once the update is in place, and then drew the standard icon
    /// after every quit (#107). LaunchServices names the installed copy.
    static var resources: URL? {
        let own = Bundle(for: BasedDockTilePlugIn.self).bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        let workspace = NSWorkspace.shared
        let installed = ([workspace.urlForApplication(withBundleIdentifier: "ac.based")].compactMap { $0 }
            + workspace.urlsForApplications(withBundleIdentifier: "ac.based")).map { $0.appending(path: "Contents") }
        return ([own] + installed).map { $0.appending(path: "Resources") }.first {
            FileManager.default.fileExists(atPath: $0.appending(path: "AppIcon.icns").path(percentEncoded: false))
        }
    }
}
