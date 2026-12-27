import SwiftUI

/// The icon's preview and its choices (design, theme, and the letter's cursor color, weight and font), in Settings › General.
struct AppIconSettingsSection: View {
    @Bindable private var choice = AppIconChoice.shared

    var body: some View {
        Section {
            Image(nsImage: choice.preview(points: 96))
                .resizable()
                .interpolation(.high)
                .frame(width: 96, height: 96)
                .frame(maxWidth: .infinity)
                .accessibilityLabel("App Icon preview")
                .settingsRow("general.appIcon", takesFocus: false)
            Picker("Design", selection: $choice.design) {
                ForEach(AppIconDesign.allCases) { Text($0.title).tag($0) }
            }
            .tabsPickerStyle()
            .settingsRow("general.appIcon.design")
            Picker("Theme", selection: $choice.theme) {
                ForEach(AppIconTheme.allCases) { Text($0.title).tag($0) }
            }
            .tabsPickerStyle()
            .settingsRow("general.appIcon.theme")
            LabeledContent("Cursor") {
                AppIconCursorSwatches(choice: choice)
            }
            .disabled(choice.design == .sheet)
            .settingsRow("general.appIcon.cursor", takesFocus: false)
            Picker("Weight", selection: $choice.weight) {
                ForEach(AppIconWeight.allCases) { Text(choice.font.weightTitle($0)).tag($0) }
            }
            .disabled(choice.design == .sheet)
            .tabsPickerStyle()
            .settingsRow("general.appIcon.weight")
            Picker("Font", selection: $choice.font) {
                ForEach(AppIconFont.allCases) { Text($0.title).tag($0) }
            }
            .disabled(choice.design == .sheet)
            .settingsRow("general.appIcon.font")
        } header: {
            Text("App Icon")
        } footer: {
            Text("Shows in the Dock, also after Based quits, and in the app switcher. Finder keeps the standard icon. Cursor, weight and font are the letter’s.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// The cursor colors as a row of swatches. One focus stop: ←/→ and ⌃B/⌃F move the choice.
private struct AppIconCursorSwatches: View {
    let choice: AppIconChoice
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 4) {
            ForEach(AppIconCursor.allCases) { cursor in
                let isSelected = choice.cursor == cursor
                Button { choice.cursor = cursor } label: {
                    Circle()
                        .fill(Color(red: Double((cursor.rgb >> 16) & 0xFF) / 255, green: Double((cursor.rgb >> 8) & 0xFF) / 255,
                                    blue: Double(cursor.rgb & 0xFF) / 255))
                        .frame(width: 20, height: 20)
                        .padding(2)
                        .overlay { Circle().strokeBorder(Color.primary, lineWidth: isSelected ? 2 : 0) }
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help(cursor.title)
                .accessibilityLabel(cursor.title)
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(4)
        .background(isFocused ? Color.accentColor.opacity(0.12) : .clear, in: .rect(cornerRadius: 8))
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .settingsFocus("general.appIcon.cursor", binding: $isFocused)
        .onKeyPress(phases: [.down, .repeat]) { press in handleKey(press) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Cursor")
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        let held = press.modifiers.intersection([.command, .option, .control, .shift])
        switch (press.key, held) {
        case (.leftArrow, []), (KeyEquivalent("b"), .control): move(-1)
        case (.rightArrow, []), (KeyEquivalent("f"), .control): move(1)
        default: return .ignored
        }
        return .handled
    }

    private func move(_ offset: Int) {
        let all = AppIconCursor.allCases
        guard let index = all.firstIndex(of: choice.cursor) else { return }
        choice.cursor = all[min(max(index + offset, 0), all.count - 1)]
    }
}
