import AppKit

/// Where the editor's cursor is and how big, from TextKit 2's own layout.
enum CursorGeometry {
    static let barWidth: CGFloat = 2
    static let underlineHeight: CGFloat = 2

    /// The caret's place: the box of its font on its line (ascender to descender, on the baseline), with the
    /// caret's x as `minX`, in the text view's coordinates, and the width of the character after it. The box,
    /// not the line: the editor's lines have room above the letters (line spacing), which made a block taller
    /// than a letter, and taller than the one in Settings (seen in 0.19.3).
    struct Caret: Equatable {
        var line: CGRect
        var advance: CGFloat
    }

    /// The cursor's frame for `caret`, on whole device pixels.
    static func frame(_ style: CursorStyle, caret: Caret, scale: CGFloat) -> CGRect {
        let line = caret.line
        let rect: CGRect
        switch style {
        case .standard, .bar:
            rect = CGRect(x: line.minX, y: line.minY, width: barWidth, height: line.height)
        case .block:
            rect = CGRect(x: line.minX, y: line.minY, width: caret.advance, height: line.height)
        case .underline:
            rect = CGRect(x: line.minX, y: line.maxY - underlineHeight, width: caret.advance, height: underlineHeight)
        }
        return snapped(rect, scale: scale)
    }

    /// The outline of rectangles taken together (the convex hull of their corners), for the comet's streak.
    static func hull(of rects: [CGRect]) -> [CGPoint] {
        var corners: [CGPoint] = []
        for rect in rects {
            corners.append(CGPoint(x: rect.minX, y: rect.minY))
            corners.append(CGPoint(x: rect.maxX, y: rect.minY))
            corners.append(CGPoint(x: rect.maxX, y: rect.maxY))
            corners.append(CGPoint(x: rect.minX, y: rect.maxY))
        }
        let points = corners.sorted { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }
        func cross(_ o: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
            let left = (a.x - o.x) * (b.y - o.y)
            let right = (a.y - o.y) * (b.x - o.x)
            return left - right
        }
        func chain(_ points: [CGPoint]) -> [CGPoint] {
            var out: [CGPoint] = []
            for p in points {
                while out.count >= 2, cross(out[out.count - 2], out[out.count - 1], p) <= 0 { out.removeLast() }
                out.append(p)
            }
            return Array(out.dropLast())
        }
        return chain(points) + chain(points.reversed())
    }

    private static func snapped(_ rect: CGRect, scale: CGFloat) -> CGRect {
        let scale = max(scale, 1)
        func snap(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
        let minX = snap(rect.minX), minY = snap(rect.minY)
        return CGRect(x: minX, y: minY, width: max(snap(rect.maxX) - minX, 1 / scale), height: max(snap(rect.maxY) - minY, 1 / scale))
    }

    /// The caret at `location` (a UTF-16 offset) in `textView`, which uses TextKit 2; nil without a layout.
    @MainActor
    static func caret(at location: Int, in textView: NSTextView) -> Caret? {
        guard let layoutManager = textView.textLayoutManager,
              let contentManager = layoutManager.textContentManager,
              let start = contentManager.location(contentManager.documentRange.location, offsetBy: location)
        else { return nil }
        guard let fragment = fragment(containing: start, in: layoutManager, contentManager: contentManager) else {
            // An empty document has no layout fragment: its one line is the font's, at the top.
            guard location == 0 else { return nil }
            // TextKit puts the line's spacing above the letters and the baseline the descender, rounded up, above
            // the line's foot (measured: Menlo 15 and Iosevka 20 with the editor's spacing).
            let origin = textView.textContainerOrigin
            let font = font(at: 0, in: textView)
            let baseline = origin.y + emptyLineHeight(of: textView) - ceil(-font.descender)
            return Caret(line: box(x: origin.x + (textView.textContainer?.lineFragmentPadding ?? 0), baseline: baseline, font: font),
                         advance: spaceAdvance(of: textView))
        }

        let offset = contentManager.offset(from: fragment.rangeInElement.location, to: start)
        let lines = fragment.textLineFragments
        guard !lines.isEmpty else { return nil }
        // The line the caret is on: where it is inside a line's characters, else the last (the end of the text).
        let line = lines.first { NSLocationInRange(offset, $0.characterRange) } ?? lines[lines.count - 1]
        let origin = textView.textContainerOrigin
        let bounds = line.typographicBounds
        let x = fragment.layoutFragmentFrame.minX + bounds.minX + line.locationForCharacter(at: offset).x + origin.x
        let baseline = fragment.layoutFragmentFrame.minY + bounds.minY + line.glyphOrigin.y + origin.y
        let lineRect = box(x: x, baseline: baseline, font: font(at: location, in: textView))

        // The width of the character the caret is in front of; a space's at the end of a line, a text, or
        // in an empty document.
        let string = textView.string as NSString
        var advance: CGFloat?
        if location < string.length {
            let character = string.rangeOfComposedCharacterSequence(at: location)
            let isBreak = string.substring(with: character).rangeOfCharacter(from: .newlines) != nil
            let end = offset + character.length
            if !isBreak, NSLocationInRange(offset, line.characterRange), end <= NSMaxRange(line.characterRange) {
                let endX = end == NSMaxRange(line.characterRange) ? bounds.width : line.locationForCharacter(at: end).x
                let startX = line.locationForCharacter(at: offset).x
                advance = endX - startX
            }
        }
        let width = advance.flatMap { $0 > 0.5 ? $0 : nil } ?? spaceAdvance(of: textView)
        return Caret(line: lineRect, advance: width)
    }

    /// The layout fragment that holds `location`, or the last one when it is at the end of the text (a
    /// location at the end is in no fragment's range, except the empty line after a final newline).
    @MainActor
    private static func fragment(containing location: NSTextLocation, in layoutManager: NSTextLayoutManager,
                                 contentManager: NSTextContentManager) -> NSTextLayoutFragment? {
        if let fragment = layoutManager.textLayoutFragment(for: location) { return fragment }
        var last: NSTextLayoutFragment?
        layoutManager.enumerateTextLayoutFragments(from: layoutManager.documentRange.endLocation,
                                                   options: [.reverse, .ensuresLayout]) { fragment in
            last = fragment
            return false
        }
        return last
    }

    /// A font's box at a baseline: from its ascender down to its descender (and its leading, which is 0 in
    /// the editor's fonts), as the preview in Settings draws it.
    private static func box(x: CGFloat, baseline: CGFloat, font: NSFont) -> CGRect {
        CGRect(x: x, y: baseline - font.ascender, width: 0, height: font.ascender - font.descender + font.leading)
    }

    /// The font of the character at `location`, or of the one before it at the end of the text; the typing
    /// font in an empty document.
    @MainActor
    static func font(at location: Int, in textView: NSTextView) -> NSFont {
        if let storage = textView.textStorage, storage.length > 0,
           let font = storage.attribute(.font, at: min(location, storage.length - 1), effectiveRange: nil) as? NSFont {
            return font
        }
        return (textView.typingAttributes[.font] as? NSFont) ?? textView.font ?? .monospacedSystemFont(ofSize: 13, weight: .regular)
    }

    /// One line of the typing attributes' font and paragraph style (its line height).
    @MainActor
    private static func emptyLineHeight(of textView: NSTextView) -> CGFloat {
        let sample = NSAttributedString(string: " ", attributes: textView.typingAttributes)
        return ceil(sample.boundingRect(with: NSSize(width: 1000, height: 1000), options: .usesLineFragmentOrigin).height)
    }

    @MainActor
    private static func spaceAdvance(of textView: NSTextView) -> CGFloat {
        let font = (textView.typingAttributes[.font] as? NSFont) ?? textView.font ?? .monospacedSystemFont(ofSize: 13, weight: .regular)
        return (" " as NSString).size(withAttributes: [.font: font]).width
    }
}
