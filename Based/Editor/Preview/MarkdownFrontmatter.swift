import Foundation

/// Front matter at the very top of a Markdown file: a `---` line, YAML, then `---` (or `...`); or `+++`, TOML, `+++`.
/// Read as Markdown it is a paragraph that the closing `---` turns into a heading, so the preview takes it out first
/// and shows it as a table of its keys, as GitHub does.
nonisolated struct MarkdownFrontmatter: Equatable {
    enum Format: Equatable { case yaml, toml }

    struct Field: Equatable {
        let key: String
        let value: String
    }

    let format: Format
    /// The text between the fences.
    let raw: String
    /// Lines from the opening fence to the closing one, both included.
    let lineCount: Int
    /// One per top-level key, in order; `nil` when the block is more than `key: value` lines (a key before any
    /// other, a TOML table), so it is shown as it is written.
    let fields: [Field]?

    /// The front matter of `text`, and the text with its lines left empty, so the Markdown after it keeps its line
    /// numbers. `nil` when the file does not start with a fence that a later line closes.
    static func split(_ text: String) -> (frontmatter: MarkdownFrontmatter, body: String)? {
        var source = Substring(text)
        if source.hasPrefix("\u{FEFF}") { source = source.dropFirst() }
        // By Character: "\r\n" is one, so splitting on "\n" alone would leave CRLF files whole.
        let lines = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard let first = lines.first else { return nil }
        let format: Format
        switch first.trimmingTrailingSpaces {
        case "---": format = .yaml
        case "+++": format = .toml
        default: return nil
        }
        let closers: Set<String> = format == .yaml ? ["---", "..."] : ["+++"]
        guard let end = lines.indices.dropFirst().first(where: { closers.contains(lines[$0].trimmingTrailingSpaces) })
        else { return nil }
        let inner = lines[1..<end].map(String.init)
        let frontmatter = MarkdownFrontmatter(
            format: format,
            raw: inner.joined(separator: "\n"),
            lineCount: end + 1,
            fields: format == .yaml ? yamlFields(inner) : tomlFields(inner)
        )
        let body = String(repeating: "\n", count: end + 1) + lines[(end + 1)...].joined(separator: "\n")
        return (frontmatter, body)
    }

    /// `key: value` at the start of a line; an indented line or a `- item` belongs to the key above it.
    private static func yamlFields(_ lines: [String]) -> [Field]? {
        var fields: [(key: String, value: [String])] = []
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let startsAtMargin = !(line.first?.isWhitespace ?? true)
            if startsAtMargin, !trimmed.hasPrefix("- "), trimmed != "-", let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces)
                guard !key.isEmpty else { return nil }
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                fields.append((key, value.isEmpty ? [] : [unquoted(value)]))
            } else if !fields.isEmpty {
                fields[fields.count - 1].value.append(trimmed)
            } else {
                return nil
            }
        }
        return fields.map { Field(key: $0.key, value: $0.value.joined(separator: "\n")) }
    }

    /// `key = value` lines; a `[table]` header makes it more than a list of keys.
    private static func tomlFields(_ lines: [String]) -> [Field]? {
        var fields: [Field] = []
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            guard !trimmed.hasPrefix("["), let equals = trimmed.firstIndex(of: "=") else { return nil }
            let key = trimmed[..<equals].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { return nil }
            fields.append(Field(key: unquoted(key), value: unquoted(trimmed[trimmed.index(after: equals)...]
                .trimmingCharacters(in: .whitespaces))))
        }
        return fields
    }

    /// A scalar without the quotes around it; lists, maps and anything else as written.
    private static func unquoted(_ value: String) -> String {
        guard value.count >= 2, let quote = value.first, quote == "\"" || quote == "'", value.last == quote
        else { return value }
        return String(value.dropFirst().dropLast())
    }
}

private extension Substring {
    nonisolated var trimmingTrailingSpaces: String {
        String(self[..<(lastIndex { !$0.isWhitespace }.map(index(after:)) ?? startIndex)])
    }
}
