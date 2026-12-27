import AppKit
import PDFKit

/// The links of a document that may leave Based: web and mail addresses. A document can be anyone's, and any other
/// scheme starts something on this Mac (`file:` runs a `.command` beside the document in Terminal).
nonisolated enum OutsideLink {
    static func mayOpen(_ url: URL) -> Bool {
        switch url.scheme?.lowercased() {
        case "http", "https": url.host?.isEmpty == false
        case "mailto": true
        default: false
        }
    }
}

/// Decides what a click on a link in a PDF does. Without a delegate PDFKit hands the link to `NSWorkspace`, whatever
/// it is. Links within the document don't come here: the view follows them itself.
@MainActor
final class PDFLinks: NSObject, @MainActor PDFViewDelegate {
    private let open: (URL) -> Void

    init(open: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }) {
        self.open = open
    }

    func pdfViewWillClick(onLink sender: PDFView, with url: URL) {
        if OutsideLink.mayOpen(url) { open(url) } else { NSSound.beep() }
    }

    /// A link to another PDF file by its path: not opened.
    func pdfViewOpenPDF(_ sender: PDFView, forRemoteGoToAction action: PDFActionRemoteGoTo) {
        NSSound.beep()
    }
}
