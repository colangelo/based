import AppKit

/// `based`, the command line tool: Based's own executable started under that name (the link `CLIInstaller` keeps in
/// ~/.local/bin). It asks the running app (starting it if needed) through `CLIMessage` and never opens a window itself.
enum BasedCLI {
    static var isInvoked: Bool {
        URL(filePath: CommandLine.arguments.first ?? "").lastPathComponent == "based"
    }

    static func run(_ arguments: [String]) -> Int32 {
        let folder = URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory)
        switch CLIRequest(arguments, in: folder) {
        case .help:
            print(help)
            return 0
        case .version:
            print("based \(version)")
            return 0
        case .skill:
            print(skill)
            return 0
        case .usage(let message):
            printError(message)
            return 64
        case .missing(let message):
            printError(message)
            return 66
        case .update(let yes):
            let status = send(["command": "update", "yes": yes], bringToFront: !yes)
            if status == 0, yes {
                print("Based is checking for an update; one it finds installs and Based relaunches. Then: based --version")
            }
            return status
        case .open(let targets, let wait):
            let paths = targets.map { CLIMessage.key($0.url) }
            return send(
                ["command": "open", "paths": paths, "lines": targets.map(\.line), "wait": wait, "newWindow": paths.isEmpty],
                waitingOn: wait ? Set(paths) : [], bringToFront: true
            )
        }
    }

    // MARK: Talking to the app

    /// Sends one request to the running app (launched first if needed), then waits for its ack and, with
    /// `waitingOn`, until each of those paths is closed in Based. One Based could not open is reported, and makes
    /// the exit 66 once the others are closed (#132).
    private static func send(_ request: [String: Any], waitingOn paths: Set<String> = [], bringToFront: Bool = false) -> Int32 {
        guard ensureRunning() else {
            printError("could not start Based")
            return 69
        }
        // This launch's key, which the app wrote before it said it was ready.
        guard let key = try? Data(contentsOf: CLIMessage.keyURL) else {
            printError("can't read \(CLIMessage.keyURL.path(percentEncoded: false)), which Based writes at launch")
            return 69
        }
        let token = UUID().uuidString
        let center = DistributedNotificationCenter.default()
        var acknowledged = false
        var open = paths
        var failed = false
        let ackObserver = center.addObserver(forName: CLIMessage.ack, object: nil, queue: nil) { note in
            guard note.userInfo?["token"] as? String == token,
                  note.userInfo?["signature"] as? String == CLIMessage.signature(ofAnswer: "ack", token: token, key: key)
            else { return }
            acknowledged = true
        }
        let closedObserver = center.addObserver(forName: CLIMessage.closed, object: nil, queue: nil) { note in
            guard note.userInfo?["token"] as? String == token, let path = note.userInfo?["path"] as? String,
                  note.userInfo?["signature"] as? String
                      == CLIMessage.signature(ofAnswer: "closed", token: token, path: path, key: key)
            else { return }
            open.remove(path)
        }
        let failedObserver = center.addObserver(forName: CLIMessage.failed, object: nil, queue: nil) { note in
            guard note.userInfo?["token"] as? String == token, let path = note.userInfo?["path"] as? String,
                  note.userInfo?["signature"] as? String
                      == CLIMessage.signature(ofAnswer: "failed", token: token, path: path, key: key),
                  open.remove(path) != nil
            else { return }
            printError("Based could not open \(path)")
            failed = true
        }
        defer {
            center.removeObserver(ackObserver)
            center.removeObserver(closedObserver)
            center.removeObserver(failedObserver)
        }

        var message = request
        message["token"] = token
        message["signature"] = CLIMessage.signature(ofRequest: message, key: key)
        // Sent again until it is taken: one that arrives just before the app listens is lost (#101). The app takes a
        // token once, so a copy that also arrives does nothing.
        let deadline = Date(timeIntervalSinceNow: 5)
        repeat {
            center.postNotificationName(CLIMessage.request, object: nil, userInfo: message, deliverImmediately: true)
        } while !spin(until: { acknowledged }, timeout: 0.5) && Date() < deadline
        guard acknowledged else {
            printError("Based did not answer")
            return 69
        }
        if bringToFront { bringAppToFront() }
        while !open.isEmpty {
            // Based quit with the file still open: the edit isn't known to be finished, so say so to the caller
            // (git, which would otherwise go on with the text as it was).
            guard isRunning else {
                printError("Based quit before the file was closed")
                return 69
            }
            _ = spin(until: { open.isEmpty }, timeout: 1)
        }
        return failed ? 66 : 0
    }

    /// Since macOS 14 the app's own `NSApp.activate()` is only a request, which the frontmost app (the terminal)
    /// never yields to, so Based stayed behind. `open -a`, run from the terminal's session, is the user's own
    /// request to LaunchServices, which brings the running app forward. Its reopen event is ignored by the app
    /// right after a CLI open (`AppDelegate.applicationShouldHandleReopen`).
    private static func bringAppToFront() {
        let open = Process()
        open.executableURL = URL(filePath: "/usr/bin/open")
        open.arguments = ["-a", appURL.path(percentEncoded: false)]
        try? open.run()
        open.waitUntilExit()
    }

    private static var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: CLIMessage.bundleIdentifier).isEmpty
    }

    /// Starts this app's own bundle if Based isn't running, and waits until it listens: also when it is running but
    /// was started a moment ago, by Finder or another `based` (#101).
    private static func ensureRunning() -> Bool {
        var ready = false
        let center = DistributedNotificationCenter.default()
        let observer = center.addObserver(forName: CLIMessage.ready, object: nil, queue: nil) { _ in ready = true }
        defer { center.removeObserver(observer) }
        if !isRunning {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { _, _ in }
        }
        return spin(until: { ready || isListening }, timeout: 15)
    }

    /// A Based that has finished launching and, when the key's date can be read, written its key since it started.
    /// Until then the key on disk is the last launch's, which this one would refuse requests under.
    private static var isListening: Bool {
        let written = (try? FileManager.default.attributesOfItem(atPath: CLIMessage.keyURL.path(percentEncoded: false)))?[
            .modificationDate] as? Date
        return NSRunningApplication.runningApplications(withBundleIdentifier: CLIMessage.bundleIdentifier).contains {
            guard $0.isFinishedLaunching else { return false }
            guard let written, let launched = $0.launchDate else { return true }
            return written >= launched
        }
    }

    /// Runs the run loop (where the notifications arrive) until `condition` holds or `timeout` passes.
    private static func spin(until condition: () -> Bool, timeout: TimeInterval) -> Bool {
        let deadline = Date(timeIntervalSinceNow: timeout)
        while !condition(), Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
        }
        return condition()
    }

    // MARK: Text

    /// Based.app, from this executable's real path (the link in ~/.local/bin resolved). Not from argv[0]: started
    /// through PATH, that is the bare name `based`, which resolves against the working directory.
    private static var appURL: URL {
        let executable = Bundle.main.executableURL ?? URL(filePath: CommandLine.arguments[0])
        return executable.resolvingSymlinksInPath()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private static var version: String {
        let info = Bundle(url: appURL)?.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (build \(build))"
    }

    private static func printError(_ message: String) {
        FileHandle.standardError.write(Data("based: \(message)\n".utf8))
    }

    static let help = """
        based: open files and folders in Based from the command line.

        USAGE
          based
          based [--wait] [--] <path>[:line[:column]] ...
          based update [--yes]
          based --version | --help | --skill

        COMMANDS AND OPTIONS
          (no arguments)  A new empty window: one untitled tab, no folder, sidebar hidden. Saving the file turns it
                          into a project window of the folder it was saved in.
          <path>          A folder opens as a project window; a file opens as a tab (in the open project that
                          contains it, else in a window for its project or folder). Markdown and HTML that no open
                          project contains open in a reader window: the page, no sidebar, no terminal. path:line
                          goes to that line, in the text (a :column is read but not used).
          -w, --wait      Return only when the files are closed in Based, so `based --wait` works as $EDITOR.
                          A file Based could not open is reported, and the exit is 66.
          --              What follows is paths only, even when it starts with - (based -- -notes.md).
          update          Check for a Based update now (Based shows it with its Install button).
          update --yes    Check now and install a found update without a click; Based relaunches (-y too).
          -v, --version   Print the version and build of the installed Based.
          --skill         Print a skill (Markdown) that tells an AI agent how to use based.
          -h, --help      Print this help.

        help and update are commands only alone: a file of either name is ./help or -- help. A file named twice
        opens once, at the last line given.

        Based starts if it isn't running. The link ~/.local/bin/based is kept by Based itself at every launch.
        """

    static let skill = """
        ---
        name: based
        description: Use when you need to open files or folders for the user in Based (their macOS editor and viewer), \
        point them at a line, use Based as $EDITOR, or check for a Based update. Based has a Source Control panel; \
        Tower (gittower) is for anything beyond it.
        ---

        # Using Based from the command line

        Based is the user's native macOS code editor and document viewer (Markdown, CSV, HTML, PDF, images). The
        `based` command is on the PATH at `~/.local/bin/based`, kept current by Based itself.

        ## Commands

        | Goal | Command |
        |---|---|
        | New empty window | `based` (one untitled tab, no folder; the first save makes it a project window) |
        | Open a project (folder) | `based ~/path/to/repo` or `based .` |
        | Open a file as a tab | `based README.md` (Markdown or HTML outside any open project: a reader window) |
        | Open a file at a line | `based Sources/App.swift:120` (`:line:column` is accepted, but the column is not used) |
        | Several at once | `based a.swift b.swift docs/` |
        | Wait until the user closes it | `based --wait notes.md` (exits when the tab or window closes) |
        | Use as the git editor | `GIT_EDITOR="based --wait" git commit` |
        | Check for an update | `based update` (Based shows the update; the user clicks Install) |
        | Install an update now, no click | `based update --yes` (Based relaunches; unsaved files still ask) |
        | Version | `based --version` |

        Exit codes: 0 done, 64 bad arguments, 66 a path does not exist or (with `--wait`) Based could not open it, 69 Based
        could not be started or did not answer.

        ## Rules

        - Based is keyboard first. When you tell the user where to look, name the shortcut: ⌘P Quick Open, ⇧⌘F Find in
          Project, ⌥⌘J Filter Files, ⇧⌘E Explorer, ⌥⌘1 back to the editor, ⌘1 to ⌘9 a tab by its place, ⌃` terminal, ⌘L Go to Line, ⌥⌘T next appearance.
        - Opening a file the user is editing is safe: it focuses the existing tab and never reloads unsaved text.
        - Based has a Source Control panel (changes, staging, commit, branches, stashes, history, blame), run on git; its
          commands are in the Source Control menu and the command palette. Use git or Tower's CLI for anything else,
          with the same path: `gittower history -C <repo>`, `gittower blame <file>`, `gittower open <path>`.
        - `based update` only starts the check, and `--yes` installs in the background; never assume the update is
          installed until `based --version` says so. Use `--yes` only when the user asked for the update.
        """
}
