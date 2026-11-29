import AppKit
import SwiftUI

/// One menu command in the palette: where it is in the menu bar and its shortcut.
struct PaletteCommand: Identifiable {
    let id: Int
    /// "View › Hide Sidebar".
    let title: String
    let shortcut: String
    let item: NSMenuItem
}

/// The command palette (⇧⌘P): every enabled command of the menu bar, searchable, with its shortcut, so it is
/// also the list of Based's shortcuts. It reads the menu bar each time it opens, so new commands appear in it
/// with no list to keep.
@Observable
final class CommandPaletteModel {
    var query = "" {
        // Only on a real change, as in Quick Open: Return must run the row that is selected.
        didSet { if query != oldValue { filter() } }
    }
    private(set) var results: [PaletteCommand] = []
    var selectedIndex = 0
    @ObservationIgnored private var commands: [PaletteCommand] = []

    var selectedCommand: PaletteCommand? {
        results.indices.contains(selectedIndex) ? results[selectedIndex] : nil
    }

    func prepare() {
        commands = []
        if let menu = NSApp.mainMenu {
            // The app menu (Based) comes first; its title in the bar is the app's name.
            for top in menu.items {
                guard let submenu = top.submenu else { continue }
                collect(submenu, path: top.title.isEmpty ? "Based" : top.title)
            }
        }
        query = ""
        filter()
    }

    private func collect(_ menu: NSMenu, path: String) {
        // Lets each item validate itself, so the palette lists only what would work now.
        menu.update()
        for item in menu.items where !item.isSeparatorItem && !item.isHidden {
            if item.title == "Services" { continue }
            let title = "\(path) › \(item.title)"
            if let submenu = item.submenu {
                collect(submenu, path: title)
            } else if item.isEnabled, !item.title.isEmpty, item.title != Self.ownTitle {
                commands.append(PaletteCommand(id: commands.count, title: title, shortcut: Self.shortcut(of: item), item: item))
            }
        }
    }

    static let ownTitle = "Command Palette…"

    /// Every word of the query, in any order, somewhere in the title; titles that start a word with the
    /// first one come first.
    private func filter() {
        let words = query.lowercased().split(separator: " ").map(String.init)
        if words.isEmpty {
            results = commands
        } else {
            let matching = commands.filter { command in
                let title = command.title.lowercased()
                return words.allSatisfy { title.contains($0) }
            }
            let first = words[0]
            results = matching.sorted { lhs, rhs in
                let l = Self.startsWord(lhs.title.lowercased(), with: first)
                let r = Self.startsWord(rhs.title.lowercased(), with: first)
                return l != r ? l : lhs.id < rhs.id
            }
        }
        selectedIndex = 0
    }

    private static func startsWord(_ title: String, with word: String) -> Bool {
        title.hasPrefix(word) || title.contains(" " + word)
    }

    func moveSelection(by offset: Int) {
        guard !results.isEmpty else { return }
        selectedIndex = (selectedIndex + offset + results.count) % results.count
    }

    /// The shortcut as the menu shows it, such as ⇧⌘E.
    static func shortcut(of item: NSMenuItem) -> String {
        guard !item.keyEquivalent.isEmpty else { return "" }
        let flags = item.keyEquivalentModifierMask
        var text = ""
        if flags.contains(.control) { text += "⌃" }
        if flags.contains(.option) { text += "⌥" }
        if flags.contains(.shift) { text += "⇧" }
        if flags.contains(.command) { text += "⌘" }
        let key = item.keyEquivalent
        let named: [String: String] = [
            "\t": "⇥", "\r": "↩", " ": "Space", "\u{1b}": "⎋", "\u{7f}": "⌫", "\u{8}": "⌫",
            String(UnicodeScalar(NSUpArrowFunctionKey)!): "↑",
            String(UnicodeScalar(NSDownArrowFunctionKey)!): "↓",
            String(UnicodeScalar(NSLeftArrowFunctionKey)!): "←",
            String(UnicodeScalar(NSRightArrowFunctionKey)!): "→",
        ]
        // An uppercase letter in a key equivalent means ⇧.
        if key.count == 1, key != key.lowercased(), !flags.contains(.shift) { text = text.replacingOccurrences(of: "⌘", with: "⇧⌘") }
        return text + (named[key] ?? key.uppercased())
    }
}

/// Full-window layer for the palette: a click outside it dismisses it.
struct CommandPaletteOverlay: View {
    let workspace: WorkspaceModel

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear
                .contentShape(.rect)
                .onTapGesture { workspace.hideCommandPalette() }

            CommandPalettePanel(workspace: workspace, model: workspace.commandPalette)
                .padding(.top, WorkspaceLayout.titleBarHeight + 12)
                .padding(.horizontal, 24)
        }
        .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
    }
}

private struct CommandPalettePanel: View {
    let workspace: WorkspaceModel
    @Bindable var model: CommandPaletteModel
    @FocusState private var isSearchFocused: Bool

    private static let rowHeight: CGFloat = 30
    private static let maxListHeight: CGFloat = 400

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "command")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                TextField("Run a command, or look up its shortcut", text: $model.query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($isSearchFocused)
                    .onSubmit(run)
                    .onLineMove { model.moveSelection(by: $0) }
                    // Escape reaches a field as the cancel command, not as a key press.
                    .onExitCommand { workspace.hideCommandPalette() }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            Divider()
            if model.results.isEmpty {
                Text("No matching commands")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(model.results.enumerated()), id: \.element.id) { index, command in
                                row(command, isSelected: index == model.selectedIndex)
                                    .frame(height: Self.rowHeight)
                                    .contentShape(.rect)
                                    .onTapGesture { workspace.runFromCommandPalette(command) }
                                    .id(command.id)
                            }
                        }
                        .padding(6)
                    }
                    .editorScrollIndicators()
                    .frame(height: min(CGFloat(model.results.count) * Self.rowHeight + 12, Self.maxListHeight))
                    .onChange(of: model.selectedIndex) { _, index in
                        guard model.results.indices.contains(index) else { return }
                        proxy.scrollTo(model.results[index].id)
                    }
                }
            }
        }
        .frame(maxWidth: 640)
        .glassSurface(in: .rect(cornerRadius: 16))
        .onAppear(perform: takeFocus)
    }

    private func row(_ command: PaletteCommand, isSelected: Bool) -> some View {
        HStack(spacing: 8) {
            Text(command.title)
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(command.shortcut)
                .font(.callout.monospaced())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .frame(maxHeight: .infinity)
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.accentColor.opacity(0.22))
            }
        }
    }

    /// The editor's text view lets go first and the field focuses on the next pass, as for Quick Open.
    private func takeFocus() {
        workspace.window?.makeFirstResponder(nil)
        DispatchQueue.main.async { isSearchFocused = true }
    }

    private func run() {
        guard let command = model.selectedCommand else { return }
        workspace.runFromCommandPalette(command)
    }
}
