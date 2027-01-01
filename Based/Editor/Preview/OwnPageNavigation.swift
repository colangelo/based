import WebKit

/// Tells the page a preview loads from a string from any other navigation of its web view: a page can send itself on,
/// as by `<meta http-equiv="refresh">`. The page is let through for as long as it is starting, not once: when two loads
/// follow closely, either's check may come first, or only the second's (as `DocumentPreview.loadsInPlace`).
final class OwnPageNavigation {
    /// The policy of a page Based writes: nothing in it loads anything, the style sheet apart, moves its addresses or
    /// sends a form (neither of the last two falls back on `default-src`, #171).
    static let policy = "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'"

    private var starting: WKNavigation?

    /// `navigation` is what the web view gave for the page just asked for.
    func started(_ navigation: WKNavigation?) { starting = navigation }

    /// It has committed or failed. An older one, which a newer load took over from, changes nothing.
    func didEnd(_ navigation: WKNavigation?) {
        if navigation === starting { starting = nil }
    }

    func allows(_ action: WKNavigationAction) -> Bool {
        starting != nil && action.navigationType == .other && action.targetFrame?.isMainFrame == true
            && action.request.url?.absoluteString == "about:blank"
    }
}
