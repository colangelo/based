import Foundation

/// What the file system says about a file, for the File Info pane.
nonisolated struct FileInfo: Equatable, Sendable {
    var created: Date?
    var modified: Date?
    var size: Int64?
    /// e.g. "Markdown Document", as Finder has it.
    var kind: String?
    var tags: [String] = []
    /// The permission bits, e.g. 0o644.
    var permissions: Int?
    var owner: String?
    var group: String?

    /// `nil` when there's no file. For a symlink it's about the file it leads to, as
    /// the tab's text is, but the tags are the link's own, as in Finder.
    init?(url: URL) {
        let path = url.resolvingSymlinksInPath().path(percentEncoded: false)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        created = attributes[.creationDate] as? Date
        modified = attributes[.modificationDate] as? Date
        size = (attributes[.size] as? NSNumber)?.int64Value
        permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue
        owner = attributes[.ownerAccountName] as? String
        group = attributes[.groupOwnerAccountName] as? String
        // A new URL, as one that has been asked before answers from its cache.
        let values = try? URL(filePath: url.path(percentEncoded: false))
            .resourceValues(forKeys: [.localizedTypeDescriptionKey, .tagNamesKey])
        kind = values?.localizedTypeDescription
        tags = values?.tagNames ?? []
    }

    /// As `ls` writes them, e.g. "rw-r--r--".
    static func symbolic(_ permissions: Int) -> String {
        var letters = (0..<9).map { bit in
            permissions & (0o400 >> bit) != 0 ? ["r", "w", "x"][bit % 3] : "-"
        }
        // Set user ID, set group ID and the sticky bit share the place of an "x".
        for (bit, place, letter) in [(0o4000, 2, "s"), (0o2000, 5, "s"), (0o1000, 8, "t")] where permissions & bit != 0 {
            letters[place] = letters[place] == "x" ? letter : letter.uppercased()
        }
        return letters.joined()
    }
}

/// How much text there is, in a file or in its selection, counted as File Statistics counts it (`CodeStats`).
nonisolated struct InfoCounts: Equatable, Sendable {
    /// With the line endings the line numbers count.
    var lines: Int
    var words: Int
    /// As a reader counts them: an emoji or a line ending is one.
    var characters: Int

    /// `nil` once the task it's counted in is cancelled.
    init?(_ text: NSString) {
        var units = [unichar](repeating: 0, count: text.length)
        text.getCharacters(&units, range: NSRange(location: 0, length: text.length))
        lines = TextLines(units).starts.count
        guard !Task.isCancelled else { return nil }
        let counts = CodeStats.textCounts(text as String)
        guard !Task.isCancelled else { return nil }
        words = counts.words
        characters = counts.characters
    }
}
