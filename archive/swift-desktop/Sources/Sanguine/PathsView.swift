import SwiftUI
import SanguineCore

/// Reading paths: one Next up action, the tree as a numbered outline, and prerequisites on a separate map.
/// An agent's draft is reviewed in the same tree; only places this Mac verified can join.
struct PathsView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var agent: AgentReviewModel
    @Environment(\.palette) var pal

    private var selection: String? {
        _ = agent.version
        if let s = agent.selectedPath {
            if s.hasPrefix("draft:"), agent.paths.draft(String(s.dropFirst(6)))?.status == "pending" { return s }
            if agent.paths.path(s) != nil { return s }
        }
        if let d = agent.paths.pending.first { return "draft:" + d.reviewID }
        return agent.paths.paths.first?.id
    }

    var body: some View {
        let sel = selection
        HStack(alignment: .top, spacing: 28) {
            sidebar(sel).frame(width: 230)
            Group {
                if let sel, sel.hasPrefix("draft:"), let d = agent.paths.draft(String(sel.dropFirst(6))) {
                    draftPage(d)
                } else if let sel, let f = agent.paths.path(sel) {
                    pathPage(f)
                } else {
                    empty
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
            if let n = detailNode(sel) {
                detail(n.0, n.1, sel: sel).frame(width: 300)
            }
        }
        .padding(.top, 22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { if let sel, let f = agent.paths.path(sel), agent.checks[f.id] == nil { agent.recheck(f) } }
        .onChange(of: sel) { _, s in
            agent.selectedNode = nil
            if let s, let f = agent.paths.path(s), agent.checks[f.id] == nil { agent.recheck(f) }
        }
    }

    // MARK: List

    private func sidebar(_ sel: String?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if !agent.paths.pending.isEmpty {
                label("Waiting for you")
                ForEach(agent.paths.pending) { d in
                    item(key: "draft:" + d.reviewID, sel: sel, title: d.title,
                         sub: d.tree.flatMap { agent.paths.path($0)?.path.title }.map { "Adds to \($0)" } ?? "\(d.from) · \(d.steps.count) steps",
                         draft: true)
                }
            }
            label("Your paths")
            if agent.paths.paths.isEmpty {
                Text("Accepted paths appear here.").font(Fonts.ui(13)).foregroundStyle(pal.muted).padding(.vertical, 10)
            }
            ForEach(agent.paths.paths) { f in
                let readings = f.path.nodes.filter { $0.kind == "reading" }
                let done = readings.filter { f.mark($0.id) == "understood" }.count
                item(key: f.id, sel: sel, title: f.path.title, sub: "Rev \(f.revision) · \(done) of \(readings.count) understood", draft: false)
            }
            ReviewLink(title: "Check for drafts") { agent.take() }.padding(.top, 10)
        }
    }

    private func label(_ s: String) -> some View {
        Text(s.uppercased()).font(Fonts.mono(11, bold: true)).tracking(1).foregroundStyle(pal.accent)
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .bottomLeading).padding(.bottom, 6)
            .overlay(alignment: .bottom) { Rectangle().fill(pal.ink).frame(height: pal.rule) }
    }

    private func item(key: String, sel: String?, title: String, sub: String, draft: Bool) -> some View {
        let on = sel == key
        return Button { agent.selectedPath = key } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Fonts.serif(16, bold: true)).lineLimit(2).multilineTextAlignment(.leading)
                Text(sub).font(Fonts.mono(11)).foregroundStyle(draft ? pal.accent : pal.muted).lineLimit(2)
            }
            .padding(.vertical, 10).padding(.leading, 10).frame(maxWidth: .infinity, alignment: .leading)
            .background(on ? pal.soft8 : .clear)
            .overlay(alignment: .leading) { if on { Rectangle().fill(pal.accent).frame(width: 3) } }
            .overlay(alignment: .bottom) { Rectangle().fill(pal.ink).frame(height: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Read toward a goal.").font(Fonts.serif(30, bold: true))
            Text("A path is a tree of books and chapters toward one question. An agent with path access can draft one. This Mac checks every chapter it names, and you choose what stays.")
                .font(Fonts.ui(16)).foregroundStyle(pal.muted).frame(maxWidth: 560, alignment: .leading)
        }
    }

    // MARK: Draft

    private func draftPage(_ d: PathDraft) -> some View {
        let checks = agent.checks[d.reviewID] ?? [:]
        let base = d.tree.flatMap { agent.paths.path($0) }
        let nodes = PathStore.preview(d, checks: checks, existing: base?.path.nodes ?? [])
        let draftIDs = Set(d.steps.map(\.id))
        let ok = PathStore.acceptable(d, checks: checks)
        let keep = agent.keep(d)
        let checking = checks.values.contains { $0.state == .checking }
        let refused = d.steps.filter { !ok.contains($0.id) }.count
        let stale = agent.paths.staleness(d)
        let dropped = PathStore.dropped(for: d, keep: keep, existing: base?.path.nodes ?? [])
        return VStack(alignment: .leading, spacing: 0) {
            Text((base.map { "Draft for \($0.path.title) · rev \($0.revision)" } ?? "Draft · \(d.steps.count) steps") + " · From \(d.from)")
                .font(Fonts.mono(11, bold: true)).tracking(1).textCase(.uppercase).foregroundStyle(pal.muted)
            Text(base?.path.title ?? d.title).font(Fonts.serif(30, bold: true)).tracking(-0.6).padding(.top, 6)
            Text((d.serverAgent == nil ? "No grant stands behind a local file. Any app on this Mac could have written it. " : "")
                 + (base == nil ? "Untick any step you don't want. Nothing joins until you accept."
                                : "This draft suggests \(d.steps.count) more step\(d.steps.count == 1 ? "" : "s"). Your marks and reading stay as they are."))
                .font(Fonts.ui(16)).foregroundStyle(pal.muted).padding(.top, 8)
            VStack(alignment: .leading, spacing: 10) {
                Text("REVIEW THIS DRAFT").font(Fonts.mono(11, bold: true)).tracking(1).foregroundStyle(pal.accent)
                Text(checking ? "Checking every chapter against your copies…"
                     : refused == 0 ? "Every place matched your copy." : "\(refused) step\(refused == 1 ? "" : "s") cannot join: this Mac could not match the place in your copy, or its branch was left out.")
                    .font(Fonts.ui(14))
                if let st = stale {
                    Text("Written for revision \(st.seen). Your path is at revision \(st.now) now, shown below as it is. Accept only if these steps still fit.")
                        .font(Fonts.ui(14, bold: true)).fixedSize(horizontal: false, vertical: true)
                }
                Text(d.serverAgent == nil ? "Your decision applies on this Mac only."
                     : "Your decision applies on this Mac only. The library still lists this proposal as pending, and it counts toward the agent's 200 waiting drafts.")
                    .font(Fonts.ui(13)).foregroundStyle(pal.muted).fixedSize(horizontal: false, vertical: true)
                ForEach(dropped, id: \.self) { Text(verbatim: $0).font(Fonts.ui(13)).foregroundStyle(pal.muted).fixedSize(horizontal: false, vertical: true) }
                HStack(spacing: 18) {
                    SquareButton(title: (stale.map { "Accept into revision \($0.now)" }
                                 ?? (keep.count == d.steps.count ? "Accept \(keep.count) step\(keep.count == 1 ? "" : "s")" : "Accept \(keep.count) of \(d.steps.count)")) + " on this Mac",
                                 solid: true) { agent.accept(d, confirmStale: stale != nil) }
                        .disabled(keep.isEmpty || checking).opacity(keep.isEmpty || checking ? 0.45 : 1)
                    ReviewLink(title: "Decline on this Mac") { agent.decline(d) }
                }
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(pal.paper)
            .overlay(Rectangle().stroke(pal.accent, style: StrokeStyle(lineWidth: 3, dash: [9, 5])))
            .padding(.top, 22)
            tree("The draft", nodes: nodes, checks: checks, marks: nil, next: nil) { n in
                guard draftIDs.contains(n.id) else { return nil }
                return (ok.contains(n.id), keep.contains(n.id), { agent.toggle(d, n.id) })
            }
        }
    }

    // MARK: Path

    private func pathPage(_ f: PathFile) -> some View {
        let checks = agent.checks[f.id] ?? [:]
        let next = PathLayout.nextUp(f, checks: checks)
        let readings = f.path.nodes.filter { $0.kind == "reading" }
        let waiting = agent.paths.pending.first { $0.tree == f.id }
        return VStack(alignment: .leading, spacing: 0) {
            Text("Path · rev \(f.revision)").font(Fonts.mono(11, bold: true)).tracking(1).textCase(.uppercase).foregroundStyle(pal.muted)
            Text(f.path.title).font(Fonts.serif(30, bold: true)).tracking(-0.6).padding(.top, 6)
            Text("\(readings.filter { f.mark($0.id) == "understood" }.count) of \(readings.count) readings understood. Only you set these marks; reading a chapter does not.")
                .font(Fonts.ui(16)).foregroundStyle(pal.muted).padding(.top, 8)
            if let waiting {
                VStack(alignment: .leading, spacing: 10) {
                    Text("A DRAFT IS WAITING").font(Fonts.mono(11, bold: true)).tracking(1).foregroundStyle(pal.accent)
                    Text("A draft from \(waiting.from) suggests \(waiting.steps.count) more step\(waiting.steps.count == 1 ? "" : "s"). Your path stays as it is until you accept.").font(Fonts.ui(14))
                    SquareButton(title: "Review the draft", solid: true) { agent.selectedPath = "draft:" + waiting.reviewID }
                }
                .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                .overlay(Rectangle().stroke(pal.accent, style: StrokeStyle(lineWidth: 3, dash: [9, 5])))
                .padding(.top, 22)
            } else {
                nextCard(f, next, checks)
            }
            tree("The path", nodes: f.path.nodes, checks: checks, marks: f, next: next?.id) { _ in nil }
        }
    }

    private func nextCard(_ f: PathFile, _ n: PathNode?, _ checks: [String: PlaceCheck]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("NEXT UP").font(Fonts.mono(11, bold: true)).tracking(1).foregroundStyle(pal.accent)
            if let n {
                Text(n.title).font(Fonts.serif(22, bold: true))
                Text(place(n)).font(Fonts.ui(14)).foregroundStyle(pal.muted)
                if let note = n.note { Text("AI says: \(note)").font(Fonts.ui(13)).foregroundStyle(pal.muted).padding(.top, 2) }
                Group {
                    if n.kind == "reading" {
                        let inRange = readingInRange(n)
                        SquareButton(title: inRange ? "Continue reading" : "Start reading", solid: true) { agent.open(n, check: checks[n.id]) }
                    } else {
                        SquareButton(title: "Mark done", solid: true) { agent.setMark(f.id, n.id, "understood") }
                    }
                }
                .padding(.top, 8)
            } else {
                Text("Nothing can start yet").font(Fonts.serif(22, bold: true))
                Text(f.path.nodes.contains { $0.kind == "reading" && checks[$0.id]?.state == .checking }
                     ? "Checking your copies…"
                     : "Every step is marked, or the remaining steps need a book or a place this Mac cannot open.")
                    .font(Fonts.ui(14)).foregroundStyle(pal.muted)
            }
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .leading)
        .overlay(Rectangle().stroke(pal.ink, lineWidth: pal.rule))
        .padding(.top, 22)
    }

    private func readingInRange(_ n: PathNode) -> Bool {
        guard let ed = n.edition, let r = n.range, let p = agent.book(ed)?.progress, let c = Position.parse(p),
              let a = Position.parse(r.start), let b = Position.parse(r.end) else { return false }
        return (c.spine, c.offset) >= (a.spine, a.offset) && (c.spine, c.offset) < (b.spine, b.offset)
    }

    private func place(_ n: PathNode) -> String {
        switch n.kind {
        case "reading":
            if let c = n.candidate { return "\(c.authors.joined(separator: ", ")) · Not in your library" }
            let book = n.edition.flatMap { agent.book($0)?.title } ?? "A book not on this Mac"
            let labels = (n.contents ?? []).map(\.label)
            return ([book] + (labels.count == 2 ? ["\(labels[0]) to \(labels[1])"] : labels)).joined(separator: " · ")
        case "choice": return "Read one of these"
        case "step": return "Task"
        default: return ""
        }
    }

    // MARK: Tree: outline and map

    /// `pick` gives a draft row its include box: (can join, included, toggle).
    private func tree(_ title: String, nodes: [PathNode], checks: [String: PlaceCheck], marks: PathFile?, next: String?,
                      pick: @escaping (PathNode) -> (Bool, Bool, () -> Void)?) -> some View {
        let rows = PathLayout.outline(nodes)
        let numbers = Dictionary(uniqueKeysWithValues: rows.map { ($0.node.id, $0.number) })
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .bottom) {
                Text(title.uppercased()).font(Fonts.mono(11, bold: true)).tracking(1).foregroundStyle(pal.accent).padding(.bottom, 10)
                Spacer()
                HStack(spacing: 0) {
                    ForEach([("outline", "Outline"), ("map", "Map")], id: \.0) { key, label in
                        let on = agent.pathMode == key
                        Button { agent.pathMode = key } label: {
                            Text(label.uppercased()).font(Fonts.mono(11, bold: true)).tracking(1).padding(.horizontal, 10).frame(minHeight: 38)
                                .foregroundStyle(on ? pal.accent : pal.ink)
                                .overlay(alignment: .bottom) { Rectangle().fill(on ? pal.accent : .clear).frame(height: 4) }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }
            .overlay(alignment: .bottom) { Rectangle().fill(pal.ink).frame(height: pal.rule) }
            .padding(.top, 32)
            if agent.pathMode == "map" {
                map(nodes, numbers: numbers, checks: checks, marks: marks, next: next, pick: pick)
            } else {
                ForEach(rows, id: \.node.id) { r in
                    row(r.node, number: r.number, depth: r.depth, checks: checks, marks: marks, next: next, pick: pick(r.node))
                }
            }
        }
    }

    private func status(_ n: PathNode, _ checks: [String: PlaceCheck], _ marks: PathFile?) -> (String, Bool) {
        let c = checks[n.id]
        if n.kind == "reading", let c, c.state != .verified { return (PathsLabels.state(c), c.state != .checking) }
        if let marks, n.kind == "reading" || n.kind == "step" { return (PathsLabels.mark(marks.mark(n.id)), false) }
        if n.kind == "reading" { return (PathsLabels.state(c), false) }
        return ("", false)
    }

    private func row(_ n: PathNode, number: String, depth: Int, checks: [String: PlaceCheck], marks: PathFile?, next: String?,
                     pick: (Bool, Bool, () -> Void)?) -> some View {
        let isNext = n.id == next
        let selected = agent.selectedNode == n.id
        let (st, bad) = status(n, checks, marks)
        let topic = n.kind == "branch"
        return HStack(alignment: .center, spacing: 12) {
            Text(number).font(Fonts.mono(12, bold: true)).foregroundStyle(depth == 0 ? pal.accent : pal.muted)
                .frame(width: 34, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                if isNext { Text("NEXT UP").font(Fonts.mono(10, bold: true)).tracking(1).foregroundStyle(pal.accent) }
                if n.kind == "choice" { Text("READ ONE OF").font(Fonts.mono(10, bold: true)).tracking(1).foregroundStyle(pal.muted) }
                Text(n.title).font(Fonts.serif(topic ? 20 : 17, bold: true)).strikethrough(pick.map { !$0.1 } ?? false, color: pal.accent)
                if !topic && n.kind != "choice" { Text(place(n)).font(Fonts.ui(13)).foregroundStyle(pal.muted).lineLimit(1) }
            }
            Spacer(minLength: 8)
            Text(st).font(Fonts.mono(12, bold: !bad && st == "Understood")).foregroundStyle(bad ? pal.accent : pal.muted)
                .multilineTextAlignment(.trailing).frame(maxWidth: 130, alignment: .trailing)
            if let pick {
                Button(action: pick.2) {
                    Rectangle().fill(pick.1 ? pal.ink : pal.paper).frame(width: 22, height: 22)
                        .overlay(Rectangle().stroke(pal.ink, lineWidth: 2))
                        .overlay { if pick.1 { Image(systemName: "checkmark").font(.system(size: 12, weight: .heavy)).foregroundStyle(pal.paper) } }
                        .frame(width: 40, height: 40).contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(!pick.0).opacity(pick.0 ? 1 : 0.3)
                .accessibilityLabel(pick.0 ? "Include \(n.title)" : "\(n.title) cannot join")
                .accessibilityAddTraits(pick.1 ? .isSelected : [])
            }
        }
        .padding(.leading, CGFloat(depth) * 26 + 8).padding(.trailing, 6)
        .frame(minHeight: topic ? 56 : 62)
        .background(selected ? pal.soft8 : isNext ? pal.accent.opacity(0.07) : .clear)
        .overlay(alignment: .leading) { if isNext || selected { Rectangle().fill(pal.accent).frame(width: 3) } }
        .overlay(alignment: .bottom) { Rectangle().fill(pal.ink.opacity(topic ? 1 : 0.18)).frame(height: 1) }
        .contentShape(Rectangle())
        .onTapGesture { agent.selectedNode = selected ? nil : n.id }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    /// Layers by prerequisite. A card names what it comes after, with the reason, instead of drawing lines.
    private func map(_ nodes: [PathNode], numbers: [String: String], checks: [String: PlaceCheck], marks: PathFile?, next: String?,
                     pick: @escaping (PathNode) -> (Bool, Bool, () -> Void)?) -> some View {
        let layers = PathLayout.layers(nodes)
        return VStack(alignment: .leading, spacing: 0) {
            Text("Each layer builds on the one above. Start anywhere in the first layer.")
                .font(Fonts.ui(14)).foregroundStyle(pal.muted).padding(.top, 14)
            ForEach(Array(layers.enumerated()), id: \.offset) { i, layer in
                Text(i == 0 ? "START ANYWHERE" : "THEN · LAYER \(i + 1)").font(Fonts.mono(11, bold: true)).tracking(1)
                    .foregroundStyle(pal.accent).padding(.top, 20).padding(.bottom, 8)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12, alignment: .top)], alignment: .leading, spacing: 12) {
                    ForEach(layer) { n in mapCard(n, nodes: nodes, numbers: numbers, checks: checks, marks: marks, next: next, included: pick(n)?.1) }
                }
            }
        }
    }

    private func mapCard(_ n: PathNode, nodes: [PathNode], numbers: [String: String], checks: [String: PlaceCheck], marks: PathFile?,
                         next: String?, included: Bool?) -> some View {
        let isNext = n.id == next
        let kids = n.kind == "choice" ? nodes.filter { $0.parent == n.id } : []
        let (st, bad) = status(n, checks, marks)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(numbers[n.id] ?? "").font(Fonts.mono(12, bold: true)).foregroundStyle(pal.accent)
                if isNext { Text("NEXT UP").font(Fonts.mono(10, bold: true)).tracking(1).foregroundStyle(pal.accent) }
                Spacer()
                Text(st).font(Fonts.mono(11)).foregroundStyle(bad ? pal.accent : pal.muted)
            }
            Text(n.title).font(Fonts.serif(16, bold: true)).strikethrough(included == false, color: pal.accent)
            if kids.isEmpty { Text(place(n)).font(Fonts.ui(12)).foregroundStyle(pal.muted).lineLimit(2) }
            ForEach(kids) { k in
                Text("\(numbers[k.id] ?? "") \(k.title)").font(Fonts.ui(12)).foregroundStyle(pal.muted).lineLimit(1)
            }
            ForEach(Array((n.requires ?? []).enumerated()), id: \.offset) { _, r in
                Text("After \(numbers[r.id] ?? r.id) · \(r.reason)").font(Fonts.ui(12)).foregroundStyle(pal.ink).padding(.top, 2)
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(agent.selectedNode == n.id ? pal.soft8 : pal.paper)
        .overlay(Rectangle().stroke(isNext ? pal.accent : pal.ink, lineWidth: isNext ? 2 : 1))
        .overlay(alignment: .leading) { if isNext { Rectangle().fill(pal.accent).frame(width: 3) } }
        .contentShape(Rectangle())
        .onTapGesture { agent.selectedNode = agent.selectedNode == n.id ? nil : n.id }
    }

    // MARK: Detail

    private func detailNode(_ sel: String?) -> (PathNode, PathFile?)? {
        guard let id = agent.selectedNode, let sel else { return nil }
        if sel.hasPrefix("draft:"), let d = agent.paths.draft(String(sel.dropFirst(6))) {
            let nodes = PathStore.preview(d, checks: agent.checks[d.reviewID] ?? [:], existing: d.tree.flatMap { agent.paths.path($0)?.path.nodes } ?? [])
            return nodes.first { $0.id == id }.map { ($0, nil) }
        }
        guard let f = agent.paths.path(sel), let n = f.path.nodes.first(where: { $0.id == id }) else { return nil }
        return (n, f)
    }

    private func detail(_ n: PathNode, _ f: PathFile?, sel: String?) -> some View {
        let key = sel.map { $0.hasPrefix("draft:") ? String($0.dropFirst(6)) : $0 } ?? ""
        let c = agent.checks[key]?[n.id]
        let nodes = f?.path.nodes ?? sel.flatMap { s in agent.paths.draft(String(s.dropFirst(6))).map { PathStore.preview($0, checks: agent.checks[key] ?? [:], existing: []) } } ?? []
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(f == nil ? "DRAFT STEP" : "STEP").font(Fonts.mono(11, bold: true)).tracking(1)
                Spacer()
                Button { agent.selectedNode = nil } label: { Image(systemName: "xmark").frame(width: 36, height: 36).contentShape(Rectangle()) }
                    .buttonStyle(.plain).accessibilityLabel("Close step")
            }
            .overlay(alignment: .bottom) { Rectangle().fill(pal.ink).frame(height: pal.rule) }
            Text(n.title).font(Fonts.serif(22, bold: true)).padding(.top, 14)
            Text(place(n)).font(Fonts.ui(14)).foregroundStyle(pal.muted).padding(.top, 4)
            if n.kind == "reading" {
                section("Check") {
                    Text(PathsLabels.state(c)).font(Fonts.ui(14, bold: true)).foregroundStyle(c?.state == .verified ? pal.ink : pal.accent)
                    Text(c?.reason ?? "").font(Fonts.ui(13)).foregroundStyle(pal.muted).fixedSize(horizontal: false, vertical: true)
                    if let r = n.range { Text(verbatim: "\(short(r.start)) → \(short(r.end))").font(Fonts.mono(11)).foregroundStyle(pal.muted) }
                }
            }
            if let q = n.startQuote {
                section("Starts near") { Text(verbatim: "“\(q)”").font(Fonts.serif(15)).padding(.leading, 10).overlay(alignment: .leading) { Rectangle().fill(pal.ink).frame(width: 3) } }
            }
            if let note = n.note {
                section("AI says") { Text(verbatim: note).font(Fonts.ui(14)).fixedSize(horizontal: false, vertical: true) }
            }
            let pre = PathLayout.prerequisites(n, in: nodes)
            if !pre.isEmpty {
                section("After") {
                    ForEach(Array(pre.enumerated()), id: \.offset) { _, r in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(nodes.first { $0.id == r.id }?.title ?? "A removed step").font(Fonts.serif(15, bold: true))
                            Text(verbatim: r.reason).font(Fonts.ui(13)).foregroundStyle(pal.muted)
                        }
                        .padding(.vertical, 4)
                    }
                    Text("Prerequisites never stop you from starting.").font(Fonts.mono(11)).foregroundStyle(pal.muted)
                }
            }
            if let f, n.kind == "reading" || n.kind == "step" {
                section("Learning") {
                    HStack(spacing: 0) {
                        ForEach(PathMark.values, id: \.self) { m in
                            let on = f.mark(n.id) == m
                            Button { agent.setMark(f.id, n.id, m) } label: {
                                Text(PathsLabels.mark(m)).font(Fonts.ui(11.5, bold: true)).frame(maxWidth: .infinity, minHeight: 44)
                                    .foregroundStyle(on ? pal.paper : pal.ink).background(on ? pal.ink : pal.paper).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .overlay(alignment: .leading) { if m != "none" { Rectangle().fill(pal.ink).frame(width: 1) } }
                            .accessibilityAddTraits(on ? .isSelected : [])
                        }
                    }
                    .overlay(Rectangle().stroke(pal.ink, lineWidth: 1))
                    Text("Only you set this. Finishing the reading does not set it.").font(Fonts.ui(12)).foregroundStyle(pal.muted)
                }
                if n.kind == "reading", n.range != nil, c?.state == .verified {
                    ReviewLink(title: "Open at this step") { agent.open(n, check: c) }.padding(.top, 14)
                }
            }
        }
    }

    private func short(_ p: String) -> String {
        guard let x = Position.parse(p) else { return p }
        return "spine \(x.spine), byte \(x.offset)"
    }

    private func section<V: View>(_ title: String, @ViewBuilder _ v: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased()).font(Fonts.mono(11, bold: true)).tracking(1).foregroundStyle(pal.accent)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 6)
                .overlay(alignment: .bottom) { Rectangle().fill(pal.ink).frame(height: 1) }
            v()
        }
        .padding(.top, 22)
    }
}
