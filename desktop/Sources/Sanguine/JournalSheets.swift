import AppKit
import SwiftUI
import SanguineCore

/// Hosts every journal and collection sheet, so the library and the reader open them the same way.
struct JournalSheetView: View {
    let sheet: JournalSheet
    @EnvironmentObject var app: AppModel
    @Environment(\.palette) var pal

    var body: some View {
        Group {
            switch sheet {
            case .read(let d, let n, let f): ReadSheet(digest: d, n: n, finishing: f)
            case .thought(let d, let id, let c, let s, let p): ThoughtSheet(digest: d, id: id, chapter: c, spine: s, position: p)
            case .highlight(let d, let id): HighlightSheet(digest: d, id: id)
            case .export(let sel): ExportSheet(selected: sel)
            case .newCollection(let b): NewCollectionSheet(bookID: b)
            }
        }
        .background(pal.paper)
        .foregroundStyle(pal.ink)
    }
}

/// A sheet frame: title over a hairline, body, and one bold-ruled footer for the primary action.
struct SheetFrame<Body: View, Foot: View>: View {
    let title: String
    var width: CGFloat = 480
    @ViewBuilder var content: () -> Body
    @ViewBuilder var foot: () -> Foot
    @EnvironmentObject var app: AppModel
    @Environment(\.palette) var pal

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(Fonts.serif(20, bold: true)).lineLimit(1)
                Spacer()
                Button { app.journalSheet = nil } label: { Image(systemName: "xmark").font(.system(size: 14, weight: .bold)).frame(width: 36, height: 36) }
                    .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel("Close")
            }
            .padding(.leading, 20).padding(.trailing, 8).frame(height: 56)
            .overlay(alignment: .bottom) { Rectangle().fill(pal.ink).frame(height: 1) }
            ScrollView { VStack(alignment: .leading, spacing: 0) { content() }.padding(.horizontal, 20).padding(.bottom, 18).frame(maxWidth: .infinity, alignment: .leading) }
            HStack(spacing: 10) { foot() }
                .padding(.horizontal, 16).frame(height: 62)
                .overlay(alignment: .top) { Rectangle().fill(pal.ink).frame(height: pal.rule) }
        }
        .frame(width: width)
    }
}

private struct FieldLabel: View {
    let text: String
    var body: some View { Text(text).font(Fonts.mono(11, bold: true)).tracking(1).textCase(.uppercase).padding(.top, 16).padding(.bottom, 8) }
}

// MARK: Finish and edit a read

struct ReadSheet: View {
    let digest: String
    let n: Int
    let finishing: Bool
    @EnvironmentObject var app: AppModel
    @Environment(\.palette) var pal
    @State private var draft = JournalRead(n: 1, started: "")
    @State private var more = false
    @State private var loaded = false

    var body: some View {
        let title = app.books.first { $0.digest == digest }?.title ?? "Book"
        let j = app.journal(digest)
        SheetFrame(title: finishing ? "Finish \(title)" : "\(title) · read \(n)", width: 500) {
            if finishing, let before = j.reads.dropLast().last {
                Text("Read \(before.n) (\(before.ended.prefix(4))\(before.rating > 0 ? ", \(before.rating) of 5" : "")) stays as it is.")
                    .font(Fonts.ui(12)).foregroundStyle(pal.muted).padding(.top, 12)
            }
            if finishing, let place = whereYouAre { Text(place).font(Fonts.ui(13)).padding(.top, 14) }
            FieldLabel(text: "Status")
            Segments(options: statuses, value: $draft.status)
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    FieldLabel(text: "Started")
                    DatePicker("", selection: dayBinding(\.started), displayedComponents: .date).labelsHidden().datePickerStyle(.field)
                        .padding(4).overlay(Rectangle().stroke(pal.ink, lineWidth: 2))
                }
                if let end = draft.status.endLabel {
                    VStack(alignment: .leading, spacing: 0) {
                        FieldLabel(text: end)
                        DatePicker("", selection: dayBinding(\.ended), displayedComponents: .date).labelsHidden().datePickerStyle(.field)
                            .padding(4).overlay(Rectangle().stroke(pal.ink, lineWidth: 2))
                    }
                }
            }
            if draft.datesInvalid {
                Text("The end date is before the start date.").font(Fonts.ui(13, bold: true)).padding(.top, 8).accessibilityAddTraits(.isStaticText)
            }
            if more {
                Rectangle().fill(pal.press).frame(height: 1).padding(.top, 18)
                FieldLabel(text: "Rating")
                Segments(options: [(0, "None")] + (1...5).map { ($0, "\($0)") }, value: $draft.rating)
                FieldLabel(text: "Review")
                InkEditor(text: $draft.review, placeholder: "A few lines for future you.", height: 120)
                CheckRow(title: "Private review · left out of exports", on: $draft.reviewPrivate).padding(.top, 6)
                Text("The rating, liked and disliked are separate from the review. Exports include them unless you turn them off in Choose what to include.")
                    .font(Fonts.ui(12)).foregroundStyle(pal.muted).fixedSize(horizontal: false, vertical: true)
                FieldLabel(text: "Liked")
                InkField(text: $draft.liked)
                FieldLabel(text: "Disliked")
                InkField(text: $draft.disliked)
            } else {
                HStack(spacing: 4) {
                    Button { more = true } label: { Label("Add a rating or review", systemImage: "plus").font(Fonts.ui(13, bold: true)).underline() }.buttonStyle(.plain)
                    Text("· optional").font(Fonts.ui(12)).foregroundStyle(pal.muted)
                }
                .padding(.top, 18)
            }
        } foot: {
            Spacer()
            SolidButton(title: saveTitle, enabled: !draft.datesInvalid) { save() }.keyboardShortcut(.defaultAction)
        }
        .onAppear(perform: load)
    }

    /// "You are at …" from this Mac's saved position: a verified chapter, else the section, and the percentage.
    private var whereYouAre: String? {
        guard let rec = app.books.first(where: { $0.digest == digest }), let p = rec.progress.flatMap(Position.parse) else { return nil }
        let place = app.location(app.journal(digest), spine: p.spine, offset: p.offset)
        let pct = rec.percentage.map { " (\(Int(($0 * 100).rounded()))%)" } ?? ""
        return "You are at \(place)\(pct). Not done? Choose Stopped or Paused."
    }

    private var statuses: [(ReadStatus, String)] {
        let s: [ReadStatus] = finishing ? [.finished, .stopped, .paused] : [.finished, .stopped, .paused, .reading]
        return s.map { ($0, $0.label) }
    }

    private var saveTitle: String { finishing ? "Mark as \(draft.status.rawValue)" : "Save" }

    private func load() {
        guard !loaded else { return }
        loaded = true
        let j = app.journal(digest)
        draft = j.reads.first { $0.n == n } ?? JournalRead(n: n, started: AppModel.today)
        if finishing {
            draft.status = .finished
            if draft.ended.isEmpty { draft.ended = AppModel.today }
        }
        more = !finishing || draft.hasReview
    }

    private func dayBinding(_ key: WritableKeyPath<JournalRead, String>) -> Binding<Date> {
        Binding(get: { Day.date(draft[keyPath: key].isEmpty ? AppModel.today : draft[keyPath: key]) ?? Date() },
                set: { draft[keyPath: key] = Day.today($0) })
    }

    private func save() {
        guard !draft.datesInvalid else { return }
        var d = draft
        if d.status == .reading { d.ended = "" } else if d.ended.isEmpty { d.ended = AppModel.today }
        d.review = JournalExport.clean(d.review)
        d.liked = d.liked.trimmingCharacters(in: .whitespacesAndNewlines)
        d.disliked = d.disliked.trimmingCharacters(in: .whitespacesAndNewlines)
        let ok = app.editReads(digest) { j in
            if let i = j.reads.firstIndex(where: { $0.n == d.n }) { j.reads[i] = d } else { j.reads.append(d) }
        }
        guard ok else { return }
        app.journalSheet = nil
        app.journalBook = digest
        app.showToast(finishing && !d.hasReview ? "Marked \(d.status.rawValue). Add a rating or review any time." : "Saved. Only you can see it.")
    }
}

// MARK: Thought

struct ThoughtSheet: View {
    let digest: String
    let id: String?
    let chapter: String
    let spine: Int?
    let position: String?
    @EnvironmentObject var app: AppModel
    @Environment(\.palette) var pal
    @State private var label = ""
    @State private var text = ""
    @State private var isPrivate = false
    @State private var loaded = false

    var body: some View {
        SheetFrame(title: id == nil ? "Thought" : "Your thought") {
            FieldLabel(text: "Chapter")
            if spine != nil {
                // From the reader: the chapter belongs to the saved place, so it is not edited here.
                Text(label).font(Fonts.serif(16)).padding(.vertical, 6)
            } else {
                InkField(text: $label, placeholder: "Chapter, as you call it")
            }
            FieldLabel(text: "Thought")
            InkEditor(text: $text, placeholder: id == nil ? "What stayed with you?" : "Empty removes it", height: 160)
            CheckRow(title: "Private · left out of exports", on: $isPrivate).padding(.top, 6)
            Text("Thoughts and reviews stay on this Mac. Highlights sync with your library.").font(Fonts.ui(12)).foregroundStyle(pal.muted).padding(.top, 8)
        } foot: {
            LinkButton(title: "Cancel") { app.journalSheet = nil }
            Spacer()
            SolidButton(title: "Save", enabled: id != nil || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                app.saveThought(digest, id: id, chapter: label, spine: spine, position: position, text: text, isPrivate: isPrivate)
                app.journalSheet = nil
            }
            .keyboardShortcut(.defaultAction)
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            label = chapter
            if let id, let t = app.journal(digest).thoughts.first(where: { $0.id == id }) { text = t.text; isPrivate = t.isPrivate }
        }
    }
}

// MARK: Highlight privacy

/// A highlight's note belongs to the highlight and syncs as before. Private only changes exports.
struct HighlightSheet: View {
    let digest: String
    let id: String
    @EnvironmentObject var app: AppModel
    @Environment(\.palette) var pal
    @State private var isPrivate = false

    var body: some View {
        let j = app.journal(digest)
        let h = app.highlights(digest).first { $0.id == id }
        SheetFrame(title: "Your highlight") {
            if let h {
                Text("\(app.location(j, spine: h.spine, offset: h.startPoint?.offset)) · \(Day.display(Day.today(h.created)))").font(Fonts.mono(11)).foregroundStyle(pal.muted).padding(.top, 14)
                Text(h.quote).font(Fonts.serif(16)).fixedSize(horizontal: false, vertical: true).padding(.leading, 12).padding(.top, 10)
                    .overlay(alignment: .leading) { Rectangle().fill(InkTheme.highlight(h.color)).frame(width: 3).padding(.top, 10) }
                let note = app.highlightNote(h)
                if !note.isEmpty { FieldLabel(text: "Note"); Text(note).font(Fonts.ui(14)) }
                CheckRow(title: "Private · left out of exports", on: $isPrivate).padding(.top, 16)
                Text("Private changes only what you export. Highlights sync with your library; thoughts and reviews stay on this Mac.")
                    .font(Fonts.ui(12)).foregroundStyle(pal.muted).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
            } else {
                Text("This highlight was removed.").font(Fonts.ui(13)).padding(.top, 14)
            }
        } foot: {
            Spacer()
            SolidButton(title: "Save", enabled: h != nil) {
                app.editJournal(digest) { j in if isPrivate { j.privateHighlights.insert(id) } else { j.privateHighlights.remove(id) } }
                app.journalSheet = nil
                app.showToast("Saved.")
            }
            .keyboardShortcut(.defaultAction)
        }
        .onAppear { isPrivate = j.privateHighlights.contains(id) }
    }
}

// MARK: Export

struct ExportSheet: View {
    let selected: [String]
    @EnvironmentObject var app: AppModel
    @Environment(\.palette) var pal
    @State private var chosen: Set<String> = []
    @State private var format = ExportFormat.markdown
    @State private var fields = ExportFields()
    @State private var includePrivate = false
    @State private var showFields = false
    @State private var loaded = false

    var body: some View {
        let order = app.journalBooks
        let ids = order.map(\.digest).filter { chosen.contains($0) }
        let file = ids.isEmpty ? nil : JournalExport.make(app.exportBooks(ids), format: format, fields: fields, includePrivate: includePrivate, today: AppModel.today)
        let leftOut = ids.isEmpty ? 0 : JournalExport.make(app.exportBooks(ids), format: format, fields: fields, includePrivate: false, today: AppModel.today).omitted
        SheetFrame(title: "Export", width: 980) {
            HStack(alignment: .top, spacing: 32) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        FieldLabel(text: "Books")
                        Spacer()
                        LinkButton(title: "All") { chosen = Set(order.map(\.digest)) }
                        LinkButton(title: "None") { chosen = [] }
                    }
                    ForEach(order) { b in
                        CheckRow(title: b.title, on: Binding(get: { chosen.contains(b.digest) }, set: { if $0 { chosen.insert(b.digest) } else { chosen.remove(b.digest) } }))
                    }
                    FieldLabel(text: "Format")
                    Segments(options: [(.markdown, "Markdown"), (.text, "Plain text")], value: $format)
                    if leftOut > 0 {
                        HStack {
                            Text(includePrivate ? "Private entries included." : "\(leftOut) private entr\(leftOut == 1 ? "y" : "ies") left out.").font(Fonts.ui(13, bold: true))
                            Spacer()
                            LinkButton(title: includePrivate ? "Leave out" : "Include") { includePrivate.toggle() }
                        }
                        .padding(.top, 16)
                    }
                    Button { showFields.toggle() } label: { Text(showFields ? "Done choosing" : "Choose what to include").font(Fonts.ui(13, bold: true)).underline() }
                        .buttonStyle(.plain).padding(.top, 16)
                    if showFields {
                        ForEach(ExportFields.all, id: \.1) { key, title in
                            CheckRow(title: title, on: Binding(get: { fields[keyPath: key] }, set: { fields[keyPath: key] = $0 }),
                                     enabled: key != \ExportFields.notes || fields.highlights)
                        }
                        .padding(.top, 4)
                    }
                    Text("Exports are files on this Mac. Nothing is posted anywhere.").font(Fonts.ui(12)).foregroundStyle(pal.muted).padding(.top, 18)
                }
                .frame(width: 290)
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        FieldLabel(text: "Preview")
                        Spacer()
                        if let file { Text("\(file.text.split(separator: "\n", omittingEmptySubsequences: false).count - 1) lines · \(file.data.count) B").font(Fonts.mono(11)).foregroundStyle(pal.muted) }
                    }
                    Text(file?.name ?? "No file").font(Fonts.mono(12, bold: true)).lineLimit(1).padding(.horizontal, 10).frame(height: 30)
                        .frame(maxWidth: .infinity, alignment: .leading).overlay(Rectangle().stroke(pal.ink, lineWidth: 2))
                    ScrollView {
                        Text(file?.text ?? "Choose at least one book.").font(Fonts.mono(12)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .topLeading).padding(12)
                    }
                    .frame(height: 440)
                    .overlay(Rectangle().stroke(pal.ink, lineWidth: 2))
                    .padding(.top, -2)
                    Text("The preview is the exact file text.").font(Fonts.ui(12)).foregroundStyle(pal.muted).padding(.top, 6)
                }
            }
        } foot: {
            Spacer()
            OutlineButton(title: "Copy", enabled: file != nil) {
                guard let file else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(file.text, forType: .string)
                app.showToast("Copied.")
            }
            SolidButton(title: "Save .\(format.rawValue)…", icon: "arrow.down.to.line", enabled: file != nil) { if let file { save(file) } }
                .keyboardShortcut(.defaultAction)
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            chosen = Set(selected)
        }
    }

    private func save(_ file: JournalFile) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = file.name
        panel.allowedContentTypes = [.init(filenameExtension: format.rawValue) ?? .plainText]
        panel.message = "The file holds only the books you chose."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if app.writeExport(file, to: url) {
            app.journalSheet = nil
            app.showToast("Saved \(url.lastPathComponent).")
        }
    }
}

// MARK: New collection

struct NewCollectionSheet: View {
    let bookID: Int?
    @EnvironmentObject var app: AppModel
    @Environment(\.palette) var pal
    @State private var name = ""
    @State private var working = false

    var body: some View {
        SheetFrame(title: "New collection", width: 420) {
            FieldLabel(text: "Name")
            InkField(text: $name, placeholder: "Book club")
            Text(bookID == nil ? "Collections live on your library server, so every device sees them." : "The book is added when the server confirms the collection.")
                .font(Fonts.ui(12)).foregroundStyle(pal.muted).padding(.top, 8)
        } foot: {
            LinkButton(title: "Cancel") { app.journalSheet = nil }
            Spacer()
            SolidButton(title: working ? "Creating…" : "Create", enabled: app.collectionsEditable && !working && !name.trimmingCharacters(in: .whitespaces).isEmpty) {
                working = true
                Task { @MainActor in
                    if await app.createCollection(name, adding: bookID) { app.journalSheet = nil }
                    working = false
                }
            }
            .keyboardShortcut(.defaultAction)
        }
    }
}
