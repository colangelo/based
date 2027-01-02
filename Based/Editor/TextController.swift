import AppKit
import OSLog
import SwiftUI

/// Owns an NSTextView on a buffer's text. Kept alive with its tab so undo history,
/// selection and scroll position survive switching tabs. A file open in several
/// panes has one of these for each, all on the same text: an edit in one shows in
/// the others, and they share one undo history.
final class TextController: NSObject, NSTextViewDelegate {
    /// What goes in the editor card: the scroll view, with the minimap beside it.
    let view: EditorContainerView
    let scrollView: EditorScrollView
    let textView: EditorTextView
    /// Find and replace for this text, shown by `FindWidget`.
    let find = FindModel()
    weak var buffer: EditorBuffer?
    /// What the editors on one text have between them.
    private let shared: SharedText
    /// The editor the file was opened with, which the others were made from.
    private let isFirst: Bool
    private var lineNumbers: LineNumberRulerView?
    private var minimap: MinimapView!
    /// The cursor of the Cursor settings; with the defaults it leaves macOS's insertion point alone.
    private lazy var cursor = EditorCursor(textView: textView)

    private final class SharedText {
        /// One history for the text, whichever editor an edit was made in. Without
        /// it each text view would use its window's, which every file there shares.
        let undoManager = UndoManager()
        /// How much text the reloads in `undoManager` hold, in UTF-16 units (`UndoBudget`).
        var undoBudget = UndoBudget()
        /// Colors the text, which all the editors show.
        var highlighter: SyntaxHighlighter?
        /// What's folded, in all the editors: they lay out the same content.
        var folding: CodeFolding!
        /// The replacements of the edit being made, when it has more than one: the text storage tells the other
        /// editors only of one span from the first to the last.
        var replacements: [LineText.Replacement] = []
        let editors = NSHashTable<TextController>.weakObjects()
    }

    init(text: String, language: SyntaxLanguage?) {
        // Built by hand: `EditorTextView.scrollableTextView()` returned a TextKit 1 view,
        // and the gutter and indent guides draw through TextKit 2.
        scrollView = EditorScrollView()
        textView = EditorTextView(usingTextLayoutManager: true)
        textView.textLayoutManager?.delegate = LongLineLayout.shared
        view = EditorContainerView(scrollView: scrollView)
        shared = SharedText()
        isFirst = true
        super.init()

        // A text view made for TextKit 2 has one.
        let folding = CodeFolding(contentStorage: textView.textContentStorage!)
        folding.style = Self.foldingStyle(for: language)
        folding.didChange = { [weak shared] in
            for editor in shared?.editors.allObjects ?? [] { editor.foldingDidChange() }
        }
        shared.folding = folding
        configureViews()
        // The theme's color for text no token colors (Palenight's is softer than the label color). Plain text
        // has no highlighter to recolor it, so it must start right, and what's typed takes it from here.
        textView.textColor = EditorSettings.shared.syntaxTheme.plainColor
        textView.string = text
        textView.language = language
        textView.lineEnding = Self.lineEnding(of: text)
        applyParagraphStyle(for: textView.font!)
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        finishSetup()

        if let language {
            setHighlighter(for: language)
        } else {
            folding.analyzePlainText()
        }
    }

    /// Another editor on the text of `source`, for a second pane showing the file.
    /// It starts where `source` is: same selection, same lines at the top.
    init(sharing source: TextController) {
        scrollView = EditorScrollView()
        // A second layout of the same content, which is how TextKit 2 shows one
        // text in two views.
        let layoutManager = NSTextLayoutManager()
        layoutManager.delegate = LongLineLayout.shared
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        layoutManager.textContainer = container
        source.textView.textContentStorage?.addTextLayoutManager(layoutManager)
        textView = EditorTextView(frame: .zero, textContainer: container)
        view = EditorContainerView(scrollView: scrollView)
        shared = source.shared
        isFirst = false
        super.init()
        buffer = source.buffer

        // The text has its colors already: setting the view's text color would
        // paint over them in every editor.
        configureViews()
        textView.language = source.textView.language
        textView.lineEnding = source.textView.lineEnding
        textView.typingAttributes[.paragraphStyle] = source.textView.defaultParagraphStyle
        textView.defaultParagraphStyle = source.textView.defaultParagraphStyle
        finishSetup()
        adoptPosition(of: source)
    }

    /// The view settings every editor has, before it has its text.
    private func configureViews() {
        let contentSize = scrollView.contentSize
        textView.frame = NSRect(origin: .zero, size: contentSize)
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        scrollView.documentView = textView

        scrollView.drawsBackground = false
        // As macOS's own setting says (overlay or always), or never (Settings › Editor); see-through.
        scrollView.verticalScroller = TranslucentScroller()
        scrollView.horizontalScroller = TranslucentScroller()
        scrollView.autohidesScrollers = true
        applyScrollBars()

        textView.drawsBackground = false
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        // Find is Based's own widget (FindModel, FindWidget), not AppKit's find bar.
        textView.usesFindBar = false
        find.textView = textView
        textView.find = find
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.smartInsertDeleteEnabled = false
        let font = Self.font(ofSize: EditorSettings.shared.fontSize)
        if isFirst {
            textView.font = font
        } else {
            // The text has the font already; what's typed here takes it too.
            textView.typingAttributes[.font] = font
        }
        textView.textContainerInset = NSSize(width: 8, height: 12)
    }

    /// The gutter, the minimap and what the editor listens for, once it has its text.
    private func finishSetup() {
        shared.editors.add(self)
        textView.delegate = self
        textView.cursor = cursor
        textView.folding = shared.folding
        textView.onToggleFold = { [weak self] in self?.toggleFold($0) }
        textView.onFoldCommand = { [weak self] in self?.runFoldCommand($0) }
        textView.isCovered = { [weak view] point in
            guard let view else { return false }
            return view.arrowCursorPlace?.frame.contains(view.convert(point, from: nil)) == true
        }

        let ruler = LineNumberRulerView(textView: textView, scrollView: scrollView, editorFontSize: EditorSettings.shared.fontSize)
        scrollView.verticalRulerView = ruler
        scrollView.hasVerticalRuler = true
        scrollView.rulersVisible = ruler.showsNumbers || ruler.showsRibbon
        lineNumbers = ruler

        minimap = MinimapView(controller: self)
        view.minimap = minimap
        view.showsMinimap = EditorSettings.shared.showsMinimap

        applyWrapping()

        NotificationCenter.default.addObserver(
            self, selector: #selector(fontSizeDidChange),
            name: .editorFontSizeDidChange, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(applyWrapping),
            name: .editorWrapDidChange, object: nil
        )
        // The minimap's room is known only once the scroll view tiles; the text then rewraps short of it.
        // A turn later, as the text view's width changes inside updateWrapWidth.
        view.afterTile = { [weak self] in
            DispatchQueue.main.async { self?.updateWrapWidth() }
        }
        scrollView.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(updateWrapWidth),
            name: NSView.frameDidChangeNotification, object: scrollView.contentView
        )
        // And when the text view's own size changes, which may reset its container's width.
        textView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(updateWrapWidth),
            name: NSView.frameDidChangeNotification, object: textView
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(settingsDidChange),
            name: .editorSettingsDidChange, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(syntaxThemeDidChange),
            name: .syntaxThemeDidChange, object: nil
        )
        for name in [Notification.Name.NSUndoManagerWillUndoChange, .NSUndoManagerWillRedoChange] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(undoManagerWillChange), name: name, object: shared.undoManager)
        }
        scrollView.onUserScroll = { [weak self] in self?.stopKeepingPlace() }
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(updateGutterMask),
            name: NSView.boundsDidChangeNotification, object: scrollView.contentView
        )
        if let storage = textView.textStorage {
            // Before the storage fixes attributes, which widens what it reports as
            // edited to whole paragraphs: here it's still the characters that changed.
            NotificationCenter.default.addObserver(
                self, selector: #selector(storageWillProcessEditing),
                name: NSTextStorage.willProcessEditingNotification, object: storage
            )
        }
    }

    /// Colors the text for `language`, in every editor on it.
    private func setHighlighter(for language: SyntaxLanguage) {
        let highlighter = SyntaxHighlighter(textView: textView, language: language)
        // The text being composed may be in another pane's editor.
        highlighter.isComposing = { [weak shared] in
            shared?.editors.allObjects.contains { $0.textView.hasMarkedText() } ?? false
        }
        highlighter.didTokenize = { [weak shared] text, tokens in
            shared?.folding.analyze(text, tokens: tokens)
        }
        highlighter.willColor = { [weak shared] offset, coloring in
            let places = (shared?.editors.allObjects ?? []).compactMap { editor in
                editor.placeMoved(byLayoutFrom: offset).map { (editor, $0) }
            }
            coloring()
            for (editor, place) in places {
                editor.scroll(toTopPlace: place)
                editor.hold(place)
            }
        }
        shared.highlighter = highlighter
        highlighter.highlightNow()
    }

    func undoManager(for view: NSTextView) -> UndoManager? {
        shared.undoManager
    }

    /// `\r\n` if the file's first line break is one, else `\n` (or `\r` for old Mac files).
    private static func lineEnding(of text: String) -> String {
        let string = text as NSString
        let newline = string.range(of: "\n")
        if newline.location != NSNotFound {
            return newline.location > 0 && string.character(at: newline.location - 1) == 0x0D ? "\r\n" : "\n"
        }
        return string.range(of: "\r").location != NSNotFound ? "\r" : "\n"
    }

    var lineEnding: String { textView.lineEnding }

    /// Switches highlighting and comment markers, e.g. after a rename changes the extension.
    func setLanguage(_ language: SyntaxLanguage?) {
        guard language != textView.language else { return }
        for editor in shared.editors.allObjects { editor.textView.language = language }
        shared.folding.style = Self.foldingStyle(for: language)
        if let language {
            setHighlighter(for: language)
        } else {
            shared.highlighter = nil
            shared.folding.analyzePlainText()
            if let storage = textView.textStorage {
                storage.addAttribute(.foregroundColor, value: NSColor.labelColor, range: NSRange(location: 0, length: storage.length))
            }
        }
    }

    // MARK: Folding

    /// A file of no known language folds by its indentation.
    private static func foldingStyle(for language: SyntaxLanguage?) -> FoldingStyle? {
        guard let language else { return .indentation }
        return language.foldingStyle
    }

    private func toggleFold(_ region: FoldingRegion) {
        let folding = shared.folding!
        let isFolding = !folding.isFolded(region)
        let editors = shared.editors.allObjects
        for editor in editors {
            editor.heldPlace = nil
            editor.stopKeepingPlace()
        }
        for editor in editors { editor.finishFoldAnimation() }
        if isFolding {
            for editor in editors { editor.textView.moveSelection(outOf: region.hidden) }
        }
        let animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let before = animates ? editors.compactMap { editor in
            editor.snapshot(of: region, isExpanded: isFolding).map { (editor, $0) }
        } : []
        folding.toggle(region)
        defer {
            for (editor, snapshot) in before { editor.animateFold(of: region, from: snapshot, isFolding: isFolding) }
        }
        // Folded from further down: its line is above the view, and all that was in the
        // view may be gone.
        let line = lineNumber(at: region.header)
        if folding.isFolded(region), topVisibleLine() > line { scroll(toLine: line) }
    }

    /// Fold, Unfold, Fold All and Unfold All, at the cursor (see `EditorTextView.FoldCommand`).
    private func runFoldCommand(_ command: EditorTextView.FoldCommand) {
        let folding = shared.folding!
        let text = textView.string as NSString
        let selection = textView.selectedRange()
        for editor in shared.editors.allObjects {
            editor.heldPlace = nil
            editor.stopKeepingPlace()
        }
        switch command {
        case .fold:
            // As the ribbon finds the block beside a line: the innermost one, here the innermost still open.
            let line = text.lineRange(for: NSRange(location: selection.location, length: 0)).location
            guard let region = folding.regions.last(where: {
                $0.header <= line && $0.last >= line && !folding.isFolded($0) && !folding.isHidden($0.header)
            }) else { return }
            toggleFold(region)
        case .unfold:
            let lines = text.lineRange(for: selection)
            let regions = folding.folded.filter { NSLocationInRange($0.header, lines) }
            if regions.count == 1 {
                toggleFold(regions[0])
            } else if !regions.isEmpty {
                folding.unfold(regions)
            }
        case .foldAll:
            guard !folding.regions.isEmpty else { return }
            // Each pane's cursor leaves what is about to be hidden, or would open it again.
            for editor in shared.editors.allObjects {
                editor.finishFoldAnimation()
                for region in folding.regions { editor.textView.moveSelection(outOf: region.hidden) }
            }
            folding.foldAll()
            showSelectionAfterFolding()
        case .unfoldAll:
            finishFoldAnimation()
            folding.unfoldAll()
            showSelectionAfterFolding()
        }
    }

    /// The text is suddenly a fraction of its height, or many times it, and the view takes the new one a moment later.
    private func showSelectionAfterFolding() {
        textView.sizeToFit()
        textView.showSelection()
    }

    private weak var foldAnimation: FoldAnimation?

    /// How the editor looks now, and how tall the lines `region` hides are when they're shown.
    private func snapshot(of region: FoldingRegion, isExpanded: Bool) -> (FoldAnimation.Snapshot, hiddenHeight: CGFloat)? {
        guard textView.window != nil, let snapshot = FoldAnimation.Snapshot(of: textView, region: region, in: view) else { return nil }
        return (snapshot, isExpanded ? FoldAnimation.hiddenHeight(of: region, in: textView) : 0)
    }

    /// Plays the change from how the editor looked to how it is now.
    private func animateFold(of region: FoldingRegion, from old: (FoldAnimation.Snapshot, hiddenHeight: CGFloat), isFolding: Bool) {
        // The view takes its new height, and any scrolling that comes with it, on its own
        // a moment later: too late for the picture of where things end up.
        textView.sizeToFit()
        textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
        guard let new = snapshot(of: region, isExpanded: !isFolding) else { return }
        let animation = FoldAnimation(
            over: view, covering: [textView] + (lineNumbers.map { [$0] } ?? []),
            expanded: isFolding ? old.0 : new.0, collapsed: isFolding ? new.0 : old.0,
            hiddenHeight: max(old.hiddenHeight, new.hiddenHeight), isFolding: isFolding
        )
        foldAnimation = animation
    }

    /// Cuts the animation short, for anything that changes what's under it.
    private func finishFoldAnimation() {
        foldAnimation?.finish()
    }

    /// Lines were hidden or shown, or what can be folded changed.
    private func foldingDidChange() {
        finishFoldAnimation()
        // One that isn't on screen is laid out when it's shown.
        if textView.window != nil {
            textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
        }
        textView.needsDisplay = true
        if textView.hasExtraCarets { textView.updateCaretIndicators() }
        lineNumbers?.setNeedsRedraw()
        minimap.needsDisplay = true
    }

    /// Finds what can be folded again, with the text as it is.
    private func findFoldingRegions() {
        if let highlighter = shared.highlighter {
            highlighter.highlightNow()
        } else {
            shared.folding.analyzePlainText()
        }
    }

    /// The lines that aren't folded away.
    var visibleLines: VisibleLines {
        let hidden = shared.folding.hidden.map { fold in
            lineNumber(at: fold.location)..<lineNumber(at: NSMaxRange(fold) - 1) + 1
        }
        return VisibleLines(lineCount: lineCount, hidden: hidden)
    }

    // MARK: Wrapping

    /// Wraps lines to the view's width, or lets them run on and scroll sideways.
    /// The wrapped lines' width: the text view's, less the minimap and any overlay scroll bar right of it.
    private func wrapWidth(forViewWidth width: CGFloat) -> CGFloat {
        let reserved = scrollView.reservedRect
        guard !reserved.isEmpty else { return width }
        return max(40, width - (scrollView.contentView.frame.maxX - reserved.minX))
    }


    /// The window or the minimap changed the content's width: the wrapped lines follow, without the
    /// rest of `applyWrapping` (which also scrolls to the cursor).
    @objc private func updateWrapWidth() {
        guard EditorSettings.shared.wrapsLines, let container = textView.textContainer else { return }
        // Before anything moves the view: a shorter text can leave it past its end.
        let place = keepsPlace ? topPlace : nil
        let gutter = scrollView.rulersVisible ? (lineNumbers?.ruleThickness ?? 0) : 0
        let viewWidth = max(0, scrollView.contentView.frame.width - gutter)
        // A new pane opens from no width at all. Laid out in a strip that narrow, a long file took a second, and its
        // height was wrong by far afterwards.
        guard viewWidth >= Self.minimumWrapWidth else { return }
        if abs(textView.frame.width - viewWidth) > 0.5 { textView.frame.size.width = viewWidth }
        // Wrapped text never scrolls sideways, and has no bar to scroll it back: an offset left from while
        // the view was wider (a restored tab scrolled before its width was set) would keep the text's
        // start under the gutter, since narrowing the view doesn't undo it.
        let clip = scrollView.contentView
        if clip.bounds.minX != -clip.contentInsets.left { scrollToLeftEdge(y: clip.bounds.minY) }
        let width = wrapWidth(forViewWidth: viewWidth)
        // Against the width in effect, not the one last set: something can reset it (the lines ran under
        // the minimap again in one window, 0.6.8).
        guard abs(width - container.size.width) > 0.5 else { return }
        if let place { keepPlace(place) }
        container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
        followKeptPlace()
        if awaitsWidth {
            awaitsWidth = false
            DispatchQueue.main.async { [weak self] in
                if let self, view.window != nil { goToPendingPlace(isOpening: true) }
            }
        }
        textView.needsDisplay = true
        lineNumbers?.setNeedsRedraw()
    }

    /// Narrower than any pane stays.
    private static let minimumWrapWidth: CGFloat = 100

    @objc private func applyWrapping() {
        applyScrollBars()
        keepPlace(topPlace)
        // A tab that hasn't been shown has no width yet. Setting one of 0 laid out all of its text, which was most of
        // what a window with many saved tabs took to open (#173); `updateWrapWidth` sets the real one.
        if EditorSettings.shared.wrapsLines, scrollView.contentView.frame.width < Self.minimumWrapWidth {
            textView.isHorizontallyResizable = false
            textView.autoresizingMask = []
            textView.textContainer?.widthTracksTextView = false
            return
        }
        // The gutter floats over the scrolling area, so it isn't counted out of contentSize.
        let gutter = scrollView.rulersVisible ? (lineNumbers?.ruleThickness ?? 0) : 0
        let width = max(0, scrollView.contentView.frame.width - gutter)
        if EditorSettings.shared.wrapsLines {
            textView.isHorizontallyResizable = false
            // Sized here and in updateWrapWidth, not by autoresizing: that stretched it to the clip
            // view's full width, the strip under the gutter included, so a wrapped file could
            // still scroll sideways by the gutter's width.
            textView.autoresizingMask = []
            // The view spans the content; its lines end short of the minimap (updateWrapWidth).
            textView.textContainer?.widthTracksTextView = false
            textView.frame.size.width = width
            textView.textContainer?.containerSize = NSSize(width: wrapWidth(forViewWidth: width), height: .greatestFiniteMagnitude)
            // Back to the left edge if the view had scrolled sideways.
            scrollToLeftEdge(y: scrollView.contentView.bounds.minY)
        } else {
            textView.textContainer?.widthTracksTextView = false
            textView.textContainer?.containerSize = NSSize(width: unwrappedWidth, height: .greatestFiniteMagnitude)
            textView.isHorizontallyResizable = true
            textView.autoresizingMask = []
        }
        textView.sizeToFit()
        textView.needsDisplay = true
        lineNumbers?.setNeedsRedraw()
        followKeptPlace()
    }

    /// The line-number gutter floats over the left edge of the scrolling area, so text
    /// scrolled sideways (wrapping off) would show through it; hide that strip.
    @objc private func updateGutterMask() {
        // Called as the view scrolls.
        finishFoldAnimation()
        // Wrapped text never scrolls sideways, and has no bar to scroll it back with: whatever moved it (a
        // trackpad's sideways drift, AppKit revealing the caret) is undone here, on every scroll, so the
        // start of each line can't stay under the gutter. Scrolling back calls this again.
        let clip = scrollView.contentView
        if EditorSettings.shared.wrapsLines, clip.bounds.minX != -clip.contentInsets.left {
            scrollToLeftEdge(y: clip.bounds.minY)
            if clip.bounds.minX == -clip.contentInsets.left { return }
        }
        let gutter = scrollView.rulersVisible ? (lineNumbers?.ruleThickness ?? 0) : 0
        textView.maskOutGutter(startingAt: scrollView.contentView.bounds.minX + gutter)
    }

    // MARK: Restoring position

    /// A top line to scroll to once the view is on screen (from a restored session).
    private var pendingTopLine: Int?
    /// The top line when the view last left the screen (another tab was shown).
    private var lastTopLine: Int?
    /// A line or a match to go to once the view is on screen.
    private var pendingJump: (() -> Void)?

    /// Starts where another editor on the text is: its selection, and its lines at
    /// the top once this one is shown.
    func adoptPosition(of other: TextController) {
        guard other !== self else { return }
        textView.setSelectedRange(other.textView.selectedRange())
        pendingTopLine = other.savedTopLine
    }

    /// Puts back a saved cursor and scroll position; the scroll waits until the view
    /// is shown.
    func restorePosition(cursor: Int?, topLine: Int?) {
        if let cursor {
            let length = (textView.string as NSString).length
            textView.setSelectedRange(NSRange(location: min(max(cursor, 0), length), length: 0))
        }
        pendingTopLine = topLine
    }

    /// Called when the editor appears in the card.
    func didAppear() {
        goToPendingPlace(isOpening: false)
    }

    /// The pane has no width to show its text in yet: `updateWrapWidth` goes to the place once it has.
    private var awaitsWidth = false

    /// `isOpening`: the pane is still getting wider, so the line is followed there, not laid out for at each width.
    private func goToPendingPlace(isOpening: Bool) {
        guard pendingJump != nil || pendingTopLine != nil else { return }
        if EditorSettings.shared.wrapsLines, scrollView.contentView.frame.width < Self.minimumWrapWidth {
            awaitsWidth = true
            return
        }
        if let jump = pendingJump {
            pendingJump = nil
            settleWidth()
            return land(jump)
        }
        guard let line = pendingTopLine else { return }
        pendingTopLine = nil
        if isOpening {
            keptPlace = Double(line)
            return followKeptPlace()
        }
        settleWidth()
        scroll(toLine: line)
        hold(Double(line))
    }

    /// Wraps the lines at the width they will keep. The minimap's room is otherwise taken a turn later: the lines
    /// wrapped again after the scroll, and a saved tab came back up to a fifth of the file higher at each launch (#101).
    private func settleWidth() {
        view.layoutSubtreeIfNeeded()
        updateWrapWidth()
        // The view is about to go somewhere else.
        stopKeepingPlace()
    }

    /// The place Based last put at the top of the view, and the scroll position that took. While the view is still
    /// there, this is what's at its top. Asking the layout isn't reliable: TextKit drops the lines above the view at
    /// times, a big file's first drawing for one, and then takes their heights from an estimate.
    private var heldPlace: (place: Double, y: CGFloat)?

    private func hold(_ place: Double) {
        // At the end of the text the view stops short of it.
        heldPlace = (scrollY < maxScrollY - 1 ? place : position(atY: scrollY), scrollY)
    }

    private var placeStillHeld: Double? {
        heldPlace.flatMap { abs($0.y - scrollY) < 0.5 ? $0.place : nil }
    }

    // MARK: Keeping the place

    /// What was at the top of the view before the text's width or font began to change, which can take many steps: an
    /// animation, a drag of the window's edge. Wrapped again, the same scroll position shows other text, in a long
    /// Markdown file some hundred lines away (#183).
    private var keptPlace: Double?
    private var keepingEnd: DispatchWorkItem?

    /// At the start of a change, and harmless at each of its steps.
    private func keepPlace(_ place: @autoclosure () -> Double) {
        guard keptPlace == nil, keepsPlace else { return }
        keptPlace = place()
        heldPlace = nil
    }

    /// Not at the top, where there's nothing to keep, nor in a tab that isn't shown: asking it lays its text out.
    private var keepsPlace: Bool { view.window != nil && pendingTopLine == nil && scrollY > 0 }

    /// After each step. To where the line is by the heights known now, as laying out all the text above it at each
    /// step would be slow in a long file; exactly there once no step has come for a moment.
    private func followKeptPlace() {
        guard let keptPlace else { return }
        if let y = estimatedY(atPosition: keptPlace) { setScrollY(y) }
        settleKeptPlace(after: 0.12, looks: 3)
    }

    /// Scrolls exactly to the kept place, then looks at what is drawn there: TextKit may estimate the heights above
    /// again once it draws, and the same scroll position is then other text.
    /// After a `jump`, which was there already, only the looks.
    private func settleKeptPlace(after delay: TimeInterval, looks: Int, isFirst: Bool = true, afterJump: Bool = false) {
        keepingEnd?.cancel()
        let end = DispatchWorkItem { [weak self] in
            guard let self, let place = keptPlace else { return }
            guard view.window != nil else { return stopKeepingPlace() }
            // Nothing drawn there at all: the view is past where the text is now.
            // At the end of the text the view stops short of the place.
            let isAtEnd = scrollY >= maxScrollY - 1
            let isThere = shownPlace.map { abs($0 - place) < 0.05 || (isAtEnd && $0 < place) } ?? false
            if afterJump {
                if !isThere, !jump(toTopPlace: place) { scroll(toTopPlace: place) }
            } else if isFirst || !isThere {
                scroll(toTopPlace: place)
            }
            if looks > 0 { return settleKeptPlace(after: 0.05, looks: looks - 1, isFirst: false, afterJump: afterJump) }
            stopKeepingPlace()
            hold(place)
        }
        keepingEnd = end
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: end)
    }

    /// The place drawn at the top, by the text laid out for the view: asked by its height, TextKit may give another.
    private var shownPlace: Double? {
        guard let layoutManager = textView.textLayoutManager, let contentManager = layoutManager.textContentManager,
              let start = layoutManager.textViewportLayoutController.viewportRange?.location else { return nil }
        let top = scrollY - textView.textContainerOrigin.y
        var place: Double?
        layoutManager.enumerateTextLayoutFragments(from: start, options: []) { fragment in
            let frame = fragment.layoutFragmentFrame
            guard frame.maxY > top + 0.5 else { return true }
            let line = lineNumber(at: contentManager.offset(from: layoutManager.documentRange.location, to: fragment.rangeInElement.location))
            place = Double(line) + (frame.height > 0 ? Double(min(max((top - frame.minY) / frame.height, 0), 1)) : 0)
            return false
        }
        return place
    }

    /// The view was scrolled, or the text edited, meanwhile: it stays where that took it.
    func stopKeepingPlace() {
        keepingEnd?.cancel()
        keepingEnd = nil
        keptPlace = nil
    }

    /// Where a place is by the heights known now. TextKit lays out only its surroundings, and the text above keeps
    /// heights that are estimates; before it has, it says 0.
    private func estimatedY(atPosition position: Double) -> CGFloat? {
        guard position >= 1, let layoutManager = textView.textLayoutManager,
              let contentManager = layoutManager.textContentManager,
              let location = contentManager.location(
                  layoutManager.documentRange.location,
                  offsetBy: shared.folding.visibleOffset(for: offset(ofLine: min(Int(position), lineCount)))) else { return nil }
        let y = layoutManager.textViewportLayoutController.relocateViewport(to: location)
        let height = layoutManager.textLayoutFragment(for: location)?.layoutFragmentFrame.height ?? 0
        return textView.textContainerOrigin.y + y + height * (position - position.rounded(.down))
    }

    /// Runs `jump`, which goes to a place in the text, once the view is on screen:
    /// it may be about to take over from the preview. Any saved place gives way.
    private func jumpWhenShown(_ jump: @escaping () -> Void) {
        pendingTopLine = nil
        guard view.window != nil else { return pendingJump = jump }
        settleWidth()
        land(jump)
    }

    /// Makes a jump, then looks a few times whether the view still shows where it went: TextKit may take the heights
    /// above from other estimates once it draws, and the text moves away under the view (#185).
    private func land(_ jump: () -> Void) {
        jump()
        hold(position(atY: scrollY))
        guard let place = keptPlace ?? shownPlace, place > 1 else { return }
        keptPlace = place
        settleKeptPlace(after: 0.02, looks: 3, isFirst: false, afterJump: true)
    }

    /// Called just before another tab's editor, or a preview, replaces this one.
    func willDisappear() {
        lastTopLine = topVisibleLine()
    }

    /// The top line to save, whether or not the editor is on screen.
    var savedTopLine: Int {
        if let pendingTopLine { return pendingTopLine }
        if scrollView.window == nil { return lastTopLine ?? 1 }
        return topVisibleLine()
    }

    var cursorLocation: Int {
        textView.selectedRange().location
    }

    // MARK: Navigation

    /// Moves the cursor to the start of the 1-based `line`.
    func goToLine(_ line: Int) {
        guard let lineNumbers else { return }
        jumpWhenShown { [weak self] in
            self?.textView.placeCursor(at: lineNumbers.offset(ofLine: line))
            self?.focus()
        }
    }

    /// Moves the cursor to the 1-based `line` and scrolls it to the top of the editor,
    /// with what it begins under it.
    func goToSection(atLine line: Int, takesFocus: Bool = true) {
        jumpWhenShown { [weak self] in
            guard let self else { return }
            // Opens any fold the line is in.
            textView.setSelectedRange(NSRange(location: offset(ofLine: line), length: 0))
            let place = Double(line)
            if !jump(toTopPlace: place) { scroll(toTopPlace: place) }
            scrollToLeftEdge(y: scrollY)
            if takesFocus { focus() }
            // Here, not where a jump that failed has ended.
            keptPlace = place
        }
    }

    /// Selects `range` (a search match) and scrolls to it.
    func reveal(_ range: NSRange) {
        jumpWhenShown { [weak self] in
            self?.textView.reveal(range)
            self?.focus()
        }
    }

    var lineCount: Int { lineNumbers?.lineCount ?? 1 }

    /// The 1-based line containing the UTF-16 `offset`.
    func lineNumber(at offset: Int) -> Int { lineNumbers?.lineNumber(at: offset) ?? 1 }

    /// Where the 1-based `line` starts.
    func offset(ofLine line: Int) -> Int { lineNumbers?.offset(ofLine: line) ?? 0 }

    // MARK: Scrolling (for the minimap)

    var scrollY: CGFloat { scrollView.contentView.bounds.minY }

    var maxScrollY: CGFloat {
        max(0, textView.frame.height - scrollView.contentView.bounds.height)
    }

    /// 0 at the top, 1 scrolled to the bottom.
    var scrollFraction: CGFloat {
        maxScrollY > 0 ? min(max(scrollY / maxScrollY, 0), 1) : 0
    }

    /// Scrolls vertically, keeping any sideways scroll.
    func setScrollY(_ y: CGFloat) {
        let clipView = scrollView.contentView
        clipView.scroll(to: NSPoint(x: clipView.bounds.minX, y: min(max(y, 0), maxScrollY)))
        scrollView.reflectScrolledClipView(clipView)
    }

    /// The 1-based lines at least partly on screen.
    func visibleLineRange() -> ClosedRange<Int> {
        guard let layoutManager = textView.textLayoutManager,
              let contentManager = layoutManager.textContentManager else { return 1...1 }
        let origin = textView.textContainerOrigin
        let visible = textView.visibleRect
        let documentStart = layoutManager.documentRange.location
        func line(atY y: CGFloat) -> Int? {
            guard let fragment = layoutManager.textLayoutFragment(for: CGPoint(x: 0, y: max(0, y - origin.y))) else { return nil }
            // A layout fragment is one paragraph, so one logical line however it wraps.
            return lineNumber(at: contentManager.offset(from: documentStart, to: fragment.rangeInElement.location))
        }
        let first = line(atY: visible.minY + 1) ?? 1
        let last = line(atY: visible.maxY - 1) ?? lineCount
        return first...max(first, last)
    }

    /// Scrolls so the 1-based `line` is in the middle of the editor.
    func center(line: Int) {
        stopKeepingPlace()
        guard let layoutManager = textView.textLayoutManager,
              let contentManager = layoutManager.textContentManager,
              let location = contentManager.location(layoutManager.documentRange.location, offsetBy: shared.folding.visibleOffset(for: offset(ofLine: line))),
              let range = NSTextRange(location: layoutManager.documentRange.location, end: location) else { return }
        layoutManager.ensureLayout(for: range)
        guard let fragment = layoutManager.textLayoutFragment(for: location) else { return }
        let frame = fragment.layoutFragmentFrame
        let midY = frame.minY + textView.textContainerOrigin.y + min(frame.height, 20) / 2
        setScrollY(midY - scrollView.contentView.bounds.height / 2)
    }

    // MARK: Scrolling with the preview

    /// How far the editor is scrolled, as a place in the text that the preview beside
    /// it can go to: see `PreviewScrollSync`. `nil` when all of the text fits.
    var syncPosition: Double? {
        guard maxScrollY > 0 else { return nil }
        let height = scrollView.contentView.bounds.height
        let end = Double(PreviewScrollSync.end(lineCount: lineCount))
        // The place that is as far down the view as it is down the text.
        var low = 0.0, high = 1.0
        for _ in 0..<16 {
            let middle = (low + high) / 2
            if position(atY: scrollY + height * middle) / end > middle { low = middle } else { high = middle }
        }
        return position(atY: scrollY + height * high)
    }

    /// Scrolls to a `syncPosition` the preview has gone to.
    func scroll(toSyncPosition position: Double) {
        scrollUntilSettled { [self] in
            y(atPosition: position) - scrollView.contentView.bounds.height * position / Double(PreviewScrollSync.end(lineCount: lineCount))
        }
    }

    /// Scrolls to the height `target` gives. Text that hasn't been laid out has an
    /// estimated height, and so has all that's under it: showing it there moves the
    /// lines, and the view takes its new height only later. So it takes a few tries.
    private func scrollUntilSettled(_ target: () -> CGFloat) {
        for _ in 0..<4 {
            if target() > maxScrollY - 1 { textView.sizeToFit() }
            setScrollY(target())
            if abs(min(max(target(), 0), maxScrollY) - scrollY) < 1 { return }
        }
    }

    /// The place at the top of the view. Unlike the scroll position, it's still the same
    /// text once the lines have wrapped to another width.
    var topPlace: Double {
        // The editor may be on its way to a line, as when it joins the preview.
        pendingTopLine.map(Double.init) ?? keptPlace ?? placeStillHeld ?? position(atY: scrollY)
    }

    func scroll(toTopPlace place: Double) {
        scrollUntilSettled { y(atPosition: place) }
    }

    /// Goes to a place without laying out all the text above it, which takes a second in a Markdown file of 3,000 lines,
    /// and again at each jump: TextKit drops that layout once it draws the view somewhere else (#173). Each try asks
    /// TextKit anew: scrolled by the few points it was off, it lays out everything above after all. Returns whether the
    /// place is then the one drawn at the top; never in the last screen, where no line but one comes to the top.
    private func jump(toTopPlace place: Double) -> Bool {
        for _ in 0..<8 {
            guard let y = estimatedY(atPosition: place), y < maxScrollY else { return false }
            setScrollY(y)
            textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
            if let shownPlace, abs(shownPlace - place) < 0.05 { return true }
        }
        return false
    }

    /// The place to go back to when the text from `offset` on loses its layout; `nil` when that is all below the top
    /// of the view, which then stays where it is. A big file gets its colors after it's shown, by when it may have
    /// gone to a line: the text above went back to estimated heights, and the view was left hundreds of lines off.
    private func placeMoved(byLayoutFrom offset: Int) -> Double? {
        guard view.window != nil, pendingTopLine == nil, scrollY > 0 else { return nil }
        let place = topPlace
        return offset < self.offset(ofLine: max(Int(place), 1)) ? place : nil
    }

    /// The place at a height in the text view: a line and how far through it.
    private func position(atY y: CGFloat) -> Double {
        let top = textView.textContainerOrigin.y
        if y < top { return Double(max(y, 0) / top) }
        guard let layoutManager = textView.textLayoutManager,
              let contentManager = layoutManager.textContentManager else { return 0 }
        let last = lastLineMinY
        if y >= last {
            let rest = textView.frame.height - last
            return Double(lineCount) + (rest > 0 ? 2 * Double(min((y - last) / rest, 1)) : 0)
        }
        guard let fragment = layoutManager.textLayoutFragment(for: CGPoint(x: 0, y: y - top)) else { return Double(lineCount) }
        // A layout fragment is one paragraph, so one logical line however it wraps.
        let line = lineNumber(at: contentManager.offset(from: layoutManager.documentRange.location, to: fragment.rangeInElement.location))
        let frame = fragment.layoutFragmentFrame.offsetBy(dx: 0, dy: top)
        return Double(line) + (frame.height > 0 ? Double(min((y - frame.minY) / frame.height, 1)) : 0)
    }

    /// The reverse, laying out the text down to there.
    private func y(atPosition position: Double) -> CGFloat {
        let top = textView.textContainerOrigin.y
        if position < 1 { return top * max(position, 0) }
        guard let layoutManager = textView.textLayoutManager,
              let contentManager = layoutManager.textContentManager else { return 0 }
        let start = layoutManager.documentRange.location
        let line = min(Int(position), lineCount)
        guard let location = contentManager.location(start, offsetBy: shared.folding.visibleOffset(for: offset(ofLine: line))),
              let range = NSTextRange(location: start, end: location) else { return 0 }
        layoutManager.ensureLayout(for: range)
        if line == lineCount {
            let last = lastLineMinY
            return last + (textView.frame.height - last) * min((position - Double(line)) / 2, 1)
        }
        guard let frame = layoutManager.textLayoutFragment(for: location)?.layoutFragmentFrame else { return 0 }
        return top + frame.minY + frame.height * (position - Double(line))
    }

    /// Where the last line starts. It counts for the margin under it too, up to
    /// `PreviewScrollSync.end(lineCount:)`, as the last block of the preview does.
    private var lastLineMinY: CGFloat {
        guard let layoutManager = textView.textLayoutManager,
              let contentManager = layoutManager.textContentManager else { return 0 }
        let offset = shared.folding.visibleOffset(for: offset(ofLine: lineCount))
        let location = contentManager.location(layoutManager.documentRange.location, offsetBy: offset)
        // The empty line after a last line break has no fragment of its own.
        let minY = location.flatMap { layoutManager.textLayoutFragment(for: $0) }?.layoutFragmentFrame.minY
            ?? layoutManager.usageBoundsForTextContainer.maxY
        return minY + textView.textContainerOrigin.y
    }

    private func focus() {
        textView.window?.makeFirstResponder(textView)
    }

    // MARK: Status

    private var isStatusUpdateScheduled = false

    /// Coalesced, so a burst of edits or selection changes updates the status bar once.
    private func scheduleStatusUpdate() {
        guard !isStatusUpdateScheduled else { return }
        isStatusUpdateScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.isStatusUpdateScheduled = false
            self?.updateStatus()
        }
    }

    func updateStatus() {
        // The status bar shows the editor of the pane in use.
        guard let buffer, let lineNumbers, buffer.textController === self else { return }
        let selection = textView.selectedRange()
        let status = EditorBuffer.CursorStatus(
            line: lineNumbers.lineNumber(at: selection.location),
            column: textView.visualColumn(at: selection.location) + 1,
            selectedLength: selection.length
        )
        if buffer.cursor != status { buffer.cursor = status }
        let indentation = textView.indentation
        if buffer.indentation != indentation { buffer.indentation = indentation }
    }

    private static func font(ofSize size: CGFloat) -> NSFont {
        EditorSettings.shared.editorFont(ofSize: size)
    }

    private static let lineHeightMultiple: CGFloat = 1.15

    /// How tall a line of text in `font` is in the editor, for views that show
    /// code beside it.
    static func lineHeight(of font: NSFont) -> CGFloat {
        EditorSettings.shared.editorLineHeight(for: font) * lineHeightMultiple
    }

    /// Line spacing, plus tab stops every `EditorTextView.tabWidth` columns of the
    /// monospaced font, so tabs line up with space indentation and the indent guides.
    private func applyParagraphStyle(for font: NSFont) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = Self.lineHeightMultiple
        paragraph.minimumLineHeight = Self.lineHeight(of: font)
        paragraph.tabStops = []
        paragraph.defaultTabInterval = (" " as NSString).size(withAttributes: [.font: font]).width
            * CGFloat(EditorTextView.tabWidth)
        textView.defaultParagraphStyle = paragraph
        textView.typingAttributes[.paragraphStyle] = paragraph
        if let storage = textView.textStorage {
            // Directly on the storage, so it isn't an undoable edit.
            storage.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: storage.length))
        }
    }

    /// Restyles the text in place; this doesn't touch undo or mark the file dirty.
    @objc private func fontSizeDidChange() {
        // Every editor on the text: the first to change the font takes the others' layout with it.
        for editor in shared.editors.allObjects { editor.keepPlace(editor.topPlace) }
        let size = EditorSettings.shared.fontSize
        let font = Self.font(ofSize: size)
        textView.font = font
        textView.typingAttributes[.font] = font
        applyThemeColors()
        applyParagraphStyle(for: font)
        lineNumbers?.setEditorFontSize(size)
        // The column limit with wrapping off is in the font's widths.
        if !EditorSettings.shared.wrapsLines {
            textView.textContainer?.containerSize.width = unwrappedWidth
        }
        textView.needsDisplay = true
        followKeptPlace()
    }

    /// Lines longer than this many columns wrap even with wrapping off. TextKit 2
    /// works out a row's caret positions across the whole row on each keystroke,
    /// so a minified file's one-row megabyte took seconds a key; VS Code stops
    /// rendering lines at the same length.
    static let maxUnwrappedColumns = 10_000

    /// The text container's width with wrapping off: wide enough for
    /// `maxUnwrappedColumns` columns of the editor font.
    private var unwrappedWidth: CGFloat {
        let font = textView.font ?? Self.font(ofSize: EditorSettings.shared.fontSize)
        let column = (" " as NSString).size(withAttributes: [.font: font]).width
        let padding = 2 * (textView.textContainer?.lineFragmentPadding ?? 0)
        return (CGFloat(Self.maxUnwrappedColumns) * column + padding).rounded(.up)
    }

    /// Font family, tab width, line numbers or indent guides changed in Settings.
    @objc private func syntaxThemeDidChange() {
        applyThemeColors()
        // Once for the text, not once for each editor on it. Plain text has no highlighter: all of it is the
        // theme's plain color.
        guard isFirst else { return }
        if let highlighter = shared.highlighter {
            highlighter.highlightNow()
        } else {
            textView.textColor = EditorSettings.shared.syntaxTheme.plainColor
        }
    }

    /// Typed text and the cursor in the theme's text color until highlighting colors them.
    /// The trackpad and wheel scroll with the bars hidden too.
    private func applyScrollBars() {
        let settings = EditorSettings.shared
        let shows = settings.showsScrollBars
        if scrollView.hasVerticalScroller != shows { scrollView.hasVerticalScroller = shows }
        // Wrapped text has nothing to scroll sideways to; a bar there would only promise it.
        let horizontal = shows && !settings.wrapsLines
        if scrollView.hasHorizontalScroller != horizontal { scrollView.hasHorizontalScroller = horizontal }
    }

    private func applyThemeColors() {
        let text = EditorSettings.shared.syntaxTheme.plainColor
        textView.typingAttributes[.foregroundColor] = text
        textView.insertionPointColor = CursorSettings.shared.color(theme: text)
        cursor.themeDidChange()
    }

    @objc private func settingsDidChange() {
        let settings = EditorSettings.shared
        fontSizeDidChange()
        textView.showsIndentGuides = settings.showsIndentGuides
        textView.showsInvisibles = settings.showsInvisibles
        textView.rulers = settings.rulers
        applyScrollBars()
        // A new tab width changes the width of tab indentation.
        textView.redetectIndentation()
        if let lineNumbers, lineNumbers.showsNumbers != settings.showsLineNumbers
            || lineNumbers.showsRibbon != settings.showsFoldingRibbon {
            lineNumbers.showsNumbers = settings.showsLineNumbers
            lineNumbers.showsRibbon = settings.showsFoldingRibbon
            scrollView.rulersVisible = settings.showsLineNumbers || settings.showsFoldingRibbon
            applyWrapping()
        }
        // Once for the text: the first editor to get here does it.
        if shared.folding.isEnabled != settings.showsFoldingRibbon {
            shared.folding.isEnabled = settings.showsFoldingRibbon
            // Without the ribbon nothing would show what's folded, or open it.
            if !settings.showsFoldingRibbon { shared.folding.unfoldAll() }
            findFoldingRegions()
        }
        if view.showsMinimap != settings.showsMinimap {
            view.showsMinimap = settings.showsMinimap
            // The text's width changed; rewrap and keep the cursor in view.
            view.layoutSubtreeIfNeeded()
            applyWrapping()
        }
        minimap.needsDisplay = true
        updateGutterMask()
        scheduleStatusUpdate()
    }

    func textDidChange(_ notification: Notification) {
        isMakingEdit = false
        shared.replacements = []
        shared.folding.layOut()
        if let highlighter = shared.highlighter {
            highlighter.textDidChange()
        } else {
            shared.folding.analyzePlainText(after: .milliseconds(120))
        }
        // The file's other editors have the new text too.
        for editor in shared.editors.allObjects {
            editor.lineNumbers?.textDidChange()
            editor.find.textDidChange()
            editor.finishFoldAnimation()
            if editor !== self { editor.textView.needsDisplay = true }
            editor.returnToLandmark()
        }
        cursor.caretDidMove()
        buffer?.textRevision &+= 1
        if !isReplacingText {
            buffer?.textDidChange(to: textView.string as NSString)
        }
        buffer?.textDidChange()
        scheduleStatusUpdate()
    }

    // MARK: Edits made in another editor

    /// The line at the top of this view, to be found again after an edit that isn't typed in it: the file changed on
    /// disk, the other pane's edit. With it, how far through the line the view starts (#184).
    private var landmark: (line: LineText.Landmark, through: Double)?

    /// Before such an edit, while the text and its layout are still the old ones.
    private func setLandmark() {
        landmark = nil
        guard keepsPlace else { return }
        let place = topPlace
        guard place >= 1, Int(place) <= lineCount else { return }
        let line = Int(place)
        landmark = (LineText.Landmark(offset: offset(ofLine: line), in: textView.string as NSString), place - Double(line))
    }

    /// Once the text and its lines are the new ones.
    private func returnToLandmark() {
        guard let landmark else { return }
        self.landmark = nil
        keepPlace(Double(lineNumber(at: landmark.line.offset)) + landmark.through)
        followKeptPlace()
    }

    /// Undo and redo made in the other pane.
    @objc private func undoManagerWillChange() {
        guard view.window != nil, textView.window?.firstResponder !== textView else { return }
        setLandmark()
    }

    /// Whether the edit being made to the text is this editor's own.
    private var isMakingEdit = false
    /// Where the selection goes once an edit made elsewhere is through.
    private var movedSelection: NSRange?

    func textView(_ textView: NSTextView, shouldChangeTextInRanges affectedRanges: [NSValue], replacementStrings: [String]?) -> Bool {
        isMakingEdit = true
        var replacements: [LineText.Replacement] = []
        if affectedRanges.count > 1, let replacementStrings, replacementStrings.count == affectedRanges.count {
            replacements = zip(affectedRanges, replacementStrings)
                .map { LineText.Replacement(range: $0.rangeValue, length: ($1 as NSString).length) }
                .sorted { $0.range.location < $1.range.location }
        }
        shared.replacements = replacements
        if !isReplacingText {
            for editor in shared.editors.allObjects where editor !== self { editor.setLandmark() }
        }
        // An edit is over within the event that makes it, whether or not it got as
        // far as `textDidChange`.
        DispatchQueue.main.async { [weak self] in
            self?.isMakingEdit = false
            self?.shared.replacements = []
        }
        return true
    }

    /// Says what the text change about to happen replaces. Undo and redo don't ask `shouldChangeText`.
    func announce(_ replacements: [LineText.Replacement]) {
        shared.replacements = replacements
    }

    /// The text changed under this editor: another pane's editor made the edit. The
    /// selection here stays on the text it was on, moving with what was put in or
    /// taken out before it.
    @objc private func storageWillProcessEditing(_ notification: Notification) {
        if (notification.object as? NSTextStorage)?.editedMask.contains(.editedCharacters) == true {
            heldPlace = nil
            stopKeepingPlace()
            if let storage = notification.object as? NSTextStorage, let line = landmark?.line {
                let edited = storage.editedRange
                landmark?.line.offset = line.offset(
                    replacing: NSRange(location: edited.location, length: edited.length - storage.changeInLength),
                    with: edited.length, in: storage.mutableString)
            }
        }
        guard !isMakingEdit, let storage = notification.object as? NSTextStorage,
              storage.editedMask.contains(.editedCharacters) else { return }
        // Its carets would be on the wrong text.
        textView.removeExtraCarets()
        let edited = storage.editedRange
        let before = NSRange(location: edited.location, length: edited.length - storage.changeInLength)
        // Each replacement by itself when they are known; else the span, as one.
        var replacements = shared.replacements
        if !LineText.make(replacements, changing: before, by: storage.changeInLength) {
            replacements = [LineText.Replacement(range: before, length: edited.length)]
        }
        let isFirstEdit = movedSelection == nil
        movedSelection = LineText.moved(movedSelection ?? textView.selectedRange(), through: replacements)
        guard isFirstEdit else { return }
        // After the edit, which the text view isn't ready to be asked about yet.
        DispatchQueue.main.async { [weak self] in
            guard let self, let selection = self.movedSelection else { return }
            self.movedSelection = nil
            let text = self.textView.string as NSString
            // A caret kept at its offset into replaced text can fall between CR and LF or inside a surrogate pair:
            // the start goes back to its character's start, the end on to its character's end.
            func snapped(_ position: Int, forward: Bool) -> Int {
                guard position > 0, position < text.length else { return min(position, text.length) }
                let character = text.rangeOfComposedCharacterSequence(at: position)
                guard character.location < position else { return position }
                return forward ? NSMaxRange(character) : character.location
            }
            let location = snapped(selection.location, forward: false)
            let end = selection.length == 0 ? location : max(snapped(NSMaxRange(selection), forward: true), location)
            let range = NSRange(location: location, length: end - location)
            if self.textView.selectedRange() != range { self.textView.setSelectedRange(range) }
        }
    }

    private var isReplacingText = false

    /// Swaps in new text (the file as changed on disk) as one undoable edit that
    /// leaves the buffer clean. Only the differing middle is replaced, so the
    /// selection and scroll position stay put when the change is elsewhere.
    /// Returns whether the text changed, which then is one more step in the undo history.
    @discardableResult
    func replaceText(with newText: String, actionName: String = "Revert") -> Bool {
        let old = textView.string as NSString
        let new = newText as NSString
        let shared = min(old.length, new.length)
        var prefix = 0
        while prefix < shared, old.character(at: prefix) == new.character(at: prefix) { prefix += 1 }
        // Don't cut a surrogate pair in half.
        if prefix > 0, prefix < shared, UTF16.isLeadSurrogate(old.character(at: prefix - 1)) { prefix -= 1 }
        var suffix = 0
        while suffix < shared - prefix,
              old.character(at: old.length - 1 - suffix) == new.character(at: new.length - 1 - suffix) { suffix += 1 }
        if suffix > 0, suffix < shared - prefix, UTF16.isTrailSurrogate(old.character(at: old.length - suffix)) { suffix -= 1 }

        let range = NSRange(location: prefix, length: old.length - prefix - suffix)
        let replacement = new.substring(with: NSRange(location: prefix, length: new.length - prefix - suffix))
        guard range.length > 0 || !replacement.isEmpty else { return false }
        if self.shared.undoBudget.isSpent(byReplacing: range.length, with: (replacement as NSString).length) {
            self.shared.undoManager.removeAllActions()
        }

        isReplacingText = true
        defer { isReplacingText = false }
        for editor in self.shared.editors.allObjects {
            editor.textView.redetectIndentation()
            editor.setLandmark()
        }
        guard textView.shouldChangeText(in: range, replacementString: replacement) else { return false }
        textView.replaceCharacters(in: range, with: replacement)
        textView.didChangeText()
        textView.undoManager?.setActionName(actionName)
        return true
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        shared.folding.reveal(textView.selectedRange())
        cursor.caretDidMove()
        lineNumbers?.setNeedsRedraw()
        scheduleStatusUpdate()
    }

    // MARK: Lines (shared with the preview)

    /// The 1-based line shown at the top of the editor.
    func topVisibleLine() -> Int {
        if let place = keptPlace ?? placeStillHeld { return max(Int(place), 1) }
        guard let layoutManager = textView.textLayoutManager,
              let contentManager = layoutManager.textContentManager else { return 1 }
        // A point into the view, so pixel rounding at a line boundary doesn't pick the
        // line above.
        let y = max(0, textView.visibleRect.minY - textView.textContainerOrigin.y + 1)
        guard let fragment = layoutManager.textLayoutFragment(for: CGPoint(x: 0, y: y)) else { return 1 }
        let offset = contentManager.offset(from: layoutManager.documentRange.location, to: fragment.rangeInElement.location)
        let text = textView.string as NSString
        var line = 1
        var index = 0
        while index < min(offset, text.length) {
            let range = text.lineRange(for: NSRange(location: index, length: 0))
            guard NSMaxRange(range) <= offset else { break }
            line += 1
            index = NSMaxRange(range)
        }
        return line
    }

    /// Scrolls so `line` (1-based) is at the top.
    func scroll(toLine line: Int) {
        let text = textView.string as NSString
        var offset = 0
        var current = 1
        while current < line, offset < text.length {
            offset = NSMaxRange(text.lineRange(for: NSRange(location: offset, length: 0)))
            current += 1
        }
        offset = shared.folding.visibleOffset(for: offset)
        guard let layoutManager = textView.textLayoutManager,
              let contentManager = layoutManager.textContentManager,
              let location = contentManager.location(layoutManager.documentRange.location, offsetBy: offset),
              let range = NSTextRange(location: layoutManager.documentRange.location, end: location) else { return }
        layoutManager.ensureLayout(for: range)
        if let fragment = layoutManager.textLayoutFragment(for: location) {
            // Fragment frames don't include the text container's inset; the view does.
            // Matches `topVisibleLine()`, so saving and restoring doesn't drift.
            scrollToLeftEdge(y: fragment.layoutFragmentFrame.minY + textView.textContainerOrigin.y)
        }
    }

    /// Scrolls to `y` with the text's start in view. The gutter floats over the clip view, which is inset by its
    /// width, so the left edge is at minus that inset, not at 0: x = 0 puts the first characters under the
    /// gutter, and they stay there once wrapping narrows the view (windows reopened after an update, 0.7.2).
    private func scrollToLeftEdge(y: CGFloat) {
        let clip = scrollView.contentView
        let wanted = NSRect(origin: NSPoint(x: -clip.contentInsets.left, y: y), size: clip.bounds.size)
        clip.scroll(to: clip.constrainBoundsRect(wanted).origin)
        scrollView.reflectScrolledClipView(clip)
    }
}

/// Hosts whichever buffer's scroll view is active.
struct TextViewHost: NSViewRepresentable {
    let controller: TextController
    /// Whether the editor takes the keyboard when it's put in the card. Not in a
    /// pane that isn't the focused one: its tabs change without the cursor leaving
    /// the pane being typed in.
    var takesFocus = true
    /// Whether this card is still the one showing the editor. A pane on its way
    /// out can be updated once more with the editor it had, after the pane that
    /// took the tab over has it: it mustn't take the view back.
    var isCurrent: () -> Bool = { true }
    /// Where something floats over the text (the status bar), in the card's own
    /// space: the pointer stays an arrow there, as over any button.
    var arrowCursorPlace: FloatingPlace?

    func makeNSView(context: Context) -> HostView {
        HostView()
    }

    func updateNSView(_ nsView: HostView, context: Context) {
        guard isCurrent() else { return }
        nsView.show(controller, takesFocus: takesFocus)
        controller.view.arrowCursorPlace = arrowCursorPlace
    }

    final class HostView: NSView {
        private weak var current: TextController?

        func show(_ controller: TextController, takesFocus: Bool) {
            // A tab moved to another pane takes its view along, and brings it back
            // if it returns: the view being elsewhere means it has to be put here.
            guard current !== controller || controller.view.superview !== self else { return }
            // Only a view that's still here is this host's to take out.
            if let current, current !== controller, current.view.superview === self {
                current.willDisappear()
                current.view.removeFromSuperview()
            }
            let editorView = controller.view
            editorView.frame = bounds
            editorView.autoresizingMask = [.width, .height]
            addSubview(editorView)
            // Sized now, so that a line gone to before the next layout pass is scrolled to.
            if window != nil { editorView.layoutSubtreeIfNeeded() }
            current = controller
            DispatchQueue.main.async { [weak self] in
                if takesFocus { self?.focus(controller) }
                // Before then an editor that hasn't been shown has no size to scroll in.
                if self?.window != nil { controller.didAppear() }
            }
        }

        /// The editor that takes the keyboard once this view is in a window: a new
        /// pane's host is asked to show its editor before it gets there.
        private weak var awaitingFocus: TextController?

        private func focus(_ controller: TextController) {
            if let window {
                if EditorFocus.mayTake(in: window) { window.makeFirstResponder(controller.textView) }
            } else {
                awaitingFocus = controller
            }
        }

        /// A preview takes the whole card, and this view with the editor out of it.
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            guard window != nil, newWindow == nil, let current, current.view.superview === self else { return }
            current.willDisappear()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            // Once the view has been laid out there.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil, let current, current.view.superview === self else { return }
                current.didAppear()
            }
            guard let controller = awaitingFocus else { return }
            awaitingFocus = nil
            // Only if it's still the editor this host shows.
            if controller === current, controller.view.superview === self, EditorFocus.mayTake(in: window) {
                window.makeFirstResponder(controller.textView)
            }
        }
    }
}

/// A scroll bar with no track and a translucent knob, so the editor (and its glass) shows through it,
/// in either of macOS's scroll bar styles.
final class TranslucentScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}

    override func drawKnob() {
        let knob = rect(for: .knob)
        guard !knob.isEmpty else { return }
        let isVertical = bounds.height > bounds.width
        let thickness = min(knob.width, knob.height) * 0.5
        var bar = knob
        if isVertical {
            bar = NSRect(x: knob.midX - thickness / 2, y: knob.minY + 2, width: thickness, height: max(0, knob.height - 4))
        } else {
            bar = NSRect(x: knob.minX + 2, y: knob.midY - thickness / 2, width: max(0, knob.width - 4), height: thickness)
        }
        NSColor.labelColor.withAlphaComponent(0.22).setFill()
        NSBezierPath(roundedRect: bar, xRadius: thickness / 2, yRadius: thickness / 2).fill()
    }
}

/// The editor's scroll view. The find bar floats over the top of the text and insets
/// it, but AppKit leaves the scroll position alone, so opening the bar at the top of a
/// file would cover the first line. Text within a bar's height of the top moves with
/// the bar instead; further down, the view stays where it is.
final class EditorScrollView: NSScrollView {
    /// Room kept for the minimap inside the scroll view, as in VS Code: between the text and the
    /// vertical scroll bar, which stays at the far right. The horizontal scroll bar runs under
    /// the text only.
    var reservedTrailingWidth: CGFloat = 0 {
        didSet { if reservedTrailingWidth != oldValue { tile() } }
    }
    /// Where the minimap goes, in this view's coordinates, after each tiling.
    private(set) var reservedRect: NSRect = .zero
    var onTile: (() -> Void)?
    var onUserScroll: (() -> Void)?

    override func scrollWheel(with event: NSEvent) {
        onUserScroll?()
        super.scrollWheel(with: event)
    }

    /// How far the text was scrolled sideways when a live resize of the window began.
    private var sidewaysBeforeLiveResize: CGFloat?

    override func viewWillStartLiveResize() {
        super.viewWillStartLiveResize()
        sidewaysBeforeLiveResize = contentView.bounds.minX
    }

    /// Releasing the window's edge after making it narrower than the longest line scrolled the text
    /// sideways to its far end, its first characters under the gutter (seen in 0.11.3); what moves it
    /// wasn't found offscreen. Resizing never scrolls sideways, so the text goes back to where it was,
    /// now and a turn later, and the log says when it had to.
    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        guard let x = sidewaysBeforeLiveResize else { return }
        sidewaysBeforeLiveResize = nil
        restoreSideways(to: x)
        DispatchQueue.main.async { [weak self] in self?.restoreSideways(to: x) }
    }

    private func restoreSideways(to x: CGFloat) {
        let clip = contentView
        guard abs(clip.bounds.minX - x) > 0.5 else { return }
        let wanted = NSRect(origin: NSPoint(x: x, y: clip.bounds.minY), size: clip.bounds.size)
        let origin = clip.constrainBoundsRect(wanted).origin
        guard abs(origin.x - clip.bounds.minX) > 0.5 else { return }
        Self.log.notice("""
            live resize moved the text sideways from \(x, privacy: .public) to \(clip.bounds.minX, privacy: .public) \
            (inset \(clip.contentInsets.left, privacy: .public), clip \(clip.bounds.width, privacy: .public), \
            text \(self.documentView?.frame.width ?? 0, privacy: .public)); put back
            """)
        clip.scroll(to: origin)
        reflectScrolledClipView(clip)
    }

    private static let log = Logger(subsystem: "ac.based", category: "editor")

    override func tile() {
        // The left edge is at minus the gutter's width (see `TextController.scrollToLeftEdge`). A view scrolled
        // there before the gutter had its width (a new split pane, scrolled to its line as it appears) sat at
        // x = 0 once the gutter came, its first characters under it (seen in 0.19.0). At the edge before, at the
        // edge after.
        let clip = contentView
        let insetBefore = clip.contentInsets.left
        let wasAtLeftEdge = abs(clip.bounds.minX + insetBefore) < 0.5
        // The content view keeps the size the scroll view gives it: narrowing it here fought every
        // tiling (scrolling tiles too), rewrapping the text twice and making the view jump. The text
        // wraps short of the minimap instead (TextController.wrapWidth).
        super.tile()
        let inset = clip.contentInsets.left
        if wasAtLeftEdge, abs(inset - insetBefore) > 0.5, abs(clip.bounds.minX + inset) > 0.5 {
            let wanted = NSRect(origin: NSPoint(x: -inset, y: clip.bounds.minY), size: clip.bounds.size)
            clip.scroll(to: clip.constrainBoundsRect(wanted).origin)
            reflectScrolledClipView(clip)
        }
        let content = contentView.frame
        // Left of the vertical scroll bar wherever it really is (its frame), with a gap for an overlay bar
        // growing under the pointer. Not from `scrollerStyle`: on one Mac it didn't match the bar on
        // screen (0.6.6 still drew the minimap under it).
        // Always at least an overlay bar's room from the right edge too, for a hidden bar whose frame
        // may be stale or empty.
        var end = min(content.maxX, bounds.maxX - 22)
        if let bar = verticalScroller, hasVerticalScroller, !bar.isHidden, bar.frame.width > 0,
           bar.frame.minX > content.minX + reservedTrailingWidth {
            end = min(end, bar.frame.minX - 6)
        }
        reservedRect = reservedTrailingWidth > 0
            ? NSRect(x: end - reservedTrailingWidth, y: content.minY, width: reservedTrailingWidth, height: content.height)
            : .zero
        // The horizontal bar keeps the full width the scroll view gives it, under the minimap as the text
        // is. Cut short at the minimap, its knob (sized for the full width) filled the shortened bar and
        // the rest looked like track that couldn't be scrolled into (seen in 0.6.9).
        onTile?()
    }

    /// How far what floats over the editor's corner (the status bar, the find widget) keeps from the right
    /// and bottom edges: clear of the scroll bars.
    static func textAreaInsets(wrapsLines: Bool) -> (trailing: CGFloat, bottom: CGFloat) {
        let settings = EditorSettings.shared
        let bar = settings.showsScrollBars
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: NSScroller.preferredScrollerStyle) : 0
        // Above the horizontal scroll bar's height whenever bars show, with a little room: the bar can
        // appear while scrolling sideways, and an overlay bar grows under the pointer.
        let overlayGrowth: CGFloat = NSScroller.preferredScrollerStyle == .overlay ? 4 : 0
        // Only the vertical bar is kept clear on the right: the bubble and the find widget may lie over
        // the minimap's strip, as in VS Code.
        // Above the horizontal bar only when there can be one: wrapped text has none.
        return (bar + overlayGrowth, settings.showsScrollBars && !wrapsLines ? bar + overlayGrowth + 2 : 0)
    }
    /// Runs `change`, which shows, hides or resizes the find bar.
    private func keepingTopLinesInView(_ change: () -> Void) {
        let oldInset = contentView.contentInsets.top
        let distanceFromTop = contentView.bounds.minY + oldInset
        change()
        let newInset = contentView.contentInsets.top
        guard newInset != oldInset, distanceFromTop < max(oldInset, newInset) else { return }
        let y = distanceFromTop - newInset
        guard contentView.bounds.minY != y else { return }
        contentView.scroll(to: NSPoint(x: contentView.bounds.minX, y: y))
        reflectScrolledClipView(contentView)
    }

    override var isFindBarVisible: Bool {
        get { super.isFindBarVisible }
        set { keepingTopLinesInView { super.isFindBarVisible = newValue } }
    }

    /// Showing the replace field makes the bar taller.
    override func findBarViewDidChangeHeight() {
        keepingTopLinesInView { super.findBarViewDidChangeHeight() }
    }
}

/// Where a view that floats over the text is. A plain object, not observed: the status bar moves at every step of a
/// window resize, and only the pointer asks where it is (#177).
final class FloatingPlace {
    var frame = CGRect.zero
}

/// The scroll view, with the minimap inside it, left of the vertical scroll bar, when shown
/// (`EditorScrollView.reservedTrailingWidth`). The text wraps short of the minimap.
final class EditorContainerView: NSView {
    let scrollView: EditorScrollView

    var minimap: MinimapView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let minimap { addSubview(minimap) }
            needsLayout = true
        }
    }

    var showsMinimap = true {
        didSet { needsLayout = true }
    }

    /// After each tiling: the minimap's room may have changed, and the wrapped lines with it.
    var afterTile: (() -> Void)?

    /// Where a SwiftUI view floats over the text, from the top left of this view.
    /// The text view under it would otherwise show its I-beam there.
    var arrowCursorPlace: FloatingPlace?

    init(scrollView: EditorScrollView) {
        self.scrollView = scrollView
        super.init(frame: .zero)
        addSubview(scrollView)
        scrollView.onTile = { [weak self] in
            self?.placeMinimap()
            self?.afterTile?()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let minimapWidth = showsMinimap && minimap != nil ? MinimapView.width : 0
        scrollView.frame = bounds
        scrollView.reservedTrailingWidth = minimapWidth
        scrollView.tile()
    }

    /// Over the strip the scroll view keeps for it (the minimap is above the scroll view).
    private func placeMinimap() {
        guard let minimap else { return }
        let rect = scrollView.reservedRect
        minimap.isHidden = rect.isEmpty
        if !rect.isEmpty { minimap.frame = convert(rect, from: scrollView) }
    }
}
