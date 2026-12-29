import Foundation
import Observation

/// How every book looks on this phone: Studio phone.html's Aa sheet, without Flow, Columns or Hyphenation.
/// One value for all books. The reader builds the engine's page settings from it; previews never save it.
struct Appearance: Codable, Equatable {
    enum Theme: String, Codable, CaseIterable, Identifiable {
        case blood, ink, linen, sage, slate, ember, night
        var id: String { rawValue }
        var name: String { rawValue.capitalized }
    }

    var theme: Theme = .blood
    /// The engine's family: "serif" (Literata) or "sans" (Fira Sans).
    var family: String = "serif"
    /// Line height as a multiple of the type size.
    var leading: Double = 1.5
    var justify: Bool = false
    /// Points; the reader converts to device pixels.
    var typeSize: Double = 19
    /// Points on each side of the text.
    var margin: Double = 24

    static let standard = Appearance()

    static let typeSizes: ClosedRange<Double> = 13...32
    static let leadings: ClosedRange<Double> = 1.2...2.0
    /// Studio's Tight, Normal and Loose.
    static let spacings: [(name: String, leading: Double)] = [("Tight", 1.3), ("Normal", 1.5), ("Loose", 1.8)]
    /// Studio's Narrow, Medium and Wide.
    static let margins: [(name: String, points: Double)] = [("Narrow", 14), ("Medium", 24), ("Wide", 38)]
    static let families = ["serif", "sans"]

    init() {}

    /// Reads what it can and keeps the default for anything missing or out of range,
    /// so an older or damaged file never stops a book from opening.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Appearance.standard
        theme = (try? c.decodeIfPresent(Theme.self, forKey: .theme)) ?? d.theme
        let f = (try? c.decodeIfPresent(String.self, forKey: .family)) ?? d.family
        family = Self.families.contains(f) ? f : d.family
        leading = Self.clamped((try? c.decodeIfPresent(Double.self, forKey: .leading)) ?? nil, Self.leadings) ?? d.leading
        justify = (try? c.decodeIfPresent(Bool.self, forKey: .justify)) ?? d.justify
        typeSize = Self.clamped((try? c.decodeIfPresent(Double.self, forKey: .typeSize)) ?? nil, Self.typeSizes)?.rounded() ?? d.typeSize
        margin = Self.clamped((try? c.decodeIfPresent(Double.self, forKey: .margin)) ?? nil, 8...48) ?? d.margin
    }

    private static func clamped(_ v: Double?, _ r: ClosedRange<Double>) -> Double? {
        guard let v, v.isFinite else { return nil }
        return min(max(v, r.lowerBound), r.upperBound)
    }

    // MARK: Colors

    typealias RGB = (UInt8, UInt8, UInt8)

    /// Studio's THEMES: paper, ink and an accent. Themes without an accent use the ink.
    private var colors: (paper: RGB, ink: RGB, accent: RGB) {
        switch theme {
        case .blood: return ((0xff, 0xf8, 0xf0), (0x26, 0x15, 0x18), (0x99, 0x1b, 0x32))
        case .ink: return ((0xff, 0xff, 0xff), (0x10, 0x10, 0x10), (0x10, 0x10, 0x10))
        case .linen: return ((0xf6, 0xe7, 0xc9), (0x39, 0x24, 0x16), (0x39, 0x24, 0x16))
        case .sage: return ((0xd8, 0xe6, 0xd7), (0x14, 0x2f, 0x28), (0x14, 0x2f, 0x28))
        case .slate: return ((0xdf, 0xe8, 0xf5), (0x15, 0x2d, 0x50), (0x15, 0x2d, 0x50))
        case .ember: return ((0x31, 0x1a, 0x19), (0xff, 0xd6, 0xb6), (0xff, 0xd6, 0xb6))
        case .night: return ((0x11, 0x15, 0x19), (0xe0, 0xe5, 0xea), (0xe0, 0xe5, 0xea))
        }
    }

    var paperRGB: RGB { colors.paper }
    var inkRGB: RGB { colors.ink }
    var accentRGB: RGB { colors.accent }
    /// Light text on dark paper, for the status bar and system controls.
    var isDark: Bool { theme == .ember || theme == .night }

    /// Fira Sans ships only when the build copies it next to Literata; the engine looks for `fonts/FiraSans-*.ttf`.
    static var sansAvailable: Bool {
        guard let fonts = Bundle.main.resourceURL?.appendingPathComponent("fonts") else { return false }
        return FileManager.default.fileExists(atPath: fonts.appendingPathComponent("FiraSans-Regular.ttf").path)
    }
}

/// The saved appearance, at `<library root>/appearance.json`.
/// Only `save()` writes; changing `current` alone is a preview.
@MainActor @Observable
final class AppearanceStore {
    var current: Appearance
    private let file: URL

    init(root: URL) {
        file = root.appendingPathComponent("appearance.json")
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Appearance.self, from: data) {
            current = saved
        } else {
            current = .standard
        }
        if current.family == "sans" && !Appearance.sansAvailable { current.family = "serif" }
    }

    func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(current) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
