import SwiftUI

/// Find in Project in the sidebar: a search field, then matches grouped by file.
/// Selecting a match opens the file with the match selected.
struct ProjectSearchView: View {
    let workspace: WorkspaceModel
    @Bindable var model: ProjectSearchModel
    @FocusState private var isFieldFocused: Bool
    @State private var selection: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            field
                .padding(.horizontal, 10)
            summary
                .padding(.horizontal, 14)
            results
        }
        .padding(.top, 2)
        .onAppear(perform: takeFocus)
        .onChange(of: workspace.sidebarFocusRequest) { takeFocus() }
        // ⌥⌘C from the field or the list, as the find widget has it.
        .onKeyPress(keys: ["c"], phases: .down) { press in
            guard press.modifiers.intersection([.command, .option, .control, .shift]) == [.command, .option] else { return .ignored }
            model.isCaseSensitive.toggle()
            return .handled
        }
    }

    /// Opens or closes the selected file's matches (← / → and ⌃B / ⌃F on its header row); false if the selection
    /// isn't a file or it's already so.
    private func setSelectedFileExpanded(_ expanded: Bool) -> Bool {
        guard let id = selection, let file = model.results.first(where: { $0.id == id }),
              model.collapsedFiles.contains(file.url) == expanded else { return false }
        if expanded {
            model.collapsedFiles.remove(file.url)
        } else {
            model.collapsedFiles.insert(file.url)
        }
        return true
    }

    /// Takes a pending ⇧⌘F (see `WorkspaceModel.takeSidebarFocus`).
    private func takeFocus() {
        guard workspace.takeSidebarFocus(.search) else { return }
        DispatchQueue.main.async { isFieldFocused = true }
    }

    private func openSelectedMatch() {
        guard let id = selection else { return }
        for file in model.results {
            if let match = file.matches.first(where: { $0.id == id }) {
                EditorFocus.grantNext()
                workspace.openSearchMatch(file.url, range: match.range)
                return
            }
        }
    }

    /// ↑ / ↓ from the field: selects the previous or next match without opening it, while typing
    /// stays in the field. Folded files' matches are skipped.
    private func moveSelection(by offset: Int) {
        let matches = model.results
            .filter { !model.collapsedFiles.contains($0.url) }
            .flatMap { $0.matches.map(\.id) }
        guard !matches.isEmpty else { return }
        if let current = selection, let index = matches.firstIndex(of: current) {
            selection = matches[min(max(index + offset, 0), matches.count - 1)]
        } else {
            selection = offset > 0 ? matches.first : matches.last
        }
    }

    private var field: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search", text: $model.query)
                .textFieldStyle(.plain)
                .focused($isFieldFocused)
                .onChange(of: isFieldFocused) { _, focused in workspace.isSidebarFieldFocused = focused }
                // Escape reaches a text field as the cancel command, never as a key press.
                // The first clears the query; the next goes back to the tree and the editor.
                .onExitCommand {
                    if model.query.isEmpty {
                        workspace.showExplorer()
                        workspace.focusEditor()
                    } else {
                        model.query = ""
                    }
                }
                .onLineMove { moveSelection(by: $0) }
                // Return: the first match if none is chosen yet, then on to the editor.
                // Return opens the selected match (the first if none is) and moves into it.
                .onSubmit {
                    if selection == nil { moveSelection(by: 1) }
                    openSelectedMatch()
                }
            Button {
                model.isCaseSensitive.toggle()
            } label: {
                Text("Aa")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(model.isCaseSensitive ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .frame(width: 24, height: 18)
                    .background {
                        if model.isCaseSensitive {
                            RoundedRectangle(cornerRadius: 4).fill(Color.accentColor.opacity(0.18))
                        }
                    }
            }
            .buttonStyle(.plain)
            .help(model.isCaseSensitive ? "Match Case: On" : "Match Case: Off")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.primary.opacity(0.07)))
    }

    @ViewBuilder
    private var summary: some View {
        if model.isSearching {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("Searching…")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        } else if !model.query.isEmpty {
            Group {
                if model.matchCount == 0 {
                    Text("No results")
                } else {
                    let results = model.matchCount == 1 ? "1 result" : "\(model.matchCount.formatted()) results"
                    let files = model.results.count == 1 ? "1 file" : "\(model.results.count.formatted()) files"
                    Text("\(results) in \(files)" + (model.isTruncated ? " (first \(ProjectSearch.maxMatches.formatted()) shown)" : ""))
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private var results: some View {
        ScrollViewReader { proxy in
        List(selection: $selection) {
            ForEach(model.results) { file in
                FileHeaderRow(file: file, isCollapsed: model.collapsedFiles.contains(file.url)) {
                    if model.collapsedFiles.contains(file.url) {
                        model.collapsedFiles.remove(file.url)
                    } else {
                        model.collapsedFiles.insert(file.url)
                    }
                }
                .tag(file.id)
                if !model.collapsedFiles.contains(file.url) {
                    ForEach(file.matches) { match in
                        MatchRow(match: match)
                            .tag(match.id)
                            .id(match.id)
                    }
                }
            }
        }
        // ⌃N / ⌃P beside the list's own ↓ / ↑.
        .onLineMove(arrows: false) { moveSelection(by: $0) }
        // ← / → and ⌃B / ⌃F fold a file's matches, as the tree folds a folder.
        .onFoldKeys { setSelectedFileExpanded($0) }
        .onKeyPress(.rightArrow) { setSelectedFileExpanded(true) ? .handled : .ignored }
        .onKeyPress(.leftArrow) { setSelectedFileExpanded(false) ? .handled : .ignored }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .editorScrollIndicators()
        .environment(\.sidebarRowSize, .small)
        .environment(\.defaultMinListRowHeight, EditorSettings.shared.sidebarFontSize + 11)
        // Return in the list opens the match too.
        .onKeyPress(.return) {
            openSelectedMatch()
            return .handled
        }
        .onChange(of: selection) { _, id in
            guard let id else { return }
            // ↑ / ↓ from the field move the selection without the list scrolling to it.
            proxy.scrollTo(id)
            // Keys only select; a click opens.
            guard !EditorFocus.isKeyboardEvent else { return }
            for file in model.results {
                if let match = file.matches.first(where: { $0.id == id }) {
                    workspace.openSearchMatch(file.url, range: match.range)
                    return
                }
            }
        }
        }
    }
}

private struct FileHeaderRow: View {
    let file: SearchFileResult
    let isCollapsed: Bool
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button(action: toggle) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                    .frame(width: 12, height: 16)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            FileIcon(url: file.url, width: EditorSettings.shared.sidebarIconWidth)
                .padding(.trailing, 2)
            Text(file.url.lastPathComponent)
                .lineLimit(1)
                .layoutPriority(1)
            let folder = (file.path as NSString).deletingLastPathComponent
            if !folder.isEmpty {
                Text(folder)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer(minLength: 4)
            Text(file.matches.count.formatted())
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Capsule().fill(.primary.opacity(0.08)))
        }
        .font(.system(size: EditorSettings.shared.sidebarFontSize))
    }
}

private struct MatchRow: View {
    let match: SearchMatch

    var body: some View {
        Text(highlighted)
            .lineLimit(1)
            .truncationMode(.tail)
            // A point larger than the file names, as `.callout` is at the default size.
            .font(.system(size: EditorSettings.shared.sidebarFontSize + 1))
            .padding(.leading, 32)
            .help("Line \(match.line)")
    }

    /// The line with the match in bold on a soft accent background.
    private var highlighted: AttributedString {
        let preview = match.preview as NSString
        let range = match.previewRange
        guard range.location >= 0, NSMaxRange(range) <= preview.length else { return AttributedString(match.preview) }
        var result = AttributedString(preview.substring(to: range.location))
        result.foregroundColor = .secondary
        var hit = AttributedString(preview.substring(with: range))
        hit.inlinePresentationIntent = .stronglyEmphasized
        hit.backgroundColor = Color.accentColor.opacity(0.25)
        var rest = AttributedString(preview.substring(from: NSMaxRange(range)))
        rest.foregroundColor = .secondary
        result.append(hit)
        result.append(rest)
        return result
    }
}
