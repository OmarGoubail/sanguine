import SwiftUI
import UniformTypeIdentifiers
import SanguineCore

/// Ink's desktop library: a ruled sidebar with Reading, Covers and Index.
struct LibraryView: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.palette) var pal
    @State private var query = ""
    @State private var order = "Recent"
    @State private var dropping = false
    /// The sidebar row with keyboard focus: "nav:KEY", "collection:ID" or "action:newcollection".
    @FocusState private var sidebarFocus: String?
    /// True when the last input was a key, so the ring shows for the keyboard and not for clicks or the window opening.
    @State private var keyboardFocus = false
    @State private var inputMonitor: Any?
    /// The sidebar rows' measured frame in the scroll viewport, and the viewport's height.
    @State private var rowsHeight: CGFloat = 0
    /// The rows' height at full size, whichever size they have now.
    @State private var rowsFullHeight: CGFloat = 0
    @State private var viewport: CGFloat = 0
    @State private var rowsTop: CGFloat = 0
    /// The selected sidebar row in the list's visible coordinates, or null when none is laid out.
    @State private var selectedFrame = CGRect.null

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            // Full height, as in Studio: through the transparent title bar to the window bottom, at the rules' weight.
            Rectangle().fill(pal.ink).frame(width: pal.rule).ignoresSafeArea(edges: .top)
            VStack(spacing: 0) {
                mast
                if app.libraryView == "journal" {
                    JournalView()
                } else if app.libraryView == "stats" {
                    StatsView()
                } else {
                    if ["grid", "list"].contains(app.libraryView) { tools }
                    ScrollView { content.padding(.horizontal, 32).padding(.bottom, 24) }
                }
                if let agent = app.agent { AgentUndoBar(agent: agent) }
            }
        }
        .background(pal.paper)
        .foregroundStyle(pal.ink)
        // The undo bar belongs to the screen that made the change.
        .onChange(of: app.libraryView) { app.agent?.clearOffer() }
        .overlay { if dropping { RoundedRectangle(cornerRadius: pal.radius).stroke(pal.accent, lineWidth: 4).padding(8) } }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            Task { @MainActor in
                var urls: [URL] = []
                for p in providers {
                    if let item = try? await p.loadItem(forTypeIdentifier: UTType.fileURL.identifier),
                       let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) { urls.append(url) }
                }
                app.importFiles(urls, openFirst: urls.count == 1)
            }
            return true
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HeaderBand {
                Text("Sanguine").font(Fonts.serif(30, bold: true)).tracking(-1.2).foregroundStyle(pal.accent).padding(.leading, 22)
            }
            // In a short window the rows first shrink, then scroll, so the header band keeps its place. A rule and a
            // fade mark each clipped edge. The focused row and the selected row scroll to the middle, and no fade covers the
            // selected row when focus moves away from it.
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 0) {
                        nav("home", "books.vertical", "Reading")
                        nav("grid", "square.grid.3x3", "Covers")
                        nav("list", "list.bullet", "Index")
                        nav("journal", "text.book.closed", "Journal")
                        nav("stats", "chart.bar", "Statistics")
                        nav("jackets", "paintbrush.pointed", "Jackets", count: (app.agent?.jackets.pending.count ?? 0) + (app.agent?.serverPending ?? 0))
                        nav("paths", "point.topleft.down.to.point.bottomright.curvepath", "Paths", count: app.agent?.paths.pending.count ?? 0)
                        if app.client != nil { collectionsNav }
                    }
                    .padding(.bottom, 14)
                    .background(GeometryReader { g in
                        Color.clear.onChange(of: g.frame(in: .named("sidebarRows")), initial: true) { _, f in
                            rowsTop = f.minY
                            rowsHeight = f.height
                            rowsFullHeight = f.height + (compactRows ? Self.navKeys * (Self.navHeight - Self.compactNavHeight) : 0)
                        }
                    })
                }
                .coordinateSpace(name: "sidebarRows")
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.never)
                .focusEffectDisabled()
                .background(GeometryReader { g in Color.clear.onChange(of: g.size.height, initial: true) { _, h in viewport = h } })
                .overlay(alignment: .top) { if rowsTop < -0.5 { clippedEdge(top: true) } }
                .overlay(alignment: .bottom) { if rowsTop + rowsHeight > viewport + 0.5 { clippedEdge(top: false) } }
                .onChange(of: sidebarFocus) { _, id in
                    if let id, keyboardFocus { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id, anchor: .center) } }
                }
                .onChange(of: selectedRow) { _, id in withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id, anchor: .center) } }
                .onChange(of: viewport) { _, _ in if !keyboardFocus || sidebarFocus == nil { proxy.scrollTo(selectedRow, anchor: .center) } }
                .onAppear {
                    inputMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { e in
                        keyboardFocus = e.type == .keyDown
                        return e
                    }
                }
                .onDisappear { if let m = inputMonitor { NSEvent.removeMonitor(m); inputMonitor = nil } }
            }
            Button { app.chooseFiles() } label: {
                // An outline, as in Studio: the page's one filled action is Continue reading, or Open EPUB… when the library is empty.
                HStack {
                    Image(systemName: "plus"); Text("Open EPUB…")
                    Spacer()
                    Text("⌘O").font(Fonts.mono(11)).foregroundStyle(pal.muted)
                }
                .font(Fonts.ui(13, bold: true)).padding(.horizontal, 14)
                .frame(maxWidth: .infinity, minHeight: 40)
                .foregroundStyle(pal.ink)
                .overlay(RoundedRectangle(cornerRadius: pal.radius).stroke(pal.ink, lineWidth: 2))
                .contentShape(Rectangle())
            }
            // 9 pt keeps 8 pt of paper between the clip rule and the outline, which strokes 1 pt outside the frame.
            .buttonStyle(.plain).padding(.horizontal, 18).padding(.top, 9).padding(.bottom, 14)
            Rectangle().fill(pal.ink).frame(height: 1)
            VStack(alignment: .leading, spacing: 6) {
                Text(app.client == nil ? "LOCAL LIBRARY" : "LIBRARY SERVER").font(Fonts.mono(11, bold: true)).tracking(1)
                if let c = app.client { Text(c.config.url.host ?? "").font(Fonts.mono(11)).foregroundStyle(pal.muted) }
                Text(app.client == nil ? "Files on this Mac" : libraryMismatch ? "Stopped: different library" : app.syncStatus).font(Fonts.mono(11)).foregroundStyle(pal.muted)
                if app.client != nil {
                    Button("Sync now") { Task { await app.syncNow(catalog: true) } }.buttonStyle(.plain).font(Fonts.mono(11, bold: true)).underline()
                }
                Button("Devices and agents") { app.openAccess(.devices) }.buttonStyle(.plain).font(Fonts.mono(11, bold: true)).underline()
            }
            .padding(18)
        }
        .frame(width: 215)
    }

    /// The sidebar row that shows the current view: a collection when one filters Covers or Index, otherwise a nav row.
    private var selectedRow: String {
        if let c = app.collectionFilter, ["grid", "list"].contains(app.libraryView) { return "collection:\(c)" }
        return "nav:" + app.libraryView
    }

    static let navHeight: CGFloat = 60
    static let compactNavHeight: CGFloat = 34
    /// Rows in the nav list, for the full-size height.
    static let navKeys: CGFloat = 7
    /// Shorter rows when the full-size sidebar does not fit, before it has to scroll. Measured at full size either
    /// way, so the choice does not flip back and forth.
    private var compactRows: Bool { viewport > 0 && rowsFullHeight > viewport }

    /// Marks a clipped edge of the sidebar list with a short fade of the paper. The bottom edge also gets an ink rule;
    /// at the top the header band's rule already marks it. The fade stops where it would cover the selected row.
    private func clippedEdge(top: Bool) -> some View {
        let fade: CGFloat = 18
        let coversSelected = top ? selectedFrame.minY < fade && selectedFrame.maxY > 0
                                 : selectedFrame.maxY > viewport - fade && selectedFrame.minY < viewport
        return VStack(spacing: 0) {
            if coversSelected {
                if !top { Rectangle().fill(pal.ink).frame(height: 1) }
            } else if top {
                LinearGradient(colors: [pal.paper, pal.paper.opacity(0)], startPoint: .top, endPoint: .bottom).frame(height: fade)
            } else {
                LinearGradient(colors: [pal.paper.opacity(0), pal.paper], startPoint: .top, endPoint: .bottom).frame(height: fade)
                Rectangle().fill(pal.ink).frame(height: 1)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// A sidebar row as one button and one focus stop: a click or Return or Space chooses it, Tab reaches it, and a
    /// ring shows keyboard focus: accent on a clear row, paper on the ink fill of a selected row.
    private func sidebarRow<V: View>(_ id: String, selected: Bool, _ label: V, action: @escaping () -> Void) -> some View {
        label
            .contentShape(Rectangle())
            .onTapGesture(perform: action)
            .focusable()
            .focused($sidebarFocus, equals: id)
            .onKeyPress(keys: [.return, .space]) { _ in action(); return .handled }
            .overlay { if keyboardFocus && sidebarFocus == id { Rectangle().strokeBorder(selected ? pal.paper : pal.accent, lineWidth: 3).padding(2) } }
            .background {
                if selected {
                    GeometryReader { g in
                        Color.clear.onChange(of: g.frame(in: .named("sidebarRows")), initial: true) { _, f in selectedFrame = f }
                            .onDisappear { selectedFrame = .null }
                    }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { action() }
            .id(id)
    }

    private func nav(_ key: String, _ icon: String, _ label: String, count: Int = 0) -> some View {
        let on = app.libraryView == key && (app.collectionFilter == nil || !["grid", "list"].contains(key))
        let choose = { app.libraryView = key; app.collectionFilter = nil }
        return sidebarRow("nav:" + key, selected: on,
            HStack(spacing: 16) {
                Image(systemName: icon).frame(width: 20)
                Text(label).font(Fonts.mono(13, bold: true)).textCase(.uppercase).tracking(1)
                Spacer()
                if count > 0 {
                    Text("\(count)").font(Fonts.mono(11, bold: true)).padding(.horizontal, 6).frame(minWidth: 22, minHeight: 20)
                        .foregroundStyle(on ? pal.ink : pal.paper).background(on ? pal.paper : pal.ink).padding(.trailing, 16)
                        .accessibilityLabel("\(count) waiting")
                }
            }
            .padding(.leading, 22)
            .frame(height: compactRows ? Self.compactNavHeight : Self.navHeight)
            .contentShape(Rectangle())
            .background(on ? pal.ink : .clear)
            .foregroundStyle(on ? pal.paper : pal.ink)
            .overlay(alignment: .bottom) { Rectangle().fill(pal.ink).frame(height: 1) }, action: choose)
    }

    /// The library server's collections. Choosing one limits Covers or Index to its books.
    private var collectionsNav: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Collections").font(Fonts.mono(11, bold: true)).tracking(1).textCase(.uppercase).foregroundStyle(pal.muted)
                .padding(.leading, 22).padding(.top, 18).padding(.bottom, 6)
            ForEach(app.collections) { c in
                let on = app.collectionFilter == c.id && ["grid", "list"].contains(app.libraryView)
                let choose = {
                    app.collectionFilter = c.id
                    if !["grid", "list"].contains(app.libraryView) { app.libraryView = "list" }
                }
                sidebarRow("collection:\(c.id)", selected: on,
                    HStack {
                        Text(c.name).font(Fonts.ui(13, bold: true)).lineLimit(1)
                        Spacer()
                        Text("\(app.collectionItems(c).count)").font(Fonts.mono(11)).foregroundStyle(on ? pal.paper : pal.muted)
                    }
                    .padding(.leading, 22).padding(.trailing, 16).frame(height: 36)
                    .background(on ? pal.ink : .clear)
                    .foregroundStyle(on ? pal.paper : pal.ink), action: choose)
            }
            if app.collectionsEditable {
                // A sidebar row so it draws the same focus ring: the sidebar disables the system focus effect.
                sidebarRow("action:newcollection", selected: false,
                    Text("New collection…").font(Fonts.mono(11, bold: true)).underline().foregroundStyle(pal.ink)
                        .padding(.leading, 22).frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)) {
                    app.journalSheet = .newCollection(bookID: nil)
                }
            } else {
                Text(collectionsLockedReason ?? "Sync to change collections").font(Fonts.mono(11)).foregroundStyle(pal.muted).padding(.leading, 22).padding(.top, 8)
            }
        }
    }

    /// Why collections cannot change, when the server says so. Gating itself uses `collectionsEditable`.
    private var collectionsLockedReason: String? {
        if libraryMismatch { return "Hidden until the original library syncs." }
        if app.collectionsRestricted { return "Only the local server owner can edit collections." }
        if app.collectionsRequireUpdate { return "Update the server to edit collections." }
        return nil
    }

    private var filterCollection: ServerCollection? {
        app.collectionFilter.flatMap { id in app.collections.first { $0.id == id } }
    }

    /// Journal and collections for one book. Collections need a server copy of the book.
    @ViewBuilder private func itemMenu(_ item: LibraryItem) -> some View {
        if let local = item.local {
            Button("Journal") { app.journalBook = local.digest; app.libraryView = "journal" }
        }
        if app.client != nil {
            if item.server == nil {
                Text("Collections need the library server copy")
            } else if !app.collectionsEditable {
                Text(collectionsLockedReason ?? "Connect to the library server to change collections")
            } else {
                Menu("Collections") {
                    ForEach(app.collections) { c in
                        let member = item.server.map { c.books.contains($0.id) } ?? false
                        Button(member ? "✓ \(c.name)" : c.name) { Task { await app.setMembership(c, item: item, member: !member) } }
                    }
                    if !app.collections.isEmpty { Divider() }
                    Button("New collection with this book…") { app.journalSheet = .newCollection(bookID: item.server?.id) }
                }
            }
        }
    }

    private var mast: some View {
        HeaderBand {
            HStack(alignment: .lastTextBaseline) {
                Text(["journal": "Journal", "jackets": "Jackets", "paths": "Paths", "stats": "Statistics"][app.libraryView] ?? "Library").font(Fonts.serif(34, bold: true)).tracking(-1.5).foregroundStyle(pal.accent)
                Spacer()
                if let b = app.busy { Text(b).font(Fonts.mono(12)).foregroundStyle(pal.muted).padding(.trailing, 18) }
            }
            .padding(.leading, 32)
        }
    }

    private var tools: some View {
        HStack(spacing: 0) {
            Image(systemName: "magnifyingglass").padding(.leading, 32).foregroundStyle(pal.muted)
            TextField("", text: $query, prompt: Text("Title or author").foregroundStyle(pal.muted))
                .textFieldStyle(.plain).font(Fonts.ui(15)).padding(.horizontal, 12)
            Rectangle().fill(pal.ink).frame(width: 1)
            Menu {
                ForEach(["Recent", "Title", "Author", "Progress"], id: \.self) { o in Button(o) { order = o } }
            } label: {
                HStack { Text(order).font(Fonts.ui(14, bold: true)); Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold)) }
                    .foregroundStyle(pal.ink)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().padding(.horizontal, 18)
            if let c = filterCollection {
                Rectangle().fill(pal.ink).frame(width: 1)
                Button { app.collectionFilter = nil } label: {
                    HStack(spacing: 8) { Text(c.name).font(Fonts.ui(14, bold: true)).lineLimit(1); Image(systemName: "xmark").font(.system(size: 11, weight: .bold)) }
                        .padding(.horizontal, 18).frame(maxHeight: .infinity).contentShape(Rectangle())
                }
                .buttonStyle(.plain).fixedSize().accessibilityLabel("Show all books, not only \(c.name)")
            }
        }
        .frame(height: 48)
        .overlay(alignment: .bottom) { Rectangle().fill(pal.ink).frame(height: 1) }
    }

    private var filtered: [LibraryItem] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let inCollection = filterCollection.map { Set(app.collectionItems($0).map(\.id)) }
        var items = app.items.filter { (q.isEmpty || "\($0.title) \($0.author)".lowercased().contains(q)) && (inCollection?.contains($0.id) ?? true) }
        switch order {
        case "Title": items.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case "Author": items.sort { $0.author.localizedCaseInsensitiveCompare($1.author) == .orderedAscending }
        case "Progress": items.sort { ($0.percentage ?? -1) > ($1.percentage ?? -1) }
        default: items.sort { ($0.local?.opened ?? $0.local?.added ?? .distantPast) > ($1.local?.opened ?? $1.local?.added ?? .distantPast) }
        }
        return items
    }

    /// The server at this address last answered with another library. The client keeps this until the original one verifies,
    /// across restarts, so an empty list here means "hidden", never "no books".
    private var libraryMismatch: Bool { app.client?.libraryMismatch == true }

    /// Says only what the client guarantees: server books and collections stay hidden, nothing is sent,
    /// and the held changes go out once the original library verifies again.
    private var mismatchNotice: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Syncing stopped").font(Fonts.serif(24, bold: true)).foregroundStyle(pal.accent)
            Text("The last time Sanguine reached \(app.client?.config.url.host ?? "the server"), it found a different library. Books with a copy on this Mac are still here.")
            Text("Your changes stay on this Mac. When the original library is back, choose Sync now. Sanguine checks that it is the same library before it sends them.")
            Button("Sync now") { Task { await app.syncNow(catalog: true) } }
                .buttonStyle(.plain).font(Fonts.mono(12, bold: true)).underline().padding(.top, 4)
        }
        .font(Fonts.ui(14)).foregroundStyle(pal.ink).fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 560, alignment: .leading)
        .padding(20)
        .overlay(RoundedRectangle(cornerRadius: pal.radius).stroke(pal.ink, lineWidth: pal.rule))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 28).padding(.bottom, 8)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var content: some View {
        if app.libraryView == "jackets", let agent = app.agent {
            JacketReviewView(agent: agent)
        } else if app.libraryView == "paths", let agent = app.agent {
            PathsView(agent: agent)
        } else {
            libraryContent
        }
    }

    @ViewBuilder private var libraryContent: some View {
        if libraryMismatch { mismatchNotice }
        if app.items.isEmpty {
            if !libraryMismatch {
                VStack(spacing: 16) {
                    Text("No books yet").font(Fonts.serif(28, bold: true))
                    Text("Open an EPUB with ⌘O or drop it here. Sanguine keeps an unchanged copy and remembers your place.")
                        .font(Fonts.ui(14)).foregroundStyle(pal.muted).multilineTextAlignment(.center).frame(maxWidth: 380)
                    SolidButton(title: "Open EPUB…", icon: "plus") { app.chooseFiles() }.padding(.top, 8)
                }
                .frame(maxWidth: .infinity).padding(.top, 120)
            }
        } else if app.libraryView == "home" {
            home
        } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("\(filtered.count) \(filtered.count == 1 ? "book" : "books")" + (filterCollection.map { " · \($0.name)" } ?? "")).font(Fonts.mono(12, bold: true)).textCase(.uppercase)
                    Spacer()
                    if !query.isEmpty { Button("Show all") { query = "" }.buttonStyle(.plain).font(Fonts.mono(12, bold: true)).underline() }
                }
                .frame(height: 46)
                if filtered.isEmpty { Text(filterCollection != nil && query.isEmpty ? "No books in this collection yet. Add one from a book's menu." : "No books match.").font(Fonts.ui(14)).foregroundStyle(pal.muted) }
                if app.libraryView == "grid" {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 24), count: 5), alignment: .leading, spacing: 18) {
                        ForEach(filtered) { cover($0) }
                    }
                } else {
                    ForEach(Array(filtered.enumerated()), id: \.element.id) { i, item in row(item, index: i) }
                }
            }
        }
    }

    private var home: some View {
        let current = app.recent.first ?? app.items.first!
        let others = app.items.filter { $0.id != current.id }
        let hero = VStack(alignment: .leading, spacing: 0) {
            section("Continue reading", detail: pct(current))
            Button { app.open(current) } label: {
                VStack(alignment: .leading, spacing: 0) {
                    Jacket(item: current).frame(width: 212).padding(.bottom, 20)
                    Text(current.title).font(Fonts.serif(34, bold: true)).tracking(-0.8).lineLimit(3).multilineTextAlignment(.leading)
                    Text(current.author).font(Fonts.ui(14)).foregroundStyle(pal.muted).padding(.top, 6)
                    Text(status(current)).font(Fonts.mono(12)).foregroundStyle(pal.muted).padding(.top, 18)
                    HStack {
                        Text(current.local == nil ? "Download" : (current.percentage ?? 0) > 0 ? "Resume" : "Start reading")
                        Spacer()
                        Image(systemName: "arrow.right")
                    }
                    .font(Fonts.ui(14, bold: true)).padding(.horizontal, 14).frame(height: 43)
                    .foregroundStyle(pal.paper).background(pal.accent, in: RoundedRectangle(cornerRadius: pal.radius))
                    .padding(.top, 15)
                }
                .frame(maxWidth: 340, alignment: .leading)
            }
            .buttonStyle(.plain)
        }
        .frame(width: 340, alignment: .leading)
        let shelf = VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(pal.ink).frame(height: pal.rule)
            // Counts its own rows, as in Ink: the book under Continue reading is not repeated here.
            section("Other books", detail: "\(others.count) \(others.count == 1 ? "book" : "books")")
            ForEach(Array(others.enumerated()), id: \.element.id) { i, item in row(item, index: i) }
        }
        // Side by side when both fit; at narrow widths the shelf moves under the book, so nothing overflows the window.
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 36) { hero; if !others.isEmpty { shelf.frame(minWidth: 300, idealWidth: 300, maxWidth: .infinity) } }
            VStack(alignment: .leading, spacing: 36) { hero; if !others.isEmpty { shelf } }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 28)
    }

    private func section(_ title: String, detail: String) -> some View {
        HStack {
            Text(title).font(Fonts.mono(12, bold: true)).tracking(1).textCase(.uppercase).foregroundStyle(pal.accent)
            Spacer()
            Text(detail).font(Fonts.mono(12)).foregroundStyle(pal.muted)
        }
        .frame(height: 44)
    }

    /// One reading status for the library and the journal: the journal's read when there is one, else progress.
    private func pct(_ item: LibraryItem) -> String {
        let p = item.percentage.map { "\(Int(($0 * 100).rounded()))%" }
        if let r = app.journal(item.digest).current {
            return r.status.isOpen ? [r.status.label, p].compactMap { $0 }.joined(separator: " · ") : r.status.label
        }
        return p ?? "Unread"
    }

    /// Where the copy is, kept apart from the reading status.
    private func copyState(_ item: LibraryItem) -> String {
        item.local == nil ? "Not downloaded" : item.server != nil ? "Synced copy" : "On this Mac"
    }

    private func status(_ item: LibraryItem) -> String {
        var parts: [String] = []
        parts.append(copyState(item))
        if app.conflict(for: item) != nil { parts.append("Choose a position") }
        parts.append(pct(item))
        return parts.joined(separator: " · ")
    }

    private func cover(_ item: LibraryItem) -> some View {
        Button { app.open(item) } label: {
            VStack(alignment: .leading, spacing: 8) {
                Jacket(item: item)
                HStack(spacing: 7) {
                    if let p = item.percentage {
                        ZStack(alignment: .leading) {
                            Rectangle().stroke(pal.ink, lineWidth: 1)
                            GeometryReader { g in Rectangle().fill(pal.accent).frame(width: g.size.width * p) }
                        }
                        .frame(height: 6)
                    }
                    Text(pct(item) + (item.local == nil ? " · Not downloaded" : "")).font(Fonts.mono(12)).foregroundStyle(pal.muted)
                }
            }
        }
        .buttonStyle(.plain)
        .contextMenu { itemMenu(item) }
        .accessibilityLabel("\(item.title), \(item.author), \(pct(item)), \(copyState(item))")
    }

    private func row(_ item: LibraryItem, index: Int) -> some View {
        Button { app.open(item) } label: {
            HStack(spacing: 12) {
                Text(String(format: "%02d", index + 1)).font(Fonts.mono(12)).foregroundStyle(pal.muted)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).font(Fonts.serif(20, bold: true)).lineLimit(1)
                    Text(item.author).font(Fonts.ui(13)).foregroundStyle(pal.muted).lineLimit(1)
                }
                Spacer()
                if app.conflict(for: item) != nil {
                    Text("CHOOSE").font(Fonts.mono(11, bold: true)).padding(.horizontal, 6).padding(.vertical, 3)
                        .foregroundStyle(pal.paper).background(pal.accent)
                }
                Image(systemName: item.local == nil ? "icloud.and.arrow.down" : (item.server != nil ? "arrow.triangle.2.circlepath" : "laptopcomputer"))
                    .foregroundStyle(pal.muted)
                    .help(copyState(item)).accessibilityLabel(copyState(item))
                Text(pct(item)).font(Fonts.mono(12)).foregroundStyle(pal.muted).frame(minWidth: 70, alignment: .trailing)
                Image(systemName: "chevron.right")
            }
            .frame(minHeight: 74)
            .contentShape(Rectangle())
            .overlay(alignment: .top) { Rectangle().fill(pal.ink).frame(height: 1) }
        }
        .buttonStyle(.plain)
        .contextMenu { itemMenu(item) }
    }
}

/// One header geometry for both library columns, so their rules and title baselines line up exactly:
/// a fixed-height band, the title's baseline on one row, and the rule drawn inside the band's bottom.
struct HeaderBand<Content: View>: View {
    static var height: CGFloat { 64 }
    /// Distance from the band's top to the titles' baseline.
    static var baseline: CGFloat { 44 }
    @ViewBuilder var content: Content
    @Environment(\.palette) var pal

    var body: some View {
        // The rule is stacked, not overlaid: the baseline guide below propagates to the band's .bottom.
        VStack(spacing: 0) {
            content
                .alignmentGuide(.bottom) { $0[.lastTextBaseline] }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: Self.baseline, alignment: .bottom)
                .frame(height: Self.height - pal.rule, alignment: .top)
            Rectangle().fill(pal.ink).frame(height: pal.rule)
        }
    }
}

/// A recolorable jacket in Ink's style. The original cover stays in the EPUB, untouched.
struct Jacket: View {
    let item: LibraryItem
    @EnvironmentObject var app: AppModel
    @Environment(\.palette) var pal

    var body: some View {
        if let d = app.agent?.jacket(for: item.digest), let c = d.checked {
            JacketArt(spec: c.spec, title: item.title, authors: item.author.isEmpty ? [] : [item.author]).accessibilityHidden(true)
        } else {
            generated
        }
    }

    private var generated: some View {
        let seed = Int(item.digest.prefix(2), radix: 16) ?? 0
        let inverted = seed % 3 == 1
        let fg = inverted ? pal.paper : pal.accent
        let bg = inverted ? pal.ink : pal.paper
        return Canvas { ctx, size in
            let w = size.width, h = size.height
            ctx.stroke(Path(CGRect(x: w * 0.043, y: w * 0.043, width: w * 0.914, height: h - w * 0.086)), with: .color(fg), lineWidth: 1)
            let art = CGRect(x: 0, y: h * 0.5, width: w, height: h * 0.5)
            switch seed % 4 {
            case 0:
                ctx.fill(Path(ellipseIn: CGRect(x: w * 0.42, y: art.minY + 4, width: w * 0.38, height: w * 0.38)), with: .color(fg))
                for i in 0..<7 {
                    var p = Path()
                    let y = art.minY + art.height * (0.45 + Double(i) * 0.07)
                    p.move(to: CGPoint(x: 0, y: y)); p.addCurve(to: CGPoint(x: w, y: y), control1: CGPoint(x: w * 0.3, y: y - 12), control2: CGPoint(x: w * 0.6, y: y + 12))
                    ctx.stroke(p, with: .color(fg), lineWidth: 1.5)
                }
            case 1:
                for i in 0..<7 {
                    let bh = art.height * (0.45 + Double(i % 2) * 0.35)
                    ctx.fill(Path(CGRect(x: Double(i) * w / 7, y: h - bh, width: w / 10, height: bh)), with: .color(fg))
                }
            case 2:
                for i in 0..<12 {
                    ctx.stroke(Path(ellipseIn: CGRect(x: w * 0.2 + Double(i) * w * 0.035, y: art.minY + 6, width: w * 0.4, height: w * 0.4)), with: .color(fg), lineWidth: 1.5)
                }
            default:
                for i in 0..<3 {
                    var p = Path()
                    let x = Double(i) * w / 3 + 3
                    p.move(to: CGPoint(x: x, y: h - 6)); p.addLine(to: CGPoint(x: x, y: art.minY + 40))
                    p.addQuadCurve(to: CGPoint(x: x + w / 6.5, y: art.minY + 6), control: CGPoint(x: x, y: art.minY + 20))
                    p.addQuadCurve(to: CGPoint(x: x + w / 3.3, y: art.minY + 40), control: CGPoint(x: x + w / 3.3, y: art.minY + 20))
                    p.addLine(to: CGPoint(x: x + w / 3.3, y: h - 6)); p.closeSubpath()
                    ctx.fill(p, with: .color(fg))
                }
            }
        }
        .overlay(alignment: .top) {
            VStack(spacing: 6) {
                Text(item.author).font(.custom("Literata-Regular", size: 9)).lineLimit(1)
                Text(item.title).font(.custom("Literata-Bold", size: 15)).multilineTextAlignment(.center).lineLimit(3).minimumScaleFactor(0.6)
            }
            .foregroundStyle(fg)
            .padding(.horizontal, 12).padding(.top, 14)
        }
        .aspectRatio(140 / 208, contentMode: .fit)
        .background(bg)
        .overlay(Rectangle().stroke(pal.ink, lineWidth: 1))
        .accessibilityHidden(true)
    }
}

/// Two positions for the same book: the reader picks one before reading.
struct ChooseView: View {
    let record: BookRecord
    @EnvironmentObject var app: AppModel
    @Environment(\.palette) var pal

    var body: some View {
        let server = app.server(for: record)
        let c = server.flatMap { app.sync?.conflicts[$0.progressID] }
        VStack(alignment: .leading, spacing: 16) {
            Text("Two reading positions").font(Fonts.serif(24, bold: true)).foregroundStyle(pal.accent)
            Text("\(record.title) moved on another device while this Mac had its own place. Nothing has been overwritten. Choose where to continue.")
                .font(Fonts.ui(13)).fixedSize(horizontal: false, vertical: true)
            if let c {
                choice("This Mac", c.minePercentage, keepMine: true)
                if let theirs = c.theirs, Position.isSanguine(theirs) {
                    choice(c.theirsDevice.map { "Other device (\($0))" } ?? "Other device", c.theirsPercentage ?? 0, keepMine: false)
                } else if c.theirs != nil {
                    Text("The other position uses another reader's format and cannot be opened here.").font(Fonts.ui(12)).foregroundStyle(pal.muted)
                }
            }
            HStack { Spacer(); Button("Not now") { app.choosing = nil }.buttonStyle(.plain).underline() }
        }
        .padding(24)
        .frame(width: 440)
        .background(pal.paper)
        .foregroundStyle(pal.ink)
    }

    private func choice(_ label: String, _ pct: Double, keepMine: Bool) -> some View {
        Button { app.resolve(record, keepMine: keepMine) } label: {
            HStack {
                Text(label).font(Fonts.ui(14, bold: true))
                Spacer()
                Text(String(format: "%.1f%%", pct * 100)).font(Fonts.mono(13))
                Image(systemName: "arrow.right")
            }
            .padding(.horizontal, 14).frame(height: 46)
            .overlay(RoundedRectangle(cornerRadius: pal.radius).stroke(pal.ink, lineWidth: pal.rule))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
