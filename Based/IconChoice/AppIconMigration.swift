import Foundation

/// Carries older icon choices over. Before the sheet (#140) the letter was the only design: an icon someone changed
/// stays the letter as they set it, and one nobody touched becomes the sheet.
///
/// Before the icon had four settings, the one `appIconDesign` (paper,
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

    /// The letter design's defaults while it was the only one.
    static let letterDefaults = (theme: AppIconTheme.light, cursor: AppIconCursor.orange, weight: AppIconWeight.light, font: AppIconFont.iosevka)

    /// The design and theme for choices stored without a design; nil or a name that is no choice counts as the default
    /// of then.
    static func design(theme: String?, cursor: String?, weight: String?, font: String?) -> (design: AppIconDesign, theme: AppIconTheme) {
        let theme = theme.flatMap(AppIconTheme.init) ?? letterDefaults.theme
        let untouched = theme == letterDefaults.theme
            && (cursor.flatMap(AppIconCursor.init) ?? letterDefaults.cursor) == letterDefaults.cursor
            && (weight.flatMap(AppIconWeight.init) ?? letterDefaults.weight) == letterDefaults.weight
            && (font.flatMap(AppIconFont.init) ?? letterDefaults.font) == letterDefaults.font
        return untouched ? (AppIconStyle.standard.design, AppIconStyle.standard.theme) : (.letter, theme)
    }

    /// Once: stores the design, and the theme, whose default changed with it. The design is stored from then on, the
    /// default too, so this never runs over a later choice.
    static func migrateDesign(_ defaults: UserDefaults, designKey: String, themeKey: String, cursorKey: String,
                              weightKey: String, fontKey: String) {
        guard defaults.object(forKey: designKey) == nil else { return }
        let found = design(theme: defaults.string(forKey: themeKey), cursor: defaults.string(forKey: cursorKey),
                           weight: defaults.string(forKey: weightKey), font: defaults.string(forKey: fontKey))
        defaults.set(found.design.rawValue, forKey: designKey)
        if found.theme == AppIconStyle.standard.theme {
            defaults.removeObject(forKey: themeKey)
        } else {
            defaults.set(found.theme.rawValue, forKey: themeKey)
        }
    }

    /// The same for settings.toml, whose icon keys have no `icon.design` when an older Based wrote them.
    static func migrateDesign(_ values: inout [String: Any]) {
        guard values["icon.design"] == nil, values.keys.contains(where: { $0.hasPrefix("icon.") }) else { return }
        let found = design(theme: values["icon.theme"] as? String, cursor: values["icon.cursor"] as? String,
                           weight: values["icon.weight"] as? String, font: values["icon.font"] as? String)
        values["icon.design"] = found.design.rawValue
        values["icon.theme"] = found.theme.rawValue
    }

    /// Once: moves a stored `appIconDesign` to `appIconTheme` and `appIconCursor` (nothing stored is the default,
    /// as for every icon key) and removes it. A choice already made in the new keys wins.
    static func migrate(_ defaults: UserDefaults, themeKey: String, cursorKey: String) {
        guard let design = defaults.string(forKey: legacyDesignKey) else { return }
        defaults.removeObject(forKey: legacyDesignKey)
        guard let mapped = legacy(design: design) else { return }
        if defaults.object(forKey: themeKey) == nil, mapped.theme != letterDefaults.theme {
            defaults.set(mapped.theme.rawValue, forKey: themeKey)
        }
        if defaults.object(forKey: cursorKey) == nil, mapped.cursor != letterDefaults.cursor {
            defaults.set(mapped.cursor.rawValue, forKey: cursorKey)
        }
    }
}
