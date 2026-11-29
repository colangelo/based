import Foundation

/// Justfiles (casey/just), ported from the TextMate grammar of nefrob/vscode-just (MIT, `syntaxes/just.tmLanguage.yml`).
///
/// A `SyntaxGrammar` colors what a pattern can see on its own: settings, assignments, aliases, imports and modules,
/// builtins and constants, comments, strings and backticks. A pass over the lines then adds what needs context:
/// a recipe header's prefix, name, parameters and dependencies, attribute names, the `@` and `-` that start a body
/// line (not a continued one), escapes in double-quoted strings, and `{{ … }}` interpolation, whose expression is
/// colored like one.
nonisolated struct JustTokenizer: SyntaxTokenizer {
    static let shared = JustTokenizer()

    private static let builtinFunctions = """
        arch num_cpus os os_family shell env_var env_var_or_default env is_dependency invocation_directory \
        invocation_dir invocation_directory_native invocation_dir_native justfile justfile_directory justfile_dir \
        just_executable just_pid source_file source_directory source_dir module_file module_directory module_dir \
        append prepend encode_uri_component quote replace replace_regex trim trim_end trim_end_match \
        trim_end_matches trim_start trim_start_match trim_start_matches capitalize kebabcase lowercamelcase \
        lowercase shoutykebabcase shoutysnakecase snakecase titlecase uppercamelcase uppercase absolute_path blake3 \
        blake3_file canonicalize extension file_name file_stem parent_directory parent_dir without_extension clean \
        join path_exists error assert sha256 sha256_file uuid choose datetime datetime_utc semver_matches style \
        cache_directory cache_dir config_directory config_dir config_local_directory config_local_dir \
        data_directory data_dir data_local_directory data_local_dir executable_directory executable_dir \
        home_directory home_dir which require read
        """
    private static let constants = """
        HEX HEXLOWER HEXUPPER PATH_SEP PATH_VAR_SEP CLEAR NORMAL BOLD ITALIC UNDERLINE INVERT HIDE STRIKETHROUGH \
        BLACK RED GREEN YELLOW BLUE MAGENTA CYAN WHITE BG_BLACK BG_RED BG_GREEN BG_YELLOW BG_BLUE BG_MAGENTA \
        BG_CYAN BG_WHITE true false
        """

    private static func words(_ list: String) -> String {
        "\\b(?:" + list.split(separator: " ").joined(separator: "|") + ")\\b"
    }

    /// Strings as just reads them: indented (triple) forms first, then plain ones, and backticks.
    private static let stringSpans = [
        SyntaxPattern(.string, ##""""[\s\S]*?(?:"""|\z)"##),
        SyntaxPattern(.string, ##"'''[\s\S]*?(?:'''|\z)"##),
        SyntaxPattern(.string, ##"```[\s\S]*?(?:```|\z)"##),
        SyntaxPattern(.string, ##""(?:\\.|[^"\\\n])*""##),
        SyntaxPattern(.string, ##"'[^'\n]*'"##),
        SyntaxPattern(.string, ##"`[^`\n]*`"##),
    ]

    private static let valueRules = [
        SyntaxPattern(.number, ##"(?<![A-Za-z_\-\w.])(?:\.\d+|\d+\.\d+|\d+\.|[1-9]\d*|0)(?![\w.])"##),
        SyntaxPattern(.number, words(constants)),
        SyntaxPattern(.keyword, words("if else")),
        SyntaxPattern(.function, words(builtinFunctions)),
        // `f"…"` (format) and `x"…"` (shell-expanded) strings.
        SyntaxPattern(.number, ##"(?<![\w-])[fx](?=["'])"##),
    ]

    private let base = SyntaxGrammar(
        rules: valueRules + [
            // Shell variables in recipe bodies.
            SyntaxPattern(.variable, ##"\$\{[^}\n]*\}|\$[A-Za-z_]\w*"##),
            SyntaxPattern(.keyword, ##"^(?:alias|export|unexport|import\??|mod\??|set)(?=[ \t])"##),
            SyntaxPattern(.variable, ##"^(?:export[ \t]+)?([A-Za-z_][\w-]*)[ \t]*:="##, group: 1),
            SyntaxPattern(.variable, ##"^(?:unexport|set)[ \t]+([A-Za-z_][\w-]*)"##, group: 1),
            SyntaxPattern(.variable, ##"^mod\??[ \t]+([A-Za-z_][\w-]*)"##, group: 1),
            SyntaxPattern(.variable, ##"^alias[ \t]+([A-Za-z_][\w-]*)"##, group: 1),
            SyntaxPattern(.function, ##"^alias[ \t]+[A-Za-z_][\w-]*[ \t]*:=[ \t]*([A-Za-z_][\w-]*)"##, group: 1),
        ],
        spans: [
            // A recipe's shebang, then comments; vscode-just colors both as comments.
            SyntaxPattern(.comment, ##"^[ \t]+#!.*"##),
            SyntaxPattern(.comment, ##"#(?!!).*"##),
        ] + stringSpans
    )

    /// What sits inside `{{ … }}` and a dependency's `( … )`.
    private let expression = SyntaxGrammar(
        rules: [SyntaxPattern(.variable, ##"[A-Za-z_][\w-]*"##)] + valueRules,
        spans: stringSpans
    )

    private let header = try! NSRegularExpression(
        pattern: ##"^(@_|_@|@|_)?([A-Za-z][\w-]*)(?:[ \t]+([^:\n]*?))?[ \t]*:(?!=)([^\n]*)$"##,
        options: [.anchorsMatchLines]
    )
    private let reserved = try! NSRegularExpression(pattern: ##"^(?:alias|export|unexport|import|mod|set)\??[ \t]"##)
    private let attributeName = try! NSRegularExpression(pattern: ##"(?:^\[|,)[ \t]*([A-Za-z][\w-]*)"##)
    private let interpolation = try! NSRegularExpression(pattern: ##"(?<!\{)\{\{(?!\{)(.*?)\}\}"##)
    private let escape = try! NSRegularExpression(pattern: ##"\\(?:u\{[0-9A-Fa-f]{1,6}\}|.)"##)

    func tokenize(_ text: NSString) -> [SyntaxToken] {
        var tokens = base.tokenize(text)
        let full = NSRange(location: 0, length: text.length)

        // Escapes inside double-quoted strings (not raw '…' ones).
        for token in tokens where token.kind == .string && text.character(at: token.range.location) == 0x22 {
            escape.enumerateMatches(in: text as String, range: token.range) { match, _, _ in
                if let match { tokens.append(SyntaxToken(range: match.range, kind: .number)) }
            }
        }

        var continued = false
        text.enumerateSubstrings(in: full, options: [.byLines, .substringNotRequired]) { _, line, _, _ in
            defer { continued = line.length > 0 && text.character(at: NSMaxRange(line) - 1) == 0x5C }   // `\`
            guard line.length > 0 else { return }
            let first = text.character(at: line.location)
            if first == 0x20 || first == 0x09 {
                if !continued { tokens += bodyPrefix(text, line) }
            } else if first == 0x5B {   // `[`
                attributeName.enumerateMatches(in: text as String, range: line) { match, _, _ in
                    if let range = match?.range(at: 1) { tokens.append(SyntaxToken(range: range, kind: .attribute)) }
                }
            } else if reserved.firstMatch(in: text as String, range: line) == nil,
                      let match = header.firstMatch(in: text as String, range: line) {
                tokens += recipeHeader(text, match)
            }
        }

        // `{{ expression }}`, everywhere: just substitutes it inside quotes and `#` lines of a body too.
        interpolation.enumerateMatches(in: text as String, range: full) { match, _, _ in
            guard let match else { return }
            let inner = match.range(at: 1)
            tokens.append(SyntaxToken(range: NSRange(location: match.range.location, length: 2), kind: .preprocessor))
            tokens.append(SyntaxToken(range: NSRange(location: NSMaxRange(match.range) - 2, length: 2), kind: .preprocessor))
            tokens += self.expressionTokens(text, inner, base: .variable)
        }
        return tokens
    }

    /// The `@` (quiet) and `-` (keep going on error) a body line starts with.
    private func bodyPrefix(_ text: NSString, _ line: NSRange) -> [SyntaxToken] {
        var index = line.location
        while index < NSMaxRange(line), [0x20, 0x09].contains(text.character(at: index)) { index += 1 }
        var tokens: [SyntaxToken] = []
        while index < NSMaxRange(line), [0x40, 0x2D].contains(text.character(at: index)), tokens.count < 2 {
            tokens.append(SyntaxToken(range: NSRange(location: index, length: 1), kind: .keyword))
            index += 1
        }
        return tokens
    }

    /// `@_name +args='x' $env: dep (other "a") && after`
    private func recipeHeader(_ text: NSString, _ match: NSTextCheckingResult) -> [SyntaxToken] {
        var tokens: [SyntaxToken] = []
        if match.range(at: 1).location != NSNotFound {
            tokens.append(SyntaxToken(range: match.range(at: 1), kind: .keyword))
        }
        tokens.append(SyntaxToken(range: match.range(at: 2), kind: .function))
        if match.range(at: 3).location != NSNotFound {
            tokens += parameters(text, match.range(at: 3))
        }
        tokens += dependencies(text, match.range(at: 4))
        return tokens
    }

    private func parameters(_ text: NSString, _ range: NSRange) -> [SyntaxToken] {
        var tokens: [SyntaxToken] = []
        var index = range.location
        let end = NSMaxRange(range)
        while index < end {
            let c = text.character(at: index)
            if c == 0x2B || c == 0x2A || c == 0x24 {   // `+` `*` `$`
                tokens.append(SyntaxToken(range: NSRange(location: index, length: 1), kind: .keyword))
                index += 1
            } else if Self.isIdentifierStart(c) {
                let start = index
                while index < end, Self.isIdentifier(text.character(at: index)) { index += 1 }
                tokens.append(SyntaxToken(range: NSRange(location: start, length: index - start), kind: .variable))
            } else if c == 0x3D {   // `=` and a default: a string, a backtick, `( … )` or a name
                index += 1
                let start = index
                index = Self.skipValue(text, from: index, to: end)
                tokens += expressionTokens(text, NSRange(location: start, length: index - start), base: nil)
            } else {
                index += 1
            }
        }
        return tokens
    }

    private func dependencies(_ text: NSString, _ range: NSRange) -> [SyntaxToken] {
        var tokens: [SyntaxToken] = []
        var index = range.location
        let end = NSMaxRange(range)
        while index < end {
            let c = text.character(at: index)
            if c == 0x23 { break }   // `#` a comment
            if Self.isIdentifierStart(c) {
                let start = index
                while index < end, Self.isIdentifier(text.character(at: index)) { index += 1 }
                tokens.append(SyntaxToken(range: NSRange(location: start, length: index - start), kind: .function))
            } else if c == 0x28 {   // `(dep args)`
                let close = Self.skipValue(text, from: index, to: end)
                var nameEnd = index + 1
                while nameEnd < close, [0x20, 0x09].contains(text.character(at: nameEnd)) { nameEnd += 1 }
                let nameStart = nameEnd
                while nameEnd < close, Self.isIdentifier(text.character(at: nameEnd)) { nameEnd += 1 }
                if nameEnd > nameStart {
                    tokens.append(SyntaxToken(range: NSRange(location: nameStart, length: nameEnd - nameStart), kind: .function))
                }
                tokens += expressionTokens(text, NSRange(location: nameEnd, length: max(0, close - nameEnd)), base: nil)
                index = close
            } else if c == 0x26, index + 1 < end, text.character(at: index + 1) == 0x26 {   // `&&`
                tokens.append(SyntaxToken(range: NSRange(location: index, length: 2), kind: .keyword))
                index += 2
            } else {
                index += 1
            }
        }
        return tokens
    }

    /// The expression grammar over `range`, shifted into place; `base` colors the whole range first.
    private func expressionTokens(_ text: NSString, _ range: NSRange, base: TokenKind?) -> [SyntaxToken] {
        guard range.length > 0 else { return [] }
        var tokens: [SyntaxToken] = []
        if let base { tokens.append(SyntaxToken(range: range, kind: base)) }
        for token in expression.tokenize(text.substring(with: range) as NSString) {
            tokens.append(SyntaxToken(range: NSRange(location: token.range.location + range.location, length: token.range.length), kind: token.kind))
        }
        return tokens
    }

    /// Past one default value or parenthesized group: quotes and nested parentheses are skipped whole.
    private static func skipValue(_ text: NSString, from start: Int, to end: Int) -> Int {
        var index = start
        var depth = 0
        while index < end {
            let c = text.character(at: index)
            switch c {
            case 0x22, 0x27, 0x60:   // `"` `'` `` ` ``
                index += 1
                while index < end, text.character(at: index) != c {
                    if c == 0x22, text.character(at: index) == 0x5C { index += 1 }
                    index += 1
                }
                index += 1
                if depth == 0 { return min(index, end) }
                continue
            case 0x28: depth += 1
            case 0x29:
                depth -= 1
                if depth <= 0 { return min(index + 1, end) }
            case 0x20 where depth == 0, 0x09 where depth == 0:
                return index
            default: break
            }
            index += 1
        }
        return min(index, end)
    }

    private static func isIdentifierStart(_ c: unichar) -> Bool {
        (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F
    }

    private static func isIdentifier(_ c: unichar) -> Bool {
        isIdentifierStart(c) || (c >= 0x30 && c <= 0x39) || c == 0x2D
    }
}
