import SwiftUI

extension View {
    /// Says what a control does in a tooltip, once the pointer rests on it.
    ///
    /// Used in place of `help(_:)`, whose tooltip often never shows in a project window:
    /// in the title bar row above all, and in the outline. AppKit's own does. An empty
    /// text is no hint.
    func hint(_ text: String) -> some View {
        overlay { ToolTipArea(text: text).allowsHitTesting(false).accessibilityHidden(true) }
            .accessibilityHint(text)
    }
}

/// An empty view with an AppKit tooltip.
private struct ToolTipArea: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let toolTip = text.isEmpty ? nil : text
        // Set anew, it would take away a hint that's showing.
        if view.toolTip != toolTip { view.toolTip = toolTip }
    }
}
