import Foundation

/// The file half of `SettingsFile`, apart from the settings themselves (#96): where `settings.toml` really is when it
/// is a link (a dotfiles repo's), and whether a write from Settings may replace the text on disk.
nonisolated enum SettingsDisk {
    /// Links followed before the file counts as a loop (the kernel's own limit is 32).
    private static let maxLinks = 32

    struct LinkLoop: LocalizedError {
        var errorDescription: String? { "it is a link that never reaches a file" }
    }

    /// The file a link at `url` ends at, through a chain of links, relative or absolute, with the links in its folders
    /// resolved as well; `url` (its folders resolved) when it isn't a link. A link to a file not there yet still names
    /// it, so a write creates the file at the target and the link stays a link. Nil for links that loop.
    static func target(of url: URL) -> URL? {
        var current = url
        for _ in 0...maxLinks {
            // The folder first, so a relative link's `..` is taken from where the link really is.
            let folder = current.deletingLastPathComponent().resolvingSymlinksInPath()
            current = folder.appending(path: current.lastPathComponent, directoryHint: .notDirectory)
            guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: current.path(percentEncoded: false))
            else { return current }
            current = URL(filePath: destination, directoryHint: .notDirectory, relativeTo: folder).absoluteURL.standardizedFileURL
        }
        return nil
    }

    /// The text on disk; nil when there is no file, also for a link to a file that isn't there. Throws for one that is
    /// there and can't be read: its settings are not lost, so nothing may be written over it (#137).
    static func read(_ url: URL) throws -> Data? {
        do {
            return try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    /// Whether Based writes the file at launch, when there is none to read. Not through a link: the file it names is on
    /// its way (a dotfiles folder not synced yet), and one made here would be in its place. A change in Settings still
    /// writes it.
    static func createsAtLaunch(_ url: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path(percentEncoded: false))) == nil
    }

    /// Writes `data` to the file at the end of the link at `url`, atomically there: an atomic write to the link itself
    /// would replace it with a plain file.
    static func write(_ data: Data, to url: URL) throws {
        guard let target = target(of: url) else { throw LinkLoop() }
        try data.write(to: target, options: .atomic)
    }

    /// What a write from Settings does, given the text it would write (`new`), the text on disk now (nil: no file) and
    /// the text Based last read from the file or wrote to it (`known`).
    enum Plan: Equatable {
        /// The disk already holds `new`.
        case unchanged
        case write
        /// The file changed since Based last read or wrote it, and that edit isn't applied yet: writing would throw
        /// it away, so the file is read first.
        case reread
    }

    static func plan(new: Data, disk: Data?, known: Data?) -> Plan {
        guard let disk else { return .write }
        if disk == new { return .unchanged }
        return disk == known ? .write : .reread
    }
}
