import SwiftUI

/// The header of a Studio sheet: a red serif title, a close button and a hair rule.
private struct SheetHeader: View {
    let title: String
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(title).font(Ink.serif(21)).foregroundStyle(Ink.red).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark").font(.body.weight(.semibold)).frame(width: 44, height: 44)
                }
                .foregroundStyle(Ink.ink)
                .accessibilityLabel("Close")
                .accessibilityIdentifier("sheet-close")
            }
            .padding(.leading, 16)
            .padding(.trailing, 6)
            .frame(minHeight: 52)
            Rectangle().fill(Ink.ink).frame(height: Ink.hair)
        }
    }
}

// MARK: Contents

/// Studio's Contents list: every heading in book order, parts in small capitals, the current chapter in red.
/// Picking a heading jumps there and closes the sheet. Opening the sheet moves nothing.
struct ContentsSheet: View {
    let items: [ContentsItem]
    let current: Int?
    let pick: (ContentsItem) -> Void
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "Contents", close: close)
            if items.isEmpty {
                Text("This book has no contents.").foregroundStyle(Ink.muted).padding(Ink.margin)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Spacer()
            } else {
                ScrollViewReader { scroller in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(items) { row($0) }
                        }
                    }
                    .onAppear { if let current { scroller.scrollTo(current, anchor: .center) } }
                }
            }
        }
        .background(Ink.paper)
    }

    /// A heading with children reads as a part label, as in Studio.
    private func isPart(_ item: ContentsItem) -> Bool {
        items.indices.contains(item.index + 1) && items[item.index + 1].depth > item.depth
    }

    private func row(_ item: ContentsItem) -> some View {
        let here = item.index == current
        let part = isPart(item)
        return Button { pick(item) } label: {
            Text(item.label.isEmpty ? "Untitled" : item.label)
                .font(part ? Ink.mono(11, .bold) : .body.weight(here ? .bold : .regular))
                .tracking(part ? 1 : 0)
                .textCase(part ? .uppercase : nil)
                .foregroundStyle(here ? Ink.red : item.enabled ? Ink.ink : Ink.muted)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: part ? 36 : 52, alignment: .leading)
                .padding(.leading, 16 + CGFloat(min(item.depth, 4)) * 14)
                .padding(.trailing, 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!item.enabled)
        .overlay(alignment: .bottom) { Rectangle().fill(Ink.soft).frame(height: Ink.hair) }
        .accessibilityAddTraits(here ? .isSelected : [])
        .accessibilityHint(item.enabled ? (here ? "Current chapter" : "") : "Not in this copy")
        .accessibilityIdentifier("contents-\(item.index)")
        .id(item.index)
    }
}

// MARK: Search

/// In-book search: a field, a status line and the matches in reading order, each in its own words.
/// Typing and reading results move nothing; picking a match jumps there and closes the sheet.
struct SearchSheet: View {
    @Bindable var model: SearchModel
    let pick: (SearchMatch) -> Void
    let close: () -> Void
    /// Called with the query when its first row appears, or when its search ends without a match. For timing checks.
    var shown: ((String) -> Void)? = nil
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "Search this book", close: close)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Ink.muted)
                TextField("Words in this book", text: $model.text)
                    .font(.body)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit { model.submit() }
                    .focused($focused)
                    .accessibilityIdentifier("search-field")
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 48)
            .overlay(Rectangle().stroke(Ink.ink, lineWidth: Ink.hair))
            .padding(.horizontal, 16)
            .padding(.top, 12)
            Text(status)
                .font(Ink.mono(12))
                .foregroundStyle(model.outcome?.stopped != nil || model.outcome?.skipped.isEmpty == false ? Ink.red : Ink.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .accessibilityIdentifier("search-status")
            Rectangle().fill(Ink.ink).frame(height: Ink.hair)
            ScrollView {
                LazyVStack(spacing: 0) {
                    // Rows are keyed by query too, so a row from older text is never reused for newer text.
                    let query = model.outcome?.query ?? ""
                    ForEach(Array((model.outcome?.matches ?? []).enumerated()), id: \.element.id) { n, hit in
                        row(hit, n)
                            .id("\(query)|\(hit.id)")
                            .onAppear { if n == 0 { shown?(query) } }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(Ink.paper)
        .onChange(of: model.outcome) { _, o in
            if let o, !o.searching, o.matches.isEmpty { shown?(o.query) }
        }
        .onAppear { if model.outcome == nil { focused = true } }
    }

    private var status: String {
        guard let o = model.outcome else {
            return model.text.trimmingCharacters(in: .whitespaces).isEmpty ? "Type two or more letters." : "Type one more letter."
        }
        var parts: [String] = []
        let n = o.matches.count
        if o.searching {
            parts.append(n == 0 ? "Searching…" : "\(n) so far · searching…")
        } else if n == 0 {
            parts.append("No matches for “\(o.query)”.")
        } else if o.more {
            parts.append("First \(n) matches. Add words to narrow.")
        } else {
            parts.append(n == 1 ? "1 match" : "\(n) matches")
        }
        if !o.skipped.isEmpty {
            parts.append("Incomplete search: section \(o.skipped.map { String($0 + 1) }.joined(separator: ", "))")
        }
        if let why = o.stopped { parts.append("Stopped: \(why)") }
        return parts.joined(separator: " · ")
    }

    private func row(_ hit: SearchMatch, _ n: Int) -> some View {
        Button { if model.isCurrent(hit) { pick(hit) } } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(hit.place).font(Ink.mono(11)).tracking(1).textCase(.uppercase).foregroundStyle(Ink.muted).lineLimit(1)
                (Text(hit.before) + Text(hit.quote).bold().foregroundColor(Ink.red) + Text(hit.after))
                    .font(.custom("Georgia", size: 16, relativeTo: .body))
                    .foregroundStyle(Ink.ink)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) { Rectangle().fill(Ink.soft).frame(height: Ink.hair) }
        .accessibilityLabel("\(hit.place): \(hit.before)\(hit.quote)\(hit.after)")
        .accessibilityIdentifier("search-hit-\(n)")
    }
}

// MARK: Return and mark

/// Studio's way back after a jump: one bar in its own row above the footer that reopens the passage, and a button
/// to dismiss it. It never covers the page.
struct ReturnStrip: View {
    let passage: ReturnPassage
    let back: () -> Void
    let drop: () -> Void
    /// The theme's colours; Blood by default.
    var paper = Ink.paper
    var ink = Ink.ink
    var accent = Ink.red

    /// The excerpt, unless it only repeats the label, as on a title page.
    private var excerpt: String {
        let fold: (String) -> String = { $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber } }
        let words = fold(passage.excerpt), label = fold(passage.label)
        return words.isEmpty || label.hasPrefix(words.prefix(12)) || words.hasPrefix(label) ? "" : passage.excerpt
    }

    private func line(_ excerpt: String) -> Text {
        Text("Back to \(passage.label)").bold().foregroundColor(accent)
            + Text(excerpt.isEmpty ? "" : " · “\(excerpt)”").foregroundColor(ink)
    }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: back) {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.uturn.backward").foregroundStyle(accent)
                    // The excerpt shows only when at least a few of its words fit; a two-letter fragment says nothing.
                    ViewThatFits(in: .horizontal) {
                        line(excerpt).fixedSize()
                        line(ReturnPassage.firstWords(excerpt, 3)).fixedSize()
                        line("").lineLimit(1).truncationMode(.tail)
                    }
                    .font(.system(size: 13))
                }
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .padding(.horizontal, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back to \(passage.label), \(passage.excerpt)")
            .accessibilityIdentifier("return")
            Button(action: drop) {
                Image(systemName: "xmark").font(.footnote.weight(.semibold)).frame(width: 44, height: 48)
            }
            .buttonStyle(.plain)
            .foregroundStyle(ink)
            .accessibilityLabel("Discard the way back")
            .accessibilityIdentifier("return-drop")
        }
        .background(paper)
        .overlay(Rectangle().stroke(accent, lineWidth: 2))
        .padding(.horizontal, 10)
    }
}

/// A short notice above the footer, such as a refused jump. The page stays as it was.
struct ReaderNotice: View {
    let text: String
    var paper = Ink.paper
    var ink = Ink.ink
    var body: some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(paper)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.horizontal, 14)
            .background(ink)
            .padding(.horizontal, 10)
            .accessibilityIdentifier("reader-notice")
    }
}

/// The picked search match on the engine's page: Studio's selection mark over each cell of its bytes.
/// Draws only; taps fall through to the page.
struct MarkOverlay: View {
    let cells: [Cell]
    /// Device pixels per point of the page image.
    let scale: CGFloat
    /// The theme's accent, so the mark shows on dark paper too.
    var color: Color = Ink.red

    var body: some View {
        Canvas { ctx, _ in
            // One box per line, so the outline does not cut between letters.
            for r in Dictionary(grouping: cells, by: \.row).values.map({ $0.map(Self.rect).reduce(CGRect.null) { $0.union($1) } }) {
                let box = CGRect(x: r.minX / scale, y: r.minY / scale, width: r.width / scale, height: r.height / scale)
                ctx.fill(Path(box), with: .color(color.opacity(0.28)))
                ctx.stroke(Path(box), with: .color(color), lineWidth: 1)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private static func rect(_ c: Cell) -> CGRect { CGRect(x: c.x, y: c.y, width: c.w, height: c.h) }
}
