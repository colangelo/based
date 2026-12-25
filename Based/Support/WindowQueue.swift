import Foundation

/// Files handed over for windows that have not loaded yet, by the value each window was opened for (a project's ID, a
/// reader's first file), and the windows that could not load (#136). A window that fails shows its error and stays
/// open, and SwiftUI brings that very window forward when the same value is asked for again, without loading it
/// again: so a file for a failed window asks it to load again (`retry`) instead of waiting for a load that never comes.
struct WindowQueue<Window: Hashable, Retry> {
    enum Step {
        /// No window for it yet: open one.
        case open
        /// Its window is on the way, and takes the files when it loads.
        case wait
        /// Its window failed: run this to load it again, which takes the files or fails them.
        case retry(Retry)
    }

    private var pending: [Window: [URL]] = [:]
    private var failed: [Window: Retry] = [:]

    /// `files` are for `window` (none: only the window, as for a reader's own file).
    mutating func add(_ files: [URL], for window: Window) -> Step {
        if let retry = failed.removeValue(forKey: window) {
            pending[window, default: []] += files
            return .retry(retry)
        }
        if pending[window] != nil {
            pending[window]? += files
            return .wait
        }
        pending[window] = files
        return .open
    }

    /// The window is asked for again with nothing for it (a folder, a recent project): its retry if it failed, else
    /// nil. Nothing is kept, so a window already open is not taken for one on the way.
    mutating func retry(_ window: Window) -> Retry? {
        failed.removeValue(forKey: window)
    }

    /// The window loaded: the files to open in it.
    mutating func didLoad(_ window: Window) -> [URL] {
        failed[window] = nil
        return pending.removeValue(forKey: window) ?? []
    }

    /// The window could not load: the files that will not open. It shows its error until `retry` loads it again.
    mutating func didFail(_ window: Window, retry: Retry) -> [URL] {
        failed[window] = retry
        return pending.removeValue(forKey: window) ?? []
    }

    /// The window closed without loading: the files that will not open.
    mutating func didClose(_ window: Window) -> [URL] {
        failed[window] = nil
        return pending.removeValue(forKey: window) ?? []
    }
}
