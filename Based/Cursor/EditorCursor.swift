import AppKit

/// The editor's own cursor, for when the settings aren't all the default: a layer inside the text view
/// (so it scrolls with the text) that stands where the caret is, in the chosen style, blinking and trail.
/// With the defaults it does nothing, and macOS's insertion point is left as the theme colored it.
///
/// Only a caret is drawn: a selection, several selections (a column selection) and text an input method
/// is still composing show no cursor, as the system's doesn't.
@MainActor
final class EditorCursor: NSObject {
    private weak var textView: NSTextView?
    private let layer = CALayer()
    /// A block's letter, drawn over it in reverse, as a terminal does.
    private let letter = LetterLayer()
    private var blinkTimer: Timer?
    private var lastFrame: CGRect?
    /// Whether the system's insertion point was hidden by us, so it is given back exactly once.
    private var hidSystemCursor = false

    init(textView: NSTextView) {
        self.textView = textView
        super.init()
        layer.zPosition = 100
        layer.isHidden = true
        layer.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull(), "opacity": NSNull(),
                         "backgroundColor": NSNull()]
        letter.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull(), "contents": NSNull()]
        letter.isHidden = true
        layer.addSublayer(letter)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(settingsDidChange), name: .cursorSettingsDidChange, object: nil)
    }

    isolated deinit {
        blinkTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    private var settings: CursorSettings { .shared }
    private var isCustom: Bool { !settings.usesSystemCursor }

    // MARK: What changed

    /// The caret moved or the text changed: the cursor shows at once and its blink starts over.
    func caretDidMove() { refresh(restartBlink: true, animated: true, jumps: true) }

    /// The layout, the size, the font or the theme changed: the cursor follows without blinking afresh.
    func layoutDidChange() { refresh(restartBlink: false, animated: false) }

    /// The text view got or lost the keyboard.
    /// A comet runs from the cursor that had the keyboard before, if there was one in this window.
    func focusDidChange() { refresh(restartBlink: true, animated: false, jumps: true) }

    /// The text view moved to another window (or out of one): the key state is that window's now.
    func windowDidChange() {
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        if let window = textView?.window {
            center.addObserver(self, selector: #selector(keyStateDidChange), name: NSWindow.didBecomeKeyNotification, object: window)
            center.addObserver(self, selector: #selector(keyStateDidChange), name: NSWindow.didResignKeyNotification, object: window)
        }
        focusDidChange()
    }

    @objc private func keyStateDidChange() { focusDidChange() }

    /// The theme colors the system's insertion point (`applyThemeColors`); a custom cursor hides it.
    func themeDidChange() { refresh(restartBlink: false, animated: false) }

    @objc private func settingsDidChange() { refresh(restartBlink: true, animated: false) }

    // MARK: Showing

    private var shouldShow: Bool {
        guard let textView, let window = textView.window else { return false }
        return Self.isShown(isCustom: isCustom, isKeyWindow: window.isKeyWindow, hasKeyboard: window.firstResponder === textView,
                            hasMarkedText: textView.hasMarkedText(), selections: textView.selectedRanges.map(\.rangeValue))
    }

    /// Whether a custom cursor shows: only for a lone caret (no selection, no column selection, no text an
    /// input method is composing) in the text view that has the keyboard, in the key window.
    nonisolated static func isShown(isCustom: Bool, isKeyWindow: Bool, hasKeyboard: Bool, hasMarkedText: Bool,
                                    selections: [NSRange]) -> Bool {
        isCustom && isKeyWindow && hasKeyboard && !hasMarkedText && selections.count == 1 && selections[0].length == 0
    }

    /// The color of a block's letter: the editor's background, as a terminal draws it, or the text's color when
    /// that stands out more against the cursor (a light cursor on a light theme). Resolved colors, in sRGB.
    nonisolated static func letterColor(cursor: NSColor, background: NSColor, text: NSColor) -> NSColor {
        func luminance(_ color: NSColor) -> CGFloat {
            guard let c = color.usingColorSpace(.sRGB) else { return 0.5 }
            func linear(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(c.redComponent) + 0.7152 * linear(c.greenComponent) + 0.0722 * linear(c.blueComponent)
        }
        func contrast(_ a: NSColor, _ b: NSColor) -> CGFloat {
            let (x, y) = (luminance(a), luminance(b))
            return (max(x, y) + 0.05) / (min(x, y) + 0.05)
        }
        let opaque = background.usingColorSpace(.sRGB)?.withAlphaComponent(1) ?? background
        return contrast(cursor, opaque) >= contrast(cursor, text) ? opaque : text
    }

    /// - Parameter jumps: the caret moved or the text view took the keyboard, so a comet may run to it.
    private func refresh(restartBlink: Bool, animated: Bool, jumps: Bool = false) {
        guard let textView else { return }
        hideSystemCursor(isCustom)
        guard shouldShow, let caret = CursorGeometry.caret(at: textView.selectedRange().location, in: textView),
              let host = textView.layer else {
            hide()
            return
        }
        if layer.superlayer !== host { host.addSublayer(layer) }
        let scale = textView.window?.backingScaleFactor ?? 2
        let frame = CursorGeometry.frame(settings.style, caret: caret, scale: scale)
        let color = CursorSettings.shared.color(theme: EditorSettings.shared.syntaxTheme.plainColor)
        let old = lastFrame

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.backgroundColor = color.cgColor
        showLetter(at: textView.selectedRange().location, in: textView, size: frame.size, scale: scale, cursor: color)
        CATransaction.commit()
        move(to: frame, from: old, animated: animated && old != nil && old != frame, color: color)
        CometOverlay.place(in: textView, rect: frame, color: color, moved: jumps)
        lastFrame = frame
        layer.isHidden = false
        if restartBlink { startBlink() }
    }

    /// Under a block, the letter it covers in the editor's background color (the cursor's own color hides it).
    private func showLetter(at location: Int, in textView: NSTextView, size: CGSize, scale: CGFloat, cursor: NSColor) {
        let string = textView.string as NSString
        guard settings.style == .block, location < string.length else {
            letter.isHidden = true
            return
        }
        let character = string.substring(with: string.rangeOfComposedCharacterSequence(at: location))
        guard character.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil else {
            letter.isHidden = true
            return
        }
        var color = NSColor.black
        textView.effectiveAppearance.performAsCurrentDrawingAppearance {
            let theme = EditorSettings.shared.syntaxTheme
            color = Self.letterColor(cursor: cursor.usingColorSpace(.sRGB) ?? cursor,
                                     background: theme.surface?.editor ?? .textBackgroundColor,
                                     text: theme.plainColor.usingColorSpace(.sRGB) ?? theme.plainColor)
        }
        let font = CursorGeometry.font(at: location, in: textView)
        letter.contentsScale = scale
        letter.frame = CGRect(origin: .zero, size: size)
        letter.show(character, font: font, color: color)
        letter.isHidden = false
    }

    private func hide() {
        blinkTimer?.invalidate()
        blinkTimer = nil
        layer.isHidden = true
        lastFrame = nil
    }

    // MARK: Trail

    /// A trail needs the user to want one, and no Reduce Motion (System Settings › Accessibility › Display).
    private var animatesMoves: Bool {
        settings.trail != .off && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private func move(to frame: CGRect, from old: CGRect?, animated: Bool, color: NSColor) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.frame = frame
        CATransaction.commit()
        guard animated, animatesMoves, let old else { return }
        switch settings.trail {
        case .glide:
            // From where the cursor was; the layer itself is already at its new place.
            for (key, from, to) in [("position", NSValue(point: CGPoint(x: old.midX, y: old.midY)), NSValue(point: CGPoint(x: frame.midX, y: frame.midY))),
                                    ("bounds.size", NSValue(size: old.size), NSValue(size: frame.size))] {
                let slide = CABasicAnimation(keyPath: key)
                slide.fromValue = from
                slide.toValue = to
                slide.duration = 0.1
                slide.timingFunction = CAMediaTimingFunction(name: .easeOut)
                layer.add(slide, forKey: key)
            }
        case .comet, .off:
            // The comet is the window's (`CometOverlay`), so it can leave this text view.
            break
        }
    }

    // MARK: Blink

    private func startBlink() {
        blinkTimer?.invalidate()
        blinkTimer = nil
        layer.opacity = 1
        guard let interval = settings.blink.halfPeriod else { return }
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.layer.opacity = self.layer.opacity == 0 ? 1 : 0
            }
        }
        // In the common modes, so the cursor keeps blinking while a menu is open.
        RunLoop.main.add(timer, forMode: .common)
        blinkTimer = timer
    }

    // MARK: The system's insertion point

    /// With a custom cursor the system's is clear (the theme sets its color again with every theme change,
    /// which `themeDidChange` answers) and its indicator view, which macOS draws it with since 14, is hidden.
    /// Otherwise it has the cursor color.
    private func hideSystemCursor(_ hidden: Bool) {
        guard let textView else { return }
        let color: NSColor = hidden ? .clear : CursorSettings.shared.color(theme: EditorSettings.shared.syntaxTheme.plainColor)
        if textView.insertionPointColor != color { textView.insertionPointColor = color }
        if hidden || hidSystemCursor {
            for case let indicator as NSTextInsertionIndicator in textView.subviews {
                indicator.displayMode = hidden ? .hidden : .automatic
            }
        }
        hidSystemCursor = hidden
    }
}

/// A block's letter, on the baseline the text view draws it on: the font's ascender below the block's top, which is
/// the top of the font's box (`CursorGeometry`). A `CATextLayer` puts it lower, by Core Text's own ascent, which
/// counts part of the line gap (3 pt low in Iosevka 20).
private final class LetterLayer: CALayer {
    private var line: CTLine?
    private var ascender: CGFloat = 0

    func show(_ character: String, font: NSFont, color: NSColor) {
        let string = NSAttributedString(string: character, attributes: [
            .font: font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.cgColor,
        ])
        line = CTLineCreateWithAttributedString(string)
        ascender = font.ascender
        setNeedsDisplay()
    }

    override func draw(in context: CGContext) {
        guard let line else { return }
        context.saveGState()
        context.textMatrix = .identity
        // Core Text draws y up. In a layer tree that's y down, as a flipped view's is, the baseline is the
        // ascender from the top; y up, from the bottom.
        if context.ctm.d < 0 {
            context.translateBy(x: 0, y: ascender)
            context.scaleBy(x: 1, y: -1)
        } else {
            context.translateBy(x: 0, y: bounds.height - ascender)
        }
        context.textPosition = .zero
        CTLineDraw(line, context)
        context.restoreGState()
    }
}
