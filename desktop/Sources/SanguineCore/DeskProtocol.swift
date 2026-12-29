import Foundation

/// The page settings the desk protocol takes: four dimensions in device pixels, then the typography.
/// `family` is "serif" (Literata) or "sans" (Fira Sans), `leading` is the line height in ems (1.2 to 2.0).
public struct PageSettings: Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var size: Double
    public var margin: Double
    public var family: String
    public var leading: Double
    public var justify: Bool

    public static let defaultFamily = "serif"
    public static let defaultLeading = 1.5

    public init(width: Int, height: Int, size: Double, margin: Double,
                family: String = PageSettings.defaultFamily, leading: Double = PageSettings.defaultLeading, justify: Bool = true) {
        self.width = width
        self.height = height
        self.size = size
        self.margin = margin
        self.family = family
        self.leading = leading
        self.justify = justify
    }

    /// The request fields: all seven on every open and resize, so a preview and its cancellation name the same layout.
    var fields: [String: Any] {
        ["width": width, "height": height, "size": size, "margin": margin, "family": family, "leading": leading, "justify": justify]
    }
}

/// One engine-drawn page: 8-bit grayscale, black ink on white, row-major.
public struct EnginePage: Sendable {
    public let width: Int
    public let height: Int
    public let pixels: Data
    public let progress: String
    public let percentage: Double
    public let text: String
    public let spine: Int
    /// Selectable clusters in reading order of the reply. Empty when the engine sends none.
    public let cells: [Cell]

    /// The chapter fingerprint in `progress`, or "" for another format.
    public var chapterHash: String { Position.parse(progress)?.hash ?? "" }
}

/// One selectable cluster: chapter text bytes `start..<end`, a rectangle in page pixels, and its line.
public struct Cell: Equatable, Sendable {
    public let start: Int
    public let end: Int
    public let x: Double, y: Double, w: Double, h: Double
    public let row: Int
}

/// One heading of the table of contents. `spine` is -1 for a heading without a target.
public struct ContentsItem: Equatable, Sendable, Identifiable {
    public let index: Int
    public let label: String
    public let depth: Int
    public let spine: Int
    public let fragment: String
    public var id: Int { index }
    public var enabled: Bool { spine >= 0 }

    public init(index: Int, label: String, depth: Int, spine: Int, fragment: String) {
        self.index = index; self.label = label; self.depth = depth; self.spine = spine; self.fragment = fragment
    }
}

/// What lies under a point: the note text, empty when none, and whether an internal link is there.
public struct NoteHit: Equatable, Sendable {
    public let text: String
    public let link: Bool
    public init(text: String, link: Bool) { self.text = text; self.link = link }
}

public enum EngineError: Error, CustomStringConvertible {
    /// The engine answered `{"ok":false}`.
    case refused(String)
    /// The process could not start, or exited while a reply was due.
    case stopped(String)
    /// A reply that does not follow the protocol.
    case malformed(String)

    public var description: String {
        switch self {
        case .refused(let why): return why
        case .stopped(let why): return "The engine stopped: \(why)"
        case .malformed(let why): return "The engine sent an unreadable reply: \(why)"
        }
    }

    /// The engine answered and refused. After an `open` with a saved progress string, this means the saved place
    /// cannot be shown in this copy; the protocol does not promise any particular wording.
    public var isRefusal: Bool {
        if case .refused = self { return true }
        return false
    }
}

/// Requests and replies of the desk JSON protocol, independent of how they reach the engine
/// (the macOS `desk` process or the in-process mobile binding).
public enum DeskReply {
    public static func encode(_ body: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    /// The reply object. Throws `refused` for `{"ok":false}`.
    public static func object(_ reply: Data) throws -> [String: Any] {
        guard let obj = try? JSONSerialization.jsonObject(with: reply) as? [String: Any] else {
            throw EngineError.malformed("not a JSON object")
        }
        guard let ok = obj["ok"] as? Bool else { throw EngineError.malformed("no ok field") }
        if !ok { throw EngineError.refused((obj["error"] as? String) ?? "unknown error") }
        return obj
    }

    public static func page(_ r: [String: Any]) throws -> EnginePage {
        guard let w = r["width"] as? Int, let h = r["height"] as? Int, w > 0, h > 0, w <= 8192, h <= 8192,
              let b64 = r["pixels"] as? String, let pixels = Data(base64Encoded: b64),
              let progress = r["progress"] as? String,
              let pct = (r["percentage"] as? NSNumber)?.doubleValue,
              let text = r["text"] as? String,
              let spine = r["spine"] as? Int
        else { throw EngineError.malformed("page reply is missing a field") }
        guard pixels.count == w * h else { throw EngineError.malformed("\(pixels.count) pixels for \(w) × \(h)") }
        guard Position.isStorable(progress) else { throw EngineError.malformed("progress is not storable text") }
        var cells: [Cell] = []
        if let raw = r["cells"] as? [[Any]] {
            cells.reserveCapacity(raw.count)
            for c in raw.prefix(100_000) where c.count >= 7 {
                let n = c.map { ($0 as? NSNumber)?.doubleValue ?? .nan }
                guard n.allSatisfy({ $0.isFinite }), n[0] >= 0, n[1] > n[0] else { continue }
                cells.append(Cell(start: Int(n[0]), end: Int(n[1]), x: n[2], y: n[3], w: n[4], h: n[5], row: Int(n[6])))
            }
        }
        return EnginePage(width: w, height: h, pixels: pixels, progress: progress,
                          percentage: min(max(pct.isFinite ? pct : 0, 0), 1), text: text, spine: spine, cells: cells)
    }

    /// The table of contents. Labels come from the book and are cleaned for display.
    public static func contents(_ reply: [String: Any]) throws -> [ContentsItem] {
        guard let items = reply["items"] as? [[String: Any]] else { throw EngineError.malformed("contents without items") }
        var out: [ContentsItem] = []
        for (i, it) in items.prefix(5000).enumerated() {
            guard let spine = it["spine"] as? Int, let depth = it["depth"] as? Int else { continue }
            out.append(ContentsItem(index: i, label: EPUBMetadata.clean(it["label"] as? String ?? "", limit: 160),
                                    depth: min(max(depth, 0), 8), spine: spine, fragment: it["fragment"] as? String ?? ""))
        }
        return out
    }
}

/// Saved progress strings. The app stores them opaquely; only the engine interprets them.
public enum Position {
    /// Progress the engine of this app can read. Other formats (KOReader XPointers, CFIs) stay stored but unopened.
    public static func isSanguine(_ p: String) -> Bool { p.hasPrefix("sanguine:1:") }

    /// Printable ASCII up to the server's 4096-byte limit.
    public static func isStorable(_ p: String) -> Bool {
        p.utf8.count <= 4096 && p.utf8.allSatisfy { $0 >= 0x20 && $0 < 0x7F }
    }

    /// The fields of a `sanguine:1:SPINE:OFFSET:HASH` string, checked as docs/reading-position.md requires.
    public struct Point: Equatable, Sendable {
        public let spine: Int; public let offset: Int; public let hash: String
        public init(spine: Int, offset: Int, hash: String) { self.spine = spine; self.offset = offset; self.hash = hash }
    }

    public static func parse(_ p: String) -> Point? {
        guard p.utf8.count <= 117 else { return nil }
        let f = p.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard f.count == 5, f[0] == "sanguine", f[1] == "1",
              let spine = canonical(f[2]), let offset = canonical(f[3]),
              f[4].utf8.count == 64, f[4].utf8.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }) else { return nil }
        return Point(spine: spine, offset: offset, hash: f[4])
    }

    public static func make(spine: Int, offset: Int, hash: String) -> String { "sanguine:1:\(spine):\(offset):\(hash)" }

    private static func canonical(_ s: String) -> Int? {
        guard !s.isEmpty, s.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }), s == "0" || !s.hasPrefix("0"), s.count <= 18 else { return nil }
        return Int(s)
    }
}
