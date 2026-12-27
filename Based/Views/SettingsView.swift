import SwiftUI

/// Settings (⌘,), laid out like System Settings: a NavigationSplitView with a sidebar
/// of panes and the chosen pane's grouped Form as its detail. About (also what
/// Based › About Based shows) is the last pane.
struct SettingsView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case general, keybinds, fontsAndColors, editor, about

        var id: String { rawValue }

        var title: String {
            switch self {
            case .general: "General"
            case .keybinds: "Keybinds"
            case .fontsAndColors: "Fonts & Colors"
            case .editor: "Editor"
            case .about: "About"
            }
        }

        var symbol: String {
            switch self {
            case .general: "gearshape.fill"
            case .keybinds: "keyboard"
            case .fontsAndColors: "textformat"
            case .editor: "text.cursor"
            case .about: "info"
            }
        }

        var tint: Color {
            switch self {
            case .general: .gray
            case .keybinds: .mint
            case .fontsAndColors: .blue
            case .editor: .orange
            case .about: .gray
            }
        }
    }

    @AppStorage(SettingsView.paneKey) private var pane: Pane = .general
    @FocusState private var sidebarFocus: SettingsSidebarFocus?
    static let paneKey = "settingsTab"

    // Search: the text, the result the keyboard has chosen, and what an opened result does in its pane.
    @State private var query = ""
    @State private var selectedResult: String?
    @State private var searchState = SettingsSearchState()

    /// Panes in the sidebar's sections.
    private static let sections: [[Pane]] = [[.general, .keybinds, .fontsAndColors, .editor], [.about]]

    private var results: [SettingsSearchEntry] {
        SettingsSearchMatcher.results(for: query, in: SettingsSearchIndex.all(keybinds: .shared))
    }

    private var isSearching: Bool {
        !query.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        // A fixed sidebar: always shown, one width, no toggle button.
        NavigationSplitView(columnVisibility: .constant(.all)) {
            VStack(spacing: 0) {
                SettingsSearchField(
                    text: $query, focus: $sidebarFocus,
                    onEscape: escape, onSubmit: { openSelectedResult() }, onMove: moveFromField
                )
                .padding(.horizontal, 10)
                .padding(.top, 6)
                .padding(.bottom, 8)
                if isSearching {
                    SettingsSearchResults(query: query, results: results, selected: selectedResult, open: open)
                } else {
                    paneList
                }
            }
            .onChange(of: query) { selectedResult = results.first?.id }
            .toolbar(removing: .sidebarToggle)
            // Last, or the column ignores the width and comes out narrower.
            .navigationSplitViewColumnWidth(min: 215, ideal: 215, max: 215)
        } detail: {
            ScrollViewReader { proxy in
                detail
                    .formStyle(.grouped)
                    .onChange(of: searchState.scroll) { _, request in
                        if let request { withAnimation { proxy.scrollTo(request.id, anchor: .center) } }
                    }
            }
        }
        .environment(searchState)
        .frame(minWidth: 620, idealWidth: 760, maxWidth: .infinity,
               minHeight: 460, idealHeight: 680, maxHeight: .infinity)
        // Escape: from a pane back to the pane list; there it clears the search, then closes Settings, as ⌘W does.
        .onExitCommand(perform: escape)
        .background { paneShortcuts }
    }

    private var paneList: some View {
        List(selection: $pane) {
            ForEach(Self.sections, id: \.self) { panes in
                Section {
                    ForEach(panes) { pane in
                        Label {
                            Text(pane.title)
                        } icon: {
                            SettingsIcon(pane: pane, size: 20)
                        }
                        .tag(pane)
                    }
                }
            }
        }
        // The window opens with the keyboard on the panes: ↑/↓ (or ⌃N/⌃P) pick one, Tab goes into it, ⌘1…
        // go straight to one (paneShortcuts), ⌘F searches (so does typing a letter here).
        .focused($sidebarFocus, equals: .list)
        .onAppear { DispatchQueue.main.async { if sidebarFocus == nil { sidebarFocus = .list } } }
        .onLineMove(arrows: false) { movePane($0) }
        .onKeyPress(phases: .down) { press in startSearch(with: press) }
    }

    private func movePane(_ offset: Int) {
        let panes = Self.sections.flatMap { $0 }
        guard let index = panes.firstIndex(of: pane) else { return }
        pane = panes[min(max(index + offset, 0), panes.count - 1)]
    }

    /// ↑/↓ and ⌃N/⌃P in the field: through the results, or through the panes while there is no text.
    private func moveFromField(_ offset: Int) {
        guard isSearching else { return movePane(offset) }
        let ids = results.map(\.id)
        guard !ids.isEmpty else { return }
        let index = selectedResult.flatMap(ids.firstIndex(of:))
        selectedResult = ids[min(max((index ?? (offset > 0 ? -1 : ids.count)) + offset, 0), ids.count - 1)]
    }

    /// A letter or digit typed with the pane list focused starts a search with it.
    private func startSearch(with press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.intersection([.command, .option, .control]).isEmpty,
              let character = press.characters.first, character.isLetter || character.isNumber else { return .ignored }
        sidebarFocus = .search
        // After the field has the keyboard, or it selects its text and the next letter replaces this one.
        DispatchQueue.main.async { query = press.characters }
        return .handled
    }

    /// From a pane, the keyboard goes back to the pane list first: closing Settings from inside a pane lost the
    /// way back (#15). From the sidebar: the search is cleared, then Settings closes.
    private func escape() {
        if sidebarFocus == nil {
            sidebarFocus = .list
        } else if query.isEmpty {
            NSApp.keyWindow?.performClose(nil)
        } else {
            query = ""
        }
    }

    private func openSelectedResult() {
        let found = results
        if let entry = found.first(where: { $0.id == selectedResult }) ?? found.first { open(entry) }
    }

    /// Return on a result: its pane, scrolled to the setting, which glows for a moment and gets the keyboard
    /// where its control can take it. A pane just opens, with the keyboard back on the pane list.
    private func open(_ entry: SettingsSearchEntry) {
        let changed = pane != entry.pane
        pane = entry.pane
        if entry.isPane {
            query = ""
            sidebarFocus = .list
            return
        }
        Task { @MainActor in
            // A new pane's rows are not there yet.
            if changed { try? await Task.sleep(for: .milliseconds(150)) }
            searchState.requestScroll(to: entry.id)
            try? await Task.sleep(for: .milliseconds(120))
            searchState.highlight(entry.id)
            searchState.requestFocus(entry.id)
        }
    }

    /// ⌘1, ⌘2… open the panes in the sidebar's order, from the top; ⌘F puts the keyboard in the search field.
    /// Shortcuts of this window's own, so they come before the menu's keys (Select Tab and Find act on the
    /// project windows); the keybind recorder sees keys first.
    private var paneShortcuts: some View {
        let panes = Self.sections.flatMap { $0 }
        return ZStack {
            ForEach(Array(panes.enumerated()), id: \.element) { index, pane in
                Button(pane.title) { self.pane = pane }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
            }
            Button("Search Settings") { sidebarFocus = .search }
                .keyboardShortcut("f", modifiers: .command)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var detail: some View {
        switch pane {
        case .general: GeneralSettingsPane()
        case .keybinds: KeybindSettingsPane()
        case .fontsAndColors: FontsAndColorsSettingsPane()
        case .editor: EditorSettingsPane()
        case .about: AboutSettingsView()
        }
    }
}

/// A pane's symbol in white on a tinted rounded square, as System Settings draws them.
struct SettingsIcon: View {
    let pane: SettingsView.Pane
    let size: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
            .fill(pane.tint.gradient)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: pane.symbol)
                    .font(.system(size: size * 0.55, weight: .semibold))
                    .foregroundStyle(.white)
            }
    }
}

/// The settings file, how projects open and show their files, the app icon, and updates.
private struct GeneralSettingsPane: View {
    @Bindable private var settings = EditorSettings.shared
    @ObservedObject private var updater = AppUpdater.shared

    var body: some View {
        Form {
            SettingsFileSection()

            Section("Projects") {
                Toggle("Reopen windows when Based starts again", isOn: $settings.reopensWindows)
                    .settingsRow("general.reopensWindows")
                Toggle("Reopen a project’s tabs where you left them", isOn: $settings.restoresTabs)
                    .settingsRow("general.restoresTabs")
                Toggle("Keep unsaved edits when Based quits", isOn: $settings.keepsUnsavedEdits)
                    .settingsRow("general.keepsUnsavedEdits")
                    .help("Unsaved edits and untitled tabs of project windows come back at the next launch, after a crash or a force quit too, and quitting does not ask about them. The copies stay on this Mac, outside Time Machine; closing a tab or a window still asks.")
                Toggle("Keep parent folders in view while scrolling the file tree", isOn: $settings.pinsParentFolders)
                    .settingsRow("general.pinsParentFolders")
                Toggle("Show files in a preview tab as the arrow keys reach them in the file tree", isOn: $settings.previewsFilesWithArrowKeys)
                    .settingsRow("general.previewsFilesWithArrowKeys")
                    .help("With ↑ / ↓ or ⌃P / ⌃N, each file opens in one tab with its name in italics, and the keyboard stays in the tree. Click or edit a file to keep its tab. When this is off, the keys only select, and ⌘O or ⌘↓ opens the file.")
                Toggle("Fetch from a project’s git remote every few minutes", isOn: $settings.fetchesAutomatically)
                    .settingsRow("general.fetches")
                    .help("Keeps the count of commits to pull current without pressing Fetch. If you approve each use of your SSH key, you’d be asked each time.")
            }

            AppIconSettingsSection()

            Section("Updates") {
                if updater.isAvailable {
                    Toggle("Check for updates automatically", isOn: $updater.automaticallyChecksForUpdates)
                        .settingsRow("general.updates.check")
                    if updater.allowsAutomaticUpdates {
                        Toggle("Download and install updates automatically", isOn: $updater.automaticallyDownloadsUpdates)
                            .disabled(!updater.automaticallyChecksForUpdates)
                            .settingsRow("general.updates.install")
                    } else {
                        Text("Updates install only after you confirm them.")
                            .foregroundStyle(.secondary)
                    }
                }
                LabeledContent("Version \(AppInfo.version) (\(AppInfo.build))") {
                    if updater.isAvailable {
                        Button("Check Now") { updater.checkForUpdates() }
                            .disabled(!updater.canCheckForUpdates)
                            .settingsFocus("general.updates.version")
                    } else {
                        Text("Updates off: \(updater.refusal ?? "")").foregroundStyle(.secondary)
                    }
                }
                .settingsRow("general.updates.version", takesFocus: false)
            }
        }
    }
}

/// Appearance, editor font and syntax colors with a live sample, the sidebar's font size, and window colors.
/// Changes apply to open windows at once.
private struct FontsAndColorsSettingsPane: View {
    @Bindable private var settings = EditorSettings.shared

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Appearance", selection: $settings.appearance) {
                    ForEach(EditorSettings.Appearance.allCases) { appearance in
                        Text(appearance.title).tag(appearance)
                    }
                }
                .tabsPickerStyle()
                .settingsRow("fonts.appearance")
                Picker("Background", selection: $settings.windowBackground) {
                    Text("Translucent").tag(EditorSettings.WindowBackground.translucent)
                    Text("Opaque").tag(EditorSettings.WindowBackground.opaque)
                }
                .tabsPickerStyle()
                .settingsRow("fonts.background")
                Toggle("Glass effect", isOn: $settings.usesGlassEffect)
                    .settingsRow("fonts.glass")
            }

            Section("Font") {
                Text(highlightedSample)
                    .font(Font(settings.editorFont(ofSize: settings.fontSize)))
                    .lineLimit(5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(nsColor: .textBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.primary.opacity(0.06)))
                    .padding(.vertical, 3)
                Picker("Font", selection: fontFamily) {
                    Text("SF Mono (System)").tag("")
                    Divider()
                    ForEach(EditorSettings.monospacedFamilies, id: \.self) { family in
                        Text(family).tag(family)
                    }
                    // Set in settings.toml on a Mac that has it.
                    if let family = settings.fontFamily, !EditorSettings.monospacedFamilies.contains(family) {
                        Text("\(family) (not installed)").tag(family)
                    }
                }
                .settingsRow("fonts.font")
                Picker("Weight", selection: fontFace) {
                    Text("Regular").tag("")
                    Divider()
                    ForEach(EditorSettings.fontFaces(of: settings.fontFamily), id: \.id) { face in
                        Text(face.name).tag(face.id)
                    }
                    if let face = settings.fontFace,
                       !EditorSettings.fontFaces(of: settings.fontFamily).contains(where: { $0.id == face }) {
                        Text("\(face) (not installed)").tag(face)
                    }
                }
                .settingsRow("fonts.weight")
                LabeledContent("Size") {
                    HStack(spacing: 8) {
                        Text("\(Int(settings.fontSize)) pt")
                            .monospacedDigit()
                        Stepper("Size", value: fontSize, in: EditorSettings.fontSizeRange, step: 1)
                            .labelsHidden()
                            .settingsFocus("fonts.size")
                    }
                }
                .settingsRow("fonts.size", takesFocus: false)
            }

            Section("Sidebar") {
                LabeledContent("Size") {
                    HStack(spacing: 8) {
                        Text("\(Int(settings.sidebarFontSize)) pt")
                            .monospacedDigit()
                        Stepper("Sidebar size", value: $settings.sidebarFontSize,
                                in: EditorSettings.sidebarFontSizeRange, step: 1)
                            .labelsHidden()
                            .settingsFocus("fonts.sidebarSize")
                    }
                }
                .settingsRow("fonts.sidebarSize", takesFocus: false)
            }

            Section("Colors") {
                Picker("Syntax colors", selection: $settings.syntaxTheme) {
                    ForEach(SyntaxTheme.allCases) { theme in
                        Text(theme.name).tag(theme)
                    }
                }
                .settingsRow("fonts.syntaxColors")
                Picker("Accent", selection: accent) {
                    Label { Text("System") } icon: { swatch(.controlAccentColor) }.tag("")
                    Divider()
                    ForEach(EditorSettings.accentPresets, id: \.id) { preset in
                        Label { Text(preset.name) } icon: { swatch(SyntaxTheme.rgb(preset.hex)) }.tag(preset.id)
                    }
                    Divider()
                    Label { Text("Custom") } icon: { Image(systemName: "paintbrush.pointed") }.tag("custom")
                }
                .settingsRow("fonts.accent")
                if settings.accent?.hasPrefix("#") == true {
                    ColorPicker("Custom accent", selection: customAccent, supportsOpacity: false)
                        .settingsRow("fonts.customAccent")
                }
            }

            WindowColorSettingsSection()
        }
    }

    private var sample: String {
        let indent = String(repeating: " ", count: settings.tabWidth)
        return "// Says hello.\nfunc greet(_ name: String) -> String {\n"
            + indent + "let count = 2\n"
            + indent + "return \"Hello, \\(name)!\"\n}"
    }

    /// The sample, colored by the chosen theme the way the editor colors Swift.
    private var highlightedSample: AttributedString {
        let text = sample
        var result = AttributedString(text)
        let theme = settings.syntaxTheme
        for token in SyntaxLanguage.swift.tokenizer.tokenize(text as NSString) {
            guard let range = Range(token.range, in: result) else { continue }
            result[range].foregroundColor = Color(nsColor: theme.color(for: token.kind))
        }
        return result
    }

    /// "" stands for the system font in the picker.
    private var fontFamily: Binding<String> {
        Binding(
            get: { settings.fontFamily ?? "" },
            set: { settings.fontFamily = $0.isEmpty ? nil : $0 }
        )
    }

    private func swatch(_ color: NSColor) -> some View {
        Image(nsImage: {
            let image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
                color.setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5)).fill()
                return true
            }
            return image
        }())
    }

    /// "" is the system accent; "custom" switches to a "#RRGGBB" the color picker then sets.
    private var accent: Binding<String> {
        Binding(
            get: { settings.accent.map { $0.hasPrefix("#") ? "custom" : $0 } ?? "" },
            set: { value in
                switch value {
                case "": settings.accent = nil
                case "custom": if settings.accent?.hasPrefix("#") != true { settings.accent = Self.hex(settings.accentColor) }
                default: settings.accent = value
                }
            }
        )
    }

    private var customAccent: Binding<Color> {
        Binding(
            get: { Color(nsColor: settings.accentColor) },
            set: { settings.accent = Self.hex(NSColor($0)) }
        )
    }

    private static func hex(_ color: NSColor) -> String {
        let rgb = color.usingColorSpace(.sRGB) ?? color
        let value = (Int((rgb.redComponent * 255).rounded()) << 16) | (Int((rgb.greenComponent * 255).rounded()) << 8)
            | Int((rgb.blueComponent * 255).rounded())
        return String(format: "#%06X", value)
    }

    /// "" stands for the family's regular face.
    private var fontFace: Binding<String> {
        Binding(
            get: { settings.fontFace ?? "" },
            set: { settings.fontFace = $0.isEmpty ? nil : $0 }
        )
    }

    private var fontSize: Binding<CGFloat> {
        Binding(
            get: { settings.fontSize },
            set: { settings.setFontSize($0) }
        )
    }
}

/// Where the settings live as text, and what's wrong with the file while it doesn't read.
private struct SettingsFileSection: View {
    private var file: SettingsFile { .shared }

    var body: some View {
        Section {
            LabeledContent("Settings file") {
                Button("Open in Based") { file.open() }
                    .settingsFocus("general.settingsFile")
            }
            .settingsRow("general.settingsFile", takesFocus: false)
            if let problem = file.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
            }
        } footer: {
            Text("Every setting but Updates is also in ~/.config/based/settings.toml: edit it there and it applies at once.")
                .foregroundStyle(.secondary)
        }
    }
}

/// Rulers as VS Code takes them: column numbers, "80" for one, "80, 120" for two, empty for none.
/// Applied on Return or when the field loses focus, so a half-typed number doesn't flash a line.
private struct RulersField: View {
    let settings: EditorSettings
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField("Rulers", text: $text, prompt: Text("e.g. 80, 120"))
            .focused($isFocused)
            .settingsFocus("editor.rulers", binding: $isFocused)
            .onChange(of: isFocused) { _, focused in if !focused { apply() } }
            .help("Columns where a vertical line marks the text width: one (80), several (80, 120), or none.")
            .onAppear { text = Self.format(settings.rulers) }
            .onSubmit(apply)
            .onDisappear(perform: apply)
            .onChange(of: settings.rulers) { _, rulers in text = Self.format(rulers) }
    }

    private func apply() {
        settings.rulers = EditorSettings.rulers(from: text)
        text = Self.format(settings.rulers)
    }

    private static func format(_ rulers: [Int]) -> String {
        rulers.map(String.init).joined(separator: ", ")
    }
}

/// What the editor shows beside the text, and indentation for new files.
private struct EditorSettingsPane: View {
    @Bindable private var settings = EditorSettings.shared

    var body: some View {
        Form {
            Section("Display") {
                Toggle("Show line numbers", isOn: $settings.showsLineNumbers)
                    .settingsRow("editor.lineNumbers")
                Toggle("Show code folding ribbon", isOn: $settings.showsFoldingRibbon)
                    .settingsRow("editor.foldingRibbon")
                Toggle("Show indent guides", isOn: $settings.showsIndentGuides)
                    .settingsRow("editor.indentGuides")
                RulersField(settings: settings)
                    .settingsRow("editor.rulers", takesFocus: false)
                Toggle("Show minimap", isOn: $settings.showsMinimap)
                    .settingsRow("editor.minimap")
                Toggle("Show invisible characters", isOn: $settings.showsInvisibles)
                    .settingsRow("editor.invisibles")
                Toggle("Show scroll bars", isOn: $settings.showsScrollBars)
                    .settingsRow("editor.scrollBars")
                    .help("As macOS shows them (System Settings › Appearance › Show scroll bars). Off: never, though the trackpad and wheel still scroll.")
                Toggle("Wrap long lines", isOn: $settings.wrapsLines)
                    .settingsRow("editor.wrapsLines")
            }

            Section("Markdown") {
                Picker("Show text and preview", selection: $settings.stacksSideBySidePreview) {
                    Text("Side by side").tag(false)
                    Text("One above the other").tag(true)
                }
                .settingsRow("editor.stacksPreview")
                Picker("Open wikilinks in", selection: $settings.opensWikiLinksInCurrentTab) {
                    Text("New tab").tag(false)
                    Text("Current tab").tag(true)
                }
                .settingsRow("editor.wikilinksTab")
                .help("Where a [[wikilink]] followed in a preview opens. A tab with unsaved edits is always kept.")
                Picker("Show linked notes as", selection: $settings.opensWikiLinksAsText) {
                    Text("Preview").tag(false)
                    Text("Text").tag(true)
                }
                .settingsRow("editor.wikilinksAsText")
            }

            CursorSettingsSection()

            Section {
                Picker("Tab width", selection: $settings.tabWidth) {
                    ForEach(EditorSettings.tabWidths, id: \.self) { width in
                        Text("\(width) spaces").tag(width)
                    }
                }
                .settingsRow("editor.tabWidth")
                Picker("Indent new files with", selection: $settings.indentsWithTabs) {
                    Text("Spaces").tag(false)
                    Text("Tabs").tag(true)
                }
                .settingsRow("editor.indentsWithTabs")
            } header: {
                Text("Indentation")
            } footer: {
                Text("Files that are already indented keep their own style.")
            }

            Section {
                Toggle("Format Justfiles on save", isOn: $settings.formatsJustfilesOnSave)
                    .settingsRow("editor.formatsJustfiles")
            } header: {
                Text("Formatting")
            } footer: {
                Text("Runs just --dump, so it needs just installed. A Justfile with an error is saved as it is.")
            }
        }
    }
}

extension View {
    /// The capsule tabs treatment macOS 27 gives a picker, or plain segments on macOS 26.
    @ViewBuilder
    func tabsPickerStyle() -> some View {
        if #available(macOS 27.0, *) {
            pickerStyle(.tabs)
                .buttonBorderShape(.capsule)
        } else {
            pickerStyle(.segmented)
        }
    }
}
