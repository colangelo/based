/// The rows of a delimited text file.
///
/// Fields follow RFC 4180: one in double quotes can hold the delimiter, line breaks,
/// and `""` for a quote. Quotes anywhere else in a field are taken as written, and
/// blank lines are skipped.
nonisolated struct CSVTable {
    struct Row {
        /// The 1-based line of the text the row starts on.
        let line: Int
        let fields: [String]
    }

    /// The rows from the top of the file, up to the cell limit.
    private(set) var rows: [Row] = []
    /// The widest kept row. The table pads every row to it, so it counts toward the limit.
    private(set) var columnCount = 0
    /// The first row had more fields than the limit allows, and was cut to fit.
    private(set) var isColumnCut = false
    /// How many rows the file has, including those past the limit.
    private(set) var rowCount = 0

    private static let quote = UInt16(UInt8(ascii: "\""))
    private static let lineFeed = UInt16(UInt8(ascii: "\n"))
    private static let carriageReturn = UInt16(UInt8(ascii: "\r"))
    private static let comma = UInt16(UInt8(ascii: ","))
    private static let semicolon = UInt16(UInt8(ascii: ";"))
    private static let tab = UInt16(UInt8(ascii: "\t"))

    /// `delimiter` is a UTF-16 code unit, or `nil` to detect it. Rows are kept while
    /// rows × columns, with every row padded to the widest, stays within `maxCells`;
    /// the rest are only counted, without building their fields.
    init(parsing text: String, delimiter: UInt16?, maxCells: Int) {
        // In UTF-16, so lines are counted as the editor counts them. The delimiter,
        // quote and line breaks are each one unit, never part of another character.
        let units = Array(text.utf16)
        // Past a byte order mark, which would otherwise end up in the first field.
        var index = units.first == 0xFEFF ? 1 : 0
        let delimiter = delimiter ?? Self.detectDelimiter(in: units[index...])

        var fields: [String] = []
        var field: [UInt16] = []
        var isInQuotes = false
        // Nothing of the field has been read yet: a quote here opens a quoted field.
        var isAtFieldStart = true
        // The line has something on it, if only an empty quoted field or a delimiter.
        var rowHasContent = false
        var isFull = false
        var line = 1
        var rowLine = 1

        while index <= units.count {
            // The end of the text ends the last row, as a line break would.
            let isAtEnd = index == units.count
            let unit = isAtEnd ? Self.lineFeed : units[index]
            index += 1
            // Rows end up kept or counted whole: this only changes between them.
            let isKept = !isFull

            if isInQuotes, !isAtEnd {
                if unit != Self.quote {
                    if isKept { field.append(unit) }
                    // The quote that opened the field is before it, so there is a unit to look back at.
                    if Self.isLineBreak(unit), !(unit == Self.lineFeed && units[index - 2] == Self.carriageReturn) {
                        line += 1
                    }
                } else if index < units.count, units[index] == Self.quote {
                    if isKept { field.append(Self.quote) }
                    index += 1
                } else {
                    isInQuotes = false
                }
                continue
            }

            switch unit {
            case Self.quote where isAtFieldStart:
                isInQuotes = true
                isAtFieldStart = false
                rowHasContent = true
            case delimiter:
                if isKept {
                    fields.append(String(decoding: field, as: UTF16.self))
                    field.removeAll(keepingCapacity: true)
                }
                isAtFieldStart = true
                rowHasContent = true
            case Self.lineFeed, Self.carriageReturn:
                if rowHasContent {
                    rowCount += 1
                    if isKept {
                        fields.append(String(decoding: field, as: UTF16.self))
                        if rows.isEmpty, fields.count > maxCells {
                            // A first row wider than the whole budget.
                            fields.removeSubrange(max(maxCells, 1)...)
                            isColumnCut = true
                        }
                        let columns = max(columnCount, fields.count)
                        if !rows.isEmpty, (rows.count + 1) * columns > maxCells {
                            isFull = true
                        } else {
                            columnCount = columns
                            rows.append(Row(line: rowLine, fields: fields))
                        }
                        fields = []
                        field.removeAll(keepingCapacity: true)
                    }
                }
                isAtFieldStart = true
                rowHasContent = false
                // CRLF is one line break.
                if unit == Self.carriageReturn, index < units.count, units[index] == Self.lineFeed {
                    index += 1
                }
                line += 1
                rowLine = line
            default:
                if isKept { field.append(unit) }
                isAtFieldStart = false
                rowHasContent = true
                // A Unicode line separator: a new line in the editor, but not a new row.
                if Self.isLineBreak(unit) { line += 1 }
            }
        }
    }

    /// The characters `NSString` (and so the editor) ends a line at.
    private static func isLineBreak(_ unit: UInt16) -> Bool {
        unit == lineFeed || unit == carriageReturn || unit == 0x85 || unit == 0x2028 || unit == 0x2029
    }

    /// A comma, unless the first row has more semicolons or tabs outside its quotes.
    private static func detectDelimiter(in units: ArraySlice<UInt16>) -> UInt16 {
        var commas = 0, semicolons = 0, tabs = 0
        var isInQuotes = false
        var isInRow = false
        for unit in units {
            if unit == quote {
                isInQuotes.toggle()
            } else if isInQuotes {
                continue
            } else if unit == lineFeed || unit == carriageReturn {
                // Blank lines before the first row don't count.
                if isInRow { break }
                continue
            } else if unit == comma {
                commas += 1
            } else if unit == semicolon {
                semicolons += 1
            } else if unit == tab {
                tabs += 1
            }
            isInRow = true
        }
        if semicolons > commas, semicolons >= tabs { return semicolon }
        if tabs > commas { return tab }
        return comma
    }
}
