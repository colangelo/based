import AppKit
import SwiftUI

/// The sidebar of a window from New Window (⇧⌘N), which has no folder: as VS Code's "No Folder Opened", with one
/// thing to do, open a folder, which turns the window into that folder's project window with its tabs.
struct NoFolderSidebar: View {
    let workspace: WorkspaceModel
    @FocusState private var isButtonFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The title bar row, as the file tree's: traffic lights, then the title, then the buttons.
            HStack(spacing: 0) {
                Text("No Folder Opened")
                    .font(.headline)
                    .lineLimit(1)
                Spacer(minLength: 8)
                SettingsButton()
                SidebarToggleButton(workspace: workspace)
            }
            .frame(height: WorkspaceLayout.titleBarHeight)
            .padding(.leading, WorkspaceLayout.trafficLightsWidth)
            .padding(.trailing, 4)

            VStack(alignment: .leading, spacing: 12) {
                Text("You have not yet opened a folder.")
                    .foregroundStyle(.secondary)
                Button {
                    workspace.chooseFolderForScratch()
                } label: {
                    Text("Open Folder…")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .focused($isButtonFocused)
                .onChange(of: isButtonFocused) { _, focused in workspace.isOpenFolderFocused = focused }
                // Return here only: as the window's default button it would take Return from the editor too.
                .onKeyPress(.return) {
                    workspace.chooseFolderForScratch()
                    return .handled
                }
                .onKeyPress(.escape) {
                    workspace.focusEditor()
                    return .handled
                }
                .help("Open a folder in this window, with its tabs")
                Text("Or save the file (⌘S) into a folder: the window opens that folder.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)

            Spacer(minLength: 0)
        }
        .onAppear { takeFocus() }
        .onChange(of: workspace.sidebarFocusRequest) { takeFocus() }
    }

    /// The Explorer's keys (⇧⌘E, showing the sidebar) put the keyboard on the button.
    private func takeFocus() {
        guard workspace.takeSidebarFocus(.tree) else { return }
        DispatchQueue.main.async { isButtonFocused = true }
    }
}
