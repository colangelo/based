import Foundation

/// One running Based's key file, in `CLIMessage.keyFolder` (#136). Each Based writes its own at launch, named by its
/// process ID and the process's start time, and deletes it at quit; one left by a process that is gone is deleted at
/// the next launch. With one key file for all, two copies running at once overwrote each other's key, and the copy
/// left running refused every request once the other quit.
///
/// A `based` takes a key only from a process that is running now, started when the file says, from a Based bundle,
/// so a pid reused by another program is never asked.
nonisolated struct CLIKeyFile: Equatable, Sendable {
    let pid: pid_t
    /// When the process started, in microseconds since 1970 (`startTime(of:)`).
    let start: UInt64

    /// Named in the signed request with `pid`: the app refuses a request for another key (#136).
    var id: String { "\(pid)-\(start)" }
    var name: String { Self.prefix + id }

    private static let prefix = "key."

    init(pid: pid_t, start: UInt64) {
        self.pid = pid
        self.start = start
    }

    /// The key file a folder entry named `name` is, or nil if it is not one: only the exact form `name` writes.
    init?(name: String) {
        guard name.hasPrefix(Self.prefix) else { return nil }
        let parts = name.dropFirst(Self.prefix.count).split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              let pid = pid_t(parts[0]), pid > 0, let start = UInt64(parts[1]) else { return nil }
        self.init(pid: pid, start: start)
        // No other spelling of the same numbers (a leading zero): one process, one name.
        guard self.name == name else { return nil }
    }

    /// The file of a process that is gone, or of an earlier process that had the same pid: `startTime` is
    /// `startTime(of:)`, nil for no such process.
    func isStale(startTime: (pid_t) -> UInt64?) -> Bool {
        startTime(pid) != start
    }

    /// The key a `based` uses among `files`: from a process that runs now, started when its file says, from a Based
    /// bundle (`basedBundle`, nil for anything else). The copy of the bundle the CLI belongs to (`ownApp`) first, else
    /// the newest.
    static func pick(_ files: [CLIKeyFile], ownApp: URL, startTime: (pid_t) -> UInt64?,
                     basedBundle: (pid_t) -> URL?) -> CLIKeyFile? {
        let live = files.compactMap { file -> (file: CLIKeyFile, bundle: URL)? in
            guard !file.isStale(startTime: startTime), let bundle = basedBundle(file.pid) else { return nil }
            return (file, bundle)
        }
        let own = live.filter { samePath($0.bundle, ownApp) }
        return (own.isEmpty ? live : own).max { $0.file.start < $1.file.start }?.file
    }

    private static func samePath(_ a: URL, _ b: URL) -> Bool {
        func path(_ url: URL) -> String {
            var path = url.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
            if path.count > 1, path.hasSuffix("/") { path.removeLast() }
            return path
        }
        return path(a) == path(b)
    }

    // MARK: Processes

    /// When process `pid` started, in microseconds since 1970; nil if there is no such process.
    static func startTime(of pid: pid_t) -> UInt64? {
        guard pid > 0 else { return nil }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid
        else { return nil }
        let started = info.kp_proc.p_un.__p_starttime
        return UInt64(started.tv_sec) * 1_000_000 + UInt64(started.tv_usec)
    }

    /// The Based bundle process `pid` runs from, or nil when its executable is not a Based bundle's.
    static func basedBundle(of pid: pid_t) -> URL? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        let executable = URL(filePath: String(cString: buffer), directoryHint: .notDirectory)
        let macOS = executable.deletingLastPathComponent()
        let contents = macOS.deletingLastPathComponent()
        let app = contents.deletingLastPathComponent()
        guard macOS.lastPathComponent == "MacOS", contents.lastPathComponent == "Contents", app.pathExtension == "app",
              let bundle = Bundle(url: app), bundle.bundleIdentifier == CLIMessage.bundleIdentifier,
              let own = bundle.executableURL, samePath(own, executable) else { return nil }
        return app
    }

    // MARK: Files

    /// The key files in `folder`; other entries are not looked at.
    static func all(in folder: URL) -> [CLIKeyFile] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        return names.compactMap(CLIKeyFile.init(name:))
    }

    /// The key in this file in `folder`: not through a link, a regular file of this user's that no one else may read,
    /// of exactly the key's length. Nil otherwise, as for one still being written.
    func key(in folder: URL) -> Data? {
        let descriptor = open(folder.appending(path: name).path(percentEncoded: false), O_RDONLY | O_NOFOLLOW)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG, status.st_uid == getuid(),
              status.st_mode & 0o077 == 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: Self.keyLength + 1)
        let count = bytes.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
        guard count == Self.keyLength else { return nil }
        return Data(bytes.prefix(Self.keyLength))
    }

    static let keyLength = 32
}
