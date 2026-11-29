import Foundation

/// What a file system entry is as far as symbolic links go, read once when its node is made.
/// A link's own resource values describe the link, not what it points at, so a link to a
/// folder asked "are you a directory?" says no; this is where the target is looked at.
nonisolated enum LinkState: Equatable, Sendable {
    /// Not a link.
    case none
    /// A link that leads to a folder (possibly through other links).
    case folder(target: URL)
    /// A link that leads to a file.
    case file(target: URL)
    /// A link whose target doesn't exist; `target` is its absolute path.
    case broken(target: String)

    var isLink: Bool { self != .none }
    var isBroken: Bool { if case .broken = self { true } else { false } }

    /// The absolute path the link points at, for tooltips and messages.
    var targetPath: String? {
        switch self {
        case .none: nil
        case .folder(let target), .file(let target): target.path(percentEncoded: false).trimmingTrailingSlash
        case .broken(let target): target
        }
    }

    /// Reads `url` from the file system. `isDirectory` follows a link to its target.
    static func read(_ url: URL) -> (state: LinkState, isDirectory: Bool) {
        let path = url.path(percentEncoded: false).trimmingTrailingSlash
        guard (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true,
              let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: path)
        else {
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            return (.none, isDirectory)
        }
        // A relative target is relative to the folder holding the link.
        let target = destination.hasPrefix("/")
            ? URL(filePath: destination)
            : URL(filePath: destination, relativeTo: URL(filePath: path).deletingLastPathComponent())
        let absolute = target.standardizedFileURL.path(percentEncoded: false).trimmingTrailingSlash
        // `fileExists` follows every link on the way, so a link to a link settles here.
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: absolute, isDirectory: &isDirectory) else {
            return (.broken(target: absolute), false)
        }
        let resolved = URL(filePath: absolute, directoryHint: isDirectory.boolValue ? .isDirectory : .notDirectory)
        return isDirectory.boolValue ? (.folder(target: resolved), true) : (.file(target: resolved), false)
    }
}
