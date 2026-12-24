import SwiftUI
import UniformTypeIdentifiers

/// SF Symbol + tint for a file, colored like Xcode's project navigator. Folders
/// get the icon Finder shows for them.
struct FileIcon: View {
    let url: URL
    var isDirectory = false
    var isExpanded = false
    /// A symbolic link gets the icon of what it leads to, with a badge in the corner.
    var link: LinkState = .none
    var width: CGFloat = 16

    var body: some View {
        glyph.overlay(alignment: .bottomLeading) {
            if link.isLink { LinkBadge(isBroken: link.isBroken, width: width) }
        }
    }

    @ViewBuilder
    private var glyph: some View {
        if isDirectory {
            // Finder's icon for a link would be fetched for the link itself; the target's is the folder's.
            let source = if case .folder(let target) = link { target } else { url }
            Image(nsImage: FolderIcons.shared.icon(for: source))
                .resizable()
                .interpolation(.high)
                .frame(width: width, height: width)
        } else {
            // A file link looks like its target; a broken one has no type to go by.
            let named = if case .file(let target) = link { target } else { url }
            let (symbol, color) = link.isBroken
                ? ("doc", FileIconPalette.neutral)
                : Self.style(for: named, isDirectory: false, isExpanded: isExpanded)
            Image(systemName: symbol)
                .foregroundStyle(color)
                .frame(width: width, height: width)
        }
    }

    static func style(for url: URL, isDirectory: Bool, isExpanded: Bool) -> (String, Color) {
        typealias C = FileIconPalette
        if isDirectory {
            return ("folder", C.folder)
        }
        switch url.lastPathComponent.lowercased() {
        case "license", "license.md", "license.txt": return ("checkmark.seal", C.yellow)
        case ".gitignore", ".gitattributes": return ("arrow.triangle.branch", C.red)
        default: break
        }
        let ext = url.pathExtension.lowercased()
        switch ext {
        // Files whose language is XML or TOML but that read as settings, or that aren't code at all.
        case "plist", "xcconfig": return ("gearshape", C.steel)
        case "lock", "resolved": return ("lock", C.neutral)
        case "csv", "tsv": return ("tablecells", C.green)
        case "png", "jpg", "jpeg", "gif", "heic", "webp", "ico", "icns": return ("photo", C.mint)
        case "mp4", "mov", "m4v", "avi", "mkv", "webm", "mpg", "mpeg", "3gp": return ("film", C.purple)
        case "pdf": return ("doc.richtext", C.red)
        case "zip", "gz", "tar", "rar", "7z": return ("archivebox", C.brown)
        case "txt", "log": return ("doc.plaintext", C.neutral)
        default: break
        }
        // Every file Based highlights has its language's icon, by name (Justfile, Dockerfile) or extension.
        if let language = SyntaxLanguage(url: url) { return style(for: language) }
        // Images and videos open in their own tabs: also those the lists above don't name, whatever macOS calls one.
        if let type = UTType(filenameExtension: ext) {
            if type.conforms(to: .image) { return ("photo", C.mint) }
            if type.conforms(to: .movie) { return ("film", C.purple) }
        }
        return ("doc", C.neutral)
    }

    private static func style(for language: SyntaxLanguage) -> (String, Color) {
        typealias C = FileIconPalette
        let code = "chevron.left.forwardslash.chevron.right"
        return switch language {
        case .swift: ("swift", C.swift)
        case .javascript: ("curlybraces", C.yellow)
        case .typescript: ("curlybraces", C.blue)
        case .json, .jsonc: ("curlybraces.square", C.amber)
        case .markdown: ("text.alignleft", C.indigo)
        case .html, .xml: (code, C.pink)
        case .css: ("paintbrush", C.purple)
        case .python: (code, C.teal)
        case .go, .dart: (code, C.cyan)
        case .ruby, .java: (code, C.red)
        case .rust: (code, C.brown)
        case .kotlin, .csharp: (code, C.purple)
        case .php: (code, C.indigo)
        case .c, .cpp, .objectiveC: (code, C.blue)
        case .shell: ("terminal", C.green)
        case .yaml, .toml, .xcconfig: ("gearshape", C.steel)
        case .sql: ("cylinder", C.cyan)
        case .dockerfile: ("shippingbox", C.blue)
        case .makefile: ("hammer", C.brown)
        case .just: ("list.bullet.rectangle", C.amber)
        case .diff: ("plusminus", C.green)
        }
    }
}

/// The corner badge of a symbolic link, like Finder's alias arrow: an arrow on a round
/// chip in the window's own colors, so it reads on light and dark rows alike. A broken
/// link's chip is red with a cross in place of the arrow.
struct LinkBadge: View {
    let isBroken: Bool
    let width: CGFloat

    var body: some View {
        let size = max(width * 0.62, 9)
        ZStack {
            Circle().fill(isBroken ? FileIconPalette.red : Color(nsColor: .textBackgroundColor))
            Circle().strokeBorder(.primary.opacity(isBroken ? 0 : 0.45), lineWidth: 0.6)
            Image(systemName: isBroken ? "xmark" : "arrow.turn.up.right")
                .font(.system(size: size * 0.55, weight: .heavy))
                .foregroundStyle(isBroken ? Color.white : Color.primary)
        }
        .frame(width: size, height: size)
        .offset(x: -size * 0.1, y: size * 0.15)
        .accessibilityHidden(true)
    }
}

/// Finder's icons for folders: custom icons, packages and the system's special
/// folders look as they do there. Kept until the folder changes on disk or the project is refreshed.
@MainActor @Observable
final class FolderIcons {
    static let shared = FolderIcons()

    /// Read by every folder icon, so they are all fetched again after `reload()`.
    private var generation = 0
    @ObservationIgnored private var icons: [URL: NSImage] = [:]

    func icon(for url: URL) -> NSImage {
        _ = generation
        if let icon = icons[url] { return icon }
        let path = url.path(percentEncoded: false)
        // A folder still being named isn't on disk yet: the plain folder.
        let icon = FileManager.default.fileExists(atPath: path)
            ? NSWorkspace.shared.icon(forFile: path)
            : NSWorkspace.shared.icon(for: .folder)
        icons[url] = icon
        return icon
    }

    /// Forgets every icon; a folder's icon may have been changed in Finder.
    func reload() {
        guard !icons.isEmpty else { return }
        icons.removeAll()
        generation += 1
    }

    /// Forgets the icons of `folders` (paths) and of the folders right inside them. Finder sets a folder's
    /// icon in the folder (its `Icon\r` file) and on the folder's own entry, so the event names the folder
    /// or its parent.
    func forget(_ folders: Set<String>) {
        let count = icons.count
        icons = icons.filter { url, _ in
            let path = url.path(percentEncoded: false).trimmingTrailingSlash
            return !folders.contains(path) && !folders.contains((path as NSString).deletingLastPathComponent)
        }
        if icons.count != count { generation += 1 }
    }
}

/// Xcode-style icon colors: blue folders and orange Swift files, plus a hue per
/// file family, each with a deeper light-mode and a brighter dark-mode shade.
enum FileIconPalette {
    static let folder = dynamic(light: 0x3B8EEA, dark: 0x5AA5F5)
    static let swift = dynamic(light: 0xF05138, dark: 0xF4693F)

    static let blue = dynamic(light: 0x2F74C0, dark: 0x5E9BEA)
    static let cyan = dynamic(light: 0x0089AD, dark: 0x3EC3E6)
    static let teal = dynamic(light: 0x1F8A8A, dark: 0x4CC2C2)
    static let mint = dynamic(light: 0x2E9C78, dark: 0x5CC9A2)
    static let green = dynamic(light: 0x3A9150, dark: 0x63C27A)
    static let yellow = dynamic(light: 0xB88A00, dark: 0xEAC04A)
    static let amber = dynamic(light: 0xC26F0F, dark: 0xF09A45)
    static let red = dynamic(light: 0xCC3D3D, dark: 0xF06C66)
    static let pink = dynamic(light: 0xC2357F, dark: 0xF06AAE)
    static let purple = dynamic(light: 0x8A45C4, dark: 0xB582EE)
    static let indigo = dynamic(light: 0x5653C9, dark: 0x8784F5)
    static let brown = dynamic(light: 0x976236, dark: 0xC9976A)
    static let steel = dynamic(light: 0x5F7C9B, dark: 0x92ADC9)
    static let neutral = dynamic(light: 0x8A8D94, dark: 0xA2A5AC)

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1
            )
        })
    }
}
