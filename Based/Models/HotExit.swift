import CryptoKit
import Foundation

/// Hot exit (#97): a copy of every project window's unsaved text, kept in a folder of Based's own, so a crash, a force
/// quit or a power loss loses no edit, and ⌘Q quits without asking about them. At the next launch the copies come back
/// in their tabs as unsaved edits; the files on disk are never written. Plain Foundation, so the `hot-exit` logic suite
/// checks what is kept, what comes back and when a copy goes, offscreen; `WorkspaceModel` says when, the store writes.
nonisolated enum HotExit {
    /// The longest text kept, in UTF-16 units (a little over 10 MB of plain text). A tab with more is not copied, and
    /// quitting asks about it as before, so nothing is dropped without a word.
    static let maxTextLength = 10 * 1024 * 1024

    /// One kept tab: its text, and what it takes to put it back as unsaved edits.
    nonisolated struct Entry: Codable, Equatable {
        static let currentVersion = 1

        enum Kind: String, Codable {
            case file
            case untitled
        }

        var version = Entry.currentVersion
        var kind: Kind
        /// A file's absolute path; an untitled tab's name ("Untitled-3").
        var path: String
        var text: String
        /// The `String.Encoding` the file is saved in.
        var encoding: UInt
        var hasByteOrderMark: Bool
        /// Hex SHA-256 of the file's bytes the edits were made on; `nil` for an untitled tab, or when not known.
        var baseDigest: String?
        /// Cursor offset (UTF-16).
        var cursor: Int?
        /// 1-based line at the top of the view.
        var topLine: Int?
        var savedAt: Date
        /// `true` for a file from outside Based, whose preview has limits (`EditorBuffer.isRestricted`).
        var isRestricted: Bool?

        func encoded() throws -> Data {
            try JSONEncoder().encode(self)
        }

        /// `nil` for a damaged copy or one a newer Based wrote: it is left where it is, never deleted.
        static func decode(_ data: Data) -> Entry? {
            guard let entry = try? JSONDecoder().decode(Entry.self, from: data),
                  entry.version == currentVersion else { return nil }
            return entry
        }
    }

    /// Whether a tab's text is kept: what closing it would ask about (`DiskSync.needsSaving`), in a text tab, and not
    /// over the limit.
    static func keeps(needsSaving: Bool, isText: Bool, textLength: Int) -> Bool {
        needsSaving && isText && textLength <= maxTextLength
    }

    /// The name of a tab's copy in its window's folder, the same at every launch for the same file or untitled name.
    static func fileName(kind: Entry.Kind, path: String) -> String {
        String(hex(Data(SHA256.hash(data: Data("\(kind.rawValue):\(path)".utf8)))).prefix(32)) + ".json"
    }

    /// A project's folder, by its root path (no trailing slash).
    static func folderName(root: String) -> String {
        String(hex(Data(SHA256.hash(data: Data(root.utf8)))).prefix(16))
    }

    static func digest(of data: Data) -> String {
        hex(Data(SHA256.hash(data: data)))
    }

    static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    /// The bytes `hex` wrote; `nil` for anything else.
    static func data(fromHex hex: String) -> Data? {
        let digits = Array(hex.utf8)
        // Not `+` or `-`, which `UInt8(_:radix:)` would take.
        guard digits.count.isMultiple(of: 2), hex.allSatisfy(\.isHexDigit) else { return nil }
        var data = Data(capacity: digits.count / 2)
        for index in stride(from: 0, to: digits.count, by: 2) {
            guard let byte = UInt8(String(decoding: digits[index...index + 1], as: UTF8.self), radix: 16) else { return nil }
            data.append(byte)
        }
        return data
    }

    // MARK: When to write

    /// How long after an edit the copy is written: two seconds after typing stops, but no more than ten seconds after
    /// the first edit not yet copied, so a long run of typing is copied too. `soon` (a tab closed, saved or reverted):
    /// at once, so a copy of text the user is done with does not outlive it.
    static func writeDelay(sinceFirstPendingEdit elapsed: Duration, soon: Bool) -> Duration {
        if soon { return .zero }
        return max(.zero, min(.seconds(2), .seconds(10) - elapsed))
    }

    /// What a window has written, by copy name, and how it was then (`Stamp`: which buffer, at which revision of its
    /// text). Only what a window wrote or took back at launch is ever deleted by it: a copy it could not put back
    /// stays for a later launch.
    nonisolated struct Ledger<Stamp: Equatable>: Equatable {
        var written: [String: Stamp] = [:]

        /// The writes and deletes that bring the folder in step with `wanted`, the tabs kept now.
        func plan(wanted: [String: Stamp]) -> (write: [String], delete: [String]) {
            let write = wanted.filter { written[$0.key] != $0.value }.map(\.key).sorted()
            let delete = written.keys.filter { wanted[$0] == nil }.sorted()
            return (write, delete)
        }

        /// Every one of `wanted` has its copy as it is now.
        func isCurrent(_ wanted: [String: Stamp]) -> Bool {
            wanted.allSatisfy { written[$0.key] == $0.value }
        }
    }

    // MARK: Putting a copy back

    /// What a file's copy does at launch, given the file there now.
    nonisolated enum Restoration: Equatable {
        /// The file is the version the edits were made on: it opens, with the edits on top.
        case edits
        /// Another app changed the file since: the edits come back on top of it, flagged as for any change on disk
        /// under edits (`DiskSync`), so Save asks before writing over it.
        case editsOverChangedFile
        /// The file is gone: the text comes back in a tab flagged as deleted, and Save writes the file again.
        case missingFile
        /// The file already holds this text: nothing to put back, the copy goes.
        case redundant
        /// The file is no longer text Based can edit: the copy stays, untouched.
        case leave
    }

    /// `disk` is the file's bytes now, `nil` when there is no file.
    static func restoration(of entry: Entry, disk: Data?) -> Restoration {
        guard let disk else { return .missingFile }
        guard !TextFile.looksBinary(disk), let (text, _) = TextFile.decode(disk) else { return .leave }
        if text == entry.text { return .redundant }
        return entry.baseDigest == digest(of: disk) ? .edits : .editsOverChangedFile
    }

    // MARK: The folder

    /// The copies on disk: `<folder>/<project>/<copy>.json`, the folder and each project's 0700, each copy 0600, written
    /// whole or not at all. The folder is left out of Time Machine and Spotlight: the copies may hold secrets, and the
    /// saved file is what a backup should keep. Writes run on a queue of their own, off the main thread.
    nonisolated final class Store: @unchecked Sendable {
        let folder: URL
        private let queue = DispatchQueue(label: "based.hot-exit")
        private var isPrepared = false

        init(folder: URL) {
            self.folder = folder
        }

        /// Based's own, in Application Support.
        static let shared: Store? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first.map { Store(folder: $0.appending(path: "Based/Backups", directoryHint: .isDirectory)) }

        func projectFolder(root: String) -> URL {
            folder.appending(path: HotExit.folderName(root: root), directoryHint: .isDirectory)
        }

        /// The copies a project has, by name, read now. Leftovers of a write cut short go; a copy that does not
        /// decode stays where it is.
        func entries(root: String) -> [(name: String, entry: Entry)] {
            let project = projectFolder(root: root)
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: project.path(percentEncoded: false))
            else { return [] }
            var found: [(name: String, entry: Entry)] = []
            for name in names.sorted() {
                let url = project.appending(path: name, directoryHint: .notDirectory)
                if name.hasSuffix(".tmp") {
                    let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                    if let date, date < .now.addingTimeInterval(-60) { try? FileManager.default.removeItem(at: url) }
                    continue
                }
                guard name.hasSuffix(".json"), !name.hasPrefix("."), let data = try? Data(contentsOf: url),
                      let entry = Entry.decode(data) else { continue }
                found.append((name, entry))
            }
            return found
        }

        func hasEntries(root: String) -> Bool {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: projectFolder(root: root).path(percentEncoded: false))) ?? []
            return names.contains { $0.hasSuffix(".json") && !$0.hasPrefix(".") }
        }

        /// Writes a copy on the store's queue; `done` runs on the main queue with whether it was written.
        func write(_ entry: Entry, named name: String, root: String, done: @escaping @MainActor (Bool) -> Void) {
            queue.async {
                let ok = (try? self.store(entry, named: name, root: root)) != nil
                DispatchQueue.main.async { MainActor.assumeIsolated { done(ok) } }
            }
        }

        /// Writes a copy and returns once it is on disk (quitting).
        func writeNow(_ entry: Entry, named name: String, root: String) -> Bool {
            queue.sync { (try? store(entry, named: name, root: root)) != nil }
        }

        func delete(named name: String, root: String) {
            queue.async { self.remove(name, root: root) }
        }

        func deleteNow(named name: String, root: String) {
            queue.sync { remove(name, root: root) }
        }

        /// Takes over what a project left under `old`, where its folder was before it was moved or renamed (#137): each
        /// copy is written for its new place first, and only then goes from the old one. A file that has a copy in the
        /// new place already keeps that one, and the old copy stays; an untitled tab gets the next free name.
        func adopt(from old: String, to root: String) {
            queue.sync {
                let project = projectFolder(root: root)
                func isTaken(_ entry: Entry) -> Bool {
                    let copy = project.appending(path: HotExit.fileName(kind: entry.kind, path: entry.path), directoryHint: .notDirectory)
                    return FileManager.default.fileExists(atPath: copy.path(percentEncoded: false))
                }
                for (name, entry) in entries(root: old) {
                    var moved = entry
                    switch entry.kind {
                    case .file:
                        if entry.path.hasPrefix(old + "/") { moved.path = root + entry.path.dropFirst(old.count) }
                    case .untitled:
                        var number = 1
                        while isTaken(moved), number < 1000 {
                            moved.path = "Untitled-\(number)"
                            number += 1
                        }
                    }
                    let newName = HotExit.fileName(kind: moved.kind, path: moved.path)
                    guard !isTaken(moved), (try? store(moved, named: newName, root: root)) != nil else { continue }
                    remove(name, root: old)
                }
            }
        }

        /// Returns once every write and delete asked for so far is done.
        func drain() {
            queue.sync {}
        }

        // MARK: On the queue

        private func store(_ entry: Entry, named name: String, root: String) throws {
            try prepare()
            let project = projectFolder(root: root)
            try Self.makeFolder(project)
            try Self.writeAtomically(entry.encoded(), to: project.appending(path: name, directoryHint: .notDirectory))
        }

        private func remove(_ name: String, root: String) {
            let project = projectFolder(root: root)
            try? FileManager.default.removeItem(at: project.appending(path: name, directoryHint: .notDirectory))
            // An empty project folder goes too; one with a copy left in it stays.
            if let rest = try? FileManager.default.contentsOfDirectory(atPath: project.path(percentEncoded: false)), rest.isEmpty {
                try? FileManager.default.removeItem(at: project)
            }
        }

        /// The folder, once: private, out of Time Machine and out of Spotlight.
        private func prepare() throws {
            guard !isPrepared else { return }
            try Self.makeFolder(folder)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var url = folder
            try? url.setResourceValues(values)
            let marker = folder.appending(path: ".metadata_never_index", directoryHint: .notDirectory)
            if !FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)) {
                FileManager.default.createFile(atPath: marker.path(percentEncoded: false), contents: nil,
                                               attributes: [.posixPermissions: 0o600])
            }
            isPrepared = true
        }

        private static func makeFolder(_ url: URL) throws {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path(percentEncoded: false))
        }

        /// A new file made 0600 from the start (`Data.write(.atomic)` makes its own with the default mode), flushed to
        /// the disk, then put in the copy's place in one step: a crash leaves the old copy or the new, never half.
        static func writeAtomically(_ data: Data, to url: URL) throws {
            let path = url.path(percentEncoded: false)
            let temporary = url.deletingLastPathComponent()
                .appending(path: ".\(url.lastPathComponent).\(UUID().uuidString).tmp", directoryHint: .notDirectory)
                .path(percentEncoded: false)
            let descriptor = open(temporary, O_WRONLY | O_CREAT | O_EXCL, 0o600)
            guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            var failure: Int32 = 0
            data.withUnsafeBytes { buffer in
                var offset = 0
                while offset < buffer.count {
                    let written = Darwin.write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                    if written < 0 {
                        if errno == EINTR { continue }
                        failure = errno
                        return
                    }
                    offset += written
                }
            }
            if failure == 0, fsync(descriptor) != 0 { failure = errno }
            close(descriptor)
            if failure == 0, rename(temporary, path) != 0 { failure = errno }
            if failure != 0 {
                unlink(temporary)
                throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
            }
        }
    }
}
