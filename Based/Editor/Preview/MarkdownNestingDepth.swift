import Foundation
import cmark_gfm
import cmark_gfm_extensions

nonisolated extension MarkdownNesting {
    /// How deep the tree of `markdown` goes, blocks and inlines alike, counted on the tree cmark parses before
    /// swift-markdown converts it. The parse is the one `Document(parsing:)` makes (swift-markdown's
    /// `MarkupParser.parseString`: these options and extensions), so the count is the converted tree's depth, or one
    /// less where a table's body comes in. cmark parses, and frees, without recursion.
    static func depth(_ markdown: String) -> Int {
        cmark_gfm_core_extensions_ensure_registered()
        guard let parser = cmark_parser_new(CMARK_OPT_TABLE_SPANS | CMARK_OPT_SMART | CMARK_OPT_SOURCEPOS) else { return .max }
        defer { cmark_parser_free(parser) }
        for name in ["table", "strikethrough", "tasklist"] {
            cmark_parser_attach_syntax_extension(parser, cmark_find_syntax_extension(name))
        }
        cmark_parser_feed(parser, markdown, markdown.utf8.count)
        guard let root = cmark_parser_finish(parser) else { return .max }
        defer { cmark_node_free(root) }
        return depth(of: root, firstChild: cmark_node_first_child, next: cmark_node_next, parent: cmark_node_parent)
    }
}
