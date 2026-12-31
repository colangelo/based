import AppKit

/// A line-number gutter for a TextKit 2 `NSTextView`.
///
/// Numbers count logical lines (separated by `\n`, `\r\n` or `\r`), so a wrapped
/// line shows a single number. Only the visible layout fragments are drawn, and
/// no background is painted, so the editor card's glass shows through.
///
/// The code folding ribbon runs between the numbers and the text, as in Xcode: a strip
/// beside each block, darker for the blocks inside it. Clicking it folds the innermost
/// block there, or opens it again.
final class LineNumberRulerView: NSRulerView {
    private weak var textView: EditorTextView?

    /// UTF-16 offset where each line starts; rebuilt lazily after edits.
    private var lineStarts: [Int] = [0]
    private var lineStartsAreStale = true

    private var font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    private let leadingPadding: CGFloat = 10
    /// Room between the numbers and the code, as in VS Code: two digits' width, at least 18 points.
    private var trailingPadding: CGFloat = 18

    /// Either part can be shown without the other.
    var showsNumbers = EditorSettings.shared.showsLineNumbers {
        didSet { if showsNumbers != oldValue { updateThickness() } }
    }
    var showsRibbon = EditorSettings.shared.showsFoldingRibbon {
        didSet { if showsRibbon != oldValue { updateThickness() } }
    }
    private static let ribbonWidth: CGFloat = 7
    /// Between the ribbon and the text, and before it when there are no numbers. With the numbers, the ribbon sits
    /// in the room after them, as VS Code's folding marks do, so the gutter keeps its width.
    private static let ribbonMargin: CGFloat = 2

    init(textView: EditorTextView, scrollView: NSScrollView, editorFontSize: CGFloat) {
        self.textView = textView
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        font = Self.font(forEditorSize: editorFontSize)
        clientView = textView
        reservedThicknessForMarkers = 0
        reservedThicknessForAccessoryView = 0

        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(setNeedsRedraw),
            name: NSView.boundsDidChangeNotification, object: scrollView.contentView
        )
        textView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(setNeedsRedraw),
            name: NSView.frameDidChangeNotification, object: textView
        )

        rebuildLineStartsIfNeeded()
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    /// Vibrant label colors blend with the glass behind the card and wash out in dark mode.
    override var allowsVibrancy: Bool { false }

    /// The numbers use the editor's own font, face and size, as in VS Code.
    private static func font(forEditorSize size: CGFloat) -> NSFont {
        EditorSettings.shared.editorFont(ofSize: size)
    }

    /// Call when the editor's font size changes.
    func setEditorFontSize(_ size: CGFloat) {
        font = Self.font(forEditorSize: size)
        updateThickness()
        needsDisplay = true
    }

    /// Call after the text changes.
    func textDidChange() {
        lineStartsAreStale = true
        rebuildLineStartsIfNeeded()
        needsDisplay = true
    }

    /// The 1-based line containing the UTF-16 `offset`.
    func lineNumber(at offset: Int) -> Int {
        rebuildLineStartsIfNeeded()
        var low = 0
        var high = lineStarts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lineStarts[mid] <= offset { low = mid } else { high = mid - 1 }
        }
        return low + 1
    }

    /// Where the 1-based `line` starts, clamped to the last line.
    func offset(ofLine line: Int) -> Int {
        rebuildLineStartsIfNeeded()
        return lineStarts[min(max(line, 1), lineStarts.count) - 1]
    }

    var lineCount: Int {
        rebuildLineStartsIfNeeded()
        return lineStarts.count
    }

    @objc func setNeedsRedraw() {
        needsDisplay = true
        // The text may have moved under a pointer that didn't.
        if textView?.pointedOutRegion != nil { pointOutRegionAtPointer() }
    }

    // MARK: Drawing

    /// A line on screen: its index, and where it is in this view.
    private struct Row {
        var line: Int
        var minY: CGFloat
        var maxY: CGFloat
    }

    /// Draws numbers and the ribbon only; skipping `super` keeps the ruler's default background off the glass.
    override func draw(_ dirtyRect: NSRect) {
        guard let textView,
              let layoutManager = textView.textLayoutManager,
              let contentManager = layoutManager.textContentManager else { return }
        rebuildLineStartsIfNeeded()

        let origin = textView.textContainerOrigin
        let visible = textView.visibleRect
        let top = CGPoint(x: 0, y: max(0, visible.minY - origin.y))
        let bottom = visible.maxY - origin.y
        let documentStart = layoutManager.documentRange.location
        let start = layoutManager.textLayoutFragment(for: top)?.rangeInElement.location ?? documentStart

        let currentLine = lineIndex(for: textView.selectedRange().location)
        let context = NSGraphicsContext.current?.cgContext
        context?.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        var lastDrawn = -1
        var rows: [Row] = []

        layoutManager.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout, .ensuresExtraLineFragment]) { fragment in
            let frame = fragment.layoutFragmentFrame
            guard frame.minY <= bottom else { return false }
            let fragmentOffset = contentManager.offset(from: documentStart, to: fragment.rangeInElement.location)
            if showsRibbon {
                let top = convert(NSPoint(x: 0, y: origin.y + frame.minY), from: textView).y
                // Without the empty line at the end of the text, which is in no block.
                let height = fragment.textLineFragments.last { $0.characterRange.length > 0 }?.typographicBounds.maxY ?? frame.height
                rows.append(Row(line: lineIndex(for: fragmentOffset), minY: top, maxY: top + height))
            }
            guard showsNumbers else { return true }

            for line in fragment.textLineFragments {
                let offset = fragmentOffset + line.characterRange.location
                let index = lineIndex(for: offset)
                // Wrapped continuations don't start a line; the extra fragment can repeat one.
                guard lineStarts[index] == offset, index != lastDrawn else { continue }
                lastDrawn = index

                let baseline = origin.y + frame.minY + line.typographicBounds.minY + line.glyphOrigin.y
                let y = convert(NSPoint(x: 0, y: baseline), from: textView).y
                let label = label(for: index + 1)
                (index == currentLine ? SyntaxTheme.currentLineNumber : SyntaxTheme.lineNumber).setFill()
                // At the baseline. Placed by the line's top, a font whose line height exceeds ascender + descender
                // (Iosevka: 3 pt at 20 pt) sat that much below the text.
                context?.textPosition = CGPoint(x: bounds.width - trailingPadding - label.width, y: y)
                if let context { CTLineDraw(label.line, context) }
            }
            return true
        }
        drawRibbon(beside: rows)
    }

    /// The numbers typeset so far, in `labelFont`. The gutter is drawn again at every step of a scroll or a window
    /// resize, and typesetting each number again took more time than anything else there (#177).
    private var labels: [Int: (line: CTLine, width: CGFloat)] = [:]
    private var labelFont: NSFont?

    private func label(for number: Int) -> (line: CTLine, width: CGFloat) {
        // More than any screen shows, so a long scroll through a long file doesn't keep them all.
        if labelFont !== font || labels.count > 2000 {
            labels.removeAll(keepingCapacity: true)
            labelFont = font
        }
        if let label = labels[number] { return label }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "\(number)", attributes: [
            .font: font,
            // The color is the context's: the cursor's line has another one.
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ]))
        let label = (line, CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
        labels[number] = label
        return label
    }

    // MARK: Folding ribbon

    private var ribbonRect: NSRect {
        NSRect(x: bounds.width - Self.ribbonMargin - Self.ribbonWidth, y: 0, width: Self.ribbonWidth, height: bounds.height)
    }

    private func drawRibbon(beside rows: [Row]) {
        guard showsRibbon, let textView, let folding = textView.folding,
              let first = rows.first, let last = rows.last else { return }
        let strip = ribbonRect
        let pointedOut = textView.pointedOutRegion
        let lastOffset = lineStarts[last.line]
        let firstOffset = lineStarts[first.line]

        /// Where `region` is beside the lines on screen. Its lines off screen put its ends
        /// past the edges; `nil` for one that's folded away inside another.
        func extent(of region: FoldingRegion) -> (minY: CGFloat, maxY: CGFloat, top: Row?, bottom: Row?)? {
            let top = row(ofLine: lineIndex(for: region.header), in: rows)
            if region.header >= firstOffset, top == nil { return nil }
            // Up to the line its last one is folded under, when nothing else closes it.
            let end = folding.visibleOffset(for: region.last)
            guard end >= firstOffset else { return nil }
            let bottom = row(ofLine: lineIndex(for: end), in: rows)
            return (top?.minY ?? first.minY - 20, bottom?.maxY ?? last.maxY + 20, top, bottom)
        }

        for region in folding.regions {
            guard region.header <= lastOffset else { break }
            guard region.last >= firstOffset, region != pointedOut, let extent = extent(of: region) else { continue }
            fill(strip, from: extent.minY, to: extent.maxY, with: SyntaxTheme.foldingRibbon)
            if folding.isFolded(region), let top = extent.top {
                drawChevron("chevron.right", in: strip, midY: (top.minY + top.maxY) / 2)
            }
        }
        // Over the others, with arrows at the ends that show which way they'd go.
        guard let pointedOut, let extent = extent(of: pointedOut) else { return }
        fill(strip, from: extent.minY, to: extent.maxY, with: SyntaxTheme.pointedOutRibbon)
        if folding.isFolded(pointedOut) {
            if let top = extent.top { drawChevron("chevron.right", in: strip, midY: (top.minY + top.maxY) / 2) }
        } else {
            if let top = extent.top { drawChevron("chevron.down", in: strip, midY: (top.minY + top.maxY) / 2) }
            if let bottom = extent.bottom { drawChevron("chevron.up", in: strip, midY: (bottom.minY + bottom.maxY) / 2) }
        }
    }

    private func fill(_ strip: NSRect, from minY: CGFloat, to maxY: CGFloat, with color: NSColor) {
        color.setFill()
        // A hair short, so that one block ending where the next begins reads as two.
        let rect = NSRect(x: strip.minX, y: minY + 0.5, width: strip.width, height: max(0, maxY - minY - 1))
        NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2).fill()
    }

    private func drawChevron(_ name: String, in strip: NSRect, midY: CGFloat) {
        let configuration = NSImage.SymbolConfiguration(pointSize: 6, weight: .heavy)
            .applying(.init(paletteColors: [SyntaxTheme.currentLineNumber]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) else { return }
        let size = image.size
        image.draw(in: NSRect(x: strip.midX - size.width / 2, y: midY - size.height / 2, width: size.width, height: size.height))
    }

    private func row(ofLine line: Int, in rows: [Row]) -> Row? {
        var low = 0
        var high = rows.count
        while low < high {
            let mid = (low + high) / 2
            if rows[mid].line < line { low = mid + 1 } else { high = mid }
        }
        return low < rows.count && rows[low].line == line ? rows[low] : nil
    }

    /// The innermost block beside `point`, in this view's coordinates.
    private func region(at point: NSPoint) -> FoldingRegion? {
        guard showsRibbon, let textView, let folding = textView.folding,
              // Up to the text, and a little into the numbers: the strip is thin.
              point.x >= ribbonRect.minX - 3, bounds.contains(point),
              let layoutManager = textView.textLayoutManager,
              let contentManager = layoutManager.textContentManager else { return nil }
        let y = convert(point, to: textView).y - textView.textContainerOrigin.y
        guard y >= 0, let fragment = layoutManager.textLayoutFragment(for: CGPoint(x: 0, y: y)),
              fragment.layoutFragmentFrame.maxY >= y else { return nil }
        let offset = contentManager.offset(from: layoutManager.documentRange.location, to: fragment.rangeInElement.location)
        return folding.regions.last { $0.header <= offset && $0.last >= offset && !folding.isHidden($0.header) }
    }

    private func pointOutRegionAtPointer() {
        guard let window else { return }
        textView?.pointedOutRegion = region(at: convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self
        ))
    }

    override func mouseMoved(with event: NSEvent) {
        pointOut(region(at: convert(event.locationInWindow, from: nil)))
    }

    override func mouseEntered(with event: NSEvent) {
        pointOut(region(at: convert(event.locationInWindow, from: nil)))
    }

    override func mouseExited(with event: NSEvent) {
        pointOut(nil)
    }

    private func pointOut(_ region: FoldingRegion?) {
        guard let textView, textView.pointedOutRegion != region else { return }
        textView.pointedOutRegion = region
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard let region = region(at: convert(event.locationInWindow, from: nil)) else { return super.mouseDown(with: event) }
        textView?.onToggleFold?(region)
        pointOutRegionAtPointer()
    }

    /// A ruler's own asks for a tab stop to add, which means nothing here.
    override func accessibilityPerformPress() -> Bool { false }

    // MARK: Line index

    private func lineIndex(for offset: Int) -> Int {
        var low = 0
        var high = lineStarts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lineStarts[mid] <= offset {
                low = mid
            } else {
                high = mid - 1
            }
        }
        return low
    }

    private func rebuildLineStartsIfNeeded() {
        guard lineStartsAreStale, let storage = textView?.textStorage else { return }
        lineStartsAreStale = false

        let text = storage.string as NSString
        let length = text.length
        var starts = [0]
        let chunk = 8192
        var buffer = [unichar](repeating: 0, count: chunk)
        var location = 0
        var previousWasCR = false

        while location < length {
            let count = min(chunk, length - location)
            text.getCharacters(&buffer, range: NSRange(location: location, length: count))
            for i in 0..<count {
                switch buffer[i] {
                case 0x0D: // \r
                    starts.append(location + i + 1)
                    previousWasCR = true
                case 0x0A: // \n, folded into a preceding \r
                    if previousWasCR {
                        starts[starts.count - 1] = location + i + 1
                    } else {
                        starts.append(location + i + 1)
                    }
                    previousWasCR = false
                default:
                    previousWasCR = false
                }
            }
            location += count
        }
        lineStarts = starts
        updateThickness()
    }

    /// Fits the widest line number, with room for at least three digits; the ribbon goes in the room after them, or
    /// is the whole gutter without them.
    private func updateThickness() {
        let thickness: CGFloat
        if showsNumbers {
            let digits = max(3, String(lineStarts.count).count)
            let digitWidth = NSAttributedString(string: "8", attributes: [.font: font]).size().width
            trailingPadding = max(18, (digitWidth * 2).rounded())
            thickness = ceil(leadingPadding + CGFloat(digits) * digitWidth + trailingPadding)
        } else {
            thickness = showsRibbon ? Self.ribbonWidth + Self.ribbonMargin * 2 : 0
        }
        if ruleThickness != thickness {
            ruleThickness = thickness
        }
    }
}
