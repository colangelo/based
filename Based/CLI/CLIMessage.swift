import CryptoKit
import Foundation

/// What the `based` command line tool and the running app say to each other: distributed notifications, which need
/// no URL scheme, no Info.plist change and no helper. Both run as the same user on the same Mac.
enum CLIMessage {
    /// CLI → app: `command` ("open" or "update"), `token`, and for "open" `paths`, `lines` (0 for none), `wait`, and `newWindow`
    /// (with no paths: a new empty window; an app without it brings Based forward as before).
    static let request = Notification.Name("ac.based.cli.request")
    /// App → CLI: the request with `token` was received.
    static let ack = Notification.Name("ac.based.cli.ack")
    /// App → CLI: Based has finished launching and listens for requests.
    static let ready = Notification.Name("ac.based.cli.ready")
    /// App → CLI: a tab opened for `token` was closed (`path`), for `based --wait`.
    static let closed = Notification.Name("ac.based.cli.closed")
    /// App → CLI: a file asked for by `token` (`path`) could not be opened, for `based --wait` (#132).
    static let failed = Notification.Name("ac.based.cli.failed")

    nonisolated static let bundleIdentifier = "ac.based"

    // MARK: Who may ask

    /// A key each running Based makes at launch, in a file of its own (`CLIKeyFile`, #136), readable by this user only
    /// (0600). Any process may post or observe a distributed notification, sandboxed ones included (ac/security#79), so
    /// the key itself is never sent: a request carries `signature`, an HMAC of its contents under the key, and the
    /// app's answers carry one too. A process that can't read the user's files can then neither ask Based to open a
    /// folder or install an update, nor end a `--wait` early; one that saw a request can only send it again, which the
    /// app refuses by its token. A request names the process and the key it is for (`pid`, `keyID`, both signed), and
    /// every other running Based ignores it.
    /// In a folder of its own (0700), so a sandbox profile can deny exactly it and still read settings.toml beside
    /// it (macos-setup#103).
    static let keyFolder = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: ".config/based/cli", directoryHint: .isDirectory)
    /// Where 0.22.3 kept the one key for all, and where later releases did until #136: removed at launch.
    private static let oldKeyURLs = [
        FileManager.default.homeDirectoryForCurrentUser.appending(path: ".config/based/cli-key", directoryHint: .notDirectory),
        keyFolder.appending(path: "key", directoryHint: .notDirectory),
    ]

    /// How long a `based` sends its request again while no ack has come, and so how long the app keeps an ack to send
    /// again to a copy of the request (`CLIAckCache`, #136).
    static let resendWindow: TimeInterval = 5

    /// The request's fields in a fixed order, each with its length, so no two requests read the same.
    static func signature(ofRequest info: [AnyHashable: Any], key: Data) -> String {
        signature([
            info["command"] as? String ?? "",
            info["token"] as? String ?? "",
            (info["paths"] as? [String] ?? []).joined(separator: "\u{0}"),
            (info["lines"] as? [Int] ?? []).map(String.init).joined(separator: ","),
            String(info["wait"] as? Bool ?? false),
            String(info["newWindow"] as? Bool ?? false),
            String(info["yes"] as? Bool ?? false),
            String(info["pid"] as? Int ?? 0),
            info["keyID"] as? String ?? "",
        ], key: key)
    }

    /// For an answer: "ack", "closed" or "failed", with the request's token and, for "closed" and "failed", the path.
    static func signature(ofAnswer kind: String, token: String, path: String = "", key: Data) -> String {
        signature([kind, token, path], key: key)
    }

    private static func signature(_ fields: [String], key: Data) -> String {
        let text = fields.map { "\($0.utf8.count):\($0)" }.joined()
        let code = HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: SymmetricKey(data: key))
        return Data(code).base64EncodedString()
    }

    /// This process's new key, in a file of its own that only this user can read: created 0600, never through a
    /// link and never over a file already there. First the key files of processes that are gone are deleted, and
    /// the one-for-all key of earlier releases. Nil if it can't be written.
    static func makeKey() -> (file: CLIKeyFile, key: Data)? {
        var bytes = [UInt8](repeating: 0, count: CLIKeyFile.keyLength)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        let folder = keyFolder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                  attributes: [.posixPermissions: 0o700])
        // Not through a link: createDirectory and chmod would follow one to a folder elsewhere.
        var status = stat()
        guard lstat(folder.path(percentEncoded: false), &status) == 0, status.st_mode & S_IFMT == S_IFDIR else { return nil }
        // A folder that was already there keeps its mode otherwise.
        chmod(folder.path(percentEncoded: false), 0o700)
        for url in oldKeyURLs { unlink(url.path(percentEncoded: false)) }
        for stale in CLIKeyFile.all(in: folder) where stale.isStale(startTime: CLIKeyFile.startTime(of:)) {
            unlink(folder.appending(path: stale.name).path(percentEncoded: false))
        }
        let pid = getpid()
        guard let start = CLIKeyFile.startTime(of: pid) else { return nil }
        let file = CLIKeyFile(pid: pid, start: start)
        let path = folder.appending(path: file.name).path(percentEncoded: false)
        let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { return nil }
        let written = bytes.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
        close(descriptor)
        guard written == bytes.count else {
            unlink(path)
            return nil
        }
        return (file, Data(bytes))
    }

    /// At quit: this process's key file goes with it.
    static func removeKey(_ file: CLIKeyFile) {
        unlink(keyFolder.appending(path: file.name).path(percentEncoded: false))
    }

    /// A path as both sides compare it: symlinks resolved, standardized.
    static func key(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
    }
}
