import AppKit
import CryptoKit
import SanguineCore

/// Verification driver, active only when `SANGUINE_SCRIPT` names a file. One command per line:
///   window W H | import PATH | openfirst | open N | next | back | key CHAR | click X Y (fraction of the spread)
///   note X Y R (page points, R=1 for the right page) | theme NAME | panel | wait SECONDS | snap PATH | log PATH | quit
///   aa | aadone | aacancel | resetbook | makedefault | columns Auto|One|Two | flow Flip|Scroll | spacing S | family F
///   margins M | align A | quiet [on|off] | sidebar [on|off] | scroll N (screens) | settings PATH (copy settings.json)
///   ax PATH (the window's accessibility tree) | search TEXT (types into the Search panel) | openhit N | return
///   access ACTION [ARG]: drives Devices and Agents, see `AccessScript`
/// `log` appends the reader's page state as one JSON line, for checks that compare runs.
/// Journal: journal TITLE | thought CHAPTER | TEXT [| private] | finish RATING [REVIEW] | reviewprivate | readagain
///   privatehl N | sheet export|exportone|finish|thought|highlight N|newcollection | close | collection NAME | allbooks
///   exportfile PATH md|txt [private] [one]  (writes the selected books' export exactly as the sheet saves it)
/// Reading time: stats sleep|wake|lock|unlock|pause|resume|clear|flush|copy PATH | statsday YYYY-MM-DD | hide | unhide (the app)
enum Script {
    @MainActor
    static func run(path: String, model: AppModel) {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 800_000_000)
            for line in lines {
                let a = line.split(separator: " ", maxSplits: 3).map(String.init)
                switch a[0] {
                case "window":
                    for w in NSApp.windows { debug("window list: \(type(of: w)) \(w.frame) visible \(w.isVisible) main \(w.canBecomeMain) \(w.identifier?.rawValue ?? "-")") }
                    if let w = mainWindow(), let W = Double(a[1]), let H = Double(a[2]) {
                        NSApp.activate(ignoringOtherApps: true)
                        w.makeKeyAndOrderFront(nil)
                        if w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil) }
                        let frame = w.frameRect(forContentRect: NSRect(x: 0, y: 0, width: W, height: H))
                        w.setFrame(NSRect(origin: w.frame.origin, size: frame.size), display: true)
                        w.center()
                        // Taller than the screen, for captures at a set height: stop AppKit from shrinking the window
                        // to the screen, keep the title bar on screen and let the bottom run past it.
                        if let v = w.screen?.visibleFrame, frame.height > v.height, let cls = object_getClass(w),
                           let m = class_getInstanceMethod(cls, #selector(NSWindow.constrainFrameRect(_:to:))) {
                            let keep: @convention(block) (NSWindow, NSRect, NSScreen?) -> NSRect = { _, r, _ in r }
                            class_replaceMethod(cls, #selector(NSWindow.constrainFrameRect(_:to:)), imp_implementationWithBlock(keep), method_getTypeEncoding(m))
                            w.setFrame(NSRect(x: w.frame.minX, y: v.maxY - frame.height, width: frame.width, height: frame.height), display: true)
                        }
                        debug("window: \(w.frame) zoomed \(w.isZoomed) content \(w.contentView?.bounds ?? .zero) style \(w.styleMask.rawValue) screen \(w.screen?.frame ?? .zero) occluded \(!w.occlusionState.contains(.visible))")
                    }
                case "import": model.importFiles([URL(fileURLWithPath: a[1])], openFirst: false)
                case "openfirst": if let b = model.items.first { model.open(b) }
                case "opentitle":
                    let prefix = line.dropFirst(10).trimmingCharacters(in: .whitespaces)
                    if let b = model.items.first(where: { $0.title.hasPrefix(prefix) }) { model.open(b) }
                case "goto": model.reader?.restart(at: a.count > 1 ? a[1] : "")
                case "open": if let n = Int(a[1]), n < model.items.count { model.open(model.items[n]) }
                case "library": model.closeReader()
                case "view": model.libraryView = a[1]
                case "next": model.reader?.next()
                case "back": model.reader?.back()
                case "size": if let d = Int(a[1]) { model.reader?.changeSize(d) }
                case "panel", "aa": model.reader?.openAa()
                case "aadone": model.reader?.closeAa(keep: true)
                case "aacancel": model.reader?.closeAa(keep: false)
                case "resetbook": model.reader?.resetBook()
                case "makedefault": model.reader?.makeDefault()
                case "columns": model.reader?.setColumns(a[1])
                case "flow": model.reader?.setType { $0.flow = a[1] }
                case "spacing": model.reader?.setType { $0.spacing = a[1] }
                case "family": model.reader?.setType { $0.family = a[1] }
                case "margins": model.reader?.setType { $0.margins = a[1] }
                case "align": model.reader?.setType { $0.align = a[1] }
                case "quiet": if let r = model.reader, (a.count < 2 || (a[1] == "on") != r.quiet) { r.toggleQuiet() }
                case "sidebar": if a.count > 1 { model.settings.sidebar = a[1] == "on" } else { model.reader?.setSidebar() }
                case "chrome": model.reader?.chrome = true
                case "escape": model.reader?.escape()
                case "theme": if let r = model.reader { r.setTheme(a[1]) } else { model.themeName = a[1] }  // the library too
                case "pages": model.reader?.setColumns(["Single": "One", "Spread": "Two"][a[1]] ?? a[1])
                case "note":
                    if let x = Double(a[1]), let y = Double(a[2]) {
                        model.reader?.click(at: CGPoint(x: x, y: y), onRight: a.count > 3 && a[3] == "1", fraction: 0.5)
                    }
                case "sync": await model.syncNow(catalog: true)
                // select X1 Y1 X2 Y2 R: drag in page points; R=1 on the right page
                case "select":
                    let n = line.split(separator: " ").dropFirst().compactMap { Double($0) }
                    if n.count >= 4 { model.reader?.drag(from: CGPoint(x: n[0], y: n[1]), to: CGPoint(x: n[2], y: n[3]), onRight: n.count > 4 && n[4] == 1) }
                case "highlight": model.reader?.saveSelection(color: a.count > 1 ? a[1] : "yellow")
                case "click":
                    let n = line.split(separator: " ").dropFirst().compactMap { Double($0) }
                    if n.count >= 3 { model.reader?.click(at: CGPoint(x: n[0], y: n[1]), onRight: n.count > 3 && n[3] == 1, fraction: n[2]) }
                case "readerthought": model.reader?.composeThought()
                case "follownote": model.reader?.followNote()
                case "return": model.reader?.returnToPassage()
                case "search":
                    model.reader?.setSidebar("search")
                    model.reader?.search.query = String(line.dropFirst(7))
                    // The panel searches when its field changes; a script without a visible panel still searches.
                    model.reader?.search.changed()
                case "openhit": if let r = model.reader, let i = Int(a[1]), i < r.search.hits.count { r.open(r.search.hits[i]) }
                case "contents": model.reader?.setSidebar("contents")
                case "highlights": model.reader?.setSidebar("highlights")
                // jumps I J …: several contents jumps in one tick, so they queue behind each other.
                case "jumps": if let r = model.reader { for i in line.split(separator: " ").dropFirst().compactMap({ Int($0) }) { if let it = r.contents?.first(where: { $0.index == i }) { r.jump(it) } } }
                case "jumpto": if let r = model.reader, let i = Int(a[1]), let it = r.contents?.first(where: { $0.index == i }) { r.jump(it) }
                case "openhl": if let r = model.reader, let i = Int(a[1]) { let hs = model.highlights(r.record.digest); if i < hs.count { r.open(hs[i]) } }
                case "removehl": if let r = model.reader, let i = Int(a[1]) { let hs = model.highlights(r.record.digest); if i < hs.count { model.removeHighlight(r.record.digest, hs[i].id) } }
                case "recolorhl": if let r = model.reader, let i = Int(a[1]) { let hs = model.highlights(r.record.digest); if i < hs.count { r.recolor(hs[i], a[2]) } }
                case "resolvehl": if let r = model.reader, let id = model.highlightConflicts(r.record).first { model.resolveHighlight(r.record, id: id, keepMine: a.count > 1 && a[1] == "mine") }
                case "choose": if let rec = model.choosing { model.resolve(rec, keepMine: a.count > 1 && a[1] == "mine") }
                case "agent", "jacket", "path", "undo", "agentlog":
                    if let agent = model.agent { await agentCommand(a, line: line, agent) }
                case "tab":
                    // tab N [shift]: real Tab key presses posted to this process, as a keyboard user moves focus.
                    for _ in 0..<(Int(a[1]) ?? 1) {
                        for down in [true, false] {
                            let e = CGEvent(keyboardEventSource: nil, virtualKey: 48, keyDown: down)
                            if a.count > 2 { e?.flags = .maskShift }
                            e?.postToPid(getpid())
                        }
                        try? await Task.sleep(nanoseconds: 150_000_000)
                    }
                case "scroll":
                    // scroll FRACTION: moves the tallest scroll view, 0 is the top and 1 the bottom.
                    if let f = Double(a[1]), let v = mainWindow()?.contentView, let sv = scrollViews(v).max(by: { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }) {
                        let h = max(0, (sv.documentView?.frame.height ?? 0) - sv.contentView.bounds.height)
                        sv.contentView.scroll(to: NSPoint(x: 0, y: (sv.documentView?.isFlipped ?? true) ? h * f : h * (1 - f)))
                        sv.reflectScrolledClipView(sv.contentView)
                    }
                case "journal":
                    model.libraryView = "journal"
                    let prefix = line.dropFirst(7).trimmingCharacters(in: .whitespaces)
                    if !prefix.isEmpty, let b = model.books.first(where: { $0.title.hasPrefix(prefix) }) { model.journalBook = b.digest }
                case "thought":
                    let parts = line.dropFirst(7).split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                    if let d = model.journalBook, parts.count >= 2 {
                        model.saveThought(d, id: nil, chapter: parts[0], spine: nil, position: nil, text: parts[1].replacingOccurrences(of: "\\n", with: "\n"), isPrivate: parts.count > 2 && parts[2] == "private")
                    }
                case "finish":
                    if let d = model.journalBook {
                        let review = a.count > 2 ? line.split(separator: " ", maxSplits: 2).map(String.init)[2] : ""
                        model.editReads(d) { j in
                            j.ensureRead(today: AppModel.today)
                            j.reads[j.reads.count - 1].status = .finished
                            j.reads[j.reads.count - 1].ended = AppModel.today
                            j.reads[j.reads.count - 1].rating = Int(a.count > 1 ? a[1] : "0") ?? 0
                            j.reads[j.reads.count - 1].review = review
                        }
                    }
                case "reviewprivate": if let d = model.journalBook { model.editJournal(d) { j in if !j.reads.isEmpty { j.reads[j.reads.count - 1].reviewPrivate = true } } }
                case "readagain": if let d = model.journalBook { model.editReads(d) { $0.readAgain(today: AppModel.today) } }
                // read N STATUS START [END]: sets one read's dates, keeping highlights where they are.
                case "read":
                    let f = line.split(separator: " ").map(String.init)
                    if let d = model.journalBook, f.count >= 4, let n = Int(f[1]), let st = ReadStatus(rawValue: f[2]) {
                        model.editReads(d) { j in
                            if !j.reads.contains(where: { $0.n == n }) { j.reads.append(JournalRead(n: n, started: f[3])) }
                            let i = j.reads.firstIndex { $0.n == n }!
                            j.reads[i].status = st; j.reads[i].started = f[3]; j.reads[i].ended = f.count > 4 ? f[4] : ""
                        }
                    }
                case "privatehl":
                    if let d = model.journalBook, let i = Int(a[1]) { let hs = model.highlights(d); if i < hs.count { model.editJournal(d) { $0.privateHighlights.insert(hs[i].id) } } }
                case "sheet":
                    let d = model.journalBook ?? ""
                    switch a.count > 1 ? a[1] : "" {
                    case "export": model.journalSheet = .export(selected: model.journalBooks.map(\.digest))
                    case "exportone": model.journalSheet = .export(selected: [d])
                    case "finish": if let n = model.journal(d).current?.n { model.journalSheet = .read(digest: d, n: n, finishing: true) }
                    case "edit": if let n = model.journal(d).current?.n { model.journalSheet = .read(digest: d, n: n, finishing: false) }
                    case "thought": model.journalSheet = .thought(digest: d, id: nil, chapter: "Chapter 1", spine: nil, position: nil)
                    case "highlight": if let i = Int(a.count > 2 ? a[2] : "0"), i < model.highlights(d).count { model.journalSheet = .highlight(digest: d, id: model.highlights(d)[i].id) }
                    case "newcollection": model.journalSheet = .newCollection(bookID: nil)
                    default: break
                    }
                case "chapter":
                    // chapter SPINE LABEL: the label the reader's contents gives a spine entry.
                    let parts = line.split(separator: " ", maxSplits: 2).map(String.init)
                    if let d = model.journalBook, parts.count == 3 { model.editJournal(d) { $0.chapters[parts[1]] = parts[2] } }
                case "close": model.journalSheet = nil
                case "collection":
                    let name = line.dropFirst(10).trimmingCharacters(in: .whitespaces)
                    if let c = model.collections.first(where: { $0.name == name }) { model.collectionFilter = c.id; model.libraryView = "list" }
                case "allbooks": model.collectionFilter = nil
                case "newcollection": _ = await model.createCollection(line.dropFirst(14).trimmingCharacters(in: .whitespaces))
                case "exportfile":
                    let ids = a.contains("one") || line.hasSuffix(" one") ? [model.journalBook ?? ""] : model.journalBooks.map(\.digest)
                    let rest = line.split(separator: " ").map(String.init)
                    let file = JournalExport.make(model.exportBooks(ids), format: rest.count > 2 && rest[2] == "txt" ? .text : .markdown,
                                                  includePrivate: rest.contains("private"), today: AppModel.today)
                    _ = model.writeExport(file, to: URL(fileURLWithPath: rest[1]))
                    debug("export: \(file.name) \(file.data.count) B omitted \(file.omitted)")
                case "scroll": if let n = Int(a[1]) { n > 0 ? model.reader?.next() : model.reader?.back() }
                case "settings": if let root = model.store?.root { try? FileManager.default.removeItem(atPath: a[1]); try? FileManager.default.copyItem(at: root.appendingPathComponent("settings.json"), to: URL(fileURLWithPath: a[1])) }
                // stats sleep|wake|lock|unlock|pause|resume|clear|flush|copy PATH: reading time checks
                case "stats":
                    guard let m = model.meter, a.count > 1 else { break }
                    switch a[1] {
                    case "pause": m.setCounting(false)
                    case "resume": m.setCounting(true)
                    case "clear": m.clear()
                    case "flush": m.store.flush()
                    case "copy" where a.count > 2:
                        m.store.flush()
                        try? FileManager.default.removeItem(atPath: a[2])
                        try? FileManager.default.copyItem(at: m.store.url, to: URL(fileURLWithPath: a[2]))
                    default: m.simulate(a[1])
                    }
                case "statsday": model.statsDay = a.count > 1 ? a[1] : nil
                case "hide": NSApp.hide(nil)
                case "unhide": NSApp.unhide(nil); NSApp.activate(ignoringOtherApps: true)
                case "wait": try? await Task.sleep(nanoseconds: UInt64((Double(a[1]) ?? 1) * 1e9))
                case "access": AccessScript.run(Array(line.split(separator: " ").dropFirst().map(String.init)), app: model)
                case "snap": snap(to: a[1])
                case "snap1x": snap(to: a[1], scale: 1)
                case "log": log(model, to: a[1])
                case "ax": accessibility(to: a[1])
                case "frame": if let w = mainWindow() { debug("frame: \(w.frame) content \(w.contentView?.bounds ?? .zero) key \(w.isKeyWindow) active \(NSApp.isActive)") }
                case "quit": NSApp.terminate(nil)
                default: _ = await ScriptTiming.handle(line, model: model)
                }
                try? await Task.sleep(nanoseconds: 350_000_000)
            }
        }
    }

    /// Agent review commands, through the same model calls as the buttons:
    ///   agent (take the inbox) | jacket accept N | jacket skip N | jacket acceptall | jacket original N | jacket filter F
    ///   undo | path select N (drafts first, then paths) | path mode outline|map | path node ID | path toggle ID
    ///   jacket source library|local | jacket serveraccept N | jacket serverskip N | jacket serveracceptall | jacket serverwait
    ///   path accept | path acceptstale | path decline | path drop FILE FOLDER | path mark ID MARK | path next | path waitchecks | agentlog PATH
    @MainActor
    static func agentCommand(_ a: [String], line: String, _ agent: AgentReviewModel) async {
        let w = line.split(separator: " ").map(String.init)
        let pendingJackets = agent.jackets.pending.sorted { $0.received > $1.received }
        let entries = agent.paths.pending.map { "draft:" + $0.reviewID } + agent.paths.paths.map(\.id)
        func draft() -> PathDraft? {
            guard let s = agent.selectedPath ?? entries.first, s.hasPrefix("draft:") else { return nil }
            return agent.paths.draft(String(s.dropFirst(6)))
        }
        func file() -> PathFile? { (agent.selectedPath ?? entries.first).flatMap { agent.paths.path($0) } }
        switch (w[0], w.count > 1 ? w[1] : "") {
        case ("agent", _): agent.take()
        case ("undo", _): if let o = agent.offer { agent.undo(o) }
        case ("jacket", "accept"): if let i = Int(w[2]), i < pendingJackets.count { agent.decide([(pendingJackets[i].reviewID, true)], message: "Accepted") }
        case ("jacket", "skip"): if let i = Int(w[2]), i < pendingJackets.count { agent.decide([(pendingJackets[i].reviewID, false)], message: "Skipped") }
        case ("jacket", "acceptall"): agent.decide(pendingJackets.map { ($0.reviewID, true) }, message: "\(pendingJackets.count) jackets accepted")
        case ("jacket", "original"): if let i = Int(w[2]), i < model(agent).books.count { agent.useOriginal(model(agent).books[i].digest) }
        case ("jacket", "filter"): agent.jacketFilter = w[2]
        case ("jacket", "source"): agent.jacketSource = w[2]
        case ("jacket", "serveraccept"): if let i = Int(w[2]), i < agent.serverDrafts.count { agent.decideOnServer([(agent.serverDrafts[i], true)], message: "Accepted") }
        case ("jacket", "serverskip"): if let i = Int(w[2]), i < agent.serverDrafts.count { agent.decideOnServer([(agent.serverDrafts[i], false)], message: "Skipped") }
        case ("jacket", "serveracceptall"):
            let ok = agent.serverDrafts.filter { if case .success = $0.checked { return true }; return false }
            agent.decideOnServer(ok.map { ($0, true) }, message: "\(ok.count) jackets accepted")
        case ("jacket", "serverwait"):
            for _ in 0..<100 where agent.server == .loading || agent.server == .none { try? await Task.sleep(nanoseconds: 100_000_000) }
        case ("path", "select"): if let i = Int(w[2]), i < entries.count { agent.selectedPath = entries[i] }
        case ("path", "mode"): agent.pathMode = w[2]
        case ("path", "node"): agent.selectedNode = w.count > 2 ? w[2] : nil
        case ("path", "toggle"): if let d = draft() { agent.toggle(d, w[2]) }
        case ("path", "accept"): if let d = draft() { agent.accept(d) }
        case ("path", "acceptstale"): if let d = draft() { agent.accept(d, confirmStale: true) }
        case ("path", "drop"):
            // path drop FILE FOLDER: puts a draft in the local inbox, with PATH_ID set to the selected path's ID.
            if let f = file(), let body = try? String(contentsOfFile: w[2], encoding: .utf8) {
                let dir = AgentInbox.folder(agent.root).appendingPathComponent(w[3])
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try? body.replacingOccurrences(of: "PATH_ID", with: f.id)
                    .write(to: dir.appendingPathComponent((w[2] as NSString).lastPathComponent), atomically: true, encoding: .utf8)
            }
        case ("path", "decline"): if let d = draft() { agent.decline(d) }
        case ("path", "mark"): if let f = file() { agent.setMark(f.id, w[2], w[3]) }
        case ("path", "next"):
            if let f = file(), let n = PathLayout.nextUp(f, checks: agent.checks[f.id] ?? [:]) {
                if n.kind == "reading" { agent.open(n, check: agent.checks[f.id]?[n.id]) } else { agent.setMark(f.id, n.id, "understood") }
            }
        case ("path", "waitchecks"):
            for _ in 0..<100 where agent.checks.values.contains(where: { $0.values.contains { $0.state == .checking } }) {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        case ("agentlog", _):
            var o: [String: Any] = ["pendingJackets": agent.jackets.pending.count, "pendingPaths": agent.paths.pending.count,
                                    "paths": agent.paths.paths.map { "\($0.path.title) rev \($0.revision)" },
                                    "jackets": model(agent).books.map { "\($0.title): \(agent.jacket(for: $0.digest)?.from ?? "original")" },
                                    "offer": agent.offer?.message ?? "", "reader": model(agent).reader?.record.title ?? "",
                                    "left": model(agent).reader?.left?.progress ?? "",
                                    "saved": model(agent).books.map { "\($0.title): \($0.progress ?? "-")" }]
            o["server"] = "\(agent.server)"
            o["serverDrafts"] = agent.serverDrafts.map { "\(agent.serverBook($0.book)?.title.prefix(30) ?? "?"): \($0.status)" }
            if let f = file() { o["nextUp"] = PathLayout.nextUp(f, checks: agent.checks[f.id] ?? [:])?.id ?? "" }
            if let d = draft() {
                o["checks"] = (agent.checks[d.reviewID] ?? [:]).mapValues { $0.state.rawValue }
                o["keep"] = agent.keep(d).sorted()
            }
            if let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]) {
                let path = w[1]
                if let h = FileHandle(forWritingAtPath: path) { h.seekToEndOfFile(); h.write(d + Data([0x0A])); try? h.close() }
                else { FileManager.default.createFile(atPath: path, contents: d + Data([0x0A])) }
            }
        default: break
        }
    }

    @MainActor private static func model(_ agent: AgentReviewModel) -> AppModel { agent.app }

    @MainActor private static func scrollViews(_ v: NSView) -> [NSScrollView] {
        ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(scrollViews)
    }

    /// The reader window: the largest visible window that can become main.
    @MainActor
    static func mainWindow() -> NSWindow? {
        NSApp.windows.filter { $0.isVisible && $0.canBecomeMain }.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    @MainActor
    static func snap(to path: String, scale: CGFloat? = nil) {
        guard let w = mainWindow(), let view = w.contentView,
              var rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        // A 1× capture: one pixel per point, whatever the display's backing scale.
        if let scale, let r1 = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * scale), pixelsHigh: Int(view.bounds.height * scale),
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) {
            r1.size = view.bounds.size
            rep = r1
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        // A sheet is its own window; save it beside the main capture.
        if let sheet = w.attachedSheet, let sv = sheet.contentView, let srep = sv.bitmapImageRepForCachingDisplay(in: sv.bounds) {
            sv.cacheDisplay(in: sv.bounds, to: srep)
            try? srep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path.replacingOccurrences(of: ".png", with: "-sheet.png")))
        }
    }

    /// Writes the main window's accessibility tree, as VoiceOver reads it: role, label and value, bounded.
    @MainActor
    static func accessibility(to path: String) {
        var lines: [String] = []
        func walk(_ e: Any, _ depth: Int) {
            guard lines.count < 4000, depth < 40, let n = e as? NSAccessibilityProtocol else { return }
            let role = n.accessibilityRole()?.rawValue ?? ""
            let label = n.accessibilityLabel() ?? ""
            let value = (n.accessibilityValue() as? String) ?? ""
            if !label.isEmpty || !value.isEmpty {
                let v = value.replacingOccurrences(of: "\n", with: " / ")
                lines.append(String(repeating: " ", count: min(depth, 16)) + "\(role) | \(label.prefix(60)) | \(v.prefix(160))")
            }
            for c in n.accessibilityChildren() ?? [] { walk(c, depth + 1) }
        }
        if let w = mainWindow() {
            walk(w, 0)
            if lines.count < 2, let v = w.contentView { walk(v, 1) }
        }
        try? lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
    }

    @MainActor
    static func log(_ model: AppModel, to path: String) {
        var o: [String: Any] = ["reader": model.reader != nil, "items": model.items.count, "sync": model.syncStatus]
        if let r = model.reader {
            o["title"] = r.record.title
            o["left"] = r.left?.progress ?? ""
            o["right"] = r.right?.progress ?? ""
            o["percentage"] = r.left?.percentage ?? -1
            o["note"] = r.note?.text ?? ""
            o["unresolved"] = r.unresolved ?? ""
            o["conflicts"] = model.highlightConflicts(r.record)
            o["failure"] = r.failure ?? ""
            o["returnTo"] = r.returnPoint?.progress ?? ""
            o["returnLabel"] = r.returnPoint.map { "\($0.label) | \($0.excerpt)" } ?? ""
            o["hit"] = r.hit.map { "\($0.spine):\($0.start)-\($0.end)" } ?? ""
            o["search"] = "\(r.search.state) \(r.search.hits.count)\(r.search.more ? "+" : "")"
            o["located"] = r.contentsAt.count
            o["heading"] = r.left.map { r.heading(spine: $0.spine, offset: Position.parse($0.progress)?.offset ?? 0) } ?? ""
            o["hits"] = r.search.hits.prefix(8).map { "\($0.spine):\($0.start)-\($0.end) \($0.quote)" }
            o["contents"] = r.contents?.count ?? -1
            o["cells"] = r.left?.cells.count ?? -1
            if let sel = r.selection { o["selection"] = "\(sel.lo)..<\(sel.hi) right=\(sel.onRight)" }
            o["highlights"] = model.highlights(r.record.digest).map { "\($0.color) \($0.start.split(separator: ":").dropFirst(2).prefix(2).joined(separator: ":"))-\($0.end.split(separator: ":")[3]) \($0.quote.prefix(40))" }
            if let g = r.geometry { o["page"] = "\(Int(g.pageWidth))x\(Int(g.pageHeight))@\(g.scale) twoUp=\(g.twoUp) scroll=\(g.scroll) blocked=\(g.blocked)" }
            let t = r.type
            o["type"] = "\(t.flow) \(t.columns) \(Int(t.size)) \(t.family) \(t.spacing) \(t.margins) \(t.align)"
            o["defaultType"] = "\(model.settings.type.flow) \(model.settings.type.columns) \(Int(model.settings.type.size))"
            o["own"] = r.ownSettings
            o["quiet"] = r.quiet
            o["sidebar"] = r.sidebarOn
            o["aa"] = r.panel == "appearance"
            o["column"] = r.column.count
            o["position"] = r.columnPosition()?.progress ?? r.left?.progress ?? ""
            let footer = FooterState(left: r.left, right: r.right, pages: r.placedPages, heading: r.footerHeading)
            o["footer"] = "\(footer.chapterText) | \(footer.leftText ?? "") | \(footer.pageText)"
            o["counted"] = r.pages.map { "\($0.total) pages \($0.layout.width)x\($0.layout.height) \($0.layout.family) \($0.layout.leading)" } ?? ""
            if let l = r.left { o["leftHash"] = String(SHA256.hash(data: l.pixels).map { String(format: "%02x", $0) }.joined().prefix(16)); o["leftText"] = String(l.text.prefix(60)) }
        }
        o["saved"] = model.books.map { "\($0.title): \($0.progress ?? "-")" }
        guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]) else { return }
        if let h = FileHandle(forWritingAtPath: path) {
            h.seekToEndOfFile(); h.write(d); h.write(Data([0x0A])); try? h.close()
        } else {
            FileManager.default.createFile(atPath: path, contents: d + Data([0x0A]))
        }
    }
}
