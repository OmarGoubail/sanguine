import Foundation

/// The four page dimensions the desk protocol takes, in device pixels.
public struct PageSettings: Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var size: Double
    public var margin: Double

    public init(width: Int, height: Int, size: Double, margin: Double) {
        self.width = width
        self.height = height
        self.size = size
        self.margin = margin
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

/// A persistent `desk EPUB FONT_PREFIX` process. One newline-delimited JSON request, one reply.
/// Not thread-safe: call it from one serial queue.
public final class DeskEngine {
    private let process = Process()
    private let input: FileHandle
    private let output: FileHandle
    private let errors = Pipe()
    private var buffer = Data()
    private var scanned = 0
    private var chunk = [UInt8](repeating: 0, count: 1 << 20)
    private var stderrTail = Data()
    private let lock = NSLock()

    /// Upper bound for one reply line. A 4096 × 4096 page is 16 MiB of pixels, 22 MiB in base64.
    private static let maxLine = 64 << 20

    public init(executable: URL, epub: URL, fontPrefix: String) throws {
        let stdin = Pipe()
        let stdout = Pipe()
        process.executableURL = executable
        process.arguments = [epub.path, fontPrefix]
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = errors
        // The engine needs no inherited secrets or configuration.
        process.environment = ["PATH": "/usr/bin:/bin", "BLOOD_THREADS": "2"]
        input = stdin.fileHandleForWriting
        output = stdout.fileHandleForReading
        errors.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard let self, !d.isEmpty else { return }
            self.lock.lock()
            self.stderrTail.append(d)
            if self.stderrTail.count > 4096 { self.stderrTail = self.stderrTail.suffix(4096) }
            self.lock.unlock()
        }
        do { try process.run() } catch { throw EngineError.stopped(error.localizedDescription) }
    }

    deinit { close() }

    /// Closes stdin, which ends the engine, and waits briefly for it.
    public func close() {
        try? input.close()
        if process.isRunning {
            let deadline = Date().addingTimeInterval(2)
            while process.isRunning && Date() < deadline { usleep(10_000) }
            if process.isRunning { process.terminate() }
        }
        errors.fileHandleForReading.readabilityHandler = nil
    }

    public var isRunning: Bool { process.isRunning }

    public func open(_ s: PageSettings, progress: String) throws -> EnginePage {
        try page(["op": "open", "width": s.width, "height": s.height, "size": s.size, "margin": s.margin, "progress": progress])
    }

    public func next() throws -> EnginePage { try page(["op": "next"]) }
    public func back() throws -> EnginePage { try page(["op": "back"]) }

    public func resize(_ s: PageSettings) throws -> EnginePage {
        try page(["op": "resize", "width": s.width, "height": s.height, "size": s.size, "margin": s.margin])
    }

    /// The note linked at a point on the current page, or "" when none. Does not move the page.
    public func note(x: Double, y: Double) throws -> NoteHit {
        let reply = try request(["op": "note", "x": x, "y": y])
        guard let text = reply["note"] as? String else { throw EngineError.malformed("note reply without note") }
        return NoteHit(text: String(text.prefix(8000)), link: (reply["link"] as? Bool) ?? !text.isEmpty)
    }

    /// The table of contents. Labels come from the book and are cleaned for display.
    public func contents() throws -> [ContentsItem] {
        let reply = try request(["op": "contents"])
        guard let items = reply["items"] as? [[String: Any]] else { throw EngineError.malformed("contents without items") }
        var out: [ContentsItem] = []
        for (i, it) in items.prefix(5000).enumerated() {
            guard let spine = it["spine"] as? Int, let depth = it["depth"] as? Int else { continue }
            out.append(ContentsItem(index: i, label: EPUBMetadata.clean(it["label"] as? String ?? "", limit: 160),
                                    depth: min(max(depth, 0), 8), spine: spine, fragment: it["fragment"] as? String ?? ""))
        }
        return out
    }

    public func jump(spine: Int, fragment: String) throws -> EnginePage {
        try page(["op": "jump", "spine": spine, "fragment": fragment])
    }

    /// Follows the internal link at a point of the current page.
    public func follow(x: Double, y: Double) throws -> EnginePage { try page(["op": "follow", "x": x, "y": y]) }

    /// The exact chapter text `start..<end` on the current page.
    public func quote(start: Int, end: Int) throws -> String {
        let reply = try request(["op": "quote", "start": start, "end": end])
        guard let q = reply["quote"] as? String else { throw EngineError.malformed("quote reply without quote") }
        return q
    }

    private func page(_ body: [String: Any]) throws -> EnginePage {
        let r = try request(body)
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

    private func request(_ body: [String: Any]) throws -> [String: Any] {
        guard process.isRunning else { throw EngineError.stopped(lastError()) }
        var line = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        line.append(0x0A)
        do { try input.write(contentsOf: line) } catch { throw EngineError.stopped(lastError()) }
        let reply = try readLine()
        guard let obj = try? JSONSerialization.jsonObject(with: reply) as? [String: Any] else {
            throw EngineError.malformed("not a JSON object")
        }
        guard let ok = obj["ok"] as? Bool else { throw EngineError.malformed("no ok field") }
        if !ok { throw EngineError.refused((obj["error"] as? String) ?? "unknown error") }
        return obj
    }

    /// One reply line. Scans each byte once and reads up to 1 MiB per call, so a 6 MiB page costs a few reads.
    private func readLine() throws -> Data {
        while true {
            if let nl = buffer[scanned...].firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<nl])
                buffer = Data(buffer[(nl + 1)...])
                scanned = buffer.startIndex
                return line
            }
            scanned = buffer.endIndex
            if buffer.count > Self.maxLine { throw EngineError.malformed("reply longer than 64 MiB") }
            let n = chunk.withUnsafeMutableBytes { read(output.fileDescriptor, $0.baseAddress, $0.count) }
            if n < 0 && errno == EINTR { continue }
            if n <= 0 {
                process.waitUntilExit()
                throw EngineError.stopped("exit \(process.terminationStatus). \(lastError())")
            }
            buffer.append(contentsOf: chunk[0..<n])
        }
    }

    private func lastError() -> String {
        lock.lock(); defer { lock.unlock() }
        return String(decoding: stderrTail, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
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
    public struct Point: Equatable, Sendable { public let spine: Int; public let offset: Int; public let hash: String }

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
