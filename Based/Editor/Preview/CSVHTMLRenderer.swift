import Foundation

/// Turns delimited text (CSV, TSV) into an HTML table for the preview.
///
/// The first row becomes the table's header, and columns that hold only numbers are
/// aligned right. Each later row is tagged with `data-line` (the 1-based source line
/// it starts on) so the preview can scroll to, and report, a position in the source.
nonisolated enum CSVHTMLRenderer {
    /// Cells rendered before the table is cut short. A web view lays a table out all
    /// at once, and slows down long before a file reaches the editor's size limit.
    static let maxCells = 100_000

    /// `delimiter` is `nil` to tell commas, semicolons and tabs apart from the first row.
    static func render(_ text: String, delimiter: Character? = nil) -> String {
        let table = CSVTable(parsing: text, delimiter: delimiter?.utf16.first, maxCells: maxCells)
        guard let header = table.rows.first else {
            return "<p class=\"note\">No rows to show.</p>\n"
        }
        let rows = table.rows.dropFirst()
        // Rows can differ in length; short ones are filled out with empty cells.
        let columnCount = table.columnCount
        let numericColumns = (0..<columnCount).map { column -> Bool in
            var hasNumber = false
            for row in rows where column < row.fields.count {
                let field = row.fields[column].trimmingCharacters(in: .whitespaces)
                if field.isEmpty { continue }
                guard isNumber(field) else { return false }
                hasNumber = true
            }
            return hasNumber
        }

        func cells(_ tag: String, _ fields: [String]) -> String {
            var html = ""
            for column in 0..<columnCount {
                let field = column < fields.count ? fields[column] : ""
                // In a div, which is what cuts a long field short: `max-width` isn't
                // defined for table cells themselves.
                html += numericColumns[column] ? "<\(tag) class=\"num\"><div>" : "<\(tag)><div>"
                html += MarkdownHTMLRenderer.escape(field)
                html += "</div></\(tag)>"
            }
            return html
        }

        var html = "<table>\n<thead><tr>\(cells("th", header.fields))</tr></thead>\n<tbody>\n"
        for row in rows {
            html += "<tr data-line=\"\(row.line)\">\(cells("td", row.fields))</tr>\n"
        }
        html += "</tbody>\n</table>\n"
        if table.rowCount > table.rows.count {
            // Counted without the header row.
            let shown = (table.rows.count - 1).formatted()
            let total = (table.rowCount - 1).formatted()
            html += "<p class=\"note\">Showing the first \(shown) of \(total) rows.</p>\n"
        }
        if table.isColumnCut {
            html += "<p class=\"note\">Showing only the first \(columnCount.formatted()) columns.</p>\n"
        }
        return html
    }

    /// A plain decimal number, as a spreadsheet would align right: `-12`, `1,250.50`,
    /// `3e-9`, `45%`.
    private static func isNumber(_ field: String) -> Bool {
        let bytes = Array(field.utf8)
        func isDigit(_ index: Int) -> Bool {
            index < bytes.count && bytes[index] >= UInt8(ascii: "0") && bytes[index] <= UInt8(ascii: "9")
        }
        func isOne(of characters: String, _ index: Int) -> Bool {
            index < bytes.count && characters.utf8.contains(bytes[index])
        }

        var index = 0
        var digitCount = 0
        if isOne(of: "+-", index) { index += 1 }
        // Commas group thousands.
        while isDigit(index) || (digitCount > 0 && isOne(of: ",", index) && isDigit(index + 1)) {
            if isDigit(index) { digitCount += 1 }
            index += 1
        }
        if isOne(of: ".", index) {
            index += 1
            while isDigit(index) {
                digitCount += 1
                index += 1
            }
        }
        guard digitCount > 0 else { return false }
        if isOne(of: "eE", index) {
            index += 1
            if isOne(of: "+-", index) { index += 1 }
            guard isDigit(index) else { return false }
            while isDigit(index) { index += 1 }
        }
        if isOne(of: "%", index) { index += 1 }
        return index == bytes.count
    }
}
