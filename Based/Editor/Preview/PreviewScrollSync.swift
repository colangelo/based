import AppKit

/// Keeps a file's editor and the preview beside it at the same place: scrolling
/// either one scrolls the other.
///
/// A place is a source line with a fraction for how far through it, from 0 at the top
/// of the text's margin to `end(lineCount:)` at the bottom of the margin under it. The
/// place that's compared is not the one at the top of the view but the one as far down
/// the view as it is down the text: at the top to begin with, in the middle halfway, at
/// the bottom in the end. The two sides are of different heights, and this way they
/// still start and end together, with no jump on the way. "Down the text" goes by
/// lines, not by height, which the editor only estimates for lines it hasn't shown.
final class PreviewScrollSync {
    /// The place at the very end of a text: a line's worth of margin under its last line.
    static func end(lineCount: Int) -> Int { lineCount + 2 }

    private enum Side {
        case editor, preview
    }

    private weak var editor: TextController?
    private weak var preview: DocumentPreview?

    /// The side being scrolled, which the other follows. What the follower reports in
    /// the moments after comes from following, and isn't sent back.
    private var leader = Side.editor
    private var leadsUntil = ContinuousClock.now
    private static let leadTime = Duration.milliseconds(150)

    /// The preview has been sent a place and hasn't got there yet; and the editor has
    /// moved on since, so there's another to send.
    private var isSending = false
    private var needsSending = false
    private var lastScrollY: CGFloat?
    /// The place both were last put at.
    private var sharedPosition: Double?
    /// The text at the top of the editor, which stays there as the two are resized.
    private var topPlace = 0.0
    private var isResizing = false
    private var isRestoringPlace = false
    private var resizing: Task<Void, Never>?
    private var settling: Task<Void, Never>?
    private var following: Task<Void, Never>?

    func connect(_ editor: TextController, to preview: DocumentPreview) {
        disconnect()
        self.editor = editor
        self.preview = preview
        preview.scrollSync = self
        let clipView = editor.scrollView.contentView
        clipView.postsFrameChangedNotifications = true
        preview.webView.postsFrameChangedNotifications = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(editorDidScroll), name: NSView.boundsDidChangeNotification, object: clipView)
        // The lines wrap elsewhere on both sides.
        center.addObserver(self, selector: #selector(sizeDidChange), name: NSView.frameDidChangeNotification, object: clipView)
        center.addObserver(self, selector: #selector(sizeDidChange), name: NSView.frameDidChangeNotification, object: preview.webView)
        topPlace = editor.topPlace
        previewDidChange()
    }

    func disconnect() {
        NotificationCenter.default.removeObserver(self)
        // Another pane may have taken the preview over.
        if preview?.scrollSync === self { preview?.scrollSync = nil }
        editor = nil
        preview = nil
        lastScrollY = nil
        sharedPosition = nil
        settling?.cancel()
        following?.cancel()
        following = nil
        resizing?.cancel()
        isResizing = false
        isSending = false
        needsSending = false
    }

    /// The preview has another text or was just loaded, and goes to where the editor is.
    func previewDidChange() {
        lead(.editor)
        sendEditorPosition()
    }

    /// The preview was scrolled, not by following the editor.
    func previewDidScroll(to position: Double) {
        guard lead(.preview) else { return }
        settling?.cancel()
        follow(to: position)
        // Again once the lines there have settled: far down a long text, laying them out
        // takes a while and moves them. The editor isn't scrolled by hand until then.
        following?.cancel()
        following = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled, let self else { return }
            follow(to: position)
            following = nil
        }
    }

    private func follow(to position: Double) {
        guard let editor else { return }
        // The page works it out from the blocks' `data-line`, which raw HTML in the document can set to anything:
        // a line number past what an `Int` holds would crash.
        let position = min(max(position, 0), Double(Self.end(lineCount: editor.lineCount)))
        editor.scroll(toSyncPosition: position)
        // Where the editor could go: inside a part folded away there, only to its edge. The preview stays where it is.
        sharedPosition = editor.syncPosition ?? position
        lead(.preview)
        lastScrollY = editor.scrollY
        topPlace = editor.topPlace
    }

    @objc private func editorDidScroll() {
        // Sideways, it's still at the same place.
        guard let editor, editor.scrollY != lastScrollY else { return }
        lastScrollY = editor.scrollY
        // Wrapping anew moves the view a little too, off the text it's to go back to.
        if !isResizing { topPlace = editor.topPlace }
        if lead(.editor) { sendEditorPosition() }
        // Again in a moment. A jump to text that hadn't been laid out lands by an
        // estimate, and the lines move once they have been, without the view scrolling.
        // And while the preview leads, this may be more than following it, which shows
        // once it no longer does: having followed, the two are at the same place.
        settling?.cancel()
        settling = Task { [weak self] in
            repeat {
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled, let self else { return }
                if !isResizing, let editor = self.editor { topPlace = editor.topPlace }
                // At the same place there's nothing to send, and no lead to take from a
                // preview that's about to be scrolled on.
                guard let position = self.editor?.syncPosition, abs(position - (sharedPosition ?? -1)) > 0.2 else { return }
                guard lead(.editor) else { continue }
                sendEditorPosition()
                return
            } while true
        }
    }

    @objc private func sizeDidChange() {
        isResizing = true
        if !isRestoringPlace {
            isRestoringPlace = true
            // Once the text has been laid out again for the new width.
            DispatchQueue.main.async { [weak self] in
                self?.isRestoringPlace = false
                self?.restorePlace()
            }
        }
        // And again when the resizing is over and the lines have settled.
        resizing?.cancel()
        resizing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled, let self else { return }
            restorePlace()
            isResizing = false
        }
    }

    private func restorePlace() {
        editor?.scroll(toTopPlace: topPlace)
        previewDidChange()
    }

    /// Whether `side` may lead: the other one isn't being scrolled.
    @discardableResult
    private func lead(_ side: Side) -> Bool {
        let now = ContinuousClock.now
        guard side == leader || now >= leadsUntil && following == nil else { return false }
        leader = side
        leadsUntil = now + Self.leadTime
        return true
    }

    /// One at a time, as the page may take longer to scroll than the editor does.
    private func sendEditorPosition() {
        guard let editor, let preview else { return }
        guard !isSending else {
            needsSending = true
            return
        }
        // Nothing to go by when all of the text fits.
        guard let position = editor.syncPosition else { return }
        isSending = true
        sharedPosition = position
        preview.scroll(toSyncPosition: position, lineCount: editor.lineCount) { [weak self, weak preview] in
            guard let self, self.preview === preview else { return }
            isSending = false
            guard needsSending else { return }
            needsSending = false
            sendEditorPosition()
        }
    }
}
