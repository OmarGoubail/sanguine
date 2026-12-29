import Foundation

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

    /// `background` runs the process at background priority, for work the reader does not wait for.
    public init(executable: URL, epub: URL, fontPrefix: String, background: Bool = false) throws {
        let stdin = Pipe()
        let stdout = Pipe()
        process.executableURL = executable
        if background { process.qualityOfService = .background }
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

    /// Stops the engine at once, even in the middle of a request. Safe from any thread; a waiting request fails.
    public func terminate() {
        if process.isRunning { process.terminate() }
    }

    public func open(_ s: PageSettings, progress: String) throws -> EnginePage {
        try page(s.fields.merging(["op": "open", "progress": progress]) { a, _ in a })
    }

    public func next() throws -> EnginePage { try page(["op": "next"]) }
    public func back() throws -> EnginePage { try page(["op": "back"]) }

    public func resize(_ s: PageSettings) throws -> EnginePage {
        try page(s.fields.merging(["op": "resize"]) { a, _ in a })
    }

    /// The note linked at a point on the current page, or "" when none. Does not move the page.
    public func note(x: Double, y: Double) throws -> NoteHit {
        let reply = try request(["op": "note", "x": x, "y": y])
        guard let text = reply["note"] as? String else { throw EngineError.malformed("note reply without note") }
        return NoteHit(text: String(text.prefix(8000)), link: (reply["link"] as? Bool) ?? !text.isEmpty)
    }

    /// The table of contents. Labels come from the book and are cleaned for display.
    public func contents() throws -> [ContentsItem] { try DeskReply.contents(request(["op": "contents"])) }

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

    private func page(_ body: [String: Any]) throws -> EnginePage { try DeskReply.page(request(body)) }

    func request(_ body: [String: Any]) throws -> [String: Any] {
        guard process.isRunning else { throw EngineError.stopped(lastError()) }
        var line = try DeskReply.encode(body)
        line.append(0x0A)
        do { try input.write(contentsOf: line) } catch { throw EngineError.stopped(lastError()) }
        return try DeskReply.object(readLine())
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
