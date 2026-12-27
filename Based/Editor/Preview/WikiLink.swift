import Foundation

/// A `[[wikilink]]` to another file in the project, as notes apps write them:
/// `[[note]]`, `[[folder/note.md]]`, `[[note#Heading]]`, `[[#Heading]]` for a place in
/// the same file, and `[[note|the text to show]]`.
///
/// It names a file, not where the file is, so which one it means is only worked out
/// when it's clicked: see `file(from:in:searchingBelow:)`. The document may be anyone's, so
/// the name is only ever compared with the names in a folder, never made into a path or a URL.
nonisolated struct WikiLink: Equatable, Sendable {
    /// The file's name, with or without its extension and the folders above it. Empty
    /// for a link within the file.
    let path: String
    let heading: String?
    /// The text shown for the link.
    let label: String

    /// The longest a link can be, in bytes between its brackets; longer ones stay text.
    static let maxLength = 1024

    /// From what's between the brackets; `nil` if that names nothing.
    init?(_ content: String) {
        let parts = content.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        // "#Chapter#Section" is a heading under another; the last one is where to go.
        let target = parts[0].split(separator: "#", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        path = target[0]
        // "#^id" is a paragraph marked in Obsidian: the link goes to the file.
        heading = target.dropFirst().last.flatMap { $0.isEmpty || $0.hasPrefix("^") ? nil : $0 }
        guard !path.isEmpty || heading != nil else { return nil }
        if parts.count > 1, !parts[1].isEmpty {
            label = parts[1]
        } else {
            label = path.isEmpty ? String(parts[0].drop { $0 == "#" }) : parts[0]
        }
    }

    // MARK: In text

    enum Piece: Equatable {
        case text(String)
        case link(WikiLink)
    }

    /// Splits text at the wikilinks in it. An embed (`![[image.png]]`) isn't one.
    /// One pass over the bytes, however long the line and whatever brackets it has.
    static func pieces(of text: String) -> [Piece] {
        let bytes = Array(text.utf8)
        let openBracket = UInt8(ascii: "["), closeBracket = UInt8(ascii: "]")
        func string(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }
        var pieces: [Piece] = []
        var plainStart = 0
        /// Just after the last "[[" that no other bracket has followed.
        var contentStart: Int?
        var index = 0
        while index < bytes.count {
            let isPair = index + 1 < bytes.count && bytes[index + 1] == bytes[index]
            if bytes[index] == openBracket {
                contentStart = isPair ? index + 2 : nil
                // In "[[[a", the last two open it.
                let isTriple = isPair && index + 2 < bytes.count && bytes[index + 2] == openBracket
                index += isPair && !isTriple ? 2 : 1
            } else if bytes[index] == closeBracket {
                if isPair, let start = contentStart, index - start <= maxLength,
                   !(start >= 3 && bytes[start - 3] == UInt8(ascii: "!")), let link = WikiLink(string(start..<index)) {
                    if plainStart < start - 2 { pieces.append(.text(string(plainStart..<(start - 2)))) }
                    pieces.append(.link(link))
                    plainStart = index + 2
                    index += 2
                } else {
                    index += 1
                }
                contentStart = nil
            } else {
                index += 1
            }
        }
        if plainStart < bytes.count { pieces.append(.text(string(plainStart..<bytes.count))) }
        return pieces
    }

    // MARK: As a URL

    /// The preview page's links have URLs of this scheme, which only Based's preview handles.
    static let scheme = "based-wikilink"

    /// In every link the preview makes, new at each launch. A document may write a link of this scheme itself, in
    /// HTML, with a text that says something else; it can't know this, so its link goes nowhere.
    private static let key = UUID().uuidString

    var url: URL? {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "key", value: Self.key), URLQueryItem(name: "path", value: path)]
            + (heading.map { [URLQueryItem(name: "heading", value: $0)] } ?? [])
        return components.url
    }

    init?(url: URL) {
        guard url.scheme == Self.scheme,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              items.first(where: { $0.name == "key" })?.value == Self.key else { return nil }
        path = items.first { $0.name == "path" }?.value ?? ""
        heading = items.first { $0.name == "heading" }?.value
        label = path
        guard !path.isEmpty || heading != nil else { return nil }
    }

    // MARK: Finding the file

    /// What may be left out of a file's name, the likeliest first; none left out
    /// comes before them all.
    private static let extensions = ["", ".md", ".markdown", ".mdown", ".mdx"]

    /// The file the link in `document` means: by its path from the document's folder,
    /// or else from `root`, or else (`searchingBelow`) the one nearest the top of `root` whose
    /// path ends that way. Reads the disk, and the whole project if it comes to that.
    ///
    /// Never a file outside `root`: `..` stops there, a folder that is a symbolic link isn't gone into, and what's
    /// found is a regular file whose real path, every link followed, is in the real `root`. That path is what comes
    /// back, so a file and a link to it are one tab.
    func file(from document: URL, in root: URL, searchingBelow: Bool = true) -> URL? {
        let names = path.split(separator: "/").map(String.init).filter { $0 != "." }
        guard let name = names.last, name != ".." else { return nil }
        let folders = Array(names.dropLast())
        let rootPath = root.path(percentEncoded: false).trimmingTrailingSlash
        let documentFolder = document.deletingLastPathComponent().path(percentEncoded: false).trimmingTrailingSlash
        guard let realRoot = Self.realPath(rootPath) else { return nil }
        var starts: [[String]] = [[]]
        if !path.hasPrefix("/"), documentFolder.hasPrefix(rootPath + "/") {
            starts.insert(documentFolder.dropFirst(rootPath.count).split(separator: "/").map(String.init), at: 0)
        }
        for start in starts {
            if let found = Self.file(name, in: folders, from: start, rootPath: rootPath, realRoot: realRoot) {
                return URL(filePath: found, directoryHint: .notDirectory)
            }
        }
        guard searchingBelow, !folders.contains("..") else { return nil }

        let foldedName = Self.folded(name)
        let foldedFolders = folders.map(Self.folded)
        var best: (rank: Int, depth: Int, path: String)?
        // The index Quick Open and Find in Project use, with its cap and its rule for links. In order of path, so
        // the first of several as good is always the same one.
        for item in ProjectFileIndex.scan(root: root).items {
            let components = item.path.split(separator: "/").map(String.init)
            guard components.count > folders.count, let last = components.last,
                  let rank = Self.rank(of: last, for: name, folded: foldedName),
                  components.dropLast().suffix(folders.count).map(Self.folded) == foldedFolders else { continue }
            if let best, (best.rank, best.depth) <= (rank, components.count) { continue }
            guard let path = Self.file(at: item.url.path(percentEncoded: false), rootPath: rootPath, realRoot: realRoot) else { continue }
            best = (rank, components.count, path)
        }
        return best.map { URL(filePath: $0.path, directoryHint: .notDirectory) }
    }

    /// Goes down from a folder by the names in it, not by putting a path together: on
    /// a disk that ignores case, that would find the file under a name that isn't quite
    /// its own, and open it in a second tab. `start` is the folder's path from `rootPath`.
    private static func file(
        _ name: String, in folders: [String], from start: [String], rootPath: String, realRoot: String
    ) -> String? {
        var steps = start
        func path() -> String { ([rootPath] + steps).joined(separator: "/") }
        for name in folders {
            if name == ".." {
                // Not above the root.
                guard steps.popLast() != nil else { return nil }
            } else {
                guard let next = entries(name, extensions: [""], in: path()).first(where: { isFolder(path() + "/" + $0) }) else { return nil }
                steps.append(next)
            }
        }
        let folder = path()
        return entries(name, extensions: extensions, in: folder).lazy
            .compactMap { file(at: folder + "/" + $0, rootPath: rootPath, realRoot: realRoot) }.first
    }

    /// The names in a folder that fit the one in a link, the best first.
    private static func entries(_ name: String, extensions: [String], in folder: String) -> [String] {
        let foldedName = folded(name)
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [])
            .compactMap { entry in rank(of: entry, for: name, folded: foldedName, extensions: extensions).map { ($0, entry) } }
            .sorted { $0 < $1 }
            .map(\.1)
    }

    /// A folder itself: `attributesOfItem` doesn't follow a link.
    private static func isFolder(_ path: String) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.type] as? FileAttributeType == .typeDirectory
    }

    /// The regular file at `path`, if it is really in the root, by the path every link on the way leads to. As a path
    /// from `rootPath`, the way the project's own files are named (`/tmp/x`, not `/private/tmp/x`).
    private static func file(at path: String, rootPath: String, realRoot: String) -> String? {
        let realFolder = realRoot == "/" ? "/" : realRoot + "/"
        guard let real = realPath(path), real.hasPrefix(realFolder),
              (try? FileManager.default.attributesOfItem(atPath: real))?[.type] as? FileAttributeType == .typeRegular else { return nil }
        return (rootPath == "/" ? "/" : rootPath + "/") + real.dropFirst(realFolder.count)
    }

    /// Whether `root` is the home folder or holds it, by their real paths: a disk that ignores case has one folder
    /// under many names. True when either can't be read, so that nothing is searched.
    static func holdsHome(_ root: URL, home: String) -> Bool {
        guard let realRoot = realPath(root.path(percentEncoded: false)), let realHome = realPath(home) else { return true }
        let folder = realRoot == "/" ? "/" : realRoot.lowercased() + "/"
        return (realHome.lowercased() + "/").hasPrefix(folder)
    }

    private static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// How well a file's name fits the one in a link, 0 being best; `nil` if it doesn't.
    private static func rank(
        of candidate: String, for name: String, folded foldedName: String, extensions: [String] = extensions
    ) -> Int? {
        let foldedCandidate = folded(candidate)
        for (index, suffix) in extensions.enumerated() where foldedCandidate == foldedName + suffix {
            return index * 2 + (candidate == name + suffix ? 0 : 1)
        }
        return nil
    }

    /// Case doesn't count, nor does the typographic punctuation that the Markdown
    /// parser puts in the text, the link's name included, for what was typed.
    private static func folded(_ name: String) -> String {
        var name = name.lowercased()
        guard !name.utf8.allSatisfy({ $0 < 0x80 }) else { return name }
        for (typographic, plain) in [("‘", "'"), ("’", "'"), ("“", "\""), ("”", "\""), ("–", "--"), ("—", "---"), ("…", "...")] {
            name = name.replacingOccurrences(of: typographic, with: plain)
        }
        return name
    }
}
