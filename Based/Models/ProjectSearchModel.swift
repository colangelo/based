import Foundation
import Observation

/// What Find in Project looks for.
nonisolated struct SearchQuery: Equatable, Sendable {
    let text: String
    let isCaseSensitive: Bool

    private var options: NSString.CompareOptions { isCaseSensitive ? [.literal] : [.caseInsensitive] }

    /// The matches in `text` in order, up to `limit` of them. None overlap.
    func ranges(in text: NSString, limit: Int = .max) -> [NSRange] {
        var ranges: [NSRange] = []
        var location = 0
        while location < text.length, ranges.count < limit {
            let range = text.range(of: self.text, options: options, range: NSRange(location: location, length: text.length - location))
            guard range.location != NSNotFound, range.length > 0 else { break }
            ranges.append(range)
            location = NSMaxRange(range)
        }
        return ranges
    }

    /// Whether exactly `range` is a match.
    func matches(at range: NSRange, in text: NSString) -> Bool {
        guard NSMaxRange(range) <= text.length else { return false }
        return text.range(of: self.text, options: options.union(.anchored), range: range) == range
    }
}

/// One file's matches in Find in Project.
struct SearchFileResult: Identifiable, Sendable {
    let url: URL
    /// Path from the project root.
    let path: String
    let matches: [SearchMatch]

    var id: String { url.path(percentEncoded: false) }
}

struct SearchMatch: Identifiable, Sendable {
    let id: String
    /// 1-based line number.
    let line: Int
    /// The match in the file's text (UTF-16).
    let range: NSRange
    /// The line, trimmed and shortened around the match.
    let preview: String
    /// The match within `preview`.
    let previewRange: NSRange

    nonisolated static func id(_ index: Int, in file: URL) -> String {
        "\(file.path(percentEncoded: false))#\(index)"
    }
}

/// State behind Find in Project (⇧⌘F): the query and the matches across the
/// project's files, searched in the background as the query changes.
@Observable
final class ProjectSearchModel {
    let rootURL: URL

    var query = "" {
        didSet {
            guard query != oldValue else { return }
            notice = nil
            scheduleSearch()
        }
    }
    var isCaseSensitive = false {
        didSet {
            notice = nil
            scheduleSearch(after: .zero)
        }
    }

    /// The Replace field is shown, and the buttons that replace with it.
    var showsReplace = false
    var replacement = "" {
        didSet { if replacement != oldValue { notice = nil } }
    }
    /// Replace All is looking through the files, or writing them.
    var isReplacing = false
    /// What Replace All did, shown until something else is searched for.
    var notice: String?

    private(set) var results: [SearchFileResult] = []
    /// What `results` are the matches of; the field may have changed since.
    @ObservationIgnored private var resultsQuery: SearchQuery?
    private(set) var matchCount = 0
    private(set) var isSearching = false
    /// More matches exist than are listed.
    private(set) var isTruncated = false
    /// Only the files the index takes were searched (`ProjectFileIndex.maxFiles`).
    private(set) var isIndexLimited = false
    /// Files whose matches are folded away.
    var collapsedFiles: Set<URL> = []
    /// The current text of edited files, searched instead of what's on disk.
    @ObservationIgnored var unsavedTexts: () -> [URL: String] = { [:] }
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Files changed while the panel was hidden, so the results may be out of date.
    @ObservationIgnored private var isStale = false

    init(rootURL: URL) {
        self.rootURL = rootURL
    }

    /// What Replace All would do, or `nil` when there is nothing to replace.
    var replaceAllRequest: ProjectReplace.Request? {
        guard !query.isEmpty, matchCount > 0, !isReplacing,
              !(isCaseSensitive && query == replacement) else { return nil }
        return ProjectReplace.Request(query: SearchQuery(text: query, isCaseSensitive: isCaseSensitive), replacement: replacement)
    }

    /// Replaces a match or a file's matches in the list: what the list was searched for, with what's in the
    /// Replace field.
    var replaceListedRequest: ProjectReplace.Request? {
        guard !isReplacing else { return nil }
        return resultsQuery.map { ProjectReplace.Request(query: $0, replacement: replacement) }
    }

    /// Takes a replaced match off the list right away, rather than when the project has been searched again. The
    /// file's later matches move with it, so the next one can be replaced meanwhile.
    func removeReplaced(_ match: SearchMatch, in url: URL) {
        guard let index = results.firstIndex(where: { $0.url == url }) else { return }
        let change = (replacement as NSString).length - match.range.length
        let file = results[index]
        let matches = file.matches.filter { $0.id != match.id }.enumerated().map { number, other in
            var range = other.range
            if range.location > match.range.location { range.location += change }
            return SearchMatch(
                id: SearchMatch.id(number, in: url), line: other.line, range: range,
                preview: other.preview, previewRange: other.previewRange
            )
        }
        matchCount -= file.matches.count - matches.count
        if matches.isEmpty {
            results.remove(at: index)
        } else {
            results[index] = SearchFileResult(url: url, path: file.path, matches: matches)
        }
    }

    /// Searches again, e.g. after files changed on disk.
    func refresh() {
        guard !query.isEmpty else { return }
        scheduleSearch(after: .milliseconds(300))
    }

    /// Files changed while the panel is hidden: searching now would read the whole project for nobody.
    func markStale() {
        if !query.isEmpty { isStale = true }
    }

    /// Searches again if files changed while the panel was hidden.
    func refreshIfStale() {
        if isStale { refresh() }
    }

    private func scheduleSearch(after delay: Duration = .milliseconds(200)) {
        task?.cancel()
        isStale = false
        let query = SearchQuery(text: query, isCaseSensitive: isCaseSensitive)
        guard !query.text.isEmpty else {
            results = []
            resultsQuery = nil
            matchCount = 0
            isTruncated = false
            isIndexLimited = false
            isSearching = false
            return
        }
        isSearching = true
        let root = rootURL
        let overrides = unsavedTexts()
        task = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            let outcome = await runDetached {
                ProjectSearch.run(root: root, query: query, overrides: overrides)
            }
            guard let self, !Task.isCancelled else { return }
            self.results = outcome.files
            self.resultsQuery = query
            self.matchCount = outcome.matchCount
            self.isTruncated = outcome.isTruncated
            self.isIndexLimited = outcome.isIndexLimited
            self.isSearching = false
        }
    }
}

/// Plain-text search through the files Quick Open lists (so .gitignore applies).
nonisolated enum ProjectSearch {
    static let maxMatches = 2000
    static let maxFileSize = 5 * 1024 * 1024
    /// Context kept before a match in its preview: short, so the match stays visible
    /// in a narrow sidebar.
    private static let previewLead = 20
    private static let previewLength = 160

    struct Outcome: Sendable {
        var files: [SearchFileResult] = []
        var matchCount = 0
        var isTruncated = false
        var isIndexLimited = false
    }

    static func run(root: URL, query: SearchQuery, overrides: [URL: String]) -> Outcome {
        var outcome = Outcome()
        let listing = ProjectFileIndex.scan(root: root)
        outcome.isIndexLimited = listing.isLimited
        for item in listing.items {
            if Task.isCancelled { return Outcome() }
            guard let text = overrides[item.url] ?? readText(item.url) else { continue }
            let matches = search(text as NSString, for: query, file: item.url,
                                 limit: maxMatches - outcome.matchCount)
            guard !matches.isEmpty else { continue }
            outcome.files.append(SearchFileResult(url: item.url, path: item.path, matches: matches))
            outcome.matchCount += matches.count
            if outcome.matchCount >= maxMatches {
                outcome.isTruncated = true
                break
            }
        }
        return outcome
    }

    /// A file's text as the editor would show it, read the same safe way for search and replace: only a regular
    /// file, without blocking, up to `maxFileSize`.
    static func readText(_ url: URL) -> String? {
        guard let data = RegularFile.read(url, maxSize: maxFileSize), !data.isEmpty,
              !TextFile.looksBinary(data) else { return nil }
        return TextFile.decode(data)?.0
    }

    private static func search(_ text: NSString, for query: SearchQuery, file: URL, limit: Int) -> [SearchMatch] {
        var matches: [SearchMatch] = []
        // Line counting walks forward from the previous match.
        var line = 1
        var counted = 0
        // The current match's line: its range, where its text ends before the line break and where it starts after
        // the indentation. Worked out once per line, so 2,000 matches on a minified one-liner walk it once.
        var lineRange = NSRange(location: 0, length: 0)
        var contentsEnd = 0
        var contentStart = 0
        for range in query.ranges(in: text, limit: limit) {
            for index in counted..<range.location where text.character(at: index) == 0x0A { line += 1 }
            counted = range.location

            if range.location < lineRange.location || range.location >= NSMaxRange(lineRange) {
                lineRange = text.lineRange(for: NSRange(location: range.location, length: 0))
                contentsEnd = NSMaxRange(lineRange)
                while contentsEnd > lineRange.location,
                      [0x0A, 0x0D].contains(text.character(at: contentsEnd - 1)) { contentsEnd -= 1 }
                contentStart = lineRange.location
                while contentStart < contentsEnd, [0x20, 0x09].contains(text.character(at: contentStart)) { contentStart += 1 }
            }
            // Skip the indentation, then keep a window around the match.
            let start = max(min(contentStart, range.location), range.location - previewLead)
            let end = min(contentsEnd, max(NSMaxRange(range), start + previewLength))
            var preview = text.substring(with: NSRange(location: start, length: max(0, end - start)))
            var previewStart = range.location - start
            // The window cut off text before it, not just indentation.
            if start > contentStart {
                preview = "…" + preview
                previewStart += 1
            }
            let previewLength = min(range.length, (preview as NSString).length - previewStart)

            matches.append(SearchMatch(
                id: SearchMatch.id(matches.count, in: file),
                line: line,
                range: range,
                preview: preview,
                previewRange: NSRange(location: previewStart, length: max(0, previewLength))
            ))
        }
        return matches
    }
}
