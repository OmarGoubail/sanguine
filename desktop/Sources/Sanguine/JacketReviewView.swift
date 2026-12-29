import AppKit
import SwiftUI
import SanguineCore

/// Jackets from agents, beside each book's original cover, in the reader's theme.
/// Waiting drafts get Accept or Skip; "Accept all" is the one solid action when more than one waits.
struct JacketReviewView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var agent: AgentReviewModel
    @Environment(\.palette) var pal

    private func list(_ f: String) -> [JacketDraft] {
        _ = agent.version
        return agent.jackets.drafts.filter {
            switch f {
            case "pending": return $0.status == "pending"
            case "accepted": return $0.status == "accepted"
            default: return $0.status == "skipped" || $0.status == "discarded"
            }
        }.sorted { $0.received > $1.received }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Agents send drawings. Sanguine sets the title, the author and the colours. The original cover stays with the book.")
                .font(Fonts.ui(15)).foregroundStyle(pal.muted).frame(maxWidth: 620, alignment: .leading).padding(.top, 22)
            if agent.hasLibrary {
                Segmented(options: [("library", "On the library"), ("local", "On this Mac")], selection: $agent.jacketSource).padding(.top, 16)
            }
            if agent.hasLibrary && agent.jacketSource == "library" { library } else { local }
        }
    }

    // MARK: Drafts on this Mac

    @ViewBuilder private var local: some View {
        let pending = list("pending")
        let shown = list(agent.jacketFilter)
        HStack(spacing: 18) {
            Segmented(options: [("pending", "Waiting \(pending.count)"), ("accepted", "Accepted \(list("accepted").count)"),
                                ("skipped", "Skipped \(list("skipped").count)")], selection: $agent.jacketFilter)
            Spacer()
            if agent.jacketFilter == "pending" && pending.count > 1 {
                SquareButton(title: "Accept all \(pending.count)", solid: true) {
                    agent.decide(pending.map { ($0.reviewID, true) }, message: "\(pending.count) jackets accepted")
                }
                ReviewLink(title: "Skip all") { agent.decide(pending.map { ($0.reviewID, false) }, message: "\(pending.count) drafts skipped") }
            }
        }
        .padding(.vertical, 14)
        .overlay(alignment: .bottom) { Rectangle().fill(pal.ink).frame(height: 1) }
        themes { agent.take() }
        if shown.isEmpty {
            empty(agent.jacketFilter == "pending" ? (agent.jackets.drafts.isEmpty ? "No drafts yet" : "Nothing waiting") : "None here",
                  agent.jacketFilter == "pending"
                  ? "A tool on this Mac can leave drafts in the inbox. Accepted and skipped drafts are in the other lists."
                  : "Decisions you make appear here.")
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 330, maximum: 460), spacing: 22, alignment: .top)], alignment: .leading, spacing: 22) {
                ForEach(shown) { d in card(d, solo: pending.count == 1) }
            }
            .padding(.top, 18)
        }
        refused
    }

    // MARK: Drafts on the library server

    @ViewBuilder private var library: some View {
        let shown = agent.serverDrafts
        let pending = agent.jacketFilter == "pending" ? shown : []
        let ready = pending.filter { if case .success = $0.checked { return true }; return false }
        if agent.server == .ready || agent.server == .loading {
        HStack(spacing: 18) {
            Segmented(options: [("pending", agent.jacketFilter == "pending" ? "Waiting \(shown.count)" : "Waiting"),
                                ("accepted", agent.jacketFilter == "accepted" ? "Accepted \(shown.count)" : "Accepted"),
                                ("skipped", agent.jacketFilter == "skipped" ? "Skipped \(shown.count)" : "Skipped")], selection: $agent.jacketFilter)
            Spacer()
            if agent.server == .ready && pending.count > 1 {
                SquareButton(title: "Accept all \(ready.count)", solid: true) {
                    agent.decideOnServer(ready.map { ($0, true) }, message: "\(ready.count) jackets accepted")
                }
                .disabled(ready.isEmpty).opacity(ready.isEmpty ? 0.45 : 1)
                ReviewLink(title: "Skip all") { agent.decideOnServer(pending.map { ($0, false) }, message: "\(pending.count) drafts skipped") }
            }
        }
        .padding(.vertical, 14)
        .overlay(alignment: .bottom) { Rectangle().fill(pal.ink).frame(height: 1) }
        themes { agent.refreshServerJackets() }
        }
        switch agent.server {
        case .reader:
            empty("Owners review the library's jackets", "This Mac is paired as a reader. The library accepts jacket decisions only from an owner device, so this Mac shows none.")
        case .refused(let why):
            empty("The library refused", why)
        case .none:
            empty("No owner access to the library", agent.noOwnerReason)
        case .loading:
            empty("Loading the library's drafts…", "Each drawing is checked again on this Mac before you can accept it.")
        case .ready:
            if shown.isEmpty {
                empty(agent.jacketFilter == "pending" ? "Nothing waiting on the library" : "None here",
                      agent.jacketFilter == "pending" ? "Agents with jacket access send drafts to the library. They wait here for you." : "Decisions on the library appear here.")
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 330, maximum: 460), spacing: 22, alignment: .top)], alignment: .leading, spacing: 22) {
                    ForEach(shown) { d in serverCard(d, solo: pending.count == 1) }
                }
                .padding(.top, 18)
            }
        }
    }

    private func serverCard(_ d: ServerJacketDraft, solo: Bool) -> some View {
        let book = agent.serverBook(d.book)
        let mine = book.flatMap(agent.localBook)
        let title = book?.title ?? "Book \(d.book) on the library"
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(Fonts.serif(18, bold: true)).lineLimit(1)
                Spacer()
                DraftTag(text: d.status, filled: d.status == "pending" ? pal.ink : nil)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .overlay(alignment: .bottom) { Rectangle().fill(pal.ink).frame(height: 1) }
            HStack(alignment: .top, spacing: 12) {
                figure("Original", now: false) {
                    if let mine { OriginalCover(digest: mine.digest, agent: agent) } else { placeholder(title, "Not on this Mac") }
                }
                figure(d.status == "accepted" ? "Jacket" : "Draft", now: false) {
                    switch d.checked {
                    case .success(let c): JacketArt(spec: c.spec, title: book?.title ?? "", authors: book?.authors ?? [])
                    case .failure(let e): placeholder("Refused on this Mac", "\(e.pointer) \(e.message)")
                    }
                }
            }
            .padding(12)
            Text(serverMeta(d)).font(Fonts.mono(12)).foregroundStyle(pal.muted).padding(.horizontal, 12).padding(.bottom, 10)
            HStack(spacing: 8) {
                if d.status == "pending" {
                    let ok: Bool = { if case .success = d.checked { return true }; return false }()
                    SquareButton(title: "Accept", solid: solo && ok, wide: true) { agent.decideOnServer([(d, true)], message: "\(title) uses the new jacket") }
                        .disabled(!ok).opacity(ok ? 1 : 0.45)
                    SquareButton(title: "Skip", solid: false, wide: true) { agent.decideOnServer([(d, false)], message: "Skipped") }
                } else if d.status == "accepted" {
                    SquareButton(title: "Use original cover", solid: false, wide: true) { agent.useOriginalOnServer(d.book) }
                } else {
                    Text("Skipped. It stays on the library; nothing changed.").font(Fonts.ui(13)).foregroundStyle(pal.muted).frame(minHeight: 42)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .overlay(alignment: .top) { Rectangle().fill(pal.ink).frame(height: 1) }
        }
        .overlay(Rectangle().stroke(pal.ink, lineWidth: pal.rule))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Jacket draft on the library for \(title), \(d.status)")
    }

    private func serverMeta(_ d: ServerJacketDraft) -> String {
        var parts = ["From agent \u{201C}\(d.agentName)\u{201D}"]
        if case .success(let c) = d.checked { parts.append("\(c.shapes) shape\(c.shapes == 1 ? "" : "s")"); parts.append("checked on this Mac") }
        return parts.joined(separator: " · ")
    }

    private func placeholder(_ title: String, _ note: String) -> some View {
        VStack(spacing: 6) {
            Text(title).font(Fonts.serif(13, bold: true)).multilineTextAlignment(.center).lineLimit(4)
            Text(note).font(Fonts.mono(9)).foregroundStyle(pal.muted).multilineTextAlignment(.center).lineLimit(5)
        }
        .padding(10).frame(maxWidth: .infinity, maxHeight: .infinity).background(pal.soft8)
        .overlay(Rectangle().stroke(pal.ink, lineWidth: 1))
    }

    // MARK: Shared

    private func themes(_ check: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Text("PREVIEW IN").font(Fonts.mono(11, bold: true)).tracking(1)
            ForEach(InkTheme.all) { t in
                let on = app.themeName == t.name
                Button { app.themeName = t.name; app.reader?.retint() } label: {
                    HStack(spacing: 6) {
                        Rectangle().fill(t.paper.color).frame(width: 14, height: 14)
                            .overlay(alignment: .bottom) { Rectangle().fill((t.accent ?? t.ink).color).frame(height: 5) }
                            .overlay(Rectangle().stroke(on ? pal.paper : pal.ink, lineWidth: 1))
                        Text(t.name).font(Fonts.mono(12, bold: true))
                    }
                    .padding(.horizontal, 10).frame(height: 32)
                    .foregroundStyle(on ? pal.paper : pal.ink).background(on ? pal.ink : pal.paper)
                    .overlay(Rectangle().stroke(pal.ink, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
            Spacer()
            ReviewLink(title: "Check for drafts", action: check)
        }
        .padding(.vertical, 12)
    }

    private func empty(_ title: String, _ note: String) -> some View {
        VStack(spacing: 8) {
            Text(title).font(Fonts.serif(22, bold: true))
            Text(note).font(Fonts.ui(14)).foregroundStyle(pal.muted).multilineTextAlignment(.center).frame(maxWidth: 460)
        }
        .frame(maxWidth: .infinity).padding(28)
        .overlay(Rectangle().stroke(pal.ink, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        .padding(.top, 18)
    }

    private func card(_ d: JacketDraft, solo: Bool) -> some View {
        let rec = agent.book(d.book)
        let current = agent.jacket(for: d.book)
        let active = current?.reviewID == d.reviewID
        let status = d.status == "accepted" && !active ? "Replaced" : d.status
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(rec?.title ?? "A book not in this library").font(Fonts.serif(18, bold: true)).lineLimit(1)
                Spacer()
                DraftTag(text: status, filled: d.status == "pending" ? pal.ink : active ? pal.accent : nil)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .overlay(alignment: .bottom) { Rectangle().fill(pal.ink).frame(height: 1) }
            HStack(alignment: .top, spacing: 12) {
                figure(current == nil ? "Original · in use" : "Original", now: current == nil) { OriginalCover(digest: d.book, agent: agent) }
                figure(active ? "Jacket · in use" : "Draft", now: active) {
                    if let c = d.checked, let rec { JacketArt(spec: c.spec, title: rec.title, authors: rec.author.isEmpty ? [] : [rec.author]) }
                }
            }
            .padding(12)
            Text(meta(d, rec)).font(Fonts.mono(12)).foregroundStyle(pal.muted).padding(.horizontal, 12).padding(.bottom, 10)
            HStack(spacing: 8) {
                if d.status == "pending" {
                    SquareButton(title: "Accept", solid: solo, wide: true) { agent.decide([(d.reviewID, true)], message: "\(rec?.title ?? "The book") uses the new jacket") }
                    SquareButton(title: "Skip", solid: false, wide: true) { agent.decide([(d.reviewID, false)], message: "Skipped") }
                } else if active {
                    SquareButton(title: "Use original cover", solid: false, wide: true) { agent.useOriginal(d.book) }
                } else {
                    Text(d.status == "accepted" ? "Another jacket is in use." : "Skipped. It stays here; nothing changed.")
                        .font(Fonts.ui(13)).foregroundStyle(pal.muted).frame(minHeight: 42)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .overlay(alignment: .top) { Rectangle().fill(pal.ink).frame(height: 1) }
        }
        .overlay(Rectangle().stroke(pal.ink, lineWidth: pal.rule))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Jacket draft for \(rec?.title ?? "a book"), \(status)")
    }

    private func meta(_ d: JacketDraft, _ rec: BookRecord?) -> String {
        var parts = ["From \(d.from)", "\(d.shapes) shape\(d.shapes == 1 ? "" : "s")"]
        if rec == nil { parts.append("Book not on this Mac") }
        parts.append(Self.day.string(from: d.received))
        return parts.joined(separator: " · ")
    }

    private func figure<V: View>(_ caption: String, now: Bool, @ViewBuilder _ v: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            v().aspectRatio(140 / 208, contentMode: .fit).frame(maxWidth: .infinity)
            Text(caption.uppercased()).font(Fonts.mono(10, bold: true)).tracking(1).foregroundStyle(now ? pal.accent : pal.muted)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var refused: some View {
        let r = agent.jackets.rejected + agent.paths.rejected
        if !r.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("REFUSED DRAFTS").font(Fonts.mono(12, bold: true)).tracking(1).foregroundStyle(pal.accent)
                    Spacer()
                    Text("Never shown, never applied").font(Fonts.mono(12)).foregroundStyle(pal.muted)
                }
                .frame(height: 44).overlay(alignment: .bottom) { Rectangle().fill(pal.ink).frame(height: pal.rule) }
                ForEach(r.sorted { $0.at > $1.at }.prefix(8)) { x in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text("\(x.status)").font(Fonts.mono(12, bold: true)).frame(width: 34, alignment: .leading)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: "\(x.pointer) \(x.message)").font(Fonts.mono(12.5))
                            Text(verbatim: "\(x.from) · \(x.draftID ?? x.file) · \(x.code)").font(Fonts.mono(11)).foregroundStyle(pal.muted)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 8).overlay(alignment: .bottom) { Rectangle().fill(pal.ink).frame(height: 1) }
                }
            }
            .padding(.top, 30)
        }
    }

    static let day: DateFormatter = { let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short; return f }()
}

/// The book's own cover from its EPUB, read only. A book without one shows a plain card.
struct OriginalCover: View {
    let digest: String
    @ObservedObject var agent: AgentReviewModel
    @Environment(\.palette) var pal

    var body: some View {
        // A fixed 140 × 208 frame; the image fills it and is cropped, so both covers line up.
        Color.clear
            .aspectRatio(140 / 208, contentMode: .fit)
            .overlay {
                if let img = agent.cover(digest) {
                    Image(nsImage: img).resizable().scaledToFill()
                } else {
                    VStack(spacing: 6) {
                        Text(agent.book(digest)?.title ?? "").font(Fonts.serif(13, bold: true)).multilineTextAlignment(.center).lineLimit(4)
                        Text("No cover in this EPUB").font(Fonts.mono(9)).foregroundStyle(pal.muted)
                    }
                    .padding(10).frame(maxWidth: .infinity, maxHeight: .infinity).background(pal.soft8)
                }
            }
            .clipped()
        .overlay(Rectangle().stroke(pal.ink, lineWidth: 1))
        .accessibilityLabel("Original cover")
    }
}

/// A typed jacket drawn natively from its checked spec, with the theme's roles. The same geometry as the SVG
/// compiler: a 140 × 208 card, art clipped to the top 140 × 112, the rule, the title and the authors set by Ink.
struct JacketArt: View {
    let spec: JacketSpec
    let title: String
    let authors: [String]
    @Environment(\.palette) var pal

    var body: some View {
        Canvas { ctx, size in
            let s = size.width / 140
            let hasAccent = pal.theme.accent != nil
            func color(_ r: JacketRole) -> Color? {
                switch JacketTheme.resolve(r, ground: spec.ground, hasAccent: hasAccent) {
                case .paper: return pal.paper
                case .ink: return pal.ink
                case .accent: return pal.accent
                case .none: return nil
                }
            }
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(color(spec.ground)!))
            var art = ctx
            art.clip(to: Path(CGRect(x: 0, y: 0, width: 140 * s, height: 112 * s)))
            art.scaleBy(x: s, y: s)
            for shape in spec.shapes { draw(shape, in: art, color) }
            let t = color(spec.title) ?? pal.ink
            var rule = Path(); rule.move(to: CGPoint(x: 6 * s, y: 118 * s)); rule.addLine(to: CGPoint(x: 134 * s, y: 118 * s))
            ctx.stroke(rule, with: .color(t), lineWidth: 3 * s)
            let (size19, lines) = JacketCompiler.wrapTitle(title)
            for (i, l) in lines.enumerated() {
                let y = 126 + size19 + Double(i) * size19 * 1.1
                ctx.draw(Text(verbatim: l).font(.custom("Georgia-Bold", size: size19 * s)).foregroundColor(t),
                         at: CGPoint(x: 12 * s, y: y * s), anchor: UnitPoint(x: 0, y: 0.8))
            }
            ctx.draw(Text(verbatim: JacketCompiler.cutAuthors(authors)).font(.system(size: 8 * s, design: .monospaced)).tracking(s).foregroundColor(t),
                     at: CGPoint(x: 12 * s, y: 200 * s), anchor: UnitPoint(x: 0, y: 0.8))
        }
        .aspectRatio(140 / 208, contentMode: .fit)
        .overlay(Rectangle().stroke(pal.ink, lineWidth: 1))
        .accessibilityLabel("Jacket for \(title)")
    }

    private func draw(_ shape: JacketShape, in ctx: GraphicsContext, _ color: (JacketRole) -> Color?) {
        switch shape {
        case let .repeated(count, dx, dy, rotate, cx, cy, inner):
            for i in 0..<count {
                var c = ctx
                let k = Double(i)
                c.translateBy(x: dx * k, y: dy * k)
                c.translateBy(x: cx, y: cy)
                c.rotate(by: .degrees(rotate * k))
                c.translateBy(x: -cx, y: -cy)
                draw(inner, in: c, color)
            }
        case let .draw(kind, g, fill, stroke, width):
            func n(_ k: String) -> Double { g.first { $0.0 == k }?.1.value ?? 0 }
            var p = Path()
            switch kind {
            case "rect": p.addRect(CGRect(x: n("x"), y: n("y"), width: n("w"), height: n("h")))
            case "circle": p.addEllipse(in: CGRect(x: n("cx") - n("r"), y: n("cy") - n("r"), width: 2 * n("r"), height: 2 * n("r")))
            case "ellipse": p.addEllipse(in: CGRect(x: n("cx") - n("rx"), y: n("cy") - n("ry"), width: 2 * n("rx"), height: 2 * n("ry")))
            case "line": p.move(to: CGPoint(x: n("x1"), y: n("y1"))); p.addLine(to: CGPoint(x: n("x2"), y: n("y2")))
            case "polyline", "polygon":
                if case .points(let pts)? = g.first?.1, let f = pts.first {
                    p.move(to: CGPoint(x: f[0], y: f[1]))
                    for q in pts.dropFirst() { p.addLine(to: CGPoint(x: q[0], y: q[1])) }
                    if kind == "polygon" { p.closeSubpath() }
                }
            case "path": if case .path(let d)? = g.first?.1 { p = Self.path(d) }
            default: break
            }
            if let f = color(fill) { ctx.fill(p, with: .color(f)) }
            if let s = color(stroke) { ctx.stroke(p, with: .color(s), style: StrokeStyle(lineWidth: width, lineCap: .butt, lineJoin: .miter)) }
        }
    }

    /// The checked path grammar: absolute M L H V Q C Z, one space between tokens.
    static func path(_ d: String) -> Path {
        var p = Path()
        let t = d.split(separator: " ").map(String.init)
        var i = 0, cur = CGPoint.zero
        func num() -> Double { defer { i += 1 }; return i < t.count ? Double(t[i]) ?? 0 : 0 }
        while i < t.count {
            let c = t[i]; i += 1
            switch c {
            case "M": cur = CGPoint(x: num(), y: num()); p.move(to: cur)
            case "L": cur = CGPoint(x: num(), y: num()); p.addLine(to: cur)
            case "H": cur.x = num(); p.addLine(to: cur)
            case "V": cur.y = num(); p.addLine(to: cur)
            case "Q": let c1 = CGPoint(x: num(), y: num()); cur = CGPoint(x: num(), y: num()); p.addQuadCurve(to: cur, control: c1)
            case "C":
                let c1 = CGPoint(x: num(), y: num()), c2 = CGPoint(x: num(), y: num())
                cur = CGPoint(x: num(), y: num()); p.addCurve(to: cur, control1: c1, control2: c2)
            case "Z": p.closeSubpath()
            default: break
            }
        }
        return p
    }
}

// MARK: Shared square controls

struct SquareButton: View {
    let title: String
    let solid: Bool
    var wide = false
    let action: () -> Void
    @Environment(\.palette) var pal

    var body: some View {
        Button(action: action) {
            Text(title).font(Fonts.ui(14, bold: true)).padding(.horizontal, 16).frame(maxWidth: wide ? .infinity : nil, minHeight: 42)
                .foregroundStyle(solid ? pal.paper : pal.ink)
                .background(solid ? pal.accent : pal.paper)
                .overlay(Rectangle().stroke(solid ? pal.accent : pal.ink, lineWidth: solid ? 2 : 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct ReviewLink: View {
    let title: String
    let action: () -> Void
    @Environment(\.palette) var pal

    var body: some View {
        Button(action: action) { Text(title).font(Fonts.ui(14, bold: true)).underline().frame(minHeight: 36) }
            .buttonStyle(.plain).foregroundStyle(pal.ink)
    }
}

struct DraftTag: View {
    let text: String
    let filled: Color?
    @Environment(\.palette) var pal

    var body: some View {
        Text(text.uppercased()).font(Fonts.mono(10.5, bold: true)).tracking(0.6).padding(.horizontal, 7).padding(.vertical, 3)
            .foregroundStyle(filled == nil ? pal.muted : pal.paper).background(filled ?? .clear)
            .overlay(Rectangle().stroke(filled ?? pal.muted, lineWidth: 1))
    }
}

struct Segmented: View {
    let options: [(String, String)]
    @Binding var selection: String
    @Environment(\.palette) var pal

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.0) { key, label in
                let on = selection == key
                Button { selection = key } label: {
                    Text(label).font(Fonts.ui(14, bold: true)).padding(.horizontal, 16).frame(minHeight: 40)
                        .foregroundStyle(on ? pal.paper : pal.ink).background(on ? pal.ink : pal.paper).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .overlay(alignment: .leading) { if key != options.first?.0 { Rectangle().fill(pal.ink).frame(width: 1) } }
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .overlay(Rectangle().stroke(pal.ink, lineWidth: pal.rule))
    }
}

/// The bar after a decision: what changed, and Undo.
struct AgentUndoBar: View {
    @ObservedObject var agent: AgentReviewModel
    @Environment(\.palette) var pal

    var body: some View {
        if let o = agent.offer {
            // Docked under the content as its own row, so it never covers a step, a card or a button.
            HStack(spacing: 16) {
                Text(o.message).font(Fonts.ui(14)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if o.decision != nil {
                    Button { agent.undo(o) } label: {
                        Text("UNDO").font(Fonts.mono(12, bold: true)).tracking(1).padding(.horizontal, 12).frame(minHeight: 34)
                            .overlay(Rectangle().stroke(pal.paper, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            .foregroundStyle(pal.paper)
            .padding(.leading, 32).padding(.trailing, 24).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(pal.ink)
            .transition(.opacity)
        }
    }
}
