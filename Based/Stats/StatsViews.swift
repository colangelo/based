import SwiftUI

// The status bubble's hover look and the statistics panel, as views that take plain data: the app's models are
// read in `StatsHooks.swift`, so these compile and render on their own.

// MARK: - Hover

/// The status bubble under the pointer: its text rises from secondary to full contrast and a soft halo of
/// `color` blooms behind it, like macOS glass lighting up. Text and halo animate together. The halo is a
/// background: it takes no clicks and the bubble keeps its size and place.
struct StatusBubbleHover: ViewModifier {
    let color: Color
    /// Forces the hovered state, for rendering it without a pointer.
    var forced: Bool?

    @State private var isHovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var hovered: Bool { forced ?? isHovering }

    /// In a little slower than out; Reduce Motion gets a plain short fade.
    private var animation: Animation {
        if reduceMotion { return .easeInOut(duration: 0.15) }
        return hovered ? .smooth(duration: 0.38) : .smooth(duration: 0.26)
    }

    func body(content: Content) -> some View {
        content
            // Full contrast always, dimmed by opacity: a switch between .secondary and .primary doesn't
            // animate, so the text jumped to bright while the halo was still fading in (ac, 2026-11-24).
            // 0.6 is about what .secondary is to .primary. Only the text and icons dim: the surface keeps the
            // window's color at the strength chosen (Based #74).
            .statusBarSurface(contentOpacity: hovered ? 1 : 0.6)
            .background {
                // Opacity and blur radius animate together, so the glow grows as it appears. Reduce Motion
                // keeps the radius still and fades only. Cut out where the bubble is: through Liquid Glass it
                // would fill the bubble with the color (ac's MacBook, glass on), where a solid bubble hides it.
                Capsule()
                    .fill(color)
                    .padding(-2)
                    .blur(radius: reduceMotion || hovered ? 9 : 3)
                    .opacity(hovered ? 0.75 : 0)
                    .mask {
                        ZStack {
                            Rectangle().padding(-24)
                            Capsule().padding(2).blendMode(.destinationOut)
                        }
                        .compositingGroup()
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .animation(animation, value: hovered)
            .onHover { isHovering = $0 }
    }
}

// MARK: - Panel

/// Where the project table stands.
enum ProjectStatsState: Equatable {
    case counting
    case done(ProjectStats)
}

/// The ⓘ panel: this file's numbers and, in a project window, the project's table.
struct StatsPanelView: View {
    let fileName: String
    let file: FileStats
    /// The words and characters of the selection, while there is one.
    let selection: TextCounts?
    /// `nil` in a reader window: the file's numbers only.
    let project: ProjectStatsState?
    var onRefresh: () -> Void = {}
    var onClose: () -> Void = {}

    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(fileName)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(file.language)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            fileSection

            if let project {
                Divider()
                projectSection(project)
            }
        }
        .padding(16)
        .frame(width: 440)
        // Its own height, never the popover's room.
        .fixedSize(horizontal: false, vertical: true)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onExitCommand(perform: onClose)
        .onKeyPress(characters: ["r"], phases: .down) { press in
            guard project != nil, press.modifiers.isEmpty else { return .ignored }
            onRefresh()
            return .handled
        }
    }

    private var fileSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("File").font(.caption).foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 4) {
                GridRow {
                    stat("Lines", file.lines.lines)
                    stat("Words", file.text.words)
                }
                GridRow {
                    stat("Code", file.lines.code)
                    stat("Characters", file.text.characters)
                }
                GridRow {
                    stat("Comments", file.lines.comments)
                    stat("Bytes", file.text.bytes)
                }
                GridRow {
                    stat("Blanks", file.lines.blanks)
                    Color.clear.frame(height: 0)
                }
            }
            if let selection {
                HStack {
                    Text("Selection")
                    Spacer(minLength: 8)
                    Text("\(selection.words.formatted()) words · \(selection.characters.formatted()) characters")
                        .monospacedDigit()
                }
                .font(.callout)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.accentColor.opacity(0.12), in: .rect(cornerRadius: 6))
            }
        }
    }

    private func stat(_ label: String, _ value: Int) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value.formatted()).monospacedDigit()
        }
        .font(.callout)
        .lineLimit(1)
        .frame(maxWidth: .infinity)
    }

    private func projectSection(_ state: ProjectStatsState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Project").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if case .counting = state {
                    ProgressView().controlSize(.small)
                    Text("Counting…").font(.caption).foregroundStyle(.secondary)
                }
                Button {
                    onRefresh()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .help("Count the project again (R)")
                .accessibilityLabel("Refresh")
            }
            switch state {
            case .counting:
                Color.clear.frame(height: 24)
            case .done(let stats):
                table(stats)
            }
        }
    }

    /// Languages shown without scrolling; at about 18 pt a row, 14 fill the scroll view's 260 pt.
    private static let rowsShownWhole = 14

    private static let columns: [(String, CGFloat)] = [("Files", 44), ("Lines", 60), ("Code", 60), ("Comments", 68), ("Blanks", 56)]

    private func table(_ stats: ProjectStats) -> some View {
        VStack(spacing: 0) {
            row("Language", ["Files", "Lines", "Code", "Comments", "Blanks"], header: true)
            Divider().padding(.vertical, 3)
            // As tall as the rows, so the panel ends just below the total (ac, 2026-11-24: it stretched to the
            // popover's room); a scroll view only for a project with very many languages.
            if stats.languages.count > Self.rowsShownWhole {
                ScrollView { rows(stats) }.frame(height: 260)
            } else {
                rows(stats)
            }
            Divider().padding(.vertical, 3)
            row("Total", values(stats.total), bold: true)
            if stats.skippedFiles > 0 {
                Text("\(stats.skippedFiles.formatted()) files skipped (binary, unreadable or over 1 MB)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
            }
        }
    }

    private func rows(_ stats: ProjectStats) -> some View {
        VStack(spacing: 3) {
            ForEach(stats.languages) { language in
                row(language.language, values(language))
            }
        }
    }

    private func values(_ row: LanguageStats) -> [String] {
        [row.files, row.counts.lines, row.counts.code, row.counts.comments, row.counts.blanks].map { $0.formatted() }
    }

    private func row(_ title: String, _ cells: [String], header: Bool = false, bold: Bool = false) -> some View {
        HStack(spacing: 0) {
            Text(title)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(Array(zip(Self.columns, cells).enumerated()), id: \.offset) { _, pair in
                Text(pair.1)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: pair.0.1, alignment: .trailing)
            }
        }
        .font(header ? .caption : .callout)
        .fontWeight(bold ? .semibold : .regular)
        .foregroundStyle(header ? .secondary : .primary)
    }
}
