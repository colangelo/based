/// How deeply the Markdown preview lets a document nest, and the stack it renders on (preview review B4, #102).
///
/// swift-markdown converts, walks and frees its tree recursively, several KB of stack per level of the tree, block or
/// inline. cmark itself parses without recursion, but nothing bounds how deep its tree gets: block quotes, emphasis
/// in emphasis, images in image text. On a thread of the cooperative pool (512 KB) 64 block quotes, or 62
/// emphases one in another, crashed the app (swift-markdown 0.9.0, Release, measured 2026-12-24).
/// So the preview counts the depth of cmark's own tree first (`depth(_:)`, in MarkdownNestingDepth.swift), and
/// converts and walks it on a thread with a large stack.
nonisolated enum MarkdownNesting {
    /// The deepest tree a preview renders, counting the document as 1. Of 11,693 Markdown files on ac's Macs the
    /// deepest was 24 and most were 5 to 8; a table's body adds one level in swift-markdown's tree.
    static let limit = 200

    /// The stack of the thread that converts, walks and frees the tree: about 8 KB a level was measured, so
    /// `limit` levels take under 2 MB, and 16 MB held about 2,000.
    static let stackSize = 16 << 20

    /// How deep the tree under `root` goes, `root` being 1, walked without recursion and without a stack of its
    /// own, by the links each node has to its first child, its next sibling and its parent.
    static func depth<Node: Equatable>(
        of root: Node,
        firstChild: (Node) -> Node?,
        next: (Node) -> Node?,
        parent: (Node) -> Node?
    ) -> Int {
        var node = root
        var level = 1
        var deepest = 1
        while true {
            if let child = firstChild(node) {
                node = child
                level += 1
                deepest = max(deepest, level)
                continue
            }
            // Up to the nearest node that has a next sibling, and on to that sibling.
            while node != root {
                if let sibling = next(node) {
                    node = sibling
                    break
                }
                guard let up = parent(node) else { return deepest }
                node = up
                level -= 1
            }
            if node == root { return deepest }
        }
    }
}
