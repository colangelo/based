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

/// One window's reading choices, and whether its Markdown opens as a preview (#124: per window, ac 2026-12-19). A
/// new window starts from the defaults in `EditorSettings`, which View › Reading › Use for New Windows sets; the
/// window's own choices end with it.
@Observable
final class ReadingStyle {
    var theme: ReadingTheme { didSet { if theme != oldValue { changed() } } }
    var font: ReadingFont { didSet { if font != oldValue { changed() } } }
    var size: ReadingSize { didSet { if size != oldValue { changed() } } }
    var width: ReadingWidth { didSet { if width != oldValue { changed() } } }
    /// Markdown files open in their preview rather than their source: the choice last made in this window. It
    /// changes how a file opens, not how a preview looks, so no preview restyles.
    var previewsMarkdown: Bool

    init(settings: EditorSettings = .shared) {
        theme = settings.readingTheme
        font = settings.readingFont
        size = settings.readingSize
        width = settings.readingWidth
        previewsMarkdown = settings.previewsMarkdown
    }

    /// Its previews restyle; the notification's object is this style, so other windows' previews don't.
    private func changed() {
        NotificationCenter.default.post(name: .readingStyleDidChange, object: self)
    }

    func useForNewWindows(settings: EditorSettings = .shared) {
        settings.readingTheme = theme
        settings.readingFont = font
        settings.readingSize = size
        settings.readingWidth = width
        settings.previewsMarkdown = previewsMarkdown
    }

    /// The text size: the reading size, scaled as the editor font is from its default (⌘+ and ⌘−).
    var fontSize: Double {
        let settings = EditorSettings.shared
        return (size.points * Double(settings.fontSize / EditorSettings.defaultFontSize) * 10).rounded() / 10
    }

    /// A forced theme turns the page light or dark whatever the window is: `prefers-color-scheme` follows the web
    /// view's appearance.
    var appearance: NSAppearance? {
        switch theme {
        case .auto: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    /// Under a forced theme, which can differ from the window's: an opaque page in the pages neutrals
    /// (ac/frontend `kit/tokens.css`) instead of the window's glass.
    var themeCSS: String {
        switch theme {
        case .auto: ""
        case .light: "html { background: #fafaf9; }"
        case .dark: "html { background: #1c1917; }"
        }
    }
}

/// View › Reading and the preview's Aa menu: one window's four choices, each a checked list, so the palette
/// (⇧⌘P) lists every one.
struct ReadingMenuContent: View {
    @Bindable var style: ReadingStyle

    var body: some View {
        section("Theme", \.theme)
        Divider()
        section("Font", \.font)
        Divider()
        section("Size", \.size)
        Divider()
        section("Width", \.width)
    }

    private func section<T: ReadingChoice>(_ name: String, _ path: ReferenceWritableKeyPath<ReadingStyle, T>) -> some View {
        Section(name) {
            ForEach(Array(T.allCases)) { choice in
                Toggle(choice.title, isOn: Binding(
                    get: { style[keyPath: path] == choice },
                    set: { if $0 { style[keyPath: path] = choice } }
                ))
            }
        }
    }
}
