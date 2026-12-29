import AppKit
import SwiftUI
import SanguineCore

/// Where the pages sit in the reader window, in points.
struct PageGeometry: Equatable {
    var pageWidth: CGFloat
    var pageHeight: CGFloat
    var twoUp: Bool
    var scale: CGFloat

    static let topStrip: CGFloat = 40
    static let bottomStrip: CGFloat = 40
    static let side: CGFloat = 56
    static let gap: CGFloat = 40

    static func fit(_ size: CGSize, scale: CGFloat, mode: String) -> PageGeometry {
        let h = max(240, size.height - topStrip - bottomStrip - 16)
        let twoUp = mode == "Spread" || (mode == "Auto" && size.width >= 980)
        let maxW = h * 0.74
        let w = twoUp ? min((size.width - side * 2 - gap) / 2, maxW) : min(size.width - side * 2, maxW)
        return PageGeometry(pageWidth: max(200, w.rounded()), pageHeight: h.rounded(), twoUp: twoUp, scale: scale)
    }

    func settings(typeSize: Double) -> PageSettings {
        let margin = min(36.0, Double(pageWidth) * 0.08)
        return PageSettings(width: Int(pageWidth * scale), height: Int(pageHeight * scale),
                            size: (typeSize * Double(scale)).rounded(), margin: (margin * Double(scale)).rounded())
    }
}

struct NoteCard: Equatable {
    let text: String
    /// The clicked point in the page's coordinates, in points.
    let point: CGPoint
    let onRight: Bool
}

@MainActor
final class ReaderModel: ObservableObject {
    let record: BookRecord
    unowned let app: AppModel
    @Published private(set) var left: EnginePage?
    @Published private(set) var right: EnginePage?
    @Published private(set) var leftImage: CGImage?
    @Published private(set) var rightImage: CGImage?
    @Published private(set) var geometry: PageGeometry?
    @Published var note: NoteCard?
    @Published var chrome = false
    @Published var panel: String?
    @Published private(set) var failure: String?
    /// The saved position could not be placed in this edition. It stays saved until the reader moves.
    @Published private(set) var unresolved: String?
    @Published private(set) var remote: ProgressHead?
    @Published private(set) var loading = true

    private let file: URL
    private var startProgress: String
    private let queue = DispatchQueue(label: "sanguine.engine", qos: .userInteractive)
    private var spread: Spread?
    private var engine: DeskEngine?
    private var generation = 0
    private var pendingLayout: DispatchWorkItem?
    private var opened = false

    init(app: AppModel, record: BookRecord, file: URL, progress: String) {
        self.app = app
        self.record = record
        self.file = file
        startProgress = progress
    }

    func close() {
        let e = engine
        engine = nil
        spread = nil
        queue.async { e?.close() }
    }

    /// The window changed size, or a setting that changes the layout.
    func layout(size: CGSize, scale: CGFloat) {
        let g = PageGeometry.fit(size, scale: scale, mode: app.pagesMode)
        guard g != geometry || !opened else { return }
        geometry = g
        pendingLayout?.cancel()
        let work = DispatchWorkItem { [weak self] in Task { @MainActor in self?.applyLayout() } }
        pendingLayout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (opened ? 0.15 : 0), execute: work)
    }

    func relayout() {
        guard let g = geometry else { return }
        geometry = PageGeometry(pageWidth: g.pageWidth, pageHeight: g.pageHeight, twoUp: g.twoUp, scale: g.scale)
        applyLayout()
    }

    private func applyLayout() {
        guard let g = geometry else { return }
        let s = g.settings(typeSize: app.typeSize)
        note = nil
        if !opened {
            opened = true
            start(s, twoUp: g.twoUp, progress: startProgress)
            return
        }
        run("resize \(s.width)x\(s.height) size \(s.size)") { sp in try sp.resize(s, twoUp: g.twoUp) }
    }

    private func start(_ s: PageSettings, twoUp: Bool, progress: String) {
        loading = true
        failure = nil
        let desk = app.deskURL, font = app.fontPrefix, file = file
        let usable = progress.isEmpty || Position.isSanguine(progress)
        if !usable { unresolved = "The saved position comes from another reader format. It is kept, but Sanguine cannot open it." }
        let from = usable ? progress : ""
        generation += 1
        let gen = generation
        queue.async { [weak self] in
            var result: Result<Spread, Error>
            let t = Date()
            defer { debug("engine: open \(s.width)x\(s.height) size \(s.size) in \(Int(Date().timeIntervalSince(t) * 1000)) ms") }
            do {
                let e = try DeskEngine(executable: desk, epub: file, fontPrefix: font)
                let sp = Spread(engine: e)
                try sp.open(s, progress: from, twoUp: twoUp)
                result = .success(sp)
            } catch {
                result = .failure(error)
            }
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                self.loading = false
                switch result {
                case .success(let sp):
                    self.spread = sp
                    self.engine = sp.engine
                    self.show(sp)
                case .failure(let error):
                    if let e = error as? EngineError, e.isRefusal, !from.isEmpty {
                        self.unresolved = "Your saved place cannot be found in this copy (\(e)). It is kept until you turn a page."
                    } else {
                        self.failure = "\(error)"
                    }
                }
            }
        }
    }

    /// Opens again from the start, or from another position, without saving anything.
    func restart(at progress: String) {
        close()
        unresolved = nil
        remote = nil
        guard let g = geometry else { return }
        start(g.settings(typeSize: app.typeSize), twoUp: g.twoUp, progress: progress)
    }

    func offerRemote(_ head: ProgressHead) { remote = head }

    func acceptRemote() {
        guard let p = remote?.progress else { return }
        app.record(record.digest, progress: p, percentage: remote?.percentage ?? 0)
        restart(at: p)
    }

    func dismissRemote() { remote = nil }

    /// Runs one engine operation after any earlier ones. The engine queue is serial, so turns, resizes and note
    /// lookups happen in the order the reader asked for them.
    private func run(_ name: String, save: Bool = false, _ op: @escaping (Spread) throws -> Bool) {
        guard let sp = spread else { debug("engine: \(name) before open"); return }
        let gen = generation
        queue.async { [weak self] in
            var moved = false
            var failure: Error?
            let t = Date()
            do { moved = try op(sp) } catch { failure = error }
            debug("engine: \(name) moved=\(moved) \(failure.map { "\($0)" } ?? "ok") in \(Int(Date().timeIntervalSince(t) * 1000)) ms")
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                if let failure { self.failure = "\(failure)"; return }
                self.show(sp)
                if save, moved, let l = sp.left {
                    self.unresolved = nil
                    self.app.record(self.record.digest, progress: l.progress, percentage: l.percentage)
                }
                if save, !moved { self.app.showToast(self.edgeMessage) }
            }
        }
    }

    private var edgeMessage = ""

    private func run(_ name: String, _ op: @escaping (Spread) throws -> Void) {
        run(name, save: false) { sp in try op(sp); return true }
    }

    func next() {
        if note != nil { note = nil; return }
        edgeMessage = "End of the book"
        run("next", save: true) { try $0.next() }
    }

    func back() {
        if note != nil { note = nil; return }
        edgeMessage = "Start of the book"
        run("back", save: true) { try $0.back() }
    }

    func changeSize(_ delta: Int) {
        let steps: [Double] = [14, 16, 18, 20, 22, 24, 28, 32, 36]
        let i = steps.firstIndex { $0 >= app.typeSize } ?? 3
        let j = min(max(i + delta, 0), steps.count - 1)
        guard steps[j] != app.typeSize else { return }
        app.typeSize = steps[j]
        relayout()
    }

    /// A click on a page: a linked note opens over the page; otherwise the thirds turn or show controls.
    func click(at p: CGPoint, onRight: Bool, fraction: Double) {
        if note != nil { note = nil; return }
        if panel != nil { panel = nil; return }
        guard let sp = spread, let g = geometry else { return }
        let x = Double(p.x * g.scale), y = Double(p.y * g.scale)
        let gen = generation
        queue.async { [weak self] in
            let text = (try? sp.note(x: x, y: y, onRight: onRight)) ?? ""
            debug("engine: note at \(Int(x)),\(Int(y)) \(text.isEmpty ? "none" : "found")")
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                if !text.isEmpty {
                    self.note = NoteCard(text: text, point: p, onRight: onRight)
                } else if fraction < 0.33 {
                    self.back()
                } else if fraction > 0.67 {
                    self.next()
                } else {
                    self.chrome.toggle()
                }
            }
        }
    }

    func retint() {
        let pal = app.palette
        leftImage = left.flatMap { pal.tint($0) }
        rightImage = right.flatMap { pal.tint($0) }
    }

    private func show(_ sp: Spread) {
        left = sp.left
        right = sp.right
        retint()
    }

    /// Esc: note, then panel, then controls, then the library.
    func escape() {
        if note != nil { note = nil } else if panel != nil { panel = nil } else if chrome { chrome = false } else { app.closeReader() }
    }

    var percentLabel: String {
        guard let l = left else { return "" }
        return "\(Int((l.percentage * 100).rounded()))%"
    }
}
