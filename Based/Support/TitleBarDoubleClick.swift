import AppKit
import SwiftUI

/// Goes behind the title bar row and has a double click on an empty part of it zoom the
/// window, as one on a system title bar does. Based's own row covers the system's, which
/// never sees the click, and SwiftUI passes over a tap on the empty parts, which move the
/// window. So this watches for the clicks. The keyboard has Window › Zoom.
struct TitleBarDoubleClick: NSViewRepresentable {
    /// Whether something lies over the row, as Quick Open does.
    let isCovered: () -> Bool

    func makeNSView(context: Context) -> AnchorView { AnchorView() }

    func updateNSView(_ nsView: AnchorView, context: Context) {
        nsView.isCovered = isCovered
    }

    static func dismantleNSView(_ nsView: AnchorView, coordinator: ()) {
        nsView.stopWatching()
    }

    /// Marks where the row is in its window, behind it.
    final class AnchorView: NSView {
        var isCovered: () -> Bool = { false }

        private var monitor: Any?
        /// Whether the first click was on an empty part too. Closing a tab can leave the
        /// second click of a pair on the empty part the tab was covering.
        private var firstClickCounts = false
        /// Where on the screen the second click went down.
        private var secondClick: NSPoint?
        /// When the last click that counted went up. The monitor can see an event twice, as
        /// AppKit puts back the ones it took to tell a click from a drag of the window.
        private var lastTimestamp: TimeInterval = 0
        /// How far the pointer can move during the second click before it's a drag.
        private static let slop: CGFloat = 4

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopWatching()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
                self?.handle(event)
                return event
            }
        }

        func stopWatching() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            firstClickCounts = false
            secondClick = nil
        }

        func handle(_ event: NSEvent) {
            guard let window, event.window === window else { return }
            let location = window.convertPoint(toScreen: event.locationInWindow)
            if event.type == .leftMouseDown {
                let counts = isOnEmptyPart(event, of: window)
                secondClick = event.clickCount == 2 && firstClickCounts && counts ? location : nil
                firstClickCounts = event.clickCount == 1 && counts
                return
            }
            guard let start = secondClick else { return }
            secondClick = nil
            guard hypot(location.x - start.x, location.y - start.y) <= Self.slop,
                  event.timestamp != lastTimestamp else { return }
            lastTimestamp = event.timestamp
            // Once the click has been through, rather than in the middle of it.
            DispatchQueue.main.async { [weak window] in window?.performTitleBarDoubleClick() }
        }

        private func isOnEmptyPart(_ event: NSEvent, of window: NSWindow) -> Bool {
            // The monitor sees clicks before the window turns them away, so a sheet or an
            // alert has to rule them out here, and so does a panel that lies over the row.
            guard window.attachedSheet == nil, NSApp.modalWindow == nil, !isCovered(),
                  bounds.contains(convert(event.locationInWindow, from: nil)),
                  !TitleBarControl.MarkerView.isControl(at: event.locationInWindow, in: window) else { return false }
            // The traffic lights and the project's icon are AppKit's own controls.
            let frameView = window.contentView?.superview
            return !(frameView?.hitTest(event.locationInWindow) is NSControl)
        }
    }
}

extension View {
    /// Marks a view that does something with clicks and can be in the title bar row, so
    /// that a double click on it doesn't zoom the window.
    func titleBarControl() -> some View {
        background(TitleBarControl())
    }
}

struct TitleBarControl: NSViewRepresentable {
    func makeNSView(context: Context) -> MarkerView { MarkerView() }

    func updateNSView(_ nsView: MarkerView, context: Context) {}

    /// Marks where the control is in its window, behind it.
    final class MarkerView: NSView {
        private static let markers = NSHashTable<MarkerView>.weakObjects()

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { Self.markers.remove(self) } else { Self.markers.add(self) }
        }

        static func isControl(at point: NSPoint, in window: NSWindow) -> Bool {
            markers.allObjects.contains { marker in
                // Only what shows of it: a tab can be scrolled part of the way out of its
                // bar. The visible part of a view that doesn't clip can go past its bounds.
                marker.window === window
                    && marker.visibleRect.intersection(marker.bounds).contains(marker.convert(point, from: nil))
            }
        }
    }
}

private extension NSWindow {
    /// Does what "Double-click a window's title bar to" says in System Settings, which
    /// is to zoom unless it was changed.
    func performTitleBarDoubleClick() {
        guard !styleMask.contains(.fullScreen) else { return }
        switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
        case "None": break
        case "Minimize": performMiniaturize(nil)
        // "Fill" as well, which apps have no way to ask for: zooming takes up the same
        // space, only without the margins of a tiled window.
        default: performZoom(nil)
        }
    }
}
