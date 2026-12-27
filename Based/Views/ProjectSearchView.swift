import SwiftUI

/// Find in Project in the sidebar: a search field, then matches grouped by file.
/// Selecting a match opens the file with the match selected. The arrow beside the
/// field shows another one, for what to replace the matches with (Replace in Project).
struct ProjectSearchView: View {
    let workspace: WorkspaceModel
    @Bindable var model: ProjectSearchModel
    private enum Field { case query, replacement }
    @FocusState private var focusedField: Field?
    @State private var selection: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 2) {
                replaceToggle
                VStack(spacing: 6) {
                    field
                    if model.showsReplace { replaceField }
                }
            }
            .padding(.leading, 4)
            .padding(.trailing, 10)
            summary
                .padding(.horizontal, 14)
            results
        }
        .padding(.top, 2)
        .onAppear(perform: takeFocus)
        .onChange(of: workspace.sidebarFocusRequest) { takeFocus() }
        .onChange(of: focusedField) { _, field in workspace.isSidebarFieldFocused = field != nil }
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

    /// Takes a pending ⇧⌘F, or Replace in Project's (see `WorkspaceModel.takeSidebarFocus`).
    private func takeFocus() {
        if workspace.takeSidebarFocus(.search) {
            DispatchQueue.main.async { focusedField = .query }
        } else if workspace.takeSidebarFocus(.replace) {
            DispatchQueue.main.async { focusedField = .replacement }
        }
    }

    /// ⌥Return in the fields or the list: replaces the selected match, or every match of the selected file, as
    /// the row's button does.
    private func replaceSelected() -> KeyPress.Result {
        guard model.showsReplace, let id = selection else { return .ignored }
        for file in model.results {
            if file.id == id {
                selection = nil
                workspace.replaceSearchMatches(in: file.url)
                return .handled
            }
            if let match = file.matches.first(where: { $0.id == id }) {
                // The next match takes this one's place in the list, and wouldn't open when clicked if it were
                // selected already.
                selection = nil
                workspace.replaceSearchMatch(match, in: file.url)
                return .handled
            }
        }
        return .ignored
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

    private var replaceToggle: some View {
        Button {
            model.showsReplace.toggle()
            // On to what's missing: something to search for comes first.
            focusedField = model.showsReplace && !model.query.isEmpty ? .replacement : .query
        } label: {
            Image(systemName: "chevron.right")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(model.showsReplace ? 90 : 0))
                .frame(width: 14, height: 28)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .hint(model.showsReplace ? "Hide Replace (Escape in the Replace field)"
                                 : KeybindSettings.shared.help("Show Replace", for: .replaceInProject))
        .accessibilityLabel(model.showsReplace ? "Hide Replace" : "Show Replace")
    }

    private var replaceField: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.2.squarepath")
                .foregroundStyle(.secondary)
                // As wide as the search field's, so the text of the two lines up.
                .font(.system(size: 11))
                .frame(width: 14)
            TextField("Replace", text: $model.replacement)
                .textFieldStyle(.plain)
                .focused($focusedField, equals: .replacement)
                // Escape hides the field and goes back to the search field.
                .onExitCommand {
                    model.showsReplace = false
                    focusedField = .query
                }
                .onKeyPress(keys: [.tab], phases: .down) { _ in
                    focusedField = .query
                    return .handled
                }
                .onLineMove { moveSelection(by: $0) }
                .onKeyPress(keys: [.return], phases: .down) { press in
                    press.modifiers.contains(.option) ? replaceSelected() : .ignored
                }
                // Return: Replace All, which counts the matches and asks first.
                .onSubmit { workspace.replaceAllInProject() }
                .frame(minHeight: 18)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.primary.opacity(0.07)))
    }

    private var field: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .frame(width: 14)
            TextField("Search", text: $model.query)
                .textFieldStyle(.plain)
                .focused($focusedField, equals: .query)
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
                // Tab: on to the Replace field, when it shows.
                .onKeyPress(keys: [.tab], phases: .down) { _ in
                    guard model.showsReplace else { return .ignored }
                    focusedField = .replacement
                    return .handled
                }
                .onKeyPress(keys: [.return], phases: .down) { press in
                    press.modifiers.contains(.option) ? replaceSelected() : .ignored
                }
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
            .hint(model.isCaseSensitive ? "Match Case: On" : "Match Case: Off")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.primary.opacity(0.07)))
    }

    /// What was found, and the button that replaces all of it.
    @ViewBuilder
    private var summary: some View {
        if model.showsReplace, !model.query.isEmpty {
            HStack(spacing: 6) {
                status
                Spacer(minLength: 0)
                Button("Replace All") { workspace.replaceAllInProject() }
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(model.replaceAllRequest == nil)
                    .hint("Replace every match in the project (Return in the Replace field)")
            }
        } else {
            status
        }
    }

    @ViewBuilder
    private var status: some View {
        if model.isReplacing || model.isSearching && model.notice == nil {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(model.isReplacing ? "Replacing…" : "Searching…")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        } else if !model.query.isEmpty {
            Group {
                if let notice = model.notice {
                    Text(notice)
                } else if model.matchCount == 0 {
                    Text("No results" + indexNote)
                } else {
                    let found = "\(ProjectReplace.results(model.matchCount)) in \(ProjectReplace.fileCount(model.results.count))"
                    Text(found + (model.isTruncated ? " (first \(ProjectSearch.maxMatches.formatted()) shown)" : "")
                         + indexNote)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    /// The project has more files than the index takes: say the search did not reach them all.
    private var indexNote: String {
        model.isIndexLimited ? ", in the first \(ProjectFileIndex.maxFiles.formatted()) files" : ""
    }

    private var results: some View {
        ScrollViewReader { proxy in
        List(selection: $selection) {
            ForEach(model.results) { file in
                FileHeaderRow(file: file, isCollapsed: model.collapsedFiles.contains(file.url), replace: model.showsReplace ? {
                    selection = nil
                    workspace.replaceSearchMatches(in: file.url)
                } : nil) {
                    if model.collapsedFiles.contains(file.url) {
                        model.collapsedFiles.remove(file.url)
                    } else {
                        model.collapsedFiles.insert(file.url)
                    }
                }
                .tag(file.id)
                if !model.collapsedFiles.contains(file.url) {
                    ForEach(file.matches) { match in
                        MatchRow(match: match, replace: model.showsReplace ? {
                            // The next match takes this one's place in the list, and
                            // wouldn't open when clicked if it were selected already.
                            selection = nil
                            workspace.replaceSearchMatch(match, in: file.url)
                        } : nil)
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
        // Return in the list opens the match too; ⌥Return replaces it.
        .onKeyPress(keys: [.return], phases: .down) { press in
            if press.modifiers.contains(.option) { return replaceSelected() }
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
    /// `nil` while the Replace field is hidden.
    let replace: (() -> Void)?
    let toggle: () -> Void
    @State private var isHovered = false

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
            .hint(isCollapsed ? "Show Matches" : "Hide Matches")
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
            if let replace {
                ReplaceButton(title: "Replace All in “\(file.url.lastPathComponent)”", isHovered: isHovered, action: replace)
            }
        }
        .font(.system(size: EditorSettings.shared.sidebarFontSize))
        .contentShape(.rect)
        .onHover { isHovered = $0 }
    }
}

/// Replaces a row's matches (⌥Return on the selected row). Always there, faint until the pointer is on the row,
/// so VoiceOver can reach it.
private struct ReplaceButton: View {
    let title: String
    let isHovered: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.2.squarepath")
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 18, height: 16)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(isHovered ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
        .hint("\(title) (⌥↩)")
        .accessibilityLabel(title)
    }
}

private struct MatchRow: View {
    let match: SearchMatch
    /// `nil` while the Replace field is hidden.
    let replace: (() -> Void)?
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 4) {
            Text(highlighted)
                .lineLimit(1)
                .truncationMode(.tail)
                // A point larger than the file names, as `.callout` is at the default size.
                .font(.system(size: EditorSettings.shared.sidebarFontSize + 1))
                .hint("Line \(match.line)")
            if let replace {
                Spacer(minLength: 4)
                ReplaceButton(title: "Replace on Line \(match.line)", isHovered: isHovered, action: replace)
            }
        }
        .padding(.leading, 32)
        .contentShape(.rect)
        .onHover { isHovered = $0 }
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
