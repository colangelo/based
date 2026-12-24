/// How deeply a Markdown text's blocks can nest, found without parsing it.
///
/// swift-markdown builds, walks and frees its tree recursively, one level of the stack per level of the tree, on a
/// thread of the render task with a small stack. cmark caps how many lists one line opens, but not block quotes, so
/// a line of `>` thousands long would use the stack up and crash the app (preview review B4, #102).
nonisolated enum MarkdownNesting {
    /// The deepest a preview renders. Documents people write nest a few levels.
    static let limit = 200

    /// At least as deep as any block quote or list item in `text`. Each level takes, on every line in it, a `>` or a
    /// list marker, or two columns of indent; a lazy line goes on the one before, which was as deep. A list marker
    /// (`-`, `+`, `*`, or digits with `.` or `)`) is followed by a space or a tab, so a run of marker characters opens
    /// one level at most: a long rule (`-----`) or a long number counts as one. So counting a `>` or a run as a
    /// level, a space as half of one and a tab as two, up to the line's first other character, never counts less
    /// than the line's depth.
    static func depthBound(_ text: String) -> Int {
        var deepest = 0
        // In half levels.
        var halves = 0
        var isInPrefix = true
        // Inside a run of list-marker characters, which opens one level.
        var isInRun = false
        for byte in text.utf8 {
            switch byte {
            case UInt8(ascii: "\n"), UInt8(ascii: "\r"):
                deepest = max(deepest, halves / 2)
                halves = 0
                isInPrefix = true
                isInRun = false
            case _ where !isInPrefix:
                continue
            case UInt8(ascii: " "):
                halves += 1
                isInRun = false
            case UInt8(ascii: "\t"):
                halves += 4
                isInRun = false
            case UInt8(ascii: ">"):
                halves += 2
                isInRun = false
            case UInt8(ascii: "-"), UInt8(ascii: "+"), UInt8(ascii: "*"),
                 UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "."), UInt8(ascii: ")"):
                if !isInRun { halves += 2 }
                isInRun = true
            default:
                isInPrefix = false
            }
        }
        return max(deepest, halves / 2)
    }
}
