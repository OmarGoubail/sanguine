import SwiftUI
import SanguineCore

struct ReaderView: View {
    @ObservedObject var model: ReaderModel
    @EnvironmentObject var app: AppModel
    @Environment(\.palette) var pal
    @Environment(\.displayScale) var displayScale

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                pal.paper.ignoresSafeArea()
                VStack(spacing: 0) {
                    topStrip
                    Spacer(minLength: 0)
                    pages
                    Spacer(minLength: 0)
                    bottomStrip
                }
                if model.chrome { chromeBar }
                if let sel = model.selection { selectionMenu(sel, in: geo.size) }
                if let h = model.picked { highlightMenu(h, in: geo.size) }
                if model.returnTo != nil && model.note == nil { returnBar }
                if let n = model.note { noteCard(n, in: geo.size) }
                if model.panel == "appearance" { AppearancePanel(model: model).transition(.move(edge: .trailing)) }
                if model.panel == "contents" { ContentsPanel(model: model).transition(.move(edge: .trailing)) }
                if model.panel == "highlights" { HighlightsPanel(model: model).transition(.move(edge: .trailing)) }
                if let msg = model.unresolved { banner(msg, actions: [("Start from the beginning", { model.restart(at: "") }), ("Library", { app.closeReader() })]) }
                if let r = model.remote { banner("Another device chose \(Int(((r.percentage ?? 0) * 100).rounded()))%\(r.device.map { " on \($0)" } ?? "").", actions: [("Go there", { model.acceptRemote() }), ("Stay here", { model.dismissRemote() })]) }
                if let f = model.failure { banner(f, actions: [("Try again", { model.restart(at: model.left?.progress ?? (model.record.progress ?? "")) }), ("Library", { app.closeReader() })]) }
            }
            .onAppear { model.layout(size: geo.size, scale: displayScale) }
            .onChange(of: geo.size) { _, s in model.layout(size: s, scale: displayScale) }
            .onChange(of: displayScale) { _, sc in model.layout(size: geo.size, scale: sc) }
        }
        .foregroundStyle(pal.ink)
        .animation(.easeOut(duration: 0.12), value: model.note)
        .animation(.easeOut(duration: 0.16), value: model.panel)
    }

    private var topStrip: some View {
        HStack {
            Text(model.chrome ? "" : "Esc  Library").font(Fonts.mono(11)).foregroundStyle(pal.muted)
            Spacer()
            Text(model.record.title).font(Fonts.mono(12, bold: true)).textCase(.uppercase).tracking(1).lineLimit(1)
            Spacer()
            Text(model.loading ? "Opening…" : "← →  + −  T  C  H").font(Fonts.mono(11)).foregroundStyle(pal.muted)
        }
        .padding(.horizontal, PageGeometry.side)
        .frame(height: PageGeometry.topStrip)
    }

    private var bottomStrip: some View {
        HStack(spacing: 12) {
            Text(model.left.map { "Section \($0.spine + 1)" } ?? "").font(Fonts.mono(12))
            ZStack(alignment: .leading) {
                Rectangle().fill(pal.press).frame(height: 3)
                GeometryReader { g in Rectangle().fill(pal.accent).frame(width: g.size.width * (model.left?.percentage ?? 0), height: 3) }.frame(height: 3)
            }
            Text(model.percentLabel).font(Fonts.mono(12)).frame(minWidth: 40, alignment: .trailing)
        }
        .padding(.horizontal, PageGeometry.side)
        .frame(height: PageGeometry.bottomStrip)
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
            let total = g.twoUp ? g.pageWidth * 2 + PageGeometry.gap : g.pageWidth
            let x = (onRight ? g.pageWidth + PageGeometry.gap : 0) + v.location.x
            model.click(at: v.location, onRight: onRight, fraction: Double(x / total))
        })
        .accessibilityLabel(onRight ? (model.right?.text ?? "") : (model.left?.text ?? ""))
    }

    /// Highlights and the live selection, drawn over the engine's page from its cell rectangles.
    private func overlay(onRight: Bool) -> some View {
        let _ = app.highlightsVersion
        let marks: [(CGRect, Color)] = model.highlights(onRight: onRight).flatMap { h -> [(CGRect, Color)] in
            guard let a = h.startPoint, let b = h.endPoint else { return [] }
            return model.rects(lo: a.offset, hi: b.offset, onRight: onRight).map { ($0, InkTheme.highlight(h.color)) }
        }
        let sel: [CGRect] = model.selection.flatMap { $0.onRight == onRight ? model.rects(lo: $0.lo, hi: $0.hi, onRight: onRight) : nil } ?? []
        let ink = pal.accent
        return Canvas { ctx, _ in
            for (r, c) in marks { ctx.fill(Path(r.insetBy(dx: -1, dy: 0)), with: .color(c.opacity(pal.isDark ? 0.45 : 0.38))) }
            for r in sel { ctx.fill(Path(r.insetBy(dx: -1, dy: 0)), with: .color(ink.opacity(0.28))) }
        }
        .allowsHitTesting(false)
    }

    /// Where a rectangle of a page sits in the window.
    private func pageOrigin(onRight: Bool, in size: CGSize) -> CGPoint {
        let g = model.geometry ?? PageGeometry(pageWidth: 400, pageHeight: 600, twoUp: false, scale: 2)
        let spreadW = g.twoUp ? g.pageWidth * 2 + PageGeometry.gap : g.pageWidth
        return CGPoint(x: (size.width - spreadW) / 2 + (onRight ? g.pageWidth + PageGeometry.gap : 0),
                       y: PageGeometry.topStrip + (size.height - PageGeometry.topStrip - PageGeometry.bottomStrip - g.pageHeight) / 2)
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

    private var returnBar: some View {
        VStack {
            Spacer()
            HStack(spacing: 14) {
                Button { model.returnToPassage() } label: {
                    HStack(spacing: 8) { Image(systemName: "arrow.uturn.backward"); Text("Return to passage") }
                        .font(Fonts.ui(14, bold: true))
                }
                .buttonStyle(.plain)
                Rectangle().fill(pal.paper.opacity(0.5)).frame(width: 1, height: 20)
                Button { model.dismissReturn() } label: { Image(systemName: "xmark").font(.system(size: 12, weight: .bold)) }
                    .buttonStyle(.plain).accessibilityLabel("Stay here")
            }
            .padding(.horizontal, 18).frame(height: 44)
            .foregroundStyle(pal.paper)
            .background(pal.accent, in: RoundedRectangle(cornerRadius: pal.radius))
            .padding(.bottom, PageGeometry.bottomStrip + 12)
        }
    }

    private var chromeBar: some View {
        HStack(spacing: 0) {
            Button { app.closeReader() } label: { Label("Library", systemImage: "chevron.left").font(Fonts.ui(14, bold: true)).padding(.horizontal, 18) }
            Spacer()
            Text(model.record.author).font(Fonts.ui(13)).foregroundStyle(pal.muted)
            Spacer()
            chromeTab("contents", "list.bullet.indent", "Contents")
            chromeTab("highlights", "highlighter", "Highlights")
            Button { model.panel = model.panel == "appearance" ? nil : "appearance" } label: {
                Text("Aa").font(Fonts.serif(18, bold: true)).frame(width: 60, height: 52)
            }
            .background(model.panel == "appearance" ? pal.accent : .clear)
            .foregroundStyle(model.panel == "appearance" ? pal.paper : pal.ink)
            .overlay(alignment: .leading) { Rectangle().fill(pal.ink).frame(width: 1) }
        }
        .buttonStyle(.plain)
        .frame(height: 52)
        .background(pal.paper)
        .overlay(alignment: .bottom) { Rectangle().fill(pal.ink).frame(height: pal.rule) }
    }

    private func chromeTab(_ key: String, _ icon: String, _ label: String) -> some View {
        let on = model.panel == key
        return Button { model.panel = on ? nil : key; if key == "contents" { model.loadContents() } } label: {
            HStack(spacing: 8) { Image(systemName: icon); Text(label).font(Fonts.ui(13, bold: true)) }
                .padding(.horizontal, 16).frame(height: 52)
        }
        .buttonStyle(.plain)
        .background(on ? pal.accent : .clear)
        .foregroundStyle(on ? pal.paper : pal.ink)
        .overlay(alignment: .leading) { Rectangle().fill(pal.ink).frame(width: 1) }
    }

    private func noteCard(_ n: NoteCard, in size: CGSize) -> some View {
        let g = model.geometry ?? PageGeometry(pageWidth: 400, pageHeight: 600, twoUp: false, scale: 2)
        let spreadW = g.twoUp ? g.pageWidth * 2 + PageGeometry.gap : g.pageWidth
        let originX = (size.width - spreadW) / 2 + (n.onRight ? g.pageWidth + PageGeometry.gap : 0)
        let originY = PageGeometry.topStrip + (size.height - PageGeometry.topStrip - PageGeometry.bottomStrip - g.pageHeight) / 2
        let w = min(420, g.pageWidth)
        let cx = originX + n.point.x
        let left = min(max(cx - w / 2, originX), originX + g.pageWidth - w)
        let above = n.point.y > g.pageHeight * 0.45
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
        .offset(x: left, y: above ? -(size.height - (originY + n.point.y - 18)) : originY + n.point.y + 18)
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
            .padding(.bottom, PageGeometry.bottomStrip + 14)
            .frame(maxWidth: 760)
        }
    }
}

/// Ink's right-side appearance panel on desktop.
struct AppearancePanel: View {
    @ObservedObject var model: ReaderModel
    @EnvironmentObject var app: AppModel
    @Environment(\.palette) var pal

    var body: some View {
        HStack(spacing: 0) {
            Spacer()
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Appearance").font(Fonts.serif(22, bold: true)).foregroundStyle(pal.accent)
                    Spacer()
                    Button("Done") { model.panel = nil }.buttonStyle(.plain).font(Fonts.ui(13, bold: true))
                }
                .frame(height: 54)
                ThemeGrid().padding(.bottom, 15)
                Rectangle().fill(pal.ink).frame(height: 1)
                row("Size") {
                    HStack(spacing: 10) {
                        square("−") { model.changeSize(-1) }
                        Text("\(Int(app.typeSize)) pt").font(Fonts.mono(13)).frame(width: 56)
                        square("+") { model.changeSize(1) }
                    }
                }
                row("Pages") { options(["Auto", "Single", "Spread"], app.pagesMode) { app.pagesMode = $0; model.relayout() } }
                row("Contrast") { options(["Soft", "Full"], app.softContrast ? "Soft" : "Full") { app.softContrast = $0 == "Soft"; model.retint() } }
                row("Rules") { options(["Fine", "Bold"], app.fineRules ? "Fine" : "Bold") { app.fineRules = $0 == "Fine" } }
                row("Corners") { options(["Sharp", "Soft"], app.roundedCorners ? "Soft" : "Sharp") { app.roundedCorners = $0 == "Soft" } }
                HStack {
                    Button("Restore defaults") {
                        app.themeName = "Blood"; app.softContrast = false; app.fineRules = false; app.roundedCorners = true
                        app.pagesMode = "Auto"
                        if app.typeSize != 20 { app.typeSize = 20 }
                        model.relayout()
                    }
                    .buttonStyle(.plain).underline()
                    Spacer()
                    Text("\(app.themeName) · Literata · \(Int(app.typeSize)) pt")
                }
                .font(Fonts.mono(12))
                .frame(height: 46)
                Spacer()
            }
            .padding(.horizontal, 22)
            .padding(.top, 60)
            .frame(width: 380)
            .background(pal.paper)
            .overlay(alignment: .leading) { Rectangle().fill(pal.ink).frame(width: pal.rule) }
        }
    }

    private func row<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack {
            Text(label).font(Fonts.ui(13, bold: true)).frame(width: 80, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
        .frame(minHeight: 58)
    }

    private func square(_ s: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(s).font(Fonts.ui(18, bold: true)).frame(width: 40, height: 40) }
            .buttonStyle(.plain)
            .overlay(RoundedRectangle(cornerRadius: pal.radius).stroke(pal.ink, lineWidth: pal.rule))
    }

    private func options(_ values: [String], _ current: String, _ set: @escaping (String) -> Void) -> some View {
        HStack(spacing: 0) {
            ForEach(values, id: \.self) { v in
                Button { set(v) } label: {
                    Text(v).font(Fonts.ui(13, bold: true)).frame(minWidth: 64, minHeight: 40)
                        .background(v == current ? pal.accent : .clear)
                        .foregroundStyle(v == current ? pal.paper : pal.ink)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(v == current ? .isSelected : [])
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: pal.radius))
        .overlay(RoundedRectangle(cornerRadius: pal.radius).stroke(pal.ink, lineWidth: pal.rule))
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
