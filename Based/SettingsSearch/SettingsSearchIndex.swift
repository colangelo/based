import Foundation

/// What Settings search knows about: one entry per setting row, and one per pane. A new setting is one entry
/// here and `.settingsRow("<id>")` on its row. Every id here must be on a row in a pane and every row has an
/// entry (a harness compares the two lists).
///
/// Titles are the rows' visible titles. Synonyms are what a person might type instead.
enum SettingsSearchIndex {
    /// The entries for a fixed set of rows, in the panes' order.
    static let rows: [SettingsSearchEntry] = general + keybindOptions + fonts + editor

    static let paneSynonyms: [SettingsView.Pane: [String]] = [
        .general: ["preferences", "settings"],
        .keybinds: ["shortcuts", "keys", "hotkeys"],
        .fontsAndColors: ["theme", "typeface"],
        .about: ["version", "build"],
    ]

    // MARK: Keybinds

    /// Id prefixes of the three lists of commands in the Keybinds pane.
    static let configPrefix = "keybind.config."
    static let fixedPrefix = "keybind.fixed."
    static let systemPrefix = "keybind.system."

    static let keybindOptions: [SettingsSearchEntry] = [
        SettingsSearchEntry("keybinds.preset", "Preset", section: "Preset", pane: .keybinds, ["vs code", "xcode", "default", "layout"]),
        SettingsSearchEntry("keybinds.restoreDefaults", "Restore Defaults", section: "Configurable", pane: .keybinds, ["reset", "shortcuts"]),
    ]

    // MARK: General

    private static let general: [SettingsSearchEntry] = [
        SettingsSearchEntry("general.settingsFile", "Settings file", section: "Settings file", pane: .general, ["settings.toml", "toml", "config", "open"]),
        SettingsSearchEntry("general.reopensWindows", "Reopen windows when Based starts again", section: "Projects", pane: .general, ["restore", "relaunch", "startup", "session"]),
        SettingsSearchEntry("general.keepsUnsavedEdits", "Keep unsaved edits when Based quits", section: "Projects", pane: .general, ["hot exit", "backup", "crash", "restore", "unsaved", "recover"]),
        SettingsSearchEntry("general.restoresTabs", "Reopen a project’s tabs where you left them", section: "Projects", pane: .general, ["restore", "session", "resume"]),
        SettingsSearchEntry("general.pinsParentFolders", "Keep parent folders in view while scrolling the file tree", section: "Projects", pane: .general, ["sticky", "pin", "sidebar", "explorer"]),
        SettingsSearchEntry("general.previewsFilesWithArrowKeys", "Show files in a preview tab as the arrow keys reach them in the file tree", section: "Projects", pane: .general, ["preview", "tab", "italic", "arrow", "keys", "sidebar", "explorer", "navigate"]),
        SettingsSearchEntry("general.fetches", "Fetch from a project’s git remote every few minutes", section: "Projects", pane: .general, ["git", "remote", "pull", "ssh", "automatic"]),
        SettingsSearchEntry("general.appIcon", "App Icon", section: "App Icon", pane: .general, ["dock", "design", "logo", "app switcher", "preview"]),
        SettingsSearchEntry("general.appIcon.design", "Design", section: "App Icon", pane: .general, ["sheet", "page", "paper", "letter", "dock", "icon"]),
        SettingsSearchEntry("general.appIcon.theme", "Theme", section: "App Icon", pane: .general, ["light", "dark", "black", "system", "tile", "dock", "icon"]),
        SettingsSearchEntry("general.appIcon.cursor", "Cursor", section: "App Icon", pane: .general, ["color", "underscore", "yellow", "orange", "purple", "blue", "pink", "green", "red", "matrix", "dock", "icon"]),
        SettingsSearchEntry("general.appIcon.weight", "Weight", section: "App Icon", pane: .general, ["letter", "bold", "thin", "dock", "icon"]),
        SettingsSearchEntry("general.appIcon.font", "Font", section: "App Icon", pane: .general, ["letter", "typeface", "iosevka", "jetbrains", "geist", "monaspace", "xenon", "kode", "dock", "icon"]),
        SettingsSearchEntry("general.updates.check", "Check for updates automatically", section: "Updates", pane: .general, ["sparkle", "upgrade", "new version"]),
        SettingsSearchEntry("general.updates.install", "Download and install updates automatically", section: "Updates", pane: .general, ["sparkle", "upgrade", "new version"]),
        SettingsSearchEntry("general.updates.version", "Version", section: "Updates", pane: .general, ["check now", "build", "update"]),
    ]

    // MARK: Fonts & Colors

    private static let fonts: [SettingsSearchEntry] = [
        SettingsSearchEntry("fonts.appearance", "Appearance", section: "Appearance", pane: .fontsAndColors, ["dark", "light", "dark mode", "theme", "mode", "system"]),
        SettingsSearchEntry("fonts.background", "Background", section: "Appearance", pane: .fontsAndColors, ["translucent", "opaque", "transparent", "blur", "vibrancy"]),
        SettingsSearchEntry("fonts.glass", "Glass effect", section: "Appearance", pane: .fontsAndColors, ["liquid glass", "material", "translucent"]),
        SettingsSearchEntry("fonts.font", "Font", section: "Font", pane: .fontsAndColors, ["typeface", "family", "monospace", "mono"]),
        SettingsSearchEntry("fonts.weight", "Weight", section: "Font", pane: .fontsAndColors, ["bold", "face", "regular", "light"]),
        SettingsSearchEntry("fonts.size", "Size", section: "Font", pane: .fontsAndColors, ["text size", "font size", "zoom", "points", "pt"]),
        SettingsSearchEntry("fonts.sidebarSize", "Size", section: "Sidebar", pane: .fontsAndColors, ["text size", "font size", "file tree", "explorer", "points", "pt"]),
        SettingsSearchEntry("fonts.syntaxColors", "Syntax colors", section: "Colors", pane: .fontsAndColors, ["theme", "highlighting", "colours", "scheme"]),
        SettingsSearchEntry("fonts.accent", "Accent", section: "Colors", pane: .fontsAndColors, ["colour", "highlight", "tint"]),
        SettingsSearchEntry("fonts.customAccent", "Custom accent", section: "Colors", pane: .fontsAndColors, ["colour", "hex", "picker"]),
        SettingsSearchEntry("fonts.windowColor.window", "Window", section: "Window Color", pane: .fontsAndColors, ["project", "folder", "which window", "window color"]),
        SettingsSearchEntry("fonts.windowColor.color", "Window color", section: "Window Color", pane: .fontsAndColors, ["swatch", "colour", "hex", "random", "automatic", "none", "dot"]),
        SettingsSearchEntry("fonts.windowColor.style", "Style", section: "Window Color", pane: .fontsAndColors, ["border", "edge", "stripe", "tint", "ring", "status bar", "focus", "window color"]),
        SettingsSearchEntry("fonts.windowColor.width", "Width and strength", section: "Window Color", pane: .fontsAndColors, ["strength", "intensity", "opacity", "min", "med", "high", "max", "border", "thickness", "width", "px", "window color"]),
    ]

    // MARK: Editor

    private static let editor: [SettingsSearchEntry] = [
        SettingsSearchEntry("editor.lineNumbers", "Show line numbers", section: "Display", pane: .editor, ["gutter"]),
        SettingsSearchEntry("editor.foldingRibbon", "Show code folding ribbon", section: "Display", pane: .editor,
                            ["fold", "unfold", "collapse", "expand", "gutter"]),
        SettingsSearchEntry("editor.indentGuides", "Show indent guides", section: "Display", pane: .editor, ["whitespace", "vertical lines"]),
        SettingsSearchEntry("editor.rulers", "Rulers", section: "Display", pane: .editor, ["column", "80", "120", "margin", "line length"]),
        SettingsSearchEntry("editor.minimap", "Show minimap", section: "Display", pane: .editor, ["overview", "outline", "scroll map"]),
        SettingsSearchEntry("editor.invisibles", "Show invisible characters", section: "Display", pane: .editor, ["whitespace", "spaces", "tabs", "line ends", "hidden characters"]),
        SettingsSearchEntry("editor.scrollBars", "Show scroll bars", section: "Display", pane: .editor, ["scrollbar"]),
        SettingsSearchEntry("editor.wrapsLines", "Wrap long lines", section: "Display", pane: .editor, ["word wrap", "soft wrap", "line wrapping"]),
        SettingsSearchEntry("editor.stacksPreview", "Show text and preview", section: "Markdown", pane: .editor, ["side by side", "split", "stacked", "above", "below", "layout"]),
        SettingsSearchEntry("editor.wikilinksTab", "Open wikilinks in", section: "Markdown", pane: .editor, ["links", "notes", "new tab", "current tab", "brackets"]),
        SettingsSearchEntry("editor.wikilinksAsText", "Show linked notes as", section: "Markdown", pane: .editor, ["wikilinks", "links", "preview", "text", "source"]),
        SettingsSearchEntry("editor.cursor.style", "Style", section: "Cursor", pane: .editor, ["caret", "bar", "block", "underline", "shape"]),
        SettingsSearchEntry("editor.cursor.blink", "Blink", section: "Cursor", pane: .editor, ["caret", "flash"]),
        SettingsSearchEntry("editor.cursor.trail", "Trail", section: "Cursor", pane: .editor, ["caret", "glide", "comet", "animation", "smooth"]),
        SettingsSearchEntry("editor.cursor.color", "Color", section: "Cursor", pane: .editor, ["caret", "colour", "hex"]),
        SettingsSearchEntry("editor.cursor.terminal", "Use this style in the terminal even when a program asks for another", section: "Cursor", pane: .editor, ["caret", "force", "shell"]),
        SettingsSearchEntry("editor.tabWidth", "Tab width", section: "Indentation", pane: .editor, ["tab size", "indent size", "spaces"]),
        SettingsSearchEntry("editor.indentsWithTabs", "Indent new files with", section: "Indentation", pane: .editor, ["tab", "tabs", "spaces"]),
        SettingsSearchEntry("editor.formatsJustfiles", "Format Justfiles on save", section: "Formatting", pane: .editor, ["just", "autoformat", "format on save"]),
    ]
}
