import Foundation

/// What a `based` command line asks for (`BasedCLI.run`), read from its arguments. Only the file system is asked
/// anything: which arguments name a file or folder.
enum CLIRequest: Equatable {
    case help, version, skill
    case update(yes: Bool)
    /// Files and folders to open, in order and each once; none is a new empty window.
    case open([CLITarget], wait: Bool)
    /// Bad arguments (exit 64).
    case usage(String)
    /// A path that names nothing (exit 66).
    case missing(String)

    /// `folder` is the working folder, which relative paths start from.
    init(_ arguments: [String], in folder: URL) {
        // `help` and `update` are commands only alone. A file of either name alone is `based ./help` or
        // `based -- help`.
        let words = arguments.filter { $0 != "-y" && $0 != "--yes" }
        if arguments == ["help"] {
            self = .help
            return
        }
        if words == ["update"] {
            self = .update(yes: words.count < arguments.count)
            return
        }
        var wait = false
        var yes = false
        var names: [String] = []
        var takesOptions = true
        for argument in arguments {
            guard takesOptions, argument.hasPrefix("-") else {
                names.append(argument)
                continue
            }
            switch argument {
            case "--": takesOptions = false
            case "-h", "--help": self = .help; return
            case "-v", "--version": self = .version; return
            case "--skill": self = .skill; return
            case "-w", "--wait": wait = true
            case "-y", "--yes": yes = true
            default: self = .usage("unknown option \(argument) (see based --help)"); return
            }
        }
        if yes {
            self = .usage("--yes goes with update only")
            return
        }
        var targets: [CLITarget] = []
        for name in names {
            // It would be the working folder.
            guard !name.isEmpty else {
                self = .usage("an empty argument is not a file or folder")
                return
            }
            guard let target = CLITarget(name, in: folder) else {
                self = .missing("no such file or folder: \(name)")
                return
            }
            if wait, target.isFolder {
                // A folder is a window, not a tab: nothing would ever tell --wait it was closed (#101).
                self = .usage("--wait works on files, not folders: \(name)")
                return
            }
            // One file named twice (`a.swift:10 a.swift:20`) opens once, at the last line given.
            if let index = targets.firstIndex(where: { CLIMessage.key($0.url) == CLIMessage.key(target.url) }) {
                if target.line > 0 { targets[index].line = target.line }
            } else {
                targets.append(target)
            }
        }
        if wait, targets.isEmpty {
            self = .usage("--wait needs a file to wait on")
            return
        }
        self = .open(targets, wait: wait)
    }
}

/// A file or folder to open, by its absolute path, and the line to go to (0 for none).
struct CLITarget: Equatable {
    var url: URL
    var line: Int

    /// What is sent to the app, and what a `--wait` waits on: the path as typed, made absolute, its symlinks kept, so a
    /// link opens under its own name as it does from Finder. The app resolves it once, opens what it resolved to and
    /// answers by this path (`CLIWaits`, #101).
    var path: String { url.path(percentEncoded: false) }

    /// `argument` as a path, or as `path:line` / `path:line:column` when the whole is not a path itself (the column
    /// is not used). Nil when it names nothing.
    init?(_ argument: String, in folder: URL) {
        func existing(_ path: String) -> URL? {
            // An empty path would be the working folder (`based :10`).
            guard !path.isEmpty else { return nil }
            let url = URL(filePath: NSString(string: path).expandingTildeInPath, relativeTo: folder)
                .absoluteURL.standardizedFileURL
            return FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) ? url : nil
        }
        if let url = existing(argument) {
            self.url = url
            line = 0
            return
        }
        let parts = argument.split(separator: ":", omittingEmptySubsequences: false)
        for count in [3, 2] where parts.count >= count {
            let numbers = parts.suffix(count - 1)
            guard numbers.allSatisfy({ Int($0) != nil }) else { continue }
            let path = parts.dropLast(count - 1).joined(separator: ":")
            if let url = existing(path), let line = Int(numbers.first!) {
                self.url = url
                self.line = line
                return
            }
        }
        return nil
    }

    var isFolder: Bool {
        (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }
}
