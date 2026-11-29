import AppKit

/// Whether a newly shown editor (text, preview, PDF, video) may take the keyboard.
///
/// Not while someone is typing in a sidebar field (Filter, Search), and not while they step through a sidebar
/// list with the keys: ↑ / ↓ there open each file, and the keyboard has to stay where it is. A click in a list
/// still hands the keyboard to the file it opened.
enum EditorFocus {
    /// The event being handled is the keyboard's: a key, its release, or letting go of ⌃ after ⌃N.
    static var isKeyboardEvent: Bool {
        guard let type = NSApp.currentEvent?.type else { return false }
        return [.keyDown, .keyUp, .flagsChanged].contains(type)
    }

    /// Set by an explicit open (⌘O, ⌘↓, Return): the next editor to appear takes the keyboard.
    private static var isGranted = false

    static func grantNext() {
        isGranted = true
        // Only for the open that asked: an editor that never appears must not keep it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { isGranted = false }
    }

    static func mayTake(in window: NSWindow?) -> Bool {
        if isGranted {
            isGranted = false
            return true
        }
        guard let responder = window?.firstResponder else { return true }
        if let text = responder as? NSTextView, text.isFieldEditor { return false }
        // A key, its release, or letting go of ⌃ after ⌃N: all the keyboard, unlike a click.
        if responder is NSTableView, isKeyboardEvent { return false }
        return true
    }
}
