import AppKit
import Observation

// Cursor: the text cursor's shape, blink and trail, for the editor and the terminal. The feature lives in
// this folder; the rest of Based touches it in a few one-line hooks (`TextController`'s `EditorCursor`, the
// text view's focus and layout callbacks, `TerminalView`'s drawing and blink, `CursorSettingsSection` in
// Settings and the `cursor.*` keys in `SettingsFile`), which keeps porting upstream Silica simple.

enum CursorStyle: String, CaseIterable, Identifiable {
    /// What each had before there was a choice: a bar in the editor, a block in the terminal.
    case standard
    case bar, block, underline
    var id: Self { self }
    var title: String { rawValue.capitalized }
}

enum CursorBlink: String, CaseIterable, Identifiable {
    case off, slow, normal, fast
    var id: Self { self }
    var title: String { rawValue.capitalized }

    /// Seconds the cursor stays on, and then off; nil for a cursor that doesn't blink. Normal is the
    /// terminal's old pace, close to macOS's own insertion point (0.56 on, 0.28 off).
    var halfPeriod: TimeInterval? {
        switch self {
        case .off: nil
        case .slow: 0.9
        case .normal: 0.6
        case .fast: 0.3
        }
    }
}

enum CursorTrail: String, CaseIterable, Identifiable {
    /// The cursor jumps.
    case off
    /// The cursor slides to its new place.
    case glide
    /// The cursor jumps and a streak fades behind it.
    case comet
    var id: Self { self }
    var title: String { rawValue.capitalized }
}

/// The cursor's color: the theme's text color, Based's accent, or one of your own.
enum CursorColorChoice: Equatable {
    case theme, accent
    case custom(hex: String)

    /// The value in settings.toml: "theme", "accent" or "#RRGGBB".
    init?(rawValue: String) {
        switch rawValue {
        case "theme": self = .theme
        case "accent": self = .accent
        default:
            guard rawValue.count == 7, rawValue.hasPrefix("#"), rawValue.dropFirst().allSatisfy(\.isHexDigit),
                  UInt32(rawValue.dropFirst(), radix: 16) != nil else { return nil }
            self = .custom(hex: rawValue.uppercased())
        }
    }

    var rawValue: String {
        switch self {
        case .theme: "theme"
        case .accent: "accent"
        case .custom(let hex): hex
        }
    }

    /// The color to draw with, given the theme's text color.
    func resolved(theme: NSColor) -> NSColor {
        switch self {
        case .theme: theme
        case .accent: EditorSettings.shared.accentColor
        case .custom(let hex): UInt32(hex.dropFirst(), radix: 16).map(SyntaxTheme.rgb) ?? theme
        }
    }
}

extension Notification.Name {
    static let cursorSettingsDidChange = Notification.Name("CursorSettingsDidChange")
}

@Observable
final class CursorSettings {
    static let shared = CursorSettings()

    static let defaultStyle = CursorStyle.standard
    static let defaultBlink = CursorBlink.normal
    static let defaultTrail = CursorTrail.off
    static let defaultColor = CursorColorChoice.theme

    private enum Key {
        static let style = "cursorStyle"
        static let blink = "cursorBlink"
        static let trail = "cursorTrail"
        static let force = "cursorForceInTerminal"
        static let color = "cursorColor"
    }

    var style: CursorStyle {
        didSet { if style != oldValue { store(style == Self.defaultStyle ? nil : style.rawValue, Key.style) } }
    }
    var blink: CursorBlink {
        didSet { if blink != oldValue { store(blink == Self.defaultBlink ? nil : blink.rawValue, Key.blink) } }
    }
    /// Editor and terminal (Comet crosses panes and the terminal card).
    var trail: CursorTrail {
        didSet { if trail != oldValue { store(trail == Self.defaultTrail ? nil : trail.rawValue, Key.trail) } }
    }
    /// Draw `style` in the terminal even when a program asks for another shape.
    var forcesStyleInTerminal: Bool {
        didSet { if forcesStyleInTerminal != oldValue { store(forcesStyleInTerminal ? true : nil, Key.force) } }
    }

    /// Editor and terminal. A color alone keeps macOS's own insertion point in the editor, colored.
    var color: CursorColorChoice {
        didSet { if color != oldValue { store(color == Self.defaultColor ? nil : color.rawValue, Key.color) } }
    }

    /// The color to draw the cursor with, given the theme's text color.
    func color(theme: NSColor) -> NSColor { color.resolved(theme: theme) }

    /// Every choice is the default: the editor keeps macOS's own insertion point, untouched.
    var usesSystemCursor: Bool {
        style == Self.defaultStyle && blink == Self.defaultBlink && trail == Self.defaultTrail
    }

    /// Where the choices live: the app's own defaults, or the one a harness passes (#87).
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        style = defaults.string(forKey: Key.style).flatMap(CursorStyle.init) ?? Self.defaultStyle
        blink = defaults.string(forKey: Key.blink).flatMap(CursorBlink.init) ?? Self.defaultBlink
        trail = defaults.string(forKey: Key.trail).flatMap(CursorTrail.init) ?? Self.defaultTrail
        forcesStyleInTerminal = defaults.bool(forKey: Key.force)
        color = defaults.string(forKey: Key.color).flatMap { CursorColorChoice(rawValue: $0) } ?? Self.defaultColor
    }

    private func store(_ value: Any?, _ key: String) {
        if let value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
        NotificationCenter.default.post(name: .cursorSettingsDidChange, object: nil)
        SettingsFile.shared.settingsDidChange()
    }
}

// MARK: Terminal

/// The shapes the terminal draws, which are the three styles and the outline of an unfocused terminal.
enum TerminalCursorShape: Equatable {
    case bar, block, underline, hollow
}

enum TerminalCursorChoice {
    /// The shape to draw. With `forces` off, the program's shape wins (the user's style is only what
    /// the terminal starts with and what a program's reset brings back: see `TerminalSession`); with it on,
    /// the user's style does. A terminal without the keyboard is an outline whatever it was.
    static func shape(program: TerminalCursorShape, user: CursorStyle, forces: Bool, isFocused: Bool) -> TerminalCursorShape {
        guard isFocused else { return .hollow }
        guard forces else { return program }
        switch user {
        case .standard: return .block
        case .bar: return .bar
        case .block: return .block
        case .underline: return .underline
        }
    }

    /// The seconds the cursor stays on and off, or nil for steady: it blinks when the program wants it to
    /// (a program's steady cursor stays steady) and the blink setting isn't Off.
    static func blinkInterval(programBlinks: Bool, setting: CursorBlink) -> TimeInterval? {
        programBlinks ? setting.halfPeriod : nil
    }
}
