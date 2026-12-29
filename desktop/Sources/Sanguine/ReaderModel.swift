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
    /// An internal link is under the point, so "Go to note" can follow it.
    let link: Bool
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
    /// A drag selection on one page, as chapter text offsets `lo..<hi`.
    @Published var selection: Selection?
    /// A clicked highlight whose menu is showing.
    @Published var picked: Highlight?
    @Published private(set) var contents: [ContentsItem]?
    @Published private(set) var contentsError: String?
    /// The left-page progress before a link was followed. The return bar reopens it.
    @Published private(set) var returnTo: String?

    struct Selection: Equatable {
        let onRight: Bool
        let anchor: Int
        let focus: Int
        let lo: Int
        let hi: Int
    }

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
        selection = nil
        picked = nil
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
    private func run(_ name: String, save: Bool = false, _ op: @escaping (Spread) throws -> Bool, done: ((Bool) -> Void)? = nil) {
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
                if let failure {
                    // A refusal leaves the engine's page as it was; only a stopped engine is a failure.
                    if let e = failure as? EngineError, e.isRefusal, let done { self.show(sp); done(false); return }
                    self.failure = "\(failure)"
                    done?(false)
                    return
                }
                self.show(sp)
                done?(true)
                if save, moved, let l = sp.left {
                    self.unresolved = nil
                    self.app.record(self.record.digest, progress: l.progress, percentage: l.percentage)
                }
                if save, !moved { self.app.showToast(self.edgeMessage) }
            }
        }
    }

    private var edgeMessage = ""

    private func run(_ name: String, _ op: @escaping (Spread) throws -> Void, done: ((Bool) -> Void)? = nil) {
        run(name, save: false, { sp in try op(sp); return true }, done: done)
    }

    func next() {
        if note != nil { note = nil; return }
        selection = nil; picked = nil
        edgeMessage = "End of the book"
        run("next", save: true) { try $0.next() }
    }

    func back() {
        if note != nil { note = nil; return }
        selection = nil; picked = nil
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

    /// A click on a page: a note opens over the page, an internal link is followed, a highlight shows its menu;
    /// otherwise the thirds turn or show controls.
    func click(at p: CGPoint, onRight: Bool, fraction: Double) {
        if selection != nil || picked != nil { selection = nil; picked = nil; return }
        if note != nil { note = nil; return }
        if panel != nil { panel = nil; return }
        guard let sp = spread, let g = geometry else { return }
        let x = Double(p.x * g.scale), y = Double(p.y * g.scale)
        let gen = generation
        queue.async { [weak self] in
            let hit = (try? sp.note(x: x, y: y, onRight: onRight)) ?? NoteHit(text: "", link: false)
            debug("engine: note at \(Int(x)),\(Int(y)) text=\(!hit.text.isEmpty) link=\(hit.link)")
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                if !hit.text.isEmpty {
                    self.note = NoteCard(text: hit.text, link: hit.link, point: p, onRight: onRight)
                } else if hit.link {
                    self.follow(at: p, onRight: onRight)
                } else if let h = self.highlight(at: p, onRight: onRight) {
                    self.picked = h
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

    // MARK: Links and contents

    /// Follows the internal link at a point. The current left page becomes the place to return to.
    func follow(at p: CGPoint, onRight: Bool) {
        guard let g = geometry, let from = left?.progress else { return }
        let x = Double(p.x * g.scale), y = Double(p.y * g.scale)
        note = nil
        selection = nil
        let back = returnTo ?? from
        run("follow") { sp in try sp.follow(x: x, y: y, onRight: onRight) } done: { [weak self] ok in
            if ok { self?.returnTo = back } else { self?.app.showToast("This link leads nowhere in the book") }
        }
    }

    func followNote() {
        guard let n = note else { return }
        follow(at: n.point, onRight: n.onRight)
    }

    /// Opens the passage the reader came from, exactly as it was.
    func returnToPassage() {
        guard let p = returnTo else { return }
        reopen(at: p, save: false) { [weak self] ok in if ok { self?.returnTo = nil } }
    }

    func dismissReturn() { returnTo = nil }

    func loadContents() {
        guard contents == nil else { return }
        guard let sp = spread else { return }
        let gen = generation
        queue.async { [weak self] in
            var items: [ContentsItem]?
            var err: String?
            do { items = try sp.contents() } catch { err = "\(error)" }
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                self.contents = items
                self.contentsError = err
            }
        }
    }

    /// The contents entry the left page belongs to: the last enabled heading at or before its spine entry.
    var currentContentsIndex: Int? {
        guard let spine = left?.spine, let items = contents else { return nil }
        return items.last { $0.enabled && $0.spine <= spine }?.index
    }

    /// Opens a contents entry. This is a deliberate move, so it is saved.
    func jump(_ item: ContentsItem) {
        guard item.enabled else { return }
        panel = nil
        returnTo = nil
        run("jump \(item.spine)", save: true) { sp in try sp.jump(spine: item.spine, fragment: item.fragment); return true }
    }

    /// A checked open at a saved point, as a highlight or the return bar needs. A refusal keeps the page.
    func reopen(at progress: String, save: Bool, then: ((Bool) -> Void)? = nil) {
        guard let g = geometry else { return }
        let s = g.settings(typeSize: app.typeSize)
        note = nil
        selection = nil
        picked = nil
        run("open saved", save: save) { sp in try sp.reopen(s, progress: progress, twoUp: g.twoUp); return true } done: { ok in
            then?(ok)
        }
    }

    // MARK: Selection and highlights

    /// The cells of a page in reading order.
    func cells(onRight: Bool) -> [Cell] { (onRight ? right : left)?.cells ?? [] }

    func page(onRight: Bool) -> EnginePage? { onRight ? right : left }

    /// The cell nearest a point in page points, by line and then across it.
    private func cellIndex(at p: CGPoint, in cells: [Cell]) -> Int? {
        guard let g = geometry, !cells.isEmpty else { return nil }
        let x = Double(p.x * g.scale), y = Double(p.y * g.scale)
        var best: (Int, Double, Double)?
        for (i, c) in cells.enumerated() {
            let dy = y < c.y ? c.y - y : (y > c.y + c.h ? y - c.y - c.h : 0)
            let dx = x < c.x ? c.x - x : (x > c.x + c.w ? x - c.x - c.w : 0)
            if best == nil || dy < best!.1 || (dy == best!.1 && dx < best!.2) { best = (i, dy, dx) }
        }
        return best?.0
    }

    func drag(from a: CGPoint, to b: CGPoint, onRight: Bool) {
        note = nil
        picked = nil
        let list = cells(onRight: onRight)
        guard let i = cellIndex(at: a, in: list), let j = cellIndex(at: b, in: list) else { return }
        let lo = min(list[i].start, list[j].start), hi = max(list[i].end, list[j].end)
        selection = Selection(onRight: onRight, anchor: i, focus: j, lo: lo, hi: hi)
    }

    /// Rectangles in page points, one per line, covering cells within `lo..<hi`.
    func rects(lo: Int, hi: Int, onRight: Bool) -> [CGRect] {
        guard let g = geometry else { return [] }
        var rows: [Int: CGRect] = [:]
        for c in cells(onRight: onRight) where c.start >= lo && c.end <= hi {
            let r = CGRect(x: c.x / g.scale, y: c.y / g.scale, width: c.w / g.scale, height: c.h / g.scale)
            rows[c.row] = rows[c.row].map { $0.union(r) } ?? r
        }
        return rows.keys.sorted().map { rows[$0]! }
    }

    /// Highlights that fall on a page: same spine entry and the same chapter text.
    func highlights(onRight: Bool) -> [Highlight] {
        guard let p = page(onRight: onRight), !p.chapterHash.isEmpty else { return [] }
        return app.highlights(record.digest).filter { $0.spine == p.spine && $0.startPoint?.hash == p.chapterHash }
    }

    func highlight(at p: CGPoint, onRight: Bool) -> Highlight? {
        guard let g = geometry else { return nil }
        let x = Double(p.x * g.scale), y = Double(p.y * g.scale)
        guard let c = cells(onRight: onRight).first(where: { x >= $0.x && x <= $0.x + $0.w && y >= $0.y && y <= $0.y + $0.h }) else { return nil }
        return highlights(onRight: onRight).first { h in
            guard let a = h.startPoint, let b = h.endPoint else { return false }
            return c.start >= a.offset && c.end <= b.offset
        }
    }

    /// Saves the selection as a highlight. The engine supplies the exact quote.
    func saveSelection(color: String) {
        guard let sel = selection, let sp = spread, let p = page(onRight: sel.onRight), !p.chapterHash.isEmpty else { return }
        let digest = record.digest, spine = p.spine, hash = p.chapterHash
        let gen = generation
        queue.async { [weak self] in
            let result = Result { try sp.quote(start: sel.lo, end: sel.hi, onRight: sel.onRight) }
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                switch result {
                case .failure(let e): self.app.showToast("Cannot highlight: \(e)")
                case .success(let quote):
                    guard quote.utf8.count <= Highlight.maxQuoteBytes else {
                        self.app.showToast("Highlights hold at most 4096 bytes of text")
                        return
                    }
                    let h = Highlight(id: UUID().uuidString.lowercased(),
                                      start: Position.make(spine: spine, offset: sel.lo, hash: hash),
                                      end: Position.make(spine: spine, offset: sel.hi, hash: hash),
                                      quote: quote, spine: spine, color: color, created: Date(), updated: Date(), extra: nil)
                    guard h.isValid else { self.app.showToast("Cannot highlight this selection"); return }
                    self.app.saveHighlight(digest, h)
                    self.selection = nil
                }
            }
        }
    }

    func copySelection() {
        guard let sel = selection, let sp = spread else { return }
        queue.async { () -> Void in
            guard let q = try? sp.quote(start: sel.lo, end: sel.hi, onRight: sel.onRight) else { return }
            DispatchQueue.main.async {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(q, forType: .string)
            }
        }
        selection = nil
    }

    func recolor(_ h: Highlight, _ color: String) {
        var n = h
        n.color = color
        n.updated = Date()
        app.saveHighlight(record.digest, n)
        picked = nil
    }

    func removePicked() {
        guard let h = picked else { return }
        app.removeHighlight(record.digest, h.id)
        picked = nil
    }

    /// Opens the passage of a highlight with a checked open, and saves it as the reading position.
    func open(_ h: Highlight) {
        panel = nil
        returnTo = nil
        reopen(at: h.start, save: true) { [weak self] ok in
            if !ok { self?.app.showToast("This highlight's passage cannot be found in this copy") }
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

    /// Esc: selection, note, panel, controls, a followed link, then the library.
    func escape() {
        if selection != nil || picked != nil { selection = nil; picked = nil }
        else if note != nil { note = nil }
        else if panel != nil { panel = nil }
        else if chrome { chrome = false }
        else if returnTo != nil { returnToPassage() }
        else { app.closeReader() }
    }

    var percentLabel: String {
        guard let l = left else { return "" }
        return "\(Int((l.percentage * 100).rounded()))%"
    }
}
