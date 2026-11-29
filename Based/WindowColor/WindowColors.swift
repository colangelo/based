import AppKit
import Observation

// Window colors: each window can show a color of its own, so two projects are told apart at a glance.
// The feature lives in this folder; the rest of Based touches it in a few one-line hooks (the window's
// `windowColorDecoration`, the status bar's `statusBarSurface`, the sidebar's `WindowColorButton`,
// `WindowColorCommands` in the menus, `WindowColorSettingsSection` in Settings and the `window.*` keys
// in `SettingsFile`), which keeps porting upstream Silica simple.

/// How a window shows its color. One style for every window; the color is each window's own.
enum WindowColorStyle: String, CaseIterable, Identifiable {
    /// A line all the way round, following the window's corners.
    case ring
    /// A band along the top edge.
    case top
    /// The status bar takes the color.
    case status
    /// A light wash of the color under the sidebar and around the editor.
    case tint
    /// A ring on the key window; the others keep a hairline of their color.
    case focus
    case off

    var id: Self { self }

    var title: String {
        switch self {
        case .ring: "Ring"
        case .top: "Top"
        case .status: "Status Bar"
        case .tint: "Tint"
        case .focus: "Focus"
        case .off: "Off"
        }
    }

    /// For the color panel's row, where six fit side by side.
    var shortTitle: String { self == .status ? "Status" : title }

    /// Whether the width setting changes how it looks.
    var usesWidth: Bool { self == .ring || self == .top || self == .focus }

    /// Whether the strength setting changes how it looks.
    var usesStrength: Bool { self == .status || self == .tint }
}

/// How strongly the status bar and the tint show the window's color.
enum WindowColorStrength: String, CaseIterable, Identifiable {
    case min, med, high, max

    var id: Self { self }

    var title: String {
        switch self {
        case .min: "Min"
        case .med: "Med"
        case .high: "High"
        case .max: "Max"
        }
    }

    /// The status bubble's color: its opacity on the surface.
    var statusOpacity: Double {
        switch self {
        case .min: 0.30
        case .med: 0.55
        case .high: 0.80
        case .max: 1
        }
    }

    /// The tint's wash.
    var tintOpacity: Double {
        switch self {
        case .min: 0.08
        case .med: 0.16
        case .high: 0.26
        case .max: 0.38
        }
    }

    /// Whether the status bubble's text takes black or white by the color's lightness (it does where the color
    /// is strong enough to be the text's ground); below that the text keeps the primary label color.
    var statusContrastsText: Bool { self == .high || self == .max }
}

@Observable
final class WindowColors {
    static let shared = WindowColors()

    static let widthRange = 1...6
    static let defaultStyle = WindowColorStyle.ring
    static let defaultWidth = 3
    static let defaultStatusStrength = WindowColorStrength.max
    static let defaultTintStrength = WindowColorStrength.med

    /// The named colors, for the swatches and for `color = "teal"` in settings.toml.
    static let palette: [(id: String, name: String, hex: UInt32)] = [
        ("orange", "Orange", 0xE0742C), ("red", "Red", 0xD6443E), ("yellow", "Yellow", 0xC9A227),
        ("green", "Green", 0x3FA05A), ("teal", "Teal", 0x1F9E98), ("blue", "Blue", 0x2F8FD8),
        ("purple", "Purple", 0x6C5CE7), ("pink", "Pink", 0xC2459B), ("gray", "Gray", 0x8A8F98),
    ]

    private enum Key {
        static let style = "windowColorStyle"
        static let width = "windowColorWidth"
        static let statusStrength = "windowColorStatusStrength"
        static let tintStrength = "windowColorTintStrength"
        static let colors = "windowColors"
    }

    var style: WindowColorStyle {
        didSet { if style != oldValue { store(style == Self.defaultStyle ? nil : style.rawValue, Key.style) } }
    }

    /// Points, for the styles that draw a line (`usesWidth`).
    var width: Int {
        didSet {
            let clamped = min(max(width, Self.widthRange.lowerBound), Self.widthRange.upperBound)
            // Setting it here doesn't run didSet again.
            if clamped != width { width = clamped }
            if width != oldValue { store(width == Self.defaultWidth ? nil : width, Key.width) }
        }
    }

    var statusStrength: WindowColorStrength {
        didSet { if statusStrength != oldValue { store(statusStrength == Self.defaultStatusStrength ? nil : statusStrength.rawValue, Key.statusStrength) } }
    }

    var tintStrength: WindowColorStrength {
        didSet { if tintStrength != oldValue { store(tintStrength == Self.defaultTintStrength ? nil : tintStrength.rawValue, Key.tintStrength) } }
    }

    /// The strength the current style uses, nil for the styles without one.
    var strength: WindowColorStrength? {
        get {
            switch style {
            case .status: statusStrength
            case .tint: tintStrength
            default: nil
            }
        }
        set {
            guard let newValue else { return }
            switch style {
            case .status: statusStrength = newValue
            case .tint: tintStrength = newValue
            default: break
            }
        }
    }

    /// The colors people chose, by window (`key(for:)`): a palette id, "#RRGGBB" or `automatic`. A window
    /// without one has no color, as every window has until one is chosen.
    private(set) var chosen: [String: String]

    /// The choice for the color Based picks from the window's path.
    static let automatic = "auto"

    /// The window whose color panel is open.
    var panelKey: String?

    private init() {
        let defaults = UserDefaults.standard
        style = defaults.string(forKey: Key.style).flatMap(WindowColorStyle.init) ?? Self.defaultStyle
        let width = defaults.integer(forKey: Key.width)
        self.width = Self.widthRange.contains(width) ? width : Self.defaultWidth
        statusStrength = defaults.string(forKey: Key.statusStrength).flatMap(WindowColorStrength.init) ?? Self.defaultStatusStrength
        tintStrength = defaults.string(forKey: Key.tintStrength).flatMap(WindowColorStrength.init) ?? Self.defaultTintStrength
        chosen = (defaults.dictionary(forKey: Key.colors) as? [String: String] ?? [:]).filter { Self.isValid($0.value) }
    }

    // MARK: A window's color

    /// The window a project or a single file is open in, as settings.toml names it: "~/dev/based".
    static func key(for workspace: WorkspaceModel) -> String {
        var path = (workspace.readerFile ?? workspace.rootURL).path(percentEncoded: false)
        if path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return (path as NSString).abbreviatingWithTildeInPath
    }

    /// The window's color, or nil for none.
    func color(for key: String) -> NSColor? {
        guard let value = chosen[key] else { return nil }
        return value == Self.automatic ? Self.automaticColor(for: key) : Self.parse(value)
    }

    /// The chosen value ("teal", "#2F8FD8", `automatic`), or nil for no color.
    func choice(for key: String) -> String? { chosen[key] }

    /// A palette id, "#RRGGBB" or `automatic`; nil for no color. Other values are ignored.
    func setChoice(_ value: String?, for key: String) {
        guard let value else {
            chosen[key] = nil
            persistColors()
            return
        }
        guard Self.isValid(value) else { return }
        chosen[key] = Self.isHex(value) ? value.uppercased() : value
        persistColors()
    }

    /// Any color, not only the palette's, but never too pale or too dark to stand out.
    func randomize(_ key: String) {
        let current = color(for: key).map { Self.hex(of: $0) }
        var hex: String
        repeat {
            let color = NSColor(hue: .random(in: 0..<1), saturation: .random(in: 0.55...0.85),
                                brightness: .random(in: 0.7...0.92), alpha: 1)
            hex = Self.hex(of: color)
        } while hex == current
        setChoice(hex, for: key)
    }

    /// Every window's choice at once, from settings.toml; false when a value isn't a color.
    func replaceChoices(_ choices: [String: String]) -> Bool {
        guard choices.values.allSatisfy({ Self.isValid($0) }) else { return false }
        chosen = choices.mapValues { Self.isHex($0) ? $0.uppercased() : $0 }
        persistColors()
        return true
    }

    // MARK: Colors

    /// "teal" or "#1F9E98" (case doesn't matter).
    static func parse(_ value: String) -> NSColor? {
        if let preset = palette.first(where: { $0.id == value }) { return rgb(preset.hex) }
        guard isHex(value), let hex = UInt32(value.dropFirst(), radix: 16) else { return nil }
        return rgb(hex)
    }

    /// A value a window's color can be set to.
    static func isValid(_ value: String) -> Bool {
        value == automatic || parse(value) != nil
    }

    static func isHex(_ value: String) -> Bool {
        value.count == 7 && value.hasPrefix("#") && value.dropFirst().allSatisfy(\.isHexDigit)
    }

    static func hex(of color: NSColor) -> String {
        let srgb = color.usingColorSpace(.sRGB) ?? color
        let parts = [srgb.redComponent, srgb.greenComponent, srgb.blueComponent]
            .map { Int((min(max($0, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", parts[0], parts[1], parts[2])
    }

    /// Whether `color` is light enough for black text (yellow, a pale pink) rather than white. By relative
    /// luminance, with the line well above WCAG's 0.179 crossover, which would put black on every mid-tone
    /// (red, blue, green), where white reads better: of the palette, only yellow (0.39) gets black.
    static func wantsDarkText(on color: NSColor) -> Bool {
        let srgb = color.usingColorSpace(.sRGB) ?? color
        func linear(_ c: CGFloat) -> CGFloat { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let luminance = 0.2126 * linear(srgb.redComponent) + 0.7152 * linear(srgb.greenComponent)
            + 0.0722 * linear(srgb.blueComponent)
        return luminance > 0.36
    }

    static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    /// The palette color a window has until one is chosen: the same for a path every time (FNV-1a, since
    /// Swift's own hashes change with each launch). Gray is left out, as the least telling.
    static func automaticChoice(for key: String) -> String {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        let colorful = palette.filter { $0.id != "gray" }
        return colorful[Int(hash % UInt64(colorful.count))].id
    }

    static func automaticColor(for key: String) -> NSColor { parse(automaticChoice(for: key))! }

    // MARK: Storing

    private func persistColors() {
        store(chosen.isEmpty ? nil : chosen, Key.colors)
    }

    private func store(_ value: Any?, _ key: String) {
        if let value {
            UserDefaults.standard.set(value, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
        SettingsFile.shared.settingsDidChange()
    }
}
