import AppKit
import SwiftUI

/// Settings › Editor › Cursor: a preview line, then the choices.
struct CursorSettingsSection: View {
    var body: some View {
        Section {
            CursorSettingsControls()
        } header: {
            Text("Cursor")
        } footer: {
            Text(CursorSettingsControls.caption)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// The section's rows, apart from the section so they can be laid out without a Form.
struct CursorSettingsControls: View {
    @Bindable private var settings = CursorSettings.shared

    static let caption = "Style, blink and color apply to the editor and the terminal; Standard is a bar in the editor and a block in the terminal. With every choice left as it is, the editor keeps the macOS text cursor. Comet also runs in the terminal and between panes."

    var body: some View {
        CursorPreview(settings: settings)
        Picker("Style", selection: $settings.style) {
            ForEach(CursorStyle.allCases) { Text($0.title).tag($0) }
        }
        .tabsPickerStyle()
        .settingsRow("editor.cursor.style")
        Picker("Blink", selection: $settings.blink) {
            ForEach(CursorBlink.allCases) { Text($0.title).tag($0) }
        }
        .tabsPickerStyle()
        .settingsRow("editor.cursor.blink")
        Picker("Trail", selection: $settings.trail) {
            ForEach(CursorTrail.allCases) { Text($0.title).tag($0) }
        }
        .tabsPickerStyle()
        .settingsRow("editor.cursor.trail")
        .help("What the cursor leaves behind when it moves: Glide slides it to the new place (editor only). Comet draws a glowing streak from the old place to the new one that fades tail first in about a fifth of a second, also in the terminal and when the keyboard jumps between panes. Off when macOS's Reduce Motion is on.")
        CursorColorRow(settings: settings)
        Toggle("Use this style in the terminal even when a program asks for another", isOn: $settings.forcesStyleInTerminal)
            .settingsRow("editor.cursor.terminal")
    }
}

/// When the preview's cursor is on, and how far a move has got.
enum CursorPreviewMotion {
    static let glideDuration: TimeInterval = 0.1
    static let cometDuration: TimeInterval = CometStreak.duration

    /// On for a half period, then off, from `lastActivity` (a move or a change of setting shows it at once).
    static func isOn(at now: Date, since lastActivity: Date, blink: CursorBlink) -> Bool {
        guard let half = blink.halfPeriod else { return true }
        let elapsed = max(0, now.timeIntervalSince(lastActivity))
        return Int(elapsed / half) % 2 == 0
    }

    /// 0 at the move, 1 once it is over, easing out.
    static func progress(at now: Date, since movedAt: Date, over duration: TimeInterval) -> Double {
        let t = min(max(now.timeIntervalSince(movedAt) / duration, 0), 1)
        return 1 - (1 - t) * (1 - t)
    }
}

/// A sample line in the editor font with the cursor as chosen. Click it, or use ←/→ (⌃B/⌃F, Home, End) with
/// the keyboard on it, to move the cursor and see the trail.
private struct CursorPreview: View {
    let settings: CursorSettings
    @FocusState private var isFocused: Bool
    @Environment(\.colorScheme) private var colorScheme
    @State private var column = 6
    @State private var previousColumn = 6
    @State private var movedAt = Date.distantPast
    @State private var activityAt = Date.now

    private static let sample = "let cursor = Based.cursor"
    private static let inset: CGFloat = 12

    private var font: NSFont {
        let settings = EditorSettings.shared
        return settings.editorFont(ofSize: settings.fontSize)
    }

    private var advance: CGFloat { max((" " as NSString).size(withAttributes: [.font: font]).width, 1) }
    private var lineHeight: CGFloat { ceil(font.ascender - font.descender + font.leading) }

    var body: some View {
        let advance = advance, lineHeight = lineHeight
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
            Canvas { context, size in
                draw(context: &context, size: size, now: timeline.date, advance: advance, lineHeight: lineHeight)
            }
        }
        .frame(height: lineHeight + 28)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.6), lineWidth: isFocused ? 2 : 0)
        }
        .contentShape(.rect)
        .onTapGesture(coordinateSpace: .local) { location in
            isFocused = true
            move(to: Int(((location.x - Self.inset) / advance).rounded()))
        }
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onKeyPress(phases: [.down, .repeat]) { press in handleKey(press) }
        .onChange(of: settings.style) { activityAt = .now }
        .onChange(of: settings.blink) { activityAt = .now }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Cursor preview")
        .accessibilityValue("Column \(column + 1) of \(Self.sample.count + 1)")
        .accessibilityAdjustableAction { direction in
            move(to: column + (direction == .increment ? 1 : -1))
        }
        .help("Click, or press ← and → here, to move the cursor.")
    }

    private func move(to new: Int) {
        let clamped = min(max(new, 0), Self.sample.count)
        guard clamped != column else { return }
        previousColumn = column
        column = clamped
        movedAt = .now
        activityAt = .now
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        let held = press.modifiers.intersection([.command, .option, .control, .shift])
        switch (press.key, held) {
        case (.leftArrow, []), (KeyEquivalent("b"), .control): move(to: column - 1)
        case (.rightArrow, []), (KeyEquivalent("f"), .control): move(to: column + 1)
        case (.home, []), (KeyEquivalent("a"), .control): move(to: 0)
        case (.end, []), (KeyEquivalent("e"), .control): move(to: Self.sample.count)
        default: return .ignored
        }
        return .handled
    }

    // MARK: Drawing

    private func rect(column: Int, size: CGSize, advance: CGFloat, lineHeight: CGFloat) -> CGRect {
        let line = CGRect(x: Self.inset + CGFloat(column) * advance, y: (size.height - lineHeight) / 2, width: 0, height: lineHeight)
        let caret = CursorGeometry.Caret(line: line, advance: advance)
        return CursorGeometry.frame(settings.style, caret: caret, scale: NSScreen.main?.backingScaleFactor ?? 2)
    }

    private func draw(context: inout GraphicsContext, size: CGSize, now: Date, advance: CGFloat, lineHeight: CGFloat) {
        let target = rect(column: column, size: size, advance: advance, lineHeight: lineHeight)
        let old = rect(column: previousColumn, size: size, advance: advance, lineHeight: lineHeight)
        let moves = settings.trail != .off && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        var shown = target
        if moves, settings.trail == .glide {
            let t = CGFloat(CursorPreviewMotion.progress(at: now, since: movedAt, over: CursorPreviewMotion.glideDuration))
            shown = CGRect(x: old.minX + (target.minX - old.minX) * t, y: old.minY + (target.minY - old.minY) * t,
                           width: old.width + (target.width - old.width) * t, height: old.height + (target.height - old.height) * t)
        }
        let color = settings.color == .theme ? Color.primary : Color(nsColor: settings.color(theme: .labelColor))
        // The sample, drawn here so a block's letter can go over the block.
        let sample = { (style: Color) in Text(Self.sample).font(Font(self.font)).foregroundStyle(style) }
        let origin = CGPoint(x: Self.inset, y: size.height / 2)
        context.draw(sample(.primary), at: origin, anchor: .leading)
        if moves, settings.trail == .comet {
            let elapsed = now.timeIntervalSince(movedAt)
            if elapsed < CometStreak.duration, let outline = CometStreak.outline(from: old, to: target) {
                var path = Path()
                path.addLines(outline)
                path.closeSubpath()
                // The same fade as the window's streak: each point's strength along the line, from tail to head.
                let tail = CGPoint(x: old.midX, y: old.midY), head = CGPoint(x: target.midX, y: target.midY)
                let stops = CometStreak.stops.map {
                    Gradient.Stop(color: color.opacity(Double(CometStreak.alpha($0, at: elapsed))), location: $0)
                }
                var layer = context
                layer.addFilter(.shadow(color: color.opacity(Double(CometStreak.glowOpacity)), radius: CometStreak.glowRadius))
                layer.fill(path, with: .linearGradient(Gradient(stops: stops), startPoint: tail, endPoint: head))
            }
        }
        guard CursorPreviewMotion.isOn(at: now, since: activityAt, blink: settings.blink) else { return }
        context.fill(Path(shown), with: .color(color))
        if settings.style == .block {
            // The letters under the block in reverse, as the editor draws them.
            var letters = context
            letters.clip(to: Path(shown))
            letters.draw(sample(Color(nsColor: letterColor)), at: origin, anchor: .leading)
        }
    }

    /// The color of the block's letter, as `EditorCursor.letterColor` picks it in the editor, here against the
    /// window's background.
    private var letterColor: NSColor {
        var color = NSColor.black
        NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            let text = NSColor.labelColor.usingColorSpace(.sRGB) ?? .labelColor
            let cursor = settings.color(theme: .labelColor).usingColorSpace(.sRGB) ?? text
            color = EditorCursor.letterColor(cursor: cursor, background: .windowBackgroundColor, text: text)
        }
        return color
    }
}

/// Text (the theme's text color), Accent (Based's accent, the same in every window) or a color of your own,
/// picked or typed as #RRGGBB.
private struct CursorColorRow: View {
    @Bindable var settings: CursorSettings

    private enum Kind: String, CaseIterable, Identifiable {
        case theme, accent, custom
        var id: Self { self }
        var title: String { self == .theme ? "Text" : rawValue.capitalized }
        var help: String {
            switch self {
            case .theme: "The color of the text, as the theme draws it"
            case .accent: "Based's accent color (Settings › Fonts & Colors › Accent), the same in every window"
            case .custom: "A color of your own"
            }
        }
    }

    private var kind: Binding<Kind> {
        Binding {
            switch settings.color {
            case .theme: .theme
            case .accent: .accent
            case .custom: .custom
            }
        } set: { kind in
            switch kind {
            case .theme: settings.color = .theme
            case .accent: settings.color = .accent
            case .custom:
                if case .custom = settings.color { return }
                // Start from the color the cursor has now.
                settings.color = .custom(hex: WindowColors.hex(of: settings.color(theme: .labelColor)))
            }
        }
    }

    private var picked: Binding<Color> {
        Binding {
            Color(nsColor: settings.color(theme: .labelColor))
        } set: { color in
            settings.color = .custom(hex: WindowColors.hex(of: NSColor(color)))
        }
    }

    var body: some View {
        Picker("Color", selection: kind) {
            ForEach(Kind.allCases) { Text($0.title).help($0.help).tag($0) }
        }
        .tabsPickerStyle()
        .settingsRow("editor.cursor.color")
        if case .custom(let hex) = settings.color {
            HStack {
                ColorPicker("Cursor color", selection: picked, supportsOpacity: false)
                Spacer()
                HexField(hex: hex) { settings.color = .custom(hex: $0) }
            }
        }
    }
}

/// A #RRGGBB field that applies on Return or when it loses focus, and puts back the last good value otherwise.
private struct HexField: View {
    let hex: String
    let commit: (String) -> Void
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField("#RRGGBB", text: $text)
            .labelsHidden()
            .font(.body.monospaced())
            .frame(width: 90)
            .focused($isFocused)
            .onAppear { text = hex }
            .onChange(of: hex) { text = hex }
            .onSubmit(apply)
            // Not when it disappears: choosing Text or Accent hides it, and applying then would choose Custom again.
            .onChange(of: isFocused) { _, focused in if !focused { apply() } }
    }

    private func apply() {
        // Only an edit: the field showing the color it was given changes nothing.
        guard text != hex else { return }
        var value = text.trimmingCharacters(in: .whitespaces)
        if !value.hasPrefix("#") { value = "#" + value }
        if case .custom(let hex)? = CursorColorChoice(rawValue: value) { commit(hex) } else { text = hex }
    }
}
