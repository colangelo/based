import Foundation

/// A block quote that starts with `[!NOTE]`: an alert on GitHub, a callout in notes
/// apps such as Obsidian, whose types, titles and folding it has as well:
///
///     > [!WARNING]- A title of its own
///     > Folded until it's clicked. With a + it starts open, and can be folded.
///
/// This reads the first line; `MarkdownHTMLRenderer` draws the rest.
nonisolated struct Callout: Equatable, Sendable {
    enum Color: CaseIterable, Sendable {
        case blue, green, purple, amber, red, teal, gray
    }

    /// What `+` and `-` after the type ask for.
    enum Folding: Equatable, Sendable {
        case open, closed
    }

    enum Kind: CaseIterable, Sendable {
        case note, abstract, info, todo, tip, important, success, question
        case warning, caution, failure, danger, bug, example, quote
    }

    let kind: Kind
    /// `nil` for one that can't be folded.
    let folding: Folding?
    /// The title of a callout that isn't given one: its type as it's written, tidied up.
    let defaultTitle: String

    /// Reads the marker that `line`, the first of a block quote, starts with, and
    /// returns what comes after it, which is the title. `nil` without a marker.
    static func parse(_ line: String) -> (callout: Callout, title: String)? {
        guard line.hasPrefix("[!"), let close = line.firstIndex(of: "]") else { return nil }
        // "[!note|wide]": what's after the bar is for a theme in Obsidian.
        let type = line[line.index(line.startIndex, offsetBy: 2)..<close].prefix { $0 != "|" }
            .trimmingCharacters(in: .whitespaces)
        guard !type.isEmpty, !type.contains("[") else { return nil }
        var rest = line[line.index(after: close)...]
        var folding: Folding?
        if let sign = rest.first, sign == "+" || sign == "-" {
            folding = sign == "+" ? .open : .closed
            rest.removeFirst()
        }
        let callout = Callout(kind: kind(of: type), folding: folding, defaultTitle: title(of: type))
        return (callout, String(rest.drop(while: \.isWhitespace)))
    }

    /// Obsidian's types and their other names, except that "important" and "caution"
    /// are GitHub's. A type that isn't known is a note, as in Obsidian.
    private static func kind(of type: String) -> Kind {
        switch type.lowercased() {
        case "abstract", "summary", "tldr": .abstract
        case "info": .info
        case "todo": .todo
        case "tip", "hint": .tip
        case "important": .important
        case "success", "check", "done": .success
        case "question", "help", "faq": .question
        case "warning", "attention": .warning
        case "caution": .caution
        case "failure", "fail", "missing": .failure
        case "danger", "error": .danger
        case "bug": .bug
        case "example": .example
        case "quote", "cite": .quote
        default: .note
        }
    }

    private static func title(of type: String) -> String {
        switch type.lowercased() {
        case "faq": "FAQ"
        case "tldr": "TL;DR"
        case let type: (type.prefix(1).uppercased() + type.dropFirst()).replacingOccurrences(of: "-", with: " ")
        }
    }
}

// MARK: - Looks

nonisolated extension Callout.Color {
    /// Red, green and blue, for a light page and a dark one: the title's and the icon's color, which is also the
    /// ground's, at `groundOpacity`. Chosen to be read (4.5:1) on that ground over the page of every reading theme.
    var light: [Int] {
        switch self {
        case .blue: [8, 95, 200]
        case .green: [22, 112, 48]
        case .purple: [120, 72, 212]
        case .amber: [140, 92, 0]
        case .red: [185, 28, 40]
        case .teal: [0, 106, 117]
        case .gray: [96, 96, 101]
        }
    }

    var dark: [Int] {
        switch self {
        case .blue: [121, 184, 255]
        case .green: [86, 211, 100]
        case .purple: [200, 170, 255]
        case .amber: [227, 179, 65]
        case .red: [255, 148, 140]
        case .teal: [102, 210, 220]
        case .gray: [180, 180, 186]
        }
    }

    static let groundOpacity = (light: 0.09, dark: 0.13)

    /// A CSS rule for each color, which sets it as `--color`.
    static func css(dark isDark: Bool) -> String {
        allCases.map { color in
            let parts = (isDark ? color.dark : color.light).map(String.init).joined(separator: ", ")
            return ".callout.\(color) { --color: \(parts); }"
        }.joined(separator: "\n")
    }
}

nonisolated extension Callout.Kind {
    var color: Callout.Color {
        switch self {
        case .note, .info, .todo: .blue
        case .tip, .success: .green
        case .important, .example: .purple
        case .warning, .question: .amber
        case .caution, .failure, .danger, .bug: .red
        case .abstract: .teal
        case .quote: .gray
        }
    }

    /// The icon as an SVG path, stroked in a 16 by 16 square. Dots are lines of
    /// hardly any length with round ends.
    var iconPath: String {
        let circle = "M8 1.75a6.25 6.25 0 1 0 0 12.5a6.25 6.25 0 1 0 0-12.5z"
        return switch self {
        case .note, .info: circle + "M8 7.5v3.5M8 5v.01"
        case .abstract: "M3.75 2h8.5v12h-8.5zM6.25 5.25h3.5M6.25 8h3.5M6.25 10.75h1.75"
        case .todo: circle + "M5.25 8.25l2 2l3.5-4"
        case .tip: "M6 11.25c0-1.3-2-2.3-2-4.9a4 4 0 0 1 8 0c0 2.6-2 3.6-2 4.9zM6.5 14h3"
        case .important: "M2 2.75h12v8.5H8.5l-3 2.75v-2.75H2zM8 5v2.25M8 9.1v.01"
        case .success: "M2.75 8.5l3.5 3.5l7-7.75"
        case .question: circle + "M6.25 6.4a1.75 1.75 0 1 1 2.7 1.5c-.6.35-.95.65-.95 1.25M8 11.2v.01"
        case .warning: "M8 2l6.5 11.75h-13zM8 6.5v3M8 11.6v.01"
        case .caution: "M5.4 1.75h5.2l3.65 3.65v5.2l-3.65 3.65H5.4L1.75 10.6V5.4zM8 4.9v3.5M8 10.9v.01"
        case .failure: "M3.75 3.75l8.5 8.5M12.25 3.75l-8.5 8.5"
        case .danger: "M9 1.75L3.25 9H7.5l-.75 5.25L12.75 7H8.4z"
        case .bug: "M5 7.25a3 3 0 0 1 6 0v3a3 3 0 0 1-6 0zM6 4.75L4.75 3M10 4.75L11.25 3M5 8.75H2M11 8.75h3M5.25 11.5L3 13M10.75 11.5L13 13"
        case .example: "M6 3.75h7.75M6 8h7.75M6 12.25h7.75M2.5 3.75v.01M2.5 8v.01M2.5 12.25v.01"
        case .quote: "M6.25 7.5h-3.5v4h3.5zM2.75 7.5c0-2 .75-3 2.5-3.5M13.25 7.5h-3.5v4h3.5zM9.75 7.5c0-2 .75-3 2.5-3.5"
        }
    }
}
