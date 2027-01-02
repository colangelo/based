import AppKit

/// The editor's text view: an NSTextView that also draws indent guides and,
/// when turned on, marks for invisible characters.
///
/// Guides are thin vertical lines at each indentation level, drawn behind the text
/// (TextKit 2 renders text in layers above the view's own drawing). A line indented
/// by N columns gets a guide at columns 0, unit, 2·unit… below N, so the lines inside
/// a block show a guide at the column of the line that opened it. Blank lines borrow
/// their indent from the nearest non-blank lines, as VS Code does (see `blankLineIndent`),
/// so guides run through blank lines inside a block, including right after its opening
/// line, but stop where the block ends.
final class EditorTextView: NSTextView {
    /// Columns a tab advances (a setting); the paragraph style sets tab stops to match.
    static var tabWidth: Int { EditorSettings.shared.tabWidth }

    var showsIndentGuides = EditorSettings.shared.showsIndentGuides {
        didSet { needsDisplay = true }
    }

    /// Spaces, tabs and line ends as faint marks (View › Invisible Characters).
    var showsInvisibles = EditorSettings.shared.showsInvisibles {
        didSet { if showsInvisibles != oldValue { needsDisplay = true } }
    }

    /// Columns marked by a vertical line (Settings › Editor › Rulers).
    var rulers = EditorSettings.shared.rulers {
        didSet { if rulers != oldValue { needsDisplay = true } }
    }

    /// The folds of the text, which its other editors share.
    var folding: CodeFolding?
    /// The block the pointer is on in the folding ribbon.
    var pointedOutRegion: FoldingRegion? {
        didSet { if pointedOutRegion != oldValue { needsDisplay = true } }
    }
    /// Opens a folded region, or folds an open one.
    var onToggleFold: ((FoldingRegion) -> Void)?
    /// Runs Fold, Unfold, Fold All or Unfold All (see EditorTextView+Folding.swift).
    var onFoldCommand: ((FoldCommand) -> Void)?

    /// The cursor of the Cursor settings (`Based/Cursor`), told when the text view's layout, window or focus changes.
    weak var cursor: EditorCursor?

    /// The extra carets (see EditorTextView+Carets.swift).
    let caretState = CaretState()

    // The window still has the old first responder while these run, so the extra carets are told which way the
    // focus went.

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { cursor?.focusDidChange() }
        if accepted, hasExtraCarets { updateCaretIndicators(isFirstResponder: true) }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { cursor?.focusDidChange() }
        if accepted, hasExtraCarets { updateCaretIndicators(isFirstResponder: false) }
        return accepted
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        cursor?.windowDidChange()
        observeFocusForCarets()
    }

    /// Extra carets move with the text's layout.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if hasExtraCarets { updateCaretIndicators() }
    }

    override func layout() {
        super.layout()
        cursor?.layoutDidChange()
    }

    /// Find and replace (`FindWidget`), which takes the Find menu's actions in place of AppKit's find bar.
    weak var find: FindModel?
    /// The current find match, outlined in Based's accent.
    var findCurrentRange: NSRange? {
        didSet { if findCurrentRange != oldValue { needsDisplay = true } }
    }

    // MARK: Find menu

    /// Find…, Find and Replace…, Find Next / Previous, Use Selection for Find: the menu's tags are the
    /// NSTextFinder actions.
    override func performTextFinderAction(_ sender: Any?) {
        performFind(tag: (sender as? NSValidatedUserInterfaceItem)?.tag ?? NSTextFinder.Action.showFindInterface.rawValue)
    }

    override func performFindPanelAction(_ sender: Any?) {
        performFind(tag: (sender as? NSValidatedUserInterfaceItem)?.tag ?? NSTextFinder.Action.showFindInterface.rawValue)
    }

    private func performFind(tag: Int) {
        guard let find else { return }
        switch NSTextFinder.Action(rawValue: tag) {
        case .showFindInterface: find.show()
        case .showReplaceInterface: find.show(replace: true)
        case .nextMatch: find.isVisible ? find.next() : find.show()
        case .previousMatch: find.isVisible ? find.previous() : find.show()
        case .setSearchString: find.useSelectionForFind()
        case .replace, .replaceAndFind: find.replaceCurrent()
        case .replaceAll: find.replaceAll()
        case .hideFindInterface: find.hide()
        case .hideReplaceInterface: find.isReplaceVisible = false
        default: find.show()
        }
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(performTextFinderAction(_:)) || item.action == #selector(performFindPanelAction(_:)) {
            return find != nil
        }
        return super.validateUserInterfaceItem(item)
    }

    /// Escape in the text closes the find widget first, as in VS Code, then drops the extra carets.
    override func cancelOperation(_ sender: Any?) {
        if let find, find.isVisible {
            find.hide()
        } else if hasExtraCarets {
            removeExtraCarets()
        } else {
            super.cancelOperation(sender)
        }
    }

    /// How the file indents, detected from the text when it opens or reloads.
    struct Indentation: Equatable {
        var usesTabs: Bool
        /// Columns per level: 2, 4 or 8, or the tab width for tabs.
        var width: Int

        /// The text one level of indentation inserts.
        var unitString: String { usesTabs ? "\t" : String(repeating: " ", count: width) }
    }

    /// The language being edited, for comment markers and block-opening `:`.
    var language: SyntaxLanguage?
    /// Inserted by Return; matches the file (`\n` or `\r\n`).
    var lineEnding = "\n"

    private var cachedIndentation: Indentation?

    var indentation: Indentation {
        if let cachedIndentation { return cachedIndentation }
        let detected = Self.detectIndentation(in: (textStorage?.string ?? "") as NSString)
        cachedIndentation = detected
        return detected
    }

    /// Detects the indentation again; it's otherwise kept from when the file opened,
    /// as in VS Code, so editing doesn't flip it.
    func redetectIndentation() {
        cachedIndentation = nil
    }

    /// Whether a point in the window is under something that floats over the text
    /// (the status bar). It isn't an AppKit view, so the text view still gets the
    /// pointer's moves there, and would show its I-beam over the bar's buttons.
    var isCovered: ((NSPoint) -> Bool)?

    override func mouseMoved(with event: NSEvent) {
        if isCovered?(event.locationInWindow) == true {
            NSCursor.arrow.set()
        } else if foldBadge(at: convert(event.locationInWindow, from: nil)) != nil {
            NSCursor.pointingHand.set()
        } else {
            super.mouseMoved(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        if let region = foldBadge(at: convert(event.locationInWindow, from: nil)) {
            onToggleFold?(region)
        } else {
            super.mouseDown(with: event)
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        if isCovered?(event.locationInWindow) == true {
            NSCursor.arrow.set()
        } else {
            super.cursorUpdate(with: event)
        }
    }

    /// The text starts after the inset. AppKit works that out again each time the view is shown or changes its width, and
    /// lays out the whole text for it (#173).
    override var textContainerOrigin: NSPoint { NSPoint(x: textContainerInset.width, y: textContainerInset.height) }

    override func didChangeText() {
        super.didChangeText()
        caretsDidSeeTextChange()
        // Guides follow the text, so any edit can move them.
        setNeedsDisplay(visibleRect)
    }

    /// TextKit 2 can move its viewport toward `range` without scrolling the view when
    /// the range is already on screen, and nothing lays the viewport out again. The
    /// text view then reports no visible text, so the find bar counts matches but
    /// highlights none. Laying the viewport out puts it back where the view is.
    override func scrollRangeToVisible(_ range: NSRange) {
        (delegate as? TextController)?.stopKeepingPlace()
        super.scrollRangeToVisible(range)
        keepClearOfGutter(range.location)
        textLayoutManager?.textViewportLayoutController.layoutViewport()
    }

    /// AppKit scrolls only until the range touches the line-number gutter that floats over the clip view's
    /// inset, so going back to column 1 from a sideways scroll left the line's padding, and the caret on it,
    /// under the gutter (seen in 0.8.0). Keep two characters clear of it, which at the start of a
    /// line means the left edge.
    private func keepClearOfGutter(_ location: Int) {
        guard let scrollView = enclosingScrollView, let window else { return }
        let clip = scrollView.contentView
        let edge = -clip.contentInsets.left
        guard clip.bounds.minX > edge else { return }
        let screenRect = firstRect(forCharacterRange: NSRange(location: location, length: 0), actualRange: nil)
        // A caret is a zero-width rect; .zero means the location has no layout.
        guard screenRect != .zero else { return }
        let caretX = convert(window.convertFromScreen(screenRect), from: nil).minX
        let margin = 2 * ((" " as NSString).size(withAttributes: [.font: font ?? NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)]).width)
        let visibleLeft = clip.bounds.minX + clip.contentInsets.left
        guard caretX - margin < visibleLeft else { return }
        let wanted = NSRect(origin: NSPoint(x: max(edge, caretX - margin - clip.contentInsets.left), y: clip.bounds.minY),
                            size: clip.bounds.size)
        clip.scroll(to: clip.constrainBoundsRect(wanted).origin)
        scrollView.reflectScrolledClipView(clip)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawPointedOutRegion(in: dirtyRect)
        drawExtraSelections(in: dirtyRect)
        if showsIndentGuides {
            drawIndentGuides(in: dirtyRect)
        }
        if showsInvisibles {
            drawInvisibles(in: dirtyRect)
        }
        drawRulers(in: dirtyRect)
        drawFindCurrentMatch()
        drawFoldBadges(in: dirtyRect)
    }

    /// The current find match: a box in Based's accent, as VS Code draws it.
    private func drawFindCurrentMatch() {
        guard let range = findCurrentRange, let layoutManager = textLayoutManager,
              let textRange = layoutManager.textContentManager?.textRange(for: range) else { return }
        let origin = textContainerOrigin
        let accent = EditorSettings.shared.accentColor
        layoutManager.enumerateTextSegments(in: textRange, type: .standard, options: []) { _, frame, _, _ in
            let rect = frame.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -1, dy: 0).integral
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.75, dy: 0.75), xRadius: 2, yRadius: 2)
            accent.withAlphaComponent(0.18).setFill()
            path.fill()
            path.lineWidth = 1.5
            accent.setStroke()
            path.stroke()
            return true
        }
    }

    // MARK: Gutter mask

    private var gutterMask: CALayer?

    /// Hides everything left of `minX` (in this view's coordinates): the part of the
    /// text under the line-number gutter when scrolled sideways.
    func maskOutGutter(startingAt minX: CGFloat) {
        guard let layer else { return }
        guard minX > 0 else {
            if layer.mask != nil { layer.mask = nil }
            return
        }
        let mask = gutterMask ?? {
            let mask = CALayer()
            mask.backgroundColor = NSColor.black.cgColor
            gutterMask = mask
            return mask
        }()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.frame = CGRect(x: minX, y: 0, width: max(0, bounds.width - minX), height: bounds.height)
        CATransaction.commit()
        if layer.mask !== mask { layer.mask = mask }
    }

    // MARK: Drawing

    /// A line down the whole view at each ruler's column, as VS Code draws `editor.rulers`.
    private func drawRulers(in dirtyRect: NSRect) {
        guard !rulers.isEmpty, let font else { return }
        let charWidth = (" " as NSString).size(withAttributes: [.font: font]).width
        let baseX = textContainerOrigin.x + (textContainer?.lineFragmentPadding ?? 0)
        // Not past where lines can reach (under the minimap, when the text wraps short of it).
        let limit = textContainerOrigin.x + (textContainer?.size.width ?? .greatestFiniteMagnitude)
        let scale = window?.backingScaleFactor ?? 2
        Self.rulerColor.setFill()
        for column in rulers {
            let x = ((baseX + CGFloat(column) * charWidth) * scale).rounded() / scale
            guard x >= dirtyRect.minX - 1, x <= dirtyRect.maxX, x < limit else { continue }
            NSRect(x: x, y: dirtyRect.minY, width: 1, height: dirtyRect.height).fill()
        }
    }

    /// A little stronger than the indent guides, as VS Code's rulers are.
    static let rulerColor = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.16)
            : NSColor(white: 0, alpha: 0.12)
    }

    private func drawIndentGuides(in dirtyRect: NSRect) {
        guard let layoutManager = textLayoutManager,
              let contentManager = layoutManager.textContentManager,
              let storage = textStorage, storage.length > 0,
              let font else { return }

        let text = storage.string as NSString
        let unit = indentation.width
        let charWidth = (" " as NSString).size(withAttributes: [.font: font]).width
        let origin = textContainerOrigin
        let baseX = origin.x + (textContainer?.lineFragmentPadding ?? 0)
        let scale = window?.backingScaleFactor ?? 2
        let documentStart = layoutManager.documentRange.location
        let top = CGPoint(x: 0, y: max(0, dirtyRect.minY - origin.y))
        let start = layoutManager.locationDrawn(at: top)

        SyntaxTheme.indentGuide.setFill()
        var previousIndent: Int?

        layoutManager.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { fragment in
            let frame = fragment.layoutFragmentFrame
            guard frame.minY + origin.y <= dirtyRect.maxY else { return false }

            let offset = contentManager.offset(from: documentStart, to: fragment.rangeInElement.location)
            let indent: Int
            if let own = Self.indent(ofLineAt: offset, in: text) {
                indent = own
                previousIndent = own
            } else {
                indent = Self.blankLineIndent(
                    above: previousIndent ?? Self.indentOfNonBlankLine(before: offset, in: text),
                    below: Self.indentOfNonBlankLine(after: offset, in: text),
                    unit: unit
                )
            }

            let guides = (indent + unit - 1) / unit
            for level in 0..<guides {
                let x = (baseX + CGFloat(level * unit) * charWidth) * scale
                NSRect(x: x.rounded() / scale, y: origin.y + frame.minY, width: 1, height: frame.height).fill()
            }
            return true
        }
    }

    /// Draws a faint mark where each space (·), tab (→) and line end (¬) is.
    /// Like the guides, the marks are drawn behind the text: whitespace has no
    /// glyph of its own, so nothing covers them.
    private func drawInvisibles(in dirtyRect: NSRect) {
        guard let layoutManager = textLayoutManager,
              let storage = textStorage, storage.length > 0,
              let font else { return }

        guard let context = NSGraphicsContext.current?.cgContext else { return }

        let origin = textContainerOrigin
        // Each mark is laid out once here and only drawn in the loop below: laying
        // one out per whitespace character made every keystroke's redraw slow.
        // `cgColor` picks the variant for the appearance being drawn in.
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): SyntaxTheme.invisible.cgColor,
        ]
        func mark(_ string: String) -> CTLine {
            CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
        }
        let space = mark("\u{00B7}")
        let tab = mark("\u{2192}")
        let lineEnd = mark("\u{00AC}")
        // Core Text draws upward from the baseline; the view is flipped.
        let textMatrix = context.textMatrix
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        defer { context.textMatrix = textMatrix }
        let top = CGPoint(x: 0, y: max(0, dirtyRect.minY - origin.y))
        let start = layoutManager.locationDrawn(at: top)

        layoutManager.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { fragment in
            let frame = fragment.layoutFragmentFrame
            guard frame.minY + origin.y <= dirtyRect.maxY else { return false }

            for line in fragment.textLineFragments {
                let text = line.attributedString.string as NSString
                let range = line.characterRange
                let bounds = line.typographicBounds
                let lineOrigin = CGPoint(x: origin.x + frame.minX + bounds.minX, y: origin.y + frame.minY + bounds.minY)
                guard lineOrigin.y <= dirtyRect.maxY, lineOrigin.y + bounds.height >= dirtyRect.minY else { continue }
                let baseline = lineOrigin.y + line.glyphOrigin.y

                // Only the stretch of a long row that's being drawn: start at the
                // character at the left edge and stop past the right one.
                var first = range.location
                let left = dirtyRect.minX - lineOrigin.x
                if left > 0 {
                    let probe = CGPoint(x: left, y: bounds.height / 2)
                    first = max(range.location, line.characterIndex(for: probe) - 1)
                }
                for index in first..<NSMaxRange(range) {
                    let mark: CTLine
                    switch text.character(at: index) {
                    case 0x20: mark = space
                    case 0x09: mark = tab
                    case 0x0D, 0x2028, 0x2029: mark = lineEnd
                    // `\r\n` is one line end, marked at its `\r`.
                    case 0x0A where index == 0 || text.character(at: index - 1) != 0x0D: mark = lineEnd
                    default: continue
                    }
                    let x = lineOrigin.x + line.locationForCharacter(at: index).x
                    if x > dirtyRect.maxX { break }
                    context.textPosition = CGPoint(x: x, y: baseline)
                    CTLineDraw(mark, context)
                }
            }
            return true
        }
    }

    // MARK: Indentation

    /// One level deeper than the shallower neighbor, but no deeper than the deeper one:
    /// a blank line after `{` joins the block it opens, one between two lines of a block
    /// keeps its depth, and one after `}` before less-indented code drops out.
    private static func blankLineIndent(above: Int?, below: Int?, unit: Int) -> Int {
        guard let above, let below else { return 0 }
        if above == below { return below }
        return min(min(above, below) + unit, max(above, below))
    }

    /// Indent of the line starting at `offset` in columns, or `nil` for a blank line.
    private static func indent(ofLineAt offset: Int, in text: NSString) -> Int? {
        var column = 0
        var index = offset
        while index < text.length {
            switch text.character(at: index) {
            case 0x20: column += 1
            case 0x09: column += tabWidth - column % tabWidth
            case 0x0A, 0x0D: return nil
            default: return column
            }
            index += 1
        }
        return nil
    }

    /// Indent of the nearest non-blank line above the line starting at `offset`.
    private static func indentOfNonBlankLine(before offset: Int, in text: NSString) -> Int? {
        var lineStart = offset
        for _ in 0..<1000 {
            guard lineStart > 0 else { return nil }
            lineStart = text.lineRange(for: NSRange(location: lineStart - 1, length: 0)).location
            if let indent = indent(ofLineAt: lineStart, in: text) { return indent }
        }
        return nil
    }

    /// Indent of the nearest non-blank line below the line starting at `offset`.
    private static func indentOfNonBlankLine(after offset: Int, in text: NSString) -> Int? {
        var lineStart = NSMaxRange(text.lineRange(for: NSRange(location: offset, length: 0)))
        for _ in 0..<1000 {
            guard lineStart < text.length else { return nil }
            if let indent = indent(ofLineAt: lineStart, in: text) { return indent }
            lineStart = NSMaxRange(text.lineRange(for: NSRange(location: lineStart, length: 0)))
        }
        return nil
    }

    /// Picks the indentation from the first lines: tabs if most indented lines start
    /// with a tab, otherwise spaces with the most common step between lines (2, 4 or 8).
    private static func detectIndentation(in text: NSString) -> Indentation {
        var tabLines = 0
        var spaceLines = 0
        var steps: [Int: Int] = [:]
        var previous = 0
        var lineStart = 0
        var lines = 0
        while lineStart < text.length, lines < 2000 {
            let first = text.character(at: lineStart)
            if let indent = Self.indent(ofLineAt: lineStart, in: text) {
                if first == 0x09 { tabLines += 1 } else if first == 0x20 { spaceLines += 1 }
                let step = indent - previous
                if step > 1, step <= 8 { steps[step, default: 0] += 1 }
                previous = indent
            }
            lineStart = NSMaxRange(text.lineRange(for: NSRange(location: lineStart, length: 0)))
            lines += 1
        }
        let settings = EditorSettings.shared
        // Nothing indented yet (a new file): the style from Settings.
        if tabLines == 0 && spaceLines == 0 {
            return Indentation(usesTabs: settings.indentsWithTabs, width: settings.tabWidth)
        }
        if tabLines > spaceLines {
            return Indentation(usesTabs: true, width: tabWidth)
        }
        let width = [2, 4, 8].max { steps[$0, default: 0] < steps[$1, default: 0] }
            .flatMap { steps[$0, default: 0] > 0 ? $0 : nil } ?? settings.tabWidth
        return Indentation(usesTabs: false, width: width)
    }
}
