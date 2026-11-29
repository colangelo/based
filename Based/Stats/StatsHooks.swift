import SwiftUI

// What the status bubble's hooks (one line each in `EditorArea.swift`) call: the window's color for the halo,
// and the ⓘ button with its popover.

extension View {
    /// Hover look and halo for the status bubble, which also draws its `statusBarSurface()`.
    func statusBubble(workspace: WorkspaceModel) -> some View {
        modifier(StatusBubbleHost(workspace: workspace))
    }
}

private struct StatusBubbleHost: ViewModifier {
    let workspace: WorkspaceModel

    func body(content: Content) -> some View {
        // The window's color, or Based's accent when the window has none.
        let color = WindowColors.shared.color(for: WindowColors.key(for: workspace)) ?? EditorSettings.shared.accentColor
        content.modifier(StatusBubbleHover(color: Color(nsColor: color)))
    }
}

/// Which window's statistics panel is open, and the project tables already counted.
@MainActor @Observable
final class StatsPanelState {
    static let shared = StatsPanelState()
    private init() {}

    /// The workspace whose panel is open (anchored to its focused pane's ⓘ).
    var openWorkspace: ObjectIdentifier?
    /// By project path, until Refresh.
    var projects: [String: ProjectStats] = [:]
}

/// The ⓘ at the bubble's right end.
struct StatsInfoButton: View {
    let buffer: EditorBuffer
    let workspace: WorkspaceModel

    private var state: StatsPanelState { .shared }
    private var id: ObjectIdentifier { ObjectIdentifier(workspace) }

    var body: some View {
        Button {
            state.openWorkspace = state.openWorkspace == id ? nil : id
        } label: {
            Image(systemName: "info.circle")
        }
        .buttonStyle(.plain)
        .help("File and Project Statistics")
        .accessibilityLabel("File and Project Statistics")
        .popover(isPresented: Binding(
            get: { state.openWorkspace == id },
            set: { if !$0, state.openWorkspace == id { state.openWorkspace = nil } }
        ), arrowEdge: .top) {
            StatsPanel(buffer: buffer, workspace: workspace)
        }
    }
}

/// The panel with live data: the file's text, read again as it changes, and the project table.
private struct StatsPanel: View {
    let buffer: EditorBuffer
    let workspace: WorkspaceModel

    @State private var file = FileStats(language: "Plain Text", lines: LineCounts(), text: TextCounts())
    @State private var selection: TextCounts?
    @State private var project: ProjectStatsState = .counting
    @State private var refreshes = 0
    @State private var counted = false

    private var state: StatsPanelState { .shared }
    private var rootKey: String { workspace.rootURL.path(percentEncoded: false) }

    var body: some View {
        StatsPanelView(
            fileName: buffer.name,
            file: file,
            selection: selection,
            project: workspace.kind == .project ? project : nil,
            onRefresh: {
                state.projects[rootKey] = nil
                refreshes += 1
            },
            onClose: { state.openWorkspace = nil }
        )
        // Counted when it opens and again after each pause in typing or moving the selection.
        .task(id: Update(revision: buffer.textRevision, cursor: buffer.cursor)) {
            if counted { try? await Task.sleep(for: .milliseconds(250)) }
            guard !Task.isCancelled else { return }
            updateFile()
            counted = true
        }
        .task(id: refreshes) {
            guard workspace.kind == .project else { return }
            if let cached = state.projects[rootKey] {
                project = .done(cached)
                return
            }
            project = .counting
            let stats = await CodeStats.projectStats(root: workspace.rootURL)
            guard !Task.isCancelled else { return }
            state.projects[rootKey] = stats
            project = .done(stats)
        }
    }

    private struct Update: Equatable {
        var revision: Int
        var cursor: EditorBuffer.CursorStatus
    }

    private func updateFile() {
        guard let textView = buffer.textController?.textView else { return }
        let text = textView.string
        file = CodeStats.fileStats(of: text, url: buffer.url)
        let range = textView.selectedRange()
        if range.length > 0, let swiftRange = Range(range, in: text) {
            selection = CodeStats.fileStats(of: String(text[swiftRange]), url: buffer.url).text
        } else {
            selection = nil
        }
    }
}
