import SwiftUI

/// File › File Statistics…: opens the ⓘ panel for the active pane. The command palette lists it too, as it
/// does every menu item.
struct StatsCommands: Commands {
    @ObservedObject private var keyWorkspace = KeyWorkspace.shared

    var body: some Commands {
        CommandGroup(after: .textEditing) {
            Button("File Statistics…") {
                if let workspace = keyWorkspace.current {
                    StatsPanelState.shared.openWorkspace = ObjectIdentifier(workspace)
                }
            }
            .disabled(keyWorkspace.current?.activeBuffer?.textController == nil)
        }
    }
}
