import SwiftUI

/// What a search result does in the pane it opens: scroll to the row, wash it in the accent color for a moment,
/// and give it the keyboard. Settings owns one and passes it down the environment; rows mark themselves with
/// `.settingsRow(id)`.
@Observable
final class SettingsSearchState {
    struct Request: Equatable {
        let id: String
        let serial: Int
    }

    /// The row to scroll to (a new serial each time, so the same row can be asked twice).
    private(set) var scroll: Request?
    /// The row the keyboard should go to.
    private(set) var focus: Request?
    /// The row that is washed, and whether the wash is on (it fades when this goes false).
    private(set) var highlightedID: String?
    private(set) var isLit = false
    private var serial = 0

    func requestScroll(to id: String) {
        serial += 1
        scroll = Request(id: id, serial: serial)
    }

    func highlight(_ id: String) {
        highlightedID = id
        isLit = true
        // The next turn, so the wash is drawn once at full strength before it fades.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self.isLit = false }
    }

    func requestFocus(_ id: String) {
        serial += 1
        focus = Request(id: id, serial: serial)
    }
}

extension View {
    /// Marks a row (or the control that is the row) as a setting Settings search can open: it gets the id the
    /// scroll goes to, the highlight, and, when `takesFocus`, the keyboard. For a row whose control sits inside
    /// (a button in a `LabeledContent`), pass `takesFocus: false` and mark the control with `settingsFocus`.
    func settingsRow(_ id: String, takesFocus: Bool = true) -> some View {
        modifier(SettingsRowModifier(id: id, takesFocus: takesFocus))
    }

    /// Where the keyboard goes when search opens the row `id`. With a `focus` binding the view's own (a view that
    /// already has a `FocusState`), that one is set; without, the view gets its own.
    func settingsFocus(_ id: String, binding: FocusState<Bool>.Binding? = nil) -> some View {
        modifier(SettingsFocusModifier(id: id, external: binding))
    }
}

private struct SettingsRowModifier: ViewModifier {
    let id: String
    let takesFocus: Bool
    @Environment(SettingsSearchState.self) private var state: SettingsSearchState?

    func body(content: Content) -> some View {
        let washed = state?.highlightedID == id && state?.isLit == true
        content
            .id(id)
            .modifier(OptionalFocus(id: id, enabled: takesFocus))
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.accentColor.opacity(washed ? 0.3 : 0))
                    .padding(.horizontal, -8)
                    .padding(.vertical, -3)
                    // Appears at once, fades out slowly.
                    .animation(washed ? nil : .easeOut(duration: 1.6), value: washed)
                    .allowsHitTesting(false)
            }
    }
}

private struct OptionalFocus: ViewModifier {
    let id: String
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled { content.modifier(SettingsFocusModifier(id: id, external: nil)) } else { content }
    }
}

private struct SettingsFocusModifier: ViewModifier {
    let id: String
    let external: FocusState<Bool>.Binding?
    @FocusState private var ownFocus: Bool
    @Environment(SettingsSearchState.self) private var state: SettingsSearchState?

    func body(content: Content) -> some View {
        Group {
            if external != nil { content } else { content.focused($ownFocus) }
        }
        .onChange(of: state?.focus) { _, request in
            guard let request, request.id == id else { return }
            if let external { external.wrappedValue = true } else { ownFocus = true }
        }
    }
}
