import SwiftUI

extension EnvironmentValues {
    /// The window's color while the status bar takes it (`WindowColorStyle.status`).
    @Entry var windowColorStatusBar: NSColor?
}

extension View {
    /// The window's color as the chosen style draws it, on the whole window. Also presents the color panel as a
    /// sheet when it is opened from the menu with no sidebar to anchor it.
    func windowColorDecoration(_ workspace: WorkspaceModel) -> some View {
        modifier(WindowColorDecoration(workspace: workspace))
    }

    /// The status bar's glass, or the window's color in its place with the Status Bar style, at the chosen
    /// strength. `contentOpacity` dims the text and icons only, never the surface.
    func statusBarSurface(contentOpacity: Double = 1) -> some View {
        modifier(StatusBarSurface(contentOpacity: contentOpacity))
    }
}

private struct WindowColorDecoration: ViewModifier {
    let workspace: WorkspaceModel
    @Environment(\.controlActiveState) private var activeState

    private var colors: WindowColors { .shared }
    private var key: String { WindowColors.key(for: workspace) }

    func body(content: Content) -> some View {
        // A window with no color draws nothing.
        let color = colors.color(for: key).map { Color(nsColor: $0) }
        let width = CGFloat(colors.width)
        content
            .background {
                if colors.style == .tint, let color {
                    color.opacity(colors.tintStrength.tintOpacity).ignoresSafeArea()
                }
            }
            .overlay {
                if let color {
                    decoration(color, width)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .environment(\.windowColorStatusBar, colors.style == .status ? colors.color(for: key) : nil)
            .sheet(isPresented: sheetBinding) {
                WindowColorPanel(key: key, inSheet: true)
            }
    }

    @ViewBuilder
    private func decoration(_ color: Color, _ width: CGFloat) -> some View {
        switch colors.style {
        case .ring:
            ring(color, width)
        case .focus:
            if activeState == .key {
                // The glow falls inward: the window clips what would fall outside it.
                ring(color, width).shadow(color: color.opacity(0.6), radius: 7)
            } else {
                ring(color.opacity(0.6), 1)
            }
        case .top:
            VStack(spacing: 0) {
                Rectangle().fill(color).frame(height: width + 1)
                Spacer(minLength: 0)
            }
        case .status, .tint, .off:
            EmptyView()
        }
    }

    /// Inset by half the line, so its outer edge is the window's edge, with the window's corners.
    private func ring(_ color: Color, _ width: CGFloat) -> some View {
        ConcentricRectangle()
            .stroke(color, lineWidth: width)
            .padding(width / 2)
    }

    /// Open from the menu while there is no sidebar header (hidden, or a single-file window).
    private var sheetBinding: Binding<Bool> {
        Binding {
            colors.panelKey == key && !workspace.isSidebarVisible
        } set: { isPresented in
            if !isPresented, colors.panelKey == key { colors.panelKey = nil }
        }
    }
}

private struct StatusBarSurface: ViewModifier {
    let contentOpacity: Double
    @Environment(\.windowColorStatusBar) private var nsColor

    func body(content: Content) -> some View {
        if let nsColor {
            let strength = WindowColors.shared.statusStrength
            let color = Color(nsColor: nsColor)
            let surface = color.opacity(strength.statusOpacity)
            // Black on a light color (yellow), white on a dark one, where the color is strong enough to be the
            // text's ground; weaker, the text keeps the label color the window's own background gives it.
            let text: Color = strength.statusContrastsText
                ? (WindowColors.wantsDarkText(on: nsColor) ? .black : .white) : .primary
            let label = content.foregroundStyle(text).opacity(contentOpacity)
            if EditorSettings.shared.usesGlassEffect {
                label.glassEffect(.regular.tint(surface), in: .capsule)
            } else {
                label.background(Capsule().fill(surface))
            }
        } else {
            content.foregroundStyle(.primary).opacity(contentOpacity).glassSurface(in: .capsule)
        }
    }
}

// MARK: - Sidebar header

/// A dot of the window's color in the sidebar's title bar row; opens the color panel.
struct WindowColorButton: View {
    let workspace: WorkspaceModel

    private var colors: WindowColors { .shared }
    private var key: String { WindowColors.key(for: workspace) }

    var body: some View {
        Button {
            colors.panelKey = colors.panelKey == key ? nil : key
        } label: {
            Group {
                if let color = colors.color(for: key).map({ Color(nsColor: $0) }) {
                    if colors.style == .off {
                        Circle().strokeBorder(color, lineWidth: 1.5)
                    } else {
                        Circle().fill(color)
                    }
                } else {
                    Circle().strokeBorder(.secondary, style: StrokeStyle(lineWidth: 1.2, dash: [2, 2]))
                }
            }
            .frame(width: 10, height: 10)
        }
        .buttonStyle(.titleBarIcon)
        .help("Window Color")
        .accessibilityLabel("Window Color")
        .popover(isPresented: popoverBinding, arrowEdge: .bottom) {
            WindowColorPanel(key: key, inSheet: false)
        }
    }

    private var popoverBinding: Binding<Bool> {
        Binding {
            colors.panelKey == key && workspace.isSidebarVisible
        } set: { isPresented in
            if !isPresented, colors.panelKey == key { colors.panelKey = nil }
        }
    }
}

// MARK: - The panel

/// The window's color, and the style and its width or strength that every window uses. Keyboard first: the swatches take focus
/// when it opens; ←/→ (⌃B/⌃F) pick a color, ↑/↓ (⌃P/⌃N) the style, +/− the width, R a random color,
/// A the automatic one, N none, # the hex field; Return or Escape closes it.
///
/// Built from the pieces Settings › Fonts & Colors shows too: `WindowColorChoice`, `WindowColorStyleRow` and
/// `WindowColorWidthRow`.
struct WindowColorPanel: View {
    let key: String
    let inSheet: Bool

    @Environment(\.dismiss) private var dismiss
    private var colors: WindowColors { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Window Color").font(.headline)
                Text(key).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }

            WindowColorChoice(key: key, takesFocusOnAppear: true, onReturn: close)

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("Every window").font(.caption).foregroundStyle(.secondary)
                WindowColorStyleRow()
                WindowColorWidthRow()
            }

            Text("←→ color · ↑↓ style · +− strength/width · R random · A auto · N none · # hex")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)

            if inSheet {
                HStack {
                    Spacer()
                    Button("Done") { close() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(16)
        .frame(width: 400)
    }

    private func close() {
        colors.panelKey = nil
        if inSheet { dismiss() }
    }
}

// MARK: - Pieces

/// One window's color: the swatches (none, automatic, the palette, a color of one's own) and the row with the
/// hex field, the system color picker, Random and No Color. The keys work while the swatches have the keyboard
/// (see `WindowColorPanel`); `onReturn` is what Return does there, nothing when it is nil.
struct WindowColorChoice: View {
    let key: String
    var takesFocusOnAppear = false
    var onReturn: (() -> Void)?
    /// In Settings: the search row whose result puts the keyboard on the swatches (#15).
    var settingsFocusID: String?
    @Environment(SettingsSearchState.self) private var search: SettingsSearchState?

    private enum Field: Hashable { case swatches, hex }

    @Bindable private var colors = WindowColors.shared
    @FocusState private var focus: Field?
    @State private var hexText = ""

    /// No color first, then the automatic one, then the palette.
    private var choices: [String?] { [nil, WindowColors.automatic] + WindowColors.palette.map(\.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            swatches
            hexRow
        }
        .onAppear {
            syncHex()
            if takesFocusOnAppear { focus = .swatches }
        }
        .onChange(of: colors.choice(for: key)) { syncHex() }
        .onChange(of: key) { syncHex() }
        .onChange(of: search?.focus) { _, request in
            guard let request, request.id == settingsFocusID else { return }
            focus = .swatches
        }
    }

    /// One line, centred, in the popover and in Settings' grouped Form alike: the field's label is hidden (a Form
    /// would set it above the field) and "#RRGGBB" is its prompt.
    private var hexRow: some View {
        HStack(alignment: .center, spacing: 8) {
            TextField("Hex color", text: $hexText, prompt: Text("#RRGGBB"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .font(.body.monospaced())
                .frame(width: 96)
                .focused($focus, equals: .hex)
                .onSubmit(applyHex)
                .onExitCommand { syncHex(); focus = .swatches }
                .help("An HTML color, e.g. #2F8FD8; Return applies it")
            ColorPicker("Color", selection: pickedColor, supportsOpacity: false)
                .labelsHidden()
                .frame(width: 44, height: 22)
                .help("Any color, from the system's color panel")
            Button {
                colors.randomize(key)
            } label: {
                Label("Random", systemImage: "dice")
            }
            .help("A random color (R)")
            Spacer(minLength: 0)
            Button("No Color") { colors.setChoice(nil, for: key) }
                .disabled(colors.choice(for: key) == nil)
                .help("Nothing drawn for this window (N)")
        }
    }

    private var swatches: some View {
        let selected = colors.choice(for: key)
        let automatic = WindowColors.automaticChoice(for: key)
        let automaticName = WindowColors.palette.first { $0.id == automatic }?.name ?? automatic
        return HStack(spacing: 4) {
            ForEach(Array(choices.enumerated()), id: \.offset) { _, choice in
                let isSelected = choice == selected
                Button {
                    colors.setChoice(choice, for: key)
                } label: {
                    ZStack {
                        switch choice {
                        case nil:
                            Image(systemName: "nosign").font(.system(size: 20, weight: .light)).foregroundStyle(.secondary)
                        case WindowColors.automatic:
                            let automaticColor = WindowColors.automaticColor(for: key)
                            Circle().fill(Color(nsColor: automaticColor))
                            Image(systemName: "wand.and.stars").font(.system(size: 9, weight: .bold))
                                .foregroundStyle(WindowColors.wantsDarkText(on: automaticColor) ? Color.black : .white)
                        case let id?:
                            Circle().fill(Color(nsColor: WindowColors.parse(id) ?? .gray))
                        }
                    }
                    .frame(width: 20, height: 20)
                    .padding(2)
                    .overlay {
                        Circle().strokeBorder(Color.primary, lineWidth: isSelected ? 2 : 0)
                    }
                }
                .buttonStyle(.plain)
                .help(swatchHelp(choice, automaticName: automaticName))
            }
            if let selected, WindowColors.isHex(selected) {
                // A color of one's own, shown after the palette while it is the choice.
                Circle().fill(Color(nsColor: WindowColors.parse(selected) ?? .gray))
                    .frame(width: 20, height: 20)
                    .padding(2)
                    .overlay { Circle().strokeBorder(Color.primary, lineWidth: 2) }
                    .help(selected)
            }
        }
        .padding(4)
        .background(focus == .swatches ? Color.accentColor.opacity(0.12) : .clear, in: .rect(cornerRadius: 8))
        .focusable()
        .focusEffectDisabled()
        .focused($focus, equals: .swatches)
        .onKeyPress(phases: [.down, .repeat]) { press in handleKey(press) }
    }

    private func swatchHelp(_ choice: String?, automaticName: String) -> String {
        switch choice {
        case nil: "No color (N)"
        case WindowColors.automatic: "Automatic: \(automaticName), picked from the project’s path (A)"
        case let id?: WindowColors.palette.first { $0.id == id }?.name ?? id
        }
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        let held = press.modifiers.intersection([.command, .option, .control, .shift])
        switch (press.key, held) {
        case (.leftArrow, []), (KeyEquivalent("b"), .control): moveColor(-1)
        case (.rightArrow, []), (KeyEquivalent("f"), .control): moveColor(1)
        case (.upArrow, []), (KeyEquivalent("p"), .control): moveStyle(-1)
        case (.downArrow, []), (KeyEquivalent("n"), .control): moveStyle(1)
        case (.return, []):
            guard let onReturn else { return .ignored }
            onReturn()
        default:
            guard held.subtracting(.shift).isEmpty else { return .ignored }
            switch press.characters.lowercased() {
            case "r": colors.randomize(key)
            case "a": colors.setChoice(WindowColors.automatic, for: key)
            case "n": colors.setChoice(nil, for: key)
            case "+", "=": step(1)
            case "-", "_": step(-1)
            case "#":
                hexText = "#"
                focus = .hex
            default: return .ignored
            }
        }
        return .handled
    }

    /// +/−: the strength for the styles that have one, else the width.
    private func step(_ offset: Int) {
        guard let strength = colors.strength else {
            colors.width += offset
            return
        }
        let all = WindowColorStrength.allCases
        let index = all.firstIndex(of: strength) ?? 0
        colors.strength = all[min(max(index + offset, 0), all.count - 1)]
    }

    private func moveColor(_ offset: Int) {
        let current = choices.firstIndex { $0 == colors.choice(for: key) }
        // A color of one's own sits after the palette.
        let start = current ?? choices.count
        let next = min(max(start + offset, 0), choices.count - 1)
        colors.setChoice(choices[next], for: key)
    }

    private func moveStyle(_ offset: Int) {
        let all = WindowColorStyle.allCases
        let index = all.firstIndex(of: colors.style) ?? 0
        colors.style = all[(index + offset + all.count) % all.count]
    }

    private func applyHex() {
        var text = hexText.trimmingCharacters(in: .whitespaces)
        if !text.hasPrefix("#") { text = "#" + text }
        // #RGB as CSS reads it.
        if text.count == 4 { text = "#" + text.dropFirst().map { "\($0)\($0)" }.joined() }
        if WindowColors.isHex(text) {
            colors.setChoice(text, for: key)
            focus = .swatches
        } else {
            NSSound.beep()
        }
    }

    private func syncHex() {
        hexText = colors.color(for: key).map { WindowColors.hex(of: $0) } ?? ""
    }

    private var pickedColor: Binding<Color> {
        Binding {
            Color(nsColor: colors.color(for: key) ?? .gray)
        } set: { color in
            colors.setChoice(WindowColors.hex(of: NSColor(color)), for: key)
        }
    }
}

/// The styles side by side, sharing the row's width: a segmented picker with six of them is wider than
/// the panel and would spill out of it.
struct WindowColorStyleRow: View {
    @Bindable private var colors = WindowColors.shared
    /// Keyboard first (#15): the row takes the keyboard like the swatches, ←/→ (⌃B/⌃F) choose.
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 2) {
            ForEach(WindowColorStyle.allCases) { style in
                let isSelected = colors.style == style
                Button {
                    colors.style = style
                } label: {
                    Text(style.shortTitle)
                        .font(.callout)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                        .background(isSelected ? Color.accentColor : Color.primary.opacity(0.06), in: .rect(cornerRadius: 6))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help(style.title)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(isFocused ? Color.accentColor.opacity(0.12) : .clear, in: .rect(cornerRadius: 8))
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .settingsFocus("fonts.windowColor.style", binding: $isFocused)
        .onKeyPress(phases: [.down, .repeat]) { press in
            let held = press.modifiers.intersection([.command, .option, .control, .shift])
            let all = WindowColorStyle.allCases
            guard let index = all.firstIndex(of: colors.style) else { return .ignored }
            switch (press.key, held) {
            case (.leftArrow, []), (KeyEquivalent("b"), .control): colors.style = all[max(index - 1, 0)]
            case (.rightArrow, []), (KeyEquivalent("f"), .control): colors.style = all[min(index + 1, all.count - 1)]
            default: return .ignored
            }
            return .handled
        }
    }
}

/// The style's one dial: Strength (Min to Max) for Status and Tint, Width in points for Ring, Top and Focus,
/// off for Off.
struct WindowColorWidthRow: View {
    @Bindable private var colors = WindowColors.shared
    @FocusState private var isFocused: Bool

    private var levels: [WindowColorStrength] { WindowColorStrength.allCases }

    var body: some View {
        HStack {
            if colors.style.usesStrength {
                Text("Strength")
                Slider(value: strengthValue, in: 0...Double(levels.count - 1), step: 1)
                    .focused($isFocused)
                // The four names, one under each step's end: the widest sets the column.
                ZStack(alignment: .trailing) {
                    ForEach(levels) { Text($0.title).hidden() }
                    Text(colors.strength?.title ?? "").monospacedDigit()
                }
                .frame(width: 40, alignment: .trailing)
            } else {
                Text("Width")
                Slider(value: widthValue, in: Double(WindowColors.widthRange.lowerBound)...Double(WindowColors.widthRange.upperBound), step: 1)
                    .focused($isFocused)
                Text("\(colors.width) px").monospacedDigit().frame(width: 40, alignment: .trailing)
            }
        }
        .disabled(!colors.style.usesWidth && !colors.style.usesStrength)
        .settingsFocus("fonts.windowColor.width", binding: $isFocused)
        .help(help)
    }

    private var help: String {
        let style = colors.style
        if style.usesStrength { return style == .status ? "How much of its color the status bar shows" : "How strong the wash of color is" }
        return style.usesWidth ? "How thick the line is" : "\(style.title) has nothing to size"
    }

    private var widthValue: Binding<Double> {
        Binding { Double(colors.width) } set: { colors.width = Int($0.rounded()) }
    }

    private var strengthValue: Binding<Double> {
        Binding {
            Double(levels.firstIndex { $0 == colors.strength } ?? 0)
        } set: {
            colors.strength = levels[min(max(Int($0.rounded()), 0), levels.count - 1)]
        }
    }
}

// MARK: - Settings

/// Settings › Fonts & Colors: a window's color, picked from a list of the open project windows (and the paths
/// that remember a color), and the style and its width or strength that every window uses. The same pieces as the sidebar's panel.
struct WindowColorSettingsSection: View {
    @Bindable private var colors = WindowColors.shared
    @ObservedObject private var keyWorkspace = KeyWorkspace.shared
    @State private var selected: String?

    /// The open project windows (the one in front first), then the other paths that remember a color. A scratch
    /// window has no folder to key a color by, so it is not listed.
    private var windows: [String] {
        var keys: [String] = []
        if let key = keyWorkspace.current.flatMap({ $0.isScratch ? nil : WindowColors.key(for: $0) }) { keys.append(key) }
        for workspace in ExternalOpener.shared.openProjectWorkspaces {
            let key = WindowColors.key(for: workspace)
            if !keys.contains(key) { keys.append(key) }
        }
        for key in colors.chosen.keys.sorted() where !keys.contains(key) { keys.append(key) }
        return keys
    }

    var body: some View {
        let windows = windows
        // A window that has closed and has no color falls out of the list: the first one stands in.
        let key = selected.flatMap { windows.contains($0) ? $0 : nil } ?? windows.first
        Section {
            if let key {
                Picker("Window", selection: Binding(get: { key }, set: { selected = $0 })) {
                    ForEach(windows, id: \.self) { Text($0).tag($0) }
                }
                .settingsRow("fonts.windowColor.window")
                WindowColorChoice(key: key, settingsFocusID: "fonts.windowColor.color")
                    .settingsRow("fonts.windowColor.color", takesFocus: false)
            } else {
                Text("Open a project to give its window a color.")
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Style, for every window")
                WindowColorStyleRow()
            }
            .settingsRow("fonts.windowColor.style", takesFocus: false)
            WindowColorWidthRow()
                .settingsRow("fonts.windowColor.width", takesFocus: false)
        } header: {
            Text("Window Color")
        } footer: {
            Text("Each window’s own color, and how every window shows it. Also: the dot beside Settings in the sidebar, or Window › Window Color…")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Menus

/// Window › Window Color…, Random Window Color, No Window Color and the styles. The command palette
/// lists them too, as it does every menu item.
struct WindowColorCommands: Commands {
    @ObservedObject private var keyWorkspace = KeyWorkspace.shared
    @Bindable private var colors = WindowColors.shared

    /// A scratch window has no folder to key a color by.
    private var key: String? { keyWorkspace.current.flatMap { $0.isScratch ? nil : WindowColors.key(for: $0) } }

    var body: some Commands {
        CommandGroup(before: .windowArrangement) {
            Button("Window Color…") { colors.panelKey = key }
                .disabled(key == nil)
            Button("Random Window Color") { if let key { colors.randomize(key) } }
                .disabled(key == nil)
            Button("No Window Color") { if let key { colors.setChoice(nil, for: key) } }
                .disabled(key.map { colors.choice(for: $0) == nil } ?? true)
            Picker("Window Color Style", selection: $colors.style) {
                ForEach(WindowColorStyle.allCases) { Text($0.title).tag($0) }
            }
            Divider()
        }
    }
}

// MARK: - Sidebar divider

/// With the Ring style, a 1 pt line of the window's color also runs down the sidebar's trailing edge, whatever the
/// ring's width (ac, 2026-12-08), so the sidebar and the editor each sit inside a frame of the window's color.
struct WindowColorSidebarDivider: View {
    let workspace: WorkspaceModel

    var body: some View {
        let colors = WindowColors.shared
        if colors.style == .ring, let color = colors.color(for: WindowColors.key(for: workspace)) {
            Rectangle()
                .fill(Color(nsColor: color))
                .frame(width: 1)
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}
