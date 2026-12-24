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
