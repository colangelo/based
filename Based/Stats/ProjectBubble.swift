import SwiftUI

// The status bubble of a pane with no text status bar: an empty editor, an image, a PDF, a video, a preview or
// the changes. It sits in the corner where the editor's own bubble does, with the same surface, so the window's
// color (Window Color › Status) shows in every window. `ProjectBubbleView` takes plain data, so it renders on its own.

/// What the bubble says: the project, its branch and the way into a file.
struct ProjectBubbleView: View {
    /// The project folder's name; nil in a scratch window, which has none.
    let folderName: String?
    /// The git branch, when the project has one.
    let branch: String?
    /// "⌘P" as the keybind is set now; nil where Quick Open is not available.
    let quickOpenKeys: String?
    var showBranch: () -> Void = {}
    var quickOpen: () -> Void = {}
    var branchHelp = ""
    var quickOpenHelp = ""

    var body: some View {
        HStack(spacing: 12) {
            if let folderName {
                Label(folderName, systemImage: "folder")
                    .labelStyle(.titleAndIcon)
                    .truncationMode(.middle)
                    .frame(maxWidth: 200)
            } else {
                Text("Untitled").fixedSize()
            }
            if let branch {
                Button(action: showBranch) {
                    Label(branch, systemImage: "arrow.triangle.branch")
                        .labelStyle(.titleAndIcon)
                        .truncationMode(.middle)
                        .frame(maxWidth: 160)
                }
                .buttonStyle(.plain)
                .help(branchHelp)
                .accessibilityLabel("Branch: \(branch)")
            }
            if let quickOpenKeys {
                Button(action: quickOpen) {
                    Text("\(quickOpenKeys) Open a file").fixedSize()
                }
                .buttonStyle(.plain)
                .help(quickOpenHelp)
            }
        }
        .font(.caption)
        .lineLimit(1)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .fixedSize()
    }
}

/// The bubble with the window's data, and the same surface and hover as the editor's.
struct ProjectBubble: View {
    let workspace: WorkspaceModel

    var body: some View {
        let keybinds = KeybindSettings.shared
        let branch = workspace.git.snapshot?.branch
        ProjectBubbleView(
            folderName: workspace.isScratch ? nil : workspace.name,
            branch: workspace.isScratch ? nil : branch.map { $0.name ?? "Detached" },
            quickOpenKeys: workspace.isScratch ? nil : keybinds.keybind(for: ConfigKeyCommand.quickOpen).displayName,
            showBranch: { workspace.showChanges() },
            quickOpen: workspace.toggleQuickOpen,
            branchHelp: (branch?.name.map { "\($0) · " } ?? "") + keybinds.help("Source Control", for: .sourceControl),
            quickOpenHelp: keybinds.help("Quick Open", for: .quickOpen)
        )
        .statusBubble(workspace: workspace)
        .fixedSize()
    }
}
