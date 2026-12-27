import AppKit
import Observation

extension Notification.Name {
    static let editorFontSizeDidChange = Notification.Name("EditorFontSizeDidChange")
    static let editorWrapDidChange = Notification.Name("EditorWrapDidChange")
    /// Font, tab width, line numbers, the folding ribbon, indent guides or the minimap changed.
    static let editorSettingsDidChange = Notification.Name("EditorSettingsDidChange")
    static let syntaxThemeDidChange = Notification.Name("SyntaxThemeDidChange")
    static let changesLayoutDidChange = Notification.Name("ChangesLayoutDidChange")
    /// A window's reading theme, font, size or width changed (#124); the object is its `ReadingStyle`.
    static let readingStyleDidChange = Notification.Name("ReadingStyleDidChange")
}

/// App-wide editor preferences, saved in UserDefaults. Each value is stored only
/// while it differs from its default.
@Observable
final class EditorSettings {
    static let shared = EditorSettings()

    static let defaultFontSize: CGFloat = 13
    static let fontSizeRange: ClosedRange<CGFloat> = 9...36
    /// The text size of the sidebar list's small rows (`.subheadline`).
    static let defaultSidebarFontSize: CGFloat = 11
    static let sidebarFontSizeRange: ClosedRange<CGFloat> = 9...20
    static let tabWidths = [2, 4, 8]

    private enum Key {
        static let fontSize = "editorFontSize"
        static let fontFamily = "editorFontFamily"
        static let fontFace = "editorFontFace"
        static let sidebarFontSize = "sidebarFontSize"
        static let wrapsLines = "editorWrapsLines"
        static let tabWidth = "editorTabWidth"
        static let indentsWithTabs = "editorIndentsWithTabs"
        static let showsLineNumbers = "editorShowsLineNumbers"
        static let showsFoldingRibbon = "editorShowsFoldingRibbon"
        static let showsIndentGuides = "editorShowsIndentGuides"
        static let showsMinimap = "editorShowsMinimap"
        static let showsInvisibles = "editorShowsInvisibles"
        static let rulers = "editorRulers"
        static let showsScrollBars = "showsScrollBars"
        static let showsChangesSideBySide = "changesSideBySide"
        static let fetchesAutomatically = "gitFetchesAutomatically"
        static let showsLineBlame = "gitShowsLineBlame"
        static let formatsJustfilesOnSave = "formatsJustfilesOnSave"
        static let syntaxTheme = "syntaxTheme"
        static let accent = "accentColor"
        static let appearance = "appearance"
        static let windowBackground = "windowBackground"
        static let usesGlassEffect = "usesGlassEffect"
        static let restoresTabs = "restoresOpenTabs"
        static let reopensWindows = "reopensWindows"
        static let keepsUnsavedEdits = "keepsUnsavedEdits"
        static let pinsParentFolders = "fileTreePinsParentFolders"
        static let previewsFilesWithArrowKeys = "fileTreePreviewsFilesWithArrowKeys"
        static let readingTheme = "readingTheme"
        static let readingFont = "readingFont"
        static let readingSize = "readingSize"
        static let readingWidth = "readingWidth"
        static let markdownMode = "editorMarkdownViewMode"
        /// Up to 0.28, when the choice was only between text and preview.
        static let previewsMarkdown = "editorPreviewsMarkdown"
        static let stacksSideBySidePreview = "editorStacksSideBySidePreview"
        static let opensWikiLinksInCurrentTab = "opensWikiLinksInCurrentTab"
        static let opensWikiLinksAsText = "opensWikiLinksAsText"
    }

    /// Font size of the editor text; the line-number gutter scales with it.
    private(set) var fontSize: CGFloat

    /// A monospaced font family, or `nil` for the system's (SF Mono).
    var fontFamily: String? {
        didSet {
            guard fontFamily != oldValue else { return }
            store(fontFamily, Key.fontFamily, isDefault: fontFamily == nil)
            // A face belongs to one family.
            fontFace = nil
            NotificationCenter.default.post(name: .editorSettingsDidChange, object: self)
        }
    }

    /// One face of the family (its PostScript name, e.g. a Light or Medium weight of Iosevka Term), or `nil` for
    /// the family's regular face. For the system font, "system:<weight>" (see `fontFaces`).
    var fontFace: String? {
        didSet {
            guard fontFace != oldValue else { return }
            store(fontFace, Key.fontFace, isDefault: fontFace == nil)
            NotificationCenter.default.post(name: .editorSettingsDidChange, object: self)
        }
    }

    /// The upright faces of `family` (the system font's weights when `nil`), lightest first, for the Weight picker.
    static func fontFaces(of family: String?) -> [(id: String, name: String)] {
        guard let family else {
            return systemWeights.map { ("system:\($0.name)", $0.name) }
        }
        let members = NSFontManager.shared.availableMembers(ofFontFamily: family) ?? []
        return members.compactMap { member -> (id: String, name: String, weight: Int)? in
            guard member.count >= 4, let postScript = member[0] as? String, let style = member[1] as? String,
                  let weight = member[2] as? Int, let traits = member[3] as? UInt else { return nil }
            guard NSFontTraitMask(rawValue: traits).isDisjoint(with: .italicFontMask) else { return nil }
            return (postScript, style, weight)
        }
        // Fonts often give several light faces one weight (Iosevka: Thin, ExtraLight and Light are all 3).
        .sorted { ($0.weight, styleRank($0.name)) < ($1.weight, styleRank($1.name)) }
        .map { ($0.id, $0.name) }
    }

    private static func styleRank(_ style: String) -> Int {
        let order = ["thin", "hairline", "extralight", "ultralight", "light", "book", "regular", "medium",
                     "semibold", "demibold", "bold", "extrabold", "ultrabold", "heavy", "black"]
        return order.firstIndex(of: style.lowercased().replacingOccurrences(of: " ", with: "")) ?? order.count
    }

    private static let systemWeights: [(name: String, weight: NSFont.Weight)] = [
        ("Light", .light), ("Regular", .regular), ("Medium", .medium), ("Semibold", .semibold), ("Bold", .bold),
    ]

    /// Font size of the sidebar's file tree and search results, apart from the editor's.
    var sidebarFontSize: CGFloat {
        didSet {
            guard sidebarFontSize != oldValue else { return }
            store(Double(sidebarFontSize), Key.sidebarFontSize, isDefault: sidebarFontSize == Self.defaultSidebarFontSize)
        }
    }

    /// The width of a file icon beside sidebar text: 16pt at the default size,
    /// growing with the text so larger icons don't run into the names.
    var sidebarIconWidth: CGFloat {
        (sidebarFontSize * 16 / Self.defaultSidebarFontSize).rounded()
    }

    /// Long lines wrap to the editor's width; off, they scroll sideways.
    var wrapsLines: Bool {
        didSet {
            guard wrapsLines != oldValue else { return }
            store(wrapsLines, Key.wrapsLines, isDefault: wrapsLines)
            NotificationCenter.default.post(name: .editorWrapDidChange, object: self)
        }
    }

    /// Columns a tab character advances, and the indent step for new files.
    var tabWidth: Int {
        didSet {
            guard tabWidth != oldValue else { return }
            store(tabWidth, Key.tabWidth, isDefault: tabWidth == 4)
            NotificationCenter.default.post(name: .editorSettingsDidChange, object: self)
        }
    }

    /// How files with no indentation yet are indented; others keep their own style.
    var indentsWithTabs: Bool {
        didSet {
            guard indentsWithTabs != oldValue else { return }
            store(indentsWithTabs, Key.indentsWithTabs, isDefault: !indentsWithTabs)
            NotificationCenter.default.post(name: .editorSettingsDidChange, object: self)
        }
    }

    var showsLineNumbers: Bool {
        didSet {
            guard showsLineNumbers != oldValue else { return }
            store(showsLineNumbers, Key.showsLineNumbers, isDefault: showsLineNumbers)
            NotificationCenter.default.post(name: .editorSettingsDidChange, object: self)
        }
    }

    /// A strip beside the text that shows its blocks, and folds them when clicked.
    /// Off, nothing is folded.
    var showsFoldingRibbon: Bool {
        didSet {
            guard showsFoldingRibbon != oldValue else { return }
            store(showsFoldingRibbon, Key.showsFoldingRibbon, isDefault: showsFoldingRibbon)
            NotificationCenter.default.post(name: .editorSettingsDidChange, object: self)
        }
    }

    var showsIndentGuides: Bool {
        didSet {
            guard showsIndentGuides != oldValue else { return }
            store(showsIndentGuides, Key.showsIndentGuides, isDefault: showsIndentGuides)
            NotificationCenter.default.post(name: .editorSettingsDidChange, object: self)
        }
    }

    /// Columns where a thin vertical line marks the width of the text, as VS Code's
    /// `editor.rulers`: none, one (80) or several (80 and 120).
    var rulers: [Int] {
        didSet {
            guard rulers != oldValue else { return }
            store(rulers, Key.rulers, isDefault: rulers.isEmpty)
            NotificationCenter.default.post(name: .editorSettingsDidChange, object: self)
        }
    }

    /// Scroll bars on the editor, the sidebar's lists, the panels and the previews, shown as macOS's own
    /// setting says (System Settings › Appearance › Show scroll bars). Off: never drawn, as Silica had it;
    /// the trackpad and wheel scroll all the same.
    var showsScrollBars: Bool {
        didSet {
            guard showsScrollBars != oldValue else { return }
            store(showsScrollBars, Key.showsScrollBars, isDefault: showsScrollBars)
            NotificationCenter.default.post(name: .editorSettingsDidChange, object: self)
        }
    }

    /// The columns in "80, 120": whole numbers from 1 to 500, in order, each once.
    static func rulers(from text: String) -> [Int] {
        let columns = text.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }.filter { (1...500).contains($0) }
        return Array(Set(columns)).sorted()
    }

    /// An overview of the file down the editor's right edge.
    var showsMinimap: Bool {
        didSet {
            guard showsMinimap != oldValue else { return }
            store(showsMinimap, Key.showsMinimap, isDefault: !showsMinimap)
            NotificationCenter.default.post(name: .editorSettingsDidChange, object: self)
        }
    }

    /// Spaces, tabs and line ends drawn as faint marks (·, →, ¬).
    var showsInvisibles: Bool {
        didSet {
            guard showsInvisibles != oldValue else { return }
            store(showsInvisibles, Key.showsInvisibles, isDefault: !showsInvisibles)
            NotificationCenter.default.post(name: .editorSettingsDidChange, object: self)
        }
    }

    /// Saving a Justfile also formats it with `just --dump`, as vscode-just does with `just --fmt`.
    var formatsJustfilesOnSave: Bool {
        didSet {
            guard formatsJustfilesOnSave != oldValue else { return }
            store(formatsJustfilesOnSave, Key.formatsJustfilesOnSave, isDefault: formatsJustfilesOnSave)
        }
    }

    /// A file's changes with the old text on the left and the new on the right,
    /// instead of in one column with removed lines above added ones.
    var showsChangesSideBySide: Bool {
        didSet {
            guard showsChangesSideBySide != oldValue else { return }
            store(showsChangesSideBySide, Key.showsChangesSideBySide, isDefault: !showsChangesSideBySide)
            NotificationCenter.default.post(name: .changesLayoutDidChange, object: self)
        }
    }

    /// Asks a project's git remote for new commits every few minutes, so the
    /// count of commits to pull is current without pressing Fetch. Off unless
    /// it's turned on: it goes to the network unasked, and where each use of an
    /// SSH key is approved (1Password, Touch ID, a hardware key), it would ask
    /// for that every time.
    var fetchesAutomatically: Bool {
        didSet {
            guard fetchesAutomatically != oldValue else { return }
            store(fetchesAutomatically, Key.fetchesAutomatically, isDefault: !fetchesAutomatically)
        }
    }

    /// Shows in the status bar who last changed the line the cursor is on.
    var showsLineBlame: Bool {
        didSet {
            guard showsLineBlame != oldValue else { return }
            store(showsLineBlame, Key.showsLineBlame, isDefault: !showsLineBlame)
        }
    }


    /// Colors for highlighted code, in the editor and in Markdown previews.
    /// Based's accent: a preset's id, a custom "#RRGGBB", or `nil` for the system accent. Search, selections and
    /// controls use it, as a VS Code theme's accent does.
    var accent: String? {
        didSet {
            guard accent != oldValue else { return }
            store(accent, Key.accent, isDefault: accent == nil)
        }
    }

    /// The accent presets of the Material and Vira themes.
    static let accentPresets: [(id: String, name: String, hex: UInt32)] = [
        ("teal", "Teal", 0x80CBC4), ("vira", "Vira", 0xE8A87C), ("white", "White", 0xFFFFFF),
        ("tomato", "Tomato", 0xFF5A4E), ("orange", "Orange", 0xFF7A50), ("yellow", "Yellow", 0xFFD25C),
        ("acidLime", "Acid Lime", 0xC6FF00), ("lime", "Lime", 0x4ADE80), ("brightTeal", "Bright Teal", 0x64FFDA),
        ("cyan", "Cyan", 0x5CD9FF), ("blue", "Blue", 0x5B9CFF), ("indigo", "Indigo", 0x8C9EFF),
        ("purple", "Purple", 0xB45CFF), ("pink", "Pink", 0xFF6E9C),
    ]

    /// The accent to draw with.
    var accentColor: NSColor {
        guard let accent else { return .controlAccentColor }
        if let preset = Self.accentPresets.first(where: { $0.id == accent }) { return SyntaxTheme.rgb(preset.hex) }
        if accent.hasPrefix("#"), let hex = UInt32(accent.dropFirst(), radix: 16) { return SyntaxTheme.rgb(hex) }
        return .controlAccentColor
    }

    var syntaxTheme: SyntaxTheme {
        didSet {
            guard syntaxTheme != oldValue else { return }
            store(syntaxTheme.rawValue, Key.syntaxTheme, isDefault: syntaxTheme == .default)
            NotificationCenter.default.post(name: .syntaxThemeDidChange, object: self)
        }
    }

    enum Appearance: String, CaseIterable, Identifiable {
        case system, light, dark
        var id: Self { self }

        var title: String {
            switch self {
            case .system: "System"
            case .light: "Light"
            case .dark: "Dark"
            }
        }

        /// The one after it in the View › Appearance menu, wrapping around (⌥⌘T).
        var next: Self {
            let all = Self.allCases
            return all[(all.firstIndex(of: self)! + 1) % all.count]
        }
    }

    var appearance: Appearance {
        didSet {
            guard appearance != oldValue else { return }
            store(appearance.rawValue, Key.appearance, isDefault: appearance == .system)
            applyAppearance()
        }
    }

    enum WindowBackground: String, CaseIterable, Identifiable {
        case translucent, opaque
        var id: Self { self }

        /// What the window's `VisualEffectView` is filled with: a frosted blur of
        /// whatever is behind the window, or the solid window background.
        var material: NSVisualEffectView.Material {
            switch self {
            case .translucent: .menu
            case .opaque: .windowBackground
            }
        }

        /// How strongly a theme's own colors (Palenight's navy) cover the frost: fully when opaque, partly when
        /// translucent, so the desktop still shows through the window and, less, through the editor.
        var themeWindowOpacity: Double { self == .translucent ? 0.55 : 1 }
        var themeEditorOpacity: Double { self == .translucent ? 0.72 : 1 }
    }

    /// Whether project and welcome windows let the desktop show through.
    var windowBackground: WindowBackground {
        didSet {
            guard windowBackground != oldValue else { return }
            store(windowBackground.rawValue, Key.windowBackground, isDefault: windowBackground == .translucent)
        }
    }

    /// Cards, tabs and buttons sit on Liquid Glass; off, a border and a shadow
    /// set them apart instead.
    var usesGlassEffect: Bool {
        didSet {
            guard usesGlassEffect != oldValue else { return }
            store(usesGlassEffect, Key.usesGlassEffect, isDefault: usesGlassEffect)
        }
    }

    /// Reopen the project and reader windows that were open at quit, after an update or a restart too
    /// (see `OpenWindowsStore`).
    var reopensWindows: Bool {
        didSet {
            guard reopensWindows != oldValue else { return }
            store(reopensWindows, Key.reopensWindows, isDefault: reopensWindows)
        }
    }

    /// Hot exit (#97): keep a copy of unsaved edits and untitled tabs, so a crash or a quit loses none, and quitting
    /// does not ask about them (see `HotExit`).
    var keepsUnsavedEdits: Bool {
        didSet {
            guard keepsUnsavedEdits != oldValue else { return }
            store(keepsUnsavedEdits, Key.keepsUnsavedEdits, isDefault: keepsUnsavedEdits)
        }
    }

    /// Reopen a project's tabs where they were left.
    var restoresTabs: Bool {
        didSet {
            guard restoresTabs != oldValue else { return }
            store(restoresTabs, Key.restoresTabs, isDefault: restoresTabs)
        }
    }

    /// The file tree keeps the folders around its first visible row at the top
    /// while it scrolls.
    var pinsParentFolders: Bool {
        didSet {
            guard pinsParentFolders != oldValue else { return }
            store(pinsParentFolders, Key.pinsParentFolders, isDefault: pinsParentFolders)
        }
    }

    /// A file the keys reach in the file tree (↑ / ↓, ⌃N / ⌃P) shows in its pane's preview tab, which the next one
    /// takes over, and the keyboard stays in the tree. Off, the keys only select (#21).
    var previewsFilesWithArrowKeys: Bool {
        didSet {
            guard previewsFilesWithArrowKeys != oldValue else { return }
            store(previewsFilesWithArrowKeys, Key.previewsFilesWithArrowKeys, isDefault: !previewsFilesWithArrowKeys)
        }
    }

    // MARK: Reading (the Markdown preview, #124)

    /// What a new window's `ReadingStyle` starts from. Rounded, large and wide; the theme
    /// follows the window.
    static let defaultReadingTheme = ReadingTheme.auto
    static let defaultReadingFont = ReadingFont.rounded
    static let defaultReadingSize = ReadingSize.large
    static let defaultReadingWidth = ReadingWidth.wide

    var readingTheme: ReadingTheme {
        didSet { storeReading(readingTheme, oldValue, Key.readingTheme, Self.defaultReadingTheme) }
    }
    var readingFont: ReadingFont {
        didSet { storeReading(readingFont, oldValue, Key.readingFont, Self.defaultReadingFont) }
    }
    var readingSize: ReadingSize {
        didSet { storeReading(readingSize, oldValue, Key.readingSize, Self.defaultReadingSize) }
    }
    var readingWidth: ReadingWidth {
        didSet { storeReading(readingWidth, oldValue, Key.readingWidth, Self.defaultReadingWidth) }
    }

    /// The preview shown along with the text goes under it, not to its right.
    var stacksSideBySidePreview: Bool {
        didSet {
            guard stacksSideBySidePreview != oldValue else { return }
            store(stacksSideBySidePreview, Key.stacksSideBySidePreview, isDefault: !stacksSideBySidePreview)
        }
    }

    /// A wikilink clicked in a preview opens in place of the tab it's in, not beside it as other links do.
    var opensWikiLinksInCurrentTab: Bool {
        didSet {
            guard opensWikiLinksInCurrentTab != oldValue else { return }
            store(opensWikiLinksInCurrentTab, Key.opensWikiLinksInCurrentTab, isDefault: !opensWikiLinksInCurrentTab)
        }
    }

    /// A wikilink clicked in a preview opens as text, not shown as the file it's in.
    var opensWikiLinksAsText: Bool {
        didSet {
            guard opensWikiLinksAsText != oldValue else { return }
            store(opensWikiLinksAsText, Key.opensWikiLinksAsText, isDefault: !opensWikiLinksAsText)
        }
    }

    /// What a new window opens Markdown files as: their text, their preview or both.
    var markdownMode: PreviewMode {
        didSet {
            guard markdownMode != oldValue else { return }
            store(markdownMode.rawValue, Key.markdownMode, isDefault: markdownMode == .source)
            UserDefaults.standard.removeObject(forKey: Key.previewsMarkdown)
        }
    }

    /// Where a new window's `ReadingStyle` starts: View › Reading sets them, and settings.toml `[preview]`.
    var readingDefaults: ReadingChoices {
        get {
            ReadingChoices(theme: readingTheme, font: readingFont, size: readingSize, width: readingWidth,
                           markdownMode: markdownMode)
        }
        set {
            readingTheme = newValue.theme
            readingFont = newValue.font
            readingSize = newValue.size
            readingWidth = newValue.width
            markdownMode = newValue.markdownMode
        }
    }

    private func storeReading<T: ReadingChoice>(_ value: T, _ oldValue: T, _ key: String, _ defaultValue: T) {
        guard value != oldValue else { return }
        store(value.rawValue, key, isDefault: value == defaultValue)
    }

    var canIncreaseFontSize: Bool { fontSize < Self.fontSizeRange.upperBound }
    var canDecreaseFontSize: Bool { fontSize > Self.fontSizeRange.lowerBound }
    var isDefaultFontSize: Bool { fontSize == Self.defaultFontSize }

    private init() {
        let defaults = UserDefaults.standard
        let storedSize = defaults.double(forKey: Key.fontSize)
        fontSize = storedSize > 0 ? Self.clamped(CGFloat(storedSize)) : Self.defaultFontSize
        fontFamily = defaults.string(forKey: Key.fontFamily)
        fontFace = defaults.string(forKey: Key.fontFace)
        let storedSidebarSize = defaults.double(forKey: Key.sidebarFontSize)
        sidebarFontSize = storedSidebarSize > 0
            ? Self.clamped(CGFloat(storedSidebarSize), to: Self.sidebarFontSizeRange)
            : Self.defaultSidebarFontSize
        wrapsLines = defaults.object(forKey: Key.wrapsLines) as? Bool ?? true
        let storedTabWidth = defaults.integer(forKey: Key.tabWidth)
        tabWidth = Self.tabWidths.contains(storedTabWidth) ? storedTabWidth : 4
        indentsWithTabs = defaults.bool(forKey: Key.indentsWithTabs)
        showsLineNumbers = defaults.object(forKey: Key.showsLineNumbers) as? Bool ?? true
        showsFoldingRibbon = defaults.object(forKey: Key.showsFoldingRibbon) as? Bool ?? true
        showsIndentGuides = defaults.object(forKey: Key.showsIndentGuides) as? Bool ?? true
        showsMinimap = defaults.bool(forKey: Key.showsMinimap)
        showsInvisibles = defaults.bool(forKey: Key.showsInvisibles)
        rulers = (defaults.array(forKey: Key.rulers) as? [Int]) ?? []
        showsScrollBars = defaults.object(forKey: Key.showsScrollBars) as? Bool ?? true
        showsChangesSideBySide = defaults.bool(forKey: Key.showsChangesSideBySide)
        fetchesAutomatically = defaults.bool(forKey: Key.fetchesAutomatically)
        showsLineBlame = defaults.bool(forKey: Key.showsLineBlame)
        formatsJustfilesOnSave = defaults.object(forKey: Key.formatsJustfilesOnSave) as? Bool ?? true
        syntaxTheme = defaults.string(forKey: Key.syntaxTheme).flatMap(SyntaxTheme.init(rawValue:)) ?? .default
        accent = defaults.string(forKey: Key.accent)
        appearance = defaults.string(forKey: Key.appearance).flatMap(Appearance.init(rawValue:)) ?? .system
        windowBackground = defaults.string(forKey: Key.windowBackground)
            .flatMap(WindowBackground.init(rawValue:)) ?? .translucent
        usesGlassEffect = defaults.object(forKey: Key.usesGlassEffect) as? Bool ?? true
        restoresTabs = defaults.object(forKey: Key.restoresTabs) as? Bool ?? true
        reopensWindows = defaults.object(forKey: Key.reopensWindows) as? Bool ?? true
        keepsUnsavedEdits = defaults.object(forKey: Key.keepsUnsavedEdits) as? Bool ?? true
        pinsParentFolders = defaults.object(forKey: Key.pinsParentFolders) as? Bool ?? true
        previewsFilesWithArrowKeys = defaults.bool(forKey: Key.previewsFilesWithArrowKeys)
        readingTheme = defaults.string(forKey: Key.readingTheme).flatMap(ReadingTheme.init(rawValue:)) ?? Self.defaultReadingTheme
        readingFont = defaults.string(forKey: Key.readingFont).flatMap(ReadingFont.init(rawValue:)) ?? Self.defaultReadingFont
        readingSize = defaults.string(forKey: Key.readingSize).flatMap(ReadingSize.init(rawValue:)) ?? Self.defaultReadingSize
        readingWidth = defaults.string(forKey: Key.readingWidth).flatMap(ReadingWidth.init(rawValue:)) ?? Self.defaultReadingWidth
        markdownMode = defaults.string(forKey: Key.markdownMode).flatMap(PreviewMode.init(rawValue:))
            ?? (defaults.bool(forKey: Key.previewsMarkdown) ? .preview : .source)
        stacksSideBySidePreview = defaults.bool(forKey: Key.stacksSideBySidePreview)
        opensWikiLinksInCurrentTab = defaults.bool(forKey: Key.opensWikiLinksInCurrentTab)
        opensWikiLinksAsText = defaults.bool(forKey: Key.opensWikiLinksAsText)
    }

    private func store(_ value: Any?, _ key: String, isDefault: Bool) {
        defer { SettingsFile.shared.settingsDidChange() }
        if isDefault || value == nil {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set(value, forKey: key)
        }
    }

    // MARK: Font

    /// Zooms the HTML page that has the keyboard in `window`. False when it's something else that has it, which the
    /// font size is for.
    static func zoomPage(_ zoom: PageZoom, in window: NSWindow?) -> Bool {
        var view = window?.firstResponder as? NSView
        while let current = view {
            if let page = current as? PreviewWebView { return page.zoom(zoom) }
            view = current.superview
        }
        return false
    }

    func increaseFontSize() { setFontSize(fontSize + 1) }
    func decreaseFontSize() { setFontSize(fontSize - 1) }
    func resetFontSize() { setFontSize(Self.defaultFontSize) }

    func setFontSize(_ size: CGFloat) {
        let size = Self.clamped(size)
        guard size != fontSize else { return }
        fontSize = size
        store(Double(size), Key.fontSize, isDefault: size == Self.defaultFontSize)
        NotificationCenter.default.post(name: .editorFontSizeDidChange, object: self)
    }

    private static func clamped(_ size: CGFloat, to range: ClosedRange<CGFloat> = fontSizeRange) -> CGFloat {
        min(max(size.rounded(), range.lowerBound), range.upperBound)
    }

    /// The editor font at `size`: the chosen family, or the system monospaced font.
    func editorFont(ofSize size: CGFloat) -> NSFont {
        if let fontFace {
            if fontFamily == nil, fontFace.hasPrefix("system:"),
               let weight = Self.systemWeights.first(where: { "system:\($0.name)" == fontFace })?.weight {
                return .monospacedSystemFont(ofSize: size, weight: weight)
            }
            if let fontFamily, let font = NSFont(name: fontFace, size: size), font.familyName == fontFamily {
                return font
            }
        }
        if let fontFamily,
           let font = NSFontManager.shared.font(withFamily: fontFamily, traits: [], weight: 5, size: size) {
            return font
        }
        return .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    /// The line height of `font`, never less than its family's regular face: some faces declare a smaller line gap
    /// than the rest of their family (IosevkaTerm Nerd Font's Thin: 22 pt at 18 pt, every other face 26 pt), and
    /// the text should not tighten when only the weight changes.
    func editorLineHeight(for font: NSFont) -> CGFloat {
        let layout = NSLayoutManager()
        var height = layout.defaultLineHeight(for: font)
        if let family = font.familyName,
           let regular = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: font.pointSize) {
            height = max(height, layout.defaultLineHeight(for: regular))
        }
        return height
    }

    /// Installed fixed-pitch font families, for the font picker.
    static let monospacedFamilies: [String] = {
        let names = NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? []
        let families = Set(names.compactMap { NSFont(name: $0, size: 12)?.familyName })
            // Hidden system families start with a dot.
            .filter { !$0.hasPrefix(".") }
        return families.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }()

    // MARK: Appearance

    /// Light, dark, or following the system, for every window.
    func applyAppearance() {
        NSApp.appearance = switch appearance {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    // MARK: Keyboard

    private var keyMonitor: Any?
    private static let zoomIn = Keybind(key: "=", modifiers: .command)!

    /// Lets ⌘= (no Shift) zoom in too, the way most apps treat it, and Word Wrap's
    /// keybind (⌥Z by default) work while the editor has focus.
    ///
    /// The View menu's "Increase Font Size" item is bound to ⌘+, which on a US
    /// keyboard needs Shift; menus can't also match the unshifted key. ⌘= is left
    /// alone once a keybind uses it.
    func installKeyboardShortcuts() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let keybinds = KeybindSettings.shared
            guard let self, !keybinds.isRecorderWindow(event.window),
                  let pressed = Keybind(event: event) else { return event }
            if keybinds.isSameKeystroke(pressed, Self.zoomIn), !keybinds.isBound(pressed) {
                if !Self.zoomPage(.larger, in: event.window) { self.increaseFontSize() }
                return nil
            }
            // ⌥Z, as in VS Code. Also in the View menu, but an editor with focus would
            // otherwise type "Ω". The same goes for any ⌥ + letter keybind it's given.
            if keybinds.isKeybind(pressed, of: .toggleWordWrap), pressed.typesCharacter,
               event.window?.attachedSheet == nil, NSApp.modalWindow == nil,
               event.window?.firstResponder is EditorTextView {
                self.wrapsLines.toggle()
                return nil
            }
            return event
        }
    }
}

import SwiftUI

extension View {
    /// Scroll bars as Settings › Editor › Show scroll bars says.
    func editorScrollIndicators() -> some View {
        scrollIndicators(EditorSettings.shared.showsScrollBars ? .automatic : .never)
    }
}

extension EditorSettings {
    /// For HTML previews: the CSS that hides the scroll bars when Settings does.
    var scrollBarCSS: String {
        showsScrollBars ? "" : "::-webkit-scrollbar { display: none; }"
    }
}
