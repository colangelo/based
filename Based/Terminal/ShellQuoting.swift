import Foundation

/// How text reaches a shell prompt: a file's path as it is typed, and a paste as
/// the alert that asks first shows it.
nonisolated enum ShellQuoting {
    /// A path as it's typed at a shell prompt. A backslash goes before each
    /// character the shell would otherwise read as its own, but a name with a line
    /// break or another control character is wrapped in single quotes instead:
    /// a backslash before a line feed is a line continuation, which the shell
    /// deletes, so the name would reach the command as another file's.
    static func escaped(_ path: String) -> String {
        if path.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
            return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        // No "~": zsh with extended globbing reads "a~b" as "a except b".
        let plain = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "/._-+:@%,="))
        return path.unicodeScalars.reduce(into: "") { escaped, scalar in
            if !plain.contains(scalar) { escaped.append("\\") }
            escaped.unicodeScalars.append(scalar)
        }
    }

    /// A line as the paste alert shows it. C0 controls and DEL show as the symbols
    /// that stand for them (␛ for Escape), and any other control or format character
    /// as its code, `\u{202E}`: the alert would otherwise show none of them, and a
    /// bidirectional override or isolate would reorder the text around it. A tab
    /// stays a tab, and the zero-width joiner inside an emoji such as 👩‍💻 stays as it is.
    static func visible(_ line: String) -> String {
        var shown = String.UnicodeScalarView()
        for scalar in line.unicodeScalars {
            if scalar == "\t" || scalar == "\u{200D}" {
                shown.append(scalar)
            } else if scalar.value < 0x20, let symbol = Unicode.Scalar(0x2400 + scalar.value) {
                shown.append(symbol)
            } else if scalar.value == 0x7F {
                shown.append("\u{2421}")
            } else if [Unicode.GeneralCategory.control, .format].contains(scalar.properties.generalCategory) {
                shown.append(contentsOf: String(format: "\\u{%04X}", scalar.value).unicodeScalars)
            } else {
                shown.append(scalar)
            }
        }
        return String(shown)
    }
}
