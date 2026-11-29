import Foundation

/// What a language's text looks like to the line counter: where comments start and end, and which strings can hide
/// a comment marker.
nonisolated struct Syntax: Sendable {
    struct Delimiter: Sendable {
        let open: [UInt8]
        let close: [UInt8]
        /// A backslash hides the next byte.
        let escapes: Bool
        /// The string goes on past the end of the line (`"""`, a shell string); otherwise the line ends it.
        let multiline: Bool

        init(_ open: String, _ close: String? = nil, escapes: Bool = true, multiline: Bool = false) {
            self.open = Array(open.utf8)
            self.close = Array((close ?? open).utf8)
            self.escapes = escapes
            self.multiline = multiline
        }
    }

    struct Block: Sendable {
        let open: [UInt8]
        let close: [UInt8]
    }

    var lineComments: [[UInt8]] = []
    var blocks: [Block] = []
    /// `/* /* */ */` is one comment, as in Swift and Rust.
    var nestedBlocks = false
    var strings: [Delimiter] = []
    /// `'x'` and `'\n'` are strings, while a lone `'` (a lifetime, a digit separator) is not.
    var charLiterals = false
    /// Markdown and plain text: every non-blank line is a comment.
    var prose = false
    /// The bytes that can start something here; every other non-blank byte is plain code.
    let triggers: [Bool]

    init(line: [String] = [], block: [(String, String)] = [], nested: Bool = false, strings: [Delimiter] = [],
         charLiterals: Bool = false, prose: Bool = false) {
        lineComments = line.map { Array($0.utf8) }
        blocks = block.map { Block(open: Array($0.0.utf8), close: Array($0.1.utf8)) }
        nestedBlocks = nested
        self.strings = strings
        self.charLiterals = charLiterals
        self.prose = prose
        var table = [Bool](repeating: false, count: 256)
        for marker in lineComments { table[Int(marker[0])] = true }
        for block in blocks { table[Int(block.open[0])] = true }
        for delimiter in strings { table[Int(delimiter.open[0])] = true }
        if charLiterals { table[Int(UInt8(ascii: "'"))] = true }
        // A backslash is checked in code too: tokei skips `\\` and an escaped quote there as well as in a string.
        if !strings.isEmpty { table[Int(UInt8(ascii: "\\"))] = true }
        triggers = table
    }
}

/// Counts lines the way tokei does, rule for rule (found by running tokei 15 on probe files), so the two tables agree.
/// A line is blank (whitespace only, and not inside a string, where it is code), a comment, or code. It is a comment
/// when it
/// - begins inside a block comment, whatever follows the `*/`; or
/// - begins (after spaces) with a line comment marker and does not end inside a string; or
/// - begins with a block comment opener and either ends inside a block comment or ends exactly at a closing `*/`
///   or quote.
/// Every other line is code. So `x /* a */` and `/* a */ x` are code, `/* a */` is a comment, and a line inside a
/// string is code even if it reads `// like a comment`.
nonisolated enum LineClassifier {
    private enum State {
        case normal
        case block(index: Int, depth: Int)
        case string(index: Int)

        var isNormal: Bool {
            if case .normal = self { true } else { false }
        }

        var isBlock: Bool {
            if case .block = self { true } else { false }
        }

        var isString: Bool {
            if case .string = self { true } else { false }
        }
    }

    static func count(_ bytes: UnsafeBufferPointer<UInt8>, syntax: Syntax) -> LineCounts {
        var counts = LineCounts()
        var state = State.normal
        let count = bytes.count
        var start = 0
        while start < count {
            var end = start
            while end < count, bytes[end] != 10 { end += 1 }
            counts.lines += 1
            if syntax.prose || state.isNormal, isBlank(bytes, start, end) {
                counts.blanks += 1
            } else if syntax.prose || isComment(bytes, start, end, syntax, &state) {
                counts.comments += 1
            } else {
                counts.code += 1
            }
            start = end + 1
        }
        return counts
    }

    private static func isSpace(_ byte: UInt8) -> Bool {
        byte == 32 || (byte >= 9 && byte <= 13)
    }

    private static func isBlank(_ bytes: UnsafeBufferPointer<UInt8>, _ start: Int, _ end: Int) -> Bool {
        var i = start
        while i < end { if !isSpace(bytes[i]) { return false }; i += 1 }
        return true
    }

    private static func has(_ marker: [UInt8], _ bytes: UnsafeBufferPointer<UInt8>, _ i: Int, _ end: Int) -> Bool {
        guard i + marker.count <= end else { return false }
        for k in 0..<marker.count where bytes[i + k] != marker[k] { return false }
        return true
    }

    /// Scans one line, moves `state` past it, and says whether tokei calls the line a comment.
    private static func isComment(_ bytes: UnsafeBufferPointer<UInt8>, _ start: Int, _ end: Int, _ syntax: Syntax,
                                  _ state: inout State) -> Bool {
        let beganInBlock = state.isBlock
        var first = start
        while first < end, isSpace(bytes[first]) { first += 1 }
        var last = end
        while last > first, isSpace(bytes[last - 1]) { last -= 1 }
        let startsWithLineComment = syntax.lineComments.contains { has($0, bytes, first, last) }
        let startsWithBlock = syntax.blocks.contains { has($0.open, bytes, first, last) }
        // Where the last closing `*/` or quote ended; it ends the line when nothing but spaces follows.
        var lastClose = -1

        var i = start
        scanning: while i < last {
            switch state {
            case .block(let index, let depth):
                let block = syntax.blocks[index]
                if syntax.nestedBlocks, has(block.open, bytes, i, last) {
                    state = .block(index: index, depth: depth + 1)
                    i += block.open.count
                } else if has(block.close, bytes, i, last) {
                    state = depth == 1 ? .normal : .block(index: index, depth: depth - 1)
                    i += block.close.count
                    lastClose = i
                } else {
                    i += 1
                }
            case .string(let index):
                let delimiter = syntax.strings[index]
                if delimiter.escapes, bytes[i] == UInt8(ascii: "\\") {
                    i = min(i + 2, last)
                } else if has(delimiter.close, bytes, i, last) {
                    state = .normal
                    i += delimiter.close.count
                    lastClose = i
                } else {
                    i += 1
                }
            case .normal:
                let byte = bytes[i]
                guard syntax.triggers[Int(byte)] else { i += 1; continue }
                if byte == UInt8(ascii: "\\"), i + 1 < last,
                   bytes[i + 1] == byte || syntax.strings.contains(where: { $0.open[0] == bytes[i + 1] }) {
                    i += 2
                    continue
                }
                for marker in syntax.lineComments where has(marker, bytes, i, last) { break scanning }
                for (index, block) in syntax.blocks.enumerated() where has(block.open, bytes, i, last) {
                    state = .block(index: index, depth: 1)
                    i += block.open.count
                    continue scanning
                }
                for (index, delimiter) in syntax.strings.enumerated() where has(delimiter.open, bytes, i, last) {
                    state = .string(index: index)
                    i += delimiter.open.count
                    continue scanning
                }
                i += syntax.charLiterals && byte == UInt8(ascii: "'") ? charLiteralLength(bytes, i, last) : 1
            }
        }
        if case .string(let index) = state, !syntax.strings[index].multiline { state = .normal }

        if beganInBlock { return true }
        if startsWithLineComment { return !state.isString }
        return startsWithBlock && (state.isBlock || lastClose == last)
    }

    /// The length of a character literal at `i` (`'a'`, `'\n'`, `'é'`), or 1 when the quote starts none.
    private static func charLiteralLength(_ bytes: UnsafeBufferPointer<UInt8>, _ i: Int, _ end: Int) -> Int {
        var j = i + 1
        guard j < end else { return 1 }
        if bytes[j] == UInt8(ascii: "\\") {
            j += 2
            while j < end, j - i <= 12, bytes[j] != UInt8(ascii: "'") { j += 1 }
        } else {
            j += 1
            while j < end, bytes[j] & 0xC0 == 0x80 { j += 1 }
        }
        return j < end && bytes[j] == UInt8(ascii: "'") ? j + 1 - i : 1
    }
}
