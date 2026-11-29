import SwiftUI

/// Find and replace over the editor's top right corner, laid out like VS Code's: a toggle for the replace row, the
/// find field with case / whole word / regular expression toggles inside it, "n of m", previous / next and close.
/// Based's accent marks it (the bar on its left, active toggles) as it marks the current match in the text.
///
/// Keys: Return next, ⇧Return previous (⌃N / ⌃P too), Escape closes; ⌥⌘C / ⌥⌘W / ⌥⌘R toggle the options; in the
/// replace field Return replaces and ⌥⌘Return replaces all.
struct FindWidget: View {
    @Bindable var model: FindModel
    @FocusState private var focus: Field?

    private enum Field { case find, replace }

    private var settings: EditorSettings { .shared }
    private var accent: Color { Color(nsColor: settings.accentColor) }

    var body: some View {
        HStack(alignment: .top, spacing: 2) {
            Button {
                model.isReplaceVisible.toggle()
            } label: {
                Image(systemName: model.isReplaceVisible ? "chevron.down" : "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 18, height: 26)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Toggle Replace (⌥⌘F)")

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    field {
                        TextField("Find", text: $model.query)
                            .focused($focus, equals: .find)
                            .onSubmit { model.next() }
                            .onKeyPress(.return, phases: .down) { press in
                                guard press.modifiers.contains(.shift) else { return .ignored }
                                model.previous()
                                return .handled
                            }
                            .onLineMove(arrows: false) { $0 > 0 ? model.next() : model.previous() }
                            .onExitCommand { model.hide() }
                    } trailing: {
                        toggle("Aa", isOn: $model.matchesCase, help: "Match Case (⌥⌘C)")
                        toggle("ab", isOn: $model.wholeWord, help: "Match Whole Word (⌥⌘W)", underlined: true)
                        toggle(".*", isOn: $model.usesRegex, help: "Use Regular Expression (⌥⌘R)")
                    }
                    Text(model.summary)
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(model.hasNoResults || model.isInvalidPattern ? Color.red : .secondary)
                        .frame(minWidth: 68, alignment: .leading)
                        .padding(.leading, 4)
                    iconButton("arrow.up", help: "Previous Match (⇧⌘G)") { model.previous() }
                    iconButton("arrow.down", help: "Next Match (⌘G)") { model.next() }
                    iconButton("xmark", help: "Close (Escape)") { model.hide() }
                }
                if model.isReplaceVisible {
                    HStack(spacing: 4) {
                        field {
                            TextField("Replace", text: $model.replacement)
                                .focused($focus, equals: .replace)
                                .onSubmit { model.replaceCurrent() }
                                .onKeyPress(.return, phases: .down) { press in
                                    guard press.modifiers.intersection([.command, .option]) == [.command, .option] else {
                                        return .ignored
                                    }
                                    model.replaceAll()
                                    return .handled
                                }
                                // As in the find field: ⌃N/⌃P go through the matches, to choose the one to replace (#15).
                                .onLineMove(arrows: false) { $0 > 0 ? model.next() : model.previous() }
                                .onExitCommand { model.hide() }
                        } trailing: {
                            EmptyView()
                        }
                        iconButton("arrow.right.square", help: "Replace (Return)") { model.replaceCurrent() }
                        iconButton("arrow.right.square.fill", help: "Replace All (⌥⌘Return)") { model.replaceAll() }
                    }
                }
            }
        }
        .padding(.vertical, 5)
        .padding(.leading, 6)
        .padding(.trailing, 6)
        .background(panelColor, in: .rect(cornerRadius: 6, style: .continuous))
        .overlay(alignment: .leading) {
            // The accent bar on the left edge, as in VS Code.
            UnevenRoundedRectangle(topLeadingRadius: 6, bottomLeadingRadius: 6, style: .continuous)
                .fill(accent)
                .frame(width: 3)
        }
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.28), radius: 8, y: 2)
        .onAppear(perform: takeFocus)
        .onChange(of: model.focusRequest) { takeFocus() }
        .onChange(of: focus) { _, field in model.isFieldFocused = field != nil }
    }

    /// The panel takes the theme's window color, or the system's.
    private var panelColor: Color {
        Color(nsColor: settings.syntaxTheme.surface?.window ?? .windowBackgroundColor)
    }

    /// The editor's text view lets go first and the field focuses on the next pass, as for Quick Open.
    private func takeFocus() {
        model.textView?.window?.makeFirstResponder(nil)
        DispatchQueue.main.async { focus = model.focusesReplace ? .replace : .find }
    }

    private func field(@ViewBuilder _ content: () -> some View, @ViewBuilder trailing: () -> some View) -> some View {
        HStack(spacing: 2) {
            content()
                .textFieldStyle(.plain)
                .font(.system(size: 13))
            trailing()
        }
        .padding(.leading, 7)
        .padding(.trailing, 3)
        .frame(width: 260, height: 26)
        .background(Color.primary.opacity(0.07), in: .rect(cornerRadius: 4, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous)
            .strokeBorder(focusedBorder, lineWidth: 1))
    }

    private var focusedBorder: Color {
        focus == nil ? .primary.opacity(0.10) : accent
    }

    private func toggle(_ label: String, isOn: Binding<Bool>, help: String, underlined: Bool = false) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            Text(label)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .underline(underlined)
                .frame(width: 22, height: 20)
                .background(isOn.wrappedValue ? accent.opacity(0.25) : .clear, in: .rect(cornerRadius: 3))
                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(isOn.wrappedValue ? accent : .clear, lineWidth: 1))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(isOn.wrappedValue ? Color.primary : .secondary)
        .help(help)
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 24, height: 26)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(help)
    }
}
