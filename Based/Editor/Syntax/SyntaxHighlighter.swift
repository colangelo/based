import AppKit

/// Colors an NSTextView's text using a `SyntaxTokenizer`.
///
/// Only the foreground color attribute is touched, directly on the text storage,
/// so highlighting never marks the document dirty or adds undo steps. After an edit,
/// the whole document is re-tokenized off the main thread once typing pauses briefly,
/// and the text whose color that changes is recolored; meanwhile newly typed text
/// inherits the color of the text around it.
final class SyntaxHighlighter {
    private weak var textView: NSTextView?
    private let tokenizer: any SyntaxTokenizer
    private var pending: Task<Void, Never>?
    private var generation = 0
    /// Whether text is being composed in some view of the text; the highlighter's
    /// own view, when this isn't given.
    var isComposing: (() -> Bool)?

    /// Runs the coloring it's given, which changes the text from an offset on: its paragraphs lose their layout.
    var willColor: ((_ from: Int, _ coloring: () -> Void) -> Void)?

    /// Gets the tokens of each pass, and the copy of the text they were found in.
    var didTokenize: ((NSString, [SyntaxToken]) -> Void)?

    /// Above this many UTF-16 units, highlighting is skipped entirely.
    private static let maxLength = 2_000_000
    /// Up to this size the first pass runs synchronously, so files open already colored.
    private static let synchronousLength = 100_000
    private static let editDelay: Duration = .milliseconds(120)

    init(textView: NSTextView, language: SyntaxLanguage) {
        self.textView = textView
        self.tokenizer = language.tokenizer
    }

    deinit {
        pending?.cancel()
    }

    /// Highlights the current text immediately (used when a file is opened).
    func highlightNow() {
        guard let storage = textView?.textStorage, storage.length <= Self.maxLength else { return }
        if storage.length <= Self.synchronousLength {
            generation += 1
            let text = snapshot(of: storage)
            let tokens = tokenizer.tokenize(text)
            apply(tokens)
            didTokenize?(text, tokens)
        } else {
            schedule(after: .zero)
        }
    }

    func textDidChange() {
        schedule(after: Self.editDelay)
    }

    private func schedule(after delay: Duration) {
        generation += 1
        let expected = generation
        let tokenizer = tokenizer
        pending?.cancel()
        pending = Task { [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled, let self, let storage = self.textView?.textStorage,
                  storage.length <= Self.maxLength else { return }

            // Safe to read from another thread: the copy never changes.
            nonisolated(unsafe) let text = self.snapshot(of: storage)
            // Cancelled by the next edit: on a large file the passes of a burst of typing would run side by side.
            let tokens = await runDetached { tokenizer.tokenize(text) }

            guard !Task.isCancelled, expected == self.generation else { return }
            self.apply(tokens)
            self.didTokenize?(text, tokens)
        }
    }

    /// An immutable copy; the storage's own string is mutable and owned by the main thread.
    private func snapshot(of storage: NSTextStorage) -> NSString {
        (storage.string as NSString).copy() as! NSString
    }

    private func apply(_ tokens: [SyntaxToken]) {
        guard let textView, let storage = textView.textStorage else { return }
        // Recoloring under in-progress IME composition would disturb the marked text.
        if isComposing?() ?? textView.hasMarkedText() {
            schedule(after: Self.editDelay)
            return
        }

        let theme = EditorSettings.shared.syntaxTheme
        // Only what changed color: setting the rest again would cost the editor its
        // layout (see `SyntaxColoring`).
        let changes = SyntaxColoring.changes(
            in: storage,
            tokens: tokens.map { SyntaxColoring.Run(range: $0.range, color: theme.color(for: $0.kind)) },
            plain: theme.plainColor
        )
        guard !changes.isEmpty else { return }
        let coloring = {
            storage.beginEditing()
            for change in changes {
                storage.addAttribute(.foregroundColor, value: change.color, range: change.range)
            }
            storage.endEditing()
        }
        if let willColor { willColor(changes[0].range.location, coloring) } else { coloring() }
    }
}
