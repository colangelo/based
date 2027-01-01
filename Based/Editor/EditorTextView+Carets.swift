import AppKit

/// Extra carets: Add Caret Above and Below (⌥⌘↑, ⌥⌘↓) put a caret on the line above
/// the top caret or below the bottom one, at that caret's column (or the line's end, if
/// it's shorter). Typing, pasting, Return, Tab and Delete then edit at
/// every caret in one undoable step, and the arrow keys move them all. With ⇧ the arrow
/// keys select from each caret instead; typing then replaces each selection, and Copy
/// and Cut take the text of every one.
///
/// The text view's own selection is the first caret; the others are kept here and
/// drawn by this view: an insertion indicator for a caret, a highlight for a selection.
/// Anything else that moves the selection (a click, Find, Select All) or edits the text
/// goes back to the one caret, as does Escape.
extension EditorTextView {
    /// A caret, or a selection made from it: `anchor` stays put and `head` moves.
    struct Caret: Equatable {
        var anchor: Int
        var head: Int
        /// The column ↑ and ↓ aim for, kept while the caret moves up and down so it
        /// comes back to it past shorter lines, as a single caret does. `nil` once
        /// anything else moves it: its own column counts then.
        var goalColumn: Int?

        init(_ location: Int, goalColumn: Int? = nil) {
            anchor = location
            head = location
            self.goalColumn = goalColumn
        }

        init(anchor: Int, head: Int, goalColumn: Int? = nil) {
            self.anchor = anchor
            self.head = head
            self.goalColumn = goalColumn
        }

        var range: NSRange { NSRange(location: min(anchor, head), length: abs(head - anchor)) }
        var isEmpty: Bool { anchor == head }
    }

    /// The carets in text order, and which of them is the text view's selection.
    struct Carets {
        var all: [Caret]
        var primary: Int
    }

    /// Text right before and after a caret's selection that an input method replaces
    /// along with it. The press-and-hold accent popup does: the letter held down is
    /// typed first, and the accent picked then takes its place.
    struct Surroundings: Equatable {
        var before = ""
        var after = ""
    }

    /// What the carets need between edits; kept on the view (see `caretState`).
    final class CaretState {
        /// The text view's selection, with the direction it was made in, while there are
        /// other carets. (The text view's own selection doesn't say which end moves.)
        var primary = Caret(0)
        /// The carets besides the selection.
        var extras: [Caret] = []
        /// Whether the text view's selection was made backward (its start moves), while
        /// there's one caret. See `noteSelectionDirection(from:)`.
        var selectionIsBackward = false
        /// Set while the carets themselves move the selection or edit the text, which
        /// otherwise drop them.
        var isUpdating = false
        /// What the text being composed took the place of next to the selection, for the
        /// other carets to give up too once it's committed.
        var composedOver = Surroundings()
        var indicators: [NSTextInsertionIndicator] = []
        var focusObservers: [NSObjectProtocol] = []
    }

    /// Whether there's more than one caret.
    var hasExtraCarets: Bool { !caretState.extras.isEmpty }

    /// Every caret, the selection's included, in text order.
    private var carets: Carets {
        let primary = caretState.primary
        let all = ([primary] + caretState.extras).sorted { $0.range.location < $1.range.location }
        return Carets(all: all, primary: all.firstIndex(of: primary) ?? 0)
    }

    // MARK: Adding and removing carets

    @objc func addCaretAbove(_ sender: Any?) {
        addCaret(below: false)
    }

    @objc func addCaretBelow(_ sender: Any?) {
        addCaret(below: true)
    }

    private func addCaret(below: Bool) {
        let text = string as NSString
        if !hasExtraCarets {
            // Keep the selection, with the end that moves as the head.
            let selection = selectedRange()
            caretState.primary = caretState.selectionIsBackward
                ? Caret(anchor: NSMaxRange(selection), head: selection.location)
                : Caret(anchor: selection.location, head: NSMaxRange(selection))
        }
        let current = carets
        // The caret the new one goes next to, whose column it takes.
        let from = below ? current.all.max { NSMaxRange($0.range) < NSMaxRange($1.range) }! : current.all[0]
        let edge = below ? NSMaxRange(from.range) : from.range.location
        let column = from.goalColumn ?? visualColumn(at: from.head)
        var start = 0, end = 0, contentsEnd = 0
        text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: edge, length: 0))

        let lineStart: Int
        if below {
            // The last line, unless the text ends in a break: then the empty line after it.
            guard end > contentsEnd else { return NSSound.beep() }
            lineStart = end
        } else {
            guard start > 0 else { return NSSound.beep() }
            lineStart = text.lineRange(for: NSRange(location: start - 1, length: 0)).location
        }
        let caret = location(ofColumn: column, inLineStartingAt: lineStart)
        // With the column as its goal, so the next one added past a shorter line still
        // lines up.
        setCarets(Carets(all: current.all + [Caret(caret, goalColumn: column)], primary: current.primary))
        scrollRangeToVisible(NSRange(location: caret, length: 0))
    }

    /// Back to the one caret, the selection.
    func removeExtraCarets() {
        guard hasExtraCarets else { return }
        caretState.extras = []
        caretState.composedOver = Surroundings()
        caretState.selectionIsBackward = caretState.primary.head < caretState.primary.anchor
        updateCaretIndicators()
    }

    // MARK: Editing at every caret

    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        // The text view's own committing and unmarking come through here too.
        guard !caretState.isUpdating else { return super.insertText(insertString, replacementRange: replacementRange) }
        let insertion = (insertString as? NSAttributedString)?.string ?? (insertString as? String) ?? ""
        if hasExtraCarets, hasMarkedText(),
           replacementRange.location == NSNotFound || replacementRange == markedRange() {
            finishComposing(with: insertion) { super.insertText(insertString, replacementRange: replacementRange) }
            return
        }
        guard hasExtraCarets, !hasMarkedText(),
              let surroundings = surroundings(replacedBy: replacementRange, around: selectedRange()) else {
            super.insertText(insertString, replacementRange: replacementRange)
            return
        }
        let text = string as NSString
        editAtCarets(actionName: "Typing") { _, caret in
            Self.range(of: caret, with: surroundings, in: text).map { ($0, insertion) }
        }
    }

    // Text composed with an input method (a dead key such as ⌥E, the accent popup, a
    // Chinese, Japanese or Vietnamese input method) shows at the selection alone while
    // it's being composed, as marked text, and the other carets wait. Once it's
    // committed, they get the same text, in place of what it replaced at the selection.

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let isComposing = hasMarkedText()
        let current = isComposing ? markedRange() : self.selectedRange()
        // The text view unmarks by setting empty marked text, then inserting the text.
        // Only the first marked text can take text next to the selection with it.
        guard hasExtraCarets, !caretState.isUpdating,
              let surroundings = surroundings(replacedBy: replacementRange, around: current),
              !isComposing || surroundings == Surroundings() else {
            super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
            return
        }
        if !isComposing {
            // So the composed text is its own undo step, not part of the typing before it.
            breakUndoCoalescing()
            caretState.composedOver = surroundings
        }
        let replaced = replacementRange.location == NSNotFound ? current : replacementRange
        changeAtSelectionKeepingCarets(replacing: replaced) {
            super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        }
    }

    /// Commits the marked text as it stands, as the input method has the editor do when
    /// it loses focus.
    override func unmarkText() {
        // The text view unmarks while it commits, too.
        guard hasExtraCarets, hasMarkedText(), !caretState.isUpdating else { return super.unmarkText() }
        let marked = (string as NSString).substring(with: markedRange())
        finishComposing(with: marked) { super.unmarkText() }
    }

    /// Lets `commit`, the text view's own committing, put `text` in place of the marked
    /// text at the selection, then puts it in at the other carets too, in place of what
    /// composing replaced at the selection: a second undo step, as the selection's
    /// change is already one.
    private func finishComposing(with text: String, _ commit: () -> Void) {
        let surroundings = caretState.composedOver
        caretState.composedOver = Surroundings()
        changeAtSelectionKeepingCarets(replacing: markedRange(), commit)
        guard !text.isEmpty || surroundings != Surroundings() else { return }
        let primary = carets.primary
        let content = string as NSString
        editAtCarets(actionName: "Typing") { index, caret in
            index == primary ? nil : Self.range(of: caret, with: surroundings, in: content).map { ($0, text) }
        }
    }

    /// The text next to `selection` that `replacement`, the range an input method asks
    /// to replace, takes in. None for no range of its own (`NSNotFound`) or the
    /// selection itself; `nil` for a range somewhere else, which isn't the carets' to
    /// repeat.
    private func surroundings(replacedBy replacement: NSRange, around selection: NSRange) -> Surroundings? {
        guard replacement.location != NSNotFound else { return Surroundings() }
        let text = string as NSString
        guard replacement.location <= selection.location, NSMaxRange(replacement) >= NSMaxRange(selection),
              NSMaxRange(replacement) <= text.length else { return nil }
        let before = NSRange(location: replacement.location, length: selection.location - replacement.location)
        let after = NSRange(location: NSMaxRange(selection), length: NSMaxRange(replacement) - NSMaxRange(selection))
        return Surroundings(before: text.substring(with: before), after: text.substring(with: after))
    }

    /// The caret's selection with `surroundings` taken in, or `nil` when the text next
    /// to it is something else: that caret then stays as it is.
    private static func range(of caret: Caret, with surroundings: Surroundings, in text: NSString) -> NSRange? {
        let before = surroundings.before as NSString, after = surroundings.after as NSString
        let selection = caret.range
        let range = NSRange(location: selection.location - before.length, length: before.length + selection.length + after.length)
        guard range.location >= 0, NSMaxRange(range) <= text.length,
              before.isEqual(to: text.substring(with: NSRange(location: range.location, length: before.length))),
              after.isEqual(to: text.substring(with: NSRange(location: NSMaxRange(selection), length: after.length)))
        else { return nil }
        return range
    }

    /// Runs `change`, which replaces `replaced` at the selection, keeping the other
    /// carets: those after it move with the text.
    private func changeAtSelectionKeepingCarets(replacing replaced: NSRange, _ change: () -> Void) {
        let length = (string as NSString).length
        caretState.isUpdating = true
        change()
        caretState.isUpdating = false
        let shift = (string as NSString).length - length
        caretState.extras = caretState.extras.map { caret in
            guard caret.range.location >= NSMaxRange(replaced) else { return caret }
            return Caret(anchor: caret.anchor + shift, head: caret.head + shift)
        }
        let selection = selectedRange()
        caretState.primary = Caret(anchor: selection.location, head: NSMaxRange(selection))
        updateCaretIndicators()
    }

    /// Pastes at every caret. Text with a line for each caret, as copied from as many
    /// carets, is shared out a line to each.
    override func paste(_ sender: Any?) {
        guard hasExtraCarets, let pasted = NSPasteboard.general.string(forType: .string) else {
            super.paste(sender)
            return
        }
        var lines = pasted.components(separatedBy: .newlines)
        // `components` splits "\r\n" in two.
        if pasted.contains("\r\n") { lines = pasted.components(separatedBy: "\r\n") }
        if lines.count > 1, lines.last == "" { lines.removeLast() }
        let sharesOut = lines.count == carets.all.count
        editAtCarets(actionName: "Paste") { index, caret in
            (caret.range, sharesOut ? lines[index] : pasted)
        }
    }

    /// Copies the text selected at every caret, a line each, so Paste at as many carets
    /// gives each its own again.
    override func copy(_ sender: Any?) {
        guard hasExtraCarets else { return super.copy(sender) }
        let selections = carets.all.filter { !$0.isEmpty }
        guard !selections.isEmpty else { return }
        let text = string as NSString
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(selections.map { text.substring(with: $0.range) }.joined(separator: lineEnding), forType: .string)
    }

    override func cut(_ sender: Any?) {
        guard hasExtraCarets else { return super.cut(sender) }
        guard carets.all.contains(where: { !$0.isEmpty }) else { return }
        copy(sender)
        editAtCarets(actionName: "Cut") { _, caret in caret.isEmpty ? nil : (caret.range, "") }
    }

    /// Return at every caret, keeping each line's indentation.
    func insertNewlineAtCarets() {
        let text = string as NSString
        editAtCarets(actionName: "Typing") { [lineEnding] _, caret in
            let start = caret.range.location
            let lineStart = text.lineRange(for: NSRange(location: start, length: 0)).location
            var indentEnd = lineStart
            while indentEnd < start, [0x20, 0x09].contains(text.character(at: indentEnd)) { indentEnd += 1 }
            let indent = text.substring(with: NSRange(location: lineStart, length: indentEnd - lineStart))
            return (caret.range, lineEnding + indent)
        }
    }

    /// Tab at every caret: a tab, or spaces to the next indent stop.
    func insertTabAtCarets() {
        let indentation = indentation
        editAtCarets(actionName: "Typing") { _, caret in
            let insertion = indentation.usesTabs
                ? "\t"
                : String(repeating: " ", count: indentation.width - visualColumn(at: caret.range.location) % indentation.width)
            return (caret.range, insertion)
        }
    }

    override func deleteBackward(_ sender: Any?) {
        guard hasExtraCarets else { return super.deleteBackward(sender) }
        let text = string as NSString
        editAtCarets(actionName: "Delete") { _, caret in
            if !caret.isEmpty { return (caret.range, "") }
            return caret.head > 0 ? (text.rangeOfComposedCharacterSequence(at: caret.head - 1), "") : nil
        }
    }

    override func deleteForward(_ sender: Any?) {
        guard hasExtraCarets else { return super.deleteForward(sender) }
        let text = string as NSString
        editAtCarets(actionName: "Delete") { _, caret in
            if !caret.isEmpty { return (caret.range, "") }
            return caret.head < text.length ? (text.rangeOfComposedCharacterSequence(at: caret.head), "") : nil
        }
    }

    /// Makes one change at each caret (`edit` gets the caret's index and the caret, and
    /// returns what to replace, or `nil` to leave it) in one undoable step. Each caret
    /// ends up after what was put in at it.
    private func editAtCarets(actionName: String, _ edit: (Int, Caret) -> (range: NSRange, insert: String)?) {
        let before = carets
        var edits: [(range: NSRange, insert: String, caret: Int)] = []
        for (index, caret) in before.all.enumerated() {
            guard let change = edit(index, caret) else { continue }
            // Carets next to each other can reach for the same text: it changes once.
            if let last = edits.last, change.range.location < NSMaxRange(last.range) { continue }
            edits.append((change.range, change.insert, index))
        }
        guard !edits.isEmpty else { return }
        let isAllowed = changeText(in: edits.map(\.range), with: edits.map(\.insert)) {
            // Run last when undoing, so the carets come back after the text does.
            registerCaretUndo(setting: before, thenRegistering: nil)
            breakUndoCoalescing()

            caretState.isUpdating = true
            textStorage?.beginEditing()
            for change in edits.reversed() {
                replaceCharacters(in: change.range, with: change.insert)
            }
            textStorage?.endEditing()
            didChangeText()
            caretState.isUpdating = false
        }
        guard isAllowed else { return }

        // Where each caret went: after its own change, moved by the changes before it.
        var shiftBefore: [Int] = []
        var shift = 0
        for change in edits {
            shiftBefore.append(shift)
            shift += (change.insert as NSString).length - change.range.length
        }
        func end(ofEdit index: Int) -> Int {
            edits[index].range.location + shiftBefore[index] + (edits[index].insert as NSString).length
        }
        let moved = before.all.enumerated().map { index, caret in
            if let own = edits.firstIndex(where: { $0.caret == index }) { return Caret(end(ofEdit: own)) }
            // No change of its own: it moves with the changes before it, or to the end
            // of one it was inside.
            var shift = 0
            for (editIndex, change) in edits.enumerated() {
                if NSMaxRange(change.range) <= caret.head {
                    shift += (change.insert as NSString).length - change.range.length
                } else {
                    if change.range.location < caret.head { return Caret(end(ofEdit: editIndex)) }
                    break
                }
            }
            return Caret(caret.head + shift)
        }
        let after = Carets(all: moved, primary: before.primary)
        setCarets(after)
        // Run last when redoing.
        registerCaretUndo(setting: nil, thenRegistering: after)
        undoManager?.setActionName(actionName)
        scrollRangeToVisible(NSRange(location: after.all[after.primary].head, length: 0))
    }

    /// Registers an undo step that puts the carets at `setting`, if given, and registers
    /// the opposite step: one that puts them at `thenRegistering`. A step on each side of
    /// the text change, each setting the carets on its own way through, puts them where
    /// they were both when undoing and when redoing.
    private func registerCaretUndo(setting: Carets?, thenRegistering next: Carets?) {
        undoManager?.registerUndo(withTarget: self) { view in
            view.registerCaretUndo(setting: next, thenRegistering: setting)
            guard let setting else { return }
            // Once the undo is through: the text view selects what it changed after the
            // step's other actions have run.
            DispatchQueue.main.async {
                let length = (view.string as NSString).length
                let clamped = setting.all.map { Caret(anchor: min($0.anchor, length), head: min($0.head, length)) }
                view.setCarets(Carets(all: clamped, primary: setting.primary))
            }
        }
    }

    // MARK: Moving every caret

    override func moveLeft(_ sender: Any?) {
        guard hasExtraCarets else { return super.moveLeft(sender) }
        moveCarets(collapsingTo: { $0.location }, to: { Self.previousCharacter($0, $1) })
    }

    override func moveRight(_ sender: Any?) {
        guard hasExtraCarets else {
            if !moveRightPastFold() { super.moveRight(sender) }
            return
        }
        moveCarets(collapsingTo: { NSMaxRange($0) }, to: { Self.nextCharacter($0, $1) })
    }

    override func moveLeftAndModifySelection(_ sender: Any?) {
        guard hasExtraCarets else { return super.moveLeftAndModifySelection(sender) }
        moveCarets(extending: true, to: { Self.previousCharacter($0, $1) })
    }

    override func moveRightAndModifySelection(_ sender: Any?) {
        guard hasExtraCarets else { return super.moveRightAndModifySelection(sender) }
        moveCarets(extending: true, to: { Self.nextCharacter($0, $1) })
    }

    override func moveWordLeft(_ sender: Any?) {
        guard hasExtraCarets else { return super.moveWordLeft(sender) }
        moveCarets(to: previousWord)
    }

    override func moveWordRight(_ sender: Any?) {
        guard hasExtraCarets else { return super.moveWordRight(sender) }
        moveCarets(to: nextWord)
    }

    override func moveWordLeftAndModifySelection(_ sender: Any?) {
        guard hasExtraCarets else { return super.moveWordLeftAndModifySelection(sender) }
        moveCarets(extending: true, to: previousWord)
    }

    override func moveWordRightAndModifySelection(_ sender: Any?) {
        guard hasExtraCarets else { return super.moveWordRightAndModifySelection(sender) }
        moveCarets(extending: true, to: nextWord)
    }

    override func moveUp(_ sender: Any?) {
        guard hasExtraCarets else { return super.moveUp(sender) }
        moveCaretsVertically(to: lineAbove)
    }

    override func moveDown(_ sender: Any?) {
        guard hasExtraCarets else { return super.moveDown(sender) }
        moveCaretsVertically(to: lineBelow)
    }

    override func moveUpAndModifySelection(_ sender: Any?) {
        guard hasExtraCarets else { return super.moveUpAndModifySelection(sender) }
        moveCaretsVertically(extending: true, to: lineAbove)
    }

    override func moveDownAndModifySelection(_ sender: Any?) {
        guard hasExtraCarets else { return super.moveDownAndModifySelection(sender) }
        moveCaretsVertically(extending: true, to: lineBelow)
    }

    override func moveToBeginningOfLine(_ sender: Any?) {
        guard hasExtraCarets else { return super.moveToBeginningOfLine(sender) }
        moveCarets(to: { Self.lineStart($0, $1) })
    }

    override func moveToLeftEndOfLine(_ sender: Any?) {
        guard hasExtraCarets else { return super.moveToLeftEndOfLine(sender) }
        moveCarets(to: { Self.lineStart($0, $1) })
    }

    override func moveToEndOfLine(_ sender: Any?) {
        guard hasExtraCarets else { return super.moveToEndOfLine(sender) }
        moveCarets(to: { Self.lineContentsEnd($0, $1) })
    }

    override func moveToRightEndOfLine(_ sender: Any?) {
        guard hasExtraCarets else { return super.moveToRightEndOfLine(sender) }
        moveCarets(to: { Self.lineContentsEnd($0, $1) })
    }

    override func moveToBeginningOfLineAndModifySelection(_ sender: Any?) {
        guard hasExtraCarets else { return super.moveToBeginningOfLineAndModifySelection(sender) }
        moveCarets(extending: true, to: { Self.lineStart($0, $1) })
    }

    override func moveToLeftEndOfLineAndModifySelection(_ sender: Any?) {
        guard hasExtraCarets else { return super.moveToLeftEndOfLineAndModifySelection(sender) }
        moveCarets(extending: true, to: { Self.lineStart($0, $1) })
    }

    override func moveToEndOfLineAndModifySelection(_ sender: Any?) {
        guard hasExtraCarets else { return super.moveToEndOfLineAndModifySelection(sender) }
        moveCarets(extending: true, to: { Self.lineContentsEnd($0, $1) })
    }

    override func moveToRightEndOfLineAndModifySelection(_ sender: Any?) {
        guard hasExtraCarets else { return super.moveToRightEndOfLineAndModifySelection(sender) }
        moveCarets(extending: true, to: { Self.lineContentsEnd($0, $1) })
    }

    /// Moves every caret's head with `destination`. Extending keeps each caret's anchor, so it selects;
    /// otherwise a selection first collapses to the end `collapsingTo` picks, if given
    /// (← to its start, → to its end), and the head moves from there.
    private func moveCarets(
        extending: Bool = false,
        collapsingTo collapse: (@MainActor (NSRange) -> Int)? = nil,
        to destination: @MainActor (NSString, Int) -> Int
    ) {
        let text = string as NSString
        var current = carets
        current.all = current.all.map { caret in
            if extending { return Caret(anchor: caret.anchor, head: destination(text, caret.head)) }
            if let collapse, !caret.isEmpty { return Caret(collapse(caret.range)) }
            return Caret(destination(text, caret.head))
        }
        setCarets(current)
        scrollRangeToVisible(NSRange(location: current.all[current.primary].head, length: 0))
    }

    /// Moves every caret's head a line up or down with `destination`, which gets the
    /// column to aim for: the caret's goal column, kept for the next move, or its own.
    private func moveCaretsVertically(
        extending: Bool = false,
        to destination: @MainActor (NSString, Int, Int) -> Int
    ) {
        let text = string as NSString
        var current = carets
        current.all = current.all.map { caret in
            let column = caret.goalColumn ?? visualColumn(at: caret.head)
            let head = destination(text, caret.head, column)
            return Caret(anchor: extending ? caret.anchor : head, head: head, goalColumn: column)
        }
        setCarets(current)
        scrollRangeToVisible(NSRange(location: current.all[current.primary].head, length: 0))
    }

    private static func previousCharacter(_ text: NSString, _ caret: Int) -> Int {
        caret > 0 ? text.rangeOfComposedCharacterSequence(at: caret - 1).location : 0
    }

    private static func nextCharacter(_ text: NSString, _ caret: Int) -> Int {
        caret < text.length ? NSMaxRange(text.rangeOfComposedCharacterSequence(at: caret)) : caret
    }

    private func previousWord(_ text: NSString, _ caret: Int) -> Int {
        caret > 0 ? textStorage?.nextWord(from: caret, forward: false) ?? caret : 0
    }

    private func nextWord(_ text: NSString, _ caret: Int) -> Int {
        caret < text.length ? textStorage?.nextWord(from: caret, forward: true) ?? caret : caret
    }

    private func lineAbove(_ text: NSString, _ caret: Int, column: Int) -> Int {
        let line = text.lineRange(for: NSRange(location: caret, length: 0))
        guard line.location > 0 else { return 0 }
        let above = text.lineRange(for: NSRange(location: line.location - 1, length: 0)).location
        return location(ofColumn: column, inLineStartingAt: above)
    }

    private func lineBelow(_ text: NSString, _ caret: Int, column: Int) -> Int {
        var start = 0, end = 0, contentsEnd = 0
        text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: caret, length: 0))
        guard end > contentsEnd else { return text.length }
        return location(ofColumn: column, inLineStartingAt: end)
    }

    private static func lineStart(_ text: NSString, _ caret: Int) -> Int {
        text.lineRange(for: NSRange(location: caret, length: 0)).location
    }

    private static func lineContentsEnd(_ text: NSString, _ caret: Int) -> Int {
        var start = 0, end = 0, contentsEnd = 0
        text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: caret, length: 0))
        return contentsEnd
    }

    // MARK: Selection

    /// Makes `new` the carets: the primary one becomes the text view's selection. Carets
    /// that meet or overlap become one, as selections that grow into each other do.
    private func setCarets(_ new: Carets) {
        let order = new.all.indices.sorted {
            (new.all[$0].range.location, NSMaxRange(new.all[$0].range)) < (new.all[$1].range.location, NSMaxRange(new.all[$1].range))
        }
        var merged: [Caret] = []
        var primary = 0
        for index in order {
            let caret = new.all[index]
            if let last = merged.last, caret.range.location < NSMaxRange(last.range) || caret.range == last.range {
                let union = NSUnionRange(last.range, caret.range)
                let forward = last.head >= last.anchor
                merged[merged.count - 1] = forward
                    ? Caret(anchor: union.location, head: NSMaxRange(union))
                    : Caret(anchor: NSMaxRange(union), head: union.location)
            } else {
                merged.append(caret)
            }
            if index == new.primary { primary = merged.count - 1 }
        }

        // As the selection does, a caret opens the fold it's put in.
        if let folding { for caret in merged { folding.reveal(caret.range) } }

        let selection = merged[primary]
        caretState.primary = selection
        caretState.extras = merged.enumerated().filter { $0.offset != primary }.map(\.element)
        caretState.isUpdating = true
        setSelectedRange(selection.range, affinity: selection.head < selection.anchor ? .upstream : .downstream, stillSelecting: false)
        caretState.isUpdating = false
        updateCaretIndicators()
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        let old = selectedRange()
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        guard !caretState.isUpdating else { return }
        removeExtraCarets()
        noteSelectionDirection(from: old)
    }

    /// Works out which end of the selection moves, which the text view doesn't say. (Its
    /// affinity is upstream for a word, a line or Select All too, so it can't tell.) ⇧←,
    /// ⇧↑ and a drag to the left end the selection where it was anchored; anything
    /// else makes a forward one.
    private func noteSelectionDirection(from old: NSRange) {
        let new = selectedRange()
        guard new != old else { return }
        let anchor = caretState.selectionIsBackward ? NSMaxRange(old) : old.location
        caretState.selectionIsBackward = new.length > 0 && NSMaxRange(new) == anchor
    }

    /// Whether the change is one the carets make; any other drops them.
    func caretsDidSeeTextChange() {
        if !caretState.isUpdating { removeExtraCarets() }
    }

    // MARK: Drawing

    /// Whether the carets show as active: blinking, with the accent-colored highlight.
    /// `isFirstResponder` says whether the editor has focus when the window can't yet:
    /// it changes its first responder only after the view has agreed to become or
    /// resign it.
    private func caretsAreActive(isFirstResponder: Bool? = nil) -> Bool {
        NSApp.isActive && window?.isKeyWindow == true && (isFirstResponder ?? (window?.firstResponder === self))
    }

    /// Redraws the extra carets when the window or the app gains or loses focus, as the
    /// text view does its own selection.
    func observeFocusForCarets() {
        let center = NotificationCenter.default
        for observer in caretState.focusObservers { center.removeObserver(observer) }
        caretState.focusObservers = []
        guard let window else { return }
        let names: [(Notification.Name, AnyObject?)] = [
            (NSWindow.didBecomeKeyNotification, window),
            (NSWindow.didResignKeyNotification, window),
            (NSApplication.didBecomeActiveNotification, nil),
            (NSApplication.didResignActiveNotification, nil),
        ]
        caretState.focusObservers = names.map { name, object in
            center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if self?.hasExtraCarets == true { self?.updateCaretIndicators() }
                }
            }
        }
    }

    /// Puts an insertion indicator at each extra caret without a selection, blinking with
    /// the text view's own, and redraws the extra selections. See `caretsAreActive` for
    /// `isFirstResponder`.
    func updateCaretIndicators(isFirstResponder: Bool? = nil) {
        let state = caretState
        let rects = state.extras.filter(\.isEmpty).compactMap { caretRect(at: $0.head) }
        while state.indicators.count > rects.count {
            state.indicators.removeLast().removeFromSuperview()
        }
        while state.indicators.count < rects.count {
            let indicator = NSTextInsertionIndicator(frame: .zero)
            addSubview(indicator)
            state.indicators.append(indicator)
        }
        let isActive = caretsAreActive(isFirstResponder: isFirstResponder)
        for (indicator, rect) in zip(state.indicators, rects) {
            indicator.frame = rect
            // The cursor color: with a custom cursor (`EditorCursor`) the text view's own is clear.
            indicator.color = CursorSettings.shared.color(theme: EditorSettings.shared.syntaxTheme.plainColor)
            indicator.displayMode = isActive ? .automatic : .hidden
        }
        // Selections come and go with the carets.
        setNeedsDisplay(visibleRect)
    }

    /// Highlights the extra carets' selections. Drawn by the view, so behind the text,
    /// as the text view's own selection is.
    func drawExtraSelections(in dirtyRect: NSRect) {
        let selections = caretState.extras.filter { !$0.isEmpty }
        guard !selections.isEmpty,
              let layoutManager = textLayoutManager,
              let contentManager = layoutManager.textContentManager else { return }
        let documentStart = layoutManager.documentRange.location
        let origin = textContainerOrigin
        var rects: [NSRect] = []
        for selection in selections {
            guard let start = contentManager.location(documentStart, offsetBy: selection.range.location),
                  let end = contentManager.location(start, offsetBy: selection.range.length),
                  let range = NSTextRange(location: start, end: end) else { continue }
            layoutManager.enumerateTextSegments(in: range, type: .selection, options: [.rangeNotRequired]) { _, segment, _, _ in
                let rect = segment.offsetBy(dx: origin.x, dy: origin.y)
                if rect.intersects(dirtyRect) { rects.append(rect) }
                return true
            }
        }
        // Set after finding the rects: laying the text out to find them can change the
        // fill color.
        (caretsAreActive() ? NSColor.selectedTextBackgroundColor : NSColor.unemphasizedSelectedTextBackgroundColor).setFill()
        rects.forEach { $0.fill() }
    }

    /// Where the caret at `offset` is drawn, in this view's coordinates.
    private func caretRect(at offset: Int) -> NSRect? {
        guard let layoutManager = textLayoutManager,
              let contentManager = layoutManager.textContentManager,
              let location = contentManager.location(layoutManager.documentRange.location, offsetBy: offset),
              let range = NSTextRange(location: location, end: location) else { return nil }
        layoutManager.ensureLayout(for: range)
        var frame: CGRect?
        layoutManager.enumerateTextSegments(in: range, type: .selection, options: [.rangeNotRequired]) { _, segment, _, _ in
            frame = segment
            return false
        }
        guard let frame else { return nil }
        let origin = textContainerOrigin
        return NSRect(x: (frame.minX + origin.x).rounded(.down), y: frame.minY + origin.y, width: 1, height: frame.height)
    }

    // MARK: Helpers

    /// The offset `column` columns (tabs expanded) into the line starting at
    /// `lineStart`, or the line's end if it's shorter. Columns are counted as
    /// `visualColumn(at:)` counts them, one for each character, so a caret lands at the
    /// column the carets aim for; it never lands inside a composed character.
    func location(ofColumn column: Int, inLineStartingAt lineStart: Int) -> Int {
        let text = string as NSString
        var start = 0, end = 0, contentsEnd = 0
        text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: lineStart, length: 0))
        return LineText.location(ofColumn: column, lineStart: start, contentsEnd: contentsEnd, in: text, tabWidth: Self.tabWidth)
    }
}
