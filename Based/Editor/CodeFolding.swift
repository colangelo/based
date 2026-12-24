import AppKit

/// The folds of one text, shared by every editor on it: they show the same content,
/// and it's the content that leaves the folded lines out.
///
/// Nothing is taken out of the text. TextKit 2 asks the content storage's delegate
/// about each paragraph it's about to lay out, and the folded ones are turned down:
/// they take no space, and the cursor passes over them. Find, copying and saving still
/// have all of the text.
final class CodeFolding: NSObject, NSTextContentStorageDelegate {
    /// What can be folded, in order; empty while folding is turned off.
    private(set) var regions: [FoldingRegion] = []
    /// What is folded, in order. One can be inside another: it's still folded when
    /// the outer one is opened.
    private(set) var folded: [FoldingRegion] = []
    /// The folded text: the outermost folds only, in order and apart from each other.
    private(set) var hidden: [NSRange] = []

    /// The folds changed, or what can be folded did.
    var didChange: (() -> Void)?
    /// How the text's blocks are found; `nil` when it has none to fold.
    var style: FoldingStyle?
    var isEnabled = EditorSettings.shared.showsFoldingRibbon

    private let contentStorage: NSTextContentStorage

    /// Above this many UTF-16 units there's no folding, as there's no highlighting.
    private static let maxLength = 2_000_000
    /// Up to this size the regions are found right away.
    private static let synchronousLength = 100_000

    init(contentStorage: NSTextContentStorage) {
        self.contentStorage = contentStorage
        super.init()
        contentStorage.delegate = self
        if let storage = contentStorage.textStorage {
            // Before the content storage hears of the edit and asks about the paragraphs
            // it changed, at their new places.
            NotificationCenter.default.addObserver(
                self, selector: #selector(storageWillProcessEditing),
                name: NSTextStorage.willProcessEditingNotification, object: storage
            )
        }
    }

    deinit {
        analysis?.cancel()
    }

    func textContentManager(
        _ textContentManager: NSTextContentManager,
        shouldEnumerate textElement: NSTextElement,
        options: NSTextContentManager.EnumerationOptions = []
    ) -> Bool {
        guard !hidden.isEmpty, let range = textElement.elementRange else { return true }
        let offset = textContentManager.offset(from: textContentManager.documentRange.location, to: range.location)
        guard let fold = fold(atOrBefore: offset) else { return true }
        return offset >= NSMaxRange(fold)
    }

    /// The last hidden range that starts at or before `offset`.
    private func fold(atOrBefore offset: Int) -> NSRange? {
        var low = 0
        var high = hidden.count
        while low < high {
            let mid = (low + high) / 2
            if hidden[mid].location <= offset { low = mid + 1 } else { high = mid }
        }
        return low > 0 ? hidden[low - 1] : nil
    }

    private var length: Int { contentStorage.textStorage?.length ?? 0 }

    // MARK: Finding regions

    private var analysis: Task<Void, Never>?

    /// Finds what can be folded in `text`, a copy of the text as it is now.
    func analyze(_ text: NSString, tokens: [SyntaxToken]) {
        analysis?.cancel()
        guard isEnabled, let style, text.length <= Self.maxLength else { return setRegions([]) }
        let tabWidth = EditorSettings.shared.tabWidth
        if text.length <= Self.synchronousLength {
            setRegions(FoldingRegions.find(in: text, tokens: tokens, style: style, tabWidth: tabWidth))
            return
        }
        analysis = Task { [weak self] in
            let regions = await Task.detached(priority: .userInitiated) {
                FoldingRegions.find(in: text, tokens: tokens, style: style, tabWidth: tabWidth)
            }.value
            // An edit since then cancels this; the regions would be of the text before it.
            guard !Task.isCancelled else { return }
            self?.setRegions(regions)
        }
    }

    /// Finds the regions of a text that nothing highlights, once typing pauses.
    func analyzePlainText(after delay: Duration = .zero) {
        analysis?.cancel()
        analysis = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self, let storage = self.contentStorage.textStorage,
                  storage.length <= Self.maxLength else { return }
            self.analyze((storage.string as NSString).copy() as! NSString, tokens: [])
        }
    }

    private func setRegions(_ new: [FoldingRegion]) {
        let changed = regions != new
        regions = new
        if !folded.isEmpty {
            // A fold is known by where its hidden lines start. One whose block is gone
            // opens; one whose block now ends elsewhere follows it.
            let byStart = Dictionary(new.map { ($0.hidden.location, $0) }, uniquingKeysWith: { first, _ in first })
            setFolded(folded.compactMap { byStart[$0.hidden.location] })
        }
        if changed { didChange?() }
    }

    // MARK: Folding

    func isFolded(_ region: FoldingRegion) -> Bool {
        folded.contains { $0.hidden.location == region.hidden.location }
    }

    func isHidden(_ offset: Int) -> Bool {
        guard let fold = fold(atOrBefore: offset) else { return false }
        return Self.hides(fold, offset, length: length)
    }

    /// The end of a text that's folded to its end has no line to be on either.
    private static func hides(_ fold: NSRange, _ offset: Int, length: Int) -> Bool {
        NSLocationInRange(offset, fold) || (offset == length && NSMaxRange(fold) == length)
    }

    /// `offset`, or the start of the line it's folded under.
    func visibleOffset(for offset: Int) -> Int {
        guard isHidden(offset), let start = fold(atOrBefore: offset)?.location else { return offset }
        return folded.first { $0.hidden.location == start }?.header ?? offset
    }

    func toggle(_ region: FoldingRegion) {
        if isFolded(region) {
            setFolded(folded.filter { $0.hidden.location != region.hidden.location })
        } else {
            setFolded((folded + [region]).sorted { $0.header < $1.header })
        }
    }

    func unfoldAll() {
        setFolded([])
    }

    /// Folds every region; the ones inside another stay folded when it opens.
    func foldAll() {
        setFolded(regions)
    }

    /// Opens `regions`, and leaves the other folds as they are.
    func unfold(_ regions: [FoldingRegion]) {
        let starts = Set(regions.map(\.hidden.location))
        setFolded(folded.filter { !starts.contains($0.hidden.location) })
    }

    /// Opens the folds that `selection`, a cursor or some selected text, has an end in.
    /// Text selected from one side of a fold to the other leaves it closed.
    func reveal(_ selection: NSRange) {
        guard !hidden.isEmpty else { return }
        let length = length
        let end = NSMaxRange(selection)
        setFolded(folded.filter { region in
            let fold = region.hidden
            if selection.length == 0 { return !Self.hides(fold, end, length: length) }
            let startsInside = NSLocationInRange(selection.location, fold)
                && (selection.location > fold.location || end < NSMaxRange(fold))
            return !startsInside && !(end > fold.location && end < NSMaxRange(fold))
        })
    }

    private func setFolded(_ new: [FoldingRegion]) {
        guard new != folded else { return }
        let old = hidden
        folded = new
        hidden = Self.outermost(new)
        for range in old where !hidden.contains(range) { needsLayout(range) }
        for range in hidden where !old.contains(range) { needsLayout(range) }
        layOut()
    }

    private static func outermost(_ regions: [FoldingRegion]) -> [NSRange] {
        var result: [NSRange] = []
        for region in regions where region.hidden.length > 0 {
            if let last = result.last, region.hidden.location < NSMaxRange(last) { continue }
            result.append(region.hidden)
        }
        return result
    }

    // MARK: Layout

    /// Text that was hidden or shown and hasn't been laid out again since.
    private var staleLayout: NSRange?

    private func needsLayout(_ range: NSRange) {
        staleLayout = staleLayout.map { NSUnionRange($0, range) } ?? range
    }

    /// Lays out what was hidden or shown. Not in the middle of an edit, when the text
    /// and its paragraphs don't agree: after it then.
    func layOut() {
        guard let stale = staleLayout else { return }
        guard contentStorage.textStorage?.editedMask.isEmpty != false, !contentStorage.hasEditingTransaction else {
            DispatchQueue.main.async { [weak self] in self?.layOut() }
            return
        }
        staleLayout = nil
        let start = contentStorage.documentRange.location
        let location = min(stale.location, length)
        if let from = contentStorage.location(start, offsetBy: location),
           let to = contentStorage.location(from, offsetBy: min(stale.length, length - location)),
           let range = NSTextRange(location: from, end: to) {
            // Only there: the lines above would go back to estimated heights, and the
            // text on screen would move.
            for layoutManager in contentStorage.textLayoutManagers { layoutManager.invalidateLayout(for: range) }
        }
        didChange?()
    }

    // MARK: Edits

    /// Keeps the regions on their text until they're found again, and opens a fold
    /// whose hidden lines, or the line ending before them, the edit is in.
    @objc private func storageWillProcessEditing(_ notification: Notification) {
        guard let storage = notification.object as? NSTextStorage,
              storage.editedMask.contains(.editedCharacters) else { return }
        analysis?.cancel()
        let delta = storage.changeInLength
        let edited = NSRange(location: storage.editedRange.location, length: storage.editedRange.length - delta)
        regions = regions.map { $0.moved(byReplacing: edited, delta: delta) }

        if let stale = staleLayout {
            let end = max(NSMaxRange(stale), NSMaxRange(edited)) + delta
            let location = min(stale.location, edited.location)
            staleLayout = NSRange(location: location, length: max(0, end - location))
        }
        guard !folded.isEmpty else { return }
        var kept: [FoldingRegion] = []
        for region in folded {
            let fold = region.hidden
            if edited.location < NSMaxRange(fold), NSMaxRange(edited) >= fold.location {
                let location = min(fold.location, edited.location)
                needsLayout(NSRange(location: location, length: max(0, max(NSMaxRange(fold), NSMaxRange(edited)) + delta - location)))
            } else {
                kept.append(region.moved(byReplacing: edited, delta: delta))
            }
        }
        folded = kept
        hidden = Self.outermost(kept)
        if staleLayout != nil {
            DispatchQueue.main.async { [weak self] in self?.layOut() }
        }
    }
}
