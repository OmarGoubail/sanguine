import Foundation
import SanguineCore

/// Type and page settings that each book can set for itself. The default applies to every book that has no
/// setting of its own.
struct BookType: Codable, Equatable {
    var size = 20.0
    /// "serif" (Literata) or "sans" (Fira Sans), as the desk protocol names them.
    var family = PageSettings.defaultFamily
    var spacing = "Normal"
    var margins = "Normal"
    /// Left by default: justified lines in a narrow measure leave wide gaps.
    var align = "Left"
    /// Auto, One or Two. A window too narrow for two keeps this choice and shows one.
    var columns = "Auto"
    /// Flip turns whole pages. Scroll reads as one long column and keeps `columns` for Flip.
    var flow = "Flip"

    static let sizes: [Double] = [14, 16, 18, 20, 22, 24, 28, 32, 36]
    static let families = [("serif", "Literata"), ("sans", "Fira Sans")]

    var leading: Double {
        switch spacing {
        case "Tight": return 1.3
        case "Loose": return 1.75
        default: return PageSettings.defaultLeading
        }
    }

    var familyName: String { Self.families.first { $0.0 == family }?.1 ?? family }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = BookType()
        size = min(max(try c.decodeIfPresent(Double.self, forKey: .size) ?? d.size, 12), 40)
        family = try c.decodeIfPresent(String.self, forKey: .family) ?? d.family
        spacing = try c.decodeIfPresent(String.self, forKey: .spacing) ?? d.spacing
        margins = try c.decodeIfPresent(String.self, forKey: .margins) ?? d.margins
        align = try c.decodeIfPresent(String.self, forKey: .align) ?? d.align
        columns = try c.decodeIfPresent(String.self, forKey: .columns) ?? d.columns
        flow = try c.decodeIfPresent(String.self, forKey: .flow) ?? d.flow
    }
}

/// The settings one book keeps for itself. A missing field follows the default.
struct TypeOverride: Codable, Equatable {
    var size: Double?
    var family: String?
    var spacing: String?
    var margins: String?
    var align: String?
    var columns: String?
    var flow: String?

    var count: Int { [size as Any?, family, spacing, margins, align, columns, flow].compactMap { $0 }.count }

    func applied(to d: BookType) -> BookType {
        var t = d
        if let size { t.size = min(max(size, 12), 40) }
        if let family { t.family = family }
        if let spacing { t.spacing = spacing }
        if let margins { t.margins = margins }
        if let align { t.align = align }
        if let columns { t.columns = columns }
        if let flow { t.flow = flow }
        return t
    }

    /// The fields of `t` that differ from the default `d`.
    init(_ t: BookType, from d: BookType) {
        size = t.size != d.size ? t.size : nil
        family = t.family != d.family ? t.family : nil
        spacing = t.spacing != d.spacing ? t.spacing : nil
        margins = t.margins != d.margins ? t.margins : nil
        align = t.align != d.align ? t.align : nil
        columns = t.columns != d.columns ? t.columns : nil
        flow = t.flow != d.flow ? t.flow : nil
    }
}

/// Reading settings, kept in `settings.json` beside the library. The file belongs to this Mac, so the device
/// settings live here too.
struct Settings: Codable, Equatable {
    // All books
    var theme = "Blood"
    var softContrast = false
    var fineRules = false
    /// Studio's corners are square. A saved Soft choice is kept.
    var roundedCorners = false
    var type = BookType()
    // This book, by EPUB digest
    var books: [String: TypeOverride] = [:]
    // This device
    var quiet = false
    var sidebar = true
    var sideTab = "contents"
    var libraryView = "home"

    init() {}

    private enum CodingKeys: String, CodingKey {
        case theme, softContrast, fineRules, roundedCorners, type, books, quiet, sidebar, sideTab, libraryView
        // Earlier versions kept one type size and a pages mode for all books.
        case typeSize, pages
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Settings()
        theme = try c.decodeIfPresent(String.self, forKey: .theme) ?? d.theme
        softContrast = try c.decodeIfPresent(Bool.self, forKey: .softContrast) ?? d.softContrast
        fineRules = try c.decodeIfPresent(Bool.self, forKey: .fineRules) ?? d.fineRules
        roundedCorners = try c.decodeIfPresent(Bool.self, forKey: .roundedCorners) ?? d.roundedCorners
        if let t = try c.decodeIfPresent(BookType.self, forKey: .type) {
            type = t
        } else {
            if let size = try c.decodeIfPresent(Double.self, forKey: .typeSize) { type.size = min(max(size, 12), 40) }
            switch try c.decodeIfPresent(String.self, forKey: .pages) {
            case "Single": type.columns = "One"
            case "Spread": type.columns = "Two"
            default: break
            }
        }
        books = try c.decodeIfPresent([String: TypeOverride].self, forKey: .books) ?? [:]
        quiet = try c.decodeIfPresent(Bool.self, forKey: .quiet) ?? d.quiet
        sidebar = try c.decodeIfPresent(Bool.self, forKey: .sidebar) ?? d.sidebar
        sideTab = try c.decodeIfPresent(String.self, forKey: .sideTab) ?? d.sideTab
        libraryView = try c.decodeIfPresent(String.self, forKey: .libraryView) ?? d.libraryView
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(theme, forKey: .theme)
        try c.encode(softContrast, forKey: .softContrast)
        try c.encode(fineRules, forKey: .fineRules)
        try c.encode(roundedCorners, forKey: .roundedCorners)
        try c.encode(type, forKey: .type)
        try c.encode(books, forKey: .books)
        try c.encode(quiet, forKey: .quiet)
        try c.encode(sidebar, forKey: .sidebar)
        try c.encode(sideTab, forKey: .sideTab)
        try c.encode(libraryView, forKey: .libraryView)
    }

    func type(for digest: String) -> BookType { books[digest]?.applied(to: type) ?? type }

    /// Changes one book's settings. A value equal to the default follows the default again.
    mutating func setType(_ digest: String, _ change: (inout BookType) -> Void) {
        var t = type(for: digest)
        change(&t)
        let o = TypeOverride(t, from: type)
        books[digest] = o.count == 0 ? nil : o
    }

    /// Reset appearance: the look every book shares goes back to Ink's defaults. Type, books and device
    /// choices stay.
    mutating func resetLook() {
        let d = Settings()
        theme = d.theme
        softContrast = d.softContrast
        fineRules = d.fineRules
        roundedCorners = d.roundedCorners
    }

    /// The book's settings become the default. Other books keep their own settings.
    mutating func makeDefault(_ digest: String) {
        type = type(for: digest)
        books[digest] = nil
    }
}
