import AppKit
import SwiftUI
import SanguineCore

/// A sheet the journal or the library opens. Each case carries what the sheet edits.
enum JournalSheet: Identifiable, Equatable {
    /// Finish a book, or edit one read's status, dates and review.
    case read(digest: String, n: Int, finishing: Bool)
    /// A new thought (id nil) or an existing one. The reader passes its chapter label, spine and position.
    case thought(digest: String, id: String?, chapter: String, spine: Int?, position: String?)
    case highlight(digest: String, id: String)
    case export(selected: [String])
    case newCollection(bookID: Int?)

    var id: String {
        switch self {
        case .read(let d, let n, let f): return "read-\(d)-\(n)-\(f)"
        case .thought(let d, let id, _, _, _): return "thought-\(d)-\(id ?? "new")"
        case .highlight(let d, let id): return "hl-\(d)-\(id)"
        case .export: return "export"
        case .newCollection(let b): return "coll-\(b ?? 0)"
        }
    }
}

/// One line in a book's journal: a chapter thought or a highlight, in reading order.
enum JournalEntry: Identifiable {
    case thought(ChapterThought)
    case highlight(Highlight, location: String, note: String, isPrivate: Bool)

    var id: String {
        switch self {
        case .thought(let t): return "t-" + t.id
        case .highlight(let h, _, _, _): return "h-" + h.id
        }
    }

    /// Spine, then place in the chapter. A thought sits at its chapter's end.
    var order: (Int, Int, String) {
        switch self {
        case .thought(let t): return (t.spine ?? Int.max, Int.max, t.date)
        case .highlight(let h, _, _, _): return (h.spine, h.startPoint?.offset ?? 0, Day.today(h.created))
        }
    }
}

extension AppModel {
    /// Where a passage is, in words people can use: a verified chapter, else the neutral section.
    func location(_ j: BookJournal, spine: Int, offset: Int? = nil) -> String {
        j.chapter(spine: spine, offset: offset) ?? "Section \(spine + 1)"
    }

    func highlightNote(_ h: Highlight) -> String {
        if case .string(let s)? = h.extra?["note"] { return EPUBMetadata.clean(s, limit: 4000) }
        return ""
    }

    /// One author for every view and export: the copy's own, else the library server's.
    func author(_ rec: BookRecord) -> String {
        rec.author.isEmpty ? (server(for: rec)?.authors ?? "") : rec.author
    }

    /// Changes reads after fixing each highlight to the read it belongs to now, so it never moves to another read.
    @discardableResult
    func editReads(_ digest: String, _ f: (inout BookJournal) -> Void) -> Bool {
        let hs = highlights(digest).map { (id: $0.id, day: Day.today($0.created)) }
        return editJournal(digest) { j in j.freezeHighlights(hs); f(&j) }
    }

    /// Thoughts and highlights of one read, in reading order. A nil read gives the highlights no read contains.
    func entries(_ digest: String, read n: Int?) -> [JournalEntry] {
        let j = journal(digest)
        var out: [JournalEntry] = n == nil ? [] : j.thoughts.filter { $0.read == n }.map { .thought($0) }
        for h in highlights(digest) where j.read(highlight: h.id, day: Day.today(h.created)) == n {
            out.append(.highlight(h, location: location(j, spine: h.spine, offset: h.startPoint?.offset), note: highlightNote(h), isPrivate: j.privateHighlights.contains(h.id)))
        }
        return out.sorted { $0.order < $1.order }
    }

    /// Books the journal lists: every local book. Books without a read wait under Not started.
    /// Most recent first, to the second as stored, then by title, so the order survives a relaunch.
    var journalBooks: [BookRecord] {
        func when(_ b: BookRecord) -> Int { Int((b.opened ?? b.added).timeIntervalSince1970) }
        return books.sorted { when($0) != when($1) ? when($0) > when($1) : $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    /// The export input for the selected books only, in the given order.
    func exportBooks(_ digests: [String]) -> [ExportBook] {
        digests.compactMap { d in
            guard let rec = books.first(where: { $0.digest == d }) else { return nil }
            let j = journal(d)
            let thoughts = j.thoughts.sorted { ($0.spine ?? Int.max, $0.date) < ($1.spine ?? Int.max, $1.date) }
            let hs = highlights(d).map { h -> ExportHighlight in
                let day = Day.today(h.created)
                return ExportHighlight(read: j.read(highlight: h.id, day: day), location: location(j, spine: h.spine, offset: h.startPoint?.offset), date: day, quote: h.quote,
                                       note: highlightNote(h), isPrivate: j.privateHighlights.contains(h.id))
            }
            return ExportBook(title: rec.title, author: author(rec), reads: j.reads, thoughts: thoughts, highlights: hs)
        }
    }

    /// Saves a thought. Empty text removes an existing one.
    func saveThought(_ digest: String, id: String?, chapter: String, spine: Int?, position: String?, text: String, isPrivate: Bool) {
        let body = JournalExport.clean(text), label = EPUBMetadata.clean(chapter, limit: 160)
        editJournal(digest) { j in
            if let id, let i = j.thoughts.firstIndex(where: { $0.id == id }) {
                if body.isEmpty { j.thoughts.remove(at: i); return }
                j.thoughts[i].text = body
                j.thoughts[i].chapter = label.isEmpty ? j.thoughts[i].chapter : label
                j.thoughts[i].isPrivate = isPrivate
            } else if !body.isEmpty {
                j.ensureRead(today: Self.today)
                j.thoughts.append(ChapterThought(read: j.reads.last!.n, chapter: label.isEmpty ? "No chapter" : label, spine: spine,
                                                 position: position, date: Self.today, text: body, isPrivate: isPrivate))
            }
        }
        showToast(body.isEmpty && id != nil ? "Empty thought removed." : "Saved. Only you can see it.")
    }

    /// Keeps a chapter label for each spine entry that holds exactly one contents heading. A file with several
    /// chapters gets no label, so exports say "Section N" instead of guessing which chapter a passage is in.
    func rememberChapters(_ digest: String, _ items: [ContentsItem]) {
        let labels = Self.verifiedChapters(items)
        guard journal(digest).chapters != labels else { return }
        editJournal(digest) { $0.chapters = labels }
    }

    /// Spine entry to label, only where one enabled heading names the whole file.
    static func verifiedChapters(_ items: [ContentsItem]) -> [String: String] {
        let bySpine = Dictionary(grouping: items.filter { $0.enabled && !$0.label.isEmpty }, by: \.spine)
        return Dictionary(uniqueKeysWithValues: bySpine.compactMap { spine, list in list.count == 1 ? (String(spine), list[0].label) : nil })
    }

    /// Keeps headings the reader located, per spine entry, when every heading of that entry has an exact place.
    /// The reader supplies them after its own contents lookup, so the journal adds no scan at launch.
    func rememberHeadings(_ digest: String, _ items: [ContentsItem], located: [Int: Position.Point]) {
        var out: [String: [ChapterHeading]] = [:]
        for (spine, list) in Dictionary(grouping: items.filter { $0.enabled && !$0.label.isEmpty }, by: \.spine) {
            let points = list.compactMap { it in located[it.index].map { (p: Position.Point) in (p, it.label) } }
            guard points.count == list.count, points.allSatisfy({ $0.0.spine == spine }) else { continue }
            out[String(spine)] = points.sorted { $0.0.offset < $1.0.offset }.map { ChapterHeading(offset: $0.0.offset, label: $0.1) }
        }
        guard !out.isEmpty, journal(digest).headings != out else { return }
        editJournal(digest) { $0.headings = out }
    }

    /// Opens the thought sheet for a chapter the reader is in. Opening it moves no page and saves no position.
    func composeThought(_ digest: String, chapter: String, spine: Int?, position: String?) {
        journalSheet = .thought(digest: digest, id: nil, chapter: chapter, spine: spine, position: position)
    }

    /// Writes the export bytes exactly as previewed.
    func writeExport(_ file: JournalFile, to url: URL) -> Bool {
        do { try file.data.write(to: url, options: [.atomic]); return true } catch {
            notice = Notice(title: "Export not saved", message: "\(error)")
            return false
        }
    }
}

// MARK: Shared controls

/// One filled action per screen. The rest are outlines or links.
struct SolidButton: View {
    let title: String
    var icon: String?
    var enabled = true
    let action: () -> Void
    @Environment(\.palette) var pal

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon { Image(systemName: icon) }
                Text(title)
            }
            .font(Fonts.ui(14, bold: true)).padding(.horizontal, 18).frame(minHeight: 40)
            .foregroundStyle(pal.paper).background(pal.accent, in: RoundedRectangle(cornerRadius: pal.radius))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1 : 0.4)
    }
}

struct OutlineButton: View {
    let title: String
    var icon: String?
    var enabled = true
    let action: () -> Void
    @Environment(\.palette) var pal

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon { Image(systemName: icon) }
                Text(title)
            }
            .font(Fonts.ui(14, bold: true)).padding(.horizontal, 16).frame(minHeight: 40)
            .overlay(RoundedRectangle(cornerRadius: pal.radius).stroke(pal.ink, lineWidth: 2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1 : 0.4)
    }
}

struct LinkButton: View {
    let title: String
    let action: () -> Void
    var body: some View {
        Button(title, action: action).buttonStyle(.plain).font(Fonts.ui(13, bold: true)).underline()
    }
}

/// A row of choices with the chosen one filled.
struct Segments<T: Hashable>: View {
    let options: [(T, String)]
    @Binding var value: T
    @Environment(\.palette) var pal

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.offset) { i, o in
                Button { value = o.0 } label: {
                    Text(o.1).font(Fonts.ui(13, bold: true)).frame(maxWidth: .infinity, minHeight: 34)
                        .foregroundStyle(value == o.0 ? pal.paper : pal.ink)
                        .background(value == o.0 ? pal.ink : .clear)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(value == o.0 ? .isSelected : [])
                if i < options.count - 1 { Rectangle().fill(pal.ink).frame(width: 1) }
            }
        }
        .frame(height: 36)
        .overlay(Rectangle().stroke(pal.ink, lineWidth: 2))
    }
}

struct CheckRow: View {
    let title: String
    @Binding var on: Bool
    var enabled = true
    @Environment(\.palette) var pal

    var body: some View {
        Button { on.toggle() } label: {
            HStack(spacing: 10) {
                Image(systemName: on ? "checkmark.square.fill" : "square").font(.system(size: 16))
                Text(title).font(Fonts.ui(13))
                Spacer(minLength: 0)
            }
            .frame(minHeight: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1 : 0.4)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A caps label over a bold rule, as Ink's section heads.
struct SectionHead<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: () -> Trailing
    @Environment(\.palette) var pal

    var body: some View {
        HStack {
            Text(title).font(Fonts.mono(11, bold: true)).tracking(1).textCase(.uppercase)
            Spacer()
            trailing().fixedSize()
        }
        .frame(minHeight: 36)
        .overlay(alignment: .bottom) { Rectangle().fill(pal.ink).frame(height: pal.rule) }
        .padding(.top, 22)
    }
}

extension SectionHead where Trailing == EmptyView {
    init(title: String) { self.init(title: title) { EmptyView() } }
}

struct LockTag: View {
    @Environment(\.palette) var pal
    var body: some View {
        HStack(spacing: 3) { Image(systemName: "lock.fill").font(.system(size: 9)); Text("Private") }
            .font(Fonts.mono(11)).foregroundStyle(pal.muted)
    }
}

/// A plain multi-line field with an ink border.
struct InkEditor: View {
    @Binding var text: String
    var placeholder = ""
    var height: CGFloat = 110
    @Environment(\.palette) var pal

    var body: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty { Text(placeholder).font(Fonts.serif(15)).foregroundStyle(pal.muted).padding(.horizontal, 11).padding(.vertical, 9) }
            TextEditor(text: $text).font(Fonts.serif(15)).scrollContentBackground(.hidden).padding(6)
        }
        .frame(height: height)
        .overlay(Rectangle().stroke(pal.ink, lineWidth: 2))
    }
}

struct InkField: View {
    @Binding var text: String
    var placeholder = ""
    @Environment(\.palette) var pal

    var body: some View {
        TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(pal.muted))
            .textFieldStyle(.plain).font(Fonts.ui(14)).padding(.horizontal, 10).frame(height: 34)
            .overlay(Rectangle().stroke(pal.ink, lineWidth: 2))
    }
}

// MARK: Journal page

/// The private journal beside the library: books by reading status, and the chosen book's writing.
/// Wide enough, the list and the book sit side by side. Narrower, they show one at a time, as in Studio:
/// choosing a book opens it with Back, and Back returns to the list with the same book selected and focused.
struct JournalView: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.palette) var pal
    /// The list's width, the rule, and the narrowest book page that keeps its actions on whole words.
    static let splitWidth: CGFloat = 320 + 1 + 440
    @State private var split = true
    @State private var showingBook = false
    @FocusState private var focus: Focus?
    private enum Focus: Hashable { case book(String), exportAll, back }

    var body: some View {
        let _ = app.journalVersion
        let books = app.journalBooks
        let selected = books.first { $0.digest == app.journalBook } ?? books.first
        let book = !split && showingBook && selected != nil
        // One HStack for every layout, so a pane that stays on screen keeps its identity, scroll position and focus.
        HStack(spacing: 0) {
            if !book {
                listPane(books, selected: selected?.digest)
                    .frame(width: split ? 320 : nil).frame(maxWidth: split ? nil : .infinity, alignment: .leading)
            }
            if split { Rectangle().fill(pal.ink).frame(width: 1) }
            if split || book {
                VStack(alignment: .leading, spacing: 0) {
                    if book { backBar }
                    bookPane(selected)
                }
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width >= Self.splitWidth } action: { wide in resize(wide: wide, selected: selected?.digest) }
        .onChange(of: app.journalBook) { _, d in if !split, d != nil { open() } }
    }

    private func listPane(_ books: [BookRecord], selected: String?) -> some View {
        ScrollViewReader { proxy in
            ScrollView { list(books, selected: selected).padding(.horizontal, 24).padding(.bottom, 24) }
                .onAppear { if let selected { proxy.scrollTo(selected) } }
        }
    }

    private func bookPane(_ selected: BookRecord?) -> some View {
        ScrollView {
            if let selected { JournalBookView(record: selected).padding(.horizontal, 40).padding(.bottom, 48).frame(maxWidth: 760, alignment: .leading) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var backBar: some View {
        Button { back() } label: {
            HStack(spacing: 8) { Image(systemName: "chevron.left"); Text("Journal") }
                .font(Fonts.mono(12, bold: true)).textCase(.uppercase).tracking(1)
                .padding(.horizontal, 40).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .overlay(alignment: .bottom) { Rectangle().fill(pal.press).frame(height: 1) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focus, equals: .back)
        .keyboardShortcut("[", modifiers: .command)
        .accessibilityLabel("Back to the journal list")
    }

    private func open() {
        showingBook = true
        focus = .back
    }

    private func back() {
        showingBook = false
        if let d = app.journalBook ?? app.journalBooks.first?.digest { focus = .book(d) }
    }

    /// Keeps the selection and keyboard focus across the threshold: focus in the list keeps the list;
    /// Back, which only the narrow layout has, hands focus to the selected row.
    private func resize(wide: Bool, selected: String?) {
        guard wide != split else { return }
        var target = focus
        if wide {
            if focus == .back, let selected { target = .book(selected) }
        } else {
            let inList: Bool = { switch focus { case .book, .exportAll: return true; default: return false } }()
            showingBook = app.journalBook != nil && !inList
        }
        split = wide
        // The system ring keeps the row's old frame when the row resizes; focusing again after layout redraws it.
        focus = nil
        DispatchQueue.main.async { focus = target }
    }

    private func list(_ books: [BookRecord], selected: String?) -> some View {
        let reading = books.filter { app.journal($0.digest).current?.status.isOpen == true }
        let done = books.filter { app.journal($0.digest).current.map { !$0.status.isOpen } ?? false }
        let notStarted = books.filter { app.journal($0.digest).reads.isEmpty }
        return VStack(alignment: .leading, spacing: 0) {
            Text("Private. Only you can see it.").font(Fonts.ui(14)).foregroundStyle(pal.muted).padding(.top, 18)
            if books.isEmpty {
                Text("Open a book to start its journal.").font(Fonts.ui(13)).foregroundStyle(pal.muted).padding(.top, 16)
            }
            group("Reading", reading, selected)
            group("Finished and stopped", done, selected)
            group("Not started", notStarted, selected)
            if !books.isEmpty {
                HStack(spacing: 18) {
                    LinkButton(title: "Export journal") { app.journalSheet = .export(selected: books.map(\.digest)) }
                        .focused($focus, equals: .exportAll)
                }
                .padding(.top, 24)
            }
        }
    }

    @ViewBuilder private func group(_ title: String, _ books: [BookRecord], _ selected: String?) -> some View {
        if !books.isEmpty {
            SectionHead(title: title)
            ForEach(books) { b in row(b, on: b.digest == selected) }
        }
    }

    private func row(_ b: BookRecord, on: Bool) -> some View {
        let j = app.journal(b.digest)
        let r = j.current
        let meta: String = {
            let by = app.author(b)
            guard let r else { return by }
            if r.status.isOpen { return [by.isEmpty ? nil : by, j.reads.count > 1 ? "read \(r.n)" : nil].compactMap { $0 }.joined(separator: " · ") }
            return "\(r.status.label) \(Day.display(r.ended))" + (r.rating > 0 ? " · \(r.rating) of 5" : "")
        }()
        let snippet: String? = r?.status.isOpen == true ? latest(b.digest, j) : nil
        return Button { app.journalBook = b.digest; if !split { open() } } label: {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(b.title).font(Fonts.serif(17, bold: true)).lineLimit(2).multilineTextAlignment(.leading)
                    Text(meta).font(Fonts.mono(11)).foregroundStyle(pal.muted).lineLimit(1)
                    if let snippet, !snippet.isEmpty { Text(snippet).font(Fonts.serif(14).italic()).lineLimit(2).multilineTextAlignment(.leading) }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").foregroundStyle(pal.muted)
            }
            .padding(.vertical, 12).padding(.leading, on ? 12 : 0)
            .background(on ? pal.soft8 : .clear)
            .overlay(alignment: .leading) { if on { Rectangle().fill(pal.ink).frame(width: 4) } }
            .overlay(alignment: .bottom) { Rectangle().fill(pal.press).frame(height: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focus, equals: .book(b.digest))
        .id(b.digest)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// The last thing the reader wrote in the current read, so the book is easy to recognize.
    private func latest(_ digest: String, _ j: BookJournal) -> String? {
        guard let n = j.current?.n else { return nil }
        let t = j.thoughts.filter { $0.read == n }.max { $0.date < $1.date }
        return t?.text
    }
}

/// One book's journal. Writing comes first; finishing and reviewing never push.
struct JournalBookView: View {
    let record: BookRecord
    @EnvironmentObject var app: AppModel
    @Environment(\.palette) var pal
    @State private var composing = false
    @State private var chapter = ""
    @State private var text = ""
    @State private var isPrivate = false

    var body: some View {
        let j = app.journal(record.digest)
        let r = j.current
        VStack(alignment: .leading, spacing: 0) {
            Text(record.title).font(Fonts.serif(34, bold: true)).tracking(-0.8).foregroundStyle(pal.accent).padding(.top, 28)
            let by = app.author(record)
            if !by.isEmpty { Text(by).font(Fonts.ui(16)).foregroundStyle(pal.muted).padding(.top, 4) }
            Text(statusLine(j)).font(Fonts.mono(12)).foregroundStyle(pal.muted).padding(.top, 6)
            writing(j, n: r?.n, past: false)
            if let r { review(r) }
            actions(j)
            let earlier = j.reads.dropLast().reversed()
            if !earlier.isEmpty {
                SectionHead(title: "Earlier reads")
                ForEach(Array(earlier), id: \.n) { p in
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 0) {
                            if p.hasReview { review(p) } else {
                                HStack { Text("No review.").font(Fonts.ui(13)).foregroundStyle(pal.muted); LinkButton(title: "Add one") { app.journalSheet = .read(digest: record.digest, n: p.n, finishing: false) } }.padding(.top, 10)
                            }
                            writing(j, n: p.n, past: true)
                        }
                        .padding(.leading, 14)
                    } label: {
                        HStack {
                            Text("Read \(p.n)").font(Fonts.serif(16, bold: true))
                            Text("\(Day.display(p.started)) to \(Day.display(p.ended))" + (p.rating > 0 ? " · \(p.rating) of 5" : "")).font(Fonts.mono(11)).foregroundStyle(pal.muted)
                        }
                        .frame(minHeight: 40)
                    }
                    .tint(pal.ink)
                    .overlay(alignment: .bottom) { Rectangle().fill(pal.press).frame(height: 1) }
                }
            }
            let other = app.entries(record.digest, read: nil)
            if !other.isEmpty {
                SectionHead(title: "Other highlights")
                Text("Made on days no read covers, so they are not placed in a read. Change a read's dates to include them.")
                    .font(Fonts.ui(12)).foregroundStyle(pal.muted).fixedSize(horizontal: false, vertical: true).padding(.top, 8)
                ForEach(other) { entryRow($0) }
            }
        }
        .onChange(of: record.digest) { _, _ in composing = false; text = ""; chapter = ""; isPrivate = false }
    }

    private func statusLine(_ j: BookJournal) -> String {
        guard let r = j.current else { return "Not started" }
        let when = r.status.isOpen ? "since \(Day.display(r.started))" : "\(Day.display(r.started)) to \(Day.display(r.ended))"
        return [r.status.label, j.reads.count > 1 ? "read \(r.n)" : nil, when].compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder private func writing(_ j: BookJournal, n: Int?, past: Bool) -> some View {
        let list = n.map { app.entries(record.digest, read: $0) } ?? []
        SectionHead(title: past ? "Notes from this read" : "What you wrote") {
            if !past && !composing {
                Button { startComposing(j) } label: { Label("Thought", systemImage: "plus").font(Fonts.ui(13, bold: true)) }.buttonStyle(.plain)
            }
        }
        if !past && composing { composer }
        if list.isEmpty && !(composing && !past) {
            Text(past ? "No notes." : "Nothing yet. Add a thought about a chapter, or highlight a passage while you read.")
                .font(Fonts.ui(13)).foregroundStyle(pal.muted).padding(.top, 12)
        }
        ForEach(list) { entryRow($0) }
    }

    private func startComposing(_ j: BookJournal) {
        chapter = j.thoughts.last?.chapter ?? ""
        text = ""; isPrivate = false; composing = true
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            InkField(text: $chapter, placeholder: "Chapter, as you call it")
            InkEditor(text: $text, placeholder: "What stayed with you?")
            HStack {
                CheckRow(title: "Private · left out of exports", on: $isPrivate).fixedSize()
                Spacer()
                LinkButton(title: "Cancel") { composing = false }
                SolidButton(title: "Save", enabled: !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                    app.saveThought(record.digest, id: nil, chapter: chapter, spine: nil, position: nil, text: text, isPrivate: isPrivate)
                    composing = false
                }
            }
        }
        .padding(.top, 12)
    }

    private func entryRow(_ e: JournalEntry) -> some View {
        Button {
            switch e {
            case .thought(let t): app.journalSheet = .thought(digest: record.digest, id: t.id, chapter: t.chapter, spine: t.spine, position: t.position)
            case .highlight(let h, _, _, _): app.journalSheet = .highlight(digest: record.digest, id: h.id)
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                switch e {
                case .thought(let t):
                    meta(t.chapter, Day.display(t.date), t.isPrivate)
                    Text(t.text).font(Fonts.serif(16)).fixedSize(horizontal: false, vertical: true)
                case .highlight(let h, let loc, let note, let priv):
                    meta(loc, Day.display(Day.today(h.created)), priv)
                    Text(h.quote).font(Fonts.serif(16)).fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 12).overlay(alignment: .leading) { Rectangle().fill(InkTheme.highlight(h.color)).frame(width: 3) }
                    if !note.isEmpty { Text(note).font(Fonts.ui(14)) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 14)
            .overlay(alignment: .bottom) { Rectangle().fill(pal.press).frame(height: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func meta(_ place: String, _ date: String, _ priv: Bool) -> some View {
        HStack(spacing: 6) {
            Text("\(place) · \(date)").font(Fonts.mono(11)).foregroundStyle(pal.muted)
            if priv { LockTag() }
        }
    }

    @ViewBuilder private func review(_ r: JournalRead) -> some View {
        if r.hasReview {
            SectionHead(title: "Your review") { LinkButton(title: "Edit") { app.journalSheet = .read(digest: record.digest, n: r.n, finishing: false) } }
            VStack(alignment: .leading, spacing: 8) {
                if r.rating > 0 {
                    HStack(spacing: 6) {
                        Text(String(repeating: "■", count: r.rating) + String(repeating: "□", count: 5 - r.rating)).font(Fonts.mono(15, bold: true))
                        Text("\(r.rating) of 5").font(Fonts.mono(11)).foregroundStyle(pal.muted)
                    }
                    .accessibilityElement(children: .ignore).accessibilityLabel("\(r.rating) of 5")
                }
                if !r.review.isEmpty {
                    Text(r.review).font(Fonts.serif(16)).fixedSize(horizontal: false, vertical: true)
                    if r.reviewPrivate { LockTag() }
                }
                if !r.liked.isEmpty { labeled("Liked", r.liked) }
                if !r.disliked.isEmpty { labeled("Disliked", r.disliked) }
            }
            .padding(.top, 12)
        }
    }

    private func labeled(_ k: String, _ v: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(k).font(Fonts.mono(11, bold: true)).textCase(.uppercase).foregroundStyle(pal.muted).frame(width: 70, alignment: .leading)
            Text(v).font(Fonts.ui(14))
        }
    }

    /// Finishing, rating and exporting wait below the writing, as outlines and links.
    private func actions(_ j: BookJournal) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 18) { actionItems(j) }
            VStack(alignment: .leading, spacing: 14) { actionItems(j) }
        }
        .padding(.top, 24)
    }

    @ViewBuilder private func actionItems(_ j: BookJournal) -> some View {
        let r = j.current
        Group {
            if let r, r.status.isOpen {
                OutlineButton(title: "Finish this book", icon: "flag") { app.journalSheet = .read(digest: record.digest, n: r.n, finishing: true) }
            } else if let r, !r.hasReview {
                OutlineButton(title: "Add a rating or review") { app.journalSheet = .read(digest: record.digest, n: r.n, finishing: false) }
            }
            if let r, !r.status.isOpen { LinkButton(title: "Read it again") { app.editReads(record.digest) { $0.readAgain(today: AppModel.today) } } }
            if let r, r.status.isOpen || r.hasReview { LinkButton(title: "Edit status and dates") { app.journalSheet = .read(digest: record.digest, n: r.n, finishing: false) } }
            LinkButton(title: "Export this book") { app.journalSheet = .export(selected: [record.digest]) }
        }
        .fixedSize()
    }
}
