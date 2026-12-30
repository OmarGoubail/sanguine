import CryptoKit
import Foundation

/// The typed jacket format from docs/agent-access.md, "Jackets are typed drawings": a fixed JSON schema that
/// Sanguine checks and compiles to SVG from fixed templates. The checker refuses; it never cleans or clamps.
/// It follows the Studio compiler in prototypes/studio/agents.html, so the same input gives the same pointer,
/// the same normalized spec, the same hash and the same SVG bytes. Where the server's validator v3 is stricter
/// (repeated keys, the SVG budget, text cut by scalars at grapheme boundaries), it follows the server.
public enum JacketRole: String, Codable, Sendable, CaseIterable { case paper, ink, accent, none }

public indirect enum JacketShape: Equatable, Sendable {
    case draw(kind: String, geometry: [(String, JacketGeometry)], fill: JacketRole, stroke: JacketRole, width: Double)
    case repeated(count: Int, dx: Double, dy: Double, rotate: Double, cx: Double, cy: Double, shape: JacketShape)

    public static func == (a: JacketShape, b: JacketShape) -> Bool { a.json == b.json }

    /// The normalized shape as `JSON.stringify` writes it in the Studio compiler.
    var json: AgentJSON {
        switch self {
        case let .draw(kind, geometry, fill, stroke, width):
            var pairs: [(String, AgentJSON)] = [("kind", .string(kind))]
            for (k, g) in geometry { pairs.append((k, g.json)) }
            pairs += [("fill", .string(fill.rawValue)), ("stroke", .string(stroke.rawValue)), ("width", .number(width))]
            return .object(pairs)
        case let .repeated(count, dx, dy, rotate, cx, cy, shape):
            return .object([("kind", .string("repeat")), ("count", .number(Double(count))), ("dx", .number(dx)), ("dy", .number(dy)),
                            ("rotate", .number(rotate)), ("cx", .number(cx)), ("cy", .number(cy)), ("shape", shape.json)])
        }
    }
}

public enum JacketGeometry: Equatable, Sendable {
    case number(Double)
    case points([[Double]])
    case path(String)

    var json: AgentJSON {
        switch self {
        case .number(let n): return .number(n)
        case .points(let p): return .array(p.map { .array($0.map { .number($0) }) })
        case .path(let d): return .string(d)
        }
    }

    public var value: Double { if case .number(let n) = self { return n }; return 0 }
}

public struct JacketSpec: Equatable, Sendable {
    public let edition: String
    public let seenRevision: Int
    public let ground: JacketRole
    public let title: JacketRole
    public let shapes: [JacketShape]

    public var json: AgentJSON {
        .object([("format", .string(JacketCompiler.format)), ("edition", .string(edition)), ("seenRevision", .number(Double(seenRevision))),
                 ("ground", .string(ground.rawValue)), ("title", .string(title.rawValue)), ("shapes", .array(shapes.map(\.json)))])
    }

    /// SHA-256 over the normalized spec.
    public var hash: String { SHA256.hash(data: Data(json.text.utf8)).map { String(format: "%02x", $0) }.joined() }
}

/// The checked result: the spec, its hash and the number of shapes after repeats.
public struct CheckedJacket: Equatable, Sendable {
    public let spec: JacketSpec
    public let hash: String
    public let shapes: Int
}

/// Theme colours as `#rrggbb`. A two-colour theme has no accent.
public struct JacketTheme: Equatable, Sendable {
    public let name: String
    public let paper: String
    public let ink: String
    public let accent: String?

    public init(name: String, paper: String, ink: String, accent: String?) {
        self.name = name; self.paper = paper; self.ink = ink; self.accent = accent
    }

    /// Ink's seven themes, the same values as the Studio and the app.
    public static let all: [JacketTheme] = [
        JacketTheme(name: "Blood", paper: "#fff8f0", ink: "#261518", accent: "#991b32"),
        JacketTheme(name: "Ink", paper: "#ffffff", ink: "#101010", accent: nil),
        JacketTheme(name: "Linen", paper: "#f6e7c9", ink: "#392416", accent: nil),
        JacketTheme(name: "Sage", paper: "#d8e6d7", ink: "#142f28", accent: nil),
        JacketTheme(name: "Slate", paper: "#dfe8f5", ink: "#152d50", accent: nil),
        JacketTheme(name: "Ember", paper: "#311a19", ink: "#ffd6b6", accent: nil),
        JacketTheme(name: "Night", paper: "#111519", ink: "#e0e5ea", accent: nil),
    ]

    public static func named(_ n: String) -> JacketTheme { all.first { $0.name == n } ?? all[0] }

    /// Maps a role to a colour. A two-colour theme shows accent as ink. A role that would get the ground's colour
    /// uses the other colour, so no shape or title disappears into the ground. Returns a role name, so callers
    /// can resolve it to their own colour values.
    public static func resolve(_ role: JacketRole, ground: JacketRole, hasAccent: Bool) -> JacketRole {
        if role == .none { return .none }
        func base(_ r: JacketRole) -> JacketRole { r == .accent && !hasAccent ? .ink : r }
        let g = base(ground)
        if base(role) == g && role != ground { return ground == .paper ? .ink : .paper }
        return base(role)
    }

    func colour(_ role: JacketRole, ground: JacketRole) -> String {
        switch Self.resolve(role, ground: ground, hasAccent: accent != nil) {
        case .paper: return paper
        case .ink: return ink
        case .accent: return accent ?? ink
        case .none: return "none"
        }
    }
}

public enum JacketCompiler {
    public static let format = "sanguine-jacket/1"
    static let bodyLimit = 16384, maxShapes = 48, maxExpanded = 400, maxPoints = 64, pathChars = 2048, pathCommands = 128, maxRepeat = 24
    static let lo = -40.0, hi = 180.0
    static let geometry: [String: [String]] = [
        "rect": ["x", "y", "w", "h"], "circle": ["cx", "cy", "r"], "ellipse": ["cx", "cy", "rx", "ry"],
        "line": ["x1", "y1", "x2", "y2"], "polyline": ["points"], "polygon": ["points"], "path": ["d"],
    ]
    static let kindOrder = ["rect", "circle", "ellipse", "line", "polyline", "polygon", "path"]
    static let arity: [String: Int] = ["M": 2, "L": 2, "H": 1, "V": 1, "Q": 4, "C": 6, "Z": 0]

    /// Checks untrusted JSON text. `editions` holds the editions of the book the draft names; nil skips that test.
    public static func check(_ data: Data, editions: Set<String>? = nil) -> Result<CheckedJacket, AgentInputError> {
        if data.count > bodyLimit { return .failure(AgentInputError("/", "is larger than \(bodyLimit / 1024) KiB", code: "too_large", status: 413)) }
        guard let o = AgentJSON.parse(data) else { return .failure(AgentInputError("/", "is not valid JSON", code: "jacket_invalid")) }
        return check(o, editions: editions)
    }

    public static func check(_ o: AgentJSON, editions: Set<String>? = nil, prefix: String = "") -> Result<CheckedJacket, AgentInputError> {
        do {
            try keys(o, prefix, ["format", "edition", "seenRevision", "ground", "title", "shapes"])
            guard o["format"]?.string == format else { throw err("\(prefix)/format", "must be \(format)") }
            guard let ed = o["edition"]?.string, isEdition(ed) else { throw err("\(prefix)/edition", "must be 64 lowercase hex characters") }
            if let editions, !editions.contains(ed) {
                throw AgentInputError("\(prefix)/edition", "names another edition", code: "edition_mismatch", status: 409)
            }
            let seen = try int(o["seenRevision"], "\(prefix)/seenRevision", 0, 2_147_483_648, code: nil)
            let ground = try role(o["ground"], "\(prefix)/ground", none: false)
            let title = try role(o["title"], "\(prefix)/title", none: false)
            if title == ground { throw err("\(prefix)/title", "must differ from ground") }
            guard let list = o["shapes"]?.array, !list.isEmpty else { throw err("\(prefix)/shapes", "must hold at least one shape") }
            if list.count > maxShapes { throw err("\(prefix)/shapes", "holds more than \(maxShapes) shapes", code: "too_many_shapes") }
            var tally = 0
            var shapes: [JacketShape] = []
            for (i, s) in list.enumerated() { shapes.append(try shape(s, "\(prefix)/shapes/\(i)", inRepeat: false, tally: &tally)) }
            try budget(shapes, ground: ground, prefix: prefix)
            let spec = JacketSpec(edition: ed, seenRevision: seen, ground: ground, title: title, shapes: shapes)
            return .success(CheckedJacket(spec: spec, hash: spec.hash, shapes: tally))
        } catch let e as AgentInputError {
            return .failure(e)
        } catch {
            return .failure(AgentInputError("/", "\(error)"))
        }
    }

    /// The server's SVG budget (validator v3): 120 KiB of drawing, leaving 8 KiB for the frame and the book's
    /// escaped title and authors, which are cut to fixed lengths. A repeat is refused before it is multiplied, and
    /// each copy is charged as it is added. Every theme colour has the same length, so one theme measures all.
    static func budget(_ shapes: [JacketShape], ground: JacketRole, prefix: String) throws {
        let theme = JacketTheme.all[0]
        var art = 0
        for (i, s) in shapes.enumerated() {
            let left = 120 * 1024 - art, ptr = "\(prefix)/shapes/\(i)"
            if case let .repeated(count, dx, dy, rotate, cx, cy, child) = s {
                var bytes = count * draw(child, theme, ground).utf8.count
                if bytes > left { throw err(ptr, "draws more than the SVG budget", code: "svg_too_large") }
                for k in 0..<count {
                    let n = Double(k)
                    bytes += "<g transform=\"translate(\(f2(dx * n)) \(f2(dy * n))) rotate(\(f2(rotate * n)) \(f2(cx)) \(f2(cy)))\">".utf8.count + 4
                    if bytes > left { throw err(ptr, "draws more than the SVG budget", code: "svg_too_large") }
                }
            }
            let part = draw(s, theme, ground).utf8.count
            if part > left { throw err(ptr, "draws more than the SVG budget", code: "svg_too_large") }
            art += part
        }
    }

    public static func isEdition(_ s: String) -> Bool {
        s.utf8.count == 64 && s.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
    }

    static func err(_ p: String, _ m: String, code: String = "jacket_invalid") -> AgentInputError {
        AgentInputError(p, m, code: code, status: code == "edition_mismatch" ? 409 : code == "too_large" ? 413 : 422)
    }

    static func keys(_ o: AgentJSON, _ ptr: String, _ required: [String], _ optional: [String] = []) throws {
        guard o.isObject else { throw err(ptr.isEmpty ? "/" : ptr, "must be an object") }
        var seen = Set<String>()
        for k in o.keys where !required.contains(k) && !optional.contains(k) || !seen.insert(k).inserted {
            throw err("\(ptr)/\(k.replacingOccurrences(of: "~", with: "~0").replacingOccurrences(of: "/", with: "~1"))", "is not allowed", code: "not_allowed")
        }
        for k in required where o[k] == nil { throw err("\(ptr)/\(k)", "is required") }
    }

    /// `Math.round(v * 100) / 100`.
    static func round2(_ v: Double) -> Double { ((v * 100) + 0.5).rounded(.down) / 100 }

    static func num(_ v: AgentJSON?, _ ptr: String, _ lo: Double = lo, _ hi: Double = hi) throws -> Double {
        guard let n = v?.number, n.isFinite else { throw err(ptr, "must be a finite number") }
        if n < lo || n > hi { throw err(ptr, "must be from \(AgentJSON.format(lo)) to \(AgentJSON.format(hi))") }
        return round2(n)
    }

    static func int(_ v: AgentJSON?, _ ptr: String, _ lo: Int, _ hi: Int, code: String?) throws -> Int {
        guard let n = v?.number, n.isFinite, n == n.rounded() else { throw err(ptr, "must be a whole number") }
        if n < Double(lo) || n > Double(hi) { throw err(ptr, "must be from \(lo) to \(hi)", code: n > Double(hi) ? (code ?? "jacket_invalid") : "jacket_invalid") }
        return Int(n)
    }

    static func role(_ v: AgentJSON?, _ ptr: String, none: Bool) throws -> JacketRole {
        if none, v?.string == "none" { return .none }
        guard let s = v?.string, let r = JacketRole(rawValue: s), r != .none else {
            throw err(ptr, "must be paper, ink, accent\(none ? " or none" : "")")
        }
        return r
    }

    static func path(_ v: AgentJSON?, _ ptr: String) throws -> String {
        guard let d = v?.string else { throw err(ptr, "must be a string") }
        if d.utf16.count > pathChars { throw err(ptr, "is longer than \(pathChars) characters") }
        guard d.unicodeScalars.allSatisfy({ "MLHVQCZ0123456789 .-".unicodeScalars.contains($0) }) else {
            throw err(ptr, "may use only M L H V Q C Z, numbers and spaces")
        }
        let t = d.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard t.first == "M" else { throw err(ptr, "must start with M") }
        var out: [String] = []
        var i = 0, cmds = 0
        while i < t.count {
            let c = t[i]; i += 1
            guard let n = arity[c] else { throw err(ptr, "expects a command at token \(i), found \"\(c)\"") }
            cmds += 1
            if cmds > pathCommands { throw err(ptr, "has more than \(pathCommands) commands") }
            var parts = [c]
            for _ in 0..<n {
                guard i < t.count, isPlainNumber(t[i]), let x = Double(t[i]) else { i += 1; throw err(ptr, "\(c) needs \(n) numbers") }
                i += 1
                parts.append(AgentJSON.format(try num(.number(x), ptr)))
            }
            out.append(parts.joined(separator: " "))
        }
        return out.joined(separator: " ")
    }

    /// `/^-?\d+(\.\d+)?$/`
    static func isPlainNumber(_ s: String) -> Bool {
        var u = Substring(s)
        if u.hasPrefix("-") { u = u.dropFirst() }
        let parts = u.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return false }
        return true
    }

    static func shape(_ o: AgentJSON, _ ptr: String, inRepeat: Bool, tally: inout Int) throws -> JacketShape {
        guard o.isObject else { throw err(ptr, "must be an object") }
        let kind = o["kind"]?.string
        if kind == "repeat" {
            if inRepeat { throw err("\(ptr)/kind", "a repeat cannot hold a repeat") }
            try keys(o, ptr, ["kind", "count", "shape"], ["dx", "dy", "rotate", "cx", "cy"])
            let count = try int(o["count"], "\(ptr)/count", 2, maxRepeat, code: "too_many_shapes")
            let dx = try num(o["dx"] ?? .number(0), "\(ptr)/dx", -140, 140)
            let dy = try num(o["dy"] ?? .number(0), "\(ptr)/dy", -140, 140)
            let rotate = try num(o["rotate"] ?? .number(0), "\(ptr)/rotate", -180, 180)
            let cx = try num(o["cx"] ?? .number(70), "\(ptr)/cx")
            let cy = try num(o["cy"] ?? .number(56), "\(ptr)/cy")
            let before = tally
            let inner = try shape(o["shape"] ?? .null, "\(ptr)/shape", inRepeat: true, tally: &tally)
            tally = before + count
            if tally > maxExpanded { throw err("\(ptr)/count", "makes more than \(maxExpanded) shapes", code: "too_many_shapes") }
            return .repeated(count: count, dx: dx, dy: dy, rotate: rotate, cx: cx, cy: cy, shape: inner)
        }
        guard let kind, let geo = geometry[kind] else {
            throw err("\(ptr)/kind", "must be \(kindOrder.joined(separator: ", ")) or repeat")
        }
        try keys(o, ptr, ["kind"] + geo, kind == "line" ? ["stroke", "width"] : ["fill", "stroke", "width"])
        var g: [(String, JacketGeometry)] = []
        for k in geo {
            let p = "\(ptr)/\(k)", v = o[k]
            if k == "points" {
                guard let list = v?.array, list.count >= 2, list.count <= maxPoints else { throw err(p, "must hold 2 to \(maxPoints) pairs") }
                var pts: [[Double]] = []
                for (j, pt) in list.enumerated() {
                    guard let pair = pt.array, pair.count == 2 else { throw err("\(p)/\(j)", "must be [x, y]") }
                    pts.append([try num(pair[0], "\(p)/\(j)/0"), try num(pair[1], "\(p)/\(j)/1")])
                }
                g.append((k, .points(pts)))
            } else if k == "d" {
                g.append((k, .path(try path(v, p))))
            } else if ["w", "h", "r", "rx", "ry"].contains(k) {
                g.append((k, .number(try num(v, p, 0, k.hasPrefix("r") ? 120 : hi))))
            } else {
                g.append((k, .number(try num(v, p))))
            }
        }
        let fill: JacketRole = kind == "line" ? .none : try role(o["fill"] ?? .string("none"), "\(ptr)/fill", none: true)
        let stroke = try role(o["stroke"] ?? .string("none"), "\(ptr)/stroke", none: true)
        if o["width"] != nil && stroke == .none { throw err("\(ptr)/width", "needs a stroke") }
        let width = stroke == .none ? 0 : try num(o["width"] ?? .number(2), "\(ptr)/width", 0.5, 8)
        if fill == .none && stroke == .none { throw err(ptr, kind == "line" ? "needs a stroke" : "draws nothing: set fill or stroke") }
        tally += 1
        if tally > maxExpanded { throw err(ptr, "makes more than \(maxExpanded) shapes", code: "too_many_shapes") }
        return .draw(kind: kind, geometry: g, fill: fill, stroke: stroke, width: width)
    }

    // MARK: Text that Ink sets

    /// At most three lines of 12 characters at 19 units, or 15 characters at 15 units when a word is longer.
    /// Lengths count Unicode scalars and cuts fall between whole characters (grapheme clusters), as the server's
    /// validator v3 does, so a joined emoji or a base letter with its mark is never split.
    public static func wrapTitle(_ raw: String) -> (size: Double, lines: [String]) {
        let cleaned = String(String.UnicodeScalarView(raw.unicodeScalars.filter { !($0.value < 0x20 || $0.value == 0x7F) }))
        var words = cleaned.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if words.isEmpty { words = ["Untitled"] }
        func n(_ s: String) -> Int { s.unicodeScalars.count }
        let maxLen = words.contains(where: { n($0) > 12 }) ? 15 : 12
        let size = maxLen == 12 ? 19.0 : 15.0
        var lines: [String] = []
        var cur = ""
        for w in words {
            if !cur.isEmpty && n(cur) + 1 + n(w) > maxLen {
                lines.append(cur)
                cur = ""
                if lines.count == 3 { break }
            }
            cur += cur.isEmpty ? w : " " + w
        }
        let more = lines.count == 3
        if !more { lines.append(cur) }
        return (size, lines.enumerated().map { cut($1, maxLen, more: more && $0 == 2) })
    }

    /// Authors in capitals, cut at 26 characters.
    public static func cutAuthors(_ authors: [String]) -> String {
        cut(String(String.UnicodeScalarView(authors.joined(separator: ", ").uppercased().unicodeScalars.filter { !($0.value < 0x20 || $0.value == 0x7F) })), 26)
    }

    /// `s` when it has at most `limit` scalars and nothing follows; otherwise whole characters that fit in
    /// `limit - 1` scalars, then "…".
    public static func cut(_ s: String, _ limit: Int, more: Bool = false) -> String {
        if !more && s.unicodeScalars.count <= limit { return s }
        var out = "", left = limit - 1
        for c in s {
            let k = c.unicodeScalars.count
            if k > left { break }
            out.unicodeScalars.append(contentsOf: c.unicodeScalars)
            left -= k
            if left == 0 { break }
        }
        return out + "…"
    }

    // MARK: SVG

    static func f2(_ n: Double) -> String { AgentJSON.format(round2(n)) }

    static func xesc(_ s: String) -> String {
        var o = ""
        for c in s {
            switch c {
            case "&": o += "&amp;"
            case "<": o += "&lt;"
            case ">": o += "&gt;"
            case "\"": o += "&quot;"
            // The server writes &apos; (Blood's xml.escape_attr); the Studio writes &#39;. The server's bytes win.
            case "'": o += "&apos;"
            default: o.append(c)
            }
        }
        return o
    }

    static func draw(_ s: JacketShape, _ theme: JacketTheme, _ ground: JacketRole) -> String {
        switch s {
        case let .draw(kind, geometry, fill, stroke, width):
            let paint = "fill=\"\(theme.colour(fill, ground: ground))\" stroke=\"\(theme.colour(stroke, ground: ground))\"" +
                (stroke == .none ? "" : " stroke-width=\"\(f2(width))\"")
            func n(_ k: String) -> String { f2(geometry.first { $0.0 == k }?.1.value ?? 0) }
            switch kind {
            case "rect": return "<rect x=\"\(n("x"))\" y=\"\(n("y"))\" width=\"\(n("w"))\" height=\"\(n("h"))\" \(paint)/>"
            case "circle": return "<circle cx=\"\(n("cx"))\" cy=\"\(n("cy"))\" r=\"\(n("r"))\" \(paint)/>"
            case "ellipse": return "<ellipse cx=\"\(n("cx"))\" cy=\"\(n("cy"))\" rx=\"\(n("rx"))\" ry=\"\(n("ry"))\" \(paint)/>"
            case "line": return "<line x1=\"\(n("x1"))\" y1=\"\(n("y1"))\" x2=\"\(n("x2"))\" y2=\"\(n("y2"))\" \(paint)/>"
            case "polyline", "polygon":
                guard case .points(let pts)? = geometry.first?.1 else { return "" }
                return "<\(kind) points=\"\(pts.map { $0.map(f2).joined(separator: ",") }.joined(separator: " "))\" \(paint)/>"
            case "path":
                guard case .path(let d)? = geometry.first?.1 else { return "" }
                return "<path d=\"\(d)\" \(paint)/>"
            default: return ""
            }
        case let .repeated(count, dx, dy, rotate, cx, cy, shape):
            var o = ""
            for i in 0..<count {
                let k = Double(i)
                o += "<g transform=\"translate(\(f2(dx * k)) \(f2(dy * k))) rotate(\(f2(rotate * k)) \(f2(cx)) \(f2(cy)))\">\(draw(shape, theme, ground))</g>"
            }
            return o
        }
    }

    /// The jacket as SVG in one theme. The same spec, metadata and theme give the same bytes. Ink sets all text.
    public static func svg(_ spec: JacketSpec, title: String, authors: [String], theme: JacketTheme) -> String {
        let g = theme.colour(spec.ground, ground: spec.ground), t = theme.colour(spec.title, ground: spec.ground)
        let (size, lines) = wrapTitle(title)
        var text = ""
        for (i, l) in lines.enumerated() {
            let y = 126 + size + (Double(i) * size) * 1.1
            text += "<text x=\"12\" y=\"\(f2(y))\" font-family=\"Georgia,serif\" font-weight=\"700\" font-size=\"\(AgentJSON.format(size))\" fill=\"\(t)\">\(xesc(l))</text>"
        }
        return "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 140 208\" width=\"140\" height=\"208\" role=\"img\" aria-label=\"Jacket for \(xesc(cut(title, 200)))\">"
            + "<rect x=\"0\" y=\"0\" width=\"140\" height=\"208\" fill=\"\(g)\"/>"
            + "<svg x=\"0\" y=\"0\" width=\"140\" height=\"112\" viewBox=\"0 0 140 112\" overflow=\"hidden\">\(spec.shapes.map { draw($0, theme, spec.ground) }.joined())</svg>"
            + "<path d=\"M 6 118 H 134\" fill=\"none\" stroke=\"\(t)\" stroke-width=\"3\"/>\(text)"
            + "<text x=\"12\" y=\"200\" font-family=\"ui-monospace,monospace\" font-size=\"8\" letter-spacing=\"1\" fill=\"\(t)\">\(xesc(cutAuthors(authors)))</text></svg>"
    }
}
