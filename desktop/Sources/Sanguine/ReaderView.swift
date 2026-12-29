import SwiftUI
import SanguineCore

/// Ink's desktop reader: a header, an optional sidebar beside the page, the page area and a footer. Quiet hides
/// the header and footer; the sidebar is a separate choice. Both belong to this Mac.
struct ReaderView: View {
    @ObservedObject var model: ReaderModel
    @EnvironmentObject var app: AppModel
    @Environment(\.palette) var pal
    @Environment(\.displayScale) var displayScale

    static let headerHeight: CGFloat = 44
    static let footerHeight: CGFloat = 40
    static let sidebarWidth: CGFloat = 282

    var body: some View {
        GeometryReader { win in
            VStack(spacing: 0) {
                if !model.quiet { header }
                HStack(spacing: 0) {
                    if model.sidebarOn && !model.narrow {
                        ReaderSidebar(model: model).frame(width: Self.sidebarWidth)
                        Rectangle().fill(pal.ink).frame(width: pal.rule)
                    }
                    pageArea
                }
                if !model.quiet {
                    ReaderFooter(model: model).overlay(alignment: .top) { Rectangle().fill(pal.ink).frame(height: pal.rule) }
                }
            }
            .overlay(alignment: .top) {
                if model.quiet && model.chrome { header.shadow(color: .black.opacity(0.15), radius: 6, y: 3).transition(.opacity) }
            }
            .onAppear { model.setWindow(width: win.size.width) }
            .onChange(of: win.size.width) { _, w in model.setWindow(width: w) }
            .onChange(of: model.contents) { _, _ in model.shareHeadings() }
            .onChange(of: model.contentsAt) { _, _ in model.shareHeadings() }
        }
        .background(pal.paper.ignoresSafeArea())
        .foregroundStyle(pal.ink)
        .onContinuousHover { phase in
            guard model.quiet else { return }
            if case .active(let p) = phase {
                let near = p.y < Self.headerHeight + 4
                if near != model.chrome { model.chrome = near }
            }
        }
        .animation(.easeOut(duration: 0.12), value: model.note)
        .animation(.easeOut(duration: 0.16), value: model.panel)
        .animation(.easeOut(duration: 0.12), value: model.chrome)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 2) {
            headerButton("← Library", help: "Library (Esc)") { app.closeReader() }
            separator
            headerButton("Contents", pressed: model.sidebarOn && app.settings.sideTab == "contents", help: "Contents (C)") { model.setSidebar("contents") }
            headerButton("Highlights", pressed: model.sidebarOn && app.settings.sideTab == "highlights", help: "Highlights (H)") { model.setSidebar("highlights") }
            headerButton("Search", pressed: model.sidebarOn && app.settings.sideTab == "search", help: "Search this book (⌘F or /)") { model.setSidebar("search") }
            separator
            headerButton("Thought", help: "A private journal thought about this chapter (J). No page moves.") { model.composeThought() }
            // The author gives way before the title does.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    Text(model.record.title).font(Fonts.serif(15, bold: true))
                    if !model.record.author.isEmpty { Text("· \(model.record.author)").font(Fonts.ui(13)).foregroundStyle(pal.muted) }
                }
                Text(model.record.title).font(Fonts.serif(15, bold: true))
            }
            .lineLimit(1).truncationMode(.tail)
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
            Button { model.openAa() } label: {
                Text("Aa").font(Fonts.serif(15, bold: true)).padding(.horizontal, 13).frame(minHeight: Self.headerHeight - 4)
            }
            .buttonStyle(PressedStyle(pressed: model.panel == "appearance", pal: pal))
            .help("Appearance (T)").accessibilityLabel("Appearance")
            separator
            headerButton("Sidebar", pressed: model.sidebarOn, help: "Sidebar (S)") { model.setSidebar() }
            headerButton("Quiet", pressed: model.quiet, help: "Quiet: hide header and footer (Q)") { model.toggleQuiet() }
        }
        .padding(.horizontal, 8)
        .frame(height: Self.headerHeight)
        .background(pal.paper)
        .overlay(alignment: .bottom) { Rectangle().fill(pal.ink).frame(height: pal.rule) }
    }

    private var separator: some View { Rectangle().fill(pal.ink.opacity(0.25)).frame(width: 1, height: 20).padding(.horizontal, 4) }

    private func headerButton(_ label: String, pressed: Bool = false, help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(Fonts.ui(12, bold: true)).padding(.horizontal, 13).frame(minHeight: Self.headerHeight - 4)
        }
        .buttonStyle(PressedStyle(pressed: pressed, pal: pal))
        .help(help)
        .accessibilityAddTraits(pressed ? .isSelected : [])
    }

    // MARK: Page area

    private var pageArea: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                pal.paper
                if model.geometry?.scroll == true {
                    ColumnView(model: model, palette: pal).frame(width: geo.size.width, height: geo.size.height)
                } else {
                    pages.frame(width: geo.size.width, height: geo.size.height)
                }
                if let sel = model.selection { selectionMenu(sel, in: geo.size) }
                if let h = model.picked { highlightMenu(h, in: geo.size) }
                if let rp = model.returnPoint, model.note == nil { returnBar(rp).frame(width: geo.size.width, height: geo.size.height) }
                if let n = model.note { noteCard(n, in: geo.size) }
                if let msg = model.unresolved { banner(msg, actions: [("Start from the beginning", { model.restart(at: "") }), ("Library", { app.closeReader() })]).frame(width: geo.size.width, height: geo.size.height) }
                if let r = model.remote { banner("Another device chose \(Int(((r.percentage ?? 0) * 100).rounded()))%\(r.device.map { " on \($0)" } ?? "").", actions: [("Go there", { model.acceptRemote() }), ("Stay here", { model.dismissRemote() })]).frame(width: geo.size.width, height: geo.size.height) }
                if let f = model.failure { banner(f, actions: [("Try again", { model.restart(at: model.left?.progress ?? (model.record.progress ?? "")) }), ("Library", { app.closeReader() })]).frame(width: geo.size.width, height: geo.size.height) }
                if model.sidebarOn && model.narrow {
                    pal.ink.opacity(0.18).onTapGesture { model.sideOverlay = false }
                    HStack(spacing: 0) {
                        ReaderSidebar(model: model).frame(width: Self.sidebarWidth)
                        Rectangle().fill(pal.ink).frame(width: pal.rule)
                    }
                    .background(pal.paper)
                    .shadow(color: .black.opacity(0.2), radius: 14, x: 6)
                    .transition(.move(edge: .leading))
                }
                if model.panel == "appearance" {
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        AppearancePanel(model: model).frame(width: 372)
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                    .transition(.move(edge: .trailing))
                }
            }
            .clipped()
            .onAppear { model.layout(area: geo.size, scale: displayScale) }
            .onChange(of: geo.size) { _, s in model.layout(area: s, scale: displayScale) }
            .onChange(of: displayScale) { _, sc in model.layout(area: geo.size, scale: sc) }
        }
    }

    @ViewBuilder private var pages: some View {
        if let g = model.geometry {
            HStack(spacing: PageGeometry.gap) {
                page(model.leftImage, g, onRight: false)
                if g.twoUp { page(model.rightImage, g, onRight: true) }
            }
        } else {
            Color.clear
        }
    }

    private func page(_ image: CGImage?, _ g: PageGeometry, onRight: Bool) -> some View {
        ZStack(alignment: .topLeading) {
            if let image {
                Image(decorative: image, scale: g.scale).resizable().interpolation(.high)
            }
            overlay(onRight: onRight)
        }
        .frame(width: g.pageWidth, height: g.pageHeight)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { v in
            if hypot(v.translation.width, v.translation.height) > 5 {
                model.drag(from: v.startLocation, to: v.location, onRight: onRight)
            }
        }.onEnded { v in
            if hypot(v.translation.width, v.translation.height) > 5 { return }
            let x = (onRight ? g.pageWidth + PageGeometry.gap : 0) + v.location.x
            model.click(at: v.location, onRight: onRight, fraction: Double(x / g.spreadWidth))
        })
        // The engine draws the page as pixels; its text reaches VoiceOver as the page's static text.
        .accessibilityRepresentation {
            Text(onRight ? (model.right?.text ?? "") : (model.left?.text ?? ""))
                .accessibilityHint(onRight ? "Right page" : (g.twoUp ? "Left page" : "Page"))
        }
    }

    /// Highlights and the live selection, drawn over the engine's page from its cell rectangles.
    private func overlay(onRight: Bool) -> some View {
        let _ = app.highlightsVersion
        let marks: [(CGRect, Color)] = model.highlights(onRight: onRight).flatMap { h -> [(CGRect, Color)] in
            guard let a = h.startPoint, let b = h.endPoint else { return [] }
            return model.rects(lo: a.offset, hi: b.offset, onRight: onRight).map { ($0, InkTheme.highlight(h.color)) }
        }
        let sel: [CGRect] = model.selection.flatMap { $0.onRight == onRight ? model.rects(lo: $0.lo, hi: $0.hi, onRight: onRight) : nil } ?? []
        // The opened search result: only on a page of the same chapter text.
        let found: [CGRect] = model.hit.flatMap { h in
            guard let p = model.page(onRight: onRight), p.spine == h.spine, p.chapterHash == h.chapterHash else { return nil }
            return model.rects(lo: h.start, hi: h.end, onRight: onRight)
        } ?? []
        let ink = pal.accent
        return Canvas { ctx, _ in
            for (r, c) in marks { ctx.fill(Path(r.insetBy(dx: -1, dy: 0)), with: .color(c.opacity(pal.isDark ? 0.45 : 0.38))) }
            for r in sel { ctx.fill(Path(r.insetBy(dx: -1, dy: 0)), with: .color(ink.opacity(0.28))) }
            for r in found {
                let box = Path(r.insetBy(dx: -2, dy: 1))
                ctx.fill(box, with: .color(ink.opacity(0.16)))
                ctx.stroke(box, with: .color(ink), lineWidth: 1.5)
            }
        }
        .allowsHitTesting(false)
    }

    /// Where a page sits in the page area.
    private func pageOrigin(onRight: Bool, in size: CGSize) -> CGPoint {
        let g = model.geometry ?? .placeholder
        return CGPoint(x: (size.width - g.spreadWidth) / 2 + (onRight ? g.pageWidth + PageGeometry.gap : 0),
                       y: g.scroll ? 0 : (size.height - g.pageHeight) / 2)
    }

    static let returnHeight: CGFloat = 34

    /// One way back to the passage before the last jump: a paper strip on the footer, as Studio's Back row. It sits
    /// in the blank space below the page, so showing it never lays the page out again.
    private func returnBar(_ rp: ReturnPoint) -> some View {
        VStack(spacing: 0) {
            Spacer()
            HStack(spacing: 8) {
                Button { model.returnToPassage() } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("↩").font(Fonts.ui(14)).accessibilityHidden(true)
                        // Before a book's first located heading there is no name to give, as on iOS and Android.
                        (rp.label.isEmpty ? Text("Return") : Text("Return to ") + Text(rp.label).bold()).font(Fonts.ui(14)).lineLimit(1).layoutPriority(1)
                        if !rp.excerpt.isEmpty {
                            Text(rp.excerpt).font(Fonts.serif(14).italic()).foregroundStyle(pal.muted).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Text("⌫").font(Fonts.ui(12)).foregroundStyle(pal.muted)
                            .padding(.horizontal, 5).overlay(Rectangle().stroke(pal.muted, lineWidth: 1))
                    }
                    .frame(minHeight: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Return (⌫)")
                .accessibilityLabel((rp.label.isEmpty ? "Return" : "Return to \(rp.label)") + ": \(rp.excerpt)")
                Button { model.dismissReturn() } label: { Text("×").font(Fonts.ui(16)).frame(width: 28, height: 28).contentShape(Rectangle()) }
                    .buttonStyle(.plain).help("Stay here").accessibilityLabel("Stay here")
            }
            .padding(.leading, 14).padding(.trailing, 8)
            .frame(height: Self.returnHeight)
            .foregroundStyle(pal.ink)
            .background(pal.paper)
            .overlay(alignment: .top) { Rectangle().fill(pal.ink.opacity(0.25)).frame(height: 1) }
        }
    }

    /// A floating bar above the first line of a range, or below it near the top of the page.
    private func floatingBar<C: View>(lo: Int, hi: Int, onRight: Bool, in size: CGSize, @ViewBuilder _ content: () -> C) -> some View {
        let rects = model.rects(lo: lo, hi: hi, onRight: onRight)
        let o = pageOrigin(onRight: onRight, in: size)
        let first = rects.first ?? CGRect(x: 40, y: 80, width: 10, height: 10)
        let last = rects.last ?? first
        let above = first.minY > 70
        let y = above ? o.y + first.minY - 58 : o.y + last.maxY + 10
        let x = min(max(o.x + first.minX - 20, 12), size.width - 380)
        return HStack(spacing: 10) { content() }
            .padding(.horizontal, 12).frame(height: 46)
            .background(pal.paper)
            .clipShape(RoundedRectangle(cornerRadius: pal.radius))
            .overlay(RoundedRectangle(cornerRadius: pal.radius).stroke(pal.ink, lineWidth: pal.rule))
            .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
            .fixedSize()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .offset(x: x, y: y)
            .transition(.opacity)
    }

    private func swatches(_ current: String?, _ pick: @escaping (String) -> Void) -> some View {
        ForEach(Highlight.colors, id: \.self) { c in
            Button { pick(c) } label: {
                Circle().fill(InkTheme.highlight(c)).frame(width: 22, height: 22)
                    .overlay(Circle().stroke(pal.ink, lineWidth: c == current ? 2.5 : 1))
            }
            .buttonStyle(.plain).accessibilityLabel("\(c) highlight")
        }
    }

    private func selectionMenu(_ sel: ReaderModel.Selection, in size: CGSize) -> some View {
        floatingBar(lo: sel.lo, hi: sel.hi, onRight: sel.onRight, in: size) {
            Text("Highlight").font(Fonts.mono(11, bold: true)).textCase(.uppercase).foregroundStyle(pal.accent)
            swatches(nil) { model.saveSelection(color: $0) }
            Rectangle().fill(pal.ink).frame(width: 1, height: 24)
            Button("Copy") { model.copySelection() }.buttonStyle(.plain).font(Fonts.ui(13, bold: true))
            Button { model.selection = nil } label: { Image(systemName: "xmark").font(.system(size: 12, weight: .bold)) }
                .buttonStyle(.plain).accessibilityLabel("Cancel selection")
        }
    }

    private func highlightMenu(_ h: Highlight, in size: CGSize) -> some View {
        let onRight = !model.highlights(onRight: false).contains { $0.id == h.id }
        return floatingBar(lo: h.startPoint?.offset ?? 0, hi: h.endPoint?.offset ?? 0, onRight: onRight, in: size) {
            swatches(h.color) { model.recolor(h, $0) }
            Rectangle().fill(pal.ink).frame(width: 1, height: 24)
            Button("Remove") { model.removePicked() }.buttonStyle(.plain).font(Fonts.ui(13, bold: true)).foregroundStyle(pal.accent)
            Button { model.picked = nil } label: { Image(systemName: "xmark").font(.system(size: 12, weight: .bold)) }
                .buttonStyle(.plain).accessibilityLabel("Close")
        }
    }

    private func noteCard(_ n: NoteCard, in size: CGSize) -> some View {
        let g = model.geometry ?? .placeholder
        let o = pageOrigin(onRight: n.onRight, in: size)
        let w = min(420, g.pageWidth)
        // In Scroll the clicked page has moved under the view, so the note opens near the top of the column.
        let point = g.scroll ? CGPoint(x: g.pageWidth / 2, y: 24) : n.point
        let originX = o.x, originY = g.scroll ? 0 : o.y
        let cx = originX + point.x
        let left = min(max(cx - w / 2, originX), originX + g.pageWidth - w)
        let above = !g.scroll && point.y > g.pageHeight * 0.45
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Note").font(Fonts.mono(12, bold: true)).textCase(.uppercase).tracking(1).foregroundStyle(pal.accent)
                Spacer()
                if n.link {
                    Button { model.followNote() } label: {
                        HStack(spacing: 6) { Image(systemName: "arrow.turn.down.right"); Text("Go to note") }
                            .font(Fonts.ui(13, bold: true)).padding(.horizontal, 10).frame(height: 36)
                    }
                    .buttonStyle(.plain)
                }
                Button { model.note = nil } label: { Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).frame(width: 36, height: 36) }
                    .buttonStyle(.plain).accessibilityLabel("Close note")
            }
            .padding(.leading, 14)
            .overlay(alignment: .bottom) { Rectangle().fill(pal.ink).frame(height: 1) }
            ScrollView {
                Text(n.text).font(Fonts.serif(15)).lineSpacing(4).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }
            .frame(maxHeight: min(260, g.pageHeight * 0.45))
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: w)
        .background(pal.paper)
        .clipShape(RoundedRectangle(cornerRadius: pal.radius))
        .overlay(RoundedRectangle(cornerRadius: pal.radius).stroke(pal.ink, lineWidth: pal.rule))
        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: above ? .bottomLeading : .topLeading)
        .offset(x: left, y: above ? -(size.height - (originY + point.y - 18)) : originY + point.y + 18)
        .transition(.scale(scale: 0.96).combined(with: .opacity))
        .accessibilityAddTraits(.isModal)
    }

    private func banner(_ text: String, actions: [(String, () -> Void)]) -> some View {
        VStack {
            Spacer()
            HStack(spacing: 18) {
                Text(text).font(Fonts.ui(13)).fixedSize(horizontal: false, vertical: true)
                ForEach(actions.indices, id: \.self) { i in
                    Button(actions[i].0, action: actions[i].1).buttonStyle(.plain).font(Fonts.ui(13, bold: true)).underline()
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            .foregroundStyle(pal.paper)
            .background(pal.ink, in: RoundedRectangle(cornerRadius: pal.radius))
            .padding(.bottom, 14)
            .frame(maxWidth: 760)
        }
    }
}


/// A square header or segment button that fills with ink when pressed or chosen.
struct PressedStyle: ButtonStyle {
    let pressed: Bool
    let pal: Palette

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(pressed ? pal.paper : pal.ink)
            .background(pressed ? pal.ink : (configuration.isPressed ? pal.press : Color.clear))
            .contentShape(Rectangle())
    }
}

/// The sidebar beside the page: Contents and Highlights. It stays open while the reader turns pages.
struct ReaderSidebar: View {
    @ObservedObject var model: ReaderModel
    @EnvironmentObject var app: AppModel
    @Environment(\.palette) var pal

    /// The lists the sidebar offers. Search adds its tab here.
    static let tabs = [("contents", "Contents"), ("highlights", "Highlights"), ("search", "Search")]

    var body: some View {
        let tab = Self.tabs.contains { $0.0 == app.settings.sideTab } ? app.settings.sideTab : "contents"
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(Self.tabs, id: \.0) { key, label in
                    Button { model.setSidebar(key) } label: {
                        Text(label).font(Fonts.ui(12, bold: true)).frame(maxWidth: .infinity, minHeight: 38)
                    }
                    .buttonStyle(PressedStyle(pressed: tab == key, pal: pal))
                    .accessibilityAddTraits(tab == key ? .isSelected : [])
                }
            }
            .overlay(alignment: .bottom) { Rectangle().fill(pal.ink).frame(height: pal.rule) }
            Group {
                switch tab {
                case "highlights": HighlightsPanel(model: model)
                case "search": SearchPanel(model: model)
                default: ContentsPanel(model: model)
                }
            }
            .environment(\.sidebarEmbedded, true)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipped()
        }
        .background(pal.paper)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sidebar")
    }
}

/// Ink's Appearance panel. Every change shows on the page at once and is saved only by Done. Cancel puts back
/// everything as it was when the panel opened. Each row names whose setting it changes.
struct AppearancePanel: View {
    @ObservedObject var model: ReaderModel
    @EnvironmentObject var app: AppModel
    @Environment(\.palette) var pal

    var body: some View {
        let t = model.type
        let g = model.geometry
        let ownCount = model.ownSettings
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Appearance · T").font(Fonts.mono(11)).textCase(.uppercase).foregroundStyle(pal.muted)
                Text(model.record.title).font(Fonts.serif(21, bold: true)).foregroundStyle(pal.accent).lineLimit(2)
                Text(ownCount > 0 ? "This book has its own type settings (\(ownCount)). Other books are not affected." : "This book follows your default type settings.")
                    .font(Fonts.ui(12)).foregroundStyle(pal.muted)
            }
            .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 10)
            .overlay(alignment: .bottom) { Rectangle().fill(pal.ink.opacity(0.25)).frame(height: 1) }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    group("Page")
                    row("Flow", scope: "This book", own: own(\.flow),
                        help: t.flow == "Flip" ? "Flip: whole pages. ← → and Space turn them." : "Scroll: one long column. Space moves one screen.") {
                        segment(["Flip", "Scroll"], t.flow) { v in model.setType { $0.flow = v } }
                    }
                    row("Columns", scope: "This book", own: own(\.columns), disabled: t.flow == "Scroll",
                        help: t.flow == "Scroll" ? "" : g?.blocked == true ? "" : t.columns == "Auto" ? "Two when the page fits about 45 letters per column. Now: \(g?.twoUp == true ? "two" : "one")." : t.columns == "Two" ? "Facing pages, like an open book." : "One page, centred.",
                        why: t.flow == "Scroll" ? "Scroll always shows one column. Your choice is kept for Flip." : g?.blocked == true ? "Two · needs a wider window, showing one. Your choice is kept." : "") {
                        segment(["Auto", "One", "Two"], t.columns, blocked: g?.blocked == true) { v in model.setType { $0.columns = v } }
                    }
                    group("Type")
                    row("Text size", scope: "This book", own: own(\.size)) {
                        HStack(spacing: 0) {
                            square("−", "Smaller") { model.changeSize(-1) }
                            Text("\(Int(t.size))").font(Fonts.mono(13)).frame(width: 44, height: 32)
                                .overlay(Rectangle().stroke(pal.ink, lineWidth: 1))
                            square("+", "Larger") { model.changeSize(1) }
                        }
                        Text(t.size == app.settings.type.size ? "default" : "default \(Int(app.settings.type.size))").font(Fonts.ui(12)).foregroundStyle(pal.muted)
                    }
                    if app.hasSans {
                        row("Font", scope: "This book", own: own(\.family)) {
                            segment(BookType.families.map(\.1), t.familyName) { name in
                                if let f = BookType.families.first(where: { $0.1 == name })?.0 { model.setType { $0.family = f } }
                            }
                        }
                    }
                    row("Line spacing", scope: "This book", own: own(\.spacing)) {
                        segment(["Tight", "Normal", "Loose"], t.spacing) { v in model.setType { $0.spacing = v } }
                    }
                    row("Margins", scope: "This book", own: own(\.margins), help: "Wider margins give shorter lines.") {
                        segment(["Narrow", "Normal", "Wide"], t.margins) { v in model.setType { $0.margins = v } }
                    }
                    row("Alignment", scope: "This book", own: own(\.align)) {
                        segment(["Left", "Justified"], t.align) { v in model.setType { $0.align = v } }
                    }
                    group("Look")
                    row("Theme", scope: "All books") {
                        HStack(spacing: 5) {
                            ForEach(InkTheme.all) { th in
                                Button { model.setTheme(th.name) } label: {
                                    Text("Aa").font(Fonts.serif(14, bold: true)).frame(width: 34, height: 32)
                                        .foregroundStyle((th.accent ?? th.ink).color)
                                        .background(th.paper.color)
                                        .overlay(Rectangle().stroke(pal.ink, lineWidth: app.themeName == th.name ? 3 : 1))
                                }
                                .buttonStyle(.plain)
                                .help(th.name)
                                .accessibilityLabel("\(th.name) theme")
                                .accessibilityAddTraits(app.themeName == th.name ? .isSelected : [])
                            }
                        }
                        Text(app.themeName).font(Fonts.ui(12)).foregroundStyle(pal.muted)
                    }
                    row("Contrast", scope: "All books", help: "Soft lightens the text a little.") {
                        segment(["Standard", "Soft"], app.softContrast ? "Soft" : "Standard") { v in model.setSoftContrast(v == "Soft") }
                    }
                    row("Rules", scope: "All books") {
                        segment(["Bold", "Fine"], app.fineRules ? "Fine" : "Bold") { v in app.fineRules = v == "Fine" }
                    }
                    row("Corners", scope: "All books") {
                        segment(["Square", "Soft"], app.roundedCorners ? "Soft" : "Square") { v in app.roundedCorners = v == "Soft" }
                        Spacer(minLength: 0)
                        Button("Reset appearance") { app.settings.resetLook(); model.retint() }
                            .buttonStyle(.plain).font(Fonts.ui(12)).underline()
                            .help("Theme, contrast, rules and corners go back to Ink's defaults")
                    }
                    group("Window")
                    row("Quiet", scope: "This device", help: "Hides the header and footer while you read. The top edge or M shows the header. Q switches it.") {
                        segment(["Off", "On"], model.quiet ? "On" : "Off") { v in if (v == "On") != model.quiet { model.toggleQuiet() } }
                    }
                    row("Sidebar", scope: "This device", help: model.narrow ? "This window is narrow, so the sidebar opens over the page. Your choice is kept." : "Contents and Highlights beside the page.") {
                        segment(["Shown", "Hidden"], app.settings.sidebar ? "Shown" : "Hidden") { v in
                            app.settings.sidebar = v == "Shown"
                            if model.narrow { model.sideOverlay = false }
                        }
                    }
                }
                .padding(.horizontal, 18).padding(.bottom, 10)
            }
            outcome
            footer
        }
        .background(pal.paper)
        .overlay(alignment: .leading) { Rectangle().fill(pal.ink).frame(width: pal.rule) }
        .shadow(color: .black.opacity(0.14), radius: 14, x: -6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Appearance")
    }

    private func own<V>(_ k: KeyPath<TypeOverride, V?>) -> Bool { app.settings.books[model.record.digest]?[keyPath: k] != nil }

    private var outcome: some View {
        let changes = model.aaEntry.map { model.changesSince($0) } ?? []
        let before = model.aaPagesBefore, now = model.geometry
        let pages: String = {
            guard let now else { return "" }
            if now.scroll { return "Scroll shows the book in one column." }
            guard let before, !before.scroll, before.twoUp != now.twoUp else { return now.twoUp ? "Two pages per spread." : "One page at a time." }
            return now.twoUp ? "Now two pages per spread." : "Now one page at a time."
        }()
        return VStack(alignment: .leading, spacing: 4) {
            if changes.isEmpty {
                Text("Changes show on the page as you make them.").foregroundStyle(pal.muted)
            } else {
                (Text("Changed: ").bold() + Text(changes.joined(separator: " · ")))
            }
            Text(pages)
            Text("The passage you were reading stays on screen. Esc keeps · Cancel reverts.").font(Fonts.ui(11)).foregroundStyle(pal.muted)
        }
        .font(Fonts.ui(12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18).padding(.vertical, 10)
        .background(pal.soft8)
        .overlay(alignment: .top) { Rectangle().fill(pal.ink.opacity(0.25)).frame(height: 1) }
        .accessibilityElement(children: .combine)
    }

    private var footer: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                action("Reset this book", enabled: model.ownSettings > 0, help: "Drop this book's own type settings") { model.resetBook() }
                action("Make default", help: "Use this book's type for all books that follow the default. Books with their own settings keep them.") { model.makeDefault() }
            }
            HStack(spacing: 6) {
                action("Cancel", help: "Put everything back as it was when you opened this panel") { model.closeAa(keep: false) }
                Button { model.closeAa(keep: true) } label: {
                    Text("Done").font(Fonts.ui(13, bold: true)).frame(maxWidth: .infinity, minHeight: 34)
                        .foregroundStyle(pal.paper).background(pal.accent)
                }
                .buttonStyle(.plain).help("Keep the changes (Esc)")
            }
        }
        .padding(.horizontal, 18).padding(.top, 10).padding(.bottom, 12)
        .overlay(alignment: .top) { Rectangle().fill(pal.ink).frame(height: pal.rule) }
    }

    private func action(_ label: String, enabled: Bool = true, help: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Text(label).font(Fonts.ui(12, bold: true)).frame(maxWidth: .infinity, minHeight: 34)
                .overlay(Rectangle().stroke(pal.ink, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .help(help)
    }

    private func group(_ title: String) -> some View {
        Text(title).font(Fonts.mono(11, bold: true)).textCase(.uppercase).tracking(1).foregroundStyle(pal.muted)
            .padding(.top, 14).padding(.bottom, 2)
    }

    private func row<C: View>(_ label: String, scope: String, own: Bool = false, disabled: Bool = false, help: String = "", why: String = "",
                              @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(label).font(Fonts.ui(13, bold: true))
                if own { Text("•").foregroundStyle(pal.accent).help("Differs from the default").accessibilityLabel("this book's own setting") }
                Spacer()
                Text(scope).font(Fonts.mono(10, bold: scope == "This book")).textCase(.uppercase)
                    .foregroundStyle(scope == "This book" ? pal.accent : pal.muted)
            }
            HStack(spacing: 8) { content() }
                .opacity(disabled ? 0.45 : 1)
                .disabled(disabled)
            if !help.isEmpty { Text(help).font(Fonts.ui(11.5)).foregroundStyle(pal.muted).fixedSize(horizontal: false, vertical: true) }
            if !why.isEmpty { Text(why).font(Fonts.ui(11.5)).foregroundStyle(pal.accent).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) { Rectangle().fill(pal.ink.opacity(0.15)).frame(height: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(label), \(scope)")
    }

    private func square(_ s: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(s).font(Fonts.ui(16, bold: true)).frame(width: 34, height: 32) }
            .buttonStyle(.plain)
            .overlay(Rectangle().stroke(pal.ink, lineWidth: 1))
            .accessibilityLabel(label)
    }

    private func segment(_ values: [String], _ current: String, blocked: Bool = false, _ set: @escaping (String) -> Void) -> some View {
        HStack(spacing: 0) {
            ForEach(values, id: \.self) { v in
                Button { set(v) } label: {
                    Text(v).font(Fonts.ui(12, bold: true)).padding(.horizontal, 10).frame(minWidth: 52, minHeight: 32)
                        .strikethrough(v == current && blocked)
                }
                .buttonStyle(PressedStyle(pressed: v == current, pal: pal))
                .accessibilityAddTraits(v == current ? .isSelected : [])
            }
        }
        .overlay(Rectangle().stroke(pal.ink, lineWidth: 1))
    }
}

struct ThemeGrid: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.palette) var pal

    var body: some View {
        let others = InkTheme.all.dropFirst()
        VStack(spacing: 9) {
            swatch(InkTheme.all[0]).frame(height: 44)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 9), count: 3), spacing: 9) {
                ForEach(Array(others)) { t in swatch(t).frame(height: 58) }
            }
        }
    }

    private func swatch(_ t: InkTheme) -> some View {
        let selected = app.themeName == t.name
        return Button {
            app.themeName = t.name
            app.reader?.retint()
        } label: {
            HStack(spacing: 12) {
                Text("Aa").font(Fonts.serif(22, bold: true)).tracking(-1.5)
                Text(t.name).font(Fonts.ui(12, bold: true))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(t.accent != nil ? t.paper.color : t.ink.color)
            .background((t.accent ?? t.paper).color)
        }
        .buttonStyle(.plain)
        .clipShape(RoundedRectangle(cornerRadius: pal.radius))
        .overlay(RoundedRectangle(cornerRadius: pal.radius).stroke(pal.ink, lineWidth: 1))
        .overlay(RoundedRectangle(cornerRadius: pal.radius + 2).stroke(selected ? pal.ink : .clear, lineWidth: 2).padding(-4))
        .accessibilityLabel("\(t.name) theme")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
