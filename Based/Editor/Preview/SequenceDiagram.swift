import Foundation
import JavaScriptCore

/// Draws Mermaid sequence diagrams (` ```mermaid ` blocks that start with
/// `sequenceDiagram`) as SVG for the Markdown preview.
///
/// The drawing is done by Mermaid itself, bundled with only its sequence diagrams (see
/// `scripts/mermaid/build.sh`). It runs in a JavaScriptCore context of its own, which
/// has no page, files or network to reach. The boundary is the preview page, which
/// never runs a Markdown file's scripts; the check on what Mermaid draws (`SVGCheck`)
/// is a second line behind it.
nonisolated struct SequenceDiagram: Sendable {
    /// An `<svg>` element made of nothing but shapes and text.
    let svg: String
    /// Its natural width in px, where its text is `fontSize` px.
    let width: Double

    /// The size of the text in a drawing, Mermaid's default.
    static let fontSize = 16.0

    // A document can come from anyone, and Mermaid takes seconds and megabytes on a
    // large diagram. So a document's diagrams are drawn in reading order until one of
    // these caps is reached; the rest show as code, as a diagram that can't be drawn does.

    /// Diagrams drawn per document, counting those Mermaid turns down.
    static let maxDiagramsPerDocument = 20
    /// The diagrams' source per document, in UTF-8 bytes.
    static let maxSourcePerDocument = 200_000
    /// One drawing, in UTF-8 bytes. A larger one shows as code.
    static let maxSVGSize = 2_000_000

    /// Mermaid, loaded by the first diagram drawn.
    static let mermaid = Renderer(scriptURL: Bundle.main.url(forResource: "mermaid-sequence.min", withExtension: "js"))

    /// Whether a fenced code block may be a sequence diagram. Cheap, so that a file
    /// without one never loads Mermaid; Mermaid has the last word, as comments, front
    /// matter and directives can all come before `sequenceDiagram`.
    static func isCandidate(_ code: String, fenceName: String?) -> Bool {
        // The rest of the line after the fence can hold more than the name.
        fenceName?.split(whereSeparator: \.isWhitespace).first?.lowercased() == "mermaid"
            && code.contains("sequenceDiagram")
    }

    /// Draws a document's candidate blocks (`codes`, in reading order) up to the caps,
    /// and gives the drawings by their code. A block without one shows as code. Stops
    /// between diagrams once the task is cancelled: a newer render has taken over.
    static func draw(_ codes: [String], renderer: Renderer = SequenceDiagram.mermaid) async -> [String: SequenceDiagram] {
        var drawings: [String: SequenceDiagram] = [:]
        var tried: Set<String> = []
        var source = 0
        for code in codes {
            // The same block twice is drawn once.
            guard !tried.contains(code) else { continue }
            tried.insert(code)
            source += code.utf8.count
            guard !Task.isCancelled, tried.count <= maxDiagramsPerDocument, source <= maxSourcePerDocument else { break }
            drawings[code] = await renderer.draw(code)
        }
        return drawings
    }

    /// Nil unless `svg` is made of nothing but shapes and text, and no larger than `maxSVGSize`.
    init?(svg: String, width: Double) {
        guard width.isFinite, width > 0, svg.utf8.count <= Self.maxSVGSize, SVGCheck.isSafe(svg) else { return nil }
        self.svg = svg
        self.width = width
    }

    // MARK: Mermaid

    /// Mermaid, loaded on its first drawing and kept for the next ones and for each
    /// refresh while typing. It runs on a serial queue of its own: a large diagram takes
    /// seconds, and holds that queue rather than a thread of the pool that the rest of
    /// Based's background work shares. Nothing is exported to its context.
    actor Renderer {
        private let queue = DispatchSerialQueue(label: "ac.based.mermaid", qos: .userInitiated)
        nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

        private let scriptURL: URL?
        private var function: JSValue?
        private var hasLoaded = false

        init(scriptURL: URL?) {
            self.scriptURL = scriptURL
        }

        /// Nil if `code` isn't a valid sequence diagram, is one Mermaid can't draw, or
        /// draws to something `init?(svg:width:)` turns down; or if the render it's for
        /// was cancelled while waiting for its turn.
        func draw(_ code: String) -> SequenceDiagram? {
            guard !Task.isCancelled, let function = loadedFunction(),
                  let drawing = function.call(withArguments: [code]),
                  let svg = drawing.objectForKeyedSubscript("svg"), svg.isString,
                  let width = drawing.objectForKeyedSubscript("width"), width.isNumber else { return nil }
            return SequenceDiagram(svg: svg.toString(), width: width.toDouble())
        }

        private func loadedFunction() -> JSValue? {
            if !hasLoaded {
                hasLoaded = true
                if let scriptURL, let script = try? String(contentsOf: scriptURL, encoding: .utf8),
                   let context = JSContext() {
                    context.evaluateScript(script, withSourceURL: scriptURL)
                    function = context.objectForKeyedSubscript("drawSequenceDiagram").flatMap { $0.isObject ? $0 : nil }
                }
            }
            return function
        }
    }
}

/// Lets a drawing into the page only if it's made of nothing but shapes and text.
///
/// Mermaid escapes the text of a diagram and checks its own output, but that text can
/// come from anyone, so Based doesn't count on it: a drawing with a script, a link, a
/// style sheet, or anything that loads from elsewhere is turned down as a whole. What
/// is let in is what Mermaid 13's sequence diagrams are made of.
nonisolated private final class SVGCheck: NSObject, XMLParserDelegate {
    private static let namespace = "http://www.w3.org/2000/svg"
    /// Below the root, which is the only `svg`.
    private static let elements: Set<String> = [
        "g", "path", "rect", "circle", "ellipse", "polygon", "polyline", "line", "text", "tspan", "title", "desc",
    ]
    private static let attributes: Set<String> = [
        "viewBox", "width", "height", "preserveAspectRatio", "class", "id", "role",
        "transform", "x", "y", "x1", "y1", "x2", "y2", "cx", "cy", "r", "rx", "ry",
        "dx", "dy", "d", "points", "fill", "fill-opacity", "fill-rule", "clip-rule", "stroke",
        "stroke-width", "stroke-dasharray", "stroke-dashoffset", "stroke-linecap",
        "stroke-linejoin", "stroke-miterlimit", "stroke-opacity", "opacity", "filter", "color",
        "font-family", "font-size", "font-weight", "font-style", "text-anchor",
        "dominant-baseline", "text-decoration", "letter-spacing", "pointer-events", "xml:space",
    ]
    /// The data- attributes Mermaid's sequence diagrams write. Not `data-line`, which
    /// the preview's own script reads.
    private static let dataAttributes: Set<String> = ["data-id", "data-ast", "data-color-id", "data-p", "data-mermaid-version"]
    /// The CSS functions in the root's `style`: colors and arithmetic, none of which loads anything.
    private static let styleFunctions: Set<String> = [
        "var", "calc", "clamp", "min", "max", "color-mix", "color", "hsl", "hsla", "rgb", "rgba",
    ]

    private var isSafe = true
    private var depth = 0
    /// In a `title` or `desc`, which hold text only: an HTML page reads markup in them as HTML.
    private var isInTextOnly = false

    static func isSafe(_ svg: String) -> Bool {
        // Nothing before the root element, such as a document type.
        guard svg.hasPrefix("<svg") else { return false }
        let check = SVGCheck()
        let parser = XMLParser(data: Data(svg.utf8))
        parser.delegate = check
        return parser.parse() && check.isSafe
    }

    private func reject(_ parser: XMLParser) {
        isSafe = false
        parser.abortParsing()
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        let isRoot = depth == 0
        depth += 1
        // One root, an svg in SVG's namespace; no other svg below it.
        let isAllowedHere = isRoot ? name == "svg" && attributes["xmlns"] == Self.namespace : Self.elements.contains(name)
        guard !isInTextOnly, isAllowedHere,
              attributes.allSatisfy({ Self.isAllowed($0.key, $0.value, onRoot: isRoot) }) else { return reject(parser) }
        isInTextOnly = name == "title" || name == "desc"
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        depth -= 1
        isInTextOnly = false
    }

    private static func isAllowed(_ name: String, _ value: String, onRoot: Bool) -> Bool {
        // Mermaid's data- and aria- attributes hold names from the diagram, which
        // nothing in the page reads as a style or a link.
        if dataAttributes.contains(name) || name.hasPrefix("aria-") { return true }
        // A backslash can spell `url(` another way in CSS.
        guard !value.contains("\\"), value.range(of: "url(", options: .caseInsensitive) == nil else { return false }
        switch name {
        case "xmlns": return onRoot
        case "style": return onRoot && isRootStyle(value)
        default: return attributes.contains(name)
        }
    }

    /// The root's `style` as Mermaid writes it: its `max-width`, and custom properties
    /// of its own (`--_`, not the page's `--mermaid-` or `--width`) whose values use only
    /// `styleFunctions`, so not `image-set()`, `-webkit-image-set()` or `src()`.
    private static func isRootStyle(_ style: String) -> Bool {
        style.split(separator: ";").allSatisfy { declaration in
            guard let colon = declaration.firstIndex(of: ":") else { return declaration.allSatisfy(\.isWhitespace) }
            let property = declaration[..<colon].trimmingCharacters(in: .whitespaces)
            return (property == "max-width" || property.hasPrefix("--_"))
                && usesOnlyStyleFunctions(declaration[declaration.index(after: colon)...])
        }
    }

    /// A function is a name followed by `(`. CSS escapes are already turned down.
    private static func usesOnlyStyleFunctions(_ value: Substring) -> Bool {
        var name = ""
        for character in value {
            if character == "(" {
                if !name.isEmpty, !styleFunctions.contains(name.lowercased()) { return false }
                name = ""
            } else if character.isLetter || character.isNumber || character == "-" || character == "_" {
                name.append(character)
            } else {
                name = ""
            }
        }
        return true
    }

    // An HTML page doesn't read these as XML does, so what's in them could turn into markup.
    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) { reject(parser) }
    func parser(_ parser: XMLParser, foundComment comment: String) { reject(parser) }
    func parser(_ parser: XMLParser, foundProcessingInstructionWithTarget target: String, data: String?) { reject(parser) }
}
