import AppKit
import SwiftUI

/// The app's end of the `based` command line tool: opens what it asks for (with a line), starts an update check,
/// and reports closed tabs to a `based --wait`. Also keeps `~/.local/bin/based` pointing at this app.
final class CLIBridge {
    static let shared = CLIBridge()
    private init() {}

    /// The `--wait`s waiting on a file: two can wait on one.
    private var waiting = CLIWaits()
    /// This process's key (`CLIMessage.makeKey`) and its file; without one, no request is taken.
    private var key: Data?
    private var keyFile: CLIKeyFile?
    /// The tokens of requests already taken: one seen by another process and sent again is refused.
    private var takenTokens: Set<String> = []
    /// The acks sent lately, for a copy of the same request sent again because its ack was lost (#136).
    private var acks = CLIAckCache<ReceivedRequest, [String: String]>(capacity: 64, lifetime: CLIMessage.resendWindow)

    /// A request as it arrived, every field: two are the same request only when all are equal, signature included.
    private struct ReceivedRequest: Equatable {
        let info: NSDictionary
        static func == (a: Self, b: Self) -> Bool { a.info.isEqual(b.info) }
    }

    func start() {
        // Before `ready`: a CLI that waited for it reads this launch's key.
        if let made = CLIMessage.makeKey() {
            key = made.key
            keyFile = made.file
        }
        let center = DistributedNotificationCenter.default()
        center.addObserver(forName: CLIMessage.request, object: nil, queue: .main) { note in
            let info = note.userInfo ?? [:]
            MainActor.assumeIsolated { self.handle(info) }
        }
        center.postNotificationName(CLIMessage.ready, object: nil, userInfo: nil, deliverImmediately: true)
        CLIInstaller.ensureLink()
    }

    /// When the last `based` open or update arrived: the CLI's `open -a` that follows it must not also show a window.
    private var lastOpen = Date.distantPast
    var isRightAfterOpen: Bool { Date().timeIntervalSince(lastOpen) < 2 }

    /// At quit: this process's key file goes (#136).
    func stop() {
        if let keyFile { CLIMessage.removeKey(keyFile) }
        keyFile = nil
        key = nil
    }

    private func handle(_ info: [AnyHashable: Any]) {
        // Every running Based gets every request: each takes only those for its own process and key (#136).
        guard let token = info["token"] as? String, let command = info["command"] as? String, let key, let keyFile,
              info["pid"] as? Int == Int(keyFile.pid), info["keyID"] as? String == keyFile.id,
              let signature = info["signature"] as? String,
              signature == CLIMessage.signature(ofRequest: info, key: key) else { return }
        let request = ReceivedRequest(info: info as NSDictionary)
        guard takenTokens.insert(token).inserted else {
            // A copy sent again because the first ack was lost: the same ack again, and nothing done again (#136).
            if let ack = acks.ack(token: token, request: request, now: Date()) { postAck(ack) }
            return
        }
        let ack = ["token": token, "signature": CLIMessage.signature(ofAnswer: "ack", token: token, key: key)]
        postAck(ack)
        acks.remember(token: token, request: request, ack: ack, now: Date())
        switch command {
        case "update":
            if info["yes"] as? Bool == true {
                AppUpdater.shared.installUpdateNow()
            } else {
                lastOpen = Date()
                NSApp.activate()
                AppUpdater.shared.checkForUpdates()
            }
        case "open":
            let paths = info["paths"] as? [String] ?? []
            let lines = info["lines"] as? [Int] ?? []
            // Each path as the CLI typed it, a link with its own name, resolved here once: the file it names now is
            // the one decided on and opened, under the link's name (#101).
            let files = paths.map { OutsideFile(URL(filePath: $0)) }
            if info["wait"] as? Bool == true {
                for (path, file) in zip(paths, files) { waiting.add(token: token, path: path, file: file) }
            }
            for (file, line) in zip(files, lines) where line > 0 {
                ExternalOpener.shared.setLine(line, for: file)
            }
            lastOpen = Date()
            NSApp.activate()
            if files.isEmpty, info["newWindow"] as? Bool == true {
                // `based` with no arguments: a new empty window, instead of the welcome window.
                ExternalOpener.shared.openScratchWindow()
                return
            }
            if files.isEmpty, NSApp.windows.allSatisfy({ !$0.isVisible }) {
                ExternalOpener.shared.openWindow?(id: WindowID.welcome)
            }
            ExternalOpener.shared.open(files)
        default:
            break
        }
    }

    private func postAck(_ ack: [String: String]) {
        DistributedNotificationCenter.default().postNotificationName(CLIMessage.ack, object: nil, userInfo: ack,
                                                                     deliverImmediately: true)
    }

    /// A tab closed (or its window): tells a `based --wait` that was waiting on it.
    func tabClosed(_ url: URL) {
        answerWaiting(on: url, kind: "closed", name: CLIMessage.closed)
    }

    /// A tab now shows its file under `new` (it opened there, or was renamed or saved as): the `based --wait`s on it
    /// end when that tab closes (#136).
    func tabMoved(_ old: URL, to new: URL) {
        waiting.move(old, to: new)
    }

    /// The file could not be opened: tells a `based --wait` that was waiting on it, which then fails (#132).
    func openFailed(_ url: URL) {
        answerWaiting(on: url, kind: "failed", name: CLIMessage.failed)
    }

    /// Each answer names the path its CLI sent, which is what that CLI waits on (#101).
    private func answerWaiting(on url: URL, kind: String, name: Notification.Name) {
        guard let key else { return }
        for waiter in waiting.take(url) {
            let signature = CLIMessage.signature(ofAnswer: kind, token: waiter.token, path: waiter.path, key: key)
            DistributedNotificationCenter.default().postNotificationName(
                name, object: nil, userInfo: ["token": waiter.token, "path": waiter.path, "signature": signature],
                deliverImmediately: true
            )
        }
    }
}

/// `~/.local/bin/based` → this app's executable, which runs as the CLI under that name (see `BasedCLI`).
/// Checked at every launch, so installs, updates and moves keep it right. Only an installed copy (in
/// /Applications or ~/Applications) links itself, never a build or a test copy. A regular file there is left alone,
/// and so is a link to something other than a Based app, unless what it points to is gone (#101).
enum CLIInstaller {
    static func ensureLink() {
        guard Bundle.main.bundleIdentifier == CLIMessage.bundleIdentifier,
              let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return }
        let appPath = Bundle.main.bundleURL.resolvingSymlinksInPath().path(percentEncoded: false)
        let home = NSString(string: "~").expandingTildeInPath
        guard appPath.hasPrefix("/Applications/") || appPath.hasPrefix(home + "/Applications/") else { return }

        let manager = FileManager.default
        let folder = URL(filePath: home).appending(path: ".local/bin", directoryHint: .isDirectory)
        let link = folder.appending(path: "based").path(percentEncoded: false)
        let target = executable.path(percentEncoded: false)
        if let current = try? manager.destinationOfSymbolicLink(atPath: link) {
            guard current != target else { return }
            let pointsAt = URL(filePath: current, relativeTo: folder).absoluteURL.path(percentEncoded: false)
            guard pointsAt.hasSuffix(".app/Contents/MacOS/" + executable.lastPathComponent)
                    || !manager.fileExists(atPath: pointsAt) else { return }
        } else if manager.fileExists(atPath: link) {
            return
        }
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        // Made beside it and renamed over it, so a failure leaves the old link, not none.
        let temporary = folder.appending(path: ".based-\(UUID().uuidString)").path(percentEncoded: false)
        guard symlink(target, temporary) == 0 else { return }
        if rename(temporary, link) != 0 { unlink(temporary) }
    }
}
