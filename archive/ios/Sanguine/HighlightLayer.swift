import SwiftUI
import UIKit

// Highlights and notes on the phone page, from Studio phone.html: press and hold a word to select its sentence,
// drag to adjust, then pick a colour, write a note, copy or cancel. Press and hold a highlight to change it.
// Ranges follow docs/reading-position.md: chapter text bytes `start..<end` in one spine entry, two sanguine:1 points,
// and the engine's exact quote. Marks are painted from the cells of the page on screen, so they follow every reflow.

/// How marks and highlight controls look in the reader's theme.
/// Light paper multiplies the colour into the page, so ink stays ink. Dark paper (Ember, Night) has light text, which
/// multiply would hide under a dark mark, so the colour is laid over the page instead, light enough that the text
/// keeps its contrast.
struct HighlightTheme {
    let paper: Color
    let ink: Color
    let accent: Color
    let dark: Bool

    init(_ look: Appearance) {
        paper = Self.rgb(look.paperRGB)
        ink = Self.rgb(look.inkRGB)
        accent = Self.rgb(look.accentRGB)
        dark = look.isDark
    }

    var blend: GraphicsContext.BlendMode { dark ? .normal : .multiply }
    func markOpacity(open: Bool) -> Double { dark ? (open ? 0.5 : 0.36) : (open ? 0.62 : 0.42) }
    var selectionOpacity: Double { dark ? 0.3 : 0.28 }
    var muted: Color { ink.opacity(0.7) }

    private static func rgb(_ c: Appearance.RGB) -> Color {
        Color(red: Double(c.0) / 255, green: Double(c.1) / 255, blue: Double(c.2) / 255)
    }
}

/// The highlight colours, from Studio's `HL`, in the order the bar shows them.
enum HighlightInk {
    static func color(_ name: String) -> Color {
        switch name {
        case "green": return Color(red: 0x5c / 255, green: 0xbf / 255, blue: 0x73 / 255)
        case "blue": return Color(red: 0x4d / 255, green: 0x9e / 255, blue: 0xeb / 255)
        case "red": return Color(red: 0xe6 / 255, green: 0x54 / 255, blue: 0x5c / 255)
        case "purple": return Color(red: 0xa8 / 255, green: 0x6b / 255, blue: 0xd9 / 255)
        default: return Color(red: 0xf2 / 255, green: 0xc2 / 255, blue: 0x30 / 255)
        }
    }
}

extension Highlight {
    /// The annotation's `note`, kept in the server fields so that every client reads the same text. Empty for none.
    var noteText: String {
        get { if case .string(let s)? = extra?["note"] { return s } else { return "" } }
        set {
            var e = extra ?? [:]
            e["note"] = newValue.isEmpty ? nil : .string(newValue)
            extra = e.isEmpty ? nil : e
        }
    }

    /// The server's limit for a note.
    static let maxNoteBytes = 4096
}

/// Geometry and text of one page, independent of the view. Cells are in page pixels.
enum PageMarks {
    /// Rectangles in points, one per line, covering every cell that overlaps `lo..<hi`.
    /// A range ending at byte 206 leaves out the cell that starts at 206.
    static func rects(lo: Int, hi: Int, cells: [Cell], scale: CGFloat) -> [CGRect] {
        var rows: [Int: CGRect] = [:]
        var order: [Int] = []
        for c in cells where c.start < hi && c.end > lo {
            let r = CGRect(x: c.x / scale, y: c.y / scale, width: c.w / scale, height: c.h / scale)
            if let old = rows[c.row] { rows[c.row] = old.union(r) } else { rows[c.row] = r; order.append(c.row) }
        }
        return order.sorted().map { rows[$0]! }
    }

    /// The cell under a point in page pixels, or the nearest one on the nearest line.
    static func cellIndex(at p: CGPoint, in cells: [Cell]) -> Int? {
        var best: (i: Int, dy: Double, dx: Double)?
        for (i, c) in cells.enumerated() {
            let dy = p.y < c.y ? c.y - p.y : (p.y > c.y + c.h ? p.y - c.y - c.h : 0)
            let dx = p.x < c.x ? c.x - p.x : (p.x > c.x + c.w ? p.x - c.x - c.w : 0)
            if best == nil || dy < best!.dy || (dy == best!.dy && dx < best!.dx) { best = (i, dy, dx) }
        }
        return best?.i
    }

    /// Highlights of this chapter text: the same spine entry and the same fingerprint.
    static func onPage(_ all: [Highlight], page: EnginePage) -> [Highlight] {
        guard !page.chapterHash.isEmpty else { return [] }
        return all.filter { $0.spine == page.spine && $0.startPoint?.hash == page.chapterHash && $0.endPoint != nil }
    }

    /// The highlight that holds a cell, the shortest first when highlights overlap.
    static func highlight(holding c: Cell, in marks: [Highlight]) -> Highlight? {
        marks.filter { h in
            guard let a = h.startPoint?.offset, let b = h.endPoint?.offset else { return false }
            return c.start < b && c.end > a
        }.min { ($0.endPoint!.offset - $0.startPoint!.offset) < ($1.endPoint!.offset - $1.startPoint!.offset) }
    }
}

/// The chapter text bytes a page shows, read with the engine's `quote`, so selections snap to words and sentences.
/// The engine's chapter text joins paragraphs with no separator, so paragraph starts come from the page reply's
/// `text`, which has one paragraph per line.
struct PageText: Equatable {
    /// Byte offset in the chapter text of `bytes[0]`.
    let base: Int
    let bytes: [UInt8]
    /// Chapter offsets where a paragraph of this page starts, ascending.
    var starts: [Int] = []

    /// Reads `cells.first.start ..< cells.last.end` in pieces of at most 4096 bytes, each starting at a cell,
    /// and finds where each line of `paragraphs` begins in those bytes.
    static func read(cells: [Cell], paragraphs: String = "", quote: (Int, Int) async throws -> String) async throws -> PageText? {
        let sorted = cells.sorted { $0.start < $1.start }
        guard let first = sorted.first, let end = sorted.map(\.end).max() else { return nil }
        var bytes: [UInt8] = []
        var from = first.start
        var cut: [Int] = sorted.map(\.start).filter { $0 > from }
        cut.append(end)
        var last = from
        for point in cut {
            if point - from > Highlight.maxQuoteBytes, last > from {
                bytes += Array(try await quote(from, last).utf8)
                from = last
            }
            last = point
        }
        guard end - from <= Highlight.maxQuoteBytes else { return nil }
        bytes += Array(try await quote(from, end).utf8)
        guard bytes.count == end - first.start else { return nil }
        var text = PageText(base: first.start, bytes: bytes)
        text.starts = text.find(paragraphs)
        return text
    }

    /// The chapter offset of each paragraph line, matched in order. A line that cannot be matched is skipped.
    private func find(_ paragraphs: String) -> [Int] {
        var out: [Int] = []
        var from = 0
        for line in paragraphs.split(separator: "\n", omittingEmptySubsequences: true) {
            let needle = Array(line.trimmingCharacters(in: .whitespaces).utf8.prefix(24))
            guard !needle.isEmpty, needle.count <= bytes.count else { continue }
            var i = from
            while i + needle.count <= bytes.count {
                if bytes[i] == needle[0], Array(bytes[i..<(i + needle.count)]) == needle {
                    out.append(base + i)
                    from = i + needle.count
                    break
                }
                i += 1
            }
        }
        return out
    }

    func text(_ lo: Int, _ hi: Int) -> String {
        let a = max(lo - base, 0), b = min(hi - base, bytes.count)
        guard a < b else { return "" }
        return String(decoding: bytes[a..<b], as: UTF8.self)
    }

    /// Whether a cell reads as part of a word: letters, digits, marks and inner apostrophes.
    func isWord(_ c: Cell) -> Bool {
        let t = text(c.start, c.end)
        return !t.isEmpty && t.unicodeScalars.allSatisfy {
            $0.properties.isAlphabetic || $0.properties.numericType != nil || $0.properties.generalCategory == .nonspacingMark
                || $0.properties.generalCategory == .spacingMark || $0 == "'" || $0 == "\u{2019}" || $0 == "-"
        }
    }

    /// The paragraph around a byte: bounded by paragraph starts or the page edges.
    func paragraph(at offset: Int) -> Range<Int> {
        let a = starts.last { $0 <= offset } ?? base
        let b = starts.first { $0 > offset } ?? (base + bytes.count)
        return a..<b
    }

    /// The sentences of the paragraph around a byte, as chapter byte ranges without trailing spaces.
    func sentences(at offset: Int) -> [Range<Int>] {
        let para = paragraph(at: offset)
        let s = text(para.lowerBound, para.upperBound)
        var out: [Range<Int>] = []
        s.enumerateSubstrings(in: s.startIndex..<s.endIndex, options: [.bySentences, .localized]) { sub, r, _, _ in
            guard let sub else { return }
            let trimmed = sub.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let lead = sub.range(of: trimmed) else { return }
            let lo = s.utf8.distance(from: s.startIndex, to: r.lowerBound) + sub.utf8.distance(from: sub.startIndex, to: lead.lowerBound)
            out.append((para.lowerBound + lo)..<(para.lowerBound + lo + trimmed.utf8.count))
        }
        return out
    }
}

/// A selection on the page: chapter bytes `lo..<hi` of the page's chapter text, on cell boundaries.
struct PageSelection: Equatable {
    let spine: Int
    let hash: String
    var lo: Int
    var hi: Int
}

enum SelectionRules {
    /// Snaps a byte range outwards and inwards to the cells it touches, so both ends lie on cluster boundaries.
    static func snap(_ r: Range<Int>, cells: [Cell]) -> Range<Int>? {
        let inside = cells.filter { $0.start >= r.lowerBound && $0.end <= r.upperBound }
        guard let lo = inside.map(\.start).min(), let hi = inside.map(\.end).max(), lo < hi else { return nil }
        return lo..<hi
    }

    /// The sentence that holds a cell, clipped to the page. Without page text, the word, or the cell alone.
    static func sentence(at i: Int, cells: [Cell], text: PageText?) -> Range<Int> {
        let c = cells[i]
        if let text, let s = text.sentences(at: c.start).first(where: { $0.contains(c.start) }), let r = snap(s, cells: cells) {
            return r
        }
        return word(at: i, cells: cells, text: text)
    }

    /// The word that holds a cell: neighbouring word cells on the same line. A space or a stop selects itself.
    static func word(at i: Int, cells: [Cell], text: PageText?) -> Range<Int> {
        let c = cells[i]
        guard let text, text.isWord(c) else { return c.start..<c.end }
        let row = cells.enumerated().filter { $0.element.row == c.row }.sorted { $0.element.start < $1.element.start }
        guard let k = row.firstIndex(where: { $0.offset == i }) else { return c.start..<c.end }
        var a = k, b = k
        while a > 0, row[a - 1].element.end == row[a].element.start, text.isWord(row[a - 1].element) { a -= 1 }
        while b + 1 < row.count, row[b].element.end == row[b + 1].element.start, text.isWord(row[b + 1].element) { b += 1 }
        return row[a].element.start..<row[b].element.end
    }

    /// From the word under the press to the word under the finger, in reading order.
    static func span(from a: Int, to b: Int, cells: [Cell], text: PageText?) -> Range<Int> {
        let x = word(at: a, cells: cells, text: text), y = word(at: b, cells: cells, text: text)
        return min(x.lowerBound, y.lowerBound)..<max(x.upperBound, y.upperBound)
    }

    /// The selection with the next sentence on the page added. Nil when the page has no further sentence.
    static func extend(_ r: Range<Int>, cells: [Cell], text: PageText?) -> Range<Int>? {
        guard let text else { return nil }
        let later = cells.filter { $0.start >= r.upperBound }.sorted { $0.start < $1.start }
        for c in later where text.isWord(c) {
            if let s = text.sentences(at: c.start).first(where: { $0.contains(c.start) }), let n = snap(s, cells: cells),
               n.upperBound > r.upperBound {
                return r.lowerBound..<n.upperBound
            }
        }
        return nil
    }
}

/// Draws highlights over the engine's page and handles press and hold, the highlight bar and notes.
/// Lies over the page image at the same frame, top-left origin. Taps pass through to the page unless a selection
/// or a highlight is open; then a tap anywhere on the page closes it.
struct HighlightLayer: View {
    let reader: ReaderModel
    let store: HighlightStore
    /// Page pixels per point.
    let pixelScale: CGFloat
    let onSave: (Highlight) -> Void
    let onDelete: (String) -> Void
    /// Bumped by the app when sync changed the store, since the store is not observable.
    var refresh: Int = 0
    /// The appearance on screen, including an Aa preview.
    var look: Appearance = .standard

    private var theme: HighlightTheme { HighlightTheme(look) }

    @AppStorage("highlightColor") private var firstColor = "yellow"
    @State private var selection: PageSelection?
    /// The highlight whose bar is open, by ID.
    @State private var editing: String?
    @State private var noteFor: Highlight?
    @State private var text: PageText?
    @State private var textKey = ""
    @State private var toast: Toast?
    /// Bumped after this layer writes the store.
    @State private var version = 0
    /// The press that started the current drag: its cell and whether the finger has moved off it.
    @State private var press: (cell: Int, moved: Bool)?

    struct Toast: Equatable {
        let id = UUID()
        let text: String
        let undo: Bool
        static func == (a: Toast, b: Toast) -> Bool { a.id == b.id }
    }
    @State private var undoAction: (() -> Void)?

    private var page: EnginePage? { reader.page }
    private var cells: [Cell] { page?.cells ?? [] }
    private var marks: [Highlight] {
        _ = version
        _ = refresh
        guard let page else { return [] }
        return PageMarks.onPage(store.sorted(reader.digest), page: page)
    }
    private var open: Highlight? { editing.flatMap { id in marks.first { $0.id == id } } }
    private var active: Bool { selection != nil || open != nil }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    let t = theme
                    for h in marks {
                        guard let a = h.startPoint?.offset, let b = h.endPoint?.offset else { continue }
                        let fill = HighlightInk.color(h.color).opacity(t.markOpacity(open: editing == h.id))
                        ctx.blendMode = t.blend
                        for r in PageMarks.rects(lo: a, hi: b, cells: cells, scale: pixelScale) { ctx.fill(Path(r), with: .color(fill)) }
                        ctx.blendMode = .normal
                        if editing == h.id {
                            for r in PageMarks.rects(lo: a, hi: b, cells: cells, scale: pixelScale) {
                                ctx.stroke(Path(r), with: .color(t.accent), lineWidth: 1)
                            }
                        }
                    }
                    if let s = selection {
                        ctx.blendMode = t.blend
                        for r in PageMarks.rects(lo: s.lo, hi: s.hi, cells: cells, scale: pixelScale) {
                            ctx.fill(Path(r), with: .color(t.accent.opacity(t.selectionOpacity)))
                        }
                        ctx.blendMode = .normal
                        for r in PageMarks.rects(lo: s.lo, hi: s.hi, cells: cells, scale: pixelScale) {
                            ctx.stroke(Path(r), with: .color(t.accent), lineWidth: 1)
                        }
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)

                if active {
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture { dismiss() }
                        .accessibilityHidden(true)
                }

                PressCatcher { phase, point in handlePress(phase, CGPoint(x: point.x * pixelScale, y: point.y * pixelScale)) }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)

                if active && noteFor == nil, let r = barAnchor {
                    bar
                        .padding(.horizontal, 8)
                        .frame(width: geo.size.width)
                        .alignmentGuide(.top) { d in
                            // Above the passage when there is room, else below it, always inside the page.
                            let top = r.minY - d.height - 10 >= 0 ? r.minY - d.height - 10 : r.maxY + 10
                            return -min(max(top, 0), max(geo.size.height - d.height, 0))
                        }
                }

                if let toast {
                    toastView(toast)
                        .frame(width: geo.size.width, height: geo.size.height, alignment: .bottom)
                        .padding(.bottom, 12)
                }
            }
        }
        .sheet(item: Binding(get: { noteFor.map { NoteTarget(highlight: $0) } }, set: { if $0 == nil { noteFor = nil } })) { t in
            HighlightNoteEditor(highlight: t.highlight, look: look) { saved in
                noteFor = nil
                guard let saved else { return }
                write(saved)
                show(saved.noteText.isEmpty ? "Note removed." : "Note saved.")
            }
        }
        .onChange(of: active) { _, on in reader.selecting = on }
        .onChange(of: page?.progress) { _, _ in pageChanged() }
        .onChange(of: cells) { _, _ in pageChanged() }
        .onDisappear { reader.selecting = false }
    }

    // MARK: Press and hold

    private func handlePress(_ phase: PressCatcher.Phase, _ p: CGPoint) {
        guard let page, !page.chapterHash.isEmpty, noteFor == nil, let i = PageMarks.cellIndex(at: p, in: cells) else {
            if phase != .began { press = nil }
            return
        }
        switch phase {
        case .began:
            if let h = PageMarks.highlight(holding: cells[i], in: marks) {
                selection = nil
                editing = h.id
                press = nil
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                UIAccessibility.post(notification: .announcement, argument: "Highlight selected. Choose a colour, a note, copy or delete.")
                return
            }
            editing = nil
            press = (i, false)
            let r = SelectionRules.sentence(at: i, cells: cells, text: text)
            selection = PageSelection(spine: page.spine, hash: page.chapterHash, lo: r.lowerBound, hi: r.upperBound)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            UIAccessibility.post(notification: .announcement, argument: "Sentence selected. Choose a colour to highlight.")
            loadText()
        case .moved:
            guard var p0 = press, var s = selection else { return }
            if i != p0.cell || p0.moved {
                p0.moved = true
                press = p0
                let r = SelectionRules.span(from: p0.cell, to: i, cells: cells, text: text)
                s.lo = r.lowerBound
                s.hi = r.upperBound
                selection = s
            }
        case .ended:
            press = nil
        }
    }

    /// Reads the page's text once per page and layout, for words and sentences. A sentence chosen before it arrives
    /// is redone with it, unless the finger already moved.
    private func loadText() {
        guard let page, let first = cells.first, let last = cells.last else { return }
        let key = "\(page.progress)|\(cells.count)|\(first.start)|\(last.end)|\(first.x)|\(last.y)"
        guard key != textKey else { return }
        textKey = key
        let snapshot = cells
        Task { @MainActor in
            let read = try? await PageText.read(cells: snapshot, paragraphs: page.text, quote: { try await reader.quote(start: $0, end: $1) })
            guard key == textKey else { return }
            text = read
            if let read, let p0 = press, !p0.moved, let s = selection, p0.cell < cells.count, cells == snapshot {
                let r = SelectionRules.sentence(at: p0.cell, cells: cells, text: read)
                selection = PageSelection(spine: s.spine, hash: s.hash, lo: r.lowerBound, hi: r.upperBound)
            }
        }
    }

    /// A turn or a reflow: keep the selection's bytes when the new page shows them, otherwise close it.
    private func pageChanged() {
        text = nil
        textKey = ""
        if let s = selection {
            if page?.spine != s.spine || page?.chapterHash != s.hash
                || PageMarks.rects(lo: s.lo, hi: s.hi, cells: cells, scale: pixelScale).isEmpty {
                selection = nil
            } else {
                loadText()
            }
        }
        if editing != nil && open == nil { editing = nil }
        if !active { press = nil }
    }

    private func dismiss() {
        selection = nil
        editing = nil
        press = nil
    }

    // MARK: The bar

    private var barAnchor: CGRect? {
        let rects: [CGRect]
        if let s = selection { rects = PageMarks.rects(lo: s.lo, hi: s.hi, cells: cells, scale: pixelScale) }
        else if let h = open, let a = h.startPoint?.offset, let b = h.endPoint?.offset {
            rects = PageMarks.rects(lo: a, hi: b, cells: cells, scale: pixelScale)
        } else { return nil }
        guard let first = rects.first else { return nil }
        return rects.dropFirst().reduce(first) { $0.union($1) }
    }

    private var bar: some View {
        let current = open?.color
        let colours = HStack(spacing: 2) {
            ForEach(Highlight.colors, id: \.self) { c in
                Button { colour(c) } label: {
                    Circle().fill(HighlightInk.color(c)).frame(width: 26, height: 26)
                        .overlay(Circle().stroke(theme.paper, lineWidth: 2))
                        .overlay(Circle().stroke(theme.paper, lineWidth: 3).padding(-5).opacity(current == c ? 1 : 0))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(open == nil ? "Highlight \(c)" : "Change to \(c)")
                .accessibilityAddTraits(current == c ? .isSelected : [])
                .accessibilityIdentifier("hl-\(c)")
            }
        }
        let actions = HStack(spacing: 2) {
            if open == nil {
                barButton("+ Sentence", id: "hl-extend", enabled: extendable) { extend() }
            }
            barIcon("note.text", "Note", id: "hl-note") { startNote() }
            barIcon("doc.on.doc", "Copy", id: "hl-copy") { copy() }
            if open != nil { barIcon("trash", "Delete highlight", id: "hl-delete") { delete() } }
            barIcon("xmark", "Cancel", id: "hl-cancel") { dismiss() }
        }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 2) { colours; separator; actions }
            VStack(alignment: .leading, spacing: 0) { colours; actions }
        }
        .padding(4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.ink)
        .foregroundStyle(theme.paper)
        .shadow(color: .black.opacity(0.3), radius: 12, y: 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(open == nil ? "Selection" : "Highlight")
        .accessibilityIdentifier("highlight-bar")
    }

    private var separator: some View { Rectangle().fill(theme.paper.opacity(0.4)).frame(width: 1, height: 28).padding(.horizontal, 2) }

    private func barButton(_ title: String, id: String, enabled: Bool = true, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Text(title).font(.system(size: 13, weight: .semibold)).padding(.horizontal, 8).frame(minWidth: 44, minHeight: 44)
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        .accessibilityIdentifier(id)
    }

    private func barIcon(_ symbol: String, _ label: String, id: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).frame(width: 44, height: 44) }
            .accessibilityLabel(label)
            .accessibilityIdentifier(id)
    }

    private var extendable: Bool {
        guard let s = selection else { return false }
        return SelectionRules.extend(s.lo..<s.hi, cells: cells, text: text) != nil
    }

    private func extend() {
        guard var s = selection, let r = SelectionRules.extend(s.lo..<s.hi, cells: cells, text: text) else { return }
        s.hi = r.upperBound
        selection = s
    }

    // MARK: Actions

    private func colour(_ c: String) {
        if var h = open {
            h.color = c
            h.updated = Date()
            write(h)
            editing = nil
            UIAccessibility.post(notification: .announcement, argument: "Colour changed to \(c)")
            return
        }
        firstColor = c
        create(color: c) { h in
            show("Highlighted.") { remove(h.id) }
        }
    }

    private func startNote() {
        if let h = open {
            editing = nil
            noteFor = h
            return
        }
        create(color: Highlight.colors.contains(firstColor) ? firstColor : "yellow") { h in noteFor = h }
    }

    private func copy() {
        let range: (Int, Int)?
        if let s = selection { range = (s.lo, s.hi) } else if let h = open, let a = h.startPoint?.offset, let b = h.endPoint?.offset { range = (a, b) } else { range = nil }
        guard let range else { return }
        if let h = open { UIPasteboard.general.string = h.quote; show("Copied."); dismiss(); return }
        Task { @MainActor in
            guard let q = try? await reader.quote(start: range.0, end: range.1) else { show("This passage could not be copied."); return }
            UIPasteboard.general.string = q
            show("Copied.")
        }
        dismiss()
    }

    private func delete() {
        guard let h = open else { return }
        remove(h.id)
        editing = nil
        show("Highlight deleted.") { write(h) }
    }

    /// Saves the selection with the engine's exact quote. Refuses ranges the shared contract does not allow.
    private func create(color: String, then: @escaping (Highlight) -> Void) {
        guard let s = selection else { return }
        selection = nil
        Task { @MainActor in
            let quote: String
            do { quote = try await reader.quote(start: s.lo, end: s.hi) } catch {
                show(s.hi - s.lo > Highlight.maxQuoteBytes ? "Highlights hold at most 4096 bytes of text." : "This passage could not be highlighted.")
                return
            }
            let now = Date()
            let h = Highlight(id: UUID().uuidString.lowercased(),
                              start: Position.make(spine: s.spine, offset: s.lo, hash: s.hash),
                              end: Position.make(spine: s.spine, offset: s.hi, hash: s.hash),
                              quote: quote, spine: s.spine, color: color, created: now, updated: now, extra: nil)
            guard h.isValid else { show("This passage could not be highlighted."); return }
            write(h)
            then(h)
        }
    }

    private func write(_ h: Highlight) {
        do { try store.put(reader.digest, h) } catch { show("The highlight could not be saved."); return }
        version += 1
        onSave(h)
    }

    private func remove(_ id: String) {
        do { try store.remove(reader.digest, id) } catch { show("The highlight could not be deleted."); return }
        version += 1
        onDelete(id)
    }

    // MARK: Toast

    private func show(_ message: String, undo: (() -> Void)? = nil) {
        let t = Toast(text: message, undo: undo != nil)
        toast = t
        undoAction = undo
        UIAccessibility.post(notification: .announcement, argument: message)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(undo == nil ? 2.5 : 5))
            if toast == t { toast = nil; undoAction = nil }
        }
    }

    private func toastView(_ t: Toast) -> some View {
        HStack(spacing: 14) {
            Text(t.text).font(.subheadline.weight(.semibold))
            if t.undo {
                Button("Undo") { undoAction?(); undoAction = nil; toast = nil }
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(theme.paper)
                    .underline()
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("hl-undo")
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 44)
        .background(theme.ink)
        .foregroundStyle(theme.paper)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("hl-toast")
    }
}

private struct NoteTarget: Identifiable {
    let highlight: Highlight
    var id: String { highlight.id }
}

/// Studio's note dialog: the quote, a note field, Cancel and Save. An empty note removes it.
struct HighlightNoteEditor: View {
    let highlight: Highlight
    let look: Appearance
    /// The highlight with its new note, or nil after Cancel.
    let done: (Highlight?) -> Void
    @State private var draft: String
    @FocusState private var focused: Bool

    init(highlight: Highlight, look: Appearance = .standard, done: @escaping (Highlight?) -> Void) {
        self.highlight = highlight
        self.look = look
        self.done = done
        _draft = State(initialValue: highlight.noteText)
    }

    private var cleaned: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var tooLong: Bool { cleaned.utf8.count > Highlight.maxNoteBytes }

    var body: some View {
        let t = HighlightTheme(look)
        return VStack(alignment: .leading, spacing: 12) {
            Text("Note").font(Ink.serif(20)).foregroundStyle(t.accent).accessibilityAddTraits(.isHeader)
            Text("“\(String(highlight.quote.prefix(140)))\(highlight.quote.count > 140 ? "…" : "")”")
                .font(.custom("Georgia", size: 15, relativeTo: .body))
                .foregroundStyle(t.ink)
                .lineLimit(4)
            ZStack(alignment: .topLeading) {
                TextEditor(text: $draft)
                    .font(.custom("Georgia", size: 16, relativeTo: .body))
                    .scrollContentBackground(.hidden)
                    .foregroundStyle(t.ink)
                    .tint(t.accent)
                    .focused($focused)
                    .accessibilityLabel("Note text")
                    .accessibilityIdentifier("hl-note-text")
                if draft.isEmpty {
                    Text("Write a note. Leave it empty to remove it.")
                        .font(.custom("Georgia", size: 16, relativeTo: .body))
                        .foregroundStyle(t.muted)
                        .padding(.horizontal, 5).padding(.vertical, 8)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .padding(6)
            .frame(minHeight: 110)
            .overlay(Rectangle().stroke(t.ink, lineWidth: Ink.hair))
            if tooLong {
                Text("Notes hold at most 4096 bytes. Shorten it to save.").font(.footnote).foregroundStyle(t.accent)
            }
            HStack(spacing: 8) {
                Button("Cancel") { done(nil) }
                    .font(Ink.mono(13, .semibold)).frame(maxWidth: .infinity, minHeight: 44)
                    .foregroundStyle(t.ink).overlay(Rectangle().stroke(t.ink, lineWidth: Ink.hair))
                    .accessibilityIdentifier("hl-note-cancel")
                Button("Save") {
                    var h = highlight
                    h.noteText = cleaned
                    h.updated = Date()
                    done(h)
                }
                .font(.headline).frame(maxWidth: .infinity, minHeight: 52)
                .foregroundStyle(t.paper).background(t.accent)
                .disabled(tooLong)
                .accessibilityIdentifier("hl-note-save")
            }
        }
        .padding(16)
        .background(t.paper)
        .presentationDetents([.medium, .large])
        .presentationBackground(t.paper)
        .preferredColorScheme(t.dark ? .dark : .light)
        .onAppear { focused = true }
    }
}

/// Watches for press and hold without taking touches: its view never hit-tests, and the recognizer sits on the
/// window and only reads touches that start inside this view. Once it recognises, the page's own tap and swipe
/// for the same touch fail, so a press never turns or opens the controls.
struct PressCatcher: UIViewRepresentable {
    enum Phase { case began, moved, ended }
    let handle: (Phase, CGPoint) -> Void

    func makeUIView(context: Context) -> CatcherView {
        let v = CatcherView()
        v.handle = handle
        return v
    }

    func updateUIView(_ v: CatcherView, context: Context) { v.handle = handle }

    static func dismantleUIView(_ v: CatcherView, coordinator: ()) { v.detach() }

    final class CatcherView: UIView, UIGestureRecognizerDelegate {
        var handle: ((Phase, CGPoint) -> Void)?
        private lazy var recognizer: UILongPressGestureRecognizer = {
            let r = UILongPressGestureRecognizer(target: self, action: #selector(pressed(_:)))
            r.minimumPressDuration = 0.5
            r.allowableMovement = 12
            r.delegate = self
            return r
        }()

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            window?.addGestureRecognizer(recognizer)
        }

        func detach() { recognizer.view?.removeGestureRecognizer(recognizer) }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard window != nil, !isHidden, alpha > 0 else { return false }
            // A sheet or alert over the page owns its touches.
            if let top = touch.view, top.window === window, isPresentedOver(top) { return false }
            return bounds.contains(touch.location(in: self))
        }

        private func isPresentedOver(_ v: UIView) -> Bool {
            var r: UIResponder? = v
            while let n = r {
                if let vc = n as? UIViewController, vc.presentingViewController != nil { return true }
                r = n.next
            }
            return false
        }

        @objc private func pressed(_ g: UILongPressGestureRecognizer) {
            let p = g.location(in: self)
            switch g.state {
            case .began: handle?(.began, p)
            case .changed: handle?(.moved, p)
            case .ended, .cancelled, .failed: handle?(.ended, p)
            default: break
            }
        }
    }
}
