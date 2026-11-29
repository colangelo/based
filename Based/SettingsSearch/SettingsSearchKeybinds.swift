import Foundation

extension SettingsSearchIndex {
    /// Everything the search can open: each pane, each setting row, and one entry per keybind command, with the
    /// titles the Keybinds pane shows now (the preset names them).
    static func all(keybinds: KeybindSettings) -> [SettingsSearchEntry] {
        let panes = SettingsView.Pane.allCases.map { SettingsSearchEntry(pane: $0, paneSynonyms[$0] ?? []) }
        let words = ["shortcut", "key", "keybind"]
        let commands = ConfigKeyCommand.allCases.map {
            SettingsSearchEntry(configPrefix + $0.id, keybinds.title(for: $0), section: "Configurable", pane: .keybinds, words)
        } + FixedKeyCommand.allCases.map {
            SettingsSearchEntry(fixedPrefix + $0.id, keybinds.title(for: $0), section: "Fixed", pane: .keybinds, words)
        } + SystemKeyCommand.allCases.map {
            SettingsSearchEntry(systemPrefix + $0.id, $0.title, section: "Reserved", pane: .keybinds, words)
        }
        return panes + rows + commands
    }
}
