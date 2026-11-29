import SwiftUI

/// Home-row alternatives to the arrow keys, the Emacs bindings macOS text already knows: ⌃N / ⌃P for down / up,
/// and in the tree ⌃F / ⌃B for → / ←. Keyboard first means the hands need not leave the home row.
extension View {
    /// `move(1)` on ↓ or ⌃N, `move(-1)` on ↑ or ⌃P. `arrows: false` leaves the arrows to the view itself
    /// (a list moves its own selection).
    func onLineMove(arrows: Bool = true, _ move: @escaping (Int) -> Void) -> some View {
        onKeyPress(keys: arrows ? [.downArrow, .upArrow, "n", "p"] : ["n", "p"], phases: [.down, .repeat]) { press in
            // Only the modifiers a person holds: an arrow key also carries the function-key and
            // numeric-pad flags, so comparing with [] would never match it.
            let held = press.modifiers.intersection([.command, .option, .control, .shift])
            switch (press.key, held) {
            case (.downArrow, []) where arrows, (KeyEquivalent("n"), .control): move(1)
            case (.upArrow, []) where arrows, (KeyEquivalent("p"), .control): move(-1)
            default: return .ignored
            }
            return .handled
        }
    }

    /// ⌃F and ⌃B: `fold(true)` to open, `fold(false)` to close; returns whether it did anything.
    func onFoldKeys(_ fold: @escaping (Bool) -> Bool) -> some View {
        onKeyPress(keys: ["f", "b"], phases: .down) { press in
            guard press.modifiers.intersection([.command, .option, .control, .shift]) == .control else { return .ignored }
            return fold(press.key == "f") ? .handled : .ignored
        }
    }
}
