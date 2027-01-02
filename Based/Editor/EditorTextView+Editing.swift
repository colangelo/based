import AppKit

/// Code-editing commands: auto-indent on Return, Tab to the next indent stop, and
/// line commands (indent, outdent, toggle comment, move and duplicate lines).
///
/// Each command is a single undo step. The line commands are also responder-chain
/// actions, so menu items reach whichever editor has focus.
extension EditorTextView {
    // MARK: Return and Tab

    /// Keeps the current line's indentation, adds a level after an opening bracket
    /// (or `:` in Python and YAML), and puts a closing bracket right after the cursor
    /// on its own line.
    override func insertNewline(_ sender: Any?) {
        if hasExtraCarets { return insertNewlineAtCarets() }
        let text = string as NSString
        let selection = selectedRange()
        let lineStart = text.lineRange(for: NSRange(location: selection.location, length: 0)).location

        var indentEnd = lineStart
        while indentEnd < selection.location, Self.isIndentCharacter(text.character(at: indentEnd)) { indentEnd += 1 }
        let indent = text.substring(with: NSRange(location: lineStart, length: indentEnd - lineStart))

        var before = selection.location - 1
        while before >= lineStart, Self.isIndentCharacter(text.character(at: before)) { before -= 1 }
        let opener: unichar? = before >= lineStart ? text.character(at: before) : nil
        let after = NSMaxRange(selection)
        let next: unichar? = after < text.length ? text.character(at: after) : nil

        let opensBlock: Bool
        switch opener {
        case 0x7B /* { */, 0x5B /* [ */, 0x28 /* ( */: opensBlock = true
        case 0x3A /* : */:
            if let syntax = language?.colonBlockSyntax {
                let line = text.substring(with: NSRange(location: lineStart, length: before + 1 - lineStart))
                opensBlock = LineText.colonOpensBlock(in: line, syntax)
            } else {
                opensBlock = false
            }
        default: opensBlock = false
        }

        var insertion = lineEnding + indent
        if opensBlock { insertion += indentation.unitString }
        if opensBlock, let opener, let next, Self.closer(for: opener) == next {
            // `{|}` → the cursor on an indented line, the `}` on the line below.
            let caret = selection.location + (insertion as NSString).length
            insertion += lineEnding + indent
            insertText(insertion, replacementRange: selection)
            setSelectedRange(NSRange(location: caret, length: 0))
        } else {
            insertText(insertion, replacementRange: selection)
        }
    }

    /// Indents the selected lines when the selection spans lines; otherwise inserts a
    /// tab or, in space-indented files, spaces up to the next indent stop.
    override func insertTab(_ sender: Any?) {
        if hasExtraCarets { return insertTabAtCarets() }
        let selection = selectedRange()
        let text = string as NSString
        if selection.length > 0, text.substring(with: selection).contains(where: \.isNewline) {
            indentLines(sender)
            return
        }
        let indentation = indentation
        guard !indentation.usesTabs else {
            super.insertTab(sender)
            return
        }
        let column = visualColumn(at: selection.location)
        let count = indentation.width - column % indentation.width
        insertText(String(repeating: " ", count: count), replacementRange: selection)
    }

    override func insertBacktab(_ sender: Any?) {
        outdentLines(sender)
    }

    /// Columns from the start of the line to `offset`, with tabs expanded: one for each character.
    func visualColumn(at offset: Int) -> Int {
        let text = string as NSString
        let lineStart = text.lineRange(for: NSRange(location: min(offset, text.length), length: 0)).location
        return LineText.column(of: offset, lineStart: lineStart, in: text, tabWidth: Self.tabWidth)
    }

    // MARK: Line commands

    /// Line commands replace whole lines, which would cut through text an input method is still composing:
    /// they beep instead.
    private func canRunLineCommand() -> Bool {
        guard !hasMarkedText() else {
            NSSound.beep()
            return false
        }
        return true
    }

    @objc func indentLines(_ sender: Any?) {
        let unit = indentation.unitString
        editSelectedLines(actionName: "Indent") { lines in
            lines.map { $0.isEmpty ? nil : LineEdit(column: 0, remove: 0, insert: unit) }
        }
    }

    @objc func outdentLines(_ sender: Any?) {
        let width = indentation.width
        editSelectedLines(actionName: "Outdent") { lines in
            lines.map { line in
                let characters = Array(line.utf16.prefix(width))
                let remove = characters.first == 0x09 ? 1 : characters.prefix { $0 == 0x20 }.count
                return remove > 0 ? LineEdit(column: 0, remove: remove, insert: "") : nil
            }
        }
    }

    /// Comments out the selected lines, or uncomments them if they all are already.
    @objc func toggleComment(_ sender: Any?) {
        if let token = language?.lineComment {
            toggleLineComment(token)
        } else if let block = language?.blockComment {
            toggleBlockComment(open: block.open, close: block.close)
        } else {
            NSSound.beep()
        }
    }

    private func toggleLineComment(_ token: String) {
        let tokenLength = (token as NSString).length
        editSelectedLines(actionName: "Toggle Comment") { lines in
            let nonBlank = lines.filter { !$0.allSatisfy(\.isWhitespace) }
            guard !nonBlank.isEmpty else { return lines.map { _ in nil } }
            let isCommented = nonBlank.allSatisfy { Self.trimmingIndent($0).hasPrefix(token) }
            let column = nonBlank.map { Self.indentLength($0) }.min() ?? 0
            return lines.map { line in
                guard !line.allSatisfy(\.isWhitespace) else { return nil }
                if isCommented {
                    let start = Self.indentLength(line)
                    let rest = (line as NSString).substring(from: start + tokenLength)
                    return LineEdit(column: start, remove: tokenLength + (rest.hasPrefix(" ") ? 1 : 0), insert: "")
                }
                return LineEdit(column: column, remove: 0, insert: token + " ")
            }
        }
    }

    private func toggleBlockComment(open: String, close: String) {
        var refused = false
        editSelectedLines(actionName: "Toggle Comment") { lines in
            let nonBlank = lines.filter { !$0.allSatisfy(\.isWhitespace) }
            guard !nonBlank.isEmpty else { return lines.map { _ in nil } }
            let isCommented = nonBlank.allSatisfy {
                LineText.isBlockComment($0.trimmingCharacters(in: .whitespaces), open: open, close: close)
            }
            // Block comments don't nest: a closer already in a line would end the new comment early.
            if !isCommented, nonBlank.contains(where: { $0.contains(close) }) {
                refused = true
                return lines.map { _ in nil }
            }
            return lines.map { line in
                guard !line.allSatisfy(\.isWhitespace) else { return nil }
                let start = Self.indentLength(line)
                let body = (line as NSString).substring(from: start)
                let replacement: String
                if isCommented {
                    var inner = body.trimmingCharacters(in: .whitespaces)
                    inner = String(inner.dropFirst(open.count).dropLast(close.count))
                    replacement = inner.trimmingCharacters(in: .whitespaces)
                } else {
                    replacement = "\(open) \(body) \(close)"
                }
                return LineEdit(column: start, remove: (body as NSString).length, insert: replacement)
            }
        }
        if refused { NSSound.beep() }
    }

    @objc func moveLinesUp(_ sender: Any?) {
        guard canRunLineCommand() else { return }
        let text = string as NSString
        let block = selectedLinesRange()
        guard block.location > 0 else { return NSSound.beep() }
        let previous = text.lineRange(for: NSRange(location: block.location - 1, length: 0))
        let (blockBody, ownBreak) = LineText.splitLineBreak(text.substring(with: block))
        let (previousBody, previousOwnBreak) = LineText.splitLineBreak(text.substring(with: previous))
        // The block is the last line, without a break: it takes the previous line's.
        let blockBreak = ownBreak.isEmpty ? previousOwnBreak : ownBreak
        let previousBreak = ownBreak.isEmpty ? "" : previousOwnBreak
        let replacement = blockBody + blockBreak + previousBody + previousBreak
        let selection = selectedRange()
        applyEdit(in: NSRange(location: previous.location, length: previous.length + block.length), with: replacement,
                  selecting: NSRange(location: selection.location - previous.length, length: selection.length),
                  actionName: "Move Line Up")
        scrollRangeToVisible(selectedRange())
    }

    @objc func moveLinesDown(_ sender: Any?) {
        guard canRunLineCommand() else { return }
        let text = string as NSString
        let block = selectedLinesRange()
        let blockEnd = NSMaxRange(block)
        guard blockEnd < text.length else { return NSSound.beep() }
        let next = text.lineRange(for: NSRange(location: blockEnd, length: 0))
        let (blockBody, ownBreak) = LineText.splitLineBreak(text.substring(with: block))
        let (nextBody, nextOwnBreak) = LineText.splitLineBreak(text.substring(with: next))
        // The next line is the last, without a break: it takes the block's.
        let nextBreak = nextOwnBreak.isEmpty ? ownBreak : nextOwnBreak
        let blockBreak = nextOwnBreak.isEmpty ? "" : ownBreak
        let moved = nextBody + nextBreak
        let replacement = moved + blockBody + blockBreak
        let selection = selectedRange()
        applyEdit(in: NSRange(location: block.location, length: block.length + next.length), with: replacement,
                  selecting: NSRange(location: selection.location + (moved as NSString).length, length: selection.length),
                  actionName: "Move Line Down")
        scrollRangeToVisible(selectedRange())
    }

    @objc func duplicateLinesDown(_ sender: Any?) {
        guard canRunLineCommand() else { return }
        let text = string as NSString
        let block = selectedLinesRange()
        let (body, lineBreak) = LineText.splitLineBreak(text.substring(with: block))
        // After the block; a last line without a break gets one first.
        let insertion = lineBreak.isEmpty ? lineEnding + body : body + lineBreak
        let selection = selectedRange()
        let shift = lineBreak.isEmpty ? (lineEnding as NSString).length + (body as NSString).length : block.length
        applyEdit(in: NSRange(location: NSMaxRange(block), length: 0), with: insertion,
                  selecting: NSRange(location: selection.location + shift, length: selection.length),
                  actionName: "Duplicate Line")
        scrollRangeToVisible(selectedRange())
    }

    @objc func duplicateLinesUp(_ sender: Any?) {
        guard canRunLineCommand() else { return }
        let text = string as NSString
        let block = selectedLinesRange()
        let (body, lineBreak) = LineText.splitLineBreak(text.substring(with: block))
        let selection = selectedRange()
        // The selection stays on the upper copy.
        applyEdit(in: NSRange(location: block.location, length: 0),
                  with: body + (lineBreak.isEmpty ? lineEnding : lineBreak), selecting: selection, actionName: "Duplicate Line")
    }

    // MARK: Go to line

    /// Puts the cursor at `location` and scrolls it to the middle of the view.
    func placeCursor(at location: Int) {
        setSelectedRange(NSRange(location: min(location, (string as NSString).length), length: 0))
        centerSelection()
    }

    /// Selects `range` and scrolls it into the middle of the view, with the find bounce.
    func reveal(_ range: NSRange) {
        let length = (string as NSString).length
        let clamped = NSRange(location: min(range.location, length), length: min(range.length, max(0, length - range.location)))
        setSelectedRange(clamped)
        centerSelection()
        if clamped.length > 0 { showFindIndicator(for: clamped) }
    }

    /// Scrolls no further than it takes to see the cursor, or to the middle when TextKit doesn't get there.
    func showSelection() {
        scrollRangeToVisible(selectedRange())
        guard let content = textLayoutManager?.textContentManager,
              let location = content.location(content.documentRange.location, offsetBy: selectedRange().location),
              !isDrawn(location) else { return }
        centerSelection()
    }

    private func centerSelection() {
        guard let layoutManager = textLayoutManager,
              let contentManager = layoutManager.textContentManager,
              let scrollView = enclosingScrollView,
              let location = contentManager.location(layoutManager.documentRange.location, offsetBy: selectedRange().location),
              let range = NSTextRange(location: layoutManager.documentRange.location, end: location) else {
            scrollRangeToVisible(selectedRange())
            return
        }
        let clip = scrollView.contentView
        let visibleHeight = clip.bounds.height
        /// Puts `middle`, a height in the text container, in the middle of the view.
        func center(_ middle: CGFloat) {
            let y = middle + textContainerOrigin.y - visibleHeight / 2
            // From the left edge, which is minus the inset the line-number gutter floats over: x = 0 put the first
            // characters under the gutter (as restoring a tab did, e754c82).
            clip.scroll(to: NSPoint(x: -clip.contentInsets.left, y: min(max(0, y), max(0, frame.height - visibleHeight))))
            scrollView.reflectScrolledClipView(clip)
        }
        // By the heights known now, as laying out all the text above takes seconds in a long file (#173). Each try asks
        // TextKit anew: the heights it goes by change once the text there is laid out.
        let viewport = layoutManager.textViewportLayoutController
        for _ in 0..<4 {
            let estimate = viewport.relocateViewport(to: location)
            center(estimate + (layoutManager.textLayoutFragment(for: location)?.layoutFragmentFrame.height ?? 0) / 2)
            viewport.layoutViewport()
            if isDrawn(location) { break }
        }
        if !isDrawn(location) {
            layoutManager.ensureLayout(for: range)
            if let fragment = layoutManager.textLayoutFragment(for: location) { center(fragment.layoutFragmentFrame.midY) }
        }
        // Sideways too, for long lines when wrapping is off.
        scrollRangeToVisible(selectedRange())
    }

    /// Whether the line at `location` is laid out where the view is.
    private func isDrawn(_ location: NSTextLocation) -> Bool {
        guard let layoutManager = textLayoutManager,
              let drawn = layoutManager.textViewportLayoutController.viewportRange,
              drawn.contains(location) || drawn.endLocation.compare(location) == .orderedSame,
              let frame = layoutManager.textLayoutFragment(for: location)?.layoutFragmentFrame.offsetBy(dx: 0, dy: textContainerOrigin.y)
        else { return false }
        return frame.maxY > visibleRect.minY && frame.minY < visibleRect.maxY
    }

    // MARK: Helpers

    struct LineEdit {
        /// UTF-16 offset in the line where the change starts.
        var column: Int
        var remove: Int
        var insert: String
    }

    /// Whole lines the selection touches. A selection that ends right after a line
    /// break leaves the next line out, as in other editors.
    func selectedLinesRange() -> NSRange {
        let text = string as NSString
        var selection = selectedRange()
        if selection.length > 0, NSMaxRange(selection) <= text.length,
           LineText.isLineBreak(text.character(at: NSMaxRange(selection) - 1)) {
            selection.length -= 1
        }
        return text.lineRange(for: selection)
    }

    /// Replaces the selected lines in one undoable step. `transform` gets each line
    /// (without its break) and returns one change per line, or `nil` to leave it.
    /// The selection follows the changes.
    private func editSelectedLines(actionName: String, _ transform: ([String]) -> [LineEdit?]) {
        guard canRunLineCommand() else { return }
        let text = string as NSString
        let block = selectedLinesRange()

        var lines: [(start: Int, contents: String, lineBreak: String)] = []
        var location = block.location
        repeat {
            var start = 0, end = 0, contentsEnd = 0
            text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
            lines.append((
                start,
                text.substring(with: NSRange(location: start, length: contentsEnd - start)),
                text.substring(with: NSRange(location: contentsEnd, length: end - contentsEnd))
            ))
            location = end
        } while location < NSMaxRange(block)

        let edits = transform(lines.map(\.contents))
        guard edits.contains(where: { $0 != nil }) else { return }

        var replacement = ""
        var applied: [(position: Int, remove: Int, insert: Int)] = []
        for (line, edit) in zip(lines, edits) {
            guard let edit else {
                replacement += line.contents + line.lineBreak
                continue
            }
            let contents = line.contents as NSString
            let column = min(edit.column, contents.length)
            let remove = min(edit.remove, contents.length - column)
            replacement += contents.substring(to: column) + edit.insert
                + contents.substring(from: column + remove) + line.lineBreak
            applied.append((line.start + column, remove, (edit.insert as NSString).length))
        }

        let selection = selectedRange()
        func map(_ position: Int, isSelectionStart: Bool) -> Int {
            var shift = 0
            for edit in applied {
                if position > edit.position + edit.remove
                    || (position == edit.position + edit.remove && !(isSelectionStart && selection.length > 0 && edit.remove == 0)) {
                    shift += edit.insert - edit.remove
                } else if position > edit.position {
                    return edit.position + shift + min(position - edit.position, edit.insert)
                }
            }
            return position + shift
        }
        let start = map(selection.location, isSelectionStart: true)
        let end = selection.length > 0 ? map(NSMaxRange(selection), isSelectionStart: false) : start

        applyEdit(in: block, with: replacement, selecting: NSRange(location: start, length: max(0, end - start)),
                  actionName: actionName)
    }

    /// One undoable replacement that leaves `selection` selected. Undo puts back the selection from before the
    /// edit, and redo the one after it, where the text view would select the text it put back.
    func applyEdit(in range: NSRange, with replacement: String, selecting selection: NSRange, actionName: String) {
        guard shouldChangeText(in: range, replacementString: replacement) else { return }
        makeEdit(actionName: actionName) {
            replaceCharacters(in: range, with: replacement)
            didChangeText()
            setSelectedRange(selection)
        }
    }

    /// Replaces each of `ranges`, which are in order and don't overlap, in one undoable step (Replace in Project).
    /// The selection stays on the text it was on.
    func applyEdits(in ranges: [NSRange], with replacement: String, actionName: String) {
        guard !ranges.isEmpty else { return }
        let growth = (replacement as NSString).length
        func moved(_ position: Int) -> Int {
            var shift = 0
            for range in ranges where range.location < position {
                // From inside a replaced range, to the end of what replaced it.
                if position < NSMaxRange(range) { return range.location + shift + growth }
                shift += growth - range.length
            }
            return position + shift
        }
        let selection = selectedRange()
        let start = moved(selection.location)
        let end = moved(NSMaxRange(selection))

        changeText(in: ranges, with: ranges.map { _ in replacement }) {
            makeEdit(actionName: actionName) {
                textStorage?.beginEditing()
                for range in ranges.reversed() {
                    replaceCharacters(in: range, with: replacement)
                }
                textStorage?.endEditing()
                didChangeText()
                setSelectedRange(NSRange(location: start, length: max(0, end - start)))
            }
        }
    }

    /// `shouldChangeText` for several ranges at once, in the text's order, then `edit`, which makes the change, if
    /// it is allowed (returns whether it was). The other editors on the text are told each range, so their carets
    /// stay beside the same text, through undo and redo too.
    @discardableResult
    func changeText(in ranges: [NSRange], with strings: [String], _ edit: () -> Void) -> Bool {
        let replacements = ranges.count > 1
            ? zip(ranges, strings).map { LineText.Replacement(range: $0, length: ($1 as NSString).length) }
            : []
        breakUndoCoalescing()
        // Steps are undone last to first, and redone so too. Redo's is registered before `shouldChangeText`, where
        // the text view registers its own, and undo's after the change: each runs ahead of the text changing.
        if !replacements.isEmpty { registerReplacementUndo(setting: nil, thenRegistering: replacements) }
        guard shouldChangeText(inRanges: ranges.map { NSValue(range: $0) }, replacementStrings: strings) else { return false }
        edit()
        if !replacements.isEmpty {
            registerReplacementUndo(setting: LineText.inverted(replacements), thenRegistering: nil)
        }
        return true
    }

    /// Runs `edit`, a change `shouldChangeText` has allowed, as its own undo step that keeps the selection: undo
    /// puts back the selection from before `edit`, and redo the one `edit` leaves, where the text view would select
    /// the text it put back.
    func makeEdit(actionName: String, _ edit: () -> Void) {
        // Run last when undoing, so the selection comes back after the text does.
        registerSelectionUndo(setting: selectedRange(), thenRegistering: nil)
        breakUndoCoalescing()
        edit()
        // Run last when redoing.
        registerSelectionUndo(setting: nil, thenRegistering: selectedRange())
        undoManager?.setActionName(actionName)
    }

    /// An undo step that selects `setting`, if given, and registers the opposite step, which selects
    /// `thenRegistering`: `registerCaretUndo` for the one selection.
    private func registerSelectionUndo(setting: NSRange?, thenRegistering next: NSRange?) {
        undoManager?.registerUndo(withTarget: self) { view in
            view.registerSelectionUndo(setting: next, thenRegistering: setting)
            guard let setting else { return }
            // Once the undo is through: the text view selects what it changed after the step's other actions run.
            DispatchQueue.main.async {
                let length = (view.string as NSString).length
                let location = min(setting.location, length)
                view.setSelectedRange(NSRange(location: location, length: min(setting.length, length - location)))
            }
        }
    }

    /// As `registerSelectionUndo`, for what the text change of an undo or redo step replaces.
    private func registerReplacementUndo(setting: [LineText.Replacement]?, thenRegistering next: [LineText.Replacement]?) {
        undoManager?.registerUndo(withTarget: self) { view in
            view.registerReplacementUndo(setting: next, thenRegistering: setting)
            if let setting { (view.delegate as? TextController)?.announce(setting) }
        }
    }

    private static func isIndentCharacter(_ character: unichar) -> Bool {
        character == 0x20 || character == 0x09
    }

    private static func closer(for opener: unichar) -> unichar? {
        switch opener {
        case 0x7B /* { */: 0x7D /* } */
        case 0x5B /* [ */: 0x5D /* ] */
        case 0x28 /* ( */: 0x29 /* ) */
        default: nil
        }
    }

    /// UTF-16 length of the line's leading spaces and tabs.
    private static func indentLength(_ line: String) -> Int {
        line.utf16.prefix { $0 == 0x20 || $0 == 0x09 }.count
    }

    private static func trimmingIndent(_ line: String) -> String {
        (line as NSString).substring(from: indentLength(line))
    }
}
