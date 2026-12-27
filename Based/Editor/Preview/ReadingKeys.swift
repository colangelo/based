import AppKit

/// What a plain letter does in a preview that is shown alone (#147). Beside its text, letters go to the text.
nonisolated enum ReadingKey: Equatable, CaseIterable {
    case lineDown, lineUp
    case halfPageDown, halfPageUp
    case top, bottom
    case nextHeading, previousHeading
    case links
    case back, forward
    case edit

    var letter: Character {
        switch self {
        case .lineDown: "j"
        case .lineUp: "k"
        case .halfPageDown: "d"
        case .halfPageUp: "u"
        case .top: "g"
        case .bottom: "G"
        case .nextHeading: "n"
        case .previousHeading: "p"
        case .links: "f"
        case .back: "h"
        case .forward: "l"
        case .edit: "e"
        }
    }

    /// As in View › Read Preview.
    var title: String {
        switch self {
        case .lineDown: "Line Down"
        case .lineUp: "Line Up"
        case .halfPageDown: "Half a Page Down"
        case .halfPageUp: "Half a Page Up"
        case .top: "Top of the Page"
        case .bottom: "Bottom of the Page"
        case .nextHeading: "Next Heading"
        case .previousHeading: "Previous Heading"
        case .links: "Open a Link by Letter"
        case .back: "Back"
        case .forward: "Forward"
        case .edit: "Edit the Text"
        }
    }

    init?(letter: Character) {
        guard let key = Self.allCases.first(where: { $0.letter == letter }) else { return nil }
        self = key
    }

    /// A key held down goes on scrolling; anything else is done once.
    var repeats: Bool {
        switch self {
        case .lineDown, .lineUp, .halfPageDown, .halfPageUp, .nextHeading, .previousHeading: true
        default: false
        }
    }

    /// The Latin letter a key press types: with ⇧ a capital; none with ⌘, ⌥ or ⌃. On a layout of another script it's
    /// the letter the key has with ⌘, as for the shortcuts.
    static func letter(of event: NSEvent) -> Character? {
        guard event.type == .keyDown, event.modifierFlags.isDisjoint(with: [.command, .option, .control]) else { return nil }
        func latin(_ text: String?) -> Character? {
            guard let text, text.count == 1, let letter = text.first, letter.isASCII, letter.isLetter else { return nil }
            return letter
        }
        if let letter = latin(event.characters) { return letter }
        // Digits and signs are what they are; only another script's letter stands for a Latin one.
        guard event.characters?.first?.isLetter == true, let letter = latin(event.characters(byApplyingModifiers: .command)) else { return nil }
        return event.modifierFlags.contains(.shift) ? Character(letter.uppercased()) : Character(letter.lowercased())
    }
}

/// The letters shown on the links in view, and what has been typed of one.
nonisolated struct LinkHints: Equatable {
    /// Those under the fingers first.
    static let alphabet = Array("fjdkslaghrueiwoqptyvncmxbz")
    /// As many as two letters can tell apart.
    static let limit = 26 * 26

    let labels: [String]
    private(set) var typed = ""

    /// One letter each if that is enough, else some with two: no label is the start of another.
    init(count: Int) {
        let count = min(max(count, 0), Self.limit)
        let letters = Self.alphabet
        guard count > letters.count else {
            labels = letters.prefix(count).map { String($0) }
            return
        }
        // Each letter that starts a pair gives up its own place for 26.
        let pairs = Int((Double(count - letters.count) / Double(letters.count - 1)).rounded(.up))
        let singles = letters.dropLast(pairs).map { String($0) }
        let doubles = letters.suffix(pairs).flatMap { first in letters.map { String([first, $0]) } }
        labels = Array((singles + doubles).prefix(count))
    }

    enum Outcome: Equatable {
        case open(Int)
        /// More is to come: the links whose letters start with what has been typed.
        case narrowed
        case none
    }

    mutating func type(_ letter: Character) -> Outcome {
        let next = typed + letter.lowercased()
        if let index = labels.firstIndex(of: next) { return .open(index) }
        guard labels.contains(where: { $0.hasPrefix(next) }) else { return .none }
        typed = next
        return .narrowed
    }
}

/// The places links were followed from, for going back to them and forward again, as in a browser.
nonisolated struct ReadingTrail<Place: Equatable> {
    private(set) var back: [Place] = []
    private(set) var forward: [Place] = []
    static var limit: Int { 100 }

    /// A link was followed at `place`.
    mutating func follow(from place: Place) {
        back.append(place)
        if back.count > Self.limit { back.removeFirst(back.count - Self.limit) }
        forward = []
    }

    /// Where to go back to from `place`, which is then the next one forward.
    mutating func goBack(from place: Place) -> Place? {
        guard let target = back.popLast() else { return nil }
        forward.append(place)
        return target
    }

    mutating func goForward(from place: Place) -> Place? {
        guard let target = forward.popLast() else { return nil }
        back.append(place)
        return target
    }
}

/// ⌘+, ⌘− and ⌘0 on an HTML page.
nonisolated enum PageZoom {
    case larger, smaller, reset

    private static let steps: [Double] = [0.5, 0.67, 0.75, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3]

    /// The next step from `zoom`, as in Safari; the last one stays.
    func applied(to zoom: Double) -> Double {
        switch self {
        case .larger: Self.steps.first { $0 > zoom + 0.01 } ?? Self.steps.last!
        case .smaller: Self.steps.last { $0 < zoom - 0.01 } ?? Self.steps.first!
        case .reset: 1
        }
    }
}
