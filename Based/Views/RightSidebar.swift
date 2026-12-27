import SwiftUI

/// The right sidebar, under the title bar row: a segmented control, then the outline
/// of the file in the focused pane, or what there is to know about the file.
///
/// The keyboard is in the part under the control, whichever it shows, so it stays there when another file or the other
/// part comes: ↑ / ↓ or ⌃P / ⌃N move, Return goes to an outline's item or copies a value, Escape goes back to the editor.
struct RightSidebar: View {
    let workspace: WorkspaceModel

    @State private var outline = OutlineModel()
    @State private var info = FileInfoModel()
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            modePicker
                .padding(.horizontal, WorkspaceLayout.cardInset)
                .padding(.bottom, 8)

            // Not a `Group`: that hands its modifiers to whichever view is in it, and the keyboard would go with the
            // view each time another takes its place, as when the outline has been read or another file comes (#145).
            ZStack {
                if let buffer = workspace.activeBuffer {
                    switch workspace.rightSidebarMode {
                    case .outline:
                        OutlineView(model: outline, buffer: buffer, workspace: workspace, hasKeyboard: isFocused)
                            .id(ObjectIdentifier(buffer))
                    case .info:
                        FileInfoView(model: info, buffer: buffer, workspace: workspace, hasKeyboard: isFocused)
                            .id(ObjectIdentifier(buffer))
                    }
                } else {
                    SidebarMessage("No File Open")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(.rect)
            .focusable()
            .focusEffectDisabled()
            .focused($isFocused)
            .onChange(of: isFocused) { _, focused in
                workspace.isRightSidebarFocused = focused
                // From where the cursor is, as the highlight was there until now.
                if focused, let buffer = workspace.activeBuffer { outline.selectCurrent(in: buffer) }
            }
            .onLineMove { offset in
                guard let buffer = workspace.activeBuffer else { return }
                switch workspace.rightSidebarMode {
                case .outline: outline.move(by: offset, in: buffer)
                case .info: info.move(by: offset, in: buffer)
                }
            }
            .onKeyPress(.return, phases: .down) { press in
                guard press.modifiers.intersection([.command, .option, .control, .shift]).isEmpty,
                      let buffer = workspace.activeBuffer else { return .ignored }
                switch workspace.rightSidebarMode {
                case .outline:
                    guard let item = outline.selected(in: buffer) else { return .ignored }
                    workspace.goToOutlineItem(item, in: buffer)
                case .info:
                    guard info.copySelected(in: buffer) else { return .ignored }
                }
                return .handled
            }
            // ← / → and ⌃B / ⌃F close and open an item, as a folder in the file tree; with ⌥, all of them.
            .onFoldKeys { fold($0) }
            .onKeyPress(keys: [.leftArrow, .rightArrow], phases: .down) { press in
                let opens = press.key == .rightArrow
                switch press.modifiers.intersection([.command, .option, .control, .shift]) {
                case []: return fold(opens) ? .handled : .ignored
                case .option:
                    guard workspace.rightSidebarMode == .outline, let buffer = workspace.activeBuffer else { return .ignored }
                    outline.foldAll(!opens, in: buffer)
                    return .handled
                default: return .ignored
                }
            }
            .onExitCommand { workspace.focusPaneContent() }
        }
        .onAppear { takeFocus() }
        .onChange(of: workspace.sidebarFocusRequest) { takeFocus() }
        .onDisappear { workspace.isRightSidebarFocused = false }
    }

    private func takeFocus() {
        guard workspace.takeSidebarFocus(.right) else { return }
        DispatchQueue.main.async { isFocused = true }
    }

    private func fold(_ opens: Bool) -> Bool {
        guard workspace.rightSidebarMode == .outline, let buffer = workspace.activeBuffer else { return false }
        return withAnimation(.snappy(duration: 0.2)) { outline.fold(opens: opens, in: buffer) }
    }

    private var modePicker: some View {
        Picker("Right Sidebar", selection: mode) {
            Text("Outline").tag(WorkspaceModel.RightSidebarMode.outline)
            Text("File Info").tag(WorkspaceModel.RightSidebarMode.info)
        }
        .tabsPickerStyle()
        .buttonSizing(.flexible)
        .frame(maxWidth: .infinity)
        .labelsHidden()
        .hint(KeybindSettings.shared.help("Outline", for: .outline) + " · " + KeybindSettings.shared.help("File Info", for: .fileInfo))
    }

    private var mode: Binding<WorkspaceModel.RightSidebarMode> {
        Binding { workspace.rightSidebarMode } set: { workspace.showRightSidebar($0) }
    }
}

/// Said in the middle of the sidebar when there's nothing to list.
private struct SidebarMessage: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: EditorSettings.shared.sidebarFontSize))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Outline

/// The outline of the file in the focused pane, and the row the keys are on.
@Observable
private final class OutlineModel {
    /// `nil` until the text has been read once.
    private(set) var reading: Outline.Reading?
    private(set) var selectedID: String?
    @ObservationIgnored private var source: ObjectIdentifier?

    var items: [OutlineItem] {
        if case .items(let items) = reading { items } else { [] }
    }

    func read(_ buffer: EditorBuffer) async {
        // Each file starts from its own items, not the last file's.
        if source != ObjectIdentifier(buffer) {
            source = ObjectIdentifier(buffer)
            reading = nil
            selectedID = nil
        }
        guard let language = buffer.language, language.hasOutline, buffer.textController != nil else {
            reading = .items([])
            return
        }
        // Once typing pauses, but right away for a file that was just opened.
        if reading != nil { try? await Task.sleep(for: .milliseconds(200)) }
        guard !Task.isCancelled, let text = buffer.textController?.textView.string else { return }
        // A copy: the text view's own string changes with the text.
        let found = await Outline.read((text as NSString).copy() as! NSString, language: language)
        guard found != .cancelled, reading != found else { return }
        reading = found
    }

    func visible(in buffer: EditorBuffer) -> [OutlineItem] {
        Outline.visible(items, collapsed: buffer.collapsedOutlineItems)
    }

    func selected(in buffer: EditorBuffer) -> OutlineItem? {
        visible(in: buffer).first { $0.id == selectedID }
    }

    /// Puts the keys on the item the cursor is in.
    func selectCurrent(in buffer: EditorBuffer) {
        let visible = visible(in: buffer)
        selectedID = (Outline.item(atLine: buffer.cursor.line, in: visible) ?? visible.first)?.id
    }

    func move(by offset: Int, in buffer: EditorBuffer) {
        if let item = Outline.item(offset, from: selectedID, in: visible(in: buffer)) { selectedID = item.id }
    }

    /// Opens or closes the selected item, which can also be one inside of what is to be closed.
    /// `false` when there's nothing to open or close.
    func fold(opens: Bool, in buffer: EditorBuffer) -> Bool {
        guard let item = selected(in: buffer) else { return false }
        let isOpen = item.hasChildren && !buffer.collapsedOutlineItems.contains(item.id)
        if opens {
            guard item.hasChildren, !isOpen else { return false }
            buffer.collapsedOutlineItems.remove(item.id)
        } else if isOpen {
            buffer.collapsedOutlineItems.insert(item.id)
        } else {
            guard let parent = Outline.parent(of: item, in: visible(in: buffer)) else { return false }
            selectedID = parent.id
        }
        return true
    }

    func foldAll(_ closes: Bool, in buffer: EditorBuffer) {
        buffer.collapsedOutlineItems = closes ? Set(items.lazy.filter(\.hasChildren).map(\.id)) : []
        // On what the item the keys were on is inside of now.
        if selected(in: buffer) == nil { selectCurrent(in: buffer) }
    }
}

/// The headings, types and functions of a file, inside one another. A click goes to
/// one; the one the cursor is in is highlighted.
private struct OutlineView: View {
    let model: OutlineModel
    let buffer: EditorBuffer
    let workspace: WorkspaceModel
    let hasKeyboard: Bool

    /// What the outline depends on.
    private struct Source: Equatable {
        var revision: Int
        var language: SyntaxLanguage?
    }

    var body: some View {
        // Not a `Group`, which would read the text again once the items are there (see `RightSidebar`).
        ZStack {
            switch model.reading {
            case .items(let items) where !items.isEmpty: list(items)
            case .items:
                SidebarMessage(buffer.textController != nil && buffer.language?.hasOutline == true
                    ? "Nothing to Outline" : "No Outline for This Kind of File")
            case .tooComplex: SidebarMessage("This File Is Too Long or Too Complex to Outline")
            case .cancelled, nil: Color.clear
            }
        }
        .task(id: Source(revision: buffer.textRevision, language: buffer.language)) {
            await model.read(buffer)
            // The keyboard came before there was anything to select. As it is now: `hasKeyboard` is from before the wait.
            if workspace.isRightSidebarFocused, model.selectedID == nil { model.selectCurrent(in: buffer) }
        }
    }

    private func list(_ items: [OutlineItem]) -> some View {
        let visible = model.visible(in: buffer)
        let current = Outline.item(atLine: buffer.cursor.line, in: visible)?.id
        let selected = hasKeyboard ? model.selectedID : nil
        // Without anything to open, the titles don't need room for a chevron.
        let hasChevrons = items.contains { $0.hasChildren }
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(visible) { item in
                        OutlineRow(
                            item: item, isCurrent: item.id == current, isSelected: item.id == selected,
                            hasChevrons: hasChevrons, isCollapsed: buffer.collapsedOutlineItems.contains(item.id)
                        ) {
                            workspace.goToOutlineItem(item, in: buffer)
                        } toggle: {
                            withAnimation(.snappy(duration: 0.2)) { toggle(item) }
                        }
                        .contextMenu {
                            Button("Expand All") { model.foldAll(false, in: buffer) }
                                .disabled(buffer.collapsedOutlineItems.isEmpty)
                            Button("Collapse All") { model.foldAll(true, in: buffer) }
                                .disabled(!hasChevrons)
                        }
                    }
                    if items.count == Outline.maxItems {
                        Text("Only the first \(Outline.maxItems.formatted()) are listed")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(6)
                    }
                }
                .padding(.horizontal, WorkspaceLayout.cardInset)
                .padding(.bottom, WorkspaceLayout.cardInset)
            }
            .editorScrollIndicators()
            // Follows the cursor and the keys, moving only when the row is out of view.
            .onChange(of: current, initial: true) { _, current in
                if let current { proxy.scrollTo(current) }
            }
            .onChange(of: selected) { _, selected in
                if let selected { proxy.scrollTo(selected) }
            }
        }
    }

    private func toggle(_ item: OutlineItem) {
        if buffer.collapsedOutlineItems.remove(item.id) == nil {
            buffer.collapsedOutlineItems.insert(item.id)
        }
    }
}

private struct OutlineRow: View {
    let item: OutlineItem
    /// The cursor is in it.
    let isCurrent: Bool
    /// The keys are on it.
    let isSelected: Bool
    let hasChevrons: Bool
    let isCollapsed: Bool
    let open: () -> Void
    let toggle: () -> Void

    @State private var isHovering = false

    private var fontSize: CGFloat { EditorSettings.shared.sidebarFontSize }

    var body: some View {
        HStack(spacing: 4) {
            if hasChevrons { chevron }
            Button(action: open) {
                HStack(spacing: 5) {
                    if let symbol = item.kind.symbol {
                        Image(systemName: symbol)
                            .foregroundStyle(item.kind.color)
                            .frame(width: EditorSettings.shared.sidebarIconWidth)
                            .accessibilityHidden(true)
                    }
                    Text(item.title)
                        .fontWeight(item.kind == .mark ? .semibold : .regular)
                        .foregroundStyle(item.kind == .mark ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .hint(item.title)
        }
        .font(.system(size: fontSize))
        .padding(.leading, 4 + CGFloat(min(item.depth, 12)) * 12)
        .padding(.trailing, 6)
        // As high as the rows of the file tree.
        .frame(height: fontSize + 11)
        .background(fill, in: .rect(cornerRadius: 6, style: .continuous))
        .onHover { isHovering = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isCurrent || isSelected ? .isSelected : [])
    }

    private var fill: AnyShapeStyle {
        if isSelected { return AnyShapeStyle(.tint.opacity(0.3)) }
        return AnyShapeStyle(Color.primary.opacity(isCurrent ? 0.1 : isHovering ? 0.05 : 0))
    }

    @ViewBuilder
    private var chevron: some View {
        if item.hasChildren {
            Button(action: toggle) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                    .frame(width: 12, height: 16)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .hint(isCollapsed ? "Expand" : "Collapse")
            .accessibilityLabel(isCollapsed ? "Expand \(item.title)" : "Collapse \(item.title)")
        } else {
            Color.clear.frame(width: 12, height: 16)
        }
    }
}

private extension OutlineItem.Kind {
    /// `nil` for a heading, whose place in the list says enough.
    var symbol: String? {
        switch self {
        case .heading: nil
        case .mark: "bookmark"
        case .namespace: "n.square"
        case .class: "c.square"
        case .struct: "s.square"
        case .enum: "e.square"
        case .interface: "i.square"
        case .extension: "x.square"
        case .function: "f.square"
        case .property: "p.square"
        case .key: "curlybraces"
        case .rule: "number"
        case .target: "target"
        case .table: "tablecells"
        case .file: "doc"
        }
    }

    var color: Color {
        switch self {
        case .class, .struct, .enum, .interface, .extension, .namespace: .purple
        case .function: .blue
        case .property: .teal
        case .heading, .mark, .key, .rule, .target, .table, .file: .secondary
        }
    }
}

// MARK: - File Info

/// What the file system knows about the file in the focused pane, how much there is in it, and the row the keys are on.
@Observable
private final class FileInfoModel {
    struct Row: Identifiable, Equatable {
        let section: String
        let label: String
        let value: String
        /// The file's Finder tags, which are shown with their colors.
        var tags: [String] = []
        var id: String { section + "\u{1F}" + label }
    }

    var info: FileInfo?
    var counts: InfoCounts?
    var selectionCounts: InfoCounts?
    private(set) var selectedID: String?
    /// The row whose value was just copied, which says so for a moment.
    private(set) var copiedID: String?
    @ObservationIgnored private var source: ObjectIdentifier?

    /// Forgets what is known of another file.
    func start(with buffer: EditorBuffer) {
        guard source != ObjectIdentifier(buffer) else { return }
        source = ObjectIdentifier(buffer)
        info = nil
        counts = nil
        selectionCounts = nil
        copiedID = nil
    }

    /// The row the keys are on: the first one until they have moved, or when this file doesn't have the one they were on.
    func selected(in buffer: EditorBuffer) -> Row? {
        let rows = rows(for: buffer)
        return rows.first { $0.id == selectedID } ?? rows.first
    }

    func move(by offset: Int, in buffer: EditorBuffer) {
        let rows = rows(for: buffer)
        guard !rows.isEmpty else { return }
        let index = rows.firstIndex { $0.id == selectedID } ?? 0
        selectedID = rows[min(max(index + offset, 0), rows.count - 1)].id
    }

    /// Copies the selected value; `false` when there's none.
    func copySelected(in buffer: EditorBuffer) -> Bool {
        guard let row = selected(in: buffer) else { return false }
        copy(row)
        return true
    }

    func copy(_ row: Row) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(row.value, forType: .string)
        copiedID = row.id
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            if copiedID == row.id { copiedID = nil }
        }
    }

    func rows(for buffer: EditorBuffer) -> [Row] {
        var rows: [Row] = []
        func add(_ section: String, _ label: String, _ value: String?, tags: [String] = []) {
            if let value { rows.append(Row(section: section, label: label, value: value, tags: tags)) }
        }

        add("File", "Name", buffer.name)
        if buffer.isUntitled {
            add("File", "Where", "Not saved yet")
        } else if let info {
            add("File", "Kind", info.kind)
            add("File", "Size", info.size.map { size in
                size < 1000 ? "\(size) bytes" : "\(size.formatted(.byteCount(style: .file))) (\(size.formatted()) bytes)"
            })
            add("File", "Created", info.created?.formatted(date: .abbreviated, time: .shortened))
            add("File", "Modified", info.modified?.formatted(date: .abbreviated, time: .shortened))
            add("File", "Tags", info.tags.isEmpty ? nil : info.tags.joined(separator: ", "), tags: info.tags)
            add("File", "Permissions", info.permissions.map { "\(FileInfo.symbolic($0)) (\(String($0, radix: 8)))" })
            add("File", "Owner", info.owner.map { owner in info.group.map { "\(owner) (\($0))" } ?? owner })
            add("File", "Path", buffer.url.path(percentEncoded: false))
        } else if buffer.isMissingOnDisk {
            add("File", "Where", "Deleted from disk")
        }

        switch buffer.content {
        case .text:
            add("Text", "Language", buffer.language?.displayName ?? "Plain Text")
            add("Text", "Encoding", buffer.encodingName)
            add("Text", "Line Endings", buffer.lineEndingName)
            add("Text", "Indentation", buffer.indentation.usesTabs ? "Tabs" : "\(buffer.indentation.width) spaces")
            add("Text", "Lines", counted(\.lines, in: buffer))
            add("Text", "Words", counted(\.words, in: buffer))
            add("Text", "Characters", counted(\.characters, in: buffer))
            add("Text", "Cursor", "Line \(buffer.cursor.line.formatted()), Column \(buffer.cursor.column.formatted())")
        case .image(let file):
            add("Image", "Dimensions", dimensions(file.pixelSize))
            add("Image", "Format", file.format)
            add("Image", "Frames", file.animation?.frameCount.formatted())
        case .pdf(let file):
            if !file.isLocked { add("PDF", "Pages", file.pageCount.formatted()) }
        case .video(let file):
            if case .ready = file.state {
                add("Video", "Dimensions", file.pixelSize.map(dimensions))
                add("Video", "Duration", file.duration.map {
                    Duration.seconds($0.rounded()).formatted(.time(pattern: $0 >= 3600 ? .hourMinuteSecond : .minuteSecond))
                })
            }
        default:
            break
        }
        return rows
    }

    /// The count, with the selection's before it when there is one.
    private func counted(_ count: KeyPath<InfoCounts, Int>, in buffer: EditorBuffer) -> String? {
        guard let counts else { return nil }
        let all = counts[keyPath: count].formatted()
        guard buffer.cursor.selectedLength > 0, let selectionCounts else { return all }
        return "\(selectionCounts[keyPath: count].formatted()) of \(all) selected"
    }

    private func dimensions(_ size: CGSize) -> String {
        "\(Int(size.width)) × \(Int(size.height)) px"
    }
}

private struct FileInfoView: View {
    let model: FileInfoModel
    let buffer: EditorBuffer
    let workspace: WorkspaceModel
    let hasKeyboard: Bool

    private struct FileKey: Equatable {
        var url: URL
        var diskRevision: Int
        var refreshCount: Int
    }

    /// The selection is known by where its cursor is and how long it is.
    private struct SelectionKey: Equatable {
        var revision: Int
        var cursor: EditorBuffer.CursorStatus
    }

    var body: some View {
        let rows = model.rows(for: buffer)
        let selected = hasKeyboard ? model.selected(in: buffer)?.id : nil
        ScrollViewReader { proxy in
            ScrollView {
                // One grid, so that the values of all the sections line up.
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 6, verticalSpacing: 2) {
                    ForEach(["File", "Text", "Image", "PDF", "Video"], id: \.self) { section in
                        let rows = rows.filter { $0.section == section }
                        if !rows.isEmpty {
                            header(section, isFirst: section == "File")
                            ForEach(rows) { line($0, isSelected: $0.id == selected) }
                        }
                    }
                }
                .font(.system(size: EditorSettings.shared.sidebarFontSize))
                .padding(.horizontal, 12)
                .padding(.top, 4)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .editorScrollIndicators()
            .onChange(of: model.selectedID) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
        .task(id: FileKey(url: buffer.url, diskRevision: buffer.diskRevision, refreshCount: workspace.refreshCount)) {
            model.start(with: buffer)
            guard !buffer.isUntitled else { return }
            let url = buffer.url
            // Off the main actor: the file may be on a slow disk or a server.
            let read = await runDetached { FileInfo(url: url) }
            if !Task.isCancelled { model.info = read }
        }
        .task(id: buffer.textRevision) {
            model.start(with: buffer)
            if model.counts != nil { try? await Task.sleep(for: .milliseconds(200)) }
            guard !Task.isCancelled, let text = buffer.textController?.textView.string else { return }
            // Nothing changes it: it is only counted, off the main actor.
            nonisolated(unsafe) let copy = (text as NSString).copy() as! NSString
            if let counted = await runDetached({ InfoCounts(copy) }), !Task.isCancelled { model.counts = counted }
        }
        .task(id: SelectionKey(revision: buffer.textRevision, cursor: buffer.cursor)) {
            model.start(with: buffer)
            guard buffer.cursor.selectedLength > 0 else {
                model.selectionCounts = nil
                return
            }
            // Not for every step of a selection being dragged out.
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled, let textView = buffer.textController?.textView else { return }
            let text = textView.string as NSString
            let range = NSIntersectionRange(textView.selectedRange(), NSRange(location: 0, length: text.length))
            nonisolated(unsafe) let selected = text.substring(with: range) as NSString
            if let counted = await runDetached({ InfoCounts(selected) }), !Task.isCancelled { model.selectionCounts = counted }
        }
    }

    private func header(_ title: String, isFirst: Bool) -> some View {
        // Outside a row, so it takes the whole width of the grid.
        Text(title)
            .fontWeight(.semibold)
            .foregroundStyle(.secondary)
            .padding(.top, isFirst ? 0 : 12)
            .padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }

    private func line(_ row: FileInfoModel.Row, isSelected: Bool) -> some View {
        GridRow {
            Text(row.label)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
                .gridColumnAlignment(.trailing)
            Group {
                if row.tags.isEmpty {
                    Text(model.copiedID == row.id ? "Copied" : row.value)
                        .monospacedDigit()
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(row.tags, id: \.self) { FinderTag(name: $0) }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(
                isSelected ? AnyShapeStyle(.tint.opacity(0.3)) : AnyShapeStyle(.clear),
                in: .rect(cornerRadius: 5, style: .continuous)
            )
            .contextMenu {
                Button("Copy") { model.copy(row) }
                if row.label == "Path" {
                    Button("Show in Finder") { Finder.reveal(buffer.url) }
                }
            }
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .id(row.id)
        }
    }
}

/// A tag as Finder shows it: with its color, if it's one of those named after theirs.
private struct FinderTag: View {
    let name: String

    var body: some View {
        HStack(spacing: 5) {
            if let color {
                Circle().fill(color).frame(width: 8, height: 8)
            } else {
                Circle().strokeBorder(.secondary, lineWidth: 1).frame(width: 8, height: 8)
            }
            Text(name).lineLimit(1)
        }
    }

    private var color: Color? {
        let workspace = NSWorkspace.shared
        guard let index = workspace.fileLabels.firstIndex(of: name), index > 0,
              workspace.fileLabelColors.indices.contains(index) else { return nil }
        return Color(nsColor: workspace.fileLabelColors[index])
    }
}
