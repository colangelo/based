/// Text on its way into a preview's page.
nonisolated enum HTMLText {
    /// `text` with nothing left in it that a page reads as markup. By byte, not by `Character`: some invisible marks
    /// (U+0600) join with the character after them, and "U+0600 <" is not equal to "<", so its tag stayed a tag. The
    /// four bytes replaced never occur inside another character's UTF-8.
    static func escape(_ text: String) -> String {
        var escaped: [UInt8] = []
        escaped.reserveCapacity(text.utf8.count + 16)
        for byte in text.utf8 {
            switch byte {
            case UInt8(ascii: "&"): escaped += Array("&amp;".utf8)
            case UInt8(ascii: "<"): escaped += Array("&lt;".utf8)
            case UInt8(ascii: ">"): escaped += Array("&gt;".utf8)
            case UInt8(ascii: "\""): escaped += Array("&quot;".utf8)
            default: escaped.append(byte)
            }
        }
        return String(decoding: escaped, as: UTF8.self)
    }
}
