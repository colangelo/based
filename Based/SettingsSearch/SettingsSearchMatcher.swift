import Foundation

/// One thing the search can open: a setting row, or (with no `rowID`) a whole pane.
struct SettingsSearchEntry: Identifiable, Hashable {
    /// The row's id in its pane (`.settingsRow(id)`), or "pane.<pane>" for a pane.
    let id: String
    let title: String
    /// The section the row sits in, shown beside the pane's name in the results.
    let section: String
    let pane: SettingsView.Pane
    let synonyms: [String]
    let isPane: Bool

    init(_ id: String, _ title: String, section: String, pane: SettingsView.Pane, _ synonyms: [String] = []) {
        self.id = id
        self.title = title
        self.section = section
        self.pane = pane
        self.synonyms = synonyms
        self.isPane = false
    }

    init(pane: SettingsView.Pane, _ synonyms: [String] = []) {
        self.id = "pane.\(pane.rawValue)"
        self.title = pane.title
        self.section = ""
        self.pane = pane
        self.synonyms = synonyms
        self.isPane = true
    }
}

/// Which entries a typed text finds, best first. Pure: no UI, so a harness can run it.
///
/// Every word of the text must start a word of the entry's title, section, a synonym or its pane's name.
/// An entry ranks by its weakest word: the title (6 when the whole title starts with the text, 5 for a word of
/// it), then the section (4), a synonym (3), the pane (2). Case and diacritics are ignored.
enum SettingsSearchMatcher {
    static func results(for query: String, in entries: [SettingsSearchEntry]) -> [SettingsSearchEntry] {
        let text = normalized(query)
        let tokens = words(text)
        guard !tokens.isEmpty else { return [] }

        var scored: [(entry: SettingsSearchEntry, tier: Int, index: Int)] = []
        for (index, entry) in entries.enumerated() {
            let title = words(normalized(entry.title))
            let section = words(normalized(entry.section))
            let synonyms = entry.synonyms.flatMap { words(normalized($0)) }
            let pane = words(normalized(entry.pane.title))

            var weakest = Int.max
            for token in tokens {
                let tier: Int
                if title.contains(where: { $0.hasPrefix(token) }) { tier = 5 }
                else if section.contains(where: { $0.hasPrefix(token) }) { tier = 4 }
                else if synonyms.contains(where: { $0.hasPrefix(token) }) { tier = 3 }
                else if pane.contains(where: { $0.hasPrefix(token) }) { tier = 2 }
                else { weakest = 0; break }
                weakest = min(weakest, tier)
            }
            guard weakest > 0 else { continue }
            let tier = normalized(entry.title).hasPrefix(text) ? 6 : weakest
            scored.append((entry, tier, index))
        }
        return scored.sorted {
            if $0.tier != $1.tier { return $0.tier > $1.tier }
            if $0.entry.title.count != $1.entry.title.count { return $0.entry.title.count < $1.entry.title.count }
            return $0.index < $1.index
        }.map(\.entry)
    }

    /// Lowercase, without accents, and with the typographic apostrophe made plain.
    static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func words(_ text: String) -> [String] {
        text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}
