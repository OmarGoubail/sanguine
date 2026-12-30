import AppKit
import SwiftUI
import SanguineCore

/// Where the pages sit in the page area, in points. The page area is what the header, footer and sidebar leave.
struct PageGeometry: Equatable {
    var pageWidth: CGFloat
    var pageHeight: CGFloat
    var twoUp: Bool
    var scale: CGFloat
    var margin: CGFloat = 32
    /// Two pages were chosen but the area is too narrow. One shows, and the choice is kept.
    var blocked = false
    /// One continuous column.
    var scroll = false

    static let side: CGFloat = 40
    static let gap: CGFloat = 40
    static let vpad: CGFloat = 16
    /// Two columns need room for about this many letters each, as on phone and e-reader.
    static let minColumnLetters: CGFloat = 45
    static let placeholder = PageGeometry(pageWidth: 400, pageHeight: 600, twoUp: false, scale: 2)

    static func margin(_ name: String, width: CGFloat) -> CGFloat {
        switch name {
        case "Narrow": return min(22, width * 0.05).rounded()
        case "Wide": return min(64, width * 0.12).rounded()
        default: return min(36, width * 0.08).rounded()
        }
    }

    /// The text measure in points: about 34 em, roughly 65 to 70 letters per line.
    static func measure(_ t: BookType) -> CGFloat { CGFloat(t.size) * 34 }

    /// Pages fill the width up to the measure, in Flip and Scroll alike. Two pages need about 45 letters each.
    static func fit(_ area: CGSize, scale: CGFloat, type t: BookType) -> PageGeometry {
        let h = max(240, area.height - vpad * 2).rounded()
        let room = max(200, area.width - side * 2)
        let size = CGFloat(t.size)
        let full = measure(t) + 2 * margin(t.margins, width: measure(t))
        let oneW = min(room, full).rounded()
        if t.flow == "Scroll" {
            return PageGeometry(pageWidth: oneW, pageHeight: h, twoUp: false, scale: scale, margin: margin(t.margins, width: oneW), scroll: true)
        }
        let twoW = min((room - gap) / 2, full).rounded()
        let fitsTwo = twoW - 2 * margin(t.margins, width: twoW) >= minColumnLetters * size * 0.48
        let twoUp = t.columns != "One" && fitsTwo
        let w = twoUp ? twoW : oneW
        return PageGeometry(pageWidth: max(200, w), pageHeight: h, twoUp: twoUp, scale: scale,
                            margin: margin(t.margins, width: w), blocked: t.columns == "Two" && !fitsTwo)
    }

    func settings(_ t: BookType) -> PageSettings {
        PageSettings(width: Int(pageWidth * scale), height: Int(pageHeight * scale), size: (t.size * Double(scale)).rounded(),
                     margin: Double(margin * scale).rounded(), family: t.family, leading: t.leading, justify: t.align == "Justified")
    }

    var spreadWidth: CGFloat { twoUp ? pageWidth * 2 + Self.gap : pageWidth }
}

/// One page of the scrolling column, cut to its ink so pages read as one column.
struct ColumnItem: Identifiable {
    let page: EnginePage
    /// The part of the page that shows, in page points from its top.
    let top: CGFloat
    let height: CGFloat
    var image: CGImage?
    var id: String { page.progress }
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
    /// The left page, or in Scroll the page at the top of the window.
    /// The reading position's page. Entering a section looks up its headings for chapter names.
    @Published private(set) var left: EnginePage? {
        didSet { if let l = left, l.spine != oldValue?.spine { resolveHeadings(spines: [l.spine]) } }
    }
    @Published private(set) var right: EnginePage?
    @Published private(set) var leftImage: CGImage?
    @Published private(set) var rightImage: CGImage?
    @Published private(set) var geometry: PageGeometry?
    /// Scroll: the pages in the window, top to bottom.
    @Published private(set) var column: [ColumnItem] = []
    /// Scroll: a position or a distance the column view applies once.
    @Published private(set) var scrollRequest: ScrollRequest?
    @Published var note: NoteCard?
    /// Quiet: the header shows while the pointer is at the top edge, or after M.
    @Published var chrome = false
    /// "appearance" while Aa is open.
    @Published var panel: String?
    /// A narrow window shows the sidebar over the page until the reader picks something.
    @Published var sideOverlay = false
    @Published private(set) var windowWidth: CGFloat = 1200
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
    /// Exact points of contents headings, by item index, for books that put several headings in one spine entry.
    @Published private(set) var contentsAt: [Int: Position.Point] = [:]
    /// Sections whose heading positions were asked for. Only sections with two or more headings need a lookup,
    /// and only when a panel shows their names; until then no lookup runs and no search process starts.
    private var headingSpines: Set<Int> = []
    private var pendingHeadingSpines: Set<Int> = []
    /// The passage before the last jump from Contents, Highlights, a link or Search. Turns, resizes and previews
    /// keep it; the return bar reopens it with the current settings.
    @Published private(set) var returnPoint: ReturnPoint?
    /// The search result the reader opened, marked on the page until the next jump.
    @Published private(set) var hit: SearchHit?
    let search: ReaderSearch
    /// Page counts for the current Flip layout, from a background process. Nil while counting, in Scroll, or
    /// when `desk` cannot count.
    @Published private(set) var pages: PageMap?
    /// The settings when Aa opened. Cancel puts them back.
    @Published private(set) var aaEntry: Settings?
    /// The page layout when Aa opened, for the outcome line.
    private(set) var aaPagesBefore: PageGeometry?

    struct Selection: Equatable {
        let onRight: Bool
        let anchor: Int
        let focus: Int
        let lo: Int
        let hi: Int
    }

    struct ScrollRequest: Equatable {
        enum Kind: Equatable { case anchor(String, CGFloat), screens(Int) }
        let kind: Kind
        let token: Int
    }

    static let narrowWindow: CGFloat = 900

    private let file: URL
    private var startProgress: String
    private let queue = DispatchQueue(label: "sanguine.engine", qos: .userInteractive)
    private var spread: Spread?
    private var col: Column?
    private var engine: DeskEngine?
    private var generation = 0
    private var pendingLayout: DispatchWorkItem?
    /// Each layout request; only the latest flow switch may finish. A switch to Scroll that is still queued moves the
    /// engine, so a Flip layout asked for meanwhile opens the spread's own page again instead of resizing.
    private var layoutToken = 0
    private var switching = false
    private var opened = false
    private var area: CGSize?
    /// The settings the engine last laid out, so an unchanged layout costs nothing.
    private var applied: (PageSettings, Bool, Bool)?
    private var requestToken = 0
    /// Scroll: the item at the top of the view and how far it is scrolled past, in points.
    private var columnTop: (String, CGFloat)?
    private var extending = false
    private var lastReport: (toTop: CGFloat, toBottom: CGFloat, viewport: CGFloat)?
    private var saveTask: Task<Void, Never>?
    private lazy var counter = PageCounter(desk: app.deskURL, epub: file, fontPrefix: app.fontPrefix)
    private var countedLayout: PageLayout?
    private var pendingCount: DispatchWorkItem?

    init(app: AppModel, record: BookRecord, file: URL, progress: String) {
        self.app = app
        self.record = record
        self.file = file
        startProgress = progress
        search = ReaderSearch(executable: app.deskURL, epub: file, fontPrefix: app.fontPrefix)
    }

    func close() {
        if aaEntry != nil { closeAa(keep: true) }
        search.close()
        let e = engine
        engine = nil
        spread = nil
        col = nil
        generation += 1
        switching = false
        navigating = 0
        pendingLayout?.cancel()
        saveTask?.cancel()
        queue.async { e?.close() }
        stopCount()
    }

    // MARK: Settings

    /// This book's type and page settings.
    var type: BookType { app.settings.type(for: record.digest) }
    var ownSettings: Int { app.settings.books[record.digest]?.count ?? 0 }
    var narrow: Bool { windowWidth < Self.narrowWindow }
    var sidebarOn: Bool { narrow ? sideOverlay : app.settings.sidebar }
    var quiet: Bool { app.settings.quiet }

    func setWindow(width: CGFloat) {
        if windowWidth != width { windowWidth = width }
    }

    /// Changes this book's settings and lays the page out again around the same passage.
    func setType(_ change: (inout BookType) -> Void) {
        app.settings.setType(record.digest, change)
        relayout()
    }

    func resetBook() {
        app.settings.books[record.digest] = nil
        relayout()
        app.showToast("\(record.title) now follows your defaults")
    }

    func makeDefault() {
        app.settings.makeDefault(record.digest)
        let others = app.settings.books.keys.compactMap { d in app.books.first { $0.digest == d }?.title }.sorted()
        relayout()
        app.showToast("New default for all books" + (others.isEmpty ? "" : ". \(others.joined(separator: ", ")) keep\(others.count == 1 ? "s" : "") their own settings"))
    }

    func setTheme(_ name: String) { app.themeName = name; retint() }
    func setSoftContrast(_ on: Bool) { app.softContrast = on; retint() }

    func toggleQuiet() {
        app.settings.quiet.toggle()
        chrome = false
        if quiet && panel == nil { app.showToast("Quiet: header and footer hidden. Q or the top edge brings them back.") }
    }

    /// Shows or hides the sidebar, or switches its list. The same list again hides it, as Ink does.
    func setSidebar(_ tab: String? = nil) {
        let on = sidebarOn
        if on && (tab == nil || app.settings.sideTab == tab) {
            if narrow { sideOverlay = false } else { app.settings.sidebar = false }
        } else {
            if let tab { app.settings.sideTab = tab }
            if narrow { sideOverlay = true } else { app.settings.sidebar = true }
        }
        if sidebarOn && app.settings.sideTab == "contents" { loadContents() }
    }

    func changeSize(_ delta: Int) {
        let steps = BookType.sizes
        let i = steps.firstIndex { $0 >= type.size } ?? 3
        let j = min(max(i + delta, 0), steps.count - 1)
        guard steps[j] != type.size else { return }
        setType { $0.size = steps[j] }
        keyToast("Text size \(Int(steps[j]))")
    }

    func setColumns(_ v: String) {
        setType { $0.columns = v }
        keyToast("Columns: \(v)" + (type.flow == "Scroll" ? " · used in Flip" : geometry?.blocked == true ? " · needs a wider window, showing one" : ""))
    }

    func toggleFlow() {
        let v = type.flow == "Flip" ? "Scroll" : "Flip"
        setType { $0.flow = v }
        keyToast("Flow: \(v)")
    }

    private func keyToast(_ s: String) {
        if panel == nil { app.showToast(s + " · this book") }
    }

    // MARK: Appearance preview

    func openAa() {
        if panel == "appearance" { return closeAa(keep: true) }
        aaEntry = app.settings
        aaPagesBefore = geometry
        app.previewing = true
        note = nil
        panel = "appearance"
    }

    /// Done keeps the changes and saves them; Cancel puts back every setting as it was when Aa opened.
    func closeAa(keep: Bool) {
        guard let entry = aaEntry else { panel = nil; return }
        let changes = changesSince(entry)
        aaEntry = nil
        panel = nil
        if keep {
            app.previewing = false
            if !changes.isEmpty { app.showToast("Saved for \(record.title): " + changes.prefix(3).joined(separator: ", ") + (changes.count > 3 ? "…" : "")) }
        } else {
            app.settings = entry
            app.previewing = false
            retint()
            relayout()
            if !changes.isEmpty { app.showToast("Appearance put back as it was") }
        }
    }

    /// What differs from `entry`, as "Text size 20 → 24".
    func changesSince(_ entry: Settings) -> [String] {
        let a = entry.type(for: record.digest), b = type
        var out: [String] = []
        func add(_ label: String, _ x: String, _ y: String) { if x != y { out.append("\(label) \(x) → \(y)") } }
        add("Flow", a.flow, b.flow)
        add("Columns", a.columns, b.columns)
        add("Text size", "\(Int(a.size))", "\(Int(b.size))")
        add("Font", a.familyName, b.familyName)
        add("Line spacing", a.spacing, b.spacing)
        add("Margins", a.margins, b.margins)
        add("Alignment", a.align, b.align)
        add("Theme", entry.theme, app.settings.theme)
        add("Contrast", entry.softContrast ? "Soft" : "Standard", app.settings.softContrast ? "Soft" : "Standard")
        add("Rules", entry.fineRules ? "Fine" : "Bold", app.settings.fineRules ? "Fine" : "Bold")
        add("Corners", entry.roundedCorners ? "Soft" : "Square", app.settings.roundedCorners ? "Soft" : "Square")
        add("Quiet", entry.quiet ? "On" : "Off", app.settings.quiet ? "On" : "Off")
        add("Sidebar", entry.sidebar ? "Shown" : "Hidden", app.settings.sidebar ? "Shown" : "Hidden")
        if entry.type != app.settings.type { out.append("Default type changed") }
        return out
    }

    // MARK: Layout

    /// The page area changed size, or the display scale did.
    func layout(area size: CGSize, scale: CGFloat) {
        guard size.width > 0, size.height > 0 else { return }
        let first = area == nil
        area = size
        geometry = PageGeometry.fit(size, scale: scale, type: type)
        pendingLayout?.cancel()
        let work = DispatchWorkItem { [weak self] in Task { @MainActor in self?.applyLayout() } }
        pendingLayout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (first ? 0 : 0.15), execute: work)
    }

    /// A setting that changes the layout. Nothing is saved: the same passage stays at the top.
    func relayout() {
        guard let a = area, let g = geometry else { return }
        geometry = PageGeometry.fit(a, scale: g.scale, type: type)
        pendingLayout?.cancel()
        applyLayout()
    }

    private func applyLayout() {
        guard let g = geometry else { return }
        let s = g.settings(type)
        if let (s0, two0, scroll0) = applied, s0 == s, two0 == g.twoUp, scroll0 == g.scroll { return }
        note = nil
        selection = nil
        picked = nil
        if !opened {
            opened = true
            applied = (s, g.twoUp, g.scroll)
            start(s, g, progress: startProgress)
            return
        }
        guard spread != nil || col != nil else { return }
        applied = (s, g.twoUp, g.scroll)
        layoutToken += 1
        let token = layoutToken
        if g.scroll {
            // From Flip, the left page's point; in Scroll, the line at the top of the view.
            let from = col != nil ? (columnPosition()?.progress ?? left?.progress ?? "") : (left?.progress ?? "")
            if col == nil { switching = true }
            openColumn(s, at: from, save: false, token: token)
        } else if col != nil {
            let pos = columnPosition()
            let line = pos?.progress ?? left?.progress ?? "", page = left?.progress ?? ""
            let e = engine, gen = generation
            queue.async { [weak self] in
                guard let e else { return }
                let sp = Spread(engine: e)
                let result = Result { () -> (EnginePage?, EnginePage?) in
                    do { try sp.open(s, progress: line, twoUp: g.twoUp) } catch let err as EngineError where err.isRefusal && page != line {
                        try sp.open(s, progress: page, twoUp: g.twoUp)
                    }
                    return (sp.left, sp.right)
                }
                DispatchQueue.main.async {
                    guard let self, gen == self.generation, token == self.layoutToken else { return }
                    switch result {
                    case .success(let pages):
                        self.col = nil
                        self.column = []
                        self.spread = sp
                        self.show(pages)
                    case .failure(let err): self.failure = "\(err)"
                    }
                }
            }
        } else if switching, let page = left?.progress {
            // A queued switch to Scroll was cancelled: it will be dropped, and the spread opens its own page again.
            switching = false
            run("reopen \(s.width)x\(s.height) size \(s.size)") { sp in try sp.open(s, progress: page, twoUp: g.twoUp) }
        } else {
            run("resize \(s.width)x\(s.height) size \(s.size)") { sp in try sp.resize(s, twoUp: g.twoUp) }
        }
    }

    private func start(_ s: PageSettings, _ g: PageGeometry, progress: String) {
        loading = true
        failure = nil
        let desk = app.deskURL, font = app.fontPrefix, file = file
        let usable = progress.isEmpty || Position.isSanguine(progress)
        if !usable { unresolved = "The saved position comes from another reader format. It is kept, but Sanguine cannot open it." }
        let from = usable ? progress : ""
        generation += 1
        let gen = generation
        let pal = app.palette, need = g.pageHeight * 2.5
        queue.async { [weak self] in
            var result: Result<(DeskEngine, Spread?, (EnginePage?, EnginePage?), Column?, ([ColumnItem], String)), Error>
            let t = Date()
            defer { debug("engine: open \(s.width)x\(s.height) size \(s.size) scroll=\(g.scroll) in \(Int(Date().timeIntervalSince(t) * 1000)) ms") }
            do {
                let e = try DeskEngine(executable: desk, epub: file, fontPrefix: font)
                if g.scroll {
                    let c = Column(engine: e)
                    try c.open(s, progress: from)
                    let items = Self.fill(c, need: need, scale: g.scale, size: s.size, pal: pal)
                    result = .success((e, nil, (nil, nil), c, items))
                } else {
                    let sp = Spread(engine: e)
                    try sp.open(s, progress: from, twoUp: g.twoUp)
                    result = .success((e, sp, (sp.left, sp.right), nil, ([], "")))
                }
            } catch {
                result = .failure(error)
            }
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                self.loading = false
                switch result {
                case .success(let (e, sp, pages, c, items)):
                    self.engine = e
                    self.spread = sp
                    self.col = c
                    if sp != nil { self.show(pages) }
                    if c != nil { self.showColumn(items.0, top: items.1) }
                    // Headings name return points and search results.
                    self.loadContents()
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
        // The same book stays open: a search or heading lookup that was running starts again.
        search.changed()
        // Lookups the close cancelled run again when a panel asks.
        headingSpines = Set(contentsAt.values.map(\.spine))
        unresolved = nil
        remote = nil
        guard let g = geometry else { return }
        applied = (g.settings(type), g.twoUp, g.scroll)
        start(g.settings(type), g, progress: progress)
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
            // The pages as this operation left them. Later operations change the spread before this reaches main.
            let pages = (sp.left, sp.right)
            let left = pages.0
            DispatchQueue.main.async {
                guard let self, gen == self.generation, self.spread === sp else { return }
                if let failure {
                    // A refusal leaves the engine's page as it was; only a stopped engine is a failure.
                    if let e = failure as? EngineError, e.isRefusal, let done { self.show(pages); done(false); return }
                    self.failure = "\(failure)"
                    done?(false)
                    return
                }
                self.show(pages)
                done?(true)
                if save, moved, let l = left {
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
        app.meter?.input()
        if note != nil { note = nil; return }
        selection = nil; picked = nil
        if col != nil { return scrollScreens(1) }
        edgeMessage = "End of the book"
        run("next", save: true) { try $0.next() }
    }

    func back() {
        app.meter?.input()
        if note != nil { note = nil; return }
        selection = nil; picked = nil
        if col != nil { return scrollScreens(-1) }
        edgeMessage = "Start of the book"
        run("back", save: true) { try $0.back() }
    }

    /// A click on a page: a note opens over the page, an internal link is followed, a highlight shows its menu;
    /// otherwise a click near the outer edges turns. The middle never turns.
    func click(at p: CGPoint, onRight: Bool, fraction: Double) {
        app.meter?.input()
        if selection != nil || picked != nil { selection = nil; picked = nil; return }
        if note != nil { note = nil; return }
        if dismissOverlays() { return }
        guard let sp = spread, let g = geometry else { return }
        let x = Double(p.x * g.scale), y = Double(p.y * g.scale)
        let gen = generation
        queue.async { [weak self] in
            let hit = (try? sp.note(x: x, y: y, onRight: onRight)) ?? NoteHit(text: "", link: false)
            debug("engine: note at \(Int(x)),\(Int(y)) text=\(!hit.text.isEmpty) link=\(hit.link)")
            DispatchQueue.main.async {
                guard let self, gen == self.generation, self.spread === sp else { return }
                if !hit.text.isEmpty {
                    self.note = NoteCard(text: hit.text, link: hit.link, point: p, onRight: onRight)
                } else if hit.link {
                    self.follow(at: p, onRight: onRight)
                } else if let h = self.highlight(at: p, onRight: onRight) {
                    self.picked = h
                } else if fraction < 0.25 {
                    self.back()
                } else if fraction > 0.75 {
                    self.next()
                } else if self.quiet {
                    self.chrome.toggle()
                }
            }
        }
    }

    /// Closes Aa or a sidebar shown over the page. True when something closed.
    private func dismissOverlays() -> Bool {
        if panel != nil { closeAa(keep: true); return true }
        if narrow && sideOverlay { sideOverlay = false; return true }
        return false
    }

    // MARK: Links and contents

    /// The place a jump leaves, read on the engine queue just before the jump runs.
    private final class Origin { var page: EnginePage? }
    /// Jumps admitted and not yet finished.
    private var navigating = 0

    /// A deliberate jump. When it succeeds, the passage it left becomes the one return point, replacing any older
    /// one, and the new place is saved. A refusal keeps the page, the saved place and the old return point. Jumps
    /// queued behind another one return to the place that one reached.
    private func navigate(_ name: String, refused: String, spread op: @escaping (Spread, PageSettings, Bool) throws -> Void,
                          column cop: @escaping (Column, PageSettings) throws -> Void, then: (() -> Void)? = nil) {
        guard let g = geometry, let from = left else { return }
        let s = g.settings(type)
        // In Scroll with nothing pending, the line at the top of the view.
        let line = col != nil && navigating == 0 ? columnPosition()?.progress : nil
        let origin = Origin()
        navigating += 1
        note = nil
        selection = nil
        picked = nil
        sideOverlay = false
        let done: (Bool) -> Void = { [weak self] ok in
            guard let self else { return }
            self.navigating = max(0, self.navigating - 1)
            if ok {
                self.app.meter?.restart()
                let page = origin.page ?? from
                let at = line ?? page.progress
                self.returnPoint = ReturnPoint(progress: at, label: self.heading(spine: page.spine, offset: Position.parse(at)?.offset ?? 0),
                                               pageText: page.text)
                self.hit = nil
                then?()
            } else {
                self.app.showToast(refused)
            }
        }
        if col != nil {
            return columnOp(name, save: true, { c in origin.page = c.start; try cop(c, s) }, done: done)
        }
        run(name, save: true, { sp in origin.page = sp.left; try op(sp, s, g.twoUp); return true }, done: done)
    }

    /// Follows the internal link at a point.
    func follow(at p: CGPoint, onRight: Bool) {
        guard let g = geometry else { return }
        let x = Double(p.x * g.scale), y = Double(p.y * g.scale)
        let page = noteColumnPage
        navigate("follow", refused: "This link leads nowhere in the book", spread: { sp, _, _ in
            try sp.follow(x: x, y: y, onRight: onRight)
        }, column: { c, _ in
            guard let i = c.pages.firstIndex(where: { $0.progress == page }) else { throw EngineError.refused("the page left the column") }
            try c.follow(page: i, x: x, y: y)
        })
    }

    func followNote() {
        guard let n = note else { return }
        follow(at: n.point, onRight: n.onRight)
    }

    /// Opens a search result at its first byte and marks it.
    func open(_ h: SearchHit) {
        navigate("open result \(h.spine):\(h.start)", refused: "This result cannot be found in this copy", spread: { sp, s, twoUp in
            try sp.open(s, progress: h.target, twoUp: twoUp)
        }, column: { c, s in try c.open(s, progress: h.target) }, then: { [weak self] in self?.hit = h })
    }

    /// Opens the passage the reader came from with the current settings, and saves it. Returning sets no new
    /// return point.
    func returnToPassage() {
        guard let p = returnPoint else { return }
        reopen(at: p.progress, save: true) { [weak self] ok in
            guard let self else { return }
            if ok {
                self.app.meter?.restart()
                self.returnPoint = nil
                self.hit = nil
            } else {
                self.app.showToast("The earlier passage cannot be found in this copy")
            }
        }
    }

    func dismissReturn() { returnPoint = nil }

    /// The contents heading a point belongs to, or its section number.
    func heading(spine: Int, offset: Int = Int.max) -> String {
        headingLabel(spine: spine, offset: offset) ?? "Section \(spine + 1)"
    }

    /// The contents heading a point belongs to, or nil when no heading is certain.
    func headingLabel(spine: Int, offset: Int) -> String? {
        let label = contents.flatMap { items in Headings.index(of: (spine, offset), in: items, located: contentsAt).map { items[$0].label } }
        return label.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The heading of the left page, or of the top line in Scroll, for the footer.
    var footerHeading: String? {
        guard let l = left else { return nil }
        return headingLabel(spine: l.spine, offset: Position.parse(l.progress)?.offset ?? 0)
    }

    /// The page counts with the headings found so far.
    var placedPages: PageMap? { pages?.placing(contents ?? [], located: contentsAt) }

    private func heading(of page: EnginePage) -> String {
        heading(spine: page.spine, offset: Position.parse(page.progress)?.offset ?? 0)
    }

    /// Finds where headings with a fragment start inside these sections with the page engine, so chapter names
    /// work without Search. A section is looked up once, when the reader enters it.
    /// Each lookup is its own turn on the page queue, so a turn asked for meanwhile is not held up. The results
    /// land in `contentsAt` once per section, for every label in the reader to share.
    func resolveHeadings<S: Sequence>(spines: S) where S.Element == Int {
        guard let items = contents else { pendingHeadingSpines.formUnion(spines); return }
        // A section without headings is named by the nearest earlier section that has some, so that one is
        // looked up. A heading that names an element starts somewhere unknown until it is found. Headings another
        // lookup already placed are not asked again.
        let deciding = Set(spines.compactMap { Headings.deciding($0, in: items) })
        let open = items.filter { $0.enabled && !$0.fragment.isEmpty && contentsAt[$0.index] == nil }
        let new = deciding.intersection(Set(open.map(\.spine))).subtracting(headingSpines)
        guard !new.isEmpty, let e = engine else { return }
        headingSpines.formUnion(new)
        let todo = open.filter { new.contains($0.spine) }
        let gen = generation, box = HeadingLookup()
        func finish() {
            let at = box.at
            DispatchQueue.main.async { [weak self] in
                guard let self, gen == self.generation else { return }
                self.contentsAt.merge(at) { old, _ in old }
            }
        }
        func step() {
            queue.async {
                guard box.next < todo.count else { finish(); return }
                let it = todo[box.next]
                box.next += 1
                // A refused fragment stays unresolved and its section keeps a neutral label.
                do { box.at[it.index] = try e.locate(spine: it.spine, fragment: it.fragment) } catch let err as EngineError where err.isRefusal {
                } catch { return }
                step()
            }
        }
        step()
    }

    /// Lookup progress, touched only on the page queue.
    private final class HeadingLookup: @unchecked Sendable { var at: [Int: Position.Point] = [:]; var next = 0 }

    func loadContents() {
        guard contents == nil, let e = engine else { return }
        let gen = generation
        queue.async { [weak self] in
            var items: [ContentsItem]?
            var err: String?
            do { items = try e.contents() } catch { err = "\(error)" }
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                self.contents = items
                self.contentsError = err
                var wanted = self.pendingHeadingSpines
                self.pendingHeadingSpines = []
                if let l = self.left { wanted.insert(l.spine) }
                self.resolveHeadings(spines: wanted)
            }
        }
    }

    /// The contents entry the left page belongs to: the last heading at or before its first byte. Inside a file
    /// whose heading starts are unknown, none is marked rather than a wrong one.
    var currentContentsIndex: Int? {
        guard let l = left, let items = contents else { return nil }
        return Headings.index(of: (l.spine, Position.parse(l.progress)?.offset ?? 0), in: items, located: contentsAt)
    }

    /// Opens a contents entry. This is a deliberate move, so it is saved.
    func jump(_ item: ContentsItem) {
        guard item.enabled else { return }
        navigate("jump \(item.spine)", refused: "This heading cannot be opened", spread: { sp, _, _ in
            try sp.jump(spine: item.spine, fragment: item.fragment)
        }, column: { c, _ in try c.jump(spine: item.spine, fragment: item.fragment) })
    }

    /// A checked open at a saved point, as a highlight or the return bar needs. A refusal keeps the page.
    func reopen(at progress: String, save: Bool, then: ((Bool) -> Void)? = nil) {
        guard let g = geometry else { return }
        let s = g.settings(type)
        note = nil
        selection = nil
        picked = nil
        if col != nil { return columnOp("open saved", save: save, { try $0.open(s, progress: progress) }, done: then) }
        run("open saved", save: save) { sp in try sp.open(s, progress: progress, twoUp: g.twoUp); return true } done: { ok in
            then?(ok)
        }
    }

    // MARK: Scroll

    /// Opens the column at a point and fills it around that point.
    private func openColumn(_ s: PageSettings, at progress: String, save: Bool, token: Int) {
        guard let e = engine, let g = geometry else { return }
        let c = col ?? Column(engine: e)
        let gen = generation, pal = app.palette
        queue.async { [weak self] in
            var result: Result<([ColumnItem], String), Error>
            do {
                try c.open(s, progress: progress)
                result = .success(Self.fill(c, need: g.pageHeight * 2.5, scale: g.scale, size: s.size, pal: pal))
            } catch { result = .failure(error) }
            DispatchQueue.main.async {
                guard let self, gen == self.generation, token == self.layoutToken else { return }
                self.switching = false
                switch result {
                case .success(let items):
                    self.spread = nil
                    self.right = nil
                    self.rightImage = nil
                    self.col = c
                    self.showColumn(items.0, top: items.1)
                    if save, let p = self.columnPosition() { self.app.record(self.record.digest, progress: p.progress, percentage: p.percentage) }
                case .failure(let err): self.failure = "\(err)"
                }
            }
        }
    }

    /// Runs an operation that starts the column at a new point, such as a jump, then fills it.
    private func columnOp(_ name: String, save: Bool, _ op: @escaping (Column) throws -> Void, done: ((Bool) -> Void)? = nil) {
        guard let c = col, let g = geometry else { return }
        let gen = generation, pal = app.palette, size = g.settings(type).size
        queue.async { [weak self] in
            var result: Result<([ColumnItem], String), Error>
            do {
                try op(c)
                result = .success(Self.fill(c, need: g.pageHeight * 2.5, scale: g.scale, size: size, pal: pal))
            } catch { result = .failure(error) }
            debug("engine: column \(name) \((try? result.get().0.count).map { "\($0) pages" } ?? "refused")")
            DispatchQueue.main.async {
                guard let self, gen == self.generation, self.col === c else { return }
                switch result {
                case .success(let items):
                    self.showColumn(items.0, top: items.1)
                    if save, let first = items.0.first(where: { $0.id == items.1 })?.page {
                        self.unresolved = nil
                        self.app.record(self.record.digest, progress: first.progress, percentage: first.percentage)
                    }
                    done?(true)
                case .failure(let err):
                    if let e = err as? EngineError, e.isRefusal { done?(false); return }
                    self.failure = "\(err)"
                    done?(false)
                }
            }
        }
    }

    /// Adds pages below the opened page until about `need` points show, and one page above it. Runs on the queue.
    /// Returns the pages and the opened page's ID.
    nonisolated private static func fill(_ c: Column, need: CGFloat, scale: CGFloat, size: Double, pal: Palette) -> ([ColumnItem], String) {
        let opened = c.pages.first?.progress ?? ""
        var items = c.pages.map { Self.item($0, scale: scale, size: size, pal: pal) }
        var height = items.reduce(0) { $0 + $1.height }
        while height < need, c.pages.count < c.limit, (try? c.extendDown()) == true, let p = c.pages.last {
            let it = Self.item(p, scale: scale, size: size, pal: pal)
            items.append(it)
            height += it.height
        }
        if c.pages.count < c.limit, (try? c.extendUp()) == true, let p = c.pages.first {
            items.insert(Self.item(p, scale: scale, size: size, pal: pal), at: 0)
        }
        return (items, opened)
    }

    /// Cuts a page to the rows that hold ink, with half a line of paper above and below, and tints it.
    nonisolated static func item(_ p: EnginePage, scale: CGFloat, size: Double, pal: Palette) -> ColumnItem {
        let pad = Int(size * 0.45)
        var first = -1, last = -1
        p.pixels.withUnsafeBytes { raw in
            let b = raw.bindMemory(to: UInt8.self)
            for y in 0..<p.height {
                let row = b[(y * p.width)..<((y + 1) * p.width)]
                if row.contains(where: { $0 < 200 }) { if first < 0 { first = y }; last = y }
            }
        }
        var top = first < 0 ? 0 : max(0, first - pad)
        var bottom = first < 0 ? min(p.height, pad * 2) : min(p.height, last + 1 + pad)
        // Text is cut at its line boxes, which are one line pitch tall, so a join between pages keeps the pitch of
        // the lines around it. Ink outside the text lines, such as an image, keeps its padding.
        if let firstRow = p.cells.map(\.row).min(), let lastRow = p.cells.map(\.row).max() {
            let lineTop = Int(p.cells.filter { $0.row == firstRow }.map(\.y).min()!.rounded(.down))
            let lineBottom = Int(p.cells.filter { $0.row == lastRow }.map { $0.y + $0.h }.max()!.rounded(.up))
            top = first >= 0 && first < lineTop ? top : max(0, lineTop)
            bottom = last >= lineBottom ? bottom : min(p.height, lineBottom)
        }
        let image = pal.tint(p)?.cropping(to: CGRect(x: 0, y: top, width: p.width, height: bottom - top))
        return ColumnItem(page: p, top: CGFloat(top) / scale, height: CGFloat(bottom - top) / scale, image: image)
    }

    /// Shows a new column with the page `top` at the top of the view.
    private func showColumn(_ items: [ColumnItem], top: String) {
        stopCount()
        column = items
        right = nil
        leftImage = nil
        rightImage = nil
        guard let it = items.first(where: { $0.id == top }) ?? items.first else { return }
        columnTop = (it.id, 0)
        left = it.page
        requestToken += 1
        scrollRequest = ScrollRequest(kind: .anchor(it.id, 0), token: requestToken)
    }

    private func scrollScreens(_ n: Int) {
        if n > 0, col?.atEnd == true, let r = lastReport, r.toBottom < 2 { return app.showToast("End of the book") }
        if n < 0, col?.atStart == true, let r = lastReport, r.toTop < 2 { return app.showToast("Start of the book") }
        requestToken += 1
        scrollRequest = ScrollRequest(kind: .screens(n), token: requestToken)
    }

    /// The column view moved. `user` is true for the reader's own scrolling, which is saved once it settles.
    func columnScrolled(top id: String, offset: CGFloat, toTop: CGFloat, toBottom: CGFloat, viewport: CGFloat, user: Bool) {
        columnTop = (id, offset)
        lastReport = (toTop, toBottom, viewport)
        if let it = column.first(where: { $0.id == id }), left?.progress != it.page.progress { left = it.page }
        if user {
            app.meter?.scrolled()
            note = nil
            saveTask?.cancel()
            saveTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let self, !Task.isCancelled, let p = self.columnPosition() else { return }
                if p.progress != self.app.store?.record(self.record.digest)?.progress {
                    self.unresolved = nil
                    self.app.record(self.record.digest, progress: p.progress, percentage: p.percentage)
                }
            }
        }
        extendIfNeeded()
    }

    /// Adds one page at the end the reader is nearing. One engine step at a time; the window stays bounded.
    private func extendIfNeeded() {
        guard !extending, let c = col, let g = geometry, let r = lastReport else { return }
        let down = r.toBottom < r.viewport * 1.5 && !c.atEnd
        let up = !down && r.toTop < r.viewport * 0.5 && !c.atStart
        guard down || up else { return }
        extending = true
        let gen = generation, pal = app.palette, size = g.settings(type).size
        queue.async { [weak self] in
            let moved = (try? (down ? c.extendDown() : c.extendUp())) ?? false
            let pages = c.pages
            var made: ColumnItem?
            if moved, let p = down ? pages.last : pages.first { made = Self.item(p, scale: g.scale, size: size, pal: pal) }
            DispatchQueue.main.async {
                guard let self, gen == self.generation, self.col === c else { return }
                self.extending = false
                guard let made else { return }
                var items = self.column
                if down { items.append(made) } else { items.insert(made, at: 0) }
                let keep = Set(pages.map(\.progress))
                self.column = items.filter { keep.contains($0.id) }
                // The view keeps the top line in place, then reports again, which adds the next page if needed.
            }
        }
    }

    /// The first whole line at the top of the column view, as a position the engine can open.
    func columnPosition() -> (progress: String, percentage: Double)? {
        guard let (id, offset) = columnTop, let i = column.firstIndex(where: { $0.id == id }), let g = geometry else { return nil }
        let it = column[i]
        let y = Double((it.top + offset) * g.scale)
        if let c = it.page.cells.first(where: { $0.y >= y - 0.5 }), !it.page.chapterHash.isEmpty {
            return (Position.make(spine: it.page.spine, offset: c.start, hash: it.page.chapterHash), it.page.percentage)
        }
        let p = i + 1 < column.count ? column[i + 1].page : it.page
        return (p.progress, p.percentage)
    }

    /// Scroll: which page a note or link click landed on.
    private var noteColumnPage: String?

    /// A click in the column at a point of page `id`, in page points.
    func columnClick(page id: String, at p: CGPoint) {
        app.meter?.input()
        if note != nil { note = nil; return }
        if dismissOverlays() { return }
        guard let c = col, let g = geometry, let i = c.pages.firstIndex(where: { $0.progress == id }) else { return }
        let x = Double(p.x * g.scale), y = Double(p.y * g.scale)
        let gen = generation
        queue.async { [weak self] in
            let hit = (try? c.note(page: i, x: x, y: y)) ?? NoteHit(text: "", link: false)
            DispatchQueue.main.async {
                guard let self, gen == self.generation, self.col === c else { return }
                self.noteColumnPage = id
                if !hit.text.isEmpty {
                    self.note = NoteCard(text: hit.text, link: hit.link, point: p, onRight: false)
                } else if hit.link {
                    self.follow(at: p, onRight: false)
                } else if self.quiet {
                    self.chrome.toggle()
                }
            }
        }
    }

    /// Highlight rectangles of one column page, in its points from the page top, then the opened search result
    /// as "hit". A highlight that crosses a page join is drawn on both pages, each from its own cells.
    func marks(_ page: EnginePage) -> [(CGRect, String)] {
        guard !page.chapterHash.isEmpty else { return [] }
        var out = app.highlights(record.digest).filter { $0.spine == page.spine && $0.startPoint?.hash == page.chapterHash }.flatMap { h -> [(CGRect, String)] in
            guard let a = h.startPoint, let b = h.endPoint else { return [] }
            return rects(lo: a.offset, hi: b.offset, cells: page.cells).map { ($0, h.color) }
        }
        if let h = hit, h.spine == page.spine, h.chapterHash == page.chapterHash {
            out += rects(lo: h.start, hi: h.end, cells: page.cells).map { ($0, "hit") }
        }
        return out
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
        app.meter?.input()
        note = nil
        picked = nil
        let list = cells(onRight: onRight)
        guard let i = cellIndex(at: a, in: list), let j = cellIndex(at: b, in: list) else { return }
        let lo = min(list[i].start, list[j].start), hi = max(list[i].end, list[j].end)
        selection = Selection(onRight: onRight, anchor: i, focus: j, lo: lo, hi: hi)
    }

    /// Rectangles in page points, one per line, covering cells within `lo..<hi`.
    func rects(lo: Int, hi: Int, onRight: Bool) -> [CGRect] { rects(lo: lo, hi: hi, cells: cells(onRight: onRight)) }

    private func rects(lo: Int, hi: Int, cells: [Cell]) -> [CGRect] {
        guard let g = geometry else { return [] }
        var rows: [Int: CGRect] = [:]
        for c in cells where c.start >= lo && c.end <= hi {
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
        let gen = generation
        queue.async { [weak self] in
            guard let q = try? sp.quote(start: sel.lo, end: sel.hi, onRight: sel.onRight) else { return }
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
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
        navigate("open highlight", refused: "This highlight's passage cannot be found in this copy", spread: { sp, s, twoUp in
            try sp.open(s, progress: h.start, twoUp: twoUp)
        }, column: { c, s in try c.open(s, progress: h.start) })
    }

    func retint() {
        let pal = app.palette
        if col != nil, let g = geometry {
            column = column.map { it in
                var n = it
                n.image = pal.tint(it.page)?.cropping(to: CGRect(x: 0, y: it.top * g.scale, width: CGFloat(it.page.width), height: it.height * g.scale))
                return n
            }
            return
        }
        leftImage = left.flatMap { pal.tint($0) }
        rightImage = right.flatMap { pal.tint($0) }
    }

    /// Shows a pair of pages captured on the engine queue.
    private func show(_ pair: (EnginePage?, EnginePage?)) {
        left = pair.0
        right = pair.1
        retint()
        countPages(geometry.map { $0.settings(type) })
    }

    /// Background page counts. `SANGUINE_PAGE_COUNTS=0` turns them off.
    static let countsPages = ProcessInfo.processInfo.environment["SANGUINE_PAGE_COUNTS"] != "0"

    /// Counts in the background once a Flip layout has been on screen for a second. A layout change or close
    /// drops the old count at once and stops its process; a count for an earlier layout is never delivered.
    /// Previews count too, but only the layout on screen when a count ends is shown.
    private func countPages(_ s: PageSettings?) {
        guard Self.countsPages, let s, PageLayout(s) != countedLayout else { return }
        let layout = PageLayout(s)
        countedLayout = layout
        pages = nil
        counter.cancel()
        pendingCount?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.countedLayout == layout else { return }
            let t = Date()
            debug("pages: count \(layout.width)x\(layout.height) size \(layout.size) \(layout.family) \(layout.leading) \(layout.justify)")
            self.counter.start(layout, known: self.contentsAt) { [weak self] map, found in
                guard let self, self.countedLayout == layout else { return }
                debug("pages: \(map.map { "\($0.total) pages" } ?? "no count"), \(found.count) headings in \(Int(Date().timeIntervalSince(t) * 1000)) ms")
                self.pages = map
                // The counter's sweep covers every section, so the page engine need not look these up again.
                self.contentsAt.merge(found) { old, _ in old }
                self.headingSpines.formUnion(found.values.map(\.spine))
            }
        }
        pendingCount = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    private func stopCount() {
        pendingCount?.cancel()
        counter.cancel()
        countedLayout = nil
        pages = nil
    }

    /// Esc: selection, note, Aa (keeping changes), a sidebar over the page, the Quiet header, a followed link,
    /// then the library.
    func escape() {
        if selection != nil || picked != nil { selection = nil; picked = nil }
        else if note != nil { note = nil }
        else if panel != nil { closeAa(keep: true) }
        else if narrow && sideOverlay { sideOverlay = false }
        else if chrome { chrome = false }
        else if returnPoint != nil { returnToPassage() }
        else { app.closeReader() }
    }
}
