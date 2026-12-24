import AppKit

/// Plays lines folding away, or coming back, over an editor.
///
/// The text's layout changes in one step, so what moves is pictures of the editor: the
/// lines being folded close up from below, and the ones after them slide into place. The
/// editor has its new layout already, and shows again when the pictures are done.
final class FoldAnimation: NSView {
    static let duration: TimeInterval = 0.2

    /// The editor as it looks at one moment, in `container`'s coordinates.
    struct Snapshot {
        fileprivate struct Part {
            var image: CGImage
            var frame: NSRect
        }
        fileprivate var parts: [Part]
        /// Where the line that opens the region ends.
        fileprivate var headerMaxY: CGFloat

        /// `nil` when `region`'s line isn't on screen: there's nothing to follow then.
        init?(of textView: EditorTextView, region: FoldingRegion, in container: NSView) {
            guard let headerMaxY = FoldAnimation.headerMaxY(of: region, in: textView) else { return nil }
            self.headerMaxY = container.convert(NSPoint(x: 0, y: headerMaxY), from: textView).y
            parts = []

            // Beside the ruler only: text scrolled sideways runs on under it.
            var visible = textView.visibleRect
            if let scrollView = textView.enclosingScrollView, scrollView.rulersVisible,
               let ruler = scrollView.verticalRulerView {
                let edge = textView.convert(NSPoint(x: ruler.bounds.maxX, y: 0), from: ruler).x
                visible.size.width = max(0, visible.maxX - max(edge, visible.minX))
                visible.origin.x = max(edge, visible.minX)
                add(ruler, ruler.visibleRect, in: container)
            }
            add(textView, visible, in: container)
            if parts.isEmpty { return nil }
        }

        private mutating func add(_ view: NSView, _ rect: NSRect, in container: NSView) {
            guard rect.width >= 1, rect.height >= 1, let bitmap = view.bitmapImageRepForCachingDisplay(in: rect) else { return }
            view.cacheDisplay(in: rect, to: bitmap)
            guard let image = bitmap.cgImage else { return }
            parts.append(Part(image: image, frame: container.convert(rect, from: view)))
        }
    }

    private static func headerMaxY(of region: FoldingRegion, in textView: EditorTextView) -> CGFloat? {
        guard let layoutManager = textView.textLayoutManager,
              let location = layoutManager.location(layoutManager.documentRange.location, offsetBy: region.header),
              let fragment = layoutManager.textLayoutFragment(for: location) else { return nil }
        let maxY = fragment.layoutFragmentFrame.maxY + textView.textContainerOrigin.y
        let visible = textView.visibleRect
        return maxY > visible.minY && maxY < visible.maxY ? maxY : nil
    }

    /// How tall the lines of `region` that folding hides are, as far as the bottom of the
    /// view: a long block isn't laid out to its end for this.
    static func hiddenHeight(of region: FoldingRegion, in textView: EditorTextView) -> CGFloat {
        guard let layoutManager = textView.textLayoutManager,
              let headerMaxY = headerMaxY(of: region, in: textView) else { return 0 }
        let start = layoutManager.documentRange.location
        guard let first = layoutManager.location(start, offsetBy: region.hidden.location) else { return 0 }
        let origin = textView.textContainerOrigin.y
        let bottom = textView.visibleRect.maxY
        var maxY = headerMaxY
        layoutManager.enumerateTextLayoutFragments(from: first, options: [.ensuresLayout]) { fragment in
            let offset = layoutManager.offset(from: start, to: fragment.rangeInElement.location)
            guard offset < NSMaxRange(region.hidden), maxY < bottom else { return false }
            maxY = fragment.layoutFragmentFrame.maxY + origin
            return true
        }
        return min(maxY, bottom) - headerMaxY
    }

    private let covered: [NSView]
    private var isFinished = false

    /// Goes from one look of the editor to the other. `hiddenHeight` is that of the lines
    /// that are only in `expanded`.
    init(
        over container: NSView, covering covered: [NSView],
        expanded: Snapshot, collapsed: Snapshot, hiddenHeight: CGFloat, isFolding: Bool
    ) {
        self.covered = covered
        super.init(frame: container.bounds)
        autoresizingMask = [.width, .height]
        let root = CALayer()
        root.isGeometryFlipped = true
        root.masksToBounds = true
        layer = root
        wantsLayer = true

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setAnimationDuration(Self.duration)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
        // Held until it's done; the view is gone by then if something cut it short.
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated { self?.finish() }
        }
        let scale = container.window?.backingScaleFactor ?? 2
        // Folding at the end of the text can scroll it down, header and all.
        let above = (expanded: expanded.headerMaxY, collapsed: collapsed.headerMaxY)
        for (open, closed) in zip(expanded.parts, collapsed.parts) {
            let frame = closed.frame
            let clip = CALayer()
            clip.masksToBounds = true
            clip.frame = frame
            root.addSublayer(clip)

            /// The rows of `part` from `minY` to `maxY`, both in the container.
            func slice(_ part: Snapshot.Part, _ minY: CGFloat, _ maxY: CGFloat) -> CALayer? {
                let pixels = CGFloat(part.image.height) / part.frame.height
                let rows = NSRect(
                    x: 0, y: ((minY - part.frame.minY) * pixels).rounded(),
                    width: CGFloat(part.image.width), height: ((maxY - minY) * pixels).rounded()
                )
                guard rows.height >= 1, let image = part.image.cropping(to: rows) else { return nil }
                let layer = CALayer()
                layer.contents = image
                layer.contentsScale = scale
                layer.anchorPoint = .zero
                layer.bounds = CGRect(x: 0, y: 0, width: part.frame.width, height: CGFloat(image.height) / pixels)
                return layer
            }
            func animate(_ layer: CALayer, _ keyPath: String, expanded: CGFloat, collapsed: CGFloat) {
                let (from, to) = isFolding ? (expanded, collapsed) : (collapsed, expanded)
                layer.setValue(to, forKeyPath: keyPath)
                guard from != to else { return }
                let animation = CABasicAnimation(keyPath: keyPath)
                animation.fromValue = from
                animation.toValue = to
                layer.add(animation, forKey: keyPath)
            }

            // The line that's folded under, and what's above it. The "•••" is on it, or
            // off it, from the start.
            let top = isFolding ? closed : open
            let topMaxY = isFolding ? above.collapsed : above.expanded
            if let layer = slice(top, frame.minY, topMaxY) {
                animate(layer, "position.y", expanded: above.expanded - topMaxY, collapsed: above.collapsed - topMaxY)
                clip.addSublayer(layer)
            }
            if let lines = slice(open, above.expanded, min(above.expanded + hiddenHeight, open.frame.maxY)) {
                let window = CALayer()
                window.masksToBounds = true
                window.anchorPoint = .zero
                window.bounds = lines.bounds
                window.addSublayer(lines)
                animate(window, "position.y", expanded: above.expanded - frame.minY, collapsed: above.collapsed - frame.minY)
                animate(window, "bounds.size.height", expanded: hiddenHeight, collapsed: 0)
                animate(window, "opacity", expanded: 1, collapsed: 0)
                clip.addSublayer(window)
            }
            if let layer = slice(closed, above.collapsed, frame.maxY) {
                animate(layer, "position.y",
                        expanded: above.expanded + hiddenHeight - frame.minY, collapsed: above.collapsed - frame.minY)
                clip.addSublayer(layer)
            }
        }
        CATransaction.commit()

        for view in covered { view.alphaValue = 0 }
        container.addSubview(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }
    /// Clicks go to the editor under it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Shows the editor again, at the end or before it.
    func finish() {
        guard !isFinished else { return }
        isFinished = true
        for view in covered { view.alphaValue = 1 }
        removeFromSuperview()
    }
}
