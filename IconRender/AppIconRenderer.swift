import AppKit

// Draws the app icon from the choices in Settings › General › App Icon. Two designs: the sheet (#140, the house icon
// family of ac/frontend#71: a page with a folded corner, a B and a cursor, in the theme's colors), and the letter (theme,
// cursor color, letter weight, letter font: the squircle tile, the letter, an alpha-only mask per font and weight drawn
// by `just icon-choices` and tinted with the theme's ink, and the cursor bar). This file is compiled into Based and
// into its Dock tile plug-in (BasedDockTile), so both draw the same icon; it uses nothing else of the app.
// `AppIconFont` and where its cursor starts are in AppIconGeometry.swift, generated with the masks.

/// Which icon: the page of the house icon family, or the letter with its four choices.
enum AppIconDesign: String, CaseIterable, Identifiable {
    case sheet, letter

    var id: Self { self }

    var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
}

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
    var design: AppIconDesign
    var theme: AppIconTheme
    var cursor: AppIconCursor
    var weight: AppIconWeight
    var font: AppIconFont

    /// The choice nothing is stored for: Based.app's own icon (Based/AppIcon.icon draws the same).
    static let standard = AppIconStyle(design: .sheet, theme: .system, cursor: .orange, weight: .light, font: .iosevka)
}

enum AppIconRenderer {
    /// Whether macOS is in Dark appearance, whatever appearance Based's own windows have.
    static var systemIsDark: Bool {
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        return CFPreferencesCopyAppValue("AppleInterfaceStyle" as CFString, kCFPreferencesAnyApplication) as? String == "Dark"
    }

    /// The icon for the style, 512 points (1024 px, as the Dock draws icons), or nil for the app bundle's own
    /// icon (the sheet in the System theme: macOS switches it between light and dark itself, and tints it) and when a
    /// file is missing from `resources` (Based.app/Contents/Resources).
    static func image(_ style: AppIconStyle, isDark: Bool, resources: URL) -> NSImage? {
        if style.design == .sheet, style.theme == .system { return nil }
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
        if style.design == .sheet { return renderSheet(style.theme, pixels: pixels) }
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

        beginTile(ctx, scale: scale)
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

        strokeTileEdge(ctx)
        return ctx.makeImage()
    }

    /// Turns the context to the 1024-unit canvas, y down, and draws the tile's shadow: a blurred copy of the tile, 12
    /// units down. Core Graphics takes its offset and blur in device units, and its offset's y up.
    private static func beginTile(_ ctx: CGContext, scale: CGFloat) {
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: 0, y: 1024)
        ctx.scaleBy(x: 1, y: -1)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -12 * scale), blur: 28 * scale, color: color(0x000000, 0.38))
        ctx.addPath(squircle)
        ctx.setFillColor(color(0x000000))
        ctx.fillPath()
        ctx.restoreGState()
    }

    private static func strokeTileEdge(_ ctx: CGContext) {
        ctx.addPath(squircle)
        ctx.setStrokeColor(color(0xFFFFFF, 0.10))
        ctx.setLineWidth(3)
        ctx.strokePath()
    }

    // MARK: The sheet, on the family's 128-unit canvas. Shapes and colors are those of Based/AppIcon.icon's layers.

    private struct SheetColors {
        var ground: [UInt32]
        var paper: [UInt32]
        /// The page's outline; none in light.
        var line: [UInt32]?
        var fold: [UInt32]
        var letter: UInt32
        var cursor: UInt32
    }

    private static func sheetColors(_ theme: AppIconTheme) -> SheetColors {
        let line: [UInt32] = [0xFFD5DA, 0xFF85A3, 0xFF527F]
        return switch theme {
        case .light, .system:
            SheetColors(ground: [0xFF93A1, 0xED4E78, 0x9D205F], paper: [0xFFFFFF, 0xFEF7F9, 0xFACFDB], line: nil,
                        fold: [0xFFDAE3, 0xFF92B4], letter: 0xA11853, cursor: 0xFF980C)
        case .dark:
            SheetColors(ground: [0x3B3242, 0x121522, 0x090B13], paper: [0x3B1E32, 0x3B1E32], line: line,
                        fold: line, letter: 0xFFD5DA, cursor: 0xFFBF4A)
        case .black:
            SheetColors(ground: [0x161617, 0x000000], paper: [0x1C1018, 0x1C1018], line: line,
                        fold: line, letter: 0xFFD5DA, cursor: 0xFFBF4A)
        }
    }

    private static func path(_ build: (CGMutablePath) -> Void) -> CGPath {
        let path = CGMutablePath()
        build(path)
        return path
    }

    private static func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

    private static let page = path { p in
        p.move(to: at(26, 37)); p.addQuadCurve(to: at(44, 19), control: at(26, 19))
        p.addLine(to: at(74, 19)); p.addQuadCurve(to: at(81, 22), control: at(78, 19))
        p.addLine(to: at(99, 40)); p.addQuadCurve(to: at(102, 48), control: at(102, 43))
        p.addLine(to: at(102, 92)); p.addQuadCurve(to: at(85, 109), control: at(102, 109))
        p.addLine(to: at(43, 109)); p.addQuadCurve(to: at(26, 92), control: at(26, 109))
        p.closeSubpath()
    }

    private static let fold = path { p in
        p.move(to: at(76, 19)); p.addLine(to: at(76, 34)); p.addQuadCurve(to: at(87, 45), control: at(76, 45))
        p.addLine(to: at(101.7, 45)); p.addQuadCurve(to: at(99, 40), control: at(101, 42))
        p.addLine(to: at(81, 22)); p.addQuadCurve(to: at(76, 19), control: at(78, 19))
        p.closeSubpath()
    }

    /// Its two counters are holes under the even-odd rule.
    private static let letterB = path { p in
        p.move(to: at(39, 50)); p.addQuadCurve(to: at(43, 46), control: at(39, 46)); p.addLine(to: at(55, 46))
        p.addCurve(to: at(65, 67), control1: at(71, 46), control2: at(74, 61))
        p.addCurve(to: at(56, 90), control1: at(77, 72), control2: at(73, 90))
        p.addLine(to: at(43, 90)); p.addQuadCurve(to: at(39, 86), control: at(39, 90)); p.closeSubpath()
        p.move(to: at(48, 54)); p.addLine(to: at(48, 64)); p.addLine(to: at(55, 64))
        p.addCurve(to: at(55, 54), control1: at(62.5, 64), control2: at(62.5, 54)); p.closeSubpath()
        p.move(to: at(48, 71)); p.addLine(to: at(48, 82)); p.addLine(to: at(56, 82))
        p.addCurve(to: at(56, 71), control1: at(65, 82), control2: at(65, 71)); p.closeSubpath()
    }

    /// Fills the clip with the family's gradient, laid over `box` from 20 % along its top to 75 % along its bottom.
    private static func fillClip(_ ctx: CGContext, _ colors: [UInt32], over box: CGRect) {
        ctx.saveGState()
        ctx.translateBy(x: box.minX, y: box.minY)
        ctx.scaleBy(x: box.width, y: box.height)
        let gradient = CGGradient(colorsSpace: colorSpace, colors: colors.map { color($0) } as CFArray, locations: nil)!
        ctx.drawLinearGradient(gradient, start: at(0.2, 0), end: at(0.75, 1),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.restoreGState()
    }

    private static func fill(_ ctx: CGContext, _ path: CGPath, _ colors: [UInt32], over box: CGRect) {
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        fillClip(ctx, colors, over: box)
        ctx.restoreGState()
    }

    private static func renderSheet(_ theme: AppIconTheme, pixels: Int) -> CGImage? {
        guard let ctx = context(pixels: pixels) else { return nil }
        let scale = CGFloat(pixels) / 1024
        let colors = sheetColors(theme)
        beginTile(ctx, scale: scale)
        fill(ctx, squircle, colors.ground, over: CGRect(x: 100, y: 100, width: 824, height: 824))

        ctx.saveGState()
        ctx.translateBy(x: 100, y: 100)
        ctx.scaleBy(x: 824 / 128, y: 824 / 128)
        let box = page.boundingBoxOfPath
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -10 * scale), blur: 24 * scale, color: color(0x000000, 0.28))
        ctx.addPath(page)
        ctx.setFillColor(color(colors.paper[0]))
        ctx.fillPath()
        ctx.restoreGState()
        fill(ctx, page, colors.paper, over: box)
        if let line = colors.line {
            fill(ctx, page.copy(strokingWithWidth: 6, lineCap: .butt, lineJoin: .round, miterLimit: 4), line, over: box)
        }
        fill(ctx, fold, colors.fold, over: fold.boundingBoxOfPath)
        ctx.addPath(letterB)
        ctx.setFillColor(color(colors.letter))
        ctx.fillPath(using: .evenOdd)
        ctx.move(to: at(83.5, 50))
        ctx.addLine(to: at(83.5, 94))
        ctx.setStrokeColor(color(colors.cursor))
        ctx.setLineWidth(5)
        ctx.setLineCap(.round)
        ctx.strokePath()
        ctx.restoreGState()

        strokeTileEdge(ctx)
        return ctx.makeImage()
    }
}
