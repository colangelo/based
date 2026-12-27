import Foundation

/// Something a file is made of, as the Outline lists it: a heading, a type, a function.
nonisolated struct OutlineItem: Identifiable, Equatable, Sendable {
    enum Kind: Sendable {
        case heading
        /// A `// MARK:` or `#pragma mark` comment.
        case mark
        case namespace, `class`, `struct`, `enum`, interface, `extension`
        case function, property
        /// A key of a data file, or a section of a settings file.
        case key
        /// What a style sheet's rule applies to.
        case rule
        /// A makefile's target, a justfile's recipe, or a stage of a Dockerfile.
        case target
        /// A table, view or other object an SQL script creates.
        case table
        /// A file changed in a diff.
        case file

        /// Whether what's directly inside it are its members, rather than code that runs.
        var hasMembers: Bool {
            switch self {
            case .namespace, .class, .struct, .enum, .interface, .extension: true
            default: false
            }
        }
    }

    /// The titles from the top level down to the item, so that it's still known for
    /// the same one once the text around it has changed.
    let id: String
    let title: String
    let kind: Kind
    /// The 1-based line it's on.
    let line: Int
    /// How many items it's inside of.
    let depth: Int
    var hasChildren = false
}

/// An item as it's found in the text, before it has its place among the others.
nonisolated struct OutlineEntry: Equatable, Sendable {
    var title: String
    var kind: OutlineItem.Kind
    /// 1-based.
    var line: Int
    /// An entry is inside the last one before it with a lower level. Levels can
    /// have gaps: a heading's number and a line's indentation both do.
    var level: Int
}

/// Reading a file for its outline has limits, since the file may be anything: its length, how long the reading takes,
/// and how many items and levels are listed. It runs off the main actor and stops when its task is cancelled.
nonisolated enum Outline {
    /// Above this many UTF-16 units there's no outline, as there's no highlighting.
    static let maxLength = 2_000_000
    /// The patterns can take ages on text made for it, such as thousands of open brackets.
    static let maxTime: Duration = .seconds(3)
    static let maxItems = 5_000
    /// What's nested deeper isn't listed.
    static let maxDepth = 32
    /// How much of each title goes into an item's `id`, which has those of all the items around it.
    private static let titleLengthInID = 60

    enum Reading: Equatable, Sendable {
        case items([OutlineItem])
        /// Longer than `maxLength`, or not read within `maxTime`.
        case tooComplex
        case cancelled
    }

    /// `text` must be a copy, not an editor's own, which changes under it.
    static func read(_ text: NSString, language: SyntaxLanguage, within time: Duration = maxTime) async -> Reading {
        guard text.length <= maxLength else { return .tooComplex }
        let work = Task.detached(priority: .userInitiated) { () -> [OutlineItem]? in
            let entries = language == .markdown
                ? await MarkdownOutline.entries(in: text as String)
                : OutlineScanner.entries(in: text, language: language)
            return entries.map(items(from:))
        }
        // The scanners ask whether their task is cancelled, which running out of time does as well.
        let timer = Task.detached {
            try? await Task.sleep(for: time)
            work.cancel()
        }
        defer { timer.cancel() }
        let found = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        if Task.isCancelled { return .cancelled }
        return found.map(Reading.items) ?? .tooComplex
    }

    static func items(from entries: [OutlineEntry]) -> [OutlineItem] {
        var items: [OutlineItem] = []
        items.reserveCapacity(min(entries.count, maxItems))
        var open: [(index: Int, level: Int)] = []
        var timesUsed: [String: Int] = [:]
        for entry in entries {
            while let last = open.last, last.level >= entry.level { open.removeLast() }
            guard open.count < maxDepth else { continue }
            if items.count == maxItems { break }
            if let parent = open.last { items[parent.index].hasChildren = true }
            let path = (open.last.map { items[$0.index].id + "\u{1F}" } ?? "") + entry.title.prefix(titleLengthInID)
            let count = timesUsed[path, default: 0]
            timesUsed[path] = count + 1
            open.append((items.count, entry.level))
            items.append(OutlineItem(
                id: count == 0 ? path : "\(path)\u{1E}\(count)",
                title: entry.title, kind: entry.kind, line: entry.line, depth: open.count - 1
            ))
        }
        return items
    }

    /// The items that aren't inside a collapsed one.
    static func visible(_ items: [OutlineItem], collapsed: Set<String>) -> [OutlineItem] {
        guard !collapsed.isEmpty else { return items }
        var closedDepth: Int?
        return items.filter { item in
            if let depth = closedDepth, item.depth > depth { return false }
            closedDepth = item.hasChildren && collapsed.contains(item.id) ? item.depth : nil
            return true
        }
    }

    /// The item that `line` is in, or for one inside a collapsed item, that item.
    static func item(atLine line: Int, in visible: [OutlineItem]) -> OutlineItem? {
        var low = 0
        var high = visible.count
        while low < high {
            let mid = (low + high) / 2
            if visible[mid].line <= line { low = mid + 1 } else { high = mid }
        }
        return low > 0 ? visible[low - 1] : nil
    }

    /// The row `offset` rows from the one with `id`, stopping at the ends; without one, the first or the last.
    static func item(_ offset: Int, from id: String?, in visible: [OutlineItem]) -> OutlineItem? {
        guard let index = visible.firstIndex(where: { $0.id == id }) else { return offset > 0 ? visible.first : visible.last }
        return visible[min(max(index + offset, 0), visible.count - 1)]
    }

    /// The item `item` is directly inside of.
    static func parent(of item: OutlineItem, in visible: [OutlineItem]) -> OutlineItem? {
        guard let index = visible.firstIndex(where: { $0.id == item.id }) else { return nil }
        return visible[..<index].last { $0.depth < item.depth }
    }
}

extension SyntaxLanguage {
    /// Whether the Outline knows what to look for in the language.
    nonisolated var hasOutline: Bool { self != .xml && self != .xcconfig }
}

nonisolated extension NSRegularExpression {
    /// `enumerateMatches`, which a cancelled task gets out of, even in the middle of one long match.
    func forEachMatch(in string: String, range: NSRange, _ body: (NSTextCheckingResult) -> Void) {
        guard !Task.isCancelled else { return }
        enumerateMatches(in: string, options: .reportProgress, range: range) { match, _, stop in
            if Task.isCancelled {
                stop.pointee = true
            } else if let match {
                body(match)
            }
        }
    }

    /// `matches`, likewise.
    func all(in string: String, range: NSRange) -> [NSTextCheckingResult] {
        var found: [NSTextCheckingResult] = []
        forEachMatch(in: string, range: range) { found.append($0) }
        return found
    }

    /// `firstMatch`, likewise.
    func first(in string: String, range: NSRange) -> NSTextCheckingResult? {
        guard !Task.isCancelled else { return nil }
        var found: NSTextCheckingResult?
        enumerateMatches(in: string, options: .reportProgress, range: range) { match, _, stop in
            if let match { found = match }
            if match != nil || Task.isCancelled { stop.pointee = true }
        }
        return found
    }
}
