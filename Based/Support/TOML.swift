import Foundation

/// The part of TOML that Based's settings file uses, read and written without a dependency: `# comments`,
/// `[table]` and `[table.subtable]` headers, `key = value` with bare or quoted keys, and values that are
/// strings ("basic" with escapes, or 'literal'), integers, floats, booleans and arrays of those (on one
/// line or several). Dates and inline tables aren't read. Tables come back as `[String: Any]`, integers as
/// `Int`, floats as `Double`.
enum TOML {
    struct ParseError: Error, CustomStringConvertible {
        let line: Int
        let message: String
        var description: String { "line \(line): \(message)" }
    }

    static func parse(_ text: String) throws -> [String: Any] {
        var parser = Parser(text: text)
        return try parser.document()
    }

    // MARK: Writing

    /// A value as TOML writes it: strings quoted and escaped, arrays inline.
    static func literal(_ value: Any) -> String? {
        switch value {
        case let bool as Bool: return bool ? "true" : "false"
        case let int as Int: return String(int)
        case let double as Double:
            // "2.0", not "2", so it reads back as a float; inf and nan have no TOML text this reader takes.
            return double.isFinite ? String(double) : nil
        case let string as String: return quoted(string)
        case let array as [Any]:
            let items = array.compactMap { literal($0) }
            return items.count == array.count ? "[" + items.joined(separator: ", ") + "]" : nil
        default: return nil
        }
    }

    /// A key, bare when it can be.
    static func key(_ key: String) -> String {
        let bare = !key.isEmpty && key.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "_" || $0 == "-"
        }
        return bare ? key : quoted(key)
    }

    private static func quoted(_ string: String) -> String {
        var out = "\""
        for scalar in string.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            case "\r": out += "\\r"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    out += String(format: "\\u%04X", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }

    // MARK: Reading

    private struct Parser {
        let chars: [Character]
        var index = 0
        var line = 1

        init(text: String) {
            // Windows line ends as plain ones: Swift reads "\r\n" as one character. A byte order mark, which some
            // editors save, is not part of the first key.
            let text = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
            chars = Array(text.replacingOccurrences(of: "\r\n", with: "\n"))
        }

        private var current: Character? { index < chars.count ? chars[index] : nil }

        private mutating func advance() {
            if current == "\n" { line += 1 }
            index += 1
        }

        private func fail(_ message: String) -> ParseError {
            ParseError(line: line, message: message)
        }

        mutating func document() throws -> [String: Any] {
            var root: [String: Any] = [:]
            var table: [String] = []
            var definedTables: Set<[String]> = []
            while true {
                skipBlankAndComments()
                guard let char = current else { return root }
                if char == "[" {
                    advance()
                    if current == "[" { throw fail("arrays of tables ([[…]]) aren’t supported here") }
                    table = try keyPath(until: "]")
                    advance()
                    guard definedTables.insert(table).inserted else {
                        throw fail("the table [\(table.joined(separator: "."))] is defined twice")
                    }
                    try insert([String: Any](), at: table, in: &root, replacing: false)
                    try endOfLine()
                } else {
                    let path = try keyPath(until: "=")
                    advance()
                    skipSpaces()
                    let value = try parseValue()
                    try insert(value, at: table + path, in: &root, replacing: false)
                    try endOfLine()
                }
            }
        }

        private mutating func insert(_ value: Any, at path: [String], in table: inout [String: Any], replacing: Bool) throws {
            let key = path[0]
            if path.count == 1 {
                if let existing = table[key] {
                    // A [header] for a table that dotted keys already started is fine; a value twice isn't.
                    if value is [String: Any], existing is [String: Any] { return }
                    throw fail("“\(key)” is set twice")
                }
                table[key] = value
                return
            }
            var child = table[key] as? [String: Any] ?? [:]
            if table[key] != nil, !(table[key] is [String: Any]) { throw fail("“\(key)” is a value, not a table") }
            try insert(value, at: Array(path.dropFirst()), in: &child, replacing: replacing)
            table[key] = child
        }

        private mutating func skipSpaces() {
            while current == " " || current == "\t" { advance() }
        }

        private mutating func skipBlankAndComments() {
            while let char = current {
                if char == " " || char == "\t" || char == "\n" || char == "\r" {
                    advance()
                } else if char == "#" {
                    while let c = current, c != "\n" { advance() }
                } else {
                    return
                }
            }
        }

        /// After a value or header: spaces, maybe a comment, then the end of the line.
        private mutating func endOfLine() throws {
            skipSpaces()
            if current == "#" { while let c = current, c != "\n" { advance() } }
            if current == "\r" { advance() }
            guard current == nil || current == "\n" else {
                throw fail("unexpected “\(current!)” after the value")
            }
        }

        /// `a.b."c d"` up to `terminator`, which is left as the current character.
        private mutating func keyPath(until terminator: Character) throws -> [String] {
            var parts: [String] = []
            while true {
                skipSpaces()
                guard let char = current else { throw fail("the line ends inside a key") }
                if char == "\"" || char == "'" {
                    parts.append(try parseString())
                } else {
                    var bare = ""
                    while let c = current, c.isASCII, c.isLetter || c.isNumber || c == "_" || c == "-" {
                        bare.append(c)
                        advance()
                    }
                    guard !bare.isEmpty else { throw fail("expected a key, found “\(char)”") }
                    parts.append(bare)
                }
                skipSpaces()
                if current == "." { advance(); continue }
                guard current == terminator else {
                    throw fail(terminator == "=" ? "expected “=” after the key" : "expected “]” to end the table name")
                }
                return parts
            }
        }

        private mutating func parseValue() throws -> Any {
            guard let char = current else { throw fail("a value is missing") }
            switch char {
            case "\"", "'": return try parseString()
            case "[": return try parseArray()
            case "{": throw fail("inline tables ({…}) aren’t supported here; use a [table]")
            default: break
            }
            var word = ""
            // One by one: in a Swift string literal "\r\n" would be a single character.
            while let c = current, c != " ", c != "\t", c != "\r", c != "\n", c != "\r\n", c != ",", c != "]", c != "#" {
                word.append(c)
                advance()
            }
            switch word {
            case "true": return true
            case "false": return false
            case "": throw fail("a value is missing")
            default: break
            }
            let digits = word.replacingOccurrences(of: "_", with: "")
            if let int = Int(digits) { return int }
            if let double = Double(digits), digits.contains(where: { $0 == "." || $0 == "e" || $0 == "E" }) { return double }
            throw fail("“\(word)” isn’t a value (text needs quotes)")
        }

        private mutating func parseArray() throws -> [Any] {
            advance() // [
            var items: [Any] = []
            while true {
                skipBlankAndComments()
                if current == "]" { advance(); return items }
                items.append(try parseValue())
                skipBlankAndComments()
                if current == "," { advance(); continue }
                guard current == "]" else { throw fail("expected “,” or “]” in the array") }
                advance()
                return items
            }
        }

        private mutating func parseString() throws -> String {
            let quote = current!
            advance()
            if quote == "'" {
                var out = ""
                while let c = current, c != "'" {
                    guard c != "\n" else { throw fail("the text isn’t closed on its line") }
                    out.append(c)
                    advance()
                }
                guard current == "'" else { throw fail("the text isn’t closed") }
                advance()
                return out
            }
            var out = ""
            while let c = current, c != "\"" {
                guard c != "\n" else { throw fail("the text isn’t closed on its line") }
                if c == "\\" {
                    advance()
                    guard let escaped = current else { break }
                    switch escaped {
                    case "\"": out.append("\"")
                    case "\\": out.append("\\")
                    case "n": out.append("\n")
                    case "t": out.append("\t")
                    case "r": out.append("\r")
                    case "b": out.append("\u{8}")
                    case "f": out.append("\u{C}")
                    case "u", "U":
                        let count = escaped == "u" ? 4 : 8
                        var hex = ""
                        for _ in 0..<count {
                            advance()
                            guard let h = current, h.isHexDigit else { throw fail("a \\\(escaped) escape needs \(count) hex digits") }
                            hex.append(h)
                        }
                        guard let value = UInt32(hex, radix: 16), let scalar = Unicode.Scalar(value) else {
                            throw fail("\\\(escaped)\(hex) isn’t a character")
                        }
                        out.unicodeScalars.append(scalar)
                    default: throw fail("“\\\(escaped)” isn’t an escape TOML has")
                    }
                    advance()
                    continue
                }
                out.append(c)
                advance()
            }
            guard current == "\"" else { throw fail("the text isn’t closed") }
            advance()
            return out
        }
    }
}
