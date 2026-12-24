import Foundation

/// Lines of a text that can be folded away under the line that opens them.
///
/// Everything is a UTF-16 offset rather than a line number, so that a region can
/// follow an edit made above it without the text being read again.
nonisolated struct FoldingRegion: Equatable, Sendable {
    /// Where the line that opens the region starts. It stays on screen.
    var header: Int
    /// The lines folding hides, line endings included: whole lines, from the one
    /// after the header.
    var hidden: NSRange
    /// Where the region's last line starts: the closing bracket's, which stays on
    /// screen, or the last hidden one where nothing closes the region.
    var last: Int

    /// The region once the text in `edited` has become `delta` longer.
    func moved(byReplacing edited: NSRange, delta: Int) -> FoldingRegion {
        func moved(_ position: Int) -> Int {
            if position <= edited.location { return position }
            return position >= NSMaxRange(edited) ? position + delta : max(edited.location, position + min(delta, 0))
        }
        let start = moved(hidden.location)
        return FoldingRegion(
            header: moved(header),
            hidden: NSRange(location: start, length: max(0, moved(NSMaxRange(hidden)) - start)),
            last: moved(last)
        )
    }
}

/// How a language shows where its blocks are.
nonisolated enum FoldingStyle: Sendable {
    /// Between a bracket and the one that closes it on a later line.
    case brackets
    /// The lines indented deeper than the one above them.
    case indentation
}

extension SyntaxLanguage {
    /// `nil` where there's nothing to fold.
    nonisolated var foldingStyle: FoldingStyle? {
        switch self {
        case .swift, .javascript, .typescript, .json, .jsonc, .go, .rust, .c, .cpp, .objectiveC,
             .java, .kotlin, .dart, .csharp, .php, .css:
            .brackets
        case .python, .ruby, .shell, .yaml, .toml, .xcconfig, .html, .xml, .markdown, .sql,
             .dockerfile, .makefile, .just:
            .indentation
        case .diff:
            nil
        }
    }
}

nonisolated enum FoldingRegions {
    /// The regions of `text` in order, at most one for each line. They nest: two of
    /// them share no lines, or one is inside the other.
    ///
    /// `tokens` say what is a comment or a string: brackets there don't count, and one
    /// that runs over several lines is a region too.
    static func find(in text: NSString, tokens: [SyntaxToken], style: FoldingStyle, tabWidth: Int) -> [FoldingRegion] {
        let length = text.length
        guard length > 0 else { return [] }
        var units = [unichar](repeating: 0, count: length)
        text.getCharacters(&units, range: NSRange(location: 0, length: length))
        let lines = Lines(units)
        guard lines.starts.count > 2 || (lines.starts.count == 2 && lines.starts[1] < length) else { return [] }

        let literals = tokens.filter { token in
            (token.kind == .comment || token.kind == .string || token.kind == .property)
                && token.range.length > 0 && token.range.location >= 0 && NSMaxRange(token.range) <= length
        }

        var found: [FoldingRegion] = []
        /// A region under the line `header`, hiding the lines after it to `lastHidden`.
        func add(header: Int, lastHidden: Int, last: Int) {
            guard lastHidden > header else { return }
            let start = lines.starts[header + 1]
            let end = lastHidden + 1 < lines.starts.count ? lines.starts[lastHidden + 1] : length
            guard end > start else { return }
            found.append(FoldingRegion(
                header: lines.starts[header],
                hidden: NSRange(location: start, length: end - start),
                last: lines.starts[last]
            ))
        }

        for token in literals where token.kind != .property {
            let first = lines.index(of: token.range.location)
            let last = lines.index(of: NSMaxRange(token.range) - 1)
            guard last > first else { continue }
            // A comment folds to its first line, unless code follows it on its last.
            let hidesLast = token.kind == .comment && lines.isBlank(from: NSMaxRange(token.range), in: units)
            add(header: first, lastHidden: hidesLast ? last : last - 1, last: last)
        }

        var isLiteral = [Bool](repeating: false, count: length)
        for token in literals {
            for unit in token.range.location..<NSMaxRange(token.range) { isLiteral[unit] = true }
        }
        switch style {
        case .brackets:
            for pair in bracketPairs(units, isLiteral: isLiteral, lines: lines) {
                add(header: pair.open, lastHidden: pair.close - 1, last: pair.close)
            }
        case .indentation:
            for block in indentedBlocks(units, isLiteral: isLiteral, lines: lines, tabWidth: tabWidth) {
                add(header: block.header, lastHidden: block.last, last: block.last)
            }
        }
        return nested(found)
    }

    /// The lines of each pair of brackets that's on two of them.
    private static func bracketPairs(_ units: [unichar], isLiteral: [Bool], lines: Lines) -> [(open: Int, close: Int)] {
        var pairs: [(open: Int, close: Int)] = []
        var open: [(closer: unichar, line: Int)] = []
        var line = 0
        for (offset, unit) in units.enumerated() {
            while line + 1 < lines.starts.count, lines.starts[line + 1] <= offset { line += 1 }
            guard !isLiteral[offset] else { continue }
            switch unit {
            case 0x7B /* { */: open.append((0x7D, line))
            case 0x5B /* [ */: open.append((0x5D, line))
            case 0x28 /* ( */: open.append((0x29, line))
            case 0x7D, 0x5D, 0x29:
                // Brackets left open inside this pair, as while typing, are passed over;
                // a closing one nothing opened is too.
                guard let match = open.lastIndex(where: { $0.closer == unit }) else { continue }
                if open[match].line < line { pairs.append((open[match].line, line)) }
                open.removeSubrange(match...)
            default: break
            }
        }
        return pairs
    }

    /// Each line followed by deeper ones, with the last of those. Blank lines don't end
    /// a block, and those after it aren't part of it.
    private static func indentedBlocks(
        _ units: [unichar], isLiteral: [Bool], lines: Lines, tabWidth: Int
    ) -> [(header: Int, last: Int)] {
        var blocks: [(header: Int, last: Int)] = []
        var open: [(line: Int, indent: Int, hasDeeper: Bool)] = []
        var lastLine = 0
        func close(_ block: (line: Int, indent: Int, hasDeeper: Bool)) {
            // The rest of a string alone isn't a block: the string is a region itself.
            if block.hasDeeper { blocks.append((block.line, lastLine)) }
        }
        for (line, start) in lines.starts.enumerated() {
            // A line that starts inside a string or a comment is as deep as the line that
            // began it, whatever is in it.
            if start > 0, start < units.count, isLiteral[start], isLiteral[start - 1], !open.isEmpty {
                lastLine = line
                continue
            }
            guard let indent = indent(at: start, in: units, tabWidth: tabWidth) else { continue }
            while let top = open.last, top.indent >= indent {
                close(top)
                open.removeLast()
            }
            if !open.isEmpty { open[open.count - 1].hasDeeper = true }
            open.append((line, indent, false))
            lastLine = line
        }
        for block in open { close(block) }
        return blocks
    }

    /// The columns before the line's text; `nil` for a blank line.
    private static func indent(at start: Int, in units: [unichar], tabWidth: Int) -> Int? {
        var column = 0
        for unit in units[start...] {
            switch unit {
            case 0x20: column += 1
            case 0x09: column += tabWidth - column % tabWidth
            case 0x0A, 0x0D: return nil
            default: return column
            }
        }
        return nil
    }

    /// In order, with the largest region of each line, and without any that would
    /// overlap another in part.
    private static func nested(_ regions: [FoldingRegion]) -> [FoldingRegion] {
        let sorted = regions.sorted { ($0.header, $1.hidden.length) < ($1.header, $0.hidden.length) }
        var result: [FoldingRegion] = []
        var around: [FoldingRegion] = []
        for region in sorted where result.last?.header != region.header {
            while let outer = around.last, region.header >= NSMaxRange(outer.hidden) { around.removeLast() }
            if let outer = around.last, NSMaxRange(region.hidden) > NSMaxRange(outer.hidden) { continue }
            result.append(region)
            around.append(region)
        }
        return result
    }

    /// Where each line starts, with the line endings the line numbers count.
    private struct Lines {
        var starts = [0]

        init(_ units: [unichar]) {
            for (offset, unit) in units.enumerated() {
                if unit == 0x0A || (unit == 0x0D && !(offset + 1 < units.count && units[offset + 1] == 0x0A)) {
                    starts.append(offset + 1)
                }
            }
        }

        func index(of offset: Int) -> Int {
            var low = 0
            var high = starts.count - 1
            while low < high {
                let mid = (low + high + 1) / 2
                if starts[mid] <= offset { low = mid } else { high = mid - 1 }
            }
            return low
        }

        /// Whether only spaces are left on the line from `offset`.
        func isBlank(from offset: Int, in units: [unichar]) -> Bool {
            guard offset < units.count else { return true }
            for unit in units[offset...] {
                if unit == 0x0A || unit == 0x0D { return true }
                if unit != 0x20 && unit != 0x09 { return false }
            }
            return true
        }
    }
}

/// The lines still shown when some are folded away, as rows counted from 0; lines
/// count from 1. For the minimap, which leaves folded lines out as the editor does.
nonisolated struct VisibleLines: Equatable, Sendable {
    let lineCount: Int
    /// The hidden lines: in order, apart from each other.
    let hidden: [Range<Int>]

    var rowCount: Int { lineCount - hidden.reduce(0) { $0 + $1.count } }

    /// The row `line` is on, or for a hidden one the row of the line it's folded under.
    func row(ofLine line: Int) -> Int {
        var row = line - 1
        for range in hidden where range.lowerBound <= line {
            row -= range.contains(line) ? line - range.lowerBound + 1 : range.count
        }
        return max(row, 0)
    }

    func line(atRow row: Int) -> Int {
        var line = row + 1
        for range in hidden {
            guard range.lowerBound <= line else { break }
            line += range.count
        }
        return line
    }
}
