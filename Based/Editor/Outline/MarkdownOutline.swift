import Foundation
import Markdown

/// A Markdown file's headings, read by the parser the preview uses, so that the
/// Outline lists the ones the preview shows.
nonisolated enum MarkdownOutline {
    /// `nil` for a document nested deeper than the preview shows, which would overflow the stack (see
    /// `MarkdownNesting`), or once the task is cancelled.
    static func entries(in text: String) async -> [OutlineEntry]? {
        // To Markdown, the end of the front matter makes the line above it a heading.
        let body = MarkdownFrontmatter.split(text)?.body ?? text
        guard !Task.isCancelled, MarkdownNesting.depth(body) <= MarkdownNesting.limit, !Task.isCancelled else { return nil }
        let entries = await MarkdownHTMLRenderer.onLargeStack { () -> [OutlineEntry] in
            var entries: [OutlineEntry] = []
            func visit(_ markup: Markup) {
                for child in markup.children {
                    if let heading = child as? Heading {
                        guard let line = heading.range?.lowerBound.line else { continue }
                        let title = OutlineSource.collapsed(plainText(of: heading))
                        guard !title.isEmpty else { continue }
                        entries.append(OutlineEntry(title: title, kind: .heading, line: line, level: heading.level))
                    } else if child is BlockMarkup {
                        visit(child)
                    }
                }
            }
            visit(Document(parsing: body))
            return entries
        }
        return Task.isCancelled ? nil : entries
    }

    /// `plainText` leaves the backquotes around code.
    private static func plainText(of markup: Markup) -> String {
        switch markup {
        case let text as Text: text.string
        case let code as InlineCode: code.code
        case is SoftBreak, is LineBreak: " "
        case is InlineHTML: ""
        default: markup.children.map(plainText(of:)).joined()
        }
    }
}
