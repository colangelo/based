import AppKit

/// Keeps very long lines (a minified file's) from hanging the editor.
///
/// TextKit 2 lays out and draws a paragraph as one `NSTextLayoutFragment`. With word
/// wrap on, a line of a few megabytes is one fragment of thousands of rows, and the
/// stock fragment draws every one of them whenever any part of it needs drawing:
/// tens of seconds for each redraw. `ClippedLayoutFragment` draws only the rows in
/// the area being drawn.
final class LongLineLayout: NSObject, NSTextLayoutManagerDelegate {
    /// The editors' layout managers all use this one; their `delegate` is weak.
    static let shared = LongLineLayout()

    func textLayoutManager(
        _ textLayoutManager: NSTextLayoutManager,
        textLayoutFragmentFor location: any NSTextLocation,
        in textElement: NSTextElement
    ) -> NSTextLayoutFragment {
        ClippedLayoutFragment(textElement: textElement, range: textElement.elementRange)
    }
}

/// A layout fragment that, when it has many rows, draws only those inside the
/// context's clip. Fragments with few rows draw as usual.
final class ClippedLayoutFragment: NSTextLayoutFragment {
    /// Below this many rows, the stock drawing is cheap enough and is kept as is.
    private static let clippingRowCount = 64

    override func draw(at point: CGPoint, in context: CGContext) {
        let lines = textLineFragments
        guard lines.count >= Self.clippingRowCount else {
            super.draw(at: point, in: context)
            return
        }
        let clip = context.boundingBoxOfClipPath
        // Rows are in order from the top, so find the first visible one by bisection.
        var low = 0
        var high = lines.count
        while low < high {
            let mid = (low + high) / 2
            if point.y + lines[mid].typographicBounds.maxY < clip.minY {
                low = mid + 1
            } else {
                high = mid
            }
        }
        for line in lines[low...] {
            let bounds = line.typographicBounds
            guard point.y + bounds.minY <= clip.maxY else { break }
            line.draw(at: CGPoint(x: point.x + bounds.minX, y: point.y + bounds.minY), in: context)
        }
    }
}

extension NSTextLayoutManager {
    /// The start of the line at `point`, to draw from there. Just after an edit the line may have no layout for a moment;
    /// then the first line laid out for the view, as from the start of the file all the text above it would be laid
    /// out: half a second at the first letter typed after a jump far down a Markdown file of 3,000 lines (#173).
    func locationDrawn(at point: CGPoint) -> NSTextLocation {
        if let line = textLayoutFragment(for: point) { return line.rangeInElement.location }
        guard let first = textViewportLayoutController.viewportRange?.location, documentRange.contains(first) else {
            return documentRange.location
        }
        return first
    }
}
