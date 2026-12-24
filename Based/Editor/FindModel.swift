import AppKit
import Observation

/// The editor's find and replace, shown as a widget over the text's top right corner as in VS Code (`FindWidget`).
/// It replaces AppKit's find bar: the matches are found here, drawn by `EditorTextView` (the current one outlined
/// in Based's accent, the others filled), and stepped through by moving the selection.
@Observable
final class FindModel {
    var isVisible = false
    var isReplaceVisible = false
    var query = "" {
        didSet { if query != oldValue { search(from: searchOrigin) } }
    }
    var replacement = ""
    var matchesCase = false {
        didSet { if matchesCase != oldValue { search(from: searchOrigin) } }
    }
    var wholeWord = false {
        didSet { if wholeWord != oldValue { search(from: searchOrigin) } }
    }
    var usesRegex = false {
        didSet { if usesRegex != oldValue { search(from: searchOrigin) } }
    }
    private(set) var matches: [NSRange] = []
    private(set) var current: Int?
    private(set) var isInvalidPattern = false
    /// Bumped to put the keyboard in the find field (or, with `focusesReplace`, the replace field).
    private(set) var focusRequest = 0
    private(set) var focusesReplace = false
    /// Set by the widget: the option keys (⌥⌘C, ⌥⌘W, ⌥⌘R) act only while one of its fields has the keyboard.
    @ObservationIgnored var isFieldFocused = false

    @ObservationIgnored weak var textView: EditorTextView?
    @ObservationIgnored private var keyMonitor: Any?
    @ObservationIgnored private var refreshScheduled = false
    /// Where a new search starts looking: the selection when the widget opened, so typing finds the next match
    /// after the cursor, as in VS Code.
    @ObservationIgnored private var searchOrigin = 0
    /// The matches that have a fill now, and the text length they were found in.
    @ObservationIgnored private var paintedFills: Set<NSRange> = []
    @ObservationIgnored private var paintedLength = 0

    static let maxMatches = 20_000

    var summary: String {
        if isInvalidPattern { return "Invalid" }
        if query.isEmpty { return "No results" }
        if matches.isEmpty { return "No results" }
        let count = matches.count >= Self.maxMatches ? "\(Self.maxMatches)+" : "\(matches.count)"
        return current.map { "\($0 + 1) of \(count)" } ?? "? of \(count)"
    }

    var hasNoResults: Bool { !query.isEmpty && matches.isEmpty }

    // MARK: Showing

    /// ⌘F (⌥⌘F with `replace`): opens the widget with the selection as the query when it is one line.
    func show(replace: Bool = false) {
        guard let textView else { return }
        let selection = textView.selectedRange()
        searchOrigin = selection.location
        if selection.length > 0, selection.length < 500 {
            let selected = (textView.string as NSString).substring(with: selection)
            if !selected.contains("\n") { query = usesRegex ? NSRegularExpression.escapedPattern(for: selected) : selected }
        }
        if replace { isReplaceVisible = true }
        isVisible = true
        focusesReplace = replace && !query.isEmpty
        focusRequest += 1
        installKeyMonitor()
        search(from: searchOrigin)
    }

    /// Escape or the close button: clears the highlights and gives the keyboard back to the text.
    func hide() {
        guard isVisible else { return }
        isVisible = false
        removeKeyMonitor()
        paint(clear: true)
        if let textView { textView.window?.makeFirstResponder(textView) }
    }

    /// ⌘E: the selection becomes the query, without opening the widget.
    func useSelectionForFind() {
        guard let textView else { return }
        let selection = textView.selectedRange()
        guard selection.length > 0 else { return }
        searchOrigin = selection.location
        query = (textView.string as NSString).substring(with: selection)
    }

    // MARK: Moving

    func next() { step(by: 1) }
    func previous() { step(by: -1) }

    private func step(by offset: Int) {
        if matches.isEmpty { search(from: searchOrigin) }
        guard !matches.isEmpty else { NSSound.beep(); return }
        if let current {
            self.current = (current + offset + matches.count) % matches.count
        } else {
            let cursor = textView?.selectedRange().location ?? 0
            self.current = offset > 0
                ? (matches.firstIndex { $0.location >= cursor } ?? 0)
                : (matches.lastIndex { $0.location < cursor } ?? matches.count - 1)
        }
        revealCurrent()
    }

    // MARK: Replacing

    /// Replaces the current match and moves to the next one.
    func replaceCurrent() {
        flushPendingSearch()
        guard let textView, let current, matches.indices.contains(current) else { next(); return }
        let range = matches[current]
        let replacement = replacementText(forMatchAt: range)
        guard textView.shouldChangeText(in: range, replacementString: replacement) else { return }
        textView.replaceCharacters(in: range, with: replacement)
        textView.didChangeText()
        textView.undoManager?.setActionName("Replace")
        searchOrigin = range.location + (replacement as NSString).length
        search(from: searchOrigin)
    }

    /// Replaces every match in the whole text as one undoable edit, not only the ones collected for display.
    func replaceAll() {
        flushPendingSearch()
        guard let textView, let storage = textView.textStorage, let regex = try? makeRegex(), !query.isEmpty else {
            NSSound.beep()
            return
        }
        let text = textView.string
        var ranges: [NSRange] = []
        var replacements: [String] = []
        regex.enumerateMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length)) { match, _, _ in
            guard let match, match.range.length > 0 else { return }
            ranges.append(match.range)
            replacements.append(usesRegex ? regex.replacementString(for: match, in: text, offset: 0, template: replacement) : replacement)
        }
        guard !ranges.isEmpty else { NSSound.beep(); return }
        guard textView.shouldChangeText(inRanges: ranges.map { NSValue(range: $0) }, replacementStrings: replacements) else { return }
        // As a line command does: undo puts the selection back rather than selecting every replaced text.
        textView.makeEdit(actionName: "Replace All") {
            storage.beginEditing()
            for (range, replacement) in zip(ranges, replacements).reversed() {
                storage.replaceCharacters(in: range, with: replacement)
            }
            storage.endEditing()
            textView.didChangeText()
            search(from: searchOrigin)
        }
    }

    /// The replacement for the match that starts at `range`. A regex template is expanded from the match found
    /// again in the whole text, so a lookahead or lookbehind sees the text around the match.
    private func replacementText(forMatchAt range: NSRange) -> String {
        guard usesRegex, let regex = try? makeRegex(), let text = textView?.string else { return replacement }
        let length = (text as NSString).length
        let rest = NSRange(location: range.location, length: length - range.location)
        guard let match = regex.firstMatch(in: text, options: [.anchored, .withTransparentBounds, .withoutAnchoringBounds], range: rest) else {
            return replacement
        }
        return regex.replacementString(for: match, in: text, offset: 0, template: replacement)
    }

    // MARK: Searching

    /// The text changed: finds again shortly after, keeping to the match near the cursor.
    func textDidChange() {
        guard isVisible, !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.flushPendingSearch()
        }
    }

    /// Finds again now if an edit has been waiting for its search, so a replace never acts on stale matches.
    private func flushPendingSearch() {
        guard refreshScheduled else { return }
        refreshScheduled = false
        search(from: textView?.selectedRange().location ?? searchOrigin, moving: false)
    }

    private func makeRegex() throws -> NSRegularExpression {
        var pattern = usesRegex ? query : NSRegularExpression.escapedPattern(for: query)
        if wholeWord { pattern = "\\b(?:\(pattern))\\b" }
        return try NSRegularExpression(pattern: pattern, options: matchesCase ? [.anchorsMatchLines] : [.anchorsMatchLines, .caseInsensitive])
    }

    /// Finds every match. With `moving`, the first match at or after `origin` becomes current and is selected.
    private func search(from origin: Int, moving: Bool = true) {
        guard let textView else { return }
        isInvalidPattern = false
        guard isVisible || moving, !query.isEmpty else {
            matches = []
            current = nil
            paint()
            return
        }
        let regex: NSRegularExpression
        do {
            regex = try makeRegex()
        } catch {
            isInvalidPattern = true
            matches = []
            current = nil
            paint()
            return
        }
        let text = textView.string
        var found: [NSRange] = []
        regex.enumerateMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length)) { match, _, stop in
            guard let range = match?.range, range.length > 0 else { return }
            found.append(range)
            if found.count >= Self.maxMatches { stop.pointee = true }
        }
        matches = found
        if found.isEmpty {
            current = nil
        } else if moving {
            current = found.firstIndex { $0.location >= origin } ?? 0
        } else {
            current = found.firstIndex { NSIntersectionRange($0, textView.selectedRange()).length > 0 }
        }
        if moving, current != nil { revealCurrent() } else { paint(reset: !moving) }
    }

    private func revealCurrent() {
        guard let textView, let current, matches.indices.contains(current) else { paint(); return }
        let range = matches[current]
        textView.setSelectedRange(range)
        textView.scrollRangeToVisible(range)
        paint()
    }

    // MARK: Drawing

    /// The other matches as a fill (TextKit rendering attributes); the current one is outlined by the text view.
    ///
    /// Only the fills that changed are touched, and they are redrawn with `invalidateRenderingAttributes`, which
    /// leaves the layout alone. Invalidating layout over the matches put every paragraph from the first to the
    /// last back to estimated heights (see `SyntaxColoring`), so a scrolled view jumped, at a cost in step with
    /// the file. `reset` (the text changed, so the old ranges no longer say where the fills are) clears the
    /// whole document first.
    private func paint(clear: Bool = false, reset: Bool = false) {
        guard let textView, let layoutManager = textView.textLayoutManager,
              let content = layoutManager.textContentManager else { return }
        let length = (textView.string as NSString).length
        let stale = reset || length != paintedLength
        var old = paintedFills
        if stale {
            layoutManager.removeRenderingAttribute(.backgroundColor, for: layoutManager.documentRange)
            layoutManager.invalidateRenderingAttributes(for: layoutManager.documentRange)
            old = []
        }
        var wanted: Set<NSRange> = []
        if !clear {
            for (index, range) in matches.enumerated() where index != current { wanted.insert(range) }
        }
        let fill = FindModel.matchFill
        for range in old.subtracting(wanted) {
            guard let textRange = content.textRange(for: range) else { continue }
            layoutManager.removeRenderingAttribute(.backgroundColor, for: textRange)
            layoutManager.invalidateRenderingAttributes(for: textRange)
        }
        for range in wanted.subtracting(old) {
            guard let textRange = content.textRange(for: range) else { continue }
            layoutManager.addRenderingAttribute(.backgroundColor, value: fill, for: textRange)
            layoutManager.invalidateRenderingAttributes(for: textRange)
        }
        paintedFills = wanted
        paintedLength = length
        textView.findCurrentRange = clear ? nil : current.flatMap { matches.indices.contains($0) ? matches[$0] : nil }
        textView.needsDisplay = true
    }

    static let matchFill = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.16)
            : NSColor(white: 0, alpha: 0.10)
    }

    // MARK: Option keys

    /// ⌥⌘C (case), ⌥⌘W (whole word), ⌥⌘R (regular expression) while a find field has the keyboard, as in VS Code,
    /// and ⌘G / ⇧⌘G there. Caught before the menus, where ⌥⌘W is Close Other Tabs.
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, isVisible, isFieldFocused, event.window === textView?.window,
                  let key = event.charactersIgnoringModifiers?.lowercased() else { return event }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            // ⌘G / ⇧⌘G from a field: the field's own editor would open AppKit's find panel.
            if key == "g", flags == .command || flags == [.command, .shift] {
                flags.contains(.shift) ? previous() : next()
                return nil
            }
            guard flags == [.command, .option] else { return event }
            switch key {
            case "c", "ç": matchesCase.toggle()
            case "w", "∑": wholeWord.toggle()
            case "r", "®": usesRegex.toggle()
            default: return event
            }
            return nil
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }
}

extension NSTextContentManager {
    /// The TextKit 2 range for a UTF-16 range of the document.
    func textRange(for range: NSRange) -> NSTextRange? {
        guard let start = location(documentRange.location, offsetBy: range.location),
              let end = location(start, offsetBy: range.length) else { return nil }
        return NSTextRange(location: start, end: end)
    }
}
