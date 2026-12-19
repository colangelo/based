import SwiftUI

/// The Markdown preview's reading controls, copied from the pages look (ac/planner
/// `prototypes/pages-upgrade/ref/host_step.py`, #124): theme, font, size and page width.
/// App-wide, as the pages keep one look for every page.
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

extension EditorSettings {
    /// The preview's text size: the reading size, scaled as the editor font is from its default.
    var readingFontSize: Double {
        (readingSize.points * Double(fontSize / Self.defaultFontSize) * 10).rounded() / 10
    }

    /// The preview's page under a forced theme, which can differ from the window's: an opaque page in the pages
    /// neutrals (ac/frontend `kit/tokens.css`) instead of the window's glass.
    var readingThemeCSS: String {
        switch readingTheme {
        case .auto: ""
        case .light: "html { background: #fafaf9; }"
        case .dark: "html { background: #1c1917; }"
        }
    }
}

/// View › Reading and the preview's Aa menu: the four choices, each a checked list, so the palette (⇧⌘P) lists
/// every one.
struct ReadingMenuContent: View {
    @Bindable private var settings = EditorSettings.shared

    var body: some View {
        section("Theme", \.readingTheme)
        Divider()
        section("Font", \.readingFont)
        Divider()
        section("Size", \.readingSize)
        Divider()
        section("Width", \.readingWidth)
    }

    private func section<T: ReadingChoice>(_ name: String, _ path: ReferenceWritableKeyPath<EditorSettings, T>) -> some View {
        Section(name) {
            ForEach(Array(T.allCases)) { choice in
                Toggle(choice.title, isOn: Binding(
                    get: { settings[keyPath: path] == choice },
                    set: { if $0 { settings[keyPath: path] = choice } }
                ))
            }
        }
    }
}
