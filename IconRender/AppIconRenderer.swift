import AppKit

// Draws the app icon from the four choices in Settings › General › App Icon (theme, cursor color, letter
// weight, letter font): the squircle tile, the letter (an alpha-only mask per font and weight, drawn by
// `just icon-choices`, tinted with the theme's ink) and the cursor bar. This file is compiled into Based and
// into its Dock tile plug-in (BasedDockTile), so both draw the same icon; it uses nothing else of the app.
// `AppIconFont` and where its cursor starts are in AppIconGeometry.swift, generated with the masks.

enum AppIconTheme: String, CaseIterable, Identifiable {
    /// Light or Dark, as macOS is (not as Based's own appearance setting is).
    case system, light, dark, black

    var id: Self { self }

    var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    /// The tile's gradient (top, bottom), the gloss's opacity at the top, and the letter's color.
    fileprivate var tile: (top: UInt32, bottom: UInt32, gloss: CGFloat, ink: UInt32) {
        switch self {
        case .light, .system: (0xF6F7F9, 0xD3D6DE, 0.5, 0x2B2D33)
        case .dark: (0x3B3E47, 0x17181C, 0.12, 0xC9CACE)
        case .black: (0x161617, 0x000000, 0.06, 0xC9CACE)
        }
    }
}

enum AppIconCursor: String, CaseIterable, Identifiable {
    case orange, yellow, purple, pink, blue
    /// An old terminal's phosphor green (ac's #28F709) and a bright red.
    case green, red

    var id: Self { self }

    var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    var rgb: UInt32 {
        switch self {
        case .yellow: 0xFFD600
        case .orange: 0xFF8A1F
        case .purple: 0x9B6DFF
        case .blue: 0x3D8BFF
        case .pink: 0xFF5FA2
        case .green: 0x28F709
        case .red: 0xFF2D2D
        }
    }
}

/// How heavy the icon's letter is.
enum AppIconWeight: String, CaseIterable, Identifiable {
    case extraLight, light, regular

    var id: Self { self }

    var title: String {
        switch self {
        case .extraLight: "ExtraLight"
        case .light: "Light"
        case .regular: "Regular"
        }
    }

    fileprivate var barHeight: CGFloat {
        switch self {
        case .extraLight: 36
        case .light: 46
        case .regular: 56
        }
    }
}

struct AppIconStyle: Equatable {
    var theme: AppIconTheme
    var cursor: AppIconCursor
    var weight: AppIconWeight
    var font: AppIconFont

    /// The choice nothing is stored for: Based.app's own icon (Based/AppIcon.icon draws the same).
    static let standard = AppIconStyle(theme: .light, cursor: .orange, weight: .light, font: .iosevka)
}

enum AppIconRenderer {
    /// Whether macOS is in Dark appearance, whatever appearance Based's own windows have.
    static var systemIsDark: Bool {
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        return CFPreferencesCopyAppValue("AppleInterfaceStyle" as CFString, kCFPreferencesAnyApplication) as? String == "Dark"
    }

    /// The icon for the style, 512 points (1024 px, as the Dock draws icons), or nil for the app bundle's own
    /// icon (the standard style) and when a file is missing from `resources` (Based.app/Contents/Resources).
    static func image(_ style: AppIconStyle, isDark: Bool, resources: URL) -> NSImage? {
        guard resolved(style, isDark: isDark) != .standard else { return nil }
        return drawn(style, isDark: isDark, points: 512, resources: resources)
    }

    /// The same drawn at any size, also for the standard style.
    static func drawn(_ style: AppIconStyle, isDark: Bool, points: CGFloat, resources: URL) -> NSImage? {
        let style = resolved(style, isDark: isDark)
        guard let cg = render(style, pixels: Int(points * 2), resources: resources) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: points, height: points))
    }

    /// `system` as the light or dark theme it is now.
    static func resolved(_ style: AppIconStyle, isDark: Bool) -> AppIconStyle {
        var style = style
        if style.theme == .system { style.theme = isDark ? .dark : .light }
        return style
    }

    // MARK: Drawing, on the 1024-unit canvas the masks and the geometry use, y down.

    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private static var masks: [String: CGImage] = [:]

    private static func mask(_ font: AppIconFont, _ weight: AppIconWeight, resources: URL) -> CGImage? {
        let name = "iconmask-\(font.rawValue)-\(weight.rawValue)"
        if let cached = masks[name] { return cached }
        guard let source = CGImageSourceCreateWithURL(resources.appending(path: "\(name).png") as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        masks[name] = image
        return image
    }

    private static func color(_ rgb: UInt32, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(colorSpace: colorSpace, components: [
            CGFloat((rgb >> 16) & 0xFF) / 255, CGFloat((rgb >> 8) & 0xFF) / 255, CGFloat(rgb & 0xFF) / 255, alpha,
        ])!
    }

    private static func context(pixels: Int) -> CGContext? {
        CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    }

    /// The tile's outline: the superellipse of exponent 5, 824 units across, in the middle of the canvas.
    private static let squircle: CGPath = {
        let path = CGMutablePath()
        let steps = 240
        for i in 0..<steps {
            let t = 2 * Double.pi * Double(i) / Double(steps)
            let c = cos(t), s = sin(t)
            let p = CGPoint(x: 512 + 412 * pow(abs(c), 0.4) * (c >= 0 ? 1 : -1),
                            y: 512 + 412 * pow(abs(s), 0.4) * (s >= 0 ? 1 : -1))
            if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        path.closeSubpath()
        return path
    }()

    /// `style.theme` must not be `system`.
    private static func render(_ style: AppIconStyle, pixels: Int, resources: URL) -> CGImage? {
        guard let mask = mask(style.font, style.weight, resources: resources),
              let ctx = context(pixels: pixels), let letter = context(pixels: pixels) else { return nil }
        let scale = CGFloat(pixels) / 1024
        let theme = style.theme.tile
        let canvas = CGRect(x: 0, y: 0, width: 1024, height: 1024)

        // The letter: the mask's coverage in the theme's ink, drawn upright into a layer of its own.
        letter.interpolationQuality = .high
        letter.draw(mask, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        letter.setBlendMode(.sourceIn)
        letter.setFillColor(color(theme.ink))
        letter.fill(CGRect(x: 0, y: 0, width: pixels, height: pixels))
        guard let tinted = letter.makeImage() else { return nil }

        ctx.interpolationQuality = .high
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: 0, y: 1024)
        ctx.scaleBy(x: 1, y: -1)

        // The shadow: a blurred copy of the tile, 12 units down. Core Graphics takes its offset and blur in
        // device units, and its offset's y up.
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -12 * scale), blur: 28 * scale, color: color(0x000000, 0.38))
        ctx.addPath(squircle)
        ctx.setFillColor(color(0x000000))
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(squircle)
        ctx.clip()
        let top = CGPoint(x: 0, y: 0), bottom = CGPoint(x: 0, y: 1024)
        ctx.drawLinearGradient(CGGradient(colorsSpace: colorSpace, colors: [color(theme.top), color(theme.bottom)] as CFArray,
                                          locations: [0, 1])!, start: top, end: bottom, options: [])

        ctx.saveGState()
        ctx.translateBy(x: 0, y: 1024)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(tinted, in: canvas)
        ctx.restoreGState()

        let bar = style.weight.barHeight
        ctx.setFillColor(color(style.cursor.rgb))
        ctx.addPath(CGPath(roundedRect: CGRect(x: style.font.cursorX(style.weight), y: 754, width: 284, height: bar),
                           cornerWidth: min(6, bar / 2), cornerHeight: min(6, bar / 2), transform: nil))
        ctx.fillPath()

        let gloss = CGGradient(colorsSpace: colorSpace, colors: [color(0xFFFFFF, theme.gloss), color(0xFFFFFF, 0), color(0xFFFFFF, 0)] as CFArray,
                               locations: [0, 0.45, 1])!
        ctx.drawLinearGradient(gloss, start: top, end: bottom, options: [])
        ctx.restoreGState()

        ctx.addPath(squircle)
        ctx.setStrokeColor(color(0xFFFFFF, 0.10))
        ctx.setLineWidth(3)
        ctx.strokePath()
        return ctx.makeImage()
    }
}
