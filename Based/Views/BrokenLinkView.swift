import SwiftUI

/// What a tab for a broken symbolic link shows, in place of a failed read.
struct BrokenLinkView: View {
    let name: String
    let target: String

    var body: some View {
        ContentUnavailableView(
            "Broken Link",
            systemImage: "link",
            description: Text("“\(name)” is a link to \(target), which doesn’t exist on this Mac.")
        )
    }
}
