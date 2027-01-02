import Foundation
import Observation

struct RecentProject: Codable, Identifiable, Hashable {
    var id: UUID
    var name: String
    var path: String
    var bookmark: Data
    var lastOpened: Date
    /// See `RecentList.formerPaths`; `nil` for a project that never moved.
    var formerPaths: [String]?
    /// The folder was opened only for a file in it: kept for its window, its tabs and its unsaved text, but not a
    /// recent project (#180). `nil` for a project.
    var openedForFile: Bool?

    mutating func move(to newPath: String) {
        let former = RecentList.formerPaths(formerPaths ?? [], movedFrom: path, to: newPath)
        formerPaths = former.isEmpty ? nil : former
        path = newPath
    }

    /// Path with the user's real home directory abbreviated to `~`.
    var displayPath: String {
        let home = RealHome.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }
}

enum RecentProjectError: LocalizedError {
    case notFound

    var errorDescription: String? {
        "This project is no longer in the recent projects list."
    }
}

/// Persists the projects the user has opened as security-scoped bookmarks,
/// so the sandboxed app can reopen them across launches.
@Observable
final class RecentProjectsStore {
    static let shared = RecentProjectsStore()

    /// The recent projects: what Open Recent and the welcome window list, and what a file from outside can belong to.
    var projects: [RecentProject] { entries.filter { $0.openedForFile != true } }

    /// Those, and the folders opened only for a file in them.
    private var entries: [RecentProject] = []

    private let defaultsKey = "RecentProjects"
    private let maxCount = 15

    private init() {
        load()
    }

    func project(withID id: RecentProject.ID) -> RecentProject? {
        entries.first { $0.id == id }
    }

    /// Whether the folder at `path` is known only for a file opened in it; `nil` when it isn't known.
    func isOpenedForFile(path: String) -> Bool? {
        entries.first { $0.path == path }.map { $0.openedForFile == true }
    }

    /// Adds (or bumps) a project the user just granted access to. `forFile`: its folder opens only to show a file in
    /// it, which doesn't make it a recent project.
    @discardableResult
    func register(_ url: URL, forFile: Bool = false) throws -> RecentProject {
        let bookmark = try url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        let path = url.standardizedFileURL.path(percentEncoded: false).trimmingTrailingSlash

        var entry: RecentProject
        if let index = entries.firstIndex(where: { $0.path == path }) ?? movedProject(nowAt: path) {
            entry = entries.remove(at: index)
            entry.move(to: path)
            entry.bookmark = bookmark
            entry.name = url.lastPathComponent
            entry.lastOpened = .now
            let stays = RecentList.isOpenedForFile(isNew: false, before: entry.openedForFile == true, nowForFile: forFile)
            entry.openedForFile = stays ? true : nil
        } else {
            entry = RecentProject(id: UUID(), name: url.lastPathComponent, path: path, bookmark: bookmark, lastOpened: .now)
            entry.openedForFile = forFile ? true : nil
        }
        entries.insert(entry, at: 0)
        trim(to: maxCount, keeping: entry.id)
        save()
        return entry
    }

    /// A project whose folder is gone from where it was and is now at `path`. Not one with a window open: that window
    /// still shows the old place.
    private func movedProject(nowAt path: String) -> Int? {
        entries.firstIndex { project in
            guard !FileManager.default.fileExists(atPath: project.path), !OpenWindowsStore.shared.openProjects.contains(project.id)
            else { return false }
            var isStale = false
            let url = try? URL(resolvingBookmarkData: project.bookmark, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                               relativeTo: nil, bookmarkDataIsStale: &isStale)
            return url?.standardizedFileURL.path(percentEncoded: false).trimmingTrailingSlash == path
        }
    }

    /// Where the project at `path` was before, but for a place that is another project's now.
    func formerPaths(ofProjectAt path: String) -> [String] {
        let taken = Set(entries.map(\.path))
        return entries.filter { $0.path == path }.flatMap { $0.formerPaths ?? [] }.filter { !taken.contains($0) }
    }

    /// The folders opened for a file have room of their own: they never push a project out.
    private func trim(to limit: Int, keeping id: RecentProject.ID? = nil) {
        let open = OpenWindowsStore.shared.openProjects.union(id.map { [$0] } ?? [])
        let folders = entries.filter { $0.openedForFile == true }
        let kept = Set(RecentList.kept(of: projects.map(\.id), limit: limit, open: open)
            + RecentList.kept(of: folders.map(\.id), limit: limit, open: open))
        entries.removeAll { !kept.contains($0.id) }
    }

    func markOpened(_ id: RecentProject.ID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        var entry = entries.remove(at: index)
        entry.lastOpened = .now
        entries.insert(entry, at: 0)
        save()
    }

    func remove(_ id: RecentProject.ID) {
        entries.removeAll { $0.id == id }
        save()
    }

    /// Clear Menu: all but the entries with a window open.
    func clear() {
        trim(to: 0)
        save()
    }

    /// Resolves the bookmark to a URL. The caller is responsible for
    /// starting/stopping security-scoped access.
    func resolveURL(for id: RecentProject.ID) throws -> URL {
        guard let index = entries.firstIndex(where: { $0.id == id }) else {
            throw RecentProjectError.notFound
        }
        var isStale = false
        let url = try URL(
            resolvingBookmarkData: entries[index].bookmark,
            options: [.withSecurityScope],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
        if isStale || !FileManager.default.fileExists(atPath: entries[index].path) {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            if let fresh = try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil) {
                entries[index].bookmark = fresh
                entries[index].move(to: url.standardizedFileURL.path(percentEncoded: false).trimmingTrailingSlash)
                entries[index].name = url.lastPathComponent
                save()
            }
        }
        return url
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([RecentProject].self, from: data)
        else { return }
        entries = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        UserDefaults.standard.set(data, forKey: defaultsKey)
    }
}

enum RealHome {
    /// The user's home directory (not the sandbox container).
    static let path: String = {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            return String(cString: dir)
        }
        return NSHomeDirectory()
    }()
}

nonisolated extension String {
    var trimmingTrailingSlash: String {
        count > 1 && hasSuffix("/") ? String(dropLast()) : self
    }
}
