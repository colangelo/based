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

    private(set) var projects: [RecentProject] = []

    private let defaultsKey = "RecentProjects"
    private let maxCount = 15

    private init() {
        load()
    }

    func project(withID id: RecentProject.ID) -> RecentProject? {
        projects.first { $0.id == id }
    }

    /// Adds (or bumps) a project the user just granted access to.
    @discardableResult
    func register(_ url: URL) throws -> RecentProject {
        let bookmark = try url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        let path = url.standardizedFileURL.path(percentEncoded: false).trimmingTrailingSlash

        var entry: RecentProject
        if let index = projects.firstIndex(where: { $0.path == path }) ?? movedProject(nowAt: path) {
            entry = projects.remove(at: index)
            entry.move(to: path)
            entry.bookmark = bookmark
            entry.name = url.lastPathComponent
            entry.lastOpened = .now
        } else {
            entry = RecentProject(id: UUID(), name: url.lastPathComponent, path: path, bookmark: bookmark, lastOpened: .now)
        }
        projects.insert(entry, at: 0)
        trim(to: maxCount, keeping: entry.id)
        save()
        return entry
    }

    /// A project whose folder is gone from where it was and is now at `path`. Not one with a window open: that window
    /// still shows the old place.
    private func movedProject(nowAt path: String) -> Int? {
        projects.firstIndex { project in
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
        let taken = Set(projects.map(\.path))
        return projects.filter { $0.path == path }.flatMap { $0.formerPaths ?? [] }.filter { !taken.contains($0) }
    }

    private func trim(to limit: Int, keeping id: RecentProject.ID? = nil) {
        let kept = Set(RecentList.kept(of: projects.map(\.id), limit: limit, open: OpenWindowsStore.shared.openProjects.union(id.map { [$0] } ?? [])))
        projects.removeAll { !kept.contains($0.id) }
    }

    func markOpened(_ id: RecentProject.ID) {
        guard let index = projects.firstIndex(where: { $0.id == id }) else { return }
        var entry = projects.remove(at: index)
        entry.lastOpened = .now
        projects.insert(entry, at: 0)
        save()
    }

    func remove(_ id: RecentProject.ID) {
        projects.removeAll { $0.id == id }
        save()
    }

    /// Clear Menu: all but the projects with a window open.
    func clear() {
        trim(to: 0)
        save()
    }

    /// Resolves the bookmark to a URL. The caller is responsible for
    /// starting/stopping security-scoped access.
    func resolveURL(for id: RecentProject.ID) throws -> URL {
        guard let index = projects.firstIndex(where: { $0.id == id }) else {
            throw RecentProjectError.notFound
        }
        var isStale = false
        let url = try URL(
            resolvingBookmarkData: projects[index].bookmark,
            options: [.withSecurityScope],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
        if isStale || !FileManager.default.fileExists(atPath: projects[index].path) {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            if let fresh = try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil) {
                projects[index].bookmark = fresh
                projects[index].move(to: url.standardizedFileURL.path(percentEncoded: false).trimmingTrailingSlash)
                projects[index].name = url.lastPathComponent
                save()
            }
        }
        return url
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([RecentProject].self, from: data)
        else { return }
        projects = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(projects) else { return }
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
