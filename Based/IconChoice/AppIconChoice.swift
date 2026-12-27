import AppKit
import Observation

// App icon choice: Settings › General offers the icon the Dock and the app switcher show: the design (the sheet or the
// letter), the theme, and for the letter the cursor's color, the weight and the font. `AppIconRenderer` (IconRender/, also
// compiled into the Dock tile plug-in) draws it from the masks in `Icons/`; while Based is closed the plug-in
// (BasedDockTile/) shows it. The feature lives in this folder and IconRender/; the rest of Based touches it in a
// few one-line hooks (`AppIconSettingsSection` in Settings, `AppIconChoice.shared.apply()` at launch,
// `currentImage` where the app's icon is drawn, and the `icon.*` keys in `SettingsFile`), which keeps porting
// upstream Silica simple. The masks and the fonts are drawn by `just icon-choices`.

@Observable
final class AppIconChoice {
    static let shared = AppIconChoice()

    static let defaultStyle = AppIconStyle.standard

    private enum Key {
        /// Not `appIconDesign`, which older versions stored another choice under (`AppIconMigration`).
        static let design = "appIconDrawing"
        static let theme = "appIconTheme"
        static let cursor = "appIconCursor"
        static let weight = "appIconWeight"
        static let font = "appIconFont"
    }

    var design: AppIconDesign {
        didSet { if design != oldValue { changed(Key.design, design.rawValue) } }
    }

    var theme: AppIconTheme {
        didSet { if theme != oldValue { changed(Key.theme, theme == Self.defaultStyle.theme ? nil : theme.rawValue) } }
    }

    var cursor: AppIconCursor {
        didSet { if cursor != oldValue { changed(Key.cursor, cursor == Self.defaultStyle.cursor ? nil : cursor.rawValue) } }
    }

    var weight: AppIconWeight {
        didSet { if weight != oldValue { changed(Key.weight, weight == Self.defaultStyle.weight ? nil : weight.rawValue) } }
    }

    var font: AppIconFont {
        didSet { if font != oldValue { changed(Key.font, font == Self.defaultStyle.font ? nil : font.rawValue) } }
    }

    /// Whether macOS is in Dark appearance, for the System theme.
    private var systemIsDark: Bool

    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var cached: (style: AppIconStyle, isDark: Bool, image: NSImage?)?

    private init() {
        let defaults = UserDefaults.standard
        AppIconMigration.migrate(defaults, themeKey: Key.theme, cursorKey: Key.cursor)
        AppIconMigration.migrateDesign(defaults, designKey: Key.design, themeKey: Key.theme, cursorKey: Key.cursor,
                                       weightKey: Key.weight, fontKey: Key.font)
        design = defaults.string(forKey: Key.design).flatMap(AppIconDesign.init) ?? Self.defaultStyle.design
        theme = defaults.string(forKey: Key.theme).flatMap(AppIconTheme.init) ?? Self.defaultStyle.theme
        cursor = defaults.string(forKey: Key.cursor).flatMap(AppIconCursor.init) ?? Self.defaultStyle.cursor
        weight = defaults.string(forKey: Key.weight).flatMap(AppIconWeight.init) ?? Self.defaultStyle.weight
        font = defaults.string(forKey: Key.font).flatMap(AppIconFont.init) ?? Self.defaultStyle.font
        systemIsDark = AppIconRenderer.systemIsDark
        // The System theme follows macOS, not Based's own appearance setting.
        observer = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.systemIsDark = AppIconRenderer.systemIsDark
                if self.theme == .system { self.apply() }
            }
        }
    }

    var style: AppIconStyle { AppIconStyle(design: design, theme: theme, cursor: cursor, weight: weight, font: font) }

    /// The icon to draw in Based's own views: the chosen one, or the app's own icon as it was drawn before
    /// there was a choice. Reads the observable choice, so a view that uses it updates when the choice changes.
    var currentImage: NSImage { image ?? NSApp?.applicationIconImage ?? Self.bundleIcon }

    /// The icon in the app bundle, which `NSApp.applicationIconImage` does not change.
    static let bundleIcon = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)

    private static var resources: URL { Bundle.main.resourceURL ?? Bundle.main.bundleURL }

    /// The chosen icon, or nil for the bundle's own (the standard choice, or a file missing from the bundle).
    private var image: NSImage? {
        let style = style
        if let cached, cached.style == style, cached.isDark == systemIsDark { return cached.image }
        let image = AppIconRenderer.image(style, isDark: systemIsDark, resources: Self.resources)
        cached = (style, systemIsDark, image)
        return image
    }

    /// The icon at `points`, for the preview in Settings; the bundle's own icon if nothing can be drawn.
    func preview(points: CGFloat) -> NSImage {
        AppIconRenderer.drawn(style, isDark: systemIsDark, points: points, resources: Self.resources) ?? Self.bundleIcon
    }

    /// Gives the Dock and the app switcher the chosen icon, or the bundle's own for the default.
    func apply() {
        guard let app = NSApp else { return }
        app.applicationIconImage = image
    }

    private func changed(_ key: String, _ value: String?) {
        if let value {
            UserDefaults.standard.set(value, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
        apply()
        // The Dock tile plug-in (BasedDockTile) shows the choice while Based is closed.
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("ac.based.appIconChanged"), object: nil, userInfo: nil, deliverImmediately: true
        )
        SettingsFile.shared.settingsDidChange()
    }
}
