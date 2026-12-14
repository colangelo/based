import SwiftUI

/// Full-window layer for the Move… picker: a click outside the panel dismisses it.
struct MovePickerOverlay: View {
    let workspace: WorkspaceModel

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear
                .contentShape(.rect)
                .onTapGesture { workspace.hideMovePicker() }

            MovePickerPanel(workspace: workspace, model: workspace.movePicker)
                .padding(.top, WorkspaceLayout.titleBarHeight + 12)
                .padding(.horizontal, 24)
        }
        .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
    }
}

/// The Move… folder picker (#118): a field over the project's folders, filtered as Quick Open filters files.
/// ↑ / ↓ and ⌃N / ⌃P pick, Return moves, Escape cancels.
private struct MovePickerPanel: View {
    let workspace: WorkspaceModel
    @Bindable var model: MovePickerModel
    @FocusState private var isSearchFocused: Bool

    private static let rowHeight: CGFloat = 30
    private static let maxListHeight: CGFloat = 400

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "folder.badge.gearshape")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                TextField("Move “\(model.item?.lastPathComponent ?? "")” to a folder", text: $model.query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($isSearchFocused)
                    .onSubmit(moveSelected)
                    .onLineMove { model.moveSelection(by: $0) }
                    // Escape reaches a field as the cancel command, not as a key press.
                    .onExitCommand { workspace.hideMovePicker() }
                if model.isIndexing {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            Divider()
            if model.results.isEmpty {
                Text(model.isIndexing ? "Reading folders…" : "No matching folders")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(model.results.enumerated()), id: \.element.id) { index, result in
                                MoveFolderRow(result: result, isSelected: index == model.selectedIndex)
                                    .frame(height: Self.rowHeight)
                                    .contentShape(.rect)
                                    .onTapGesture { workspace.moveFromPicker(into: result.item.url) }
                                    .id(result.id)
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

    /// The previous responder lets go first and the field focuses on the next pass, as for Quick Open.
    private func takeFocus() {
        workspace.window?.makeFirstResponder(nil)
        DispatchQueue.main.async { isSearchFocused = true }
    }

    private func moveSelected() {
        guard let result = model.selectedResult else { return }
        workspace.moveFromPicker(into: result.item.url)
    }
}

private struct MoveFolderRow: View {
    let result: MoveFolderResult
    let isSelected: Bool

    var body: some View {
        let item = result.item
        let matched = Set(result.positions)
        HStack(spacing: 8) {
            Image(systemName: result.isRoot ? "shippingbox" : "folder")
                .foregroundStyle(.secondary)
                .frame(width: 16)
            Text(Self.highlight(item.scalars[item.nameStart...], matched: matched))
                .lineLimit(1)
                .layoutPriority(1)
            if result.isRoot {
                Text("project root")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if item.nameStart > 0 {
                // The containing folder, without its trailing slash.
                Text(Self.highlight(item.scalars[..<(item.nameStart - 1)], matched: matched))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer(minLength: 0)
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

    /// Bolds the matched characters and draws them in the primary color.
    private static func highlight(_ scalars: ArraySlice<Unicode.Scalar>, matched: Set<Int>) -> AttributedString {
        var result = AttributedString()
        var run = String.UnicodeScalarView()
        var runIsMatched = false
        func flush() {
            guard !run.isEmpty else { return }
            var piece = AttributedString(String(run))
            if runIsMatched {
                piece.inlinePresentationIntent = .stronglyEmphasized
                piece.foregroundColor = .primary
            }
            result += piece
            run = String.UnicodeScalarView()
        }
        for (offset, scalar) in zip(scalars.indices, scalars) {
            let isMatched = matched.contains(offset)
            if isMatched != runIsMatched { flush(); runIsMatched = isMatched }
            run.append(scalar)
        }
        flush()
        return result
    }
}
