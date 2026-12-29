import Foundation

// File and project statistics for the status bubble's ⓘ panel: words and characters, and line counts the way
// tokei reports them (code, comments, blanks, by language). The feature lives in this folder; the status bar
// touches it in one hook, which keeps porting upstream Silica simple.

/// One file's or many files' lines, as tokei counts them: each line is blank (only whitespace), a comment (only
/// comment text), or code (anything else, a line with code and a comment included). Prose (Markdown, plain text)
/// counts its non-blank lines as comments, as tokei does.
nonisolated struct LineCounts: Sendable, Equatable {
    var lines = 0
    var code = 0
    var comments = 0
    var blanks = 0

    static func + (a: LineCounts, b: LineCounts) -> LineCounts {
        LineCounts(lines: a.lines + b.lines, code: a.code + b.code, comments: a.comments + b.comments,
                   blanks: a.blanks + b.blanks)
    }
}

/// Words, characters (what a person counts: grapheme clusters, line breaks included) and bytes (UTF-8).
nonisolated struct TextCounts: Sendable, Equatable {
    var words = 0
    var characters = 0
    var bytes = 0
}

/// One language's row in the project table.
nonisolated struct LanguageStats: Sendable, Equatable, Identifiable {
    /// The display name, as tokei shows it ("Swift", "Markdown", "Plain Text").
    let language: String
    var files = 0
    var counts = LineCounts()
    var id: String { language }
}

/// The project table: one row per language, most lines first, and the total.
nonisolated struct ProjectStats: Sendable, Equatable {
    var languages: [LanguageStats] = []
    var total: LanguageStats { languages.reduce(into: LanguageStats(language: "Total")) { sum, row in
        sum.files += row.files
        sum.counts = sum.counts + row.counts
    } }
    /// Files left out: binary, unreadable, or over the size limit.
    var skippedFiles = 0
}

/// One file's statistics.
nonisolated struct FileStats: Sendable, Equatable {
    var language: String
    var lines: LineCounts
    var text: TextCounts
}

nonisolated enum CodeStats {
    /// Files over this size are not counted.
    static let sizeLimit = 1_000_000

    /// The statistics of `text`, a file at `url` (its name picks the language). Fast enough to call on the main
    /// actor for a file the editor has open.
    static func fileStats(of text: String, url: URL) -> FileStats {
        var text = text
        let lines = text.withUTF8 { bytes in
            let dialect = Dialects.forFile(url: url) { firstLine(bytes) }
            return (dialect.name, LineClassifier.count(bytes, syntax: dialect.syntax))
        }
        return FileStats(language: lines.0, lines: lines.1, text: textCounts(text))
    }

    /// The project table for the folder at `root`: every file git doesn't ignore (no `.git`), skipping binaries
    /// and files over 1 MB. Runs off the main actor; cancel the task to stop it.
    @concurrent static func projectStats(root: URL) async -> ProjectStats {
        var rows: [String: LanguageStats] = [:]
        var skipped = 0
        for path in projectFiles(root: root) {
            if Task.isCancelled { break }
            switch count(file: root.appending(path: path)) {
            case .counted(let language, let counts):
                var row = rows[language] ?? LanguageStats(language: language)
                row.files += 1
                row.counts = row.counts + counts
                rows[language] = row
            case .skipped: skipped += 1
            case .ignored: break
            }
        }
        let languages = rows.values.sorted { ($1.counts.lines, $0.language) < ($0.counts.lines, $1.language) }
        return ProjectStats(languages: languages, skippedFiles: skipped)
    }

    // MARK: Text

    static func textCounts(_ text: String) -> TextCounts {
        var words = 0
        var inWord = false
        var steps = 0
        for scalar in text.unicodeScalars {
            steps += 1
            if steps & 0xFFFF == 0, Task.isCancelled { break }
            let space = scalar.value < 128
                ? scalar.value == 32 || (scalar.value >= 9 && scalar.value <= 13)
                : scalar.properties.isWhitespace
            if space { inWord = false } else if !inWord { inWord = true; words += 1 }
        }
        return TextCounts(words: words, characters: text.count, bytes: text.utf8.count)
    }

    private static func firstLine(_ bytes: UnsafeBufferPointer<UInt8>) -> [UInt8] {
        Array(bytes.prefix(128).prefix { $0 != 10 })
    }

    // MARK: Project

    private enum Outcome {
        case counted(language: String, LineCounts)
        /// Binary, unreadable or too big.
        case skipped
        /// Not a language tokei counts, or not a regular file.
        case ignored
    }

    private static func count(file url: URL) -> Outcome {
        var info = stat()
        guard lstat(url.path(percentEncoded: false), &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            return .ignored
        }
        let tooBig = info.st_size > sizeLimit
        // Only a file with no extension needs its first line to name a language.
        let head: [UInt8]? = tooBig || !url.pathExtension.isEmpty ? nil : readHead(url)
        guard let dialect = Dialects.detect(url: url, firstLine: { head ?? [] }) else { return .ignored }
        if tooBig { return .skipped }
        guard let data = try? Data(contentsOf: url) else { return .skipped }
        if data.prefix(8192).contains(0) { return .skipped }
        let counts = data.withUnsafeBytes { raw in
            LineClassifier.count(raw.bindMemory(to: UInt8.self), syntax: dialect.syntax)
        }
        return .counted(language: dialect.name, counts)
    }

    private static func readHead(_ url: URL) -> [UInt8]? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 128)).map { Array($0.prefix { $0 != 10 }) }
    }

    /// The paths under `root` to count, relative to it: git's list (tracked and untracked, not ignored), else every
    /// file. Hidden files and folders are left out, as tokei leaves them.
    private static func projectFiles(root: URL) -> [String] {
        let paths = gitFiles(root: root) ?? walkedFiles(root: root)
        return paths.filter { path in !path.split(separator: "/").contains { $0.hasPrefix(".") } }
    }

    private static func gitFiles(root: URL) -> [String]? {
        // A folder whose git config runs programs is walked instead.
        guard Git.untrustedReason(for: root) == nil else { return nil }
        let git = Process()
        git.executableURL = URL(filePath: "/usr/bin/git")
        git.arguments = Git.hardening + Git.noHooks + ["ls-files", "--cached", "--others", "--exclude-standard", "-z"]
        git.currentDirectoryURL = root
        git.environment = Git.environment
        let pipe = Pipe()
        git.standardOutput = pipe
        git.standardError = FileHandle.nullDevice
        guard (try? git.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        git.waitUntilExit()
        guard git.terminationStatus == 0 else { return nil }
        return data.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
    }

    private static func walkedFiles(root: URL) -> [String] {
        // The real folder: the enumerator lists nothing in one that is a link.
        let folder = URL(filePath: GitRepository.canonicalPath(root.path(percentEncoded: false)), directoryHint: .isDirectory)
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil,
                                                          options: [.skipsHiddenFiles]) else { return [] }
        var prefix = folder.standardizedFileURL.path(percentEncoded: false)
        if !prefix.hasSuffix("/") { prefix += "/" }
        var paths: [String] = []
        while !Task.isCancelled, let url = walker.nextObject() as? URL {
            let path = url.standardizedFileURL.path(percentEncoded: false)
            if path.hasPrefix(prefix) { paths.append(String(path.dropFirst(prefix.count))) }
        }
        return paths
    }
}
