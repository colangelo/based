import AppKit

/// The comet's streak: the hull of the old cursor rectangle and the new one, in the cursor's color with a
/// glow, whose tail fades first and whose head fades last. Built from layers so Core Animation does the
/// fading; `state(at:)` is the same fade as a plain function, for a harness that renders single frames.
///
/// All coordinates are those of the layer the streak is added to (y up, as a layer-hosting view's).
enum CometStreak {
    static let duration: CFTimeInterval = 0.2
    // Measured on Rex's 2x video: a bright core about 14 px (7 pt) thick, whatever the cursor's shape, and a glow
    // that falls off over about 8 pt on each side. 0.19.1 followed the cursor's own thickness (1.5 pt for an
    // underline) and was barely visible (ac).
    static let thickness: CGFloat = 7
    static let glowRadius: CGFloat = 8
    static let glowOpacity: Float = 1

    // Measured on Rex (60 fps video, 2026-11-26): a point `s` of the way from tail (0) to head (1) stays at
    // full strength until `delay(s)`, then decays with a time constant of about 25 ms. The sweep speeds up
    // towards the head: 10% starts at once, half way at about 30 ms, 70% at 70 ms, 90% at 140 ms.
    private static let sweep: CFTimeInterval = 0.155
    private static let decay: CFTimeInterval = 0.025
    /// The gradient's stops along the streak.
    static let stops: [CGFloat] = (0...10).map { CGFloat($0) / 10 }

    private static func delay(_ s: CGFloat) -> CFTimeInterval { sweep * pow(Double(s), 2.5) }

    /// The strength of the point `s` along the streak, `time` seconds in.
    static func alpha(_ s: CGFloat, at time: CFTimeInterval) -> CGFloat {
        let wait = delay(s)
        return time <= wait ? 1 : CGFloat(exp(-(time - wait) / decay))
    }

    private static func colors(_ color: NSColor, at time: CFTimeInterval) -> [CGColor] {
        stops.map { color.withAlphaComponent(alpha($0, at: time)).cgColor }
    }

    /// The line's outline, from `old`'s center to `new`'s: nil when the two are too close for a line.
    static func outline(from old: CGRect, to new: CGRect) -> [CGPoint]? {
        guard hypot(new.midX - old.midX, new.midY - old.midY) > thickness else { return nil }
        func dot(_ r: CGRect) -> CGRect {
            CGRect(x: r.midX - thickness / 2, y: r.midY - thickness / 2, width: thickness, height: thickness)
        }
        let hull = CursorGeometry.hull(of: [dot(old), dot(new)])
        return hull.count > 2 ? hull : nil
    }

    /// The streak from `old` to `new`, at its start (everything shows): a line between the two cursors'
    /// centers, `thickness` thick whatever the cursor's shape. `nil` when there is no line to draw.
    /// - Parameter scale: the screen's backing scale. Layers we make start at 1, which drew the streak's edges
    ///   at half the resolution on a Retina screen.
    static func layer(from old: CGRect, to new: CGRect, color: NSColor, scale: CGFloat) -> CALayer? {
        guard let hull = outline(from: old, to: new) else { return nil }
        let box = hull.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
        // A square, so the gradient runs along the streak at any angle: its unit space is not skewed.
        let side = max(box.width, box.height) + 2
        let frame = CGRect(x: box.midX - side / 2, y: box.midY - side / 2, width: side, height: side)

        let path = CGMutablePath()
        path.addLines(between: hull.map { CGPoint(x: $0.x - frame.minX, y: $0.y - frame.minY) })
        path.closeSubpath()
        let mask = CAShapeLayer()
        mask.frame = CGRect(origin: .zero, size: frame.size)
        mask.path = path
        mask.fillColor = NSColor.black.cgColor

        let tail = CGPoint(x: old.midX, y: old.midY), head = CGPoint(x: new.midX, y: new.midY)
        func unit(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - frame.minX) / side, y: (p.y - frame.minY) / side) }
        let gradient = CAGradientLayer()
        gradient.frame = frame
        gradient.colors = colors(color, at: 0)
        gradient.locations = stops.map { NSNumber(value: Double($0)) }
        gradient.startPoint = unit(tail)
        gradient.endPoint = unit(head)
        gradient.mask = mask
        gradient.actions = ["colors": NSNull()]

        let glow = CALayer()
        glow.shadowColor = color.cgColor
        glow.shadowRadius = glowRadius
        glow.shadowOpacity = glowOpacity
        glow.shadowOffset = .zero
        glow.addSublayer(gradient)
        glow.setValue(color, forKey: "cometColor")
        for layer in [mask, gradient, glow] { layer.contentsScale = scale }
        return glow
    }

    /// Fades `streak` as Rex's does, in `duration`, and takes it off its parent when done.
    static func fade(_ streak: CALayer) {
        guard let gradient = streak.sublayers?.first as? CAGradientLayer,
              let color = streak.value(forKey: "cometColor") as? NSColor else { return }
        // One keyframe per 60 Hz frame: Core Animation blends between them on faster screens.
        let frames = Int((duration * 60).rounded())
        let fade = CAKeyframeAnimation(keyPath: "colors")
        fade.values = (0...frames).map { colors(color, at: duration * Double($0) / Double(frames)) }
        fade.duration = duration
        fade.calculationMode = .linear
        fade.isRemovedOnCompletion = false
        fade.fillMode = .forwards
        CATransaction.begin()
        CATransaction.setCompletionBlock { streak.removeFromSuperlayer() }
        gradient.add(fade, forKey: "fade")
        CATransaction.commit()
    }

    /// Sets `streak` to how it looks `time` seconds in, for a harness.
    static func set(_ streak: CALayer, atTime time: CFTimeInterval) {
        guard let gradient = streak.sublayers?.first as? CAGradientLayer,
              let color = streak.value(forKey: "cometColor") as? NSColor else { return }
        gradient.colors = colors(color, at: time)
    }
}
