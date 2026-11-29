import AppKit

/// Version control through Tower (git-tower.com): Based never manages git itself, it hands the repository or file
/// to Tower's `gittower` command line tool, which resolves any path inside a working tree to its repository.
enum Tower {
    private static let candidates = ["/opt/homebrew/bin/gittower", "/usr/local/bin/gittower"]

    static var executable: URL? {
        candidates.first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(filePath: $0) }
    }

    static var isInstalled: Bool { executable != nil }

    /// Tower is installed and `url` is in a git working tree (a `.git` folder or file at it or above), so
    /// Tower opens it instead of offering to create a repository.
    static func canOpen(_ url: URL) -> Bool {
        guard isInstalled else { return false }
        var folder = url.resolvingSymlinksInPath()
        while folder.pathComponents.count > 1 {
            if FileManager.default.fileExists(atPath: folder.appending(path: ".git").path(percentEncoded: false)) { return true }
            folder.deleteLastPathComponent()
        }
        return false
    }

    /// The repository (`gittower open`), at its Working Copy.
    static func open(_ folder: URL) {
        run(["open", folder.path(percentEncoded: false)])
    }

    /// The History view of the repository `folder` is in.
    static func history(_ folder: URL) {
        run(["history", "-C", folder.path(percentEncoded: false)])
    }

    /// The Blame view for `file`.
    static func blame(_ file: URL) {
        run(["blame", file.path(percentEncoded: false), "-C", file.deletingLastPathComponent().path(percentEncoded: false)])
    }

    private static func run(_ arguments: [String]) {
        guard let executable else {
            NSSound.beep()
            return
        }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }
}
