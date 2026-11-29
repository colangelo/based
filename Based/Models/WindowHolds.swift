import Foundation

/// What in the title bar is keeping its window from being moved: a pane's tab row or the divider between two
/// panes, while the pointer is over it (the window server moves the window on any drag in the title bar,
/// whatever view is under the pointer).
///
/// A hold lasts only as long as its pane or split is in the layout. A pane that closes still gets pointer
/// events while it animates out; a hold taken then had nothing left to release it, and the window could not be
/// moved again until Based was restarted (ac's video, 2026-11-24).
struct WindowHolds {
    enum Holder: Hashable {
        case tabs(PaneLayout.PaneID)
        case divider(PaneLayout.SplitID)
    }

    private var holders = Set<Holder>()

    /// Whether the window can be moved.
    var isEmpty: Bool { holders.isEmpty }

    /// The pointer came over the holder or left it. Holders the layout no longer has are dropped.
    mutating func set(_ isHeld: Bool, by holder: Holder, in layout: PaneLayout) {
        if isHeld { holders.insert(holder) } else { holders.remove(holder) }
        prune(for: layout)
    }

    /// The layout changed: what closed lets go.
    mutating func prune(for layout: PaneLayout) {
        guard !holders.isEmpty else { return }
        let panes = Set(layout.panes), splits = Set(layout.root.splitIDs)
        holders = holders.filter { holder in
            switch holder {
            case .tabs(let pane): panes.contains(pane)
            case .divider(let split): splits.contains(split)
            }
        }
    }
}

private extension PaneLayout.Node {
    var splitIDs: [PaneLayout.SplitID] {
        switch self {
        case .pane: []
        case .split(let id, _, _, let first, let second): [id] + first.splitIDs + second.splitIDs
        }
    }
}
