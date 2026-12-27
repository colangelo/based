import Foundation

/// The Markdown preview's reading controls (#124): theme, font, size and page width.
protocol ReadingChoice: RawRepresentable, CaseIterable, Identifiable, Hashable where RawValue == String {
    var title: String { get }
}

extension ReadingChoice {
    var id: Self { self }
    var title: String { rawValue.capitalized }
}

enum ReadingTheme: String, ReadingChoice {
    /// The window's own light or dark, on its glass.
    case auto, light, dark
}

enum ReadingFont: String, ReadingChoice {
    case system, rounded, serif

    var stack: String {
        switch self {
        case .system: #"-apple-system, system-ui, sans-serif"#
        case .rounded: #"ui-rounded, "SF Pro Rounded", system-ui, sans-serif"#
        case .serif: #"ui-serif, "New York", "Iowan Old Style", Charter, Georgia, serif"#
        }
    }
}

enum ReadingSize: String, ReadingChoice {
    case small, medium, large

    /// At the editor's default font size; ⌘+ and ⌘− scale it with the editor's.
    var points: Double {
        switch self {
        case .small: 15
        case .medium: 17
        case .large: 19
        }
    }
}

enum ReadingWidth: String, ReadingChoice {
    case narrow, normal, wide

    /// The text column's widest, in characters.
    var characters: Int {
        switch self {
        case .narrow: 60
        case .normal: 72
        case .wide: 84
        }
    }
}

/// What a tab shows of a file that has a preview: its text, the preview, or (Markdown) the two together.
enum PreviewMode: String, CaseIterable {
    case source, preview
    case sideBySide = "side-by-side"

    /// "Open Markdown As" in View › Reading.
    var title: String {
        switch self {
        case .source: "Text"
        case .preview: "Preview"
        case .sideBySide: "Text and Preview Side by Side"
        }
    }

    /// `preview.markdown` in settings.toml: a name, or true and false as before the two could be shown together.
    init?(setting value: Any) {
        if let isPreview = value as? Bool {
            self = isPreview ? .preview : .source
        } else if let name = value as? String, let mode = PreviewMode(rawValue: name) {
            self = mode
        } else {
            return nil
        }
    }
}

/// One set of reading choices: a window's own, or the defaults a new window starts from (#124, ac 2026-12-19: per
/// window; the Aa menu changes the window it is in, View › Reading the default for new windows).
struct ReadingChoices: Equatable {
    var theme: ReadingTheme
    var font: ReadingFont
    var size: ReadingSize
    var width: ReadingWidth
    /// What Markdown files open as. It changes how a file opens, not how a preview looks.
    var markdownMode: PreviewMode

    /// The previews restyle only for a change they show: source or preview is not one.
    func looksDifferent(from other: ReadingChoices) -> Bool {
        theme != other.theme || font != other.font || size != other.size || width != other.width
    }
}

/// A window's choices as saved with the open windows: by name, each optional, so a value this version does not
/// know (or a choice added later) falls back to the new-window default instead of losing the rest.
struct SavedReadingChoices: Codable, Equatable {
    var theme: String?
    var font: String?
    var size: String?
    var width: String?
    var markdownMode: String?
    /// Read, never written: what a version without the side-by-side view saved.
    var previewsMarkdown: Bool?

    init(_ choices: ReadingChoices) {
        theme = choices.theme.rawValue
        font = choices.font.rawValue
        size = choices.size.rawValue
        width = choices.width.rawValue
        markdownMode = choices.markdownMode.rawValue
    }

    func choices(over defaults: ReadingChoices) -> ReadingChoices {
        ReadingChoices(
            theme: theme.flatMap(ReadingTheme.init(rawValue:)) ?? defaults.theme,
            font: font.flatMap(ReadingFont.init(rawValue:)) ?? defaults.font,
            size: size.flatMap(ReadingSize.init(rawValue:)) ?? defaults.size,
            width: width.flatMap(ReadingWidth.init(rawValue:)) ?? defaults.width,
            markdownMode: markdownMode.flatMap(PreviewMode.init(rawValue:))
                ?? previewsMarkdown.map { $0 ? .preview : .source } ?? defaults.markdownMode
        )
    }
}

/// The reading choices of the windows open at the last quit, by window, for the windows the launch reopens. A
/// window reopened at launch starts from its own; any other window, and the same one opened again later, from the
/// defaults.
struct LastSessionReadings<Window: Codable & Equatable> {
    struct Entry: Codable {
        var window: Window
        var reading: SavedReadingChoices
    }

    private var entries: [Entry]

    /// Unreadable or missing data is no saved choices: every window starts from the defaults.
    init(data: Data?) {
        entries = data.flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
    }

    /// The open windows' choices, to save. A window listed twice keeps its first, as the open windows do.
    static func data(for open: [(window: Window, choices: ReadingChoices)]) -> Data? {
        var entries: [Entry] = []
        for entry in open where !entries.contains(where: { $0.window == entry.window }) {
            entries.append(Entry(window: entry.window, reading: SavedReadingChoices(entry.choices)))
        }
        return try? JSONEncoder().encode(entries)
    }

    /// Once the launch has reopened its windows: the rest were not reopened, so their choices are not a later
    /// window's.
    mutating func keep(only reopened: [Window]) {
        entries.removeAll { entry in !reopened.contains(entry.window) }
    }

    /// What an opening window starts from: its saved choices, given once, or else the defaults.
    mutating func take(for window: Window, defaults: ReadingChoices) -> ReadingChoices {
        guard let index = entries.firstIndex(where: { $0.window == window }) else { return defaults }
        return entries.remove(at: index).reading.choices(over: defaults)
    }
}
