import AppKit
import Observation

/// Every setting but Updates (Sparkle keeps those) in one file, `~/.config/based/settings.toml`: a `[section]` per
/// part of Based and a commented line per option. Settings writes it whenever a setting changes there (or by a key
/// such as ⌘+), and an edit to the file made elsewhere (in Based, another editor, a dotfiles tool) applies at once,
/// also when the file is a link into a dotfiles repo, whose target is watched and written (`SettingsDisk`). A write from
/// Settings never overwrites an edit on disk that Based hasn't read: the edit applies instead (#96). A key left out
/// means its default. Window sizes, recent projects and open tabs are state, not settings, and stay out
/// of it.
///
/// While the file doesn't read as TOML, the settings stay as they were, Settings › General names the problem, and
/// nothing overwrites the file until it reads again. A key that isn't a setting, or a value of the wrong kind, is
/// named there too, but the rest applies, and the next change made in Settings rewrites the file without it.
@Observable
final class SettingsFile {
    static let shared = SettingsFile()

    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: ".config/based/settings.toml", directoryHint: .notDirectory)

    /// Why the file couldn't be applied, for Settings; nil once it reads.
    private(set) var problem: String?

    @ObservationIgnored private var watcher: ProjectWatcher?
    /// The folder of the file `settings.toml` links to (a dotfiles repo's), watched too when it isn't
    /// `~/.config/based`: an edit to the real file there changes nothing in this folder (#96).
    @ObservationIgnored private var targetWatcher: ProjectWatcher?
    @ObservationIgnored private var targetFolder: URL?
    @ObservationIgnored private var isApplying = false
    @ObservationIgnored private var writeScheduled = false
    /// The file on disk doesn't read as TOML: writing would throw the user's edit away.
    @ObservationIgnored private var isUnreadable = false
    /// The text Based last read from the file or wrote to it: its own write isn't read back as an edit, and any other
    /// text on disk is an edit made elsewhere, which a write from Settings must not overwrite (#96).
    @ObservationIgnored private var known: Data?

    private init() {}

    /// At launch: applies the file, or writes it from the current settings when there is none yet.
    func start() {
        let folder = Self.url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: Self.url.path(percentEncoded: false)) {
            apply()
        } else if SettingsDisk.createsAtLaunch(Self.url) {
            write()
        }
        watcher = ProjectWatcher(url: folder) { [weak self] _ in self?.fileDidChange() } onGitChange: {}
        watchTarget()
    }

    private func fileDidChange() {
        // The link itself may have changed (relinked to another repo).
        watchTarget()
        apply()
    }

    /// Watches the folder of the file `settings.toml` links to, when that is another folder.
    private func watchTarget() {
        let own = Self.url.deletingLastPathComponent().path(percentEncoded: false)
        let folder = SettingsDisk.target(of: Self.url)?.deletingLastPathComponent()
        let wanted = folder?.path(percentEncoded: false) == own ? nil : folder
        guard wanted != targetFolder else { return }
        targetWatcher?.stop()
        targetWatcher = wanted.map { ProjectWatcher(url: $0) { [weak self] _ in self?.fileDidChange() } onGitChange: {} }
        targetFolder = wanted
    }

    /// A setting changed in Based: the file follows, once for a burst of changes.
    func settingsDidChange() {
        guard !isApplying, !writeScheduled else { return }
        writeScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self else { return }
            writeScheduled = false
            // A file that doesn't read is the user's to fix; writing would throw their edit away. One that reads,
            // with a key or value named in `problem`, is rewritten from the settings as they are (#87).
            if !isUnreadable { write() }
        }
    }

    /// Opens the file in Based.
    func open() {
        if !FileManager.default.fileExists(atPath: Self.url.path(percentEncoded: false)) { write() }
        ExternalOpener.shared.open([Self.url])
    }

    // MARK: Reading

    private func apply() {
        let data: Data
        do {
            // A file deleted holds no edit to keep: the next change writes it again.
            guard let text = try SettingsDisk.read(Self.url) else { isUnreadable = false; return }
            data = text
        } catch {
            saysUnreadable(error)
            return
        }
        guard data != known else { return }
        // Someone else's edit, now the text Based knows: a later return to what Based wrote before (an Undo, a value
        // edited back) differs from it, so it is an edit too, not Based's own write coming back (#87).
        known = data
        let document: [String: Any]
        do {
            document = try TOML.parse(String(decoding: data, as: UTF8.self))
        } catch {
            problem = "settings.toml doesn’t read: \(error)"
            isUnreadable = true
            return
        }
        isUnreadable = false
        // "editor.fontSize" for fontSize under [editor]; [keybinds.custom] stays one table.
        var values: [String: Any] = [:]
        var problems: [String] = []
        for (section, content) in document {
            guard let table = content as? [String: Any] else {
                problems.append("“\(section)” isn’t a [section]")
                continue
            }
            for (name, value) in table { values["\(section).\(name)"] = value }
        }
        Self.migrateLegacyIcon(&values)
        AppIconMigration.migrateDesign(&values)
        for key in values.keys.sorted() where Self.entries.first(where: { $0.key == key }) == nil {
            problems.append("“\(key)” isn’t a setting")
        }
        isApplying = true
        for entry in Self.entries {
            // Left out: the default, as for a setting never changed.
            let value = values[entry.key] ?? entry.defaultValue
            problems += entry.apply(value)
        }
        isApplying = false
        // Unknown keys and bad values are reported, but the rest applies and the file stays as written.
        problem = problems.isEmpty ? nil : problems.joined(separator: "; ") + "."
    }

    /// `window.icon` and `window.iconWeight`, which every settings.toml written before the icon had four settings
    /// holds, as `icon.theme`, `icon.cursor` and `icon.weight` (the file loses them when Settings next rewrites it).
    private static func migrateLegacyIcon(_ values: inout [String: Any]) {
        let design = values.removeValue(forKey: "window.icon")
        let weight = values.removeValue(forKey: "window.iconWeight")
        guard !values.keys.contains(where: { $0.hasPrefix("icon.") }) else { return }
        if let design = design as? String, let mapped = AppIconMigration.legacy(design: design) {
            values["icon.theme"] = mapped.theme.rawValue
            values["icon.cursor"] = mapped.cursor.rawValue
        }
        if let weight { values["icon.weight"] = weight }
    }

    private func saysUnreadable(_ error: Error) {
        problem = "settings.toml can’t be read, so changes in Settings aren’t saved: \(error.localizedDescription)"
        isUnreadable = true
        // Read again once it can be, also when it still holds what Based last saw.
        known = nil
    }

    private static func describe(_ value: Any) -> String {
        if value is NSNull { return "null" }
        if let string = value as? String { return "“\(string)”" }
        return "\(value)"
    }

    // MARK: Writing

    private func write() {
        let data = rendered()
        let disk: Data?
        do { disk = try SettingsDisk.read(Self.url) } catch {
            saysUnreadable(error)
            return
        }
        switch SettingsDisk.plan(new: data, disk: disk, known: known) {
        case .unchanged:
            known = disk
        case .reread:
            // An edit saved on disk since Based last read the file (by hand, or a dotfiles tool) wins: it applies, and
            // the file is not written. Settings says so when the settings it showed were not the file's.
            apply()
            if rendered() != data {
                problem = [problem, "settings.toml changed on disk before Settings saved, so the file’s settings apply:"
                    + " make your last change in Settings again if it’s gone."].compactMap { $0 }.joined(separator: " ")
            }
        case .write:
            do {
                try SettingsDisk.write(data, to: Self.url)
                known = data
                // Written from the settings themselves, so whatever `problem` named is no longer in the file.
                problem = nil
            } catch {
                problem = "settings.toml can’t be written: \(error.localizedDescription)"
            }
        }
    }

    /// The file as the settings are now.
    private func rendered() -> Data {
        var lines = ["# Based settings. Every option is here with its current value; delete a line for its default.",
                     "# Edits here apply at once. A change made in Settings rewrites this file, your comments included."]
        var section: String?
        var tables: [(key: String, help: String, table: [String: Any])] = []
        for entry in Self.entries {
            let group = String(entry.key.prefix { $0 != "." })
            let name = String(entry.key.dropFirst(group.count + 1))
            let value = entry.current()
            // A table of its own, after the rest.
            if let table = value as? [String: Any] {
                tables.append((entry.key, entry.help, table))
                continue
            }
            if group != section {
                lines.append("")
                lines.append("[\(group)]")
                section = group
            }
            lines.append("# \(entry.help)")
            // TOML has no null: an unset value is a commented line, which reads as the default.
            if let literal = TOML.literal(value) {
                lines.append("\(TOML.key(name)) = \(literal)")
            } else {
                lines.append("# \(TOML.key(name)) = \(entry.example)")
            }
        }
        for (key, help, table) in tables {
            lines.append("")
            lines += help.split(separator: "\n").map { "# \($0)" }
            lines.append("[\(key)]")
            for name in table.keys.sorted() {
                if let literal = TOML.literal(table[name]!) { lines.append("\(TOML.key(name)) = \(literal)") }
            }
        }
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    // MARK: Entries

    private struct Entry {
        let key: String
        let help: String
        let defaultValue: Any
        /// What to write, commented out, while the value is unset (TOML has no null).
        let example: String
        let current: () -> Any
        /// Sets what it can of the value, and names what it couldn't.
        let apply: (Any) -> [String]

        /// A setting that can take part of a value: one bad line of a table leaves the rest.
        init(key: String, help: String, defaultValue: Any, example: String = "\"\"", current: @escaping () -> Any,
             apply: @escaping (Any) -> [String]) {
            self.key = key
            self.help = help
            self.defaultValue = defaultValue
            self.example = example
            self.current = current
            self.apply = apply
        }

        /// A setting that takes the value whole or not at all: `apply` is false when it isn't one the setting takes.
        init(key: String, help: String, defaultValue: Any, example: String = "\"\"", current: @escaping () -> Any,
             apply: @escaping (Any) -> Bool) {
            self.init(key: key, help: help, defaultValue: defaultValue, example: example, current: current) { value in
                apply(value) ? [] : ["“\(key)”: \(SettingsFile.describe(value)) isn’t a valid value"]
            }
        }
    }

    private static var settings: EditorSettings { .shared }

    /// The value, or NSNull for TOML's missing one.
    private static func orNull(_ value: String?) -> Any {
        if let value { return value }
        return NSNull()
    }

    /// Whether this Mac has a font family of that name, monospaced or not.
    private static func isInstalled(_ family: String) -> Bool {
        NSFontManager.shared.availableMembers(ofFontFamily: family) != nil
    }

    /// 18 and 18.0 alike.
    private static func number(_ value: Any) -> Double? {
        (value as? Int).map(Double.init) ?? (value as? Double)
    }

    private static func bool(_ key: String, _ help: String, _ defaultValue: Bool, _ path: ReferenceWritableKeyPath<EditorSettings, Bool>) -> Entry {
        Entry(key: key, help: help, defaultValue: defaultValue, current: { settings[keyPath: path] }) { value in
            guard let value = value as? Bool else { return false }
            settings[keyPath: path] = value
            return true
        }
    }

    private static func choice<T: RawRepresentable & CaseIterable>(
        _ key: String, _ help: String, _ defaultValue: T, _ path: ReferenceWritableKeyPath<EditorSettings, T>
    ) -> Entry where T.RawValue == String {
        let options = T.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ", ")
        return Entry(key: key, help: "\(help) One of \(options).", defaultValue: defaultValue.rawValue,
                     current: { settings[keyPath: path].rawValue }) { value in
            guard let raw = value as? String, let choice = T(rawValue: raw) else { return false }
            settings[keyPath: path] = choice
            return true
        }
    }

    private static func windowStrength(
        _ key: String, _ help: String, _ defaultValue: WindowColorStrength, _ path: ReferenceWritableKeyPath<WindowColors, WindowColorStrength>
    ) -> Entry {
        let options = WindowColorStrength.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ", ")
        return Entry(key: key, help: "\(help): \(options).", defaultValue: defaultValue.rawValue,
                     current: { WindowColors.shared[keyPath: path].rawValue }) { value in
            guard let raw = value as? String, let strength = WindowColorStrength(rawValue: raw) else { return false }
            WindowColors.shared[keyPath: path] = strength
            return true
        }
    }

    private static func iconChoice<T: RawRepresentable & CaseIterable>(
        _ key: String, _ help: String, _ defaultValue: T, _ path: ReferenceWritableKeyPath<AppIconChoice, T>
    ) -> Entry where T.RawValue == String {
        let options = T.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ", ")
        return Entry(key: key, help: "\(help) One of \(options).", defaultValue: defaultValue.rawValue,
                     current: { AppIconChoice.shared[keyPath: path].rawValue }) { value in
            guard let raw = value as? String, let choice = T(rawValue: raw) else { return false }
            AppIconChoice.shared[keyPath: path] = choice
            return true
        }
    }

    private static func cursorChoice<T: RawRepresentable & CaseIterable>(
        _ key: String, _ help: String, _ defaultValue: T, _ path: ReferenceWritableKeyPath<CursorSettings, T>
    ) -> Entry where T.RawValue == String {
        let options = T.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ", ")
        return Entry(key: key, help: "\(help) One of \(options).", defaultValue: defaultValue.rawValue,
                     current: { CursorSettings.shared[keyPath: path].rawValue }) { value in
            guard let raw = value as? String, let choice = T(rawValue: raw) else { return false }
            CursorSettings.shared[keyPath: path] = choice
            return true
        }
    }

    private static let entries: [Entry] = [
        Entry(key: "editor.fontFamily", help: "A monospaced font family; left out for the system's (SF Mono).",
              defaultValue: NSNull(), example: "\"IosevkaTerm Nerd Font Mono\"", current: { orNull(settings.fontFamily) }) { value in
            if value is NSNull { settings.fontFamily = nil; return [] }
            guard let family = value as? String,
                  EditorSettings.monospacedFamilies.contains(family) || !isInstalled(family) else {
                return ["“editor.fontFamily”: \(describe(value)) isn’t a valid value"]
            }
            // A family this Mac lacks, from a file shared with another Mac, is kept: refused, the next rewrite would
            // take it from the other Mac too. The editor uses SF Mono meanwhile.
            settings.fontFamily = family
            return isInstalled(family) ? [] : ["“editor.fontFamily”: “\(family)” isn’t installed on this Mac, so the editor uses SF Mono"]
        },
        Entry(key: "editor.fontFace", help: "The family's face (weight) by PostScript name, e.g. \"IosevkaTermNFM-Thin\"; left out for its regular face. For SF Mono: \"system:Light\", \"system:Medium\"…",
              defaultValue: NSNull(), example: "\"IosevkaTermNFM-Light\"", current: { orNull(settings.fontFace) }) { value in
            if value is NSNull { settings.fontFace = nil; return true }
            // The face of a family this Mac lacks can't be checked, and is kept with the family.
            let familyIsMissing = settings.fontFamily.map { !isInstalled($0) } ?? false
            guard let face = value as? String,
                  familyIsMissing || EditorSettings.fontFaces(of: settings.fontFamily).contains(where: { $0.id == face }) else { return false }
            settings.fontFace = face
            return true
        },
        Entry(key: "editor.fontSize", help: "Points, 9 to 36.", defaultValue: Double(EditorSettings.defaultFontSize),
              current: { Double(settings.fontSize) }) { value in
            guard let size = SettingsFile.number(value), EditorSettings.fontSizeRange.contains(CGFloat(size)) else { return false }
            settings.setFontSize(CGFloat(size))
            return true
        },
        bool("editor.wordWrap", "Wrap long lines at the window's edge.", true, \.wrapsLines),
        Entry(key: "editor.tabSize", help: "Columns per indent: 2, 4 or 8.", defaultValue: 4, current: { settings.tabWidth }) { value in
            guard let width = value as? Int, EditorSettings.tabWidths.contains(width) else { return false }
            settings.tabWidth = width
            return true
        },
        bool("editor.insertTabs", "Indent new files with tabs instead of spaces.", false, \.indentsWithTabs),
        bool("editor.lineNumbers", "Line numbers in the gutter.", true, \.showsLineNumbers),
        bool("editor.foldingRibbon", "A strip beside the line numbers that shows the blocks and folds them; false opens every fold.", true, \.showsFoldingRibbon),
        bool("editor.indentGuides", "Indent guides.", true, \.showsIndentGuides),
        bool("editor.minimap", "An overview of the file down the right edge.", false, \.showsMinimap),
        bool("editor.invisibles", "Spaces, tabs and line ends as faint marks (·, →, ¬).", false, \.showsInvisibles),
        bool("editor.scrollBars", "Scroll bars, as macOS's own setting shows them; false for never.", true, \.showsScrollBars),
        Entry(key: "editor.rulers", help: "Columns marked by a vertical line: [] for none, [80], [80, 120]…",
              defaultValue: [Int](), current: { settings.rulers }) { value in
            guard let columns = value as? [Int], columns.allSatisfy({ (1...500).contains($0) }) else { return false }
            settings.rulers = Array(Set(columns)).sorted()
            return true
        },
        bool("editor.formatJustfilesOnSave", "Format justfiles with `just --fmt` when saving them.", true, \.formatsJustfilesOnSave),

        choice("theme.syntax", "Syntax colors.", SyntaxTheme.default, \.syntaxTheme),
        Entry(key: "theme.accent", help: "The accent: left out for the system's, a preset (\(EditorSettings.accentPresets.map(\.id).joined(separator: ", "))) or \"#RRGGBB\".",
              defaultValue: NSNull(), example: "\"teal\"", current: { orNull(settings.accent) }) { value in
            if value is NSNull { settings.accent = nil; return true }
            guard let accent = value as? String else { return false }
            let isHex = accent.count == 7 && accent.hasPrefix("#") && accent.dropFirst().allSatisfy(\.isHexDigit)
                && UInt32(accent.dropFirst(), radix: 16) != nil
            guard isHex || EditorSettings.accentPresets.contains(where: { $0.id == accent }) else { return false }
            settings.accent = accent
            return true
        },
        choice("theme.appearance", "Light or dark.", EditorSettings.Appearance.system, \.appearance),
        choice("theme.windowBackground", "The window behind the editor.", EditorSettings.WindowBackground.translucent, \.windowBackground),
        bool("theme.glass", "Liquid Glass on the editor and panels.", true, \.usesGlassEffect),

        choice("preview.theme", "A new window's Markdown preview page: auto follows the window.", EditorSettings.defaultReadingTheme, \.readingTheme),
        choice("preview.font", "A new window's Markdown preview font.", EditorSettings.defaultReadingFont, \.readingFont),
        choice("preview.size", "A new window's Markdown preview text size; ⌘+ and ⌘− scale it with the editor's.", EditorSettings.defaultReadingSize, \.readingSize),
        choice("preview.width", "A new window's Markdown preview text column.", EditorSettings.defaultReadingWidth, \.readingWidth),
        Entry(key: "preview.markdown", help: "What a new window opens Markdown as; each window then keeps its last choice. One of \(PreviewMode.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ", ")).",
              defaultValue: PreviewMode.source.rawValue, current: { settings.markdownMode.rawValue }) { value in
            guard let mode = PreviewMode(setting: value) else { return false }
            settings.markdownMode = mode
            return true
        },
        bool("preview.stacked", "Show text and preview one above the other instead of side by side.", false, \.stacksSideBySidePreview),
        bool("preview.wikilinksInCurrentTab", "Open a [[wikilink]] in place of the tab it is in instead of a new tab. A tab with unsaved edits is kept.", false, \.opensWikiLinksInCurrentTab),
        bool("preview.wikilinksAsText", "Open a [[wikilink]] as text instead of a preview.", false, \.opensWikiLinksAsText),

        Entry(key: "window.colorStyle", help: "How a window shows its color: \(WindowColorStyle.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ", ")).",
              defaultValue: WindowColors.defaultStyle.rawValue, current: { WindowColors.shared.style.rawValue }) { value in
            guard let raw = value as? String, let style = WindowColorStyle(rawValue: raw) else { return false }
            WindowColors.shared.style = style
            return true
        },
        Entry(key: "window.colorWidth", help: "Points, 1 to 6, for ring, top and focus.", defaultValue: WindowColors.defaultWidth,
              current: { WindowColors.shared.width }) { value in
            guard let width = value as? Int, WindowColors.widthRange.contains(width) else { return false }
            WindowColors.shared.width = width
            return true
        },
        windowStrength("window.statusStrength", "How much of its color the status bubble shows with the status style", WindowColors.defaultStatusStrength, \.statusStrength),
        windowStrength("window.tintStrength", "How strong the wash is with the tint style", WindowColors.defaultTintStrength, \.tintStrength),
        iconChoice("icon.design", "The app icon's design. The cursor, weight and font below are the letter's.", AppIconChoice.defaultStyle.design, \.design),
        iconChoice("icon.theme", "The icon the Dock and app switcher show: System follows macOS, not Based's own appearance.", AppIconChoice.defaultStyle.theme, \.theme),
        iconChoice("icon.cursor", "The icon's cursor color.", AppIconChoice.defaultStyle.cursor, \.cursor),
        iconChoice("icon.weight", "The icon letter's weight.", AppIconChoice.defaultStyle.weight, \.weight),
        iconChoice("icon.font", "The icon letter's font.", AppIconChoice.defaultStyle.font, \.font),
        Entry(key: "window.colors", help: "Each window's own color, by its folder (or file): \"~/dev/based\" = \"teal\", \"#1F9E98\" or \"\(WindowColors.automatic)\" (picked\nfrom the path). Colors: \(WindowColors.palette.map(\.id).joined(separator: ", ")). A window left out has no color.",
              defaultValue: [String: Any](), current: { WindowColors.shared.chosen as [String: Any] }) { value in
            guard let object = value as? [String: Any] else { return false }
            var choices: [String: String] = [:]
            for (key, color) in object {
                guard let color = color as? String else { return false }
                choices[key] = color
            }
            return WindowColors.shared.replaceChoices(choices)
        },

        cursorChoice("cursor.style", "The text cursor's shape, in the editor and the terminal; \"standard\" is a bar in the editor and a block in the terminal.", CursorSettings.defaultStyle, \.style),
        cursorChoice("cursor.blink", "How fast the cursor blinks.", CursorSettings.defaultBlink, \.blink),
        cursorChoice("cursor.trail", "What the cursor leaves behind when it moves, in the editor and the terminal.", CursorSettings.defaultTrail, \.trail),
        Entry(key: "cursor.color", help: "The cursor's color, in the editor and the terminal: \"theme\" (the text's color), \"accent\" or \"#RRGGBB\".",
              defaultValue: CursorSettings.defaultColor.rawValue, current: { CursorSettings.shared.color.rawValue }) { value in
            guard let raw = value as? String, let color = CursorColorChoice(rawValue: raw) else { return false }
            CursorSettings.shared.color = color
            return true
        },
        Entry(key: "cursor.forceInTerminal", help: "Draw the cursor style in the terminal even when a program asks for another shape.",
              defaultValue: false, current: { CursorSettings.shared.forcesStyleInTerminal }) { value in
            guard let value = value as? Bool else { return false }
            CursorSettings.shared.forcesStyleInTerminal = value
            return true
        },
        Entry(key: "sidebar.fontSize", help: "Points, 9 to 20.", defaultValue: Double(EditorSettings.defaultSidebarFontSize),
              current: { Double(settings.sidebarFontSize) }) { value in
            guard let size = SettingsFile.number(value), EditorSettings.sidebarFontSizeRange.contains(CGFloat(size)) else { return false }
            // Whole points, as Settings' stepper and a relaunch give it.
            settings.sidebarFontSize = CGFloat(size).rounded()
            return true
        },
        bool("sidebar.pinParentFolders", "Keep parent folders in view while scrolling the file tree.", true, \.pinsParentFolders),
        bool("sidebar.previewWithArrowKeys", "Show a file in a preview tab when the arrow keys reach it in the file tree.", false, \.previewsFilesWithArrowKeys),

        bool("projects.reopenWindows", "Reopen windows when Based starts again.", true, \.reopensWindows),
        bool("projects.restoreTabs", "Reopen a project's tabs where you left them.", true, \.restoresTabs),
        bool("projects.hotExit", "Keep unsaved edits and untitled tabs of project windows when Based quits or crashes, and bring them back at launch. Quitting does not ask about them. The copies stay on this Mac, outside Time Machine.", true, \.keepsUnsavedEdits),

        bool("git.changesSideBySide", "Show a file's changes side by side instead of inline.", false, \.showsChangesSideBySide),
        bool("git.autoFetch", "Fetch from a project's remote every few minutes.", false, \.fetchesAutomatically),
        bool("git.lineBlame", "Name who last changed the cursor's line in the status bar.", false, \.showsLineBlame),

        Entry(key: "keybinds.preset", help: "The keybind preset: \(KeybindSettings.shared.presets.map { "\"\($0.id)\"" }.joined(separator: ", ")).",
              defaultValue: KeybindFile.defaultFileId, current: { KeybindSettings.shared.activePresetId }) { value in
            guard let id = value as? String, KeybindSettings.shared.presets.contains(where: { $0.id == id }) else { return false }
            KeybindSettings.shared.applyFromFile(presetId: id)
            return true
        },
        Entry(key: "keybinds.custom", help: "Keys of your own on top of the preset, by command id (the ids are in Settings › Keybinds and in the\npresets): go_to_line = \"ctrl+cmd+l\". Modifiers: cmd, opt, ctrl, shift. Keys: a letter, digit or punctuation,\nspace, tab, esc, return, up, down, left, right, f1 to f12, home, end, pageup or pagedown.\nA line that can't apply is named in Settings › General; the rest apply.",
              defaultValue: [String: Any](), current: { KeybindSettings.shared.customKeybindStrings }) { value in
            guard let object = value as? [String: Any] else { return ["“keybinds.custom”: \(describe(value)) isn’t a table"] }
            var strings: [String: String] = [:]
            var problems: [String] = []
            for (id, keys) in object {
                if let keys = keys as? String {
                    strings[id] = keys
                } else {
                    problems.append("“keybinds.custom.\(id)”: \(describe(keys)) isn’t a keybind")
                }
            }
            for (id, why) in KeybindSettings.shared.applyFromFile(custom: strings) {
                problems.append("“keybinds.custom.\(id)”: \(why)")
            }
            return problems.sorted()
        },
    ]
}
