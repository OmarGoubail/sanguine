import SwiftUI
import SanguineCore

/// The right-side panel frame Ink uses on desktop.
struct SidePanel<Content: View>: View {
    let title: String
    @ObservedObject var model: ReaderModel
    @ViewBuilder let content: () -> Content
    @Environment(\.palette) var pal

    var body: some View {
        HStack(spacing: 0) {
            Spacer()
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(title).font(Fonts.serif(22, bold: true)).foregroundStyle(pal.accent)
                    Spacer()
                    Button("Done") { model.panel = nil }.buttonStyle(.plain).font(Fonts.ui(13, bold: true))
                }
                .frame(height: 54)
                Rectangle().fill(pal.ink).frame(height: 1)
                content()
            }
            .padding(.horizontal, 22)
            .padding(.top, 60)
            .frame(width: 400)
            .background(pal.paper)
            .overlay(alignment: .leading) { Rectangle().fill(pal.ink).frame(width: pal.rule) }
        }
    }
}

/// Nested headings. Headings without a target in the book are shown but cannot be opened.
struct ContentsPanel: View {
    @ObservedObject var model: ReaderModel
    @Environment(\.palette) var pal

    var body: some View {
        SidePanel(title: "Contents", model: model) {
            if let items = model.contents {
                if items.isEmpty {
                    Text("This book has no table of contents.").font(Fonts.ui(13)).foregroundStyle(pal.muted).padding(.top, 16)
                }
                let current = model.currentContentsIndex
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(items) { item in row(item, current: item.index == current) }
                        }
                    }
                    .onAppear { if let c = current { proxy.scrollTo(c, anchor: .center) } }
                }
            } else if let e = model.contentsError {
                Text("Contents are not available: \(e)").font(Fonts.ui(13)).foregroundStyle(pal.muted).padding(.top, 16)
            } else {
                Text("Reading contents…").font(Fonts.mono(12)).foregroundStyle(pal.muted).padding(.top, 16)
            }
            Spacer(minLength: 0)
        }
        .onAppear { model.loadContents() }
    }

    private func row(_ item: ContentsItem, current: Bool) -> some View {
        Button { model.jump(item) } label: {
            HStack(spacing: 10) {
                Text(item.label.isEmpty ? "Untitled" : item.label)
                    .font(item.depth == 0 ? Fonts.serif(16, bold: true) : Fonts.serif(15))
                    .lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if current { Text("HERE").font(Fonts.mono(10, bold: true)).foregroundStyle(pal.accent) }
            }
            .padding(.leading, CGFloat(item.depth) * 18)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .foregroundStyle(item.enabled ? pal.ink : pal.muted)
            .overlay(alignment: .bottom) { Rectangle().fill(pal.ink.opacity(0.25)).frame(height: 1) }
        }
        .buttonStyle(.plain)
        .disabled(!item.enabled)
        .id(item.index)
        .accessibilityLabel(item.enabled ? item.label : "\(item.label), not in this book")
    }
}

/// Highlights of this book in reading order, with search. Another reader's annotations are listed read-only.
struct HighlightsPanel: View {
    @ObservedObject var model: ReaderModel
    @EnvironmentObject var app: AppModel
    @Environment(\.palette) var pal
    @State private var query = ""

    var body: some View {
        let _ = app.highlightsVersion
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let all = app.highlights(model.record.digest)
        let shown = all.filter { q.isEmpty || $0.quote.lowercased().contains(q) }
        let foreign = app.foreignAnnotations(model.record).filter { q.isEmpty || $0.quote.lowercased().contains(q) }
        let conflicts = app.highlightConflicts(model.record)
        SidePanel(title: "Highlights", model: model) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(pal.muted)
                TextField("", text: $query, prompt: Text("Search highlights").foregroundStyle(pal.muted))
                    .textFieldStyle(.plain).font(Fonts.ui(14))
                Text("\(shown.count)/\(all.count)").font(Fonts.mono(11)).foregroundStyle(pal.muted)
            }
            .frame(height: 44)
            .overlay(alignment: .bottom) { Rectangle().fill(pal.ink).frame(height: 1) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    // Prefixed so a conflict row never shares identity with the highlight row of the same ID.
                    ForEach(conflicts.map { "conflict:" + $0 }, id: \.self) { key in conflictRow(String(key.dropFirst(9))) }
                    if all.isEmpty {
                        Text("Drag across text to select it, then pick a color.").font(Fonts.ui(13)).foregroundStyle(pal.muted).padding(.top, 16)
                    } else if shown.isEmpty {
                        Text("No highlights match.").font(Fonts.ui(13)).foregroundStyle(pal.muted).padding(.top, 16)
                    }
                    ForEach(shown) { row($0) }
                    if !foreign.isEmpty {
                        Text("From another reader").font(Fonts.mono(11, bold: true)).textCase(.uppercase).foregroundStyle(pal.muted)
                            .padding(.top, 18).padding(.bottom, 6)
                        ForEach(foreign, id: \.id) { f in
                            Text(f.quote.isEmpty ? "(no text)" : f.quote).font(Fonts.serif(14)).foregroundStyle(pal.muted).lineLimit(3)
                                .padding(.vertical, 8)
                                .overlay(alignment: .bottom) { Rectangle().fill(pal.ink.opacity(0.2)).frame(height: 1) }
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func row(_ h: Highlight) -> some View {
        Button { model.open(h) } label: {
            HStack(alignment: .top, spacing: 12) {
                RoundedRectangle(cornerRadius: 2).fill(InkTheme.highlight(h.color)).frame(width: 5)
                VStack(alignment: .leading, spacing: 4) {
                    Text(h.quote).font(Fonts.serif(15)).lineLimit(4).multilineTextAlignment(.leading)
                    Text("Section \(h.spine + 1)\(model.left?.spine == h.spine ? " · this section" : "")")
                        .font(Fonts.mono(11)).foregroundStyle(pal.muted)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) { Rectangle().fill(pal.ink.opacity(0.25)).frame(height: 1) }
        }
        .buttonStyle(.plain)
        .contextMenu { Button("Remove highlight") { app.removeHighlight(model.record.digest, h.id) } }
    }

    private func conflictRow(_ id: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("CHANGED ON ANOTHER DEVICE").font(Fonts.mono(11, bold: true)).foregroundStyle(pal.accent)
            Text(app.highlights(model.record.digest).first { $0.id == id }?.quote ?? "A removed highlight")
                .font(Fonts.serif(14)).lineLimit(2)
            HStack(spacing: 16) {
                Button("Keep this Mac's") { app.resolveHighlight(model.record, id: id, keepMine: true) }
                Button("Use the other") { app.resolveHighlight(model.record, id: id, keepMine: false) }
            }
            .buttonStyle(.plain).font(Fonts.ui(12, bold: true)).underline()
        }
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { Rectangle().fill(pal.ink).frame(height: 1) }
    }
}
