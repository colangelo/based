import Foundation

/// How a text file's bytes are read and written, the same for the editor, Find in Project and replacing in files
/// that aren't open: a match is found, and changed, in the text the editor would show.
nonisolated enum TextFile {
    private static let utf8ByteOrderMark = Data([0xEF, 0xBB, 0xBF])

    static func looksBinary(_ data: Data) -> Bool {
        data.prefix(8192).contains(0)
    }

    static func decode(_ data: Data) -> (String, String.Encoding)? {
        if let text = String(data: data, encoding: .utf8) {
            return (text, .utf8)
        }
        var converted: NSString?
        var usedLossy: ObjCBool = false
        let raw = NSString.stringEncoding(
            for: data,
            encodingOptions: [.allowLossyKey: false],
            convertedString: &converted,
            usedLossyConversion: &usedLossy
        )
        guard raw != 0, let converted else { return nil }
        return (converted as String, String.Encoding(rawValue: raw))
    }

    /// Whether `data`, read as `encoding`, starts with a byte order mark, which decoding leaves out of the text.
    static func hasByteOrderMark(_ data: Data, encoding: String.Encoding) -> Bool {
        encoding == .utf8 && data.starts(with: utf8ByteOrderMark)
    }

    /// The text as a file's bytes: in its encoding, with its byte order mark if it had one. `nil` when the encoding
    /// has no way to write the text.
    static func encode(_ text: String, as encoding: String.Encoding, byteOrderMark: Bool) -> Data? {
        guard let data = text.data(using: encoding) else { return nil }
        return byteOrderMark ? utf8ByteOrderMark + data : data
    }
}
