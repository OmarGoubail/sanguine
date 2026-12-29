import CoreGraphics
import Foundation
import SanguineMobile

/// Carries one desk JSON request to an engine and returns its reply bytes.
/// The app uses the in-process `MobileReader`; tests may substitute a labeled double.
protocol DeskTransport: AnyObject {
    func request(_ json: Data) throws -> Data
    /// Frees the engine. Safe to call twice.
    func close()
}

extension MobileReader: DeskTransport {}

/// One open book.
///
/// - Every engine call in the app runs on one shared serial queue, so two sessions never call the binding at once,
///   and results arrive on the main queue in the order the requests were made.
/// - The transport is created lazily on that queue, so verifying the copy and parsing the book never block the UI.
/// - After the transport throws, it is discarded and every request fails until the next `open`,
///   so queued turns cannot move an engine whose position is unknown.
/// - `close()` stops callbacks at once and releases the transport on the queue.
final class EngineSession: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "dev.sanguine.engine", qos: .userInitiated)
    private let make: () throws -> DeskTransport
    // Touched only on `queue`.
    private var transport: DeskTransport?
    private var broken = false
    // Touched only on the main queue.
    private var closed = false

    init(make: @escaping () throws -> DeskTransport) { self.make = make }

    /// The real engine for a library copy. Checks the copy's SHA-256 against its name before the engine sees it.
    static func book(digest: String, file: URL, fontPrefix: String) -> EngineSession {
        EngineSession {
            guard FileManager.default.fileExists(atPath: file.path) else { throw LibraryError.missingCopy }
            let actual = try LibraryStore.sha256(file)
            guard actual == digest else { throw LibraryError.digestMismatch(expected: digest, actual: actual) }
            return try MobileReader(path: file.path, fontPrefix: fontPrefix)
        }
    }

    @MainActor func open(_ s: PageSettings, progress: String) async throws -> EnginePage {
        try await page(Self.openRequest(s, progress: progress))
    }

    @MainActor func next() async throws -> EnginePage { try await page(["op": "next"]) }
    @MainActor func back() async throws -> EnginePage { try await page(["op": "back"]) }
    @MainActor func resize(_ s: PageSettings) async throws -> EnginePage { try await page(Self.resizeRequest(s)) }

    /// An await always ends: with the reply, or with `CancellationError` once the session is closed.
    @MainActor private func page(_ body: [String: Any]) async throws -> EnginePage {
        try await withCheckedThrowingContinuation { c in
            send(body, DeskReply.page, closed: { c.resume(throwing: CancellationError()) }) { c.resume(with: $0) }
        }
    }

    /// Queues a request now and delivers its result on the main queue. After `close()`, `done` is never called;
    /// `closed` is called instead, so a caller that waits can stop waiting.
    @MainActor
    func send<T>(_ body: [String: Any], _ parse: @escaping ([String: Any]) throws -> T,
                 closed onClosed: (@MainActor () -> Void)? = nil,
                 done: @escaping @MainActor (Result<T, Error>) -> Void) {
        guard !closed else { onClosed?(); return }
        let opening = body["op"] as? String == "open"
        Self.queue.async {
            let result = Result { try parse(DeskReply.object(self.request(body, opening: opening))) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if self.closed { onClosed?() } else { done(result) }
                }
            }
        }
    }

    /// Drops pending callbacks now and frees the engine after the requests already queued.
    @MainActor
    func close() {
        closed = true
        Self.queue.async {
            self.transport?.close()
            self.transport = nil
        }
    }

    private func request(_ body: [String: Any], opening: Bool) throws -> Data {
        if broken && !opening { throw EngineError.stopped("the engine was reset; reopen the book") }
        if let why = Self.refusal(body) { throw EngineError.refused(why) }
        let line = try DeskReply.encode(body)
        let engine: DeskTransport
        if let transport { engine = transport } else {
            engine = try make()
            transport = engine
        }
        do {
            let reply = try engine.request(line)
            broken = false
            return reply
        } catch {
            // The binding asks callers to discard the reader after a thrown error.
            transport = nil
            broken = true
            throw EngineError.stopped(String(describing: error))
        }
    }

    // MARK: Limits

    /// The mobile binding's page limits. It refuses larger pages without moving; the app never asks for them.
    static let maxPixels = 8_388_608
    static let maxSide = 4096

    /// Refuses page settings the binding cannot answer, before the engine sees them, so the engine never moves.
    static func refusal(_ body: [String: Any]) -> String? {
        guard let w = body["width"] as? Int, let h = body["height"] as? Int,
              let size = body["size"] as? Double, let margin = body["margin"] as? Double else { return nil }
        if w < 1 || h < 1 || w > maxSide || h > maxSide || w * h > maxPixels { return "page size \(w) × \(h) is out of range" }
        if size < 4 || size > 400 { return "type size \(size) is out of range" }
        if !fits(width: w, height: h, size: size, margin: margin) { return "the margins leave no room for two lines" }
        return nil
    }

    /// Room for two lines inside the margins, with the engine's 1.5 line height.
    static func fits(width: Int, height: Int, size: Double, margin: Double) -> Bool {
        Double(width) - 2 * margin >= 2 * size && Double(height) - 2 * margin >= 2 * 1.5 * size
    }

    /// All seven settings on every open and resize, as the desk protocol asks.
    static func openRequest(_ s: PageSettings, progress: String) -> [String: Any] {
        s.fields.merging(["op": "open", "progress": progress]) { a, _ in a }
    }

    static func resizeRequest(_ s: PageSettings) -> [String: Any] {
        s.fields.merging(["op": "resize"]) { a, _ in a }
    }
}

extension PageSettings {
    /// Page settings for a view of `points`, drawn at the screen's scale when the binding allows it
    /// and at a lower scale otherwise. Nil when the view is too small for two lines.
    static func fitting(_ points: CGSize, screenScale: CGFloat, typeSize: CGFloat, margin: CGFloat,
                        family: String = PageSettings.defaultFamily, leading: Double = PageSettings.defaultLeading,
                        justify: Bool = true) -> (PageSettings, CGFloat)? {
        guard points.width >= 1, points.height >= 1 else { return nil }
        let side = CGFloat(EngineSession.maxSide) / max(points.width, points.height)
        let area = (CGFloat(EngineSession.maxPixels) / (points.width * points.height)).squareRoot()
        let scale = min(screenScale, side, area)
        let s = PageSettings(width: Int((points.width * scale).rounded(.down)), height: Int((points.height * scale).rounded(.down)),
                             size: (typeSize * scale).rounded(), margin: (margin * scale).rounded(),
                             family: family, leading: leading, justify: justify)
        guard s.width >= 1, s.height >= 1,
              EngineSession.fits(width: s.width, height: s.height, size: s.size, margin: s.margin) else { return nil }
        return (s, scale)
    }
}

extension EnginePage {
    /// The engine's 8-bit gray page, recolored from ink (0) to paper (255) in the Blood theme.
    /// Uses the bytes as palette indices, so no pixel copy is made.
    func image(paper: (UInt8, UInt8, UInt8) = Ink.paperRGB, ink: (UInt8, UInt8, UInt8) = Ink.inkRGB) -> CGImage? {
        var table = [UInt8]()
        table.reserveCapacity(256 * 3)
        for g in 0..<256 {
            for (a, b) in [(ink.0, paper.0), (ink.1, paper.1), (ink.2, paper.2)] {
                table.append(UInt8((Int(a) * (255 - g) + Int(b) * g + 127) / 255))
            }
        }
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let space = CGColorSpace(indexedBaseSpace: srgb, last: 255, colorTable: table),
              let provider = CGDataProvider(data: pixels as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
