import Foundation

/// What an open file does about its file on disk, given what the tab holds: follow a change another app made, note
/// it, or ask before the tab's text is written over it or closed (#93, #94). Plain Foundation, so the `disk-sync`
/// logic suite checks it offscreen; `EditorBuffer` keeps the state and does what this says.
nonisolated enum DiskSync {
    /// The file on disk against the version of it the text is based on.
    enum Change {
        case unchanged
        /// Its new bytes, for a file kept as text; `nil` when only its date and size are compared, or it could
        /// not be told apart any other way.
        case modified(Data?)
        case deleted
    }

    /// What tells one version of a file from another without reading it.
    struct Stamp: Equatable {
        var modificationDate: Date?
        var size: Int?
    }

    /// The version of the file a tab's text is based on.
    struct Snapshot {
        /// `nil` for a version known by its bytes alone, as hot exit keeps it: the file is then compared by its bytes.
        var stamp: Stamp?
        /// SHA-256 of the bytes, for text files.
        var digest: Data?
    }

    /// The file on disk against `known`, and the version found there, which is the base of a text that follows it. The
    /// stamp is read before the bytes: read after them, a write in between would give the new version's date to the old
    /// version's bytes, and the file would count as unchanged from then on (#154). A file over `maxSize` is not read: a
    /// log that has grown to gigabytes would hold up the app at every change (#155).
    static func compare(
        with known: Snapshot?, maxSize: Int64, stamp: () -> Stamp?, read: () -> Data?, digest: (Data) -> Data
    ) -> (change: Change, found: Snapshot?) {
        guard let now = stamp() else { return (.deleted, nil) }
        guard let known else { return (.modified(nil), nil) }
        // A new date with the same bytes (a `touch`, a checkout of the same content) counts as unchanged, below.
        if known.stamp == now { return (.unchanged, known) }
        // Images and other files that aren't kept as text are compared by date and size only.
        guard known.digest != nil, Int64(now.size ?? 0) <= maxSize else { return (.modified(nil), nil) }
        guard let data = read() else { return (.deleted, nil) }
        let found = Snapshot(stamp: now, digest: digest(data))
        return (found.digest == known.digest ? .unchanged : .modified(data), found)
    }

    /// What the tab shows about the file on disk.
    struct Flags: Equatable {
        /// The file was deleted or moved away after it was opened.
        var isMissingOnDisk = false
        /// Another app changed the file under the tab's unsaved edits.
        var isChangedOnDisk = false
    }

    /// What the buffer does next about a change on disk.
    enum Response: Equatable {
        case none
        /// Read the file in again as the tab's text: the tab has no edits to lose. One undoable change.
        case reload
        /// Open the file again: it isn't text, which the buffer can't follow in place.
        case reopen
    }

    /// What a change on disk does to a tab. A tab without edits follows the file silently; one with edits keeps
    /// them and says the file changed, so Save asks. `isText` is whether the tab holds the file as editable text.
    static func respond(
        to change: Change, isText: Bool, isDirty: Bool, flags: Flags
    ) -> (flags: Flags, response: Response) {
        var flags = flags
        switch change {
        case .unchanged:
            // Includes a file put back as it was, as by switching back to the branch.
            flags = Flags()
            return (flags, .none)
        case .deleted:
            flags.isMissingOnDisk = true
            flags.isChangedOnDisk = false
            return (flags, .none)
        case .modified(let data):
            flags.isMissingOnDisk = false
            guard isText else { return (flags, .reopen) }
            if !isDirty, data != nil { return (Flags(), .reload) }
            // Edited here too: keep the edits, and say so before more are made on the old version.
            flags.isChangedOnDisk = true
            return (flags, .none)
        }
    }

    /// Whether Save asks before it writes: the file on disk is no longer the version the text is based on, so
    /// writing would replace another app's change. A deleted file is written again without asking.
    static func asksBeforeSaving(_ change: Change) -> Bool {
        if case .modified = change { true } else { false }
    }

    /// Whether closing the tab asks to save it. An edited file, or a text file deleted or moved away on disk since
    /// it was opened: its text is then nowhere else, and Reopen Closed Tab can't bring it back (#94). An image or
    /// other file shown, not edited, has nothing to save. An untitled tab asks when it has any text.
    static func needsSaving(isUntitled: Bool, isText: Bool, isEmpty: Bool, isDirty: Bool, isMissingOnDisk: Bool) -> Bool {
        if isUntitled { return !isEmpty }
        return isDirty || isText && isMissingOnDisk
    }

    /// A reload from disk as the undo history keeps it (#93). Undoing it brings back the text from before, which
    /// was based on the version of the file read before: that version is the base again, so the file another app
    /// changed is a change on disk under edits, and Save asks before writing over it. Redoing it takes the
    /// reloaded version back as the base.
    struct Reload<Snapshot> {
        /// The version the text was based on before the reload.
        let before: Snapshot
        /// The version the reload read.
        let after: Snapshot

        /// The version the text is based on once the reload is undone (`true`) or done again (`false`).
        func base(isUndone: Bool) -> Snapshot { isUndone ? before : after }

        /// The flags once the reload is undone or done again, with `change` the file on disk against the base
        /// then. An undo step never reads the file in again, so a file that differs from the base is flagged,
        /// as under edits, and Save asks: undone, the text from before is back, edited against the reloaded
        /// text; done again, the file may have changed once more since the reload.
        func flags(change: Change, flags: Flags) -> Flags {
            DiskSync.respond(to: change, isText: true, isDirty: true, flags: flags).flags
        }
    }
}
