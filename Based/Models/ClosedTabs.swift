import Foundation

/// The files whose tabs were closed, for Reopen Closed Tab (⇧⌘T), most recent last. Each comes back with the limits it
/// had: a file from outside Based stays one (#159).
nonisolated struct ClosedTabs {
    struct Tab: Equatable {
        let url: URL
        /// See `EditorBuffer.isRestricted`.
        let isRestricted: Bool
    }

    static let limit = 30
    private var tabs: [Tab] = []

    var isEmpty: Bool { tabs.isEmpty }

    mutating func add(_ url: URL, isRestricted: Bool) {
        tabs.removeAll { $0.url == url }
        tabs.append(Tab(url: url, isRestricted: isRestricted))
        if tabs.count > Self.limit { tabs.removeFirst() }
    }

    /// The last one closed that `canReopen`; those after it, which can't be, are forgotten.
    mutating func reopen(where canReopen: (URL) -> Bool) -> Tab? {
        while let tab = tabs.popLast() {
            if canReopen(tab.url) { return tab }
        }
        return nil
    }
}
