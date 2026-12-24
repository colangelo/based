import AppKit
import SwiftUI

struct Keybind: Codable, Hashable {
    
    let key: String
    let modifiers: Modifiers
    
    /// Keybinds are equal when they're the same keystroke, so "+" with ⌘ (how a menu
    /// writes it) matches "=" with ⇧⌘ (what the recorder sees on a US keyboard).
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.stroke == rhs.stroke
    }
    
    func hash(into hasher: inout Hasher) {
        hasher.combine(stroke)
    }
    
    /// A key that macOS can't use as a shortcut without ⌘ or ⌃: in the editor, ⌥ or
    /// ⇧⌥ with it types a character ("Ω" for ⌥Z, a no-break space for ⌥Space) before a
    /// menu item sees the key. Only the arrows, F1-F12, Home, End and the page keys,
    /// which AppKit calls function keys, are safe.
    var typesCharacter: Bool {
        guard modifiers.isDisjoint(with: [.command, .control]) else { return false }
        let scalar = key.unicodeScalars.first!.value
        return !(0xF700...0xF8FF).contains(scalar)
    }
    
    var keyEquivalent: KeyEquivalent {
        .init(self.key.first!)
    }
    
    var shortcut: KeyboardShortcut {
        KeyboardShortcut(keyEquivalent, modifiers: eventModifiers)
    }
    
    var eventModifiers: EventModifiers {
        var eventModifiers = EventModifiers()
        if modifiers.contains(.command) { eventModifiers.insert(.command) }
        if modifiers.contains(.option) { eventModifiers.insert(.option) }
        if modifiers.contains(.control) { eventModifiers.insert(.control) }
        if modifiers.contains(.shift) { eventModifiers.insert(.shift) }
        return eventModifiers
    }
    
    /// The shortcut as macOS writes it in menus, modifiers in ⌃⌥⇧⌘ order.
    var displayName: String {
        var mods = ""
        if self.modifiers.contains(.control) { mods += "⌃" }
        if self.modifiers.contains(.option) { mods += "⌥" }
        if self.modifiers.contains(.shift) { mods += "⇧" }
        if self.modifiers.contains(.command) { mods += "⌘" }

        // A letter whose capital is two ("ß" is "SS") stays as it is: the name is of one key.
        let capital = self.key.uppercased()
        let keyName = SpecialKey.byCharacterMap[self.key.first!]?.title ?? (capital.count == 1 ? capital : self.key)
        return mods + keyName
    }
    
    init?(
        key: String,
        modifiers: Modifiers
    ) {
        let _key = key.lowercased()

        // Keybind must contain ⌘, ⌥, or ⌃. Keybinds that only contain ⇧ are not valid.
        guard !modifiers.intersection([.command, .control, .option]).isEmpty else {
            return nil
        }

        // Keybind must contain a single key.
        guard _key.count == 1,
              _key.unicodeScalars.count == 1,
              let character = _key.first,
              let scalar = _key.unicodeScalars.first
        else {
            return nil
        }

        let isSupportedSpecialKey = SpecialKey.byCharacterMap[character] != nil
        let isPrintable = scalar.value >= 0x20
            && scalar.value != 0x7F
            && !(UInt32(0xF700)...UInt32(0xF8FF)).contains(scalar.value)

        // Key must be a supported special key, or printable.
        guard isSupportedSpecialKey || isPrintable else {
            return nil
        }

        self.key = _key
        self.modifiers = modifiers
    }

    init?(
        key: KeyEquivalent,
        modifiers: Modifiers
    ) {
        self.init(
            key: String(key.character),
            modifiers: modifiers
        )
    }

    init?(event: NSEvent) {
        var modifiers = Modifiers()
        let flags = event.modifierFlags
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.shift) { modifiers.insert(.shift) }

        // On a non-Latin layout (Russian, Greek), keys without ⌘ type that layout's own
        // letters, but shortcuts are written in Latin ones: read the key on the Latin
        // layout macOS keeps beside it, as menus do.
        if let latin = CurrentKeyboardLayout.shared.latinCharacter(
            forKeyCode: event.keyCode, withCommand: flags.contains(.command)
        ) {
            self.init(key: String(latin), modifiers: modifiers)
            return
        }
        // The unshifted character, so ⇧⌘1 is recorded as "1" with ⇧⌘, the way presets
        // write it, not as "!". (`charactersIgnoringModifiers` keeps Shift.) ⌘ stays
        // applied: layouts such as "Dvorak – QWERTY ⌘" switch keys while it's held, and
        // the menus match key equivalents against that ⌘ layout. A dead key (` or ' on
        // U.S. International) can translate to nothing, so fall back to the key's
        // character as AppKit reports it.
        let translated = event.characters(byApplyingModifiers: flags.intersection(.command))
        guard let key = translated?.isEmpty == false ? translated : event.charactersIgnoringModifiers else {
            return nil
        }

        self.init(
            key: key,
            modifiers: modifiers
        )
    }
    
    init?(binding: KeybindFile.Binding) {
        let modifiers = Modifiers(modifiers: binding.mods)
        if let specialKey = SpecialKey(rawValue: binding.key) {
            self.init(
                key: specialKey.keyEquivalent,
                modifiers: modifiers
            )
        } else {
            self.init(
                key: binding.key,
                modifiers: modifiers
            )
        }
    }
}

// MARK: Decoding

extension Keybind {
    
    /// Decodes through the validating initializer, so a saved keybind can't hold an empty
    /// or unusable key.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let key = try container.decode(String.self, forKey: .key)
        let modifiers = try container.decode(Modifiers.self, forKey: .modifiers)
        guard let keybind = Keybind(key: key, modifiers: modifiers) else {
            throw DecodingError.dataCorruptedError(
                forKey: .key, in: container, debugDescription: "Not a usable keybind: \(key.debugDescription)"
            )
        }
        self = keybind
    }
}

// MARK: Stroke

extension Keybind {
    
    /// The keystroke itself: the unshifted key and every modifier, Shift included.
    struct Stroke: Hashable {
        let key: Character
        let modifiers: Modifiers
    }
    
    var stroke: Stroke {
        let character = key.first!
        if let unshifted = Self.unshiftedKeys[character] {
            return Stroke(key: unshifted, modifiers: modifiers.union(.shift))
        }
        return Stroke(key: character, modifiers: modifiers)
    }
    
    /// The keystroke on `layout`: the physical key and every modifier, Shift included.
    /// Special keys, and characters the layout doesn't type, fall back to `stroke`.
    func keystroke(on layout: KeyboardLayout) -> Keystroke {
        let character = key.first!
        if SpecialKey.byCharacterMap[character] == nil,
           let found = layout.key(typing: character, withCommand: modifiers.contains(.command)) {
            return Keystroke(key: .code(found.keyCode), modifiers: modifiers.union(found.modifiers))
        }
        return Keystroke(key: .character(stroke.key), modifiers: stroke.modifiers)
    }
    
    struct Keystroke: Hashable {
        enum Key: Hashable {
            case code(UInt16)
            case character(Character)
        }
        let key: Key
        let modifiers: Modifiers
    }
    
    /// Characters typed with Shift on a US keyboard, and the key that types them.
    /// Presets are written for that layout, as the menus' own shortcuts are; comparing
    /// keybinds through the user's own layout is `keystroke(on:)`.
    private static let unshiftedKeys: [Character: Character] = [
        "~": "`", "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6",
        "&": "7", "*": "8", "(": "9", ")": "0", "_": "-", "+": "=", "{": "[",
        "}": "]", "|": "\\", ":": ";", "\"": "'", "<": ",", ">": ".", "?": "/",
    ]
}

// MARK: Modifiers

extension Keybind {
    
    struct Modifiers: OptionSet, Codable, Hashable {
        
        let rawValue: UInt8
        
        static let command = Self(rawValue: 1 << 0)
        static let option = Self(rawValue: 1 << 1)
        static let control = Self(rawValue: 1 << 2)
        static let shift = Self(rawValue: 1 << 3)
        
        init(rawValue: UInt8) {
            self.rawValue = rawValue
        }
        
        init(modifiers: [KeybindFile.Binding.Modifier]) {
            var mods = Self()
            for mod in modifiers {
                switch mod {
                case .command: mods.insert(.command)
                case .option: mods.insert(.option)
                case .control: mods.insert(.control)
                case .shift: mods.insert(.shift)
                }
            }
            self = mods
        }
    }
}

// MARK: Settings file

extension Keybind {

    /// "ctrl+cmd+1", as the settings file writes a keybind: modifiers in ⌃⌥⇧⌘ order, then the key, named as
    /// the presets name special keys ("tab", "⏎", "↑", "f5", "pageup").
    var fileString: String {
        var parts: [String] = []
        if modifiers.contains(.control) { parts.append("ctrl") }
        if modifiers.contains(.option) { parts.append("opt") }
        if modifiers.contains(.shift) { parts.append("shift") }
        if modifiers.contains(.command) { parts.append("cmd") }
        parts.append(SpecialKey.byCharacterMap[key.first!]?.rawValue ?? key)
        return parts.joined(separator: "+")
    }

    /// Reads `fileString`'s form. "cmd++" is ⌘ and the + key.
    init?(fileString text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespaces).lowercased()
        let key: String
        let modifierText: Substring
        if trimmed.hasSuffix("++") {
            key = "+"
            modifierText = trimmed.dropLast(2)
        } else if let plus = trimmed.lastIndex(of: "+") {
            key = String(trimmed[trimmed.index(after: plus)...])
            modifierText = trimmed[..<plus]
        } else {
            return nil
        }
        var modifiers: [KeybindFile.Binding.Modifier] = []
        for name in modifierText.split(separator: "+") {
            switch name {
            case "cmd", "command": modifiers.append(.command)
            case "opt", "option", "alt": modifiers.append(.option)
            case "ctrl", "control": modifiers.append(.control)
            case "shift": modifiers.append(.shift)
            default: return nil
            }
        }
        let special = SpecialKey(rawValue: key) ?? Self.fileKeyNames[key]
        self.init(binding: KeybindFile.Binding(id: "", title: "", key: special?.rawValue ?? key, mods: modifiers))
    }

    /// Names the settings file also takes for the special keys, besides the presets' own ("esc", "⏎", "↑").
    private static let fileKeyNames: [String: SpecialKey] = [
        "escape": .escape, "return": .return, "enter": .return,
        "up": .upArrow, "down": .downArrow, "left": .leftArrow, "right": .rightArrow,
    ]
}

// MARK: SpecialKey

extension Keybind {
    
    enum SpecialKey: String, Codable, Hashable, CaseIterable {
        
        case space
        case tab
        case escape = "esc"
        case `return` = "⏎"
        case upArrow = "↑"
        case downArrow = "↓"
        case leftArrow = "←"
        case rightArrow = "→"
        case f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12
        case home
        case end
        case pageUp = "pageup"
        case pageDown = "pagedown"
        
        var title: String {
            switch self {
            case .escape: "esc"
            // As macOS menus write it; preset files name the key "⏎".
            case .return: "↩"
            // The function keys and the four above the arrows, as macOS menus write them.
            case .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12: self.rawValue.uppercased()
            case .home: "↖"
            case .end: "↘"
            case .pageUp: "⇞"
            case .pageDown: "⇟"
            default: self.rawValue.capitalized
            }
        }
        
        var keyEquivalent: KeyEquivalent {
            switch self {
            case .space: .space
            case .tab: .tab
            case .escape: .escape
            case .return: .return
            case .upArrow: .upArrow
            case .downArrow: .downArrow
            case .leftArrow: .leftArrow
            case .rightArrow: .rightArrow
            case .home: .home
            case .end: .end
            case .pageUp: .pageUp
            case .pageDown: .pageDown
            // AppKit's characters for them (NSF1FunctionKey on), which SwiftUI has no name for.
            case .f1: Self.functionKey(NSF1FunctionKey)
            case .f2: Self.functionKey(NSF2FunctionKey)
            case .f3: Self.functionKey(NSF3FunctionKey)
            case .f4: Self.functionKey(NSF4FunctionKey)
            case .f5: Self.functionKey(NSF5FunctionKey)
            case .f6: Self.functionKey(NSF6FunctionKey)
            case .f7: Self.functionKey(NSF7FunctionKey)
            case .f8: Self.functionKey(NSF8FunctionKey)
            case .f9: Self.functionKey(NSF9FunctionKey)
            case .f10: Self.functionKey(NSF10FunctionKey)
            case .f11: Self.functionKey(NSF11FunctionKey)
            case .f12: Self.functionKey(NSF12FunctionKey)
            }
        }
        
        private static func functionKey(_ code: Int) -> KeyEquivalent {
            KeyEquivalent(Character(UnicodeScalar(UInt32(code))!))
        }
        
        static let byCharacterMap = Dictionary(
            uniqueKeysWithValues: SpecialKey.allCases.map {
                ($0.keyEquivalent.character, $0)
            }
        )
    }
}

// MARK: View + Keybind

extension View {
    
    func keybindShortcut(
        for command: FixedKeyCommand,
        _ keybinds: KeybindSettings
    ) -> some View {
        let keybind = keybinds.keybind(for: command)
        return keyboardShortcut(
            keybind.keyEquivalent,
            modifiers: keybind.eventModifiers
        )
    }
    
    func keybindShortcut(
        for command: ConfigKeyCommand,
        _ keybinds: KeybindSettings
    ) -> some View {
        let keybind = keybinds.keybind(for: command)
        return keyboardShortcut(
            keybind.keyEquivalent,
            modifiers: keybind.eventModifiers
        )
    }
}
