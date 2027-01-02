import AVFoundation
import AppKit
import CryptoKit
import Foundation
import ImageIO
import Observation
import PDFKit
import UniformTypeIdentifiers

/// One open file. Text files own a live `TextController` so each tab keeps
/// its own undo history, selection and scroll position; a file open in several
/// panes has an editor for each, on the same text.
@Observable
final class EditorBuffer: Identifiable {
    enum Content {
        case text(TextController)
        case image(ImageFile)
        case pdf(PDFFile)
        case video(VideoFile)
        case binary
        case tooLarge(Int64)
        case unreadable(String)
        /// A symbolic link whose target doesn't exist; the absolute path it points at.
        case brokenLink(target: String)
    }

    private(set) var url: URL
    let content: Content
    /// A new file (⌘N) that hasn't been saved anywhere yet; `url` is a placeholder.
    let isUntitled: Bool
    private(set) var encoding: String.Encoding
    /// The UTF-8 file starts with a byte order mark. Decoding drops it from the text, so saving puts it back.
    private(set) var hasByteOrderMark = false

    /// The text differs from the file as Based last read or wrote it. Undoing back to
    /// that text clears it again.
    private(set) var isDirty = false {
        didSet {
            if isDirty, !oldValue { onEdit?() }
            if !isDirty, oldValue { onKeptTextChange?() }
        }
    }
    /// Called when a file without unsaved edits gets some.
    @ObservationIgnored var onEdit: (() -> Void)?
    /// Called on every edit, when the edits are saved or undone, and when the file is deleted or comes back: what hot
    /// exit keeps of the tab may have changed (#97).
    @ObservationIgnored var onKeptTextChange: (() -> Void)?
    /// The text as Based last read or wrote it, to compare edits against.
    @ObservationIgnored private var savedText: NSString = ""
    /// The file was deleted or moved away after it was opened. The tab keeps its
    /// text; saving writes the file again.
    private(set) var isMissingOnDisk = false {
        didSet { if isMissingOnDisk != oldValue { onKeptTextChange?() } }
    }
    /// Another app (a `git switch`, a formatter) changed the file while the tab had
    /// unsaved edits, so the edits are now on top of a version the file no longer
    /// has. Cleared by saving, reverting, keeping the edits, or the file going back
    /// to what it was. Set too by undoing a reload from disk when the file is no
    /// longer the version the text from before the reload was based on (#93).
    private(set) var isChangedOnDisk = false
    /// The file on disk as Based last read or wrote it, to tell when another app
    /// changes it.
    @ObservationIgnored private var diskSnapshot: DiskSnapshot? {
        didSet { diskRevision &+= 1 }
    }
    /// Goes up whenever the file on disk is read or written again, for what is
    /// worked out from the file there (who last changed each line) and has to be
    /// worked out again.
    private(set) var diskRevision = 0

    /// Where the cursor is, for the status bar.
    struct CursorStatus: Equatable {
        var line = 1
        var column = 1
        var selectedLength = 0
    }

    var cursor = CursorStatus()
    var indentation = EditorTextView.Indentation(usesTabs: false, width: 4)

    /// Markdown, CSV and HTML files can switch between their source and a rendered preview;
    /// `nil` for every other kind of file.
    private(set) var previewFormat: PreviewFormat?
    private(set) var viewMode = PreviewMode.source
    /// The preview is in view, alone or with the text.
    var isShowingPreview: Bool { viewMode != .source }
    /// No pane has shown the file yet; when one does, it's in the view last chosen
    /// for its format in the window.
    @ObservationIgnored var awaitsPreferredView = false
    /// Created the first time the preview is shown, then kept with the tab.
    @ObservationIgnored private(set) var preview: DocumentPreview?
    /// The file's changes since the last commit are shown in place of the editor
    /// (or of whatever else the tab holds: a deleted file has only its changes).
    private(set) var isShowingChanges = false
    /// While the changes shown are one commit's, from the history, not those
    /// since the last commit.
    private(set) var shownCommit: GitCommit?
    /// Which of the file's changes are shown: all of them, or only the staged
    /// or the unstaged ones.
    private(set) var shownComparison = GitDiff.Request.Comparison.all
    /// Makes the index hold this content for the file at this path in the
    /// project. With `true`, the content has the tab's unsaved edits in it, so
    /// the file is saved first.
    @ObservationIgnored var setIndexContent: ((String, Data, Bool) -> Void)?
    /// Created the first time the changes are shown, then kept with the tab.
    @ObservationIgnored private(set) var changesPreview: GitDiffPreview?
    /// Opens a project file a preview link points to.
    @ObservationIgnored var openFile: ((URL) -> Void)?
    /// Follows a `[[wikilink]]` clicked in the preview.
    @ObservationIgnored var openWikiLink: ((WikiLink) -> Void)?
    /// A link in the preview is about to be followed, from this place in its page (#147).
    @ObservationIgnored var leavePage: ((Double) -> Void)?
    /// It led to another place in the same page.
    @ObservationIgnored var jumpInPage: (() -> Void)?
    /// Back, forward or edit, from the preview.
    @ObservationIgnored var readingKey: ((ReadingKey) -> Void)?
    /// The project folder, which an HTML preview may load files from.
    @ObservationIgnored var projectURL: URL?
    /// What the preview may do beyond showing the document: run an HTML page's
    /// scripts, and load from the web. Scripts are off for every HTML file until allowed from the preview's shield
    /// menu, as git, curl and other tools mark no file as downloaded; the web is on for a project's
    /// files, so Markdown shows its images, and off for one downloaded (quarantined) or opened from outside Based.
    private(set) var runsScripts = true
    private(set) var loadsRemoteContent = true
    /// Set for a file opened from outside: its preview may load files only from its
    /// own folder, not the rest of the project.
    @ObservationIgnored private var confinesToOwnFolder = false
    /// Its preview runs under the limits of a file from outside, so a file a link in it opens does too.
    var isRestricted: Bool { confinesToOwnFolder }

    var id: URL { url }
    /// What its tab is titled: the file's own name, or for one opened from outside by a symlink, the link's, as
    /// Finder shows it (#101). The name also picks the language and the preview, as it did when such a file was
    /// opened through the link: a `README.md` that links to a page is shown as Markdown, not run as HTML.
    private(set) var name: String
    /// `url` under `name`, for what is told from the name.
    private var namedURL: URL { url.deletingLastPathComponent().appending(path: name) }

    /// The file's editor: the one in the pane last used, when several panes show it.
    var textController: TextController? {
        currentPane.flatMap { editor(in: $0) } ?? firstEditor
    }

    // MARK: Editors

    /// The editor the file was opened with.
    private var firstEditor: TextController? {
        if case .text(let controller) = content { controller } else { nil }
    }

    /// Whether the file can be open in several panes at once: text, which each
    /// pane gets its own editor on. An image, a PDF or a video has one view.
    var allowsSeveralPanes: Bool { firstEditor != nil }

    /// Each pane's editor on the text. Made as panes ask, which the views do.
    @ObservationIgnored private var editors: [PaneLayout.PaneID: TextController] = [:]
    /// Editors no pane shows any more. They're kept for the next pane that needs
    /// one, as the edits made in them are in the undo history.
    @ObservationIgnored private var spareEditors: [TextController] = []
    /// The pane last used with this file, whose editor commands and the status
    /// bar go by.
    @ObservationIgnored private var currentPane: PaneLayout.PaneID?
    /// The pane that shows the preview or the changes, which a file has one view
    /// of. Other panes with the file show its text.
    private(set) var auxiliaryPane: PaneLayout.PaneID?

    /// The editor a pane shows the text in. The first pane to ask gets the one the
    /// file was opened with; another gets its own, starting where the file's
    /// current editor is.
    func editor(in pane: PaneLayout.PaneID) -> TextController? {
        guard let firstEditor else { return nil }
        if let editor = editors[pane] { return editor }
        let model = currentPane.flatMap { editors[$0] } ?? editors.values.first
        let editor: TextController
        if !editors.values.contains(where: { $0 === firstEditor }) {
            editor = firstEditor
        } else if let spare = spareEditors.popLast() {
            editor = spare
        } else {
            editor = TextController(sharing: firstEditor)
        }
        // With no other pane showing the file, the editor is where it was left.
        if let model { editor.adoptPosition(of: model) }
        editors[pane] = editor
        return editor
    }

    /// The pane in use shows this file: its editor is the file's from here on.
    func setCurrentPane(_ pane: PaneLayout.PaneID) {
        guard currentPane != pane else { return }
        // Made before the pane is the current one, so it starts where the editor
        // that was current is.
        _ = editor(in: pane)
        currentPane = pane
        textController?.updateStatus()
    }

    /// The preview or the changes are being shown in this pane.
    func setAuxiliaryPane(_ pane: PaneLayout.PaneID) {
        auxiliaryPane = pane
    }

    /// The file's tab went from one pane to another, and what it showed goes along.
    func movePane(from source: PaneLayout.PaneID, to target: PaneLayout.PaneID) {
        if editors[target] == nil, let editor = editors.removeValue(forKey: source) {
            editors[target] = editor
        }
        if currentPane == source { currentPane = target }
        moveAuxiliaryPane(from: source, to: target)
    }

    /// The tab that showed the preview or the changes joined a pane that has the
    /// file open too: that pane shows them now.
    func moveAuxiliaryPane(from source: PaneLayout.PaneID, to target: PaneLayout.PaneID) {
        if auxiliaryPane == source { auxiliaryPane = target }
    }

    /// Lets go of the editors of panes that no longer have a tab for the file.
    func keepEditors(in panes: [PaneLayout.PaneID]) {
        for (pane, editor) in editors where !panes.contains(pane) {
            editors[pane] = nil
            if editor !== firstEditor { spareEditors.append(editor) }
        }
        if let pane = currentPane, !panes.contains(pane) {
            currentPane = panes.first
            textController?.updateStatus()
        }
        if let pane = auxiliaryPane, !panes.contains(pane) {
            auxiliaryPane = nil
            // The pane that showed the preview or the changes closed its tab. They
            // close with it, rather than turn up in a pane that was showing the text.
            if !panes.isEmpty {
                hideChanges()
                if isShowingPreview { viewMode = .source }
            }
        }
        // With every tab closed there's nothing left to refresh.
        if panes.isEmpty { previewRefresh?.cancel() }
    }

    /// The text was edited, in whichever editor.
    func textDidChange() {
        schedulePreviewRefresh()
        onKeptTextChange?()
    }

    @ObservationIgnored private var previewRefresh: Task<Void, Never>?

    /// Brings the preview up to date with the text, once typing pauses: it can be
    /// in view beside the editor, in another pane.
    private func schedulePreviewRefresh() {
        guard isShowingPreview, preview != nil else { return }
        previewRefresh?.cancel()
        // Sooner right beside the text, where the preview is watched while typing.
        let delay = viewMode == .sideBySide ? 150 : 400
        previewRefresh = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(delay))
            guard !Task.isCancelled else { return }
            self?.refreshPreview()
        }
    }

    /// Shows the text as it is now in the preview, at the same place.
    private func refreshPreview() {
        guard isShowingPreview, let preview, let controller = textController else { return }
        if viewMode == .sideBySide {
            preview.update(controller.textView.string)
        } else {
            preview.topVisibleLine { line in
                preview.show(controller.textView.string, line: line)
            }
        }
    }

    /// A decoded image shown read-only in the editor card.
    struct ImageFile {
        let image: NSImage
        let pixelSize: CGSize
        let byteCount: Int64
        /// e.g. "PNG", "JPEG", "WebP".
        let format: String
        /// For a GIF or other image with several frames to play; `image` is its first.
        let animation: ImageAnimation?
    }

    /// Plays an animated image's frames while its tab is shown. ImageIO decodes them
    /// as they come up, so a long GIF isn't held in memory whole.
    @Observable
    final class ImageAnimation {
        let frameCount: Int
        /// The frame to show now; `nil` until the first has been decoded.
        private(set) var frame: CGImage?
        @ObservationIgnored private let url: URL
        /// Stands for one run of the animation: ImageIO's only way to end a run is
        /// from inside its frame callback, which stops once this has changed.
        @ObservationIgnored private var run: Run?

        private final class Run {}

        init(url: URL, frameCount: Int) {
            self.url = url
            self.frameCount = frameCount
        }

        /// Plays from the first frame, with the file's own timing and loop count.
        func start() {
            guard run == nil else { return }
            let run = Run()
            self.run = run
            // Calls back on the main queue for each frame.
            CGAnimateImageAtURLWithBlock(url as CFURL, nil) { [weak self] _, frame, stop in
                guard let self, self.run === run else {
                    stop.pointee = true
                    return
                }
                self.frame = frame
            }
        }

        func stop() {
            run = nil
        }
    }

    /// A PDF shown read-only in the editor card. The tab owns the view, so it keeps
    /// its place and zoom while other tabs are shown.
    @Observable
    final class PDFFile {
        let view: PDFView
        let byteCount: Int64
        /// A password-protected PDF has no pages to show until it's unlocked.
        private(set) var isLocked: Bool
        private(set) var pageCount: Int
        private let document: PDFDocument
        /// The view holds its delegate weakly.
        private let links = PDFLinks()

        init(document: PDFDocument, byteCount: Int64) {
            self.document = document
            self.byteCount = byteCount
            isLocked = document.isLocked
            pageCount = document.pageCount
            view = PDFView()
            view.delegate = links
            view.displayMode = .singlePageContinuous
            // Fits the page width to the card until the reader zooms.
            view.autoScales = true
            // The pages lie on the card's glass, like images do.
            view.backgroundColor = .clear
            // The view gets a locked document only once it's unlocked, so what a
            // protected PDF shows is Based's own prompt and never an empty card.
            if !document.isLocked { view.document = document }
        }

        /// Returns whether the password was right; the pages show once it is.
        func unlock(with password: String) -> Bool {
            guard document.unlock(withPassword: password) else { return false }
            view.document = document
            pageCount = document.pageCount
            isLocked = false
            return true
        }
    }

    /// A video played in the editor card. The tab owns the player, so it keeps its
    /// place in the video while other tabs are shown.
    @Observable
    final class VideoFile {
        enum State {
            case loading
            case ready
            /// A format AVFoundation has no decoder for (Matroska, WebM, …), or a damaged file.
            case unplayable
        }

        @ObservationIgnored let player = AVPlayer()
        let byteCount: Int64
        private(set) var state = State.loading
        /// As shown, after the track's rotation; `nil` when there's no picture.
        private(set) var pixelSize: CGSize?
        private(set) var duration: TimeInterval?

        init(url: URL, byteCount: Int64) {
            self.byteCount = byteCount
            let asset = AVURLAsset(url: url)
            Task { [weak self] in
                // Reading a movie's header can take a while on a slow disk; the card
                // stays empty until it's known whether there is anything to play.
                let isPlayable = (try? await asset.load(.isPlayable)) ?? false
                let duration = try? await asset.load(.duration)
                let pixelSize = await Self.pixelSize(of: asset)
                guard let self else { return }
                guard isPlayable else {
                    state = .unplayable
                    return
                }
                if let duration, duration.isNumeric { self.duration = duration.seconds }
                self.pixelSize = pixelSize
                player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
                state = .ready
            }
        }

        private static func pixelSize(of asset: AVURLAsset) async -> CGSize? {
            guard let track = try? await asset.loadTracks(withMediaType: .video).first,
                  let (size, transform) = try? await track.load(.naturalSize, .preferredTransform) else { return nil }
            // A phone's portrait video is stored on its side and turned by the transform.
            let shown = CGRect(origin: .zero, size: size).applying(transform)
            guard shown.width >= 1, shown.height >= 1 else { return nil }
            return CGSize(width: shown.width.rounded(), height: shown.height.rounded())
        }
    }

    private static let maxFileSize: Int64 = 20 * 1024 * 1024
    /// For images and PDFs, which are shown rather than loaded into the editor.
    private static let maxPreviewSize: Int64 = 200 * 1024 * 1024

    /// An empty, untitled file, e.g. "Untitled-1".
    init(untitledName name: String) {
        let url = URL.untitled(name)
        self.url = url
        self.name = url.lastPathComponent
        isUntitled = true
        encoding = .utf8
        let controller = TextController(text: "", language: nil)
        content = .text(controller)
        controller.buffer = self
        controller.updateStatus()
    }

    /// Whether closing it should ask to save: edited files, files deleted or moved
    /// away on disk, whose text is then only here (#94), and untitled ones with any
    /// text (an empty untitled tab just closes).
    var needsSaving: Bool {
        DiskSync.needsSaving(
            isUntitled: isUntitled, isText: textController != nil,
            isEmpty: textController?.textView.string.isEmpty ?? true,
            isDirty: isDirty, isMissingOnDisk: isMissingOnDisk
        )
    }

    /// A file deleted since hot exit kept its unsaved text (#97): the tab has the text, flagged as deleted on disk, and
    /// Save writes the file again.
    init(recovering url: URL, text: String, encoding: String.Encoding, hasByteOrderMark: Bool) {
        self.url = url
        name = url.lastPathComponent
        isUntitled = false
        let format = PreviewFormat(url: url)
        previewFormat = format
        if format == .html { runsScripts = false }
        self.encoding = encoding
        self.hasByteOrderMark = hasByteOrderMark
        isMissingOnDisk = true
        isDirty = !text.isEmpty
        let controller = TextController(text: text, language: SyntaxLanguage(url: url))
        content = .text(controller)
        controller.buffer = self
        controller.updateStatus()
    }

    /// `name`, when given, titles the tab in place of the file's own name (see `name`).
    init(url: URL, named name: String? = nil) {
        self.url = url
        let name = name ?? url.lastPathComponent
        self.name = name
        isUntitled = false
        let namedURL = url.deletingLastPathComponent().appending(path: name)
        let format = PreviewFormat(url: namedURL)
        previewFormat = format
        // A page's scripts could send what the preview can read anywhere: opt in, per file.
        if format == .html { runsScripts = false }
        if Self.isQuarantined(url) {
            runsScripts = false
            loadsRemoteContent = false
        }

        // Nothing to read: the tab says where the link points instead of failing to open it.
        if case .broken(let target) = LinkState.read(url).state {
            encoding = .utf8
            content = .brokenLink(target: target)
            return
        }

        // From the file system, not URL's resource cache, which can be stale when a
        // changed file is opened again.
        let attributes = Self.attributes(of: url)
        let size = Int64(attributes?.size ?? 0)

        // A device or a FIFO reports no size, and reading one may never end (`/dev/zero`)
        // or wait for a writer forever, on the main thread (#103).
        if let type = attributes?.type, type != .typeRegular {
            encoding = .utf8
            content = .unreadable("“\(url.lastPathComponent)” isn’t a regular file.")
            return
        }

        // Played from disk as it goes, so a video has no size limit.
        if Self.isVideo(url) {
            encoding = .utf8
            diskSnapshot = attributes.map { DiskSnapshot(attributes: $0, digest: nil) }
            content = .video(VideoFile(url: url, byteCount: size))
            return
        }

        let isImage = Self.isImage(url)
        if isImage || Self.isPDF(url) {
            encoding = .utf8
            diskSnapshot = attributes.map { DiskSnapshot(attributes: $0, digest: nil) }
            if size > Self.maxPreviewSize {
                content = .tooLarge(size)
            } else if isImage {
                content = Self.loadImage(url, byteCount: size).map(Content.image)
                    ?? .unreadable("“\(url.lastPathComponent)” couldn’t be decoded as an image.")
            } else {
                content = Self.loadPDF(url, byteCount: size).map(Content.pdf)
                    ?? .unreadable("“\(url.lastPathComponent)” couldn’t be read as a PDF.")
            }
            return
        }

        if size > Self.maxFileSize {
            content = .tooLarge(size)
            encoding = .utf8
            diskSnapshot = attributes.map { DiskSnapshot(attributes: $0, digest: nil) }
            return
        }

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            content = .unreadable(error.localizedDescription)
            encoding = .utf8
            return
        }
        diskSnapshot = attributes.map { DiskSnapshot(attributes: $0, digest: Self.digest(of: data)) }

        guard !TextFile.looksBinary(data), let (text, encoding) = TextFile.decode(data) else {
            content = .binary
            encoding = .utf8
            return
        }

        self.encoding = encoding
        hasByteOrderMark = TextFile.hasByteOrderMark(data, encoding: encoding)
        savedText = text as NSString
        let controller = TextController(text: text, language: SyntaxLanguage(url: namedURL))
        content = .text(controller)
        controller.buffer = self
        controller.updateStatus()
    }

    /// Stops a video or animated image that is playing; a video keeps its place.
    func pausePlayback() {
        switch content {
        case .video(let file): file.player.pause()
        case .image(let file): file.animation?.stop()
        default: break
        }
    }

    // MARK: Outline

    /// The outline's items whose insides are hidden, by their `id`.
    var collapsedOutlineItems: Set<String> = []

    // MARK: Status

    var language: SyntaxLanguage? { SyntaxLanguage(url: namedURL) }

    /// e.g. "UTF-8", for the status bar.
    var encodingName: String {
        switch encoding {
        case .utf8: hasByteOrderMark ? "UTF-8 with BOM" : "UTF-8"
        case .utf16, .utf16BigEndian, .utf16LittleEndian: "UTF-16"
        case .ascii: "ASCII"
        case .isoLatin1: "ISO Latin 1"
        case .windowsCP1252: "Windows 1252"
        case .macOSRoman: "Mac Roman"
        case .shiftJIS: "Shift JIS"
        default: String.localizedName(of: encoding)
        }
    }

    /// "LF", "CRLF" or "CR".
    var lineEndingName: String {
        switch textController?.lineEnding {
        case "\r\n": "CRLF"
        case "\r": "CR"
        default: "LF"
        }
    }

    // MARK: Renaming

    /// Follows a rename or move made in Based: same text, edits and undo history,
    /// new location (and language, if the extension changed).
    func move(to newURL: URL) {
        url = newURL
        // Renamed in Based: the file's own name from here on.
        name = newURL.lastPathComponent
        let newFormat = PreviewFormat(url: newURL)
        // Renamed into an HTML page: its scripts start off, as for one opened as HTML.
        if newFormat == .html, previewFormat != .html { runsScripts = false }
        previewFormat = newFormat
        // The preview resolves images relative to the old place, and renders the old
        // format; make a new one when needed.
        if newFormat == nil || viewMode == .sideBySide && newFormat?.allowsSideBySide != true { viewMode = .source }
        preview = nil
        if isShowingPreview, let newFormat, let controller = textController {
            let preview = makePreview(format: newFormat)
            self.preview = preview
            preview.show(controller.textView.string, line: controller.topVisibleLine())
        }
        textController?.setLanguage(SyntaxLanguage(url: newURL))
    }

    /// Writes the text to another file (Save As), leaving this buffer as it is.
    func write(to destination: URL) throws {
        guard let controller = textController else { return }
        guard let data = encoded(controller.textView.string) else {
            throw CocoaError(.fileWriteInapplicableStringEncoding, userInfo: [NSURLErrorKey: destination])
        }
        try TextFile.write(data, to: destination.resolvingSymlinksInPath(), quarantineFrom: url)
    }

    // MARK: Preview

    /// The editor's top line when the preview last took its place.
    @ObservationIgnored private var lineLeftForPreview: Int?

    /// Switches between source, preview and both, keeping roughly the same place in the
    /// document. Without `keepingPlace` the editor comes back where it was: it's
    /// about to go somewhere else.
    func setViewMode(_ mode: PreviewMode, keepingPlace: Bool = true) {
        // The changes cover both the source and the preview.
        hideChanges()
        guard let format = previewFormat, let controller = textController, mode != viewMode,
              mode != .sideBySide || format.allowsSideBySide else { return }
        switch (viewMode, mode) {
        case (.source, _):
            let preview = self.preview ?? makePreview(format: format)
            self.preview = preview
            // The saved line: a file can open in its preview, its editor not shown yet.
            let line = controller.savedTopLine
            lineLeftForPreview = line
            preview.show(controller.textView.string, line: line)
            viewMode = mode
        case (.sideBySide, _):
            // Both are at the same place already.
            viewMode = mode
        case (.preview, _) where format == .html:
            // A page has no source lines to match, so the editor stays where it was.
            viewMode = mode
            preview?.unloadPage()
        case (.preview, _) where !keepingPlace:
            viewMode = mode
        case (.preview, _):
            preview?.topVisibleLine { [weak self] line in
                // Gone to once the editor is back in the card, in place of any line
                // it still had to go to. Not when the page wasn't scrolled: the editor is at its place still.
                if line != self?.lineLeftForPreview { controller.restorePosition(cursor: nil, topLine: line) }
                self?.viewMode = mode
            }
        }
    }

    /// A file opened from outside Based (Finder, `open`) is anyone's: no scripts, no
    /// web, and only its own folder. A preview already made is dropped, so the next
    /// one is made that way.
    func restrictForOutsideOpen() {
        guard runsScripts || loadsRemoteContent || !confinesToOwnFolder else { return }
        runsScripts = false
        loadsRemoteContent = false
        confinesToOwnFolder = true
        preview?.unloadPage()
        preview = nil
        viewMode = .source
    }

    func setRunsScripts(_ on: Bool) {
        guard on != runsScripts else { return }
        runsScripts = on
        applyPreviewPermissions()
    }

    func setLoadsRemoteContent(_ on: Bool) {
        guard on != loadsRemoteContent else { return }
        loadsRemoteContent = on
        applyPreviewPermissions()
    }

    private func applyPreviewPermissions() {
        guard let preview, let controller = textController else { return }
        preview.setPermissions(runsScripts: runsScripts, loadsRemoteContent: loadsRemoteContent)
        if isShowingPreview {
            preview.show(controller.textView.string, line: controller.topVisibleLine())
        }
    }

    /// The nearest folder above the file, up to the project's, that holds a `.git`;
    /// the project folder if none does; `nil` for a file outside the project.
    private func projectReadRoot() -> URL? {
        guard let projectURL else { return nil }
        let project = projectURL.standardizedFileURL.pathComponents
        var folder = url.standardizedFileURL.deletingLastPathComponent()
        guard folder.pathComponents.starts(with: project) else { return nil }
        while folder.pathComponents.count >= project.count {
            if FileManager.default.fileExists(atPath: folder.appending(path: ".git").path(percentEncoded: false)) { return folder }
            if folder.pathComponents.count == project.count { break }
            folder = folder.deletingLastPathComponent()
        }
        return projectURL
    }

    /// The folder a wikilink in the file may lead to files in: the project, or only the file's own folder when it was
    /// opened from outside (the same limit its preview reads under) or isn't in the project.
    /// None for a file with no place on disk.
    var wikiLinkRoot: URL? {
        guard url.isFileURL else { return nil }
        let folder = url.deletingLastPathComponent()
        guard !confinesToOwnFolder, let projectURL, FileTarget.isInside(url, root: projectURL) else { return folder }
        return projectURL
    }

    private static func isQuarantined(_ url: URL) -> Bool {
        TextFile.quarantine(of: url) != nil
    }

    /// Its window's reading choices, for the Markdown preview (#124).
    var reading: ReadingStyle?

    private func makePreview(format: PreviewFormat) -> DocumentPreview {
        // Only its own folder for a file opened from outside; otherwise the git
        // repository it's in, or else the project, so a page can use files beside it
        // without reaching into other repositories inside a broad project.
        let readAccessURL = confinesToOwnFolder ? url.deletingLastPathComponent() : projectReadRoot()
        let preview = DocumentPreview(fileURL: url, format: format, readAccessURL: readAccessURL,
                                      runsScripts: runsScripts, loadsRemoteContent: loadsRemoteContent)
        if let reading { preview.reading = reading }
        preview.onOpenFile = { [weak self] url in self?.openFile?(url) }
        preview.onOpenWikiLink = { [weak self] link in self?.openWikiLink?(link) }
        // Beside the text, Escape goes back to it, as from the sidebar.
        preview.onEscape = { [weak self] in
            guard let self, self.viewMode == .sideBySide, let textView = self.textController?.textView else { return false }
            return textView.window?.makeFirstResponder(textView) ?? false
        }
        // Beside the text, which only needs the keyboard; alone, the letters are the reading keys (#147).
        preview.onType = { [weak self] characters in
            guard let self, self.viewMode == .sideBySide, let textView = self.textController?.textView else { return }
            textView.window?.makeFirstResponder(textView)
            textView.insertText(characters, replacementRange: textView.selectedRange())
        }
        preview.isAlone = { [weak self] in self?.viewMode == .preview }
        preview.onLeave = { [weak self] place in self?.leavePage?(place) }
        preview.onJump = { [weak self] in self?.jumpInPage?() }
        preview.onReadingKey = { [weak self] key in self?.readingKey?(key) }
        return preview
    }

    /// Called after every edit: dirty unless the text is back to what was last read or written.
    func textDidChange(to text: NSString) {
        let dirty = text.length != savedText.length || !text.isEqual(to: savedText as String)
        if dirty != isDirty { isDirty = dirty }
    }

    // MARK: Conflicts

    /// Goes up with every edit to the text, for what is worked out from the
    /// text and shouldn't be worked out again when only the cursor has moved.
    var textRevision = 0
    @ObservationIgnored private var foundConflicts: (revision: Int, length: Int, regions: [ConflictMarkers.Region])?

    /// The conflicts git has marked in the text. Found once per edit: a file
    /// that ends up in conflict is often a long one (a lock file, a project file).
    var conflicts: [ConflictMarkers.Region] {
        guard let controller = textController else { return [] }
        let text = controller.textView.string as NSString
        let revision = textRevision
        if let found = foundConflicts, found.revision == revision, found.length == text.length { return found.regions }
        // Most of the time there are none, which one search can tell.
        let regions = text.range(of: "<<<<<<<").location == NSNotFound ? [] : ConflictMarkers.regions(in: text)
        foundConflicts = (revision, text.length, regions)
        return regions
    }

    /// The conflict the cursor is in, or else the next one below it, or the first.
    private func conflictAtCursor(in regions: [ConflictMarkers.Region]) -> Int? {
        guard let controller = textController, !regions.isEmpty else { return nil }
        let cursor = controller.textView.selectedRange().location
        return regions.firstIndex { NSMaxRange($0.whole) > cursor } ?? 0
    }

    /// Replaces the conflict the cursor is in with one of its sides, or both. One
    /// undoable edit; the next conflict is then shown. With the cursor outside
    /// any conflict nothing is replaced: the conflict that would be is shown
    /// instead, so that what gets rewritten is what's on screen, and asking again
    /// settles it.
    func resolveConflict(taking choice: ConflictMarkers.Choice) {
        guard let controller = textController else { return }
        let text = controller.textView.string as NSString
        let regions = conflicts
        guard let index = conflictAtCursor(in: regions) else { return }
        let cursor = controller.textView.selectedRange().location
        guard NSLocationInRange(cursor, regions[index].whole) else {
            showConflict(offsetBy: 0)
            return
        }
        let replacement = ConflictMarkers.resolution(of: regions[index], in: text, taking: choice)
        // Not as typing, which it would be joined with: an edit made in the
        // conflict just before would be undone along with this.
        controller.textView.applyEdit(in: regions[index].whole, with: replacement,
                                      selecting: NSRange(location: regions[index].whole.location, length: 0),
                                      actionName: "Resolve Conflict")
        showConflict(offsetBy: 0)
    }

    /// Moves to the next conflict (1), the previous one (-1), or the one at the
    /// cursor (0), and selects its first line.
    func showConflict(offsetBy offset: Int) {
        guard let controller = textController else { return }
        let text = controller.textView.string as NSString
        let regions = conflicts
        guard var index = conflictAtCursor(in: regions) else { return }
        let cursor = controller.textView.selectedRange().location
        // From inside a conflict, "next" is the one after it. From between two,
        // or from below the last (when the first stands in for "at the cursor"),
        // it's the one that was found: stepping from the one before lands on it.
        if offset > 0, regions[index].whole.location > cursor || NSMaxRange(regions[index].whole) <= cursor { index -= 1 }
        index = (index + offset + regions.count) % regions.count
        var lineStart = 0, lineEnd = 0, contentsEnd = 0
        text.getLineStart(&lineStart, end: &lineEnd, contentsEnd: &contentsEnd,
                          for: NSRange(location: regions[index].whole.location, length: 0))
        // Without the line break, which in a CRLF file is two characters: typing must not leave half of one.
        controller.reveal(NSRange(location: lineStart, length: contentsEnd - lineStart))
    }

    // MARK: Replace in Project

    /// Replaces everything `request` finds in the text, as one undoable edit that is left unsaved. Returns where
    /// the matches were.
    func replaceAll(_ request: ProjectReplace.Request) -> [NSRange] {
        guard let textView = textController?.textView else { return [] }
        let ranges = request.ranges(in: textView.string as NSString)
        textView.applyEdits(in: ranges, with: request.replacement, actionName: "Replace All")
        return ranges
    }

    /// Replaces the match at `range`, if it's still there: the text may have been edited since it was searched.
    func replaceMatch(at range: NSRange, _ request: ProjectReplace.Request) -> Bool {
        guard let textView = textController?.textView,
              request.query.matches(at: range, in: textView.string as NSString) else { return false }
        textView.applyEdits(in: [range], with: request.replacement, actionName: "Replace")
        return true
    }

    // MARK: Blame

    /// Who last changed each line of the file on disk, once that has been read;
    /// see the status bar.
    var blame: [GitBlameLine]?

    // MARK: Changes

    /// Shows what has changed in the file since the last commit, or brings the
    /// changes already showing up to date. `path` is the file's path in the project;
    /// `status` and `originalPath` are what git reports for it. With `commit`, shows
    /// what that commit did to the file instead.
    func showChanges(
        path: String, status: GitFileStatus?, originalPath: String?, commit: GitCommit? = nil,
        comparison: GitDiff.Request.Comparison = .all
    ) {
        guard !isUntitled, let projectURL else { return }
        let current: GitDiff.Request.Current
        // Missing comes first: a file deleted while its tab was open still has
        // its text in the editor, and that text against the last commit would
        // show no change where every line is gone.
        if isMissingOnDisk || !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            current = .missing
        } else if let controller = textController {
            current = .text(controller.textView.string)
        } else {
            current = .notText
        }
        let request = GitDiff.Request(
            root: projectURL, path: path, originalPath: originalPath, status: status,
            current: current, encoding: encoding, commit: commit?.hash, comparison: comparison
        )
        let preview = changesPreview ?? makeChangesPreview()
        changesPreview = preview
        preview.show(
            request, language: language,
            isRefresh: isShowingChanges && shownCommit == commit && shownComparison == comparison
        )
        if shownCommit != commit { shownCommit = commit }
        if shownComparison != comparison { shownComparison = comparison }
        isShowingChanges = true
    }

    func hideChanges() {
        if isShowingChanges { isShowingChanges = false }
        if shownCommit != nil { shownCommit = nil }
    }

    /// Next Change (1) and Previous Change (-1) in the changes shown.
    func showChange(offsetBy offset: Int) {
        changesPreview?.showChange(offsetBy: offset)
    }

    /// Stages or unstages the change Next Change and Previous Change are on.
    func actOnCurrentChange() {
        changesPreview?.actOnCurrentChange()
    }

    private func makeChangesPreview() -> GitDiffPreview {
        let preview = GitDiffPreview()
        // "Stage Change" or "Unstage Change" over one change of the file: the
        // index gets the file with that change made, or taken back, and no other.
        preview.onChangeAction = { [weak self] number, diff, request in
            guard let self, diff.canRewrite else { return }
            // Staging takes the change from the editor's text, unsaved edits
            // included, and the file should have them too: whoever takes this
            // saves it first, asking as any save does if another app has changed
            // the file meanwhile. Unstaging only puts back what the last commit
            // has, and leaves the tab's edits unsaved as they were.
            let isStaging = request.comparison == .unstaged
            let text = diff.text(applying: isStaging, change: number)
            self.setIndexContent?(request.path, Data(text.utf8), isStaging)
        }
        // The changes are read-only; typing goes back to the text and lands there.
        if textController != nil {
            preview.onType = { [weak self] characters in
                guard let self else { return }
                self.hideChanges()
                // Beside the preview, the text is there to type in as well.
                if self.viewMode == .preview { self.viewMode = .source }
                DispatchQueue.main.async {
                    guard let textView = self.textController?.textView else { return }
                    textView.insertText(characters, replacementRange: textView.selectedRange())
                }
            }
        }
        return preview
    }

    func save() throws {
        guard !isUntitled, let controller = textController else { return }
        guard let data = encoded(controller.textView.string) else {
            throw CocoaError(.fileWriteInapplicableStringEncoding, userInfo: [NSURLErrorKey: url])
        }
        // Through a symlink to its target: an atomic write to the link itself would
        // swap it for a regular file and leave the real file unchanged.
        try TextFile.write(data, to: url.resolvingSymlinksInPath())
        diskSnapshot = Self.attributes(of: url).map { DiskSnapshot(attributes: $0, digest: Self.digest(of: data)) }
        savedText = NSString(string: controller.textView.string)
        isDirty = false
        isMissingOnDisk = false
        isChangedOnDisk = false
    }

    // MARK: Hot exit (#97)

    /// SHA-256 of the file's bytes the text is based on, for hot exit's copy; `nil` when not known.
    var baseDigest: Data? { diskSnapshot?.digest }

    /// Puts back unsaved edits hot exit kept, over the file as it was opened: one undoable change, so the tab is
    /// edited and ⌘Z goes back to the file. The file is saved in the encoding the edits were made in. `basedOn` is the
    /// digest of the version the edits were made on: when the file is another version now, that version stays the
    /// base, so the tab says the file changed and Save asks, as for any change on disk under edits (#93).
    func restoreEdits(_ text: String, encoding: String.Encoding, hasByteOrderMark: Bool, basedOn digest: Data?,
                      changedOnDisk: Bool) {
        guard let controller = textController else { return }
        let before = diskBase
        self.encoding = encoding
        self.hasByteOrderMark = hasByteOrderMark
        guard controller.replaceText(with: text, actionName: "Restore Unsaved Edits") else { return }
        textDidChange(to: controller.textView.string as NSString)
        if changedOnDisk {
            diskSnapshot = DiskSnapshot(stamp: nil, digest: digest)
            diskFlags = DiskSync.respond(to: diskChange(), isText: true, isDirty: isDirty, flags: diskFlags).flags
        }
        // In the same undo step as the text: undone, the text is the file as it was opened, not one that changed under it.
        if let undoManager = controller.textView.undoManager {
            registerUndo(of: DiskSync.Reload(before: before, after: diskBase), isUndone: false, in: undoManager)
        }
    }

    // MARK: Changes on disk

    typealias DiskChange = DiskSync.Change

    /// Compares the file on disk with what Based last read or wrote (`DiskSync.compare`).
    func diskChange() -> DiskChange { readDisk().change }

    private func readDisk() -> (change: DiskChange, found: DiskSnapshot?) {
        let result = DiskSync.compare(
            with: diskSnapshot, maxSize: Self.maxFileSize,
            stamp: { Self.attributes(of: url)?.stamp }, read: { try? Data(contentsOf: url) }, digest: Self.digest
        )
        if case .unchanged = result.change { diskSnapshot = result.found }
        return result
    }

    /// Notes whether the file still exists and, for unedited text, takes in changes
    /// made by other apps. Returns `true` if the buffer can't follow the change itself
    /// (it isn't text) and should be opened again.
    func syncWithDisk() -> Bool {
        guard !isUntitled else { return false }
        let (change, found) = readDisk()
        let (flags, response) = DiskSync.respond(
            to: change, isText: textController != nil, isDirty: isDirty, flags: diskFlags
        )
        diskFlags = flags
        switch response {
        case .none: return false
        case .reopen: return true
        case .reload:
            if case .modified(let data?) = change { revert(to: data, version: found) }
            return false
        }
    }

    /// `isMissingOnDisk` and `isChangedOnDisk`, each set only when it changes, for the views that watch them.
    private var diskFlags: DiskSync.Flags {
        get { DiskSync.Flags(isMissingOnDisk: isMissingOnDisk, isChangedOnDisk: isChangedOnDisk) }
        set {
            if isMissingOnDisk != newValue.isMissingOnDisk { isMissingOnDisk = newValue.isMissingOnDisk }
            if isChangedOnDisk != newValue.isChangedOnDisk { isChangedOnDisk = newValue.isChangedOnDisk }
        }
    }

    /// Keeps the unsaved edits over a file that changed on disk: the version there
    /// now is taken as the one they replace, so saving writes over it without
    /// asking. A later change on disk is noticed again.
    func keepEditsOverDisk() {
        guard let attributes = Self.attributes(of: url) else { return }
        let digest = (try? Data(contentsOf: url)).map { Self.digest(of: $0) }
        diskSnapshot = DiskSnapshot(attributes: attributes, digest: digest)
        isChangedOnDisk = false
        // Hot exit's copy says which version the edits are based on: with the old one, Save would ask again after a relaunch.
        onKeptTextChange?()
    }

    /// Replaces the text with the file on disk, discarding unsaved edits. It's one
    /// undoable change, so ⌘Z brings the edits back, and with them the version of
    /// the file they were based on. A file that has grown past what Based opens stays as it is in the tab.
    func revertToDisk() {
        guard let attributes = Self.attributes(of: url) else { return }
        guard Int64(attributes.size ?? 0) <= Self.maxFileSize else {
            NSSound.beep()
            return
        }
        guard let data = try? Data(contentsOf: url) else { return }
        revert(to: data, version: DiskSnapshot(attributes: attributes, digest: Self.digest(of: data)))
    }

    /// `version` is what `data` was read as, its date and size taken before the bytes.
    private func revert(to data: Data, version: DiskSnapshot?) {
        guard let controller = textController, !TextFile.looksBinary(data),
              let (text, newEncoding) = TextFile.decode(data) else { return }
        let before = diskBase
        encoding = newEncoding
        hasByteOrderMark = TextFile.hasByteOrderMark(data, encoding: newEncoding)
        let changed = controller.replaceText(with: text)
        diskSnapshot = version
        savedText = text as NSString
        isDirty = false
        isMissingOnDisk = false
        isChangedOnDisk = false
        // In the same undo step as the text: undoing the reload puts back what the text before it was based on.
        if changed, let undoManager = controller.textView.undoManager {
            registerUndo(of: DiskSync.Reload(before: before, after: diskBase), isUndone: false, in: undoManager)
        }
        refreshPreview()
    }

    /// The version of the file the text is based on, and how its bytes were read.
    private struct DiskBase {
        let snapshot: DiskSnapshot?
        let encoding: String.Encoding
        let hasByteOrderMark: Bool
    }

    private var diskBase: DiskBase {
        get { DiskBase(snapshot: diskSnapshot, encoding: encoding, hasByteOrderMark: hasByteOrderMark) }
        set {
            diskSnapshot = newValue.snapshot
            encoding = newValue.encoding
            hasByteOrderMark = newValue.hasByteOrderMark
        }
    }

    /// The undo history's step for a reload from disk, which undoes it (`isUndone` false) or redoes it, and
    /// registers the opposite step. Undone, the file another app changed since the version from before is a change
    /// under edits again, so Save asks before writing the old text over it (#93); the text view puts the text back.
    private func registerUndo(of reload: DiskSync.Reload<DiskBase>, isUndone: Bool, in undoManager: UndoManager) {
        undoManager.registerUndo(withTarget: self) { buffer in
            let undone = !isUndone
            buffer.diskBase = reload.base(isUndone: undone)
            buffer.diskFlags = reload.flags(change: buffer.diskChange(), flags: buffer.diskFlags)
            buffer.registerUndo(of: reload, isUndone: undone, in: undoManager)
        }
    }

    typealias DiskSnapshot = DiskSync.Snapshot

    struct FileAttributes {
        let modificationDate: Date?
        let size: Int?
        let type: FileAttributeType?

        var stamp: DiskSync.Stamp { DiskSync.Stamp(modificationDate: modificationDate, size: size) }
    }

    /// The file's own date and size; for a symlink, its target's, so edits made
    /// through the link (or to the target directly) are noticed.
    private static func attributes(of url: URL) -> FileAttributes? {
        let path = url.resolvingSymlinksInPath().path(percentEncoded: false)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else {
            return nil
        }
        return FileAttributes(
            modificationDate: attributes[.modificationDate] as? Date,
            size: (attributes[.size] as? NSNumber)?.intValue,
            type: attributes[.type] as? FileAttributeType
        )
    }

    nonisolated private static func digest(of data: Data) -> Data {
        Data(SHA256.hash(data: data))
    }

    /// Raster image formats ImageIO can decode. SVG stays text so it can be edited.
    private static func isImage(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .image) && !type.conforms(to: .svg)
    }

    private static func loadImage(_ url: URL, byteCount: Int64) -> ImageFile? {
        guard let image = NSImage(contentsOf: url), image.isValid else { return nil }
        var pixelSize = CGSize(width: image.size.width, height: image.size.height)
        var format = url.pathExtension.uppercased()
        var animation: ImageAnimation?
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
               let width = properties[kCGImagePropertyPixelWidth] as? Int,
               let height = properties[kCGImagePropertyPixelHeight] as? Int {
                pixelSize = CGSize(width: width, height: height)
            }
            if let typeID = CGImageSourceGetType(source) as String?,
               let name = UTType(typeID)?.preferredFilenameExtension {
                format = name == "jpeg" ? "JPEG" : name == "webp" ? "WebP" : name.uppercased()
            }
            // Only in the formats that animate: an icon's or TIFF's several images are
            // sizes and pages, not frames.
            let frameCount = CGImageSourceGetCount(source)
            if frameCount > 1, let typeID = CGImageSourceGetType(source) as String?,
               let type = UTType(typeID), animatedTypes.contains(where: type.conforms(to:)) {
                animation = ImageAnimation(url: url, frameCount: frameCount)
            }
        }
        return ImageFile(image: image, pixelSize: pixelSize, byteCount: byteCount, format: format, animation: animation)
    }

    /// GIF, animated PNG, animated WebP and HEIC image sequences.
    private static let animatedTypes: [UTType] = [.gif, .png, .webP] + [UTType("public.heics")].compactMap { $0 }

    private static func isPDF(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .pdf) == true
    }

    private static func loadPDF(_ url: URL, byteCount: Int64) -> PDFFile? {
        PDFDocument(url: url).map { PDFFile(document: $0, byteCount: byteCount) }
    }

    private static func isVideo(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .movie) else { return false }
        // ".ts" and ".mts" name MPEG transport streams to the system, but are far more
        // often TypeScript: those count as video only if they don't read as text.
        if type.conforms(to: .mpeg2TransportStream) || url.pathExtension.lowercased() == "mts" {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
            defer { try? handle.close() }
            guard let head = try? handle.read(upToCount: 8192) else { return false }
            return TextFile.looksBinary(head)
        }
        return true
    }

    /// The text as the file's bytes: in its encoding, with its byte order mark if it had one.
    private func encoded(_ text: String) -> Data? {
        TextFile.encode(text, as: encoding, byteOrderMark: hasByteOrderMark)
    }
}

extension URL {
    /// The placeholder location of an untitled file.
    static func untitled(_ name: String) -> URL {
        URL(string: "untitled:///" + (name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name))!
    }

    /// A placeholder for a file that hasn't been saved yet: there's nothing on disk.
    var isUntitled: Bool { scheme == "untitled" }
}

private extension DiskSync.Snapshot {
    init(attributes: EditorBuffer.FileAttributes, digest: Data?) {
        self.init(stamp: attributes.stamp, digest: digest)
    }
}
