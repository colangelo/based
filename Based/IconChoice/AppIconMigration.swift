import Foundation

/// Carries the choice made before the icon had four settings over to them: the one `appIconDesign` (paper,
/// black, graphite, orange, purple, classic) was a theme and a cursor color together. `appIconWeight` stays. Classic,
/// dropped since (ac, 2026-11-26), becomes the standard icon.
enum AppIconMigration {
    static let legacyDesignKey = "appIconDesign"

    /// The theme and cursor color a design stands for; nil for a name that was never a design.
    static func legacy(design: String) -> (theme: AppIconTheme, cursor: AppIconCursor)? {
        switch design {
        case "paper": (.light, .orange)
        case "black": (.black, .yellow)
        case "graphite": (.dark, .yellow)
        case "orange": (.dark, .orange)
        case "purple": (.dark, .purple)
        case "classic": (.light, .orange)
        default: nil
        }
    }

    /// Once: moves a stored `appIconDesign` to `appIconTheme` and `appIconCursor` (nothing stored is the default,
    /// as for every icon key) and removes it. A choice already made in the new keys wins.
    static func migrate(_ defaults: UserDefaults, themeKey: String, cursorKey: String) {
        guard let design = defaults.string(forKey: legacyDesignKey) else { return }
        defaults.removeObject(forKey: legacyDesignKey)
        guard let mapped = legacy(design: design) else { return }
        if defaults.object(forKey: themeKey) == nil, mapped.theme != AppIconStyle.standard.theme {
            defaults.set(mapped.theme.rawValue, forKey: themeKey)
        }
        if defaults.object(forKey: cursorKey) == nil, mapped.cursor != AppIconStyle.standard.cursor {
            defaults.set(mapped.cursor.rawValue, forKey: cursorKey)
        }
    }
}
