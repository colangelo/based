import SwiftUI

/// Where the keyboard is in Settings' sidebar.
enum SettingsSidebarFocus: Hashable {
    case search, list
}

/// The search field at the top of the sidebar: full width, rounded, a magnifier, "Search Settings", a clear
/// button while there is text, and an accent ring while it has the keyboard.
struct SettingsSearchField: View {
    @Binding var text: String
    var focus: FocusState<SettingsSidebarFocus?>.Binding
    /// Escape: the owner clears the text first and closes the window when there is none.
    let onEscape: () -> Void
    let onSubmit: () -> Void
    /// ↓ / ⌃N is +1, ↑ / ⌃P is -1.
    let onMove: (Int) -> Void

    var body: some View {
        let isFocused = focus.wrappedValue == .search
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search Settings", text: $text)
                .textFieldStyle(.plain)
                .focused(focus, equals: .search)
                // Escape reaches a text field as the cancel command, never as a key press.
                .onExitCommand(perform: onEscape)
                .onLineMove(onMove)
                .onSubmit(onSubmit)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help("Clear")
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.primary.opacity(0.07)))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.7), lineWidth: isFocused ? 2 : 0)
        }
        .accessibilityElement(children: .contain)
    }
}

/// The results, replacing the pane list while there is text. The keyboard stays in the field, which moves
/// `selected`; a click opens a result too.
struct SettingsSearchResults: View {
    let query: String
    let results: [SettingsSearchEntry]
    let selected: String?
    let open: (SettingsSearchEntry) -> Void

    var body: some View {
        if results.isEmpty {
            VStack(spacing: 4) {
                Text("No settings match")
                    .font(.headline)
                Text("“\(query.trimmingCharacters(in: .whitespaces))”")
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(16)
        } else {
            ScrollViewReader { proxy in
                List {
                    ForEach(results) { entry in
                        row(entry)
                            .id(entry.id)
                    }
                }
                .onChange(of: selected) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
        }
    }

    func row(_ entry: SettingsSearchEntry) -> some View {
        let isSelected = entry.id == selected
        return Button { open(entry) } label: {
            HStack(spacing: 8) {
                SettingsIcon(pane: entry.pane, size: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.title)
                        .lineLimit(2)
                    Text(Self.subtitle(entry))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .listRowBackground(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.accentColor.opacity(isSelected ? 0.22 : 0))
                .padding(.horizontal, 6)
        )
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// "Editor › Cursor", or "Pane" for a pane.
    static func subtitle(_ entry: SettingsSearchEntry) -> String {
        if entry.isPane { return "Pane" }
        return entry.section.isEmpty || entry.section == entry.pane.title
            ? entry.pane.title : "\(entry.pane.title) › \(entry.section)"
    }
}
