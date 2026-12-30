import SwiftUI

/// Ink's Blood theme from Studio phone.html: paper, ink and one red. Square corners, heavy rules.
enum Ink {
    static let paperRGB: (UInt8, UInt8, UInt8) = (0xff, 0xf8, 0xf0)
    static let inkRGB: (UInt8, UInt8, UInt8) = (0x26, 0x15, 0x18)
    static let redRGB: (UInt8, UInt8, UInt8) = (0x99, 0x1b, 0x32)

    static let paper = color(paperRGB)
    static let ink = color(inkRGB)
    static let red = color(redRGB)
    /// 70% ink over paper, as `--muted`.
    static let muted = ink.opacity(0.7)
    /// 8% ink over paper, as `--soft`.
    static let soft = ink.opacity(0.08)

    static let rule: CGFloat = 3
    static let hair: CGFloat = 1
    static let margin: CGFloat = 18

    static func serif(_ size: CGFloat, _ weight: Font.Weight = .bold, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom("Georgia", size: size, relativeTo: style).weight(weight)
    }

    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    private static func color(_ c: (UInt8, UInt8, UInt8)) -> Color {
        Color(red: Double(c.0) / 255, green: Double(c.1) / 255, blue: Double(c.2) / 255)
    }
}

/// One primary action per screen: filled red, square, full width.
struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 52)
            .foregroundStyle(Ink.paper)
            .background(configuration.isPressed ? Ink.ink : Ink.red)
    }
}

/// Secondary actions: outlined, square.
struct OutlineButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Ink.mono(13, .semibold))
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .foregroundStyle(Ink.ink)
            .background(configuration.isPressed ? Ink.soft : Ink.paper)
            .overlay(Rectangle().stroke(Ink.ink, lineWidth: Ink.hair))
    }
}

/// A mono, letter-spaced red section label such as CONTINUE.
struct SectionLabel: View {
    let text: String
    var body: some View {
        Text(text.uppercased())
            .font(Ink.mono(13, .semibold))
            .tracking(2)
            .foregroundStyle(Ink.red)
            .accessibilityAddTraits(.isHeader)
    }
}
