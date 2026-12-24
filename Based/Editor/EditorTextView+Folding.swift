import AppKit

/// Folded code in the text: the "•••" after a line with lines folded under it, which
/// opens them when clicked, and the shade behind the block the ribbon points out.
/// The folds themselves are in `CodeFolding`, and the ribbon in `LineNumberRulerView`.
extension EditorTextView {
    /// The folded regions whose line is on screen in `rect`, and where their "•••" goes.
    private func foldBadges(in rect: NSRect) -> [(region: FoldingRegion, frame: NSRect)] {
        guard let folding, !folding.folded.isEmpty,
              let layoutManager = textLayoutManager,
              let contentManager = layoutManager.textContentManager,
              let font else { return [] }
        let origin = textContainerOrigin
        let charWidth = (" " as NSString).size(withAttributes: [.font: font]).width
        let documentStart = layoutManager.documentRange.location
        return folding.folded.compactMap { region in
            guard !folding.isHidden(region.header),
                  let location = contentManager.location(documentStart, offsetBy: region.header),
                  let fragment = layoutManager.textLayoutFragment(for: location),
                  let line = fragment.textLineFragments.last else { return nil }
            let frame = fragment.layoutFragmentFrame
            let bounds = line.typographicBounds
            let height = (font.ascender - font.descender).rounded()
            // Clear of the mark for the line's end, when those are shown.
            let gap = charWidth * (showsInvisibles ? 1.75 : 0.75)
            let badge = NSRect(
                x: origin.x + frame.minX + bounds.maxX + gap,
                y: (origin.y + frame.minY + bounds.minY + line.glyphOrigin.y - font.ascender).rounded(),
                width: (charWidth * 3).rounded(), height: height
            )
            return badge.intersects(rect) ? (region, badge) : nil
        }
    }

    func drawFoldBadges(in dirtyRect: NSRect) {
        for (_, frame) in foldBadges(in: dirtyRect) {
            SyntaxTheme.foldBadge.setFill()
            NSBezierPath(roundedRect: frame, xRadius: frame.height / 3, yRadius: frame.height / 3).fill()
            SyntaxTheme.currentLineNumber.setFill()
            let size = max(2, (frame.height / 6).rounded())
            for step in -1...1 {
                let x = frame.midX + CGFloat(step) * size * 2
                NSBezierPath(ovalIn: NSRect(x: x - size / 2, y: frame.midY - size / 2, width: size, height: size)).fill()
            }
        }
    }

    /// The folded region whose "•••" is at `point`, in this view's coordinates.
    func foldBadge(at point: NSPoint) -> FoldingRegion? {
        foldBadges(in: visibleRect).first { $0.frame.insetBy(dx: -2, dy: -2).contains(point) }?.region
    }

    /// Shades the lines of the block the pointer is on in the ribbon.
    func drawPointedOutRegion(in dirtyRect: NSRect) {
        guard let region = pointedOutRegion,
              let layoutManager = textLayoutManager,
              let contentManager = layoutManager.textContentManager else { return }
        let origin = textContainerOrigin
        let documentStart = layoutManager.documentRange.location
        let top = CGPoint(x: 0, y: max(0, dirtyRect.minY - origin.y))
        let start = layoutManager.textLayoutFragment(for: top)?.rangeInElement.location ?? documentStart
        var shade: NSRect?
        layoutManager.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { fragment in
            let frame = fragment.layoutFragmentFrame
            guard frame.minY + origin.y <= dirtyRect.maxY else { return false }
            let offset = contentManager.offset(from: documentStart, to: fragment.rangeInElement.location)
            guard offset <= region.last else { return false }
            if offset >= region.header {
                let row = NSRect(x: visibleRect.minX, y: origin.y + frame.minY, width: visibleRect.width, height: frame.height)
                shade = shade?.union(row) ?? row
            }
            return true
        }
        guard let shade else { return }
        SyntaxTheme.pointedOutRegion.setFill()
        NSBezierPath(roundedRect: shade, xRadius: 4, yRadius: 4).fill()
    }

    // MARK: Commands

    /// The Editor menu's folding commands, with their keys and in the command palette. The text view takes them
    /// from the menu, through the responder chain; its `TextController` runs them, as it knows the file's other panes.
    enum FoldCommand {
        /// The innermost open block around the cursor's line, as Xcode's Fold: again folds the block around that.
        case fold
        /// The folds whose first line is selected, or is the cursor's.
        case unfold
        case foldAll
        case unfoldAll
    }

    @objc func foldCode(_ sender: Any?) { onFoldCommand?(.fold) }
    @objc func unfoldCode(_ sender: Any?) { onFoldCommand?(.unfold) }
    @objc func foldAllCode(_ sender: Any?) { onFoldCommand?(.foldAll) }
    @objc func unfoldAllCode(_ sender: Any?) { onFoldCommand?(.unfoldAll) }

    /// → from the end of a line with lines folded under it goes to the line shown after
    /// them, as the other movements do. AppKit steps to the first hidden one.
    func moveRightPastFold() -> Bool {
        let selection = selectedRange()
        guard let folding, selection.length == 0 else { return false }
        let text = string as NSString
        guard selection.location < text.length else { return false }
        let next = NSMaxRange(text.rangeOfComposedCharacterSequence(at: selection.location))
        guard let fold = folding.hidden.first(where: { $0.location == next }) else { return false }
        setSelectedRange(NSRange(location: NSMaxRange(fold), length: 0))
        scrollRangeToVisible(selectedRange())
        return true
    }

    /// ⌃F, the home-row twin of →, passes a fold as → does.
    override func moveForward(_ sender: Any?) {
        if hasExtraCarets || !moveRightPastFold() { super.moveForward(sender) }
    }

    /// Takes the cursor or the ends of the selection out of `range`, which is about to be
    /// folded: it would open again otherwise.
    func moveSelection(outOf range: NSRange) {
        removeExtraCarets()
        let text = string as NSString
        var lineEnd = 0
        text.getLineStart(nil, end: nil, contentsEnd: &lineEnd, for: NSRange(location: max(range.location - 1, 0), length: 0))
        let endsText = NSMaxRange(range) == text.length
        func moved(_ position: Int) -> Int {
            NSLocationInRange(position, range) || (endsText && position == text.length) ? lineEnd : position
        }
        let selection = selectedRange()
        // All of it selected stays selected: only an end inside would open the fold.
        if selection.length > 0, selection.location < range.location, NSMaxRange(selection) >= NSMaxRange(range) { return }
        let start = moved(selection.location)
        let new = NSRange(location: start, length: max(0, moved(NSMaxRange(selection)) - start))
        if new != selection { setSelectedRange(new) }
    }
}
