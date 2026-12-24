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

    private static let quarantineName = "com.apple.quarantine"

    /// Writes `data` to `url` atomically. The file keeps its download flag (`com.apple.quarantine`), or takes the one
    /// of `source` (Save As): an atomic write puts a new file in the old one's place without its extended
    /// attributes, and a downloaded page that lost the flag would open in the preview with its limits off (#102).
    static func write(_ data: Data, to url: URL, quarantineFrom source: URL? = nil) throws {
        let flag = quarantine(of: source ?? url)
        try data.write(to: url, options: .atomic)
        guard let flag else { return }
        _ = flag.withUnsafeBytes { setxattr(url.path(percentEncoded: false), quarantineName, $0.baseAddress, flag.count, 0, 0) }
    }

    /// The file's download flag, `nil` when it has none.
    static func quarantine(of url: URL) -> Data? {
        let path = url.path(percentEncoded: false)
        let size = getxattr(path, quarantineName, nil, 0, 0, 0)
        guard size >= 0 else { return nil }
        var flag = Data(count: size)
        let read = flag.withUnsafeMutableBytes { getxattr(path, quarantineName, $0.baseAddress, size, 0, 0) }
        return read >= 0 ? flag.prefix(read) : nil
    }
}
