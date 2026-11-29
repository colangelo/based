import Foundation

/// The rules from one ignore file (a `.gitignore`, or `.git/info/exclude`), following
/// the pattern format in `man gitignore`:
///
/// - blank lines and `#` comments are skipped; `\#` and `\!` escape a leading `#` / `!`
/// - `!` re-includes what an earlier rule excluded
/// - a trailing `/` matches directories only
/// - a pattern with a `/` at its start or middle is relative to the ignore file's
///   folder; otherwise it matches a name at any depth below it
/// - `*`, `?` and `[…]` don't match `/`; `**/`, `/**/` and `/**` span folders
///
/// Matching is case-insensitive, like git's default (`core.ignorecase`) on macOS.
nonisolated struct GitIgnoreFile: @unchecked Sendable {
    /// Folder the rules are relative to, as a project-relative path ("" for the root).
    let base: String
    private let rules: [Rule]

    var isEmpty: Bool { rules.isEmpty }

    init(base: String, contents: String) {
        self.base = base
        self.rules = contents
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .compactMap { Rule(line: String($0)) }
    }

    /// The most an ignore file may hold; a bigger one, or one that isn't a regular file, counts as empty.
    static let maxFileSize = 1 << 20

    init?(base: String, url: URL) {
        guard let data = Self.readRegularFile(at: url) else { return nil }
        self.init(base: base, contents: String(decoding: data, as: UTF8.self))
    }

    /// `nil` when `url` is missing. An empty `Data` when it is not a regular file (`stat` follows a symlink to
    /// its target, so a link to a regular file reads, and one to `/dev/zero` or a FIFO does not) or holds
    /// more than `maxFileSize` bytes. The read is capped too, in case the file changes after the check.
    private static func readRegularFile(at url: URL) -> Data? {
        var info = stat()
        guard stat(url.path(percentEncoded: false), &info) == 0 else { return nil }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_size <= maxFileSize else { return Data() }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxFileSize + 1), data.count <= maxFileSize else { return Data() }
        return data
    }

    /// `true` / `false` when a rule decides `path` (relative to `base`), `nil` if none matches.
    func decision(for path: String, isDirectory: Bool) -> Bool? {
        let lowered = path.lowercased()
        let name = lowered.split(separator: "/").last.map(String.init) ?? lowered
        var result: Bool?
        for rule in rules where rule.matches(path: lowered, name: name, isDirectory: isDirectory) {
            result = !rule.isNegated
        }
        return result
    }

    private struct Rule {
        enum Matcher {
            case name(String)
            case nameSuffix(String)
            case glob([Token])
        }

        let matcher: Matcher
        let isNegated: Bool
        let directoryOnly: Bool
        /// Anchored rules match the whole relative path; others match the last component.
        let isAnchored: Bool

        init?(line: String) {
            var pattern = Substring(line)
            if pattern.hasPrefix("#") { return nil }

            // Trailing spaces are dropped unless escaped with a backslash.
            while pattern.hasSuffix(" "), !pattern.hasSuffix("\\ ") { pattern.removeLast() }
            if pattern.isEmpty { return nil }

            var negated = false
            if pattern.hasPrefix("!") {
                negated = true
                pattern.removeFirst()
            } else if pattern.hasPrefix("\\!") || pattern.hasPrefix("\\#") {
                pattern.removeFirst()
            }

            var directoryOnly = false
            if pattern.hasSuffix("/") {
                directoryOnly = true
                pattern = pattern.dropLast()
            }
            if pattern.isEmpty { return nil }

            let anchored = pattern.contains("/")
            if pattern.hasPrefix("/") { pattern.removeFirst() }
            if pattern.isEmpty { return nil }

            let lowered = pattern.lowercased()
            self.isNegated = negated
            self.directoryOnly = directoryOnly
            self.isAnchored = anchored

            if !anchored, !lowered.contains(where: { "*?[\\".contains($0) }) {
                matcher = .name(lowered)
            } else if !anchored, lowered.hasPrefix("*"),
                      !lowered.dropFirst().contains(where: { "*?[\\".contains($0) }) {
                matcher = .nameSuffix(String(lowered.dropFirst()))
            } else {
                guard let tokens = Self.tokens(from: lowered) else { return nil }
                matcher = .glob(tokens)
            }
        }

        func matches(path: String, name: String, isDirectory: Bool) -> Bool {
            if directoryOnly, !isDirectory { return false }
            let subject = isAnchored ? path : name
            switch matcher {
            case .name(let literal):
                return subject == literal
            case .nameSuffix(let suffix):
                return subject.hasSuffix(suffix)
            case .glob(let tokens):
                return Self.glob(tokens, matches: subject)
            }
        }

        /// One unit of a glob, after the pattern is read once.
        enum Token {
            case literal(Character)
            /// `?`: one character other than `/`.
            case anyChar
            /// `*` (and a `**` that isn't a whole folder): any run of characters other than `/`.
            case star
            /// `**/` at the start or after a `/`: zero or more whole folders.
            case anyFolders
            /// `/**` at the end, after the `/`: everything inside.
            case anything
            /// `[…]`: one character other than `/`, in or (with `!`) not in the ranges.
            case set(negated: Bool, ranges: [ClosedRange<Character>])
        }

        /// Longest rule, in characters, that is kept; a longer one is ignored, as if it were not there.
        static let maxPatternLength = 4096

        /// Reads a gitignore glob once into tokens.
        private static func tokens(from glob: String) -> [Token]? {
            let chars = Array(glob)
            guard chars.count <= maxPatternLength else { return nil }
            var out: [Token] = []
            var i = 0
            while i < chars.count {
                let c = chars[i]
                switch c {
                case "*":
                    if i + 1 < chars.count, chars[i + 1] == "*" {
                        let atStart = i == 0
                        let afterSlash = i > 0 && chars[i - 1] == "/"
                        let beforeSlash = i + 2 < chars.count && chars[i + 2] == "/"
                        let atEnd = i + 2 == chars.count
                        if (atStart || afterSlash) && beforeSlash {
                            out.append(.anyFolders)
                            i += 3
                        } else if afterSlash && atEnd {
                            out.append(.anything)
                            i += 2
                        } else {
                            // Any other "**" behaves like "*".
                            out.append(.star)
                            i += 2
                        }
                        continue
                    }
                    out.append(.star)
                case "?":
                    out.append(.anyChar)
                case "[":
                    if let close = chars[(i + 1)...].firstIndex(of: "]"), close > i + 1 {
                        var body = chars[(i + 1)..<close]
                        let negated = body.first == "!"
                        if negated { body = body.dropFirst() }
                        out.append(.set(negated: negated, ranges: ranges(in: Array(body))))
                        i = close + 1
                        continue
                    }
                    out.append(.literal("["))
                case "\\":
                    if i + 1 < chars.count {
                        out.append(.literal(chars[i + 1]))
                        i += 2
                        continue
                    }
                default:
                    out.append(.literal(c))
                }
                i += 1
            }
            return out
        }

        /// The ranges of a set's body: `a-z` is one, any other character is a range of its own.
        private static func ranges(in body: [Character]) -> [ClosedRange<Character>] {
            var out: [ClosedRange<Character>] = []
            var i = 0
            while i < body.count {
                if i + 2 < body.count, body[i + 1] == "-", body[i] <= body[i + 2] {
                    out.append(body[i]...body[i + 2])
                    i += 3
                } else {
                    out.append(body[i]...body[i])
                    i += 1
                }
            }
            return out
        }

        /// Whether `tokens` match all of `subject`. One pass per token over a row of "can the match be
        /// at this position" flags, so the time is tokens × characters, however many `*` there are.
        static func glob(_ tokens: [Token], matches subject: String) -> Bool {
            let name = Array(subject)
            let n = name.count
            var current = [Bool](repeating: false, count: n + 1)
            var next = current
            current[0] = true
            for token in tokens {
                for j in 0...n { next[j] = false }
                switch token {
                case .literal(let c):
                    for j in 0..<n where current[j] && name[j] == c { next[j + 1] = true }
                case .anyChar:
                    for j in 0..<n where current[j] && name[j] != "/" { next[j + 1] = true }
                case .set(let negated, let ranges):
                    for j in 0..<n where current[j] && name[j] != "/"
                        && ranges.contains(where: { $0.contains(name[j]) }) != negated {
                        next[j + 1] = true
                    }
                case .star:
                    for j in 0...n {
                        next[j] = current[j] || (j > 0 && next[j - 1] && name[j - 1] != "/")
                    }
                case .anyFolders:
                    // Zero folders, or a start at or before `j - 1` and a `/` just before `j`.
                    var started = false
                    for j in 0...n {
                        next[j] = current[j] || (started && name[j - 1] == "/")
                        started = started || current[j]
                    }
                case .anything:
                    var started = false
                    for j in 0...n {
                        started = started || current[j]
                        next[j] = started
                    }
                }
                swap(&current, &next)
            }
            return current[n]
        }
    }
}

/// The ignore files that apply inside one folder, outermost first.
nonisolated struct GitIgnoreStack: Sendable {
    private(set) var files: [GitIgnoreFile] = []

    func adding(_ file: GitIgnoreFile?) -> GitIgnoreStack {
        guard let file, !file.isEmpty else { return self }
        var copy = self
        copy.files.append(file)
        return copy
    }

    /// Whether `path` (project-relative) is ignored. Deeper files and later rules win.
    func isIgnored(_ path: String, isDirectory: Bool) -> Bool {
        var ignored = false
        for file in files {
            let relative: String
            if file.base.isEmpty {
                relative = path
            } else if path.hasPrefix(file.base + "/") {
                relative = String(path.dropFirst(file.base.count + 1))
            } else {
                continue
            }
            if let decision = file.decision(for: relative, isDirectory: isDirectory) {
                ignored = decision
            }
        }
        return ignored
    }
}
