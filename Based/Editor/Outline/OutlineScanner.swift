import Foundation

/// Finds the types, functions, keys and so on that a file's outline lists.
///
/// It reads the text as the highlighter does, by patterns rather than by the
/// language's full grammar, so unusual code can go unlisted. Markdown has a real
/// parser: see `MarkdownOutline`.
nonisolated enum OutlineScanner {
    /// `nil` if the task is cancelled before the text has been read to its end.
    static func entries(in text: NSString, language: SyntaxLanguage) -> [OutlineEntry]? {
        guard text.length > 0, language.hasOutline else { return [] }
        let source = OutlineSource(text, language: language)
        guard !Task.isCancelled else { return nil }
        let found = entries(in: source, language: language)
        return Task.isCancelled ? nil : found
    }

    private static func entries(in source: OutlineSource, language: SyntaxLanguage) -> [OutlineEntry] {
        switch language {
        case .swift: return byBraces(source, Patterns.swift)
        case .javascript, .typescript: return byBraces(source, Patterns.javaScript)
        case .go: return byBraces(source, Patterns.go)
        case .rust: return byBraces(source, Patterns.rust)
        case .kotlin: return byBraces(source, Patterns.kotlin)
        case .php: return byBraces(source, Patterns.php)
        case .c, .cpp, .objectiveC, .java, .csharp, .dart, .css:
            var scanner = OutlineStatementScanner(source)
            return scanner.entries()
        case .json, .jsonc: return jsonKeys(source)
        case .yaml: return yamlKeys(source)
        case .python: return byIndentation(source, Patterns.python)
        case .ruby: return byIndentation(source, Patterns.ruby)
        case .toml:
            // [a.b] is inside [a].
            return flat(source, Patterns.toml) { $0.components(separatedBy: ".").count }
        case .shell: return flat(source, Patterns.shell)
        case .sql: return flat(source, Patterns.sql)
        case .makefile: return flat(source, Patterns.makefile)
        case .just: return flat(source, Patterns.just)
        case .dockerfile: return flat(source, Patterns.dockerfile)
        case .html: return htmlHeadings(source)
        case .diff: return changedFiles(source)
        case .markdown, .xml, .xcconfig: return []
        }
    }

    // MARK: Blocks in braces

    /// What `patterns` match, inside one another as the braces after them are.
    private static func byBraces(_ source: OutlineSource, _ patterns: [OutlinePattern]) -> [OutlineEntry] {
        let candidates = source.matches(of: patterns)
        guard !candidates.isEmpty else { return [] }

        /// An open brace, and the entry whose body it opened, if it's one's.
        struct Block {
            var kind: OutlineItem.Kind?
            /// The parentheses that were open around it.
            var parentheses: Int
        }
        var entries: [OutlineEntry] = []
        var blocks: [Block] = []
        var parentheses = 0
        /// The entry whose body hasn't been reached: it starts at the next brace that
        /// has as many parentheses around it.
        var awaitingBody: (kind: OutlineItem.Kind, parentheses: Int)?
        var next = 0
        /// How many of the open blocks are an entry's, and how many of those a function's or a property's.
        var entryBlocks = 0
        var functionBlocks = 0

        for offset in 0..<source.units.count {
            if offset & 0xFFFF == 0, Task.isCancelled { return entries }
            while next < candidates.count, candidates[next].location <= offset {
                let candidate = candidates[next]
                next += 1
                let isMember = blocks.last?.kind?.hasMembers == true
                if candidate.pattern.isMember, !isMember { continue }
                if candidate.pattern.isOutsideFunctions, functionBlocks > 0 { continue }
                entries.append(OutlineEntry(
                    title: candidate.title, kind: candidate.pattern.kind,
                    line: source.line(at: candidate.location), level: entryBlocks
                ))
                if candidate.pattern.kind != .mark { awaitingBody = (candidate.pattern.kind, parentheses) }
            }
            guard !source.isLiteral[offset] else { continue }
            switch source.units[offset] {
            case 0x28 /* ( */: parentheses += 1
            case 0x29 /* ) */: parentheses = max(parentheses - 1, 0)
            case 0x7B /* { */:
                if let awaiting = awaitingBody, awaiting.parentheses == parentheses {
                    blocks.append(Block(kind: awaiting.kind, parentheses: parentheses))
                    entryBlocks += 1
                    if awaiting.kind.isCode { functionBlocks += 1 }
                    awaitingBody = nil
                } else {
                    blocks.append(Block(kind: nil, parentheses: parentheses))
                }
                parentheses = 0
            case 0x7D /* } */:
                if let block = blocks.popLast() {
                    parentheses = block.parentheses
                    if let kind = block.kind {
                        entryBlocks -= 1
                        if kind.isCode { functionBlocks -= 1 }
                    }
                }
                // The block around it ended before any body came.
                if let awaiting = awaitingBody, awaiting.parentheses >= parentheses { awaitingBody = nil }
            case 0x3B /* ; */:
                if awaitingBody?.parentheses == parentheses { awaitingBody = nil }
            default: break
            }
        }
        return entries
    }

    // MARK: Blocks by indentation

    private static func byIndentation(_ source: OutlineSource, _ patterns: [OutlinePattern]) -> [OutlineEntry] {
        source.matches(of: patterns).map { match in
            let line = source.line(at: match.location)
            return OutlineEntry(title: match.title, kind: match.pattern.kind, line: line, level: source.indent(ofLine: line))
        }
    }

    // MARK: Lists

    private static func flat(
        _ source: OutlineSource, _ patterns: [OutlinePattern], level: (String) -> Int = { _ in 0 }
    ) -> [OutlineEntry] {
        source.matches(of: patterns).map { match in
            OutlineEntry(
                title: match.title, kind: match.pattern.kind, line: source.line(at: match.location),
                level: match.pattern.kind == .mark ? 0 : level(match.title)
            )
        }
    }

    /// The old and the new name of each file in a diff are the same but for a rename.
    private static func changedFiles(_ source: OutlineSource) -> [OutlineEntry] {
        let files = flat(source, Patterns.gitDiff)
        return files.isEmpty ? flat(source, Patterns.diff) : files
    }

    private static func htmlHeadings(_ source: OutlineSource) -> [OutlineEntry] {
        var entries: [OutlineEntry] = []
        Patterns.htmlHeading.forEachMatch(
            in: source.text as String, range: NSRange(location: 0, length: source.text.length)
        ) { match in
            guard !source.isLiteral[match.range.location],
                  let level = Int(source.text.substring(with: match.range(at: 1))) else { return }
            var title = source.title(in: match.range(at: 2))
                .replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
            for (entity, character) in [
                ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&nbsp;", " "), ("&amp;", "&"),
            ] {
                title = title.replacingOccurrences(of: entity, with: character)
            }
            title = OutlineSource.collapsed(title)
            guard !title.isEmpty else { return }
            entries.append(OutlineEntry(title: title, kind: .heading, line: source.line(at: match.range.location), level: level))
        }
        return entries
    }

    // MARK: Data

    /// The keys at the top, and further in the ones that hold others: every key would
    /// be the file over again.
    private static func jsonKeys(_ source: OutlineSource) -> [OutlineEntry] {
        var entries: [OutlineEntry] = []
        /// For each open bracket, whether it's the value of a key that is listed.
        var isKeyed: [Bool] = []
        var keyedBrackets = 0
        var keys = source.tokens.filter { $0.kind == .property }.map(\.range)[...]
        var offset = 0
        var steps = 0
        while offset < source.units.count {
            steps += 1
            if steps & 0xFFFF == 0, Task.isCancelled { return entries }
            if let key = keys.first, key.location <= offset {
                keys = keys.dropFirst()
                guard key.location == offset else { continue }
                offset = NSMaxRange(key)
                // The colon, and the value.
                while offset < source.units.count, OutlineSource.isSpace(source.units[offset]) || source.units[offset] == 0x3A { offset += 1 }
                let holdsOthers = offset < source.units.count && (source.units[offset] == 0x7B || source.units[offset] == 0x5B)
                if holdsOthers || isKeyed.count == 1 {
                    entries.append(OutlineEntry(
                        title: OutlineSource.collapsed(source.title(in: NSRange(location: key.location + 1, length: max(key.length - 2, 0)))),
                        kind: .key, line: source.line(at: key.location), level: keyedBrackets
                    ))
                }
                if holdsOthers {
                    isKeyed.append(true)
                    keyedBrackets += 1
                    offset += 1
                }
                continue
            }
            if !source.isLiteral[offset] {
                switch source.units[offset] {
                case 0x7B, 0x5B: isKeyed.append(false)
                case 0x7D, 0x5D: if isKeyed.popLast() == true { keyedBrackets -= 1 }
                default: break
                }
            }
            offset += 1
        }
        return entries
    }

    /// The same for YAML, where a key that holds others has nothing after its colon.
    private static func yamlKeys(_ source: OutlineSource) -> [OutlineEntry] {
        var entries: [OutlineEntry] = []
        /// The indentation of a key whose text runs over the lines indented under it.
        var blockTextIndent: Int?
        let string = source.text as String
        for line in 1...source.lines.starts.count {
            if Task.isCancelled { return entries }
            let range = source.range(ofLine: line)
            guard let first = (range.location..<NSMaxRange(range)).first(where: { !OutlineSource.isSpace(source.units[$0]) }) else { continue }
            let indent = first - range.location
            if let textIndent = blockTextIndent {
                if indent > textIndent { continue }
                blockTextIndent = nil
            }
            guard !(first > 0 && source.isLiteral[first] && source.isLiteral[first - 1]),
                  let match = Patterns.yamlKey.first(in: string, range: range) else { continue }
            let key = match.range(at: 1)
            let level = key.location - range.location
            let value = source.title(in: match.range(at: 2)).trimmingCharacters(in: .whitespaces)
            let isBlockText = value.hasPrefix("|") || value.hasPrefix(">")
            if isBlockText { blockTextIndent = level }
            let holdsOthers = value.isEmpty || value.hasPrefix("#") || value.hasPrefix("&") && !value.contains(" ")
            guard holdsOthers || level == 0 else { continue }
            let title = OutlineSource.collapsed(source.title(in: key).trimmingCharacters(in: CharacterSet(charactersIn: "\"'")))
            entries.append(OutlineEntry(title: title, kind: .key, line: line, level: level))
        }
        return entries
    }
}

private extension OutlineItem.Kind {
    /// Whether what's inside it is code that runs, whose own properties aren't listed.
    nonisolated var isCode: Bool { self == .function || self == .property }
}

// MARK: - Source

/// A text, and what the scanners ask about it.
nonisolated struct OutlineSource {
    let text: NSString
    let language: SyntaxLanguage
    let units: [unichar]
    let lines: TextLines
    let tokens: [SyntaxToken]
    /// The comments and strings, whose brackets and words aren't code.
    var isLiteral: [Bool]

    init(_ text: NSString, language: SyntaxLanguage) {
        self.text = text
        self.language = language
        var units = [unichar](repeating: 0, count: text.length)
        text.getCharacters(&units, range: NSRange(location: 0, length: text.length))
        self.units = units
        lines = TextLines(units)
        tokens = language.tokenizer.tokenize(text)
        isLiteral = [Bool](repeating: false, count: units.count)
        for token in tokens where token.kind == .comment || token.kind == .string || (token.kind == .property && (language == .json || language == .jsonc)) {
            for unit in token.range.location..<NSMaxRange(token.range) { isLiteral[unit] = true }
        }
    }

    struct Match {
        let pattern: OutlinePattern
        let title: String
        /// Where the name starts.
        let location: Int
    }

    /// What the patterns match, in order; where two find the same name, the first of them does.
    func matches(of patterns: [OutlinePattern]) -> [Match] {
        var found: [Int: Match] = [:]
        let string = text as String
        for pattern in patterns {
            pattern.regex.forEachMatch(in: string, range: NSRange(location: 0, length: text.length)) { match in
                guard let name = (1..<match.numberOfRanges).map({ match.range(at: $0) }).last(where: { $0.location != NSNotFound }),
                      name.length > 0, found[name.location] == nil,
                      // A mark is in a comment, and everything else is outside of them.
                      isLiteral[name.location] == (pattern.kind == .mark) else { return }
                let title = (1..<match.numberOfRanges).compactMap { group in
                    let range = match.range(at: group)
                    return range.location == NSNotFound || range.length == 0 ? nil : self.title(in: range)
                }.joined(separator: pattern.separator)
                let shown = Self.collapsed(title)
                guard !shown.isEmpty, !pattern.excluded.contains(shown) else { return }
                found[name.location] = Match(pattern: pattern, title: shown, location: name.location)
            }
        }
        return found.values.sorted { $0.location < $1.location }
    }

    /// The text of a match that ends up in a title, which may be all of the file, up to more than a title has.
    func title(in range: NSRange) -> String {
        text.substring(with: NSRange(location: range.location, length: min(range.length, 2_000)))
    }

    func line(at offset: Int) -> Int { lines.index(of: offset) + 1 }

    /// A 1-based line, with its line ending.
    func range(ofLine line: Int) -> NSRange {
        let start = lines.starts[line - 1]
        let end = line < lines.starts.count ? lines.starts[line] : units.count
        return NSRange(location: start, length: end - start)
    }

    /// The columns before a line's text, with a tab as four.
    func indent(ofLine line: Int) -> Int {
        var column = 0
        for unit in units[lines.starts[line - 1]...] {
            switch unit {
            case 0x20: column += 1
            case 0x09: column += 4 - column % 4
            default: return column
            }
        }
        return column
    }

    static func isSpace(_ unit: unichar) -> Bool {
        unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D
    }

    /// On one line, and not much longer than there's ever room for.
    static func collapsed(_ title: String) -> String {
        let words = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return words.count > 200 ? words.prefix(200) + "…" : words
    }
}

// MARK: - Patterns

/// A way a language declares something. The pattern's groups, put together, are the
/// title; the last one starts where the name does.
nonisolated struct OutlinePattern: @unchecked Sendable {
    let kind: OutlineItem.Kind
    let regex: NSRegularExpression
    var separator = ""
    /// Only counts directly inside a type: elsewhere the same text is a call.
    var isMember = false
    var isOutsideFunctions = false
    var excluded: Set<String> = []

    init(
        _ kind: OutlineItem.Kind, _ pattern: String, separator: String = "", isMember: Bool = false,
        isOutsideFunctions: Bool = false, excluded: Set<String> = []
    ) {
        self.kind = kind
        // The patterns are fixed and covered by tests; a bad one is a programmer error.
        regex = try! NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
        self.separator = separator
        self.isMember = isMember
        self.isOutsideFunctions = isOutsideFunctions
        self.excluded = excluded
    }

    /// `// MARK: - Title`, as Xcode and VS Code read it, in the languages with `//`.
    static let mark = OutlinePattern(.mark, ##"(?://|/\*)[ \t]*MARK:[ \t]*(?:-[ \t]*)?(\S.*?)[ \t]*(?:\*/)?[ \t\r]*$"##)
    static let hashMark = OutlinePattern(.mark, ##"#[ \t]*MARK:[ \t]*(?:-[ \t]*)?(\S.*?)[ \t\r]*$"##)
}

private nonisolated enum Patterns {
    /// Arguments: parentheses with others at most two deep inside.
    static let arguments = ##"\([^()]*(?:\([^()]*(?:\([^()]*\)[^()]*)*\)[^()]*)*\)"##

    static let swift: [OutlinePattern] = [
        .mark,
        OutlinePattern(.class, ##"\b(?:class|actor)[ \t]+(?!(?:func|var|let|subscript|override|final)\b)([A-Za-z_]\w*)"##),
        OutlinePattern(.struct, ##"\bstruct[ \t]+([A-Za-z_]\w*)"##),
        OutlinePattern(.enum, ##"\benum[ \t]+([A-Za-z_]\w*)"##),
        OutlinePattern(.interface, ##"\bprotocol[ \t]+([A-Za-z_]\w*)"##),
        OutlinePattern(.extension, ##"\bextension[ \t]+([A-Za-z_][\w.]*)"##),
        OutlinePattern(.function, ##"\bfunc[ \t]+(`?[A-Za-z_]\w*`?|[^\s\w(`]+)"##),
        OutlinePattern(.function, ##"^[ \t]*(?:(?:@\w+|[a-z]+)[ \t]+)*(init[?!]?)[ \t]*[(<]"##, isMember: true),
        OutlinePattern(.function, ##"^[ \t]*(?:(?:@\w+|[a-z]+)[ \t]+)*(subscript)[ \t]*[(<]"##, isMember: true),
        OutlinePattern(.function, ##"^[ \t]*(?:(?:@\w+|[a-z]+)[ \t]+)*(deinit)[ \t]*\{"##, isMember: true),
        // Computed ones, which have a body as functions do.
        OutlinePattern(.property, ##"\bvar[ \t]+(`?[A-Za-z_]\w*`?)[ \t]*:[^={}\n]+\{"##, isOutsideFunctions: true),
    ]

    private static let controlWords: Set<String> = [
        "if", "for", "while", "switch", "catch", "return", "function", "with", "do", "else", "await", "super", "new", "typeof",
    ]

    static let javaScript: [OutlinePattern] = [
        .mark,
        OutlinePattern(.class, ##"(?<![.\w$])class[ \t]+(?!extends\b)([A-Za-z_$][\w$]*)"##),
        OutlinePattern(.interface, ##"^[ \t]*(?:export[ \t]+)?(?:default[ \t]+)?(?:declare[ \t]+)?interface[ \t]+([A-Za-z_$][\w$]*)"##),
        OutlinePattern(.struct, ##"^[ \t]*(?:export[ \t]+)?(?:declare[ \t]+)?type[ \t]+([A-Za-z_$][\w$]*)[ \t]*(?:<[^=\n]*>)?[ \t]*="##),
        OutlinePattern(.enum, ##"^[ \t]*(?:export[ \t]+)?(?:declare[ \t]+)?(?:const[ \t]+)?enum[ \t]+([A-Za-z_$][\w$]*)"##),
        OutlinePattern(.namespace, ##"^[ \t]*(?:export[ \t]+)?(?:declare[ \t]+)?(?:namespace|module)[ \t]+([A-Za-z_$][\w$.]*)"##),
        OutlinePattern(.function, ##"(?<![.\w$])function[ \t]*\*?[ \t]*([A-Za-z_$][\w$]*)"##),
        // const name = (…) => …, or = function (…) …
        OutlinePattern(
            .function,
            ##"^[ \t]*(?:export[ \t]+)?(?:const|let|var)[ \t]+([A-Za-z_$][\w$]*)[ \t]*(?::[^=\n]+)?=\s*(?:(?:React\.)?(?:memo|forwardRef|useCallback)\s*(?:<[^()\n]*>)?\(\s*)?(?:async\b[ \t]*)?(?:function\b|(?:<[^()\n]*>[ \t]*)?"##
                + arguments + ##"\s*(?::[^=;{}\n]+)?=>|[A-Za-z_$][\w$]*[ \t]*=>)"##
        ),
        // A class's methods, and the ones assigned as arrow functions.
        OutlinePattern(
            .function,
            ##"^[ \t]*(?:(?:public|private|protected|static|async|get|set|override|readonly|abstract|declare)[ \t]+)*\*?[ \t]*(#?[A-Za-z_$][\w$]*)\??[ \t]*(?:<[^(){}\n]*>)?[ \t]*"##
                + arguments + ##"\s*(?::[^;={}]+)?[{;]"##,
            isMember: true, excluded: controlWords
        ),
        OutlinePattern(
            .function,
            ##"^[ \t]*(?:(?:public|private|protected|static|override|readonly)[ \t]+)*(#?[A-Za-z_$][\w$]*)[ \t]*(?::[^=\n]+)?=[ \t]*(?:async\b[ \t]*)?(?:"##
                + arguments + ##"[ \t]*(?::[^=;{}\n]+)?|[A-Za-z_$][\w$]*[ \t]*)=>"##,
            isMember: true
        ),
    ]

    static let go: [OutlinePattern] = [
        .mark,
        // A method with its receiver's type: (t *Tree) Insert is Tree.Insert.
        OutlinePattern(.function, ##"^func[ \t]+\((?:[\w]+[ \t]+)?\*?(\w+)(?:\[[^\]]*\])?\)[ \t]*([A-Za-z_]\w*)"##, separator: "."),
        OutlinePattern(.function, ##"^func[ \t]+([A-Za-z_]\w*)"##),
        OutlinePattern(.struct, ##"^(?:type)?[ \t]+([A-Za-z_]\w*)(?:\[[^\]\n]*\])?[ \t]+struct\b"##, isOutsideFunctions: true),
        OutlinePattern(.interface, ##"^(?:type)?[ \t]+([A-Za-z_]\w*)(?:\[[^\]\n]*\])?[ \t]+interface\b"##, isOutsideFunctions: true),
        OutlinePattern(.struct, ##"^type[ \t]+([A-Za-z_]\w*)"##),
    ]

    static let rust: [OutlinePattern] = [
        .mark,
        OutlinePattern(.function, ##"\bfn[ \t]+([A-Za-z_]\w*)"##),
        OutlinePattern(.function, ##"\bmacro_rules![ \t]*([A-Za-z_]\w*)"##),
        OutlinePattern(.struct, ##"^[ \t]*(?:pub(?:\([^)\n]*\))?[ \t]+)?(?:struct|union)[ \t]+([A-Za-z_]\w*)"##),
        OutlinePattern(.enum, ##"^[ \t]*(?:pub(?:\([^)\n]*\))?[ \t]+)?enum[ \t]+([A-Za-z_]\w*)"##),
        OutlinePattern(.interface, ##"^[ \t]*(?:pub(?:\([^)\n]*\))?[ \t]+)?(?:unsafe[ \t]+)?trait[ \t]+([A-Za-z_]\w*)"##),
        OutlinePattern(.namespace, ##"^[ \t]*(?:pub(?:\([^)\n]*\))?[ \t]+)?mod[ \t]+([A-Za-z_]\w*)"##),
        // impl Display for Point
        OutlinePattern(.extension, ##"^[ \t]*(?:unsafe[ \t]+)?impl\b[ \t]*(?:<[^{}\n]*?>[ \t]+)?([^\s{<][^{\n]*?)[ \t]*(?:\bwhere\b[^{\n]*)?(?:\{|$)"##),
    ]

    static let kotlin: [OutlinePattern] = [
        .mark,
        OutlinePattern(.enum, ##"\benum[ \t]+class[ \t]+([A-Za-z_]\w*)"##),
        OutlinePattern(.class, ##"(?<![:.\w])class[ \t]+([A-Za-z_]\w*)"##),
        OutlinePattern(.interface, ##"\binterface[ \t]+([A-Za-z_]\w*)"##),
        OutlinePattern(.struct, ##"\bcompanion[ \t]+(object)\b"##),
        OutlinePattern(.struct, ##"\bobject[ \t]+([A-Za-z_]\w*)"##),
        OutlinePattern(.function, ##"\bfun[ \t]+(?:<[^>\n]*>[ \t]*)?((?:[A-Za-z_]\w*(?:<[^>\n]*>)?\??\.)*(?:`[^`\n]+`|[A-Za-z_]\w*))[ \t]*[(<]"##),
    ]

    static let php: [OutlinePattern] = [
        .mark,
        OutlinePattern(.class, ##"(?<![:$>\w])class[ \t]+(?!extends\b|implements\b)([A-Za-z_]\w*)"##),
        OutlinePattern(.interface, ##"^[ \t]*interface[ \t]+([A-Za-z_]\w*)"##),
        OutlinePattern(.extension, ##"^[ \t]*trait[ \t]+([A-Za-z_]\w*)"##),
        OutlinePattern(.enum, ##"^[ \t]*enum[ \t]+([A-Za-z_]\w*)"##),
        OutlinePattern(.function, ##"\bfunction[ \t]+&?[ \t]*([A-Za-z_]\w*)[ \t]*\("##),
    ]

    static let python: [OutlinePattern] = [
        .hashMark,
        OutlinePattern(.class, ##"^[ \t]*class[ \t]+([A-Za-z_]\w*)"##),
        OutlinePattern(.function, ##"^[ \t]*(?:async[ \t]+)?def[ \t]+([A-Za-z_]\w*)"##),
    ]

    static let ruby: [OutlinePattern] = [
        .hashMark,
        OutlinePattern(.class, ##"^[ \t]*class[ \t]+([A-Z][\w:]*)"##),
        OutlinePattern(.namespace, ##"^[ \t]*module[ \t]+([A-Z][\w:]*)"##),
        OutlinePattern(.function, ##"^[ \t]*(?:(?:private|protected|public|private_class_method)[ \t]+)?def[ \t]+((?:self\.|[A-Z]\w*\.)?(?:[A-Za-z_]\w*[?!=]?|[^\s\w(]+))"##),
    ]

    static let shell: [OutlinePattern] = [
        .hashMark,
        OutlinePattern(.function, ##"^[ \t]*(?:function[ \t]+)?([A-Za-z_][\w:.-]*)[ \t]*\([ \t]*\)"##),
        OutlinePattern(.function, ##"^[ \t]*function[ \t]+([A-Za-z_][\w:.-]*)"##),
    ]

    static let toml: [OutlinePattern] = [
        OutlinePattern(.key, ##"^[ \t]*\[\[?[ \t]*([^\]\n]+?)[ \t]*\]\]?[ \t]*(?:[#;].*)?\r?$"##),
    ]

    static let sql: [OutlinePattern] = [
        OutlinePattern(
            .function,
            ##"(?i)\bcreate[ \t\r\n]+(?:or[ \t]+(?:replace|alter)[ \t]+)?(?:function|procedure|trigger)[ \t\r\n]+(?:if[ \t]+not[ \t]+exists[ \t]+)?([\w."`\[\]]+)"##
        ),
        OutlinePattern(
            .table,
            ##"(?i)\bcreate[ \t\r\n]+(?:or[ \t]+replace[ \t]+)?(?:(?:global|local|temp|temporary|unique|unlogged|external|materialized|virtual)[ \t]+)*(?:table|view|index|schema|type|sequence|database)[ \t\r\n]+(?:concurrently[ \t]+)?(?:if[ \t]+not[ \t]+exists[ \t]+)?([\w."`\[\]]+)"##
        ),
    ]

    static let makefile: [OutlinePattern] = [
        .hashMark,
        OutlinePattern(
            .target, ##"^([^\s:#=.][^:#=\n]*?|\.[^:#=\n]*[/%][^:#=\n]*?)[ \t]*::?(?![:=])"##,
            excluded: ["else", "endif", "endef"]
        ),
    ]

    /// A recipe, with its parameters: what comes before a colon that isn't part of a `:=`.
    static let just: [OutlinePattern] = [
        .hashMark,
        OutlinePattern(.target, ##"^@?([A-Za-z_][\w-]*)(?:[ \t]+(?:"[^"\n]*"|'[^'\n]*'|[^:"'\n#])*)?:(?!=)"##),
    ]

    static let dockerfile: [OutlinePattern] = [
        // The stage's name, or else its image.
        OutlinePattern(.target, ##"(?i)^[ \t]*FROM[ \t]+(?:--\S+[ \t]+)*\S+[ \t]+AS[ \t]+(\S+)"##),
        OutlinePattern(.target, ##"(?i)^[ \t]*FROM[ \t]+(?:--\S+[ \t]+)*(\S+)(?![ \t]+AS\b)[ \t\r]*$"##),
    ]

    static let gitDiff: [OutlinePattern] = [
        OutlinePattern(.file, ##"^diff --git "?a/.* "?b/(.+?)"?\r?$"##),
    ]
    static let diff: [OutlinePattern] = [
        OutlinePattern(.file, ##"^--- .*\r?\n\+\+\+ (?:b/)?([^\t\r\n]+)"##),
    ]

    static let htmlHeading = try! NSRegularExpression(
        pattern: ##"<h([1-6])(?:\s[^>]*)?>([\s\S]*?)</h\1\s*>"##, options: [.caseInsensitive]
    )

    static let yamlKey = try! NSRegularExpression(
        pattern: ##"^[ \t]*(?:-[ \t]+)*("(?:\\.|[^"\\\n])*"|'[^'\n]*'|[^\s#:'"\-\[{&*!|>%@`][^#:\n]*?|-[\w][^#:\n]*?)[ \t]*:(?=\s|$)([^\r\n]*)"##
    )
}
