import SwiftUI

/// One window's reading choices, and whether its Markdown opens as a preview (#124: per window, ac 2026-12-19). A
/// new window starts from the defaults in `EditorSettings` (View › Reading), a window the launch reopens from its
/// own (`OpenWindowsStore`); the preview's Aa menu changes this window's.
@Observable
final class ReadingStyle {
    var choices: ReadingChoices {
        didSet {
            guard choices != oldValue else { return }
            if choices.looksDifferent(from: oldValue) { changed() }
            onChange?()
        }
    }
    /// The open windows' list saves the choices again (`OpenWindowsStore`).
    @ObservationIgnored var onChange: (() -> Void)?

    var theme: ReadingTheme { choices.theme }
    var font: ReadingFont { choices.font }
    var size: ReadingSize { choices.size }
    var width: ReadingWidth { choices.width }
    /// The choice last made in this window. It changes how a file opens, not how a preview looks, so no preview
    /// restyles.
    var previewsMarkdown: Bool {
        get { choices.previewsMarkdown }
        set { choices.previewsMarkdown = newValue }
    }

    init(_ choices: ReadingChoices = EditorSettings.shared.readingDefaults) {
        self.choices = choices
    }

    /// Its previews restyle; the notification's object is this style, so other windows' previews don't.
    private func changed() {
        NotificationCenter.default.post(name: .readingStyleDidChange, object: self)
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

/// The preview's Aa menu (this window's choices) and View › Reading (the defaults for new windows): the four choices,
/// each a checked list, so the palette (⇧⌘P) lists every one.
struct ReadingMenuContent: View {
    @Binding var choices: ReadingChoices

    var body: some View {
        section("Theme", \.theme)
        Divider()
        section("Font", \.font)
        Divider()
        section("Size", \.size)
        Divider()
        section("Width", \.width)
    }

    private func section<T: ReadingChoice>(_ name: String, _ path: WritableKeyPath<ReadingChoices, T>) -> some View {
        Section(name) {
            ForEach(Array(T.allCases)) { choice in
                Toggle(choice.title, isOn: Binding(
                    get: { choices[keyPath: path] == choice },
                    set: { if $0 { choices[keyPath: path] = choice } }
                ))
            }
        }
    }
}
