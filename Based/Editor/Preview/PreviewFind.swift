import AppKit
import SwiftUI
import WebKit

/// Find in a preview's page (#147), with WebKit's own search: it goes to one match at a time and selects it. Matches
/// aren't counted, which WebKit doesn't tell.
@Observable
final class PreviewFind {
    private(set) var isVisible = false
    var query = "" {
        didSet { if query != oldValue { queryDidChange() } }
    }
    private(set) var hasNoMatch = false
    /// Bumped to put the keyboard in the field.
    private(set) var focusRequest = 0
    /// Set by the bar: ⌘G is its own only while its field has the keyboard.
    @ObservationIgnored var isFieldFocused = false

    @ObservationIgnored weak var webView: WKWebView?
    @ObservationIgnored private var keyMonitor: Any?

    func show() {
        isVisible = true
        focusRequest += 1
        guard keyMonitor == nil else { return }
        // ⌘G / ⇧⌘G from the field: the field's own editor would open AppKit's find panel.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, isVisible, isFieldFocused, event.window === webView?.window,
                  event.charactersIgnoringModifiers?.lowercased() == "g" else { return event }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard flags == .command || flags == [.command, .shift] else { return event }
            step(backwards: flags.contains(.shift))
            return nil
        }
    }

    /// Closes the bar and gives the keyboard back to the page, where the match stays selected.
    func hide() {
        guard isVisible else { return }
        isVisible = false
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if let webView { webView.window?.makeFirstResponder(webView) }
    }

    func step(backwards: Bool) {
        guard let webView, !query.isEmpty else { return NSSound.beep() }
        let configuration = WKFindConfiguration()
        configuration.backwards = backwards
        configuration.wraps = true
        let query = query
        webView.find(query, configuration: configuration) { [weak self] result in
            guard let self, self.query == query else { return }
            hasNoMatch = !result.matchFound
        }
    }

    private func queryDidChange() {
        guard !query.isEmpty else {
            hasNoMatch = false
            return
        }
        // From where the match so far begins, so that typing on doesn't go past it.
        webView?.evaluateJavaScript("{ const s = window.getSelection(); if (s?.rangeCount) s.collapseToStart(); }", in: nil, in: .defaultClient) { [weak self] _ in
            self?.step(backwards: false)
        }
    }

    isolated deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }
}

/// The bar over the page's top right corner, in the look of the editor's `FindWidget`: Return and ⌃N next, ⇧Return and
/// ⌃P previous, Escape closes.
struct PreviewFindBar: View {
    @Bindable var find: PreviewFind
    @FocusState private var isFocused: Bool

    private var settings: EditorSettings { .shared }
    private var accent: Color { Color(nsColor: settings.accentColor) }

    var body: some View {
        HStack(spacing: 4) {
            TextField("Find", text: $find.query)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($isFocused)
                .onSubmit { find.step(backwards: false) }
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.contains(.shift) else { return .ignored }
                    find.step(backwards: true)
                    return .handled
                }
                .onLineMove(arrows: false) { find.step(backwards: $0 < 0) }
                .onExitCommand { find.hide() }
                .padding(.horizontal, 7)
                .frame(width: 220, height: 26)
                .background(Color.primary.opacity(0.07), in: .rect(cornerRadius: 4, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(isFocused ? accent : .primary.opacity(0.10), lineWidth: 1))
            if find.hasNoMatch {
                Text("No results").font(.system(size: 12)).foregroundStyle(.red).padding(.horizontal, 2)
            }
            button("arrow.up", help: "Previous Match (⇧⌘G)") { find.step(backwards: true) }
            button("arrow.down", help: "Next Match (⌘G)") { find.step(backwards: false) }
            button("xmark", help: "Close (Escape)") { find.hide() }
        }
        .padding(.vertical, 5)
        .padding(.leading, 9)
        .padding(.trailing, 6)
        .background(Color(nsColor: settings.syntaxTheme.surface?.window ?? .windowBackgroundColor), in: .rect(cornerRadius: 6, style: .continuous))
        .overlay(alignment: .leading) {
            UnevenRoundedRectangle(topLeadingRadius: 6, bottomLeadingRadius: 6, style: .continuous).fill(accent).frame(width: 3)
        }
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.28), radius: 8, y: 2)
        .onAppear(perform: takeFocus)
        .onChange(of: find.focusRequest) { takeFocus() }
        .onChange(of: isFocused) { _, focused in find.isFieldFocused = focused }
        .onDisappear { find.isFieldFocused = false }
    }

    /// The page lets go first and the field focuses on the next pass, as in the editor's.
    private func takeFocus() {
        find.webView?.window?.makeFirstResponder(nil)
        DispatchQueue.main.async { isFocused = true }
    }

    private func button(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 24, height: 26)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .hint(help)
    }
}

extension View {
    /// The find bar over a preview, while it's open.
    func previewFindBar(_ find: PreviewFind) -> some View {
        overlay(alignment: .topTrailing) {
            if find.isVisible {
                PreviewFindBar(find: find).padding(.top, 6).padding(.trailing, 18)
            }
        }
    }
}
