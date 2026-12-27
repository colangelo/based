import AppKit
import SwiftUI

/// Settings › About: the app's name and version, and the licenses of the
/// open-source code it ships with. No copyright line: Based combines its author's own code
/// with Silica's, whose notice is in the acknowledgements and in LICENSE (#82).
struct AboutSettingsView: View {
    @State private var shownLicense: Acknowledgement?

    var body: some View {
        Form {
            Section {
                VStack(spacing: 6) {
                    Image(nsImage: AppIconChoice.shared.currentImage)
                        .resizable()
                        .frame(width: 96, height: 96)
                    Text(AppInfo.name)
                        .font(.title2.weight(.semibold))
                    Text("Version \(AppInfo.version) (\(AppInfo.build))")
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }

            Section {
                ForEach(Acknowledgement.all) { acknowledgement in
                    LabeledContent {
                        Button("View License") { shownLicense = acknowledgement }
                    } label: {
                        Text(acknowledgement.name)
                        Text("\(acknowledgement.license) · \(acknowledgement.holder)")
                    }
                }
            } header: {
                Text("Acknowledgements")
            } footer: {
                Text("Based combines Silica with code from an unpublished macOS editor its author wrote in 2025. Its Markdown preview, terminal and updates are built on open-source projects, and the icon’s letters come from open fonts.")
            }
        }
        .sheet(item: $shownLicense) { acknowledgement in
            LicenseSheet(acknowledgement: acknowledgement)
        }
    }
}

/// The full license text of one project, scrollable and selectable.
private struct LicenseSheet: View {
    let acknowledgement: Acknowledgement
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(acknowledgement.name)
                    .font(.headline)
                Spacer()
                Link("Website", destination: acknowledgement.website)
            }
            ScrollView {
                Text(acknowledgement.text)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.primary.opacity(0.05)))
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560, height: 520)
    }
}

/// An open-source project Based includes, with its license files in
/// Resources/Licenses (copied as they are; the licenses require that).
struct Acknowledgement: Identifiable {
    let name: String
    let license: String
    let holder: String
    let website: URL
    /// Resource names (.txt) of its license and notice files, in order.
    let files: [String]

    var id: String { name }

    var text: String {
        files
            .compactMap { Bundle.main.url(forResource: $0, withExtension: "txt") }
            .compactMap { try? String(contentsOf: $0, encoding: .utf8) }
            .joined(separator: "\n\n" + String(repeating: "─", count: 60) + "\n\n")
    }

    static let all: [Acknowledgement] = [
        Acknowledgement(
            name: "Silica",
            license: "MIT License",
            holder: "Dinh Quang Hieu",
            website: URL(string: "https://github.com/dqhieu/Silica")!,
            files: ["Silica-LICENSE"]
        ),
        Acknowledgement(
            name: "swift-markdown",
            license: "Apache License 2.0",
            holder: "Apple Inc. and the Swift project authors",
            website: URL(string: "https://github.com/swiftlang/swift-markdown")!,
            files: ["swift-markdown-LICENSE", "swift-markdown-NOTICE"]
        ),
        Acknowledgement(
            name: "swift-cmark (cmark-gfm)",
            license: "BSD 2-Clause and others",
            holder: "John MacFarlane, GitHub, Inc.",
            website: URL(string: "https://github.com/swiftlang/swift-cmark")!,
            files: ["swift-cmark-COPYING"]
        ),
        Acknowledgement(
            name: "Sparkle",
            license: "MIT License and others",
            holder: "Andy Matuschak and the Sparkle Project contributors",
            website: URL(string: "https://sparkle-project.org")!,
            files: ["Sparkle-LICENSE"]
        ),
        Acknowledgement(
            name: "libghostty-vt",
            license: "MIT License",
            holder: "Mitchell Hashimoto and the Ghostty contributors",
            website: URL(string: "https://ghostty.org")!,
            files: ["ghostty-LICENSE"]
        ),
        Acknowledgement(
            name: "Mermaid",
            license: "MIT License",
            holder: "Knut Sveidqvist and others",
            website: URL(string: "https://mermaid.js.org")!,
            files: ["mermaid-LICENSE", "mermaid-THIRD-PARTY-NOTICES"]
        ),
        Acknowledgement(
            name: "Icon fonts",
            license: "SIL Open Font License 1.1",
            holder: "Iosevka, JetBrains Mono, Geist Mono, Monaspace Xenon, Kode Mono",
            website: URL(string: "https://openfontlicense.org")!,
            files: ["icon-fonts-OFL"]
        ),
    ]
}

/// Name and version from Info.plist.
enum AppInfo {
    private static func value(_ key: String) -> String? {
        Bundle.main.object(forInfoDictionaryKey: key) as? String
    }

    static var name: String { value("CFBundleName") ?? "Based" }
    static var version: String { value("CFBundleShortVersionString") ?? "—" }
    static var build: String { value("CFBundleVersion") ?? "—" }
}
