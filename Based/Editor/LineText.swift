import Foundation

/// The rules the editor's line commands read a line by. Plain Foundation, so the logic suite checks them offscreen.
nonisolated enum LineText {
    /// Whether `lineRange` ends a line at `character`: LF, CR, U+0085, U+2028 or U+2029.
    static func isLineBreak(_ character: unichar) -> Bool {
        character == 0x0A || character == 0x0D || character == 0x85 || character == 0x2028 || character == 0x2029
    }

    /// Longest stretch of a line read for a column. Past it a column is the UTF-16 offset into the line, so a
    /// minified line of megabytes doesn't make every arrow press read all of it.
    static let columnScanLimit = 10_000

    /// Columns from `lineStart` to `offset` in `text`, with tabs expanded to stops every `tabWidth`. One column
    /// for each character, so an emoji or a letter with a combining accent is one, as it shows.
    static func column(of offset: Int, lineStart: Int, in text: NSString, tabWidth: Int) -> Int {
        let end = min(offset, text.length)
        guard end - lineStart <= columnScanLimit else { return end - lineStart }
        var column = 0
        var index = lineStart
        while index < end {
            column += text.character(at: index) == 0x09 ? tabWidth - column % tabWidth : 1
            index = NSMaxRange(text.rangeOfComposedCharacterSequence(at: index))
        }
        return column
    }

    /// The inverse of `column(of:lineStart:in:tabWidth:)`: the offset `column` columns into the line from
    /// `lineStart` to `contentsEnd`, or `contentsEnd` if the line is shorter. It never lands inside a character.
    static func location(ofColumn column: Int, lineStart: Int, contentsEnd: Int, in text: NSString, tabWidth: Int) -> Int {
        var current = 0
        var index = lineStart
        while index < contentsEnd, current < column {
            guard index - lineStart < columnScanLimit else {
                // Where `column(of:)` stops reading, a column is a UTF-16 offset.
                let target = min(max(lineStart + column, index), contentsEnd)
                return target < contentsEnd ? text.rangeOfComposedCharacterSequence(at: target).location : target
            }
            current += text.character(at: index) == 0x09 ? tabWidth - current % tabWidth : 1
            index = NSMaxRange(text.rangeOfComposedCharacterSequence(at: index))
        }
        return index
    }

    /// The languages where a line ending in `:` opens a block. They read `#` and quotes differently.
    enum ColonBlockSyntax {
        /// Every `#` outside a string starts a comment; `\` escapes in both quotes.
        case python
        /// A `#` starts a comment at the line's start or after a space. A quote opens a string only where a scalar
        /// starts, so the `'` in `it's here:` is a letter; `\` escapes only in double quotes.
        case yaml
    }

    /// Whether the `:` that ends `line` (the text before the caret) opens an indented block. Not in a comment or a
    /// string, nor inside an open bracket: `{"a":` and `x[1:` stay level.
    static func colonOpensBlock(in line: String, _ syntax: ColonBlockSyntax) -> Bool {
        var depth = 0
        var quote: Character?
        var isEscaped = false
        var previous: Character = " "
        // The last character outside spaces and strings; `nil` at the line's start.
        var lastMark: Character?
        for character in line {
            defer {
                previous = character
                if quote == nil, character != " ", character != "\t" { lastMark = character }
            }
            if let open = quote {
                if isEscaped {
                    isEscaped = false
                } else if character == "\\", syntax == .python || open == "\"" {
                    isEscaped = true
                } else if character == open {
                    quote = nil
                }
                continue
            }
            let isSpaced = previous == " " || previous == "\t"
            switch character {
            case "\"", "'":
                if syntax == .python || startsYAMLScalar(isSpaced: isSpaced, previous: previous, lastMark: lastMark) {
                    quote = character
                }
            case "#" where syntax == .python || isSpaced: return false
            case "(", "[", "{": depth += 1
            case ")", "]", "}": depth -= 1
            default: break
            }
        }
        return quote == nil && depth <= 0
    }

    /// Whether a YAML scalar can start here: right after `[`, `{` or `,`, or after a space that follows the line's
    /// start or an indicator (`key: `, `- `, `? `).
    private static func startsYAMLScalar(isSpaced: Bool, previous: Character, lastMark: Character?) -> Bool {
        if "[{,".contains(previous) { return true }
        guard isSpaced else { return false }
        guard let lastMark else { return true }
        return ":-?,[{".contains(lastMark)
    }

    /// Whether `body`, a line without its indentation and trailing spaces, is one block comment from `open` to
    /// `close`. `/*/` only overlaps the two, and `/* a */ b /* c */` is two comments with code between.
    static func isBlockComment(_ body: String, open: String, close: String) -> Bool {
        guard body.count >= open.count + close.count, body.hasPrefix(open), body.hasSuffix(close) else { return false }
        return !body.dropFirst(open.count).dropLast(close.count).contains(close)
    }

    /// One replacement of an edit: `range` of the text before it, and the length of what was put there. An edit
    /// is a list of them in the text's order, none over another.
    struct Replacement: Equatable {
        let range: NSRange
        let length: Int
    }

    /// `selection` after `edit`, beside the same text: each end moves by what was put in or taken out before it.
    /// One inside a replaced range keeps its offset into the new text, as far as that goes.
    static func moved(_ selection: NSRange, through edit: [Replacement]) -> NSRange {
        func moved(_ position: Int) -> Int {
            var shift = 0
            for replacement in edit {
                let range = replacement.range
                if position <= range.location { break }
                if position < NSMaxRange(range) {
                    return range.location + shift + min(position - range.location, replacement.length)
                }
                shift += replacement.length - range.length
            }
            return position + shift
        }
        let start = moved(selection.location)
        return NSRange(location: start, length: max(moved(NSMaxRange(selection)) - start, 0))
    }

    /// A line to find again after a change made elsewhere: where it starts, and its text with that of the lines after
    /// it, each with its line break.
    struct Landmark: Equatable {
        var offset: Int
        let lines: [String]

        init(offset: Int, in text: NSString, lineCount: Int = 20) {
            self.offset = offset
            var lines: [String] = []
            var next = offset
            while lines.count < lineCount, next < text.length {
                let range = text.lineRange(for: NSRange(location: next, length: 0))
                // Not the megabyte of a minified file.
                guard range.length <= 2_000 else { break }
                lines.append(text.substring(with: range))
                next = NSMaxRange(range)
            }
            self.lines = lines
        }

        /// Where the line starts in `text`, which has `length` units in place of `range` of the text before. A change
        /// above it moves it along, one below leaves it. One around it, as when a program changed a file in several
        /// places at once, has it looked for by its text, or by that of the lines after it if it's gone.
        func offset(replacing range: NSRange, with length: Int, in text: NSString) -> Int {
            if offset >= NSMaxRange(range) { return offset + length - range.length }
            if offset <= range.location { return offset }
            let changed = NSRange(location: range.location, length: min(length, text.length - range.location))
            let searched = text.lineRange(for: changed)
            var expected = offset
            for index in lines.indices {
                // Three lines together: one alone may be a brace, or empty.
                let wanted = lines[index..<min(index + 3, lines.count)].joined()
                if wanted.contains(where: { $0.isLetter || $0.isNumber }),
                   let found = Self.nearest(wanted, to: expected, in: searched, of: text) {
                    return Self.start(ofLine: index, above: found, in: text)
                }
                expected += (lines[index] as NSString).length
            }
            return text.lineRange(for: NSRange(location: min(offset, text.length), length: 0)).location
        }

        /// The start of the line `wanted` is found at, closest to `place`.
        private static func nearest(_ wanted: String, to place: Int, in range: NSRange, of text: NSString) -> Int? {
            var best: Int?
            var from = range.location
            while from < NSMaxRange(range) {
                let found = text.range(of: wanted, options: .literal, range: NSRange(location: from, length: text.length - from)).location
                guard found != NSNotFound, found < NSMaxRange(range) else { break }
                if found == 0 || LineText.isLineBreak(text.character(at: found - 1)) {
                    // They come in order: once further away than the last, no later one is closer.
                    if let best, abs(best - place) <= abs(found - place) { return best }
                    best = found
                }
                from = found + 1
            }
            return best
        }

        private static func start(ofLine count: Int, above offset: Int, in text: NSString) -> Int {
            var start = offset
            for _ in 0..<count where start > 0 {
                start = text.lineRange(for: NSRange(location: start - 1, length: 0)).location
            }
            return start
        }
    }

    /// The edit that puts the text back as it was before `edit`.
    static func inverted(_ edit: [Replacement]) -> [Replacement] {
        var shift = 0
        return edit.map { replacement in
            let range = NSRange(location: replacement.range.location + shift, length: replacement.length)
            shift += replacement.length - replacement.range.length
            return Replacement(range: range, length: replacement.range.length)
        }
    }

    /// Whether `edit` can be what changed the text inside `range` (of the text before) and made it `delta` longer.
    static func make(_ edit: [Replacement], changing range: NSRange, by delta: Int) -> Bool {
        guard let first = edit.first, let last = edit.last else { return false }
        return first.range.location >= range.location && NSMaxRange(last.range) <= NSMaxRange(range)
            && edit.reduce(0) { $0 + $1.length - $1.range.length } == delta
    }

    /// Splits off the line's own terminator, any of the ones `lineRange` ends a line at: `\r\n`, `\n`, `\r`,
    /// U+0085, U+2028 and U+2029.
    static func splitLineBreak(_ line: String) -> (body: String, lineBreak: String) {
        let text = line as NSString
        let length = text.length
        guard length > 0 else { return (line, "") }
        switch text.character(at: length - 1) {
        case 0x0A:
            let size = length > 1 && text.character(at: length - 2) == 0x0D ? 2 : 1
            return (text.substring(to: length - size), text.substring(from: length - size))
        case 0x0D, 0x85, 0x2028, 0x2029:
            return (text.substring(to: length - 1), text.substring(from: length - 1))
        default:
            return (line, "")
        }
    }
}
