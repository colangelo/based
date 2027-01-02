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

    /// Writes `data` to `url` and keeps what the file was besides its bytes (#95). Most files are written atomically: a
    /// new file put in the old one's place, which has none of the old one's extended attributes, so they are read
    /// before and put back after (Finder tags, the download flag, anything `xattr -w` set). A file with more than one
    /// hard link is written in place instead, as a new file would cut the link and leave the other names with the old
    /// text; that write is not atomic. One it can't open for writing (read-only) is written atomically, as before, and so
    /// is one in `node_modules`: pnpm links those to its store, which every project with the package shares (#174).
    /// The file keeps its download flag (`com.apple.quarantine`), or takes the one of `source` (Save As): a downloaded
    /// page that lost the flag would open in the preview with its limits off (#102).
    static func write(_ data: Data, to url: URL, quarantineFrom source: URL? = nil) throws {
        let path = url.path(percentEncoded: false)
        let downloadFlag = quarantine(of: source ?? url).map { [(quarantineName, $0)] } ?? []
        var info = stat()
        let isRegularFile = stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
        if isRegularFile, info.st_nlink > 1, !url.pathComponents.contains("node_modules"), try writeInPlace(data, to: path, file: info) {
            setExtendedAttributes(downloadFlag, on: path)
            return
        }
        let attributes = isRegularFile ? extendedAttributes(of: path) : []
        try data.write(to: url, options: .atomic)
        setExtendedAttributes(attributes + downloadFlag, on: path)
    }

    /// Writes over the bytes of the file at `path`, keeping its inode and so its links, attributes and mode. `false`
    /// when it can't be opened for writing, is no longer the file `stat` saw, or its volume is short of room, and
    /// nothing was written.
    private static func writeInPlace(_ data: Data, to path: String, file: stat) throws -> Bool {
        // Non-blocking, and checked to be the same regular file: a FIFO put in its place must not hang the save.
        let descriptor = open(path, O_WRONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        var opened = stat()
        guard fstat(descriptor, &opened) == 0, opened.st_mode & S_IFMT == S_IFREG,
              opened.st_dev == file.st_dev, opened.st_ino == file.st_ino
        else { return false }
        // This write isn't atomic, so a full disk halfway would leave the file cut short. On APFS an overwrite takes
        // new blocks too: without clear room for the text, the atomic write is used, which cuts the link but never
        // the file.
        var volume = statfs()
        guard fstatfs(descriptor, &volume) == 0,
              UInt64(volume.f_bavail) * UInt64(volume.f_bsize) >= UInt64(data.count) * 2 + 1 << 20
        else { return false }
        func failure() -> CocoaError {
            let reason = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            return CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: path, NSUnderlyingErrorKey: reason])
        }
        try data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = pwrite(descriptor, buffer.baseAddress! + offset, buffer.count - offset, off_t(offset))
                if written < 0 {
                    if errno == EINTR { continue }
                    throw failure()
                }
                offset += written
            }
        }
        guard ftruncate(descriptor, off_t(data.count)) == 0 else { throw failure() }
        // On disk before the save counts as done: the atomic write's rename has no such gap to cover (#137).
        guard fsync(descriptor) == 0 else { throw failure() }
        return true
    }

    /// Every extended attribute of the file at `path`, by name, in the order `listxattr` gives them.
    static func extendedAttributes(of path: String) -> [(String, Data)] {
        let size = listxattr(path, nil, 0, 0)
        guard size > 0 else { return [] }
        var names = [CChar](repeating: 0, count: size)
        let listed = listxattr(path, &names, size, 0)
        guard listed > 0 else { return [] }
        return names.prefix(listed).split(separator: 0).compactMap { bytes -> (String, Data)? in
            let name = String(decoding: bytes.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            let length = getxattr(path, name, nil, 0, 0, 0)
            guard length >= 0 else { return nil }
            var value = Data(count: length)
            let read = value.withUnsafeMutableBytes { getxattr(path, name, $0.baseAddress, length, 0, 0) }
            return read >= 0 ? (name, value.prefix(read)) : nil
        }
    }

    /// Sets each attribute, skipping one the system refuses. A read-only file is made writable by its owner for that
    /// moment: macOS asks for write access to change an extended attribute, and an atomic write works on one.
    private static func setExtendedAttributes(_ attributes: [(String, Data)], on path: String) {
        guard !attributes.isEmpty else { return }
        var info = stat()
        let isLocked = stat(path, &info) == 0 && info.st_mode & S_IWUSR == 0
        if isLocked { _ = chmod(path, (info.st_mode | S_IWUSR) & 0o7777) }
        defer { if isLocked { _ = chmod(path, info.st_mode & 0o7777) } }
        for (name, value) in attributes {
            _ = value.withUnsafeBytes { setxattr(path, name, $0.baseAddress, value.count, 0, 0) }
        }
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
