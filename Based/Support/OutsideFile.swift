import Foundation

/// A file or folder handed to Based from outside (a `based` command line, Finder, the Dock, the Open panel), with its
/// symlinks resolved once, as it arrives (#101). Where it goes (a folder or a file, which open project or reader
/// holds it) is decided on `url`, and `url` is what opens: a link changed in between cannot open a file nobody looked
/// at. Its tab is titled `name`, the name it was handed over by, as Finder shows a link under its own name.
nonisolated struct OutsideFile: Equatable, Sendable {
    /// The file itself: symlinks resolved, standardized.
    let url: URL
    /// The last part of the path it was handed over by: a link's own name.
    let name: String

    init(_ handed: URL) {
        url = handed.resolvingSymlinksInPath().standardizedFileURL
        name = handed.lastPathComponent
    }

    /// What lines, names and `--wait`s are kept by until it opens: the same string as `CLIMessage.key` of the
    /// file, without resolving it again.
    var key: String { url.path(percentEncoded: false) }

    /// The name to title its tab with when that is not the file's own (it came by a link), else nil.
    var linkName: String? { name == url.lastPathComponent ? nil : name }
}

extension OutsideFile {
    /// The tab among `tabs` that already shows the file at `url`: one whose path resolves to the same file, as a tab
    /// opened in the tree by a link's path does, or one spelled in another case on a disk that ignores case (#136).
    /// Nil if none does, and the file opens as a tab of its own.
    static func tab(showing url: URL, among tabs: [URL]) -> URL? {
        let key = CLIMessage.key(url)
        return tabs.first { $0.isFileURL && CLIMessage.key($0) == key }
    }
}
