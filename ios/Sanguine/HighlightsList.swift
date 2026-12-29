import SwiftUI

/// The book's highlights and notes in reading order, from Studio's Highlights tab. Find filters by quote and note,
/// ignoring case and accents. Tap a row to open its passage. Swipe or press and hold for note, colour, copy and delete.
struct HighlightsList: View {
    let digest: String
    let store: HighlightStore
    /// Opens a highlight's start, a `sanguine:1` point. The reader saves it and keeps a return point.
    let go: (String) -> Void
    let onSave: (Highlight) -> Void
    let onDelete: (String) -> Void
    /// Bumped by the app when sync changed the store, since the store is not observable.
    var refresh: Int = 0
    /// The appearance on screen.
    var look: Appearance = .standard

    private var theme: HighlightTheme { HighlightTheme(look) }

    @State private var query = ""
    @State private var version = 0
    @State private var noteFor: Highlight?
    @State private var deleted: Highlight?

    private var all: [Highlight] {
        _ = version
        _ = refresh
        return store.sorted(digest)
    }

    private var shown: [Highlight] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return all }
        return all.filter { $0.quote.localizedStandardContains(q) || $0.noteText.localizedStandardContains(q) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(theme.muted).accessibilityHidden(true)
                TextField("Find in highlights and notes", text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .accessibilityIdentifier("hl-find")
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(theme.muted) }
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityLabel("Clear")
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .overlay(Rectangle().stroke(theme.ink, lineWidth: Ink.hair))
            .padding(12)

            if all.isEmpty {
                empty("No highlights yet. Press and hold a word on the page to highlight its sentence.")
            } else if shown.isEmpty {
                empty("No highlights or notes match “\(query.trimmingCharacters(in: .whitespacesAndNewlines))”.")
            } else {
                Text(count).font(Ink.mono(11)).foregroundStyle(theme.muted).tracking(1)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.bottom, 6)
                    .accessibilityIdentifier("hl-count")
                List {
                    ForEach(shown) { h in row(h) }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
            if let d = deleted {
                HStack(spacing: 14) {
                    Text("Highlight deleted.").font(.subheadline.weight(.semibold))
                    Button("Undo") { put(d); deleted = nil }.font(.subheadline.weight(.bold)).underline()
                        .frame(minHeight: 44).accessibilityIdentifier("hl-undo")
                }
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .background(theme.ink)
                .foregroundStyle(theme.paper)
            }
        }
        .background(theme.paper)
        .tint(theme.accent)
        .sheet(item: $noteFor) { h in
            HighlightNoteEditor(highlight: h, look: look) { saved in
                noteFor = nil
                if let saved { put(saved) }
            }
        }
    }

    private var count: String {
        let n = shown.count, notes = shown.filter { !$0.noteText.isEmpty }.count
        let hl = "\(n) \(n == 1 ? "HIGHLIGHT" : "HIGHLIGHTS")"
        return notes == 0 ? hl : "\(hl) · \(notes) \(notes == 1 ? "NOTE" : "NOTES")"
    }

    private func empty(_ text: String) -> some View {
        Text(text).foregroundStyle(theme.muted).padding(.horizontal, 18).padding(.vertical, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .accessibilityIdentifier("hl-empty")
    }

    private func row(_ h: Highlight) -> some View {
        Button { go(h.start) } label: {
            HStack(alignment: .top, spacing: 12) {
                Rectangle().fill(HighlightInk.color(h.color)).frame(width: 5)
                VStack(alignment: .leading, spacing: 4) {
                    Text("“\(h.quote)”")
                        .font(.custom("Georgia", size: 15, relativeTo: .body))
                        .foregroundStyle(theme.ink)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                    if !h.noteText.isEmpty {
                        Text("✎ \(h.noteText)").font(.system(size: 13)).foregroundStyle(theme.ink).lineLimit(3)
                    }
                }
                .padding(.vertical, 12)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 16))
        .listRowBackground(theme.paper)
        .listRowSeparatorTint(theme.ink.opacity(0.25))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(h.color.capitalized) highlight. \(h.quote)\(h.noteText.isEmpty ? "" : ". Note: \(h.noteText)")")
        .accessibilityHint("Opens the passage.")
        .accessibilityIdentifier("hl-row")
        .accessibilityAction(named: "Edit note") { noteFor = h }
        .accessibilityAction(named: "Delete") { delete(h) }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) { delete(h) } label: { Label("Delete", systemImage: "trash") }
            Button { noteFor = h } label: { Label("Note", systemImage: "note.text") }.tint(theme.dark ? Color(white: 0.35) : theme.ink)
        }
        .contextMenu {
            Button { noteFor = h } label: { Label(h.noteText.isEmpty ? "Add note" : "Edit note", systemImage: "note.text") }
            Menu {
                ForEach(Highlight.colors, id: \.self) { c in
                    Button { var n = h; n.color = c; n.updated = Date(); put(n) } label: {
                        Label(c.capitalized, systemImage: h.color == c ? "checkmark.circle.fill" : "circle.fill")
                    }
                }
            } label: { Label("Colour", systemImage: "paintpalette") }
            Button { UIPasteboard.general.string = h.quote } label: { Label("Copy", systemImage: "doc.on.doc") }
            Button(role: .destructive) { delete(h) } label: { Label("Delete", systemImage: "trash") }
        }
    }

    private func put(_ h: Highlight) {
        guard (try? store.put(digest, h)) != nil else { return }
        version += 1
        onSave(h)
    }

    private func delete(_ h: Highlight) {
        guard (try? store.remove(digest, h.id)) != nil else { return }
        version += 1
        deleted = h
        onDelete(h.id)
    }
}
