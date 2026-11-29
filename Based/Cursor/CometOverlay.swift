import AppKit
import ObjectiveC
import os

/// The comet's window: a layer above everything in the window's content, where a streak can cross panes, the
/// sidebar and the terminal card, and the place the cursor was last seen in the window, so the streak of a
/// jump from one pane to another starts where the last one was.
///
/// The layer is in a child window over the window, borderless, clear and click-through, which is there only
/// while a streak shows. It used to be a view in AppKit's frame view, above SwiftUI's hosting view, which AppKit
/// doesn't support ("adding an unknown subview", #86); inside the hosting view, SwiftUI orders the layers.
///
/// A cursor-bearing view (the editor's text view, a terminal) reports its cursor with `place`; the views that
/// have no cursor on show report nothing, so the last place is where the keyboard was.
@MainActor
final class CometOverlay {
    private struct Place {
        weak var view: NSView?
        var rect: CGRect

        var windowRect: CGRect? {
            guard let view, view.window != nil else { return nil }
            return view.convert(rect, to: nil)
        }
    }

    private weak var window: NSWindow?
    private let host = PassThroughView()
    private lazy var panel = Self.makePanel(host: host)
    private var last: Place?
    private var resignObserver: NSObjectProtocol?
    private var hasLogged = false

    private init(window: NSWindow) {
        self.window = window
        // Layer-hosting: the layer is ours, y up, in the content view's coordinates.
        host.layer = CALayer()
        host.wantsLayer = true
        // A window that stops being key forgets the place: the cursor there isn't on show any more.
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window,
                                                                queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.last = nil }
        }
    }

    isolated deinit {
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    private static func makePanel(host: NSView) -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.isExcludedFromWindowsMenu = true
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle, .transient]
        panel.contentView = host
        return panel
    }

    private nonisolated(unsafe) static var key: UInt8 = 0

    private static func overlay(for window: NSWindow) -> CometOverlay {
        if let existing = objc_getAssociatedObject(window, &key) as? CometOverlay { return existing }
        let overlay = CometOverlay(window: window)
        objc_setAssociatedObject(window, &key, overlay, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return overlay
    }

    /// Comet is the chosen trail and no Reduce Motion (System Settings › Accessibility › Display).
    static var isEnabled: Bool {
        CursorSettings.shared.trail == .comet && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// `view` has a cursor on show at `rect` (in its own coordinates). When `moved` (the caret moved, or the
    /// cursor took the keyboard) and the window is key, a streak runs from where the last cursor was to here.
    /// A report that isn't a move (a new layout, a scroll) only updates the place, so it never draws.
    static func place(in view: NSView, rect: CGRect, color: NSColor, moved: Bool) {
        guard let window = view.window else { return }
        overlay(for: window).place(in: view, rect: rect, color: color, moved: moved)
    }

    private func place(in view: NSView, rect: CGRect, color: NSColor, moved: Bool) {
        let previous = last?.windowRect
        guard moved else {
            // Not a move: a layout or a scroll. It sets the place only when there is none to keep: the text view
            // lays out between the caret moving and the move being reported, so taking its place here made the
            // move start where it ended, and no comet ever drew (ac's video, 0.19.0). The place is kept in the
            // view's own coordinates, so a scroll moves it with the text anyway.
            if previous == nil { last = Place(view: view, rect: rect) }
            return
        }
        let previousView = last?.view
        last = Place(view: view, rect: rect)
        guard Self.isEnabled, let window, window.isKeyWindow else { return }
        // One streak for everything one event does: a click in another pane first gives it the keyboard, with its
        // caret where it was, then moves the caret. Drawn at once, that was two streaks, one to the pane's old
        // caret and on from there (ac's video, 0.19.1). The streak waits a turn, from where the first move
        // started to where the last one ends.
        if pending != nil {
            pending?.color = color
            pending?.isLanded = true
            return
        }
        guard let previous else { return Self.log.notice("comet: no place before this one") }
        // A click in another view gives it the keyboard first, then puts its caret where the click landed from
        // inside the text view's own mouse tracking, which runs after the next turn: the streak waited a turn
        // and went to the view's old caret, and a second one on from there (ac's video, 0.20.0). It waits for
        // the caret to land, or the button to come up.
        let isClickIntoView = previousView !== view && NSEvent.pressedMouseButtons & 1 != 0
        pending = Pending(from: previous, color: color, isLanded: !isClickIntoView)
        DispatchQueue.main.async { [weak self] in self?.flush() }
    }

    private struct Pending {
        let from: CGRect
        var color: NSColor
        /// The caret is where this event puts it: always, but for a click into another view until its caret
        /// moves to the click.
        var isLanded: Bool
    }

    private var pending: Pending?
    /// How long a click into another view waits for its caret: past that, a drag (a selection) draws nothing.
    private static let clickWait: TimeInterval = 0.3

    /// - Parameter released: how long the button has been up while a click into another view waits; the mouse-up
    /// event can still be on its way to the text view, so it gets a couple of frames.
    private func flush(waited: TimeInterval = 0, released: TimeInterval = 0) {
        guard let pending else { return }
        if !pending.isLanded {
            let isDown = NSEvent.pressedMouseButtons & 1 != 0
            if isDown || released < 0.03 {
                guard waited < Self.clickWait else {
                    self.pending = nil
                    return
                }
                let step = 0.008
                DispatchQueue.main.asyncAfter(deadline: .now() + step) { [weak self] in
                    self?.flush(waited: waited + step, released: isDown ? 0 : released + step)
                }
                return
            }
        }
        self.pending = nil
        guard let window, window.isKeyWindow, let new = last?.windowRect else { return }
        let previous = pending.from, color = pending.color
        // Typing moves the cursor one character at a time: a 7 pt line there would be a blob at every key.
        guard hypot(new.midX - previous.midX, new.midY - previous.midY) >= Self.minimumLength else { return }
        // The panel covers the window exactly, so a point in the window is the same point in the panel.
        show(over: window)
        let layerOld = host.convert(previous, from: nil), layerNew = host.convert(new, from: nil)
        guard let streak = CometStreak.layer(from: layerOld, to: layerNew, color: color, scale: window.backingScaleFactor),
              let root = host.layer else {
            return Self.log.debug("comet: too short to draw")
        }
        root.addSublayer(streak)
        CometStreak.fade(streak)
        hideWhenDone()
        // The first in each window at a level the system keeps, so `log show` can tell whether comets draw.
        let line = "comet: \(layerOld.debugDescription) → \(layerNew.debugDescription) in the overlay panel"
        if hasLogged { Self.log.debug("\(line, privacy: .public)") } else { Self.log.notice("\(line, privacy: .public)") }
        hasLogged = true
    }

    private static let log = Logger(subsystem: "ac.based", category: "cursor")

    /// Shorter moves (a character or two) draw nothing.
    static let minimumLength: CGFloat = 20

    /// The panel over the window, exactly its frame, as its child (it moves with it and stays above it).
    private func show(over window: NSWindow) {
        if panel.frame != window.frame { panel.setFrame(window.frame, display: false) }
        if panel.parent !== window {
            panel.parent?.removeChildWindow(panel)
            window.addChildWindow(panel, ordered: .above)
        }
        panel.orderFront(nil)
    }

    private var hideGeneration = 0

    /// Once the last streak has faded, the panel goes: a window over Based's would take a window screenshot's
    /// click, and the streak is all it is for.
    private func hideWhenDone() {
        hideGeneration += 1
        let generation = hideGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + CometStreak.duration + 0.1) { [weak self] in
            guard let self, generation == self.hideGeneration else { return }
            self.host.layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
            self.panel.parent?.removeChildWindow(self.panel)
            self.panel.orderOut(nil)
        }
    }
}

/// Takes no mouse events: they go to the views below.
private final class PassThroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var acceptsFirstResponder: Bool { false }
}
