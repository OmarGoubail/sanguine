import AppKit
import SwiftUI
import SanguineCore

/// Ink's seven themes. Blood is the default.
struct InkTheme: Identifiable, Equatable {
    let name: String
    let paper: RGB
    let ink: RGB
    let accent: RGB?
    var id: String { name }

    struct RGB: Equatable {
        let r: Double, g: Double, b: Double
        init(_ hex: UInt32) {
            r = Double((hex >> 16) & 0xFF) / 255
            g = Double((hex >> 8) & 0xFF) / 255
            b = Double(hex & 0xFF) / 255
        }
        init(r: Double, g: Double, b: Double) { self.r = r; self.g = g; self.b = b }
        var color: Color { Color(red: r, green: g, blue: b) }
        func mix(_ o: RGB, _ t: Double) -> RGB { RGB(r: r + (o.r - r) * t, g: g + (o.g - g) * t, b: b + (o.b - b) * t) }
    }

    static let all: [InkTheme] = [
        InkTheme(name: "Blood", paper: RGB(0xFFF8F0), ink: RGB(0x261518), accent: RGB(0x991B32)),
        InkTheme(name: "Ink", paper: RGB(0xFFFFFF), ink: RGB(0x101010), accent: nil),
        InkTheme(name: "Linen", paper: RGB(0xF6E7C9), ink: RGB(0x392416), accent: nil),
        InkTheme(name: "Sage", paper: RGB(0xD8E6D7), ink: RGB(0x142F28), accent: nil),
        InkTheme(name: "Slate", paper: RGB(0xDFE8F5), ink: RGB(0x152D50), accent: nil),
        InkTheme(name: "Ember", paper: RGB(0x311A19), ink: RGB(0xFFD6B6), accent: nil),
        InkTheme(name: "Night", paper: RGB(0x111519), ink: RGB(0xE0E5EA), accent: nil),
    ]

    static func named(_ n: String) -> InkTheme { all.first { $0.name == n } ?? all[0] }

    /// The server's highlight colors, drawn as translucent marks over any theme.
    static func highlight(_ name: String) -> Color {
        switch name {
        case "green": return Color(red: 0.36, green: 0.75, blue: 0.45)
        case "blue": return Color(red: 0.30, green: 0.62, blue: 0.92)
        case "red": return Color(red: 0.90, green: 0.33, blue: 0.36)
        case "purple": return Color(red: 0.66, green: 0.42, blue: 0.85)
        default: return Color(red: 0.98, green: 0.80, blue: 0.20)
        }
    }
}

/// Colors views read from the environment, resolved from the theme and appearance options.
struct Palette {
    let theme: InkTheme
    let soft: Bool
    let fine: Bool
    let rounded: Bool

    var paper: Color { theme.paper.color }
    /// Soft contrast mixes a fifth of the paper into the ink, as Ink does.
    var inkRGB: InkTheme.RGB { soft ? theme.ink.mix(theme.paper, 0.2) : theme.ink }
    var ink: Color { inkRGB.color }
    var accent: Color { (theme.accent ?? inkRGB).color }
    var muted: Color { inkRGB.mix(theme.paper, 0.27).color }
    var soft8: Color { inkRGB.mix(theme.paper, 0.92).color }
    var press: Color { inkRGB.mix(theme.paper, 0.8).color }
    var rule: CGFloat { fine ? 1 : 3 }
    var isDark: Bool { 0.2126 * theme.paper.r + 0.7152 * theme.paper.g + 0.0722 * theme.paper.b < 0.5 }
    var radius: CGFloat { rounded ? 6 : 0 }

    /// Recolors an engine page: 0 is ink, 255 is paper.
    func tint(_ page: EnginePage) -> CGImage? {
        let ink = inkRGB, paper = theme.paper
        var lut = [UInt32](repeating: 0, count: 256)
        for g in 0..<256 {
            let t = Double(g) / 255
            let c = ink.mix(paper, t)
            let r = UInt32((c.r * 255).rounded()), gg = UInt32((c.g * 255).rounded()), b = UInt32((c.b * 255).rounded())
            lut[g] = r | gg << 8 | b << 16 | 0xFF00_0000
        }
        let n = page.width * page.height
        var out = [UInt32](repeating: 0, count: n)
        page.pixels.withUnsafeBytes { src in
            let s = src.bindMemory(to: UInt8.self)
            lut.withUnsafeBufferPointer { l in
                for i in 0..<n { out[i] = l[Int(s[i])] }
            }
        }
        let data = out.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: page.width, height: page.height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: page.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

private struct PaletteKey: EnvironmentKey {
    static let defaultValue = Palette(theme: InkTheme.all[0], soft: false, fine: false, rounded: false)
}

extension EnvironmentValues {
    var palette: Palette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
}

enum Fonts {
    /// Registers the bundled Literata faces for the interface. The engine reads its own copies.
    static func register(prefix: String) {
        for face in ["Regular", "Italic", "Bold", "BoldItalic"] {
            let url = URL(fileURLWithPath: "\(prefix)-\(face).ttf") as CFURL
            CTFontManagerRegisterFontsForURL(url, .process, nil)
        }
    }

    static func serif(_ size: CGFloat, bold: Bool = false) -> Font {
        .custom(bold ? "Literata-Bold" : "Literata-Regular", size: size)
    }

    static func mono(_ size: CGFloat, bold: Bool = false) -> Font {
        .system(size: size, weight: bold ? .semibold : .regular, design: .monospaced)
    }

    static func ui(_ size: CGFloat, bold: Bool = false) -> Font {
        .system(size: size, weight: bold ? .semibold : .regular)
    }
}
