import Foundation

/// Finds the types and functions of the languages that declare them without a word
/// for it (`int area(Shape s) {`), and a style sheet's rules.
///
/// It reads what comes before each brace, and before each semicolon for functions
/// declared without a body, since the statement before: the head of a block. Function
/// bodies and values in braces are passed over whole.
nonisolated struct OutlineStatementScanner {
    private let source: OutlineSource
    private let language: SyntaxLanguage
    /// The text with comments, strings and preprocessor lines blanked out. A style
    /// sheet keeps its strings, which selectors can have.
    private var code: [unichar]
    /// What's longer before a brace or a semicolon is no declaration.
    private static let maxHeadLength = 20_000

    private struct Block {
        enum Content {
            /// Declarations: a type's members, or a namespace's.
            case declarations(typeName: String?)
            /// Code or a value, with nothing in it to list.
            case opaque
        }
        var content: Content
        /// Whether it's an entry itself, which puts what's in it a level down.
        var isEntry: Bool
        var parentheses: Int
        /// The entry of a `typedef struct {`, named after its closing brace.
        var unnamedEntry: Int?
    }

    /// Something found by a pattern of its own rather than from a block's head.
    private struct Landmark {
        enum Kind {
            case mark(String)
            /// An Objective-C `@interface` or `@implementation`, and its `@end`.
            case containerStart(String, OutlineItem.Kind)
            case containerEnd
        }
        var location: Int
        var kind: Kind
    }

    private var isCFamily: Bool { language == .c || language == .cpp || language == .objectiveC }

    init(_ source: OutlineSource) {
        self.source = source
        language = source.language
        code = source.units
        for token in source.tokens where token.kind == .comment || token.kind == .string {
            // A brace or a semicolon in a string isn't the end of a head.
            for offset in token.range.location..<NSMaxRange(token.range)
                where language != .css || token.kind == .comment || Self.isBoundary(code[offset]) { blank(offset) }
        }
        if language != .css, language != .java, language != .dart { blankPreprocessorLines() }
    }

    private static func isBoundary(_ unit: unichar) -> Bool {
        [0x28, 0x29, 0x3B, 0x7B, 0x7D].contains(unit)
    }

    /// Line endings stay, for the patterns that go by lines.
    private mutating func blank(_ offset: Int) {
        if code[offset] != 0x0A, code[offset] != 0x0D { code[offset] = 0x20 }
    }

    private mutating func blankPreprocessorLines() {
        var continues = false
        for line in 1...source.lines.starts.count {
            if line & 0xFFF == 0, Task.isCancelled { return }
            let range = source.range(ofLine: line)
            let first = (range.location..<NSMaxRange(range)).first { !OutlineSource.isSpace(code[$0]) }
            guard let first, continues || code[first] == 0x23 /* # */ else {
                continues = false
                continue
            }
            let last = (first..<NSMaxRange(range)).last { !OutlineSource.isSpace(code[$0]) } ?? first
            continues = code[last] == 0x5C /* \ */
            for offset in first...last { blank(offset) }
        }
    }

    // MARK: Scanning

    mutating func entries() -> [OutlineEntry] {
        let landmarks = takeLandmarks()
        var entries: [OutlineEntry] = []
        var blocks: [Block] = []
        /// How many of the open blocks are entries.
        var entryBlocks = 0
        var parentheses = 0
        var headStart = 0
        var next = 0
        /// Whether it's between an Objective-C `@implementation` and its `@end`.
        var isInContainer = false
        /// The `typedef struct { … }` that the next name is for.
        var awaitingName: Int?

        for offset in code.indices {
            if offset & 0xFFFF == 0, Task.isCancelled { return [] }
            while next < landmarks.count, landmarks[next].location <= offset {
                let landmark = landmarks[next]
                next += 1
                let line = source.line(at: landmark.location)
                switch landmark.kind {
                case .mark(let title):
                    let level = entryBlocks + (isInContainer ? 1 : 0)
                    entries.append(OutlineEntry(title: title, kind: .mark, line: line, level: level))
                case .containerStart(let title, let kind):
                    entries.append(OutlineEntry(title: title, kind: kind, line: line, level: 0))
                    isInContainer = true
                    headStart = offset
                case .containerEnd:
                    isInContainer = false
                    headStart = offset
                }
            }

            let unit = code[offset]
            switch unit {
            case 0x28 /* ( */:
                parentheses += 1
                continue
            case 0x29 /* ) */:
                parentheses = max(parentheses - 1, 0)
                continue
            case 0x7B /* { */, 0x7D /* } */, 0x3B /* ; */: break
            default: continue
            }

            if unit == 0x7D {
                guard let block = blocks.popLast() else {
                    headStart = offset + 1
                    continue
                }
                parentheses = block.parentheses
                if block.isEntry { entryBlocks -= 1 }
                // One among a function's arguments is still part of its head.
                if parentheses == 0 { headStart = offset + 1 }
                awaitingName = block.unnamedEntry
                continue
            }

            // What's around it: only declarations have heads to read.
            var typeName: String?
            var isAmongDeclarations = parentheses == 0
            if let around = blocks.last {
                if case .declarations(let name) = around.content { typeName = name } else { isAmongDeclarations = false }
            }
            guard isAmongDeclarations else {
                if unit == 0x7B {
                    blocks.append(Block(content: .opaque, isEntry: false, parentheses: parentheses))
                    parentheses = 0
                }
                continue
            }

            let headLength = offset - headStart <= Self.maxHeadLength ? offset - headStart : 0
            let head = NSString(characters: Array(code[headStart..<headStart + headLength]), length: headLength)
            let level = entryBlocks + (isInContainer ? 1 : 0)
            if let unnamed = awaitingName {
                awaitingName = nil
                if unit == 0x3B, let name = Heads.nameAfterType.first(in: head as String, range: head.wholeRange) {
                    entries[unnamed].title = head.substring(with: name.range(at: 1))
                }
            }

            let found = declaration(in: head, hasBody: unit == 0x7B, typeName: typeName)
            if let found {
                entries.append(OutlineEntry(
                    title: found.title, kind: found.kind, line: source.line(at: headStart + found.location), level: level
                ))
            }
            if unit == 0x7B {
                var block = Block(content: .opaque, isEntry: found != nil, parentheses: 0)
                if let found {
                    // An enum's cases aren't listed, and only Java's have more after them.
                    if found.kind == .rule || found.kind.hasMembers && (found.kind != .enum || language == .java) {
                        block.content = .declarations(typeName: found.kind == .namespace || found.kind == .rule ? nil : found.title)
                    }
                    if found.title.isEmpty { block.unnamedEntry = entries.count - 1 }
                } else if isCFamily, Heads.transparent.first(in: head as String, range: head.wholeRange) != nil {
                    block.content = .declarations(typeName: nil)
                }
                blocks.append(block)
                if block.isEntry { entryBlocks += 1 }
            }
            headStart = offset + 1
        }
        return entries.filter { !$0.title.isEmpty }
    }

    /// The marks and Objective-C's `@interface` lines, which are blanked out of the code.
    private mutating func takeLandmarks() -> [Landmark] {
        var landmarks = source.matches(of: [.mark]).map {
            Landmark(location: $0.location, kind: .mark($0.title))
        }
        guard isCFamily else { return landmarks }
        // `#pragma mark` isn't in a comment, unlike the other marks.
        let string = source.text as String
        Heads.pragmaMark.forEachMatch(in: string, range: source.text.wholeRange) { match in
            let range = match.range(at: 1)
            guard range.length > 0, !source.isLiteral[range.location] else { return }
            landmarks.append(Landmark(
                location: range.location, kind: .mark(OutlineSource.collapsed(source.title(in: range)))
            ))
        }
        let cleaned = NSString(characters: code, length: code.count)
        for match in Heads.objectiveCContainer.all(in: cleaned as String, range: cleaned.wholeRange) {
            let word = cleaned.substring(with: match.range(at: 1))
            var title = cleaned.substring(with: match.range(at: 2))
            let category = match.range(at: 3)
            if category.location != NSNotFound, category.length > 0 { title += " (\(cleaned.substring(with: category)))" }
            landmarks.append(Landmark(
                location: match.range(at: 2).location, kind: .containerStart(title, word == "protocol" ? .interface : .class)
            ))
            for offset in match.range.location..<NSMaxRange(match.range) { blank(offset) }
        }
        for match in Heads.objectiveCEnd.all(in: cleaned as String, range: cleaned.wholeRange) {
            landmarks.append(Landmark(location: match.range.location, kind: .containerEnd))
            for offset in match.range.location..<NSMaxRange(match.range) { blank(offset) }
        }
        return landmarks.sorted { $0.location < $1.location }
    }

    // MARK: Heads

    private struct Declaration {
        var title: String
        var kind: OutlineItem.Kind
        /// Where its name is in the head.
        var location: Int
    }

    private func declaration(in rawHead: NSString, hasBody: Bool, typeName: String?) -> Declaration? {
        if language == .css {
            let title = OutlineSource.collapsed(rawHead as String)
            guard hasBody, !title.isEmpty,
                  let location = (0..<rawHead.length).first(where: { !OutlineSource.isSpace(rawHead.character(at: $0)) }) else { return nil }
            return Declaration(title: title, kind: .rule, location: location)
        }
        var head = rawHead
        for regex in isCFamily ? Heads.cDecorations : language == .csharp ? Heads.csharpDecorations : Heads.annotations {
            head = Self.blanking(regex, in: head)
        }
        if isCFamily, let method = objectiveCMethod(in: head) { return method }
        if let type = type(in: head, hasBody: hasBody) { return type }
        return function(in: head, hasBody: hasBody, typeName: typeName)
    }

    /// Everything stays where it was, for the locations.
    private static func blanking(_ regex: NSRegularExpression, in head: NSString) -> NSString {
        let matches = regex.all(in: head as String, range: head.wholeRange)
        guard !matches.isEmpty else { return head }
        let result = NSMutableString(string: head)
        for match in matches {
            result.replaceCharacters(in: match.range, with: String(repeating: " ", count: match.range.length))
        }
        return result
    }

    private func type(in head: NSString, hasBody: Bool) -> Declaration? {
        let string = head as String
        if isCFamily, hasBody, let match = Heads.unnamedTypedef.first(in: string, range: head.wholeRange) {
            let kind: OutlineItem.Kind = head.substring(with: match.range(at: 1)) == "enum" ? .enum : .struct
            return Declaration(title: "", kind: kind, location: match.range(at: 1).location)
        }
        let regex: NSRegularExpression
        switch language {
        case .java: regex = Heads.javaType
        case .csharp: regex = Heads.csharpType
        case .dart: regex = Heads.dartType
        default: regex = Heads.cType
        }
        guard let match = regex.first(in: string, range: head.wholeRange) else { return nil }
        let word = head.substring(with: match.range(at: 1))
        // Without a body it's a mention of a type, but for these.
        guard hasBody || language == .csharp && (word.hasPrefix("record") || word == "namespace") else { return nil }
        // `struct point origin(void)` is a function, and `struct point p = {` a value.
        let rest = head.substring(from: NSMaxRange(match.range)) as NSString
        guard Heads.afterTypeName.first(in: rest as String, range: rest.wholeRange) != nil else { return nil }
        let kind: OutlineItem.Kind = switch word.split(whereSeparator: \.isWhitespace).first ?? "" {
        case "struct", "union", "record": .struct
        case "enum": .enum
        case "interface", "@interface", "protocol": .interface
        case "namespace": .namespace
        case "extension", "mixin": .extension
        default: .class
        }
        return Declaration(title: head.substring(with: match.range(at: 2)), kind: kind, location: match.range(at: 2).location)
    }

    /// `- (void)setWidth:(int)width height:(int)height` is setWidth:height:
    private func objectiveCMethod(in head: NSString) -> Declaration? {
        guard let match = Heads.objectiveCMethod.first(in: head as String, range: head.wholeRange) else { return nil }
        let signature = match.range(at: 1)
        let parts = Heads.selectorPart.all(in: head as String, range: signature).map { head.substring(with: $0.range(at: 1)) + ":" }
        let name = head.substring(with: match.range(at: 2))
        return Declaration(title: parts.isEmpty ? name : parts.joined(), kind: .function, location: signature.location)
    }

    private func function(in head: NSString, hasBody: Bool, typeName: String?, from start: Int = 0) -> Declaration? {
        let string = head as String
        let range = NSRange(location: start, length: head.length - start)
        if isCFamily || language == .csharp || language == .dart,
           let match = Heads.operatorName.first(in: string, range: range) {
            let name = match.range(at: 1)
            return Declaration(title: OutlineSource.collapsed(head.substring(with: name)), kind: .function, location: name.location)
        }
        let parenthesis = head.range(of: "(", range: range)
        guard parenthesis.location != NSNotFound else { return nil }
        let beforeRange = NSRange(location: start, length: parenthesis.location - start)
        let before = head.substring(with: beforeRange)
        guard !before.contains("="), before.count(where: { $0 == "<" }) == before.count(where: { $0 == ">" }),
              let match = Heads.nameBeforeArguments.first(in: string, range: beforeRange) else { return nil }
        let nameRange = match.range(at: 1)
        let name = head.substring(with: nameRange)
        guard !Heads.controlWords.contains(name) else { return nil }
        let prefix = head.substring(with: NSRange(location: start, length: nameRange.location - start))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let found = Declaration(title: name, kind: .function, location: nameRange.location)

        if !prefix.isEmpty {
            guard let last = prefix.last, last.isLetter || last.isNumber || "_*&>]?".contains(last),
                  prefix.first?.isLetter == true || "_[<:(".contains(prefix.first ?? " "),
                  !Heads.statementWords.contains(String(prefix.prefix(while: \.isLetter))) else { return nil }
            return found
        }

        // Nothing but a name: a constructor, or a macro before what is being declared.
        let ownName = name.components(separatedBy: "::").last ?? name
        if let typeName {
            let type = typeName.components(separatedBy: "::").last ?? typeName
            if ownName == type || ownName == "~" + type { return found }
            if language == .dart, hasBody || name.hasPrefix(type + ".") { return found }
        } else if hasBody, isCFamily || language == .dart {
            if name.contains("::") { return found }
            if let end = Self.end(ofArgumentsAt: parenthesis.location, in: head) {
                let rest = head.substring(from: end) as NSString
                if Heads.declarationAfterMacro.first(in: rest as String, range: rest.wholeRange) != nil {
                    return function(in: head, hasBody: hasBody, typeName: typeName, from: end)
                }
                // TEST(Suite, Name) and the like say more with their arguments.
                if name.count > 1, name == name.uppercased() {
                    let whole = NSRange(location: nameRange.location, length: end - nameRange.location)
                    return Declaration(
                        title: OutlineSource.collapsed(head.substring(with: whole)), kind: .function, location: nameRange.location
                    )
                }
            }
            return found
        }
        return nil
    }

    private static func end(ofArgumentsAt location: Int, in head: NSString) -> Int? {
        var depth = 0
        for offset in location..<head.length {
            switch head.character(at: offset) {
            case 0x28: depth += 1
            case 0x29:
                depth -= 1
                if depth == 0 { return offset + 1 }
            default: break
            }
        }
        return nil
    }
}

private extension NSString {
    nonisolated var wholeRange: NSRange { NSRange(location: 0, length: length) }
}

// MARK: - Patterns

private nonisolated enum Heads {
    private static func regex(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
        // The patterns are fixed and covered by tests; a bad one is a programmer error.
        try! NSRegularExpression(pattern: pattern, options: options)
    }

    static let pragmaMark = regex(##"^[ \t]*#[ \t]*pragma[ \t]+mark[ \t]+(?:-[ \t]*)?(\S.*?)[ \t\r]*$"##, [.anchorsMatchLines])

    /// What can come before a declaration without being part of its name or type.
    static let cDecorations = [
        regex(##"\btemplate\s*<[^<>]*(?:<[^<>]*>[^<>]*)*>"##),
        regex(##"\b(?:(?:public|private|protected|signals)(?:\s+(?:slots|Q_SLOTS))?|Q_SIGNALS)\s*:(?!:)"##),
        regex(##"\b(?:__attribute__|__declspec|alignas)\s*\((?:[^()]|\([^()]*\))*\)|\[\[[^\]]*\]\]"##),
    ]
    static let csharpDecorations = [regex(##"^\s*(?:\[(?:[^\[\]]|\[[^\[\]]*\])*\]\s*)+"##)]
    static let annotations = [regex(##"@(?!interface\b)[\w.]+(?:\s*\([^()]*(?:\([^()]*\)[^()]*)*\))?"##)]

    /// `extern "C" {`, with its string blanked out, and a namespace without a name.
    static let transparent = regex(##"^\s*(?:extern|(?:inline\s+)?namespace)\s*$"##)
    static let unnamedTypedef = regex(##"^\s*typedef\s+(struct|union|enum)\s*$"##)
    static let nameAfterType = regex(##"^\s*\**\s*([A-Za-z_]\w*)\s*(?:,[^;]*)?$"##)

    private static func type(_ words: String, name: String = ##"[A-Za-z_]\w*"##) -> NSRegularExpression {
        // A macro such as FOO_EXPORT can come before the name.
        regex(##"(?<![\w<,@])(\##(words))\s+(?:[A-Z][A-Z0-9_]*\s+(?=[A-Za-z_]))?(?!(?:extends|implements|final|with|on|where)\b)(\##(name))"##)
    }
    static let cType = type(##"class|struct|union|enum(?:\s+(?:class|struct))?|namespace"##, name: ##"[A-Za-z_]\w*(?:::[A-Za-z_]\w*)*"##)
    static let javaType = type(##"class|enum|interface|@interface|record"##)
    static let csharpType = type(##"class|struct|enum|interface|record(?:\s+(?:class|struct))?|namespace"##, name: ##"[A-Za-z_][\w.]*"##)
    static let dartType = type(##"class|enum|mixin(?:\s+class)?|extension(?:\s+type)?"##)
    /// What comes between a type's name and its body.
    static let afterTypeName = regex(##"^\s*(?:$|[:<(]|(?:extends|implements|final|sealed|abstract|permits|with|on|where)\b)"##)

    static let objectiveCContainer = regex(
        ##"^[ \t]*@(interface|implementation|protocol)[ \t]+([A-Za-z_]\w*)(?![ \t]*[;,\w])[ \t]*(?:<[^>{}\n]*>)?[ \t]*(?:\([ \t]*(\w*)[ \t]*\))?[^\n;{]*"##,
        [.anchorsMatchLines]
    )
    static let objectiveCEnd = regex(##"^[ \t]*@end\b"##, [.anchorsMatchLines])
    /// Everything since the last semicolon or brace: `@optional` can come first.
    static let objectiveCMethod = regex(
        ##"(?:^|[\n\r])[ \t]*[-+][ \t]*\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\)\s*(([A-Za-z_]\w*)[\s\S]*)$"##
    )
    static let selectorPart = regex(##"([A-Za-z_]\w*)\s*:\s*(?=\()"##)

    static let operatorName = regex(##"((?:[A-Za-z_]\w*(?:<[^<>()]*>)?::)*\boperator\s*(?:\(\s*\)|[^\s\w(]+|[A-Za-z_][\w:<>]*[\s*&]*))\s*\("##)
    static let nameBeforeArguments = regex(##"((?:[A-Za-z_]\w*(?:<[^<>()]*>)?(?:::|\.))*~?[A-Za-z_]\w*)\s*(?:<[^()]*>)?\s*$"##)
    /// After a macro's arguments, another name with arguments: `MODULE_LICENSE("GPL") static int init(void)`.
    static let declarationAfterMacro = regex(
        ##"^\s*(?!(?:const|noexcept|override|final|throw|throws|requires|async|sync|volatile)\b)[A-Za-z_][\w\s*&:<>,]*\("##
    )

    static let controlWords: Set<String> = [
        "if", "for", "while", "switch", "catch", "return", "else", "do", "synchronized", "lock", "using", "fixed",
        "foreach", "sizeof", "defined", "assert", "super", "this", "new", "throw", "when", "where", "decltype", "static_assert",
    ]
    /// Words that begin a statement, or an expression, rather than a declaration.
    static let statementWords: Set<String> = [
        "return", "new", "throw", "else", "case", "goto", "delete", "typedef", "using", "await", "yield", "assert",
        "import", "export", "package", "library", "part",
    ]
}
