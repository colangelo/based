import GhosttyVt

/// The Cursor settings in the terminal: libghostty's names for them, and the terminal's own default.
extension CursorStyle {
    var ghostty: GhosttyCursorStyle {
        switch self {
        case .bar: GHOSTTY_CURSOR_STYLE_BAR
        case .standard, .block: GHOSTTY_CURSOR_STYLE_BLOCK
        case .underline: GHOSTTY_CURSOR_STYLE_UNDERLINE
        }
    }
}

extension TerminalCursorShape {
    init(_ style: GhosttyCursorStyle) {
        switch style {
        case GHOSTTY_CURSOR_STYLE_BAR: self = .bar
        case GHOSTTY_CURSOR_STYLE_UNDERLINE: self = .underline
        case GHOSTTY_CURSOR_STYLE_BLOCK_HOLLOW: self = .hollow
        default: self = .block
        }
    }
}

/// What `TerminalSession.applyCursorDefaults` last gave the terminal.
struct CursorDefaults: Equatable {
    var style: CursorStyle
    var blinks: Bool
}

extension TerminalSession {
    /// Makes the chosen style and blink what the terminal starts with and what a program's reset (CSI 0 q)
    /// brings back, and puts a cursor that is still the old default on the new one. A program's own
    /// request (vim's bar in insert mode) stays until the program changes it. libghostty doesn't say
    /// whether the cursor was asked for or defaulted, so a program that asked for the old default's shape
    /// looks defaulted and follows the new choice too.
    ///
    /// - Parameter current: the shape on screen now, or nil when the terminal is new.
    func applyCursorDefaults(current: GhosttyCursorStyle?) {
        guard let terminal else { return }
        let settings = CursorSettings.shared
        var style = settings.style.ghostty
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_DEFAULT_CURSOR_STYLE, &style)
        var blinks = settings.blink != .off
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_DEFAULT_CURSOR_BLINK, &blinks)

        let previous = appliedCursorDefaults
        appliedCursorDefaults = CursorDefaults(style: settings.style, blinks: blinks)
        guard previous != appliedCursorDefaults else { return }
        // The shape on screen is the old default's, or the terminal is new.
        guard current.map({ $0 == previous?.style.ghostty }) ?? true else { return }
        let reset = Array("\u{1B}[0 q".utf8)
        ghostty_terminal_vt_write(terminal, reset, reset.count)
        view?.terminalDidChange()
    }
}
