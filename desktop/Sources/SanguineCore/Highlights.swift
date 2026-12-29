import Foundation

/// A highlight on one edition: chapter text `start..<end` in one spine entry, as two progress strings.
public struct Highlight: Codable, Equatable, Identifiable, Sendable {
    /// Stable UUID, also the server's annotation entity ID.
    public let id: String
    public var start: String
    public var end: String
    /// Exact normalized chapter text, at most 4096 UTF-8 bytes.
    public var quote: String
    public var spine: Int
    public var color: String
    public var created: Date
    public var updated: Date
    /// The server's other fields, such as `note`, kept so that this Mac never drops them.
    public var extra: [String: JSONValue]?

    public init(id: String, start: String, end: String, quote: String, spine: Int, color: String,
                created: Date, updated: Date, extra: [String: JSONValue]?) {
        self.id = id; self.start = start; self.end = end; self.quote = quote; self.spine = spine
        self.color = color; self.created = created; self.updated = updated; self.extra = extra
    }

    public static let colors = ["yellow", "green", "blue", "red", "purple"]
    public static let maxQuoteBytes = 4096

    /// Same highlight apart from timestamps, which lose sub-second precision on disk.
    public func sameContent(_ o: Highlight) -> Bool {
        id == o.id && start == o.start && end == o.end && quote == o.quote && spine == o.spine && color == o.color && extra == o.extra
    }

    public var startPoint: Position.Point? { Position.parse(start) }
    public var endPoint: Position.Point? { Position.parse(end) }

    /// The server's `locator` for this highlight.
    public var locator: [String: Any] { ["sanguine": 1, "start": start, "end": end] }

    /// The annotation fields this Mac writes.
    public var patch: [String: Any] {
        var p: [String: Any] = ["quote": quote, "spine": spine, "color": color, "locator": locator]
        for (k, v) in extra ?? [:] where p[k] == nil { p[k] = v.any }
        return p
    }

    /// Checks the rules from the agreed contract: one chapter, end after start, a short quote, a known color.
    public var isValid: Bool {
        guard let a = startPoint, let b = endPoint else { return false }
        return a.spine == b.spine && a.hash == b.hash && a.spine == spine && b.offset > a.offset
            && !quote.isEmpty && quote.utf8.count <= Self.maxQuoteBytes && Self.colors.contains(color)
    }

    /// Reads a server annotation. Nil for another reader's format, which then stays untouched.
    public static func fromServer(id: String, data: [String: Any]) -> Highlight? {
        guard let loc = data["locator"] as? [String: Any], (loc["sanguine"] as? NSNumber)?.intValue == 1,
              let s = loc["start"] as? String, let e = loc["end"] as? String,
              let quote = data["quote"] as? String, let spine = (data["spine"] as? NSNumber)?.intValue else { return nil }
        var extra: [String: JSONValue] = [:]
        for (k, v) in data where !["quote", "spine", "color", "locator"].contains(k) { if let j = JSONValue(v) { extra[k] = j } }
        let h = Highlight(id: id.lowercased(), start: s, end: e, quote: quote, spine: spine,
                          color: data["color"] as? String ?? "yellow", created: Date(), updated: Date(), extra: extra.isEmpty ? nil : extra)
        return h.isValid ? h : nil
    }
}

/// A JSON value kept opaquely.
public indirect enum JSONValue: Codable, Equatable, Sendable {
    case string(String), number(Double), bool(Bool), null, array([JSONValue]), object([String: JSONValue])

    public init?(_ any: Any) {
        switch any {
        case let s as String: self = .string(s)
        case let n as NSNumber:
            self = CFGetTypeID(n) == CFBooleanGetTypeID() ? .bool(n.boolValue) : .number(n.doubleValue)
        case is NSNull: self = .null
        case let a as [Any]: self = .array(a.compactMap { JSONValue($0) })
        case let o as [String: Any]: self = .object(o.compactMapValues { JSONValue($0) })
        default: return nil
        }
    }

    public var any: Any {
        switch self {
        case .string(let s): return s
        case .number(let n): return n
        case .bool(let b): return b
        case .null: return NSNull()
        case .array(let a): return a.map { $0.any }
        case .object(let o): return o.mapValues { $0.any }
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .number(let n): try c.encode(n)
        case .bool(let b): try c.encode(b)
        case .null: try c.encodeNil()
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }
}

/// Highlights on disk, one file per edition: `highlights/<sha256>.json`, replaced atomically.
/// Works without a server; sync only adds and changes records here.
public final class HighlightStore {
    public let root: URL
    private var cache: [String: [Highlight]] = [:]

    public init(libraryRoot: URL) {
        root = libraryRoot.appendingPathComponent("highlights", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    private func url(_ digest: String) -> URL { root.appendingPathComponent("\(digest).json") }

    public func all(_ digest: String) -> [Highlight] {
        if let c = cache[digest] { return c }
        let list = (try? JSONDecoder.sanguine.decode([Highlight].self, from: Data(contentsOf: url(digest)))) ?? []
        cache[digest] = list
        return list
    }

    /// Highlights in reading order.
    public func sorted(_ digest: String) -> [Highlight] {
        all(digest).sorted { a, b in
            (a.spine, a.startPoint?.offset ?? 0) < (b.spine, b.startPoint?.offset ?? 0)
        }
    }

    public func get(_ digest: String, _ id: String) -> Highlight? { all(digest).first { $0.id == id } }

    public func put(_ digest: String, _ h: Highlight) throws {
        var list = all(digest)
        if let i = list.firstIndex(where: { $0.id == h.id }) { list[i] = h } else { list.append(h) }
        try write(digest, list)
    }

    public func remove(_ digest: String, _ id: String) throws {
        try write(digest, all(digest).filter { $0.id != id })
    }

    private func write(_ digest: String, _ list: [Highlight]) throws {
        try JSONEncoder.sanguine.encode(list).write(to: url(digest), options: [.atomic])
        cache[digest] = list
    }
}
