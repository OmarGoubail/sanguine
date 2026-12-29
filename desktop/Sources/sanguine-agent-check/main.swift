import CryptoKit
import Foundation
import Network
import SanguineCore

// sanguine-agent-check DESK FONT_PREFIX GOLDEN_JSON HIAWATHA MOBY WARPEACE [DESK_WITHOUT_LOCATE] [--server URL TOKEN_FILE]
// Owner review of agent drafts without the UI: the jacket compiler against the Studio's golden cases, jacket
// decisions and undo, path drafts checked by a real desk, accept and undo, and that none of it touches the EPUB
// copies or the saved reading positions. Uses SANGUINE_HOME (required, disposable). Prints one line per check.

signal(SIGPIPE, SIG_IGN)
setvbuf(stdout, nil, _IOLBF, 0)
let args = CommandLine.arguments
guard args.count >= 7, let home = ProcessInfo.processInfo.environment["SANGUINE_HOME"] else {
    FileHandle.standardError.write("usage: SANGUINE_HOME=DIR sanguine-agent-check DESK FONT_PREFIX GOLDEN_JSON HIAWATHA MOBY WARPEACE [OLD_DESK]\n".data(using: .utf8)!)
    exit(2)
}
let desk = URL(fileURLWithPath: args[1]), fonts = args[2]
var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
    let d = ok ? "" : detail()
    print("\(ok ? "PASS" : "FAIL")  \(name)\(d.isEmpty ? "" : "  — \(d)")")
    if !ok { failures += 1 }
}
func sha(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

// MARK: Jacket compiler against the Studio

let golden = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: args[3]))) as! [String: Any]
var goldenFailures: [String] = []
for c in golden["cases"] as! [[String: Any]] {
    let name = c["name"] as! String, body = Data((c["body"] as! String).utf8)
    let editions = (c["bookEdition"] as? String).map { Set([$0]) }
    switch JacketCompiler.check(body, editions: editions) {
    case .success(let j):
        guard c["ok"] as! Bool else { goldenFailures.append("\(name): accepted"); continue }
        let svg = JacketCompiler.svg(j.spec, title: c["title"] as! String, authors: c["authors"] as! [String], theme: JacketTheme.named(c["theme"] as! String))
        if j.hash != c["hash"] as! String || j.shapes != c["shapes"] as! Int || sha(Data(svg.utf8)) != c["svgSHA256"] as! String {
            goldenFailures.append("\(name): hash \(j.hash == c["hash"] as! String) shapes \(j.shapes) svg \(svg.utf8.count) bytes")
        }
    case .failure(let e):
        guard let want = c["error"] as? [String: Any] else { goldenFailures.append("\(name): refused \(e)"); continue }
        if e.pointer != want["pointer"] as! String || e.code != want["code"] as! String || e.status != want["status"] as! Int
            || "\(e)" != want["message"] as! String {
            goldenFailures.append("\(name): got \(e.status) \(e.code) \(e) want \(want["status"]!) \(want["code"]!) \(want["message"]!)")
        }
    }
}
let caseCount = (golden["cases"] as! [Any]).count
check("jacket compiler matches the Studio in all \(caseCount) golden cases", goldenFailures.isEmpty, goldenFailures.prefix(4).joined(separator: "; "))

// MARK: A disposable library

let root = URL(fileURLWithPath: home)
let store = try LibraryStore(root: root)
let hia = try store.admit(URL(fileURLWithPath: args[4]))
let moby = try store.admit(URL(fileURLWithPath: args[5]))
let wp = try store.admit(URL(fileURLWithPath: args[6]))
for var r in [hia, moby, wp] { r.progress = "sanguine:1:0:0:" + String(repeating: "a", count: 64); store.update(r) }
let progressBefore = try Data(contentsOf: root.appendingPathComponent("library.json"))
let books = store.books.map { AgentBook(digest: $0.digest, ids: [$0.digest], editions: [$0.digest], title: $0.title, authors: [$0.author], revision: 0) }

check("War and Peace and Moby-Dick have original covers; Hiawatha has none",
      EPUBCover.read(store.fileURL(wp.digest)) != nil && EPUBCover.read(store.fileURL(moby.digest)) != nil && EPUBCover.read(store.fileURL(hia.digest)) == nil)

// MARK: Jacket drafts through the local inbox

let jackets = JacketReviewStore(libraryRoot: root)
let paths = PathStore(libraryRoot: root)
let inbox = AgentInbox.folder(root)
func drop(_ grant: String, _ name: String, _ body: String) {
    let dir = inbox.appendingPathComponent(grant)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try? Data(body.utf8).write(to: dir.appendingPathComponent(name))
}
func spec(_ edition: String, _ shapes: String = #"[{"kind":"circle","cx":70,"cy":56,"r":30,"fill":"accent"}]"#) -> String {
    #"{"format":"sanguine-jacket/1","edition":"\#(edition)","seenRevision":0,"ground":"paper","title":"ink","shapes":\#(shapes)}"#
}
func jacketBody(_ id: String, _ book: BookRecord, _ edition: String? = nil, shapes: String? = nil) -> String {
    #"{"draftID":"\#(id)","book":"\#(book.digest)","spec":\#(shapes.map { spec(edition ?? book.digest, $0) } ?? spec(edition ?? book.digest))}"#
}
drop("helper", "1.json", jacketBody("6f0b0000-0000-4000-8000-000000000001", wp))
drop("helper", "2.json", jacketBody("6f0b0000-0000-4000-8000-000000000002", moby))
drop("other", "1.json", jacketBody("6f0b0000-0000-4000-8000-000000000001", wp, shapes: #"[{"kind":"rect","x":0,"y":0,"w":140,"h":40,"fill":"ink"}]"#))
drop("helper", "3.json", jacketBody("6f0b0000-0000-4000-8000-000000000003", moby, wp.digest))
drop("helper", "4.json", #"{"draftID":"6f0b0000-0000-4000-8000-000000000004","book":"nope","spec":{}}"#)
drop("helper", "6.json", jacketBody("j1", wp))
drop("helper", "5.json", jacketBody("6f0b0000-0000-4000-8000-000000000005", hia, shapes: #"[{"kind":"circle","cx":70,"cy":56,"r":30,"fill":"accent","href":"x"}]"#))
var sum = AgentInbox.take(libraryRoot: root, jackets: jackets, paths: paths, books: books)
check("inbox takes 3 drafts and refuses 4", sum.jackets == 3 && sum.rejected == 4, "\(sum)")
let fromHelper = jackets.drafts.first { $0.inbox == "helper" && $0.draftID == "6f0b0000-0000-4000-8000-000000000001" }!
let fromOther = jackets.drafts.first { $0.inbox == "other" && $0.draftID == "6f0b0000-0000-4000-8000-000000000001" }!
check("the same draft ID from two inbox folders stays two drafts with their own review IDs", fromHelper.reviewID != fromOther.reviewID)
let codes = jackets.rejected.map { "\($0.status) \($0.code) \($0.pointer)" }
check("refusals keep status, code and pointer", codes == ["409 edition_mismatch /spec/edition", "404 not_in_scope /book", "422 not_allowed /spec/shapes/0/href", "422 invalid_draft_id /draftID"], "\(codes)")
check("the inbox is empty after intake", ((try? FileManager.default.contentsOfDirectory(atPath: inbox.appendingPathComponent("helper").path)) ?? ["x"]).isEmpty)
drop("helper", "again.json", jacketBody("6f0b0000-0000-4000-8000-000000000001", wp))
drop("helper", "reused.json", jacketBody("6f0b0000-0000-4000-8000-000000000001", moby))
sum = AgentInbox.take(libraryRoot: root, jackets: jackets, paths: paths, books: books)
check("a repeated request is a replay; a reused draft ID is refused", sum.replays == 1 && sum.rejected == 1 && jackets.drafts.count == 3
      && jackets.rejected.last?.code == "draft_id_reused", "\(sum)")

let mobyDraft = jackets.drafts.first { $0.book == moby.digest }!
let first = try jackets.decide([(fromHelper.reviewID, true)], label: "accept")
check("accept makes the draft the book's jacket", jackets.jacket(for: wp.digest)?.reviewID == fromHelper.reviewID)
let bulk = try jackets.decide([(fromOther.reviewID, true), (mobyDraft.reviewID, true)], label: "accept all")
check("bulk accept is one decision", jackets.jacket(for: wp.digest)?.reviewID == fromOther.reviewID && jackets.jacket(for: moby.digest) != nil && bulk.changes.count == 2)
try jackets.useOriginal(moby.digest, label: "original")
let kept = try jackets.undo(bulk.id)
check("undo restores every earlier jacket; a later manual change survives", jackets.jacket(for: wp.digest)?.reviewID == fromHelper.reviewID
      && jackets.jacket(for: moby.digest) == nil && kept == 1 && jackets.draft(fromOther.reviewID)?.status == "pending", "kept \(kept)")
check("accepting never deletes an earlier jacket draft", jackets.drafts.count == 3 && jackets.draft(fromHelper.reviewID)?.status == "accepted")
check("a decision cannot be undone twice", (try? jackets.undo(bulk.id)) == nil)
_ = first
let reopened = JacketReviewStore(libraryRoot: root)
check("decisions survive a restart", reopened.jacket(for: wp.digest)?.reviewID == fromHelper.reviewID && reopened.decisions.count == 3)
/// The output allowlist from docs/agent-access.md: fixed elements and attributes, nothing else.
final class Allowlist: NSObject, XMLParserDelegate {
    static let allowed: [String: Set<String>] = [
        "svg": ["xmlns", "viewBox", "width", "height", "role", "aria-label", "x", "y", "overflow"],
        "rect": ["x", "y", "width", "height", "fill", "stroke", "stroke-width"], "circle": ["cx", "cy", "r", "fill", "stroke", "stroke-width"],
        "ellipse": ["cx", "cy", "rx", "ry", "fill", "stroke", "stroke-width"], "line": ["x1", "y1", "x2", "y2", "fill", "stroke", "stroke-width"],
        "polyline": ["points", "fill", "stroke", "stroke-width"], "polygon": ["points", "fill", "stroke", "stroke-width"],
        "path": ["d", "fill", "stroke", "stroke-width"], "g": ["transform"],
        "text": ["x", "y", "font-family", "font-weight", "font-size", "letter-spacing", "fill"]]
    var bad: String?
    var texts: [String] = []
    var inText = false
    func parser(_ p: XMLParser, didStartElement n: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
        guard let ok = Self.allowed[n] else { bad = bad ?? "element \(n)"; return }
        for k in a.keys where !ok.contains(k) { bad = bad ?? "\(n) \(k)" }
        inText = n == "text"
        if inText { texts.append("") }
    }
    func parser(_ p: XMLParser, foundCharacters s: String) { if inText { texts[texts.count - 1] += s } }
    func parser(_ p: XMLParser, didEndElement n: String, namespaceURI: String?, qualifiedName: String?) { inText = false }
    static func check(_ svg: String) -> (String?, [String]) {
        let a = Allowlist(), x = XMLParser(data: Data(svg.utf8))
        x.shouldResolveExternalEntities = false
        x.delegate = a
        if !x.parse() { return ("not XML", []) }
        return (a.bad, a.texts)
    }
}
let hostileTitle = #"<script>alert("x")</script> & Co"#
let svg = JacketCompiler.svg(fromHelper.checked!.spec, title: hostileTitle, authors: ["A <b>"], theme: .named("Night"))
let (badNode, texts) = Allowlist.check(svg)
check("a hostile title stays text inside the allowlist", badNode == nil && texts.joined(separator: " ").contains("<script>") && !svg.contains("<script"), "\(badNode ?? "") \(texts)")

// Seeded fuzz: each mutation is refused with a pointer, or compiles to allowlisted SVG.
var seed: UInt64 = 0x5EED
func next() -> UInt64 { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return seed >> 33 }
let words: [AgentJSON] = [.string("ink"), .string("none"), .string("<script>"), .string("M 0 0 L 1e2 1"), .number(.infinity), .number(-41),
                          .number(181), .number(2.505), .number(25), .bool(true), .null, .array([]), .object([("href", .string("x"))]), .string("repeat")]
func mutate(_ v: AgentJSON, _ depth: Int) -> AgentJSON {
    switch v {
    case .object(var pairs):
        if pairs.isEmpty || next() % 7 == 0 { pairs.append((["href", "style", "__proto__", "kind", "count", "d"][Int(next() % 6)], words[Int(next() % UInt64(words.count))])); return .object(pairs) }
        let i = Int(next() % UInt64(pairs.count))
        if next() % 9 == 0 { pairs.remove(at: i) } else { pairs[i].1 = depth > 0 && next() % 3 != 0 ? mutate(pairs[i].1, depth - 1) : words[Int(next() % UInt64(words.count))] }
        return .object(pairs)
    case .array(var a):
        if a.isEmpty { return .array([words[Int(next() % UInt64(words.count))]]) }
        let i = Int(next() % UInt64(a.count))
        a[i] = depth > 0 ? mutate(a[i], depth - 1) : words[Int(next() % UInt64(words.count))]
        return .array(a)
    default: return words[Int(next() % UInt64(words.count))]
    }
}
let fuzzBase = AgentJSON.parse(Data(((golden["cases"] as! [[String: Any]]).first { ($0["name"] as! String).hasPrefix("every shape") }!["body"] as! String).utf8))!
var fuzzBad: [String] = [], refusedCount = 0, compiledCount = 0
for _ in 0..<3000 {
    var v = fuzzBase
    for _ in 0..<(1 + Int(next() % 3)) { v = mutate(v, 4) }
    switch JacketCompiler.check(Data(v.text.utf8)) {
    case .failure(let e):
        refusedCount += 1
        if !e.pointer.hasPrefix("/") { fuzzBad.append("pointer \(e.pointer)") }
    case .success(let j):
        compiledCount += 1
        if let b = Allowlist.check(JacketCompiler.svg(j.spec, title: "T", authors: ["A"], theme: .named("Blood"))).0 { fuzzBad.append(b) }
    }
}
check("3000 fuzzed specs are refused with a pointer or compile to allowlisted SVG", fuzzBad.isEmpty && refusedCount > 0 && compiledCount > 0,
      "\(fuzzBad.prefix(3)) refused \(refusedCount) compiled \(compiledCount)")

// MARK: Path drafts checked by a real desk

let resolver = PlaceResolver(desk: desk, fontPrefix: fonts) { ed in try? store.verify(ed) }
let H = hia.digest, M = moby.digest, W = wp.digest
let pathBody = """
{"draftID":"1c9e0000-0000-4000-8000-000000000001","path":{"format":"sanguine-path/1","tree":null,"baseRevision":0,"title":"Long poems and whales","steps":[
 {"id":"b1","kind":"branch","label":"How a poem opens"},
 {"id":"r1","kind":"reading","parent":"b1","edition":"\(H)","label":"Introduction","spine":1,"fragment":"","quote":"With their frequent repetitions,","note":"Short."},
 {"id":"r5","kind":"reading","parent":"b1","edition":"\(H)","label":"Introduction","spine":1,"fragment":"","quote":"the"},
 {"id":"r2","kind":"reading","edition":"\(M)","label":"CHAPTER 1. Loomings.","spine":1,"fragment":"pgepubid00005",
  "requires":[{"id":"r1","reason":"Hear how a long work opens first."}]},
 {"id":"r3","kind":"reading","edition":"\(M)","label":"CHAPTER 1. Looming","spine":1,"fragment":"pgepubid00005"},
 {"id":"r4","kind":"reading","edition":"\(M)","label":"CHAPTER 99. Invented","spine":1,"fragment":"pgepubid99999"},
 {"id":"c1","kind":"choice","label":"Then read one","requires":[{"id":"r2","reason":"Ishmael first."}]},
 {"id":"r6","kind":"reading","parent":"c1","candidate":{"title":"Fathers and Sons","authors":["Ivan Turgenev"]}},
 {"id":"r7","kind":"reading","parent":"c1","edition":"\(W)","label":"CHAPTER VIII","spine":9,"fragment":"pgepubid00010"},
 {"id":"s1","kind":"step","label":"Write one paragraph.","requires":[{"id":"c1","reason":"Uses both books."}]}]}}
"""
drop("study", "path.json", pathBody)
drop("study", "bad-edition.json", pathBody.replacingOccurrences(of: #""draftID":"1c9e0000-0000-4000-8000-000000000001""#, with: #""draftID":"1c9e0000-0000-4000-8000-000000000002""#).replacingOccurrences(of: W, with: String(repeating: "0", count: 64)))
drop("study", "cycle.json", """
{"draftID":"1c9e0000-0000-4000-8000-000000000003","path":{"format":"sanguine-path/1","tree":null,"baseRevision":0,"title":"Loop","steps":[
 {"id":"a","kind":"step","label":"A","requires":[{"id":"b","reason":"x"}]},{"id":"b","kind":"step","label":"B","requires":[{"id":"a","reason":"y"}]}]}}
""")
drop("study", "offsets.json", """
{"draftID":"1c9e0000-0000-4000-8000-000000000004","path":{"format":"sanguine-path/1","tree":null,"baseRevision":0,"title":"Offsets","steps":[
 {"id":"a","kind":"reading","edition":"\(H)","label":"Introduction","spine":1,"fragment":"","offset":206}]}}
""")
sum = AgentInbox.take(libraryRoot: root, jackets: jackets, paths: paths, books: books)
let pathCodes = paths.rejected.map { "\($0.code) \($0.pointer)" }
check("path intake takes 1 draft and refuses an unknown edition, a cycle and an offset", sum.paths == 1 && pathCodes ==
      ["unknown_edition /path/steps/8/edition", "invalid /path/steps/0/requires", "not_allowed /path/steps/0/offset"], "\(sum) \(pathCodes)")

let draft = paths.pending[0]
let t0 = Date()
let checks = resolver.check(draft.steps)
let took = Date().timeIntervalSince(t0)
func st(_ id: String) -> String { "\(checks[id]?.state.rawValue ?? "-"): \(checks[id]?.reason ?? "")" }
let introRange = PathRange(start: "sanguine:1:1:0:704f0fb0dd187d67c6b8b2ef75a175bc9cce2fc9417d5f46d0b69998fcfbf98c",
                           end: "sanguine:1:1:1900:704f0fb0dd187d67c6b8b2ef75a175bc9cce2fc9417d5f46d0b69998fcfbf98c")
check("Hiawatha's Introduction verifies as bytes 0 to 1900 with its unique quote", checks["r1"]?.state == .verified && checks["r1"]?.range == introRange, st("r1"))
check("a quote that repeats is unresolved, not guessed", checks["r5"]?.state == .unresolved && checks["r5"]!.reason.contains("times"), st("r5"))
let r2 = checks["r2"]?.range.flatMap { (Position.parse($0.start), Position.parse($0.end)) as? (Position.Point, Position.Point) }
check("a fragment chapter start verifies and ends where the next chapter starts", checks["r2"]?.state == .verified && r2 != nil
      && r2!.0.spine == 1 && r2!.1.spine == 1 && r2!.0.offset > 0 && r2!.1.offset > r2!.0.offset, st("r2") + " \(checks["r2"]?.range.map { "\($0)" } ?? "")")
check("a wrong label is unresolved", checks["r3"]?.state == .unresolved && checks["r3"]!.reason.contains("calls that entry"), st("r3"))
check("an invented chapter start is unresolved", checks["r4"]?.state == .unresolved, st("r4"))
check("a candidate is not in the library", checks["r6"]?.state == .notInLibrary, st("r6"))
check("War and Peace's first CHAPTER VIII verifies by spine and fragment", checks["r7"]?.state == .verified && checks["r7"]?.range?.start.hasPrefix("sanguine:1:9:") == true, st("r7"))
check("checking 7 places takes under 10 seconds", took < 10, "\(took) s")

let ok = PathStore.acceptable(draft, checks: checks)
check("unresolved chapter starts cannot be accepted", ok == ["b1", "r1", "r2", "c1", "r6", "r7", "s1"], "\(ok.sorted())")
let accepted = try paths.accept(draft.reviewID, keep: Set(draft.steps.map(\.id)), checks: checks)
guard let pid = accepted.pathID, let file = paths.path(pid) else { fatalError("no path") }
check("accepting refuses unresolved steps and reports partly accepted", paths.draft(draft.reviewID)?.status == "partlyAccepted"
      && paths.draft(draft.reviewID)?.acceptedSteps == ["b1", "r1", "r2", "c1", "r6", "r7", "s1"], "\(paths.draft(draft.reviewID)!)")
let n1 = file.path.nodes.first { $0.id == "r1" }!
check("an accepted node keeps the doc's format: title, contents, range and start quote", n1.title == "Introduction" && n1.range == introRange
      && n1.contents == [PathPlace(label: "Introduction", spine: 1, fragment: "")] && n1.startQuote == "With their frequent repetitions,")
let numbers = PathLayout.outline(file.path.nodes).map { "\($0.number) \($0.node.id)" }
check("the outline is numbered in tree order", numbers == ["1 b1", "1.1 r1", "2 r2", "3 c1", "3.1 r6", "3.2 r7", "4 s1"], "\(numbers)")
let layers = PathLayout.layers(file.path.nodes).map { $0.map(\.id) }
check("the map layers readings by their prerequisites", layers == [["r1"], ["r2"], ["c1"], ["s1"]], "\(layers)")
let live = resolver.recheck(file.path.nodes)
check("Next up is the first verified reading", PathLayout.nextUp(file, checks: live)?.id == "r1")
try paths.setMark(pid, node: "r1", mark: "understood")
check("marking it understood moves Next up on", PathLayout.nextUp(paths.path(pid)!, checks: live)?.id == "r2")
try paths.setMark(pid, node: "r2", mark: "skipped")
check("a choice offers its first startable reading", PathLayout.nextUp(paths.path(pid)!, checks: live)?.id == "r7")
try paths.setMark(pid, node: "r7", mark: "understood")
check("an understood choice leads to the closing task", PathLayout.nextUp(paths.path(pid)!, checks: live)?.id == "s1")
let rechecked = resolver.recheck(paths.path(pid)!.path.nodes)
check("accepted ranges recheck as verified", rechecked["r1"]?.state == .verified && rechecked["r2"]?.state == .verified && rechecked["r6"]?.state == .notInLibrary)
check("a stale fingerprint shows changed", {
    var n = n1; n.range = PathRange(start: n1.range!.start.replacingOccurrences(of: "704f", with: "0000"), end: n1.range!.end)
    return resolver.recheck([n])["r1"]?.state == .changed
}())

// A second draft adds to the path.
drop("study", "more.json", """
{"draftID":"1c9e0000-0000-4000-8000-000000000005","path":{"format":"sanguine-path/1","tree":"\(pid)","baseRevision":1,"title":"More","steps":[
 {"id":"r8","kind":"reading","parent":"b1","edition":"\(H)","label":"After","spine":2,"fragment":"","requires":[{"id":"r1","reason":"Closes the poem."}]}]}}
""")
sum = AgentInbox.take(libraryRoot: root, jackets: jackets, paths: paths, books: books)
let more = paths.pending.first { $0.draftID == "1c9e0000-0000-4000-8000-000000000005" }!
let moreChecks = resolver.check(more.steps)
let added = try paths.accept(more.reviewID, keep: ["r8"], checks: moreChecks)
check("a draft against a path adds a revision under its branch", paths.path(pid)?.revision == 2
      && PathLayout.outline(paths.path(pid)!.path.nodes).map(\.number).contains("1.2"), "\(sum)")
try paths.undo(added.id)
check("undo restores the earlier revision and keeps the reader's marks", paths.path(pid)?.revision == 1
      && paths.path(pid)?.path.nodes.contains { $0.id == "r8" } == false && paths.path(pid)?.mark("r1") == "understood"
      && paths.draft(more.reviewID)?.status == "pending")
try paths.undo(accepted.id)
check("undoing the first accept removes the new path and returns the draft", paths.path(pid) == nil && paths.draft(draft.reviewID)?.status == "pending")
try paths.decline(draft.reviewID)
check("decline is final for the agent but can be undone by the owner", paths.draft(draft.reviewID)?.status == "declined")
try paths.undo(paths.decisions.last!.id)
check("undone decline waits again", paths.draft(draft.reviewID)?.status == "pending")

if args.count > 7, args[7] != "--server" {
    let old = PlaceResolver(desk: URL(fileURLWithPath: args[7]), fontPrefix: fonts) { ed in try? store.verify(ed) }.check(draft.steps)
    let none = PathStore.acceptable(draft, checks: old).filter { id in draft.steps.first { $0.id == id }!.needsCheck }
    check("a desk without locate verifies nothing, so no chapter start is accepted", none.isEmpty, "\(none)")
}

// MARK: Stale drafts never change a path (owner review O1 to O4)

func pathBytes(_ id: String) -> Data? { try? Data(contentsOf: paths.root.appendingPathComponent("\(id).json")) }
func pending(_ draftID: String) -> PathDraft { paths.drafts.first { $0.draftID == draftID }! }
func refusal(_ body: () throws -> Void) -> String { do { try body(); return "accepted" } catch { return "\(error)" } }
drop("study", "stale-base.json", """
{"draftID":"2d000000-0000-4000-8000-000000000001","path":{"format":"sanguine-path/1","tree":null,"baseRevision":0,"title":"Stale drafts","steps":[
 {"id":"b0","kind":"branch","label":"Hiawatha"},
 {"id":"h1","kind":"reading","parent":"b0","edition":"\(H)","label":"Introduction","spine":1,"fragment":""}]}}
""")
_ = AgentInbox.take(libraryRoot: root, jackets: jackets, paths: paths, books: books)
let staleBase = pending("2d000000-0000-4000-8000-000000000001")
let P = try paths.accept(staleBase.reviewID, keep: Set(staleBase.steps.map(\.id)), checks: resolver.check(staleBase.steps)).pathID!
func addition(_ n: Int, _ step: String) -> String {
    #"{"draftID":"2d000000-0000-4000-8000-00000000000\#(n)","path":{"format":"sanguine-path/1","tree":"\#(P)","baseRevision":1,"title":"More","steps":[{"id":"\#(step)","kind":"step","label":"Write about \#(step)","parent":"b0"}]}}"#
}
drop("study", "stale-2.json", addition(2, "s1"))
drop("study", "stale-3.json", addition(3, "s1"))
drop("study", "stale-4.json", addition(4, "s4"))
sum = AgentInbox.take(libraryRoot: root, jackets: jackets, paths: paths, books: books)
check("two pending drafts for one path, both with step s1, each pass intake against revision 1", sum.paths == 3, "\(sum)")
let d2 = pending("2d000000-0000-4000-8000-000000000002"), d3 = pending("2d000000-0000-4000-8000-000000000003"), d4 = pending("2d000000-0000-4000-8000-000000000004")
try paths.accept(d2.reviewID, keep: ["s1"], checks: [:])
let atRev2 = pathBytes(P)
let plain3 = refusal { try paths.accept(d3.reviewID, keep: ["s1"], checks: [:]) }
let confirmed3 = refusal { try paths.accept(d3.reviewID, keep: ["s1"], checks: [:], confirmStale: true) }
check("1. accepting the second s1 draft is refused, also when confirmed, and the path file is byte-identical",
      plain3.contains("revision 1") && confirmed3.contains("already in this path") && pathBytes(P) == atRev2
      && paths.path(P)!.path.nodes.filter { $0.id == "s1" }.count == 1 && paths.draft(d3.reviewID)?.status == "pending", "\(plain3) | \(confirmed3)")
let plain4 = refusal { try paths.accept(d4.reviewID, keep: ["s4"], checks: [:]) }
check("2. a draft received at revision 1 is refused at revision 2 without confirmation, and the file does not change",
      plain4 == "\(ReviewError.stale(seen: 1, now: 2))" && pathBytes(P) == atRev2 && paths.staleness(d4).map { $0.seen == 1 && $0.now == 2 } == true, plain4)
let confirmed4 = try paths.accept(d4.reviewID, keep: ["s4"], checks: [:], confirmStale: true)
check("2. the owner's explicit confirmation adds it as revision 3", confirmed4.madeRevision == 3 && paths.path(P)?.revision == 3)

try paths.setMark(P, node: "s1", mark: "understood")
try paths.setMark(P, node: "s4", mark: "understood")
let f3 = paths.path(P)!
func only(_ s: PlaceCheck.State) -> [String: PlaceCheck] { ["h1": PlaceCheck(s, "test")] }
let nextUps = [resolver.recheck(f3.path.nodes), [:], only(.unresolved), only(.changed), only(.checking)].map { PathLayout.nextUp(f3, checks: $0)?.id ?? "none" }
check("3. Next up offers a reading only after this Mac verified it: not unchecked, unresolved, changed or checking",
      nextUps == ["h1", "none", "none", "none", "none"], "\(nextUps)")
drop("study", "stale-5.json", #"{"draftID":"2d000000-0000-4000-8000-000000000005","path":{"format":"sanguine-path/1","tree":"\#(P)","baseRevision":3,"title":"More","steps":[{"id":"h2","kind":"reading","parent":"b0","edition":"\#(H)","label":"Introduction","spine":1,"fragment":""}]}}"#)
_ = AgentInbox.take(libraryRoot: root, jackets: jackets, paths: paths, books: books)
let d5 = pending("2d000000-0000-4000-8000-000000000005"), atRev3 = pathBytes(P)
let joins = [[:], ["h2": PlaceCheck(.unresolved, "t")], ["h2": PlaceCheck(.changed, "t")], ["h2": PlaceCheck.checking]].map { c in
    refusal { try paths.accept(d5.reviewID, keep: ["h2"], checks: c) }
}
check("3. an unchecked, unresolved, changed or still-checking reading cannot join on accept", joins.allSatisfy { $0 == "\(ReviewError.nothingToDo)" }
      && pathBytes(P) == atRev3, "\(joins)")
try paths.accept(d5.reviewID, keep: ["h2"], checks: resolver.check(d5.steps))
check("3. once verified it joins", paths.path(P)?.path.nodes.contains { $0.id == "h2" && $0.range != nil } == true)

drop("anyname", "1.json", #"{"draftID":"2d000000-0000-4000-8000-000000000006","path":{"format":"sanguine-path/1","tree":null,"baseRevision":0,"title":"Any name","steps":[{"id":"s","kind":"step","label":"Do it"}]}}"#)
drop("anyname", "2.json", "{")
_ = AgentInbox.take(libraryRoot: root, jackets: jackets, paths: paths, books: books)
let anyDraft = pending("2d000000-0000-4000-8000-000000000006"), anyRefusal = jackets.rejected.last!
check("4. a draft from agent/inbox/anyname/ is labeled Local file, unverified, and the folder is never shown as a grant",
      anyDraft.from == "Local file, unverified" && anyDraft.serverAgent == nil && anyRefusal.from == "Local file, unverified"
      && !(anyDraft.from + anyRefusal.from + (paths.decisions.last?.label ?? "")).contains("anyname")
      && jackets.drafts.allSatisfy { $0.from == "Local file, unverified" }, "\(anyDraft.from) | \(anyRefusal.from)")
check("O4. accepting names the parents and prerequisites it leaves out", PathStore.dropped(for: draft, keep: ["r1", "r2"], existing: [])
      == ["\u{201C}Introduction\u{201D} moves to the top level: its group \u{201C}How a poem opens\u{201D} is left out."],
      "\(PathStore.dropped(for: draft, keep: ["r1", "r2"], existing: []))")
func dupRefusal(_ r: Result<CheckedJacket, AgentInputError>) -> String { if case .failure(let e) = r { return "\(e.code) \(e.pointer)" }; return "ok" }
let dupJacket = dupRefusal(JacketCompiler.check(Data(#"{"format":"sanguine-jacket/1","edition":"\#(W)","seenRevision":0,"ground":"paper","ground":"ink","title":"accent","shapes":[{"kind":"circle","cx":1,"cy":1,"r":1,"fill":"ink"}]}"#.utf8)))
let dupPath: String = {
    let o = AgentJSON.parse(Data(#"{"draftID":"2d000000-0000-4000-8000-000000000007","path":{"format":"sanguine-path/1","tree":null,"baseRevision":0,"title":"A","title":"B","steps":[{"id":"s","kind":"step","label":"x"}]}}"#.utf8))!
    if case .failure(let e) = PathDraftChecker.check(o, knownEdition: { _ in true }, existing: { _ in nil }) { return "\(e.code) \(e.pointer)" }
    return "ok"
}()
check("O5. a repeated key is refused at its pointer, as the server does", dupJacket == "not_allowed /ground" && dupPath == "not_allowed /path/title", "\(dupJacket) | \(dupPath)")

// Step IDs are opaque data: a path-like ID is a JSON value only and never names a file.
drop("study", "opaque.json", #"{"draftID":"2d000000-0000-4000-8000-000000000008","path":{"format":"sanguine-path/1","tree":null,"baseRevision":0,"title":"Opaque IDs","steps":[{"id":"../../escape","kind":"branch","label":"Group"},{"id":"a/b c","kind":"step","label":"Do it","parent":"../../escape"}]}}"#)
_ = AgentInbox.take(libraryRoot: root, jackets: jackets, paths: paths, books: books)
let opaque = try paths.accept(pending("2d000000-0000-4000-8000-000000000008").reviewID, keep: ["../../escape", "a/b c"], checks: [:])
let pathFiles = (try FileManager.default.contentsOfDirectory(atPath: paths.root.path)).sorted()
let libraryFiles = Set(try FileManager.default.contentsOfDirectory(atPath: root.path))
check("path-like step IDs stay JSON values: the path file is named by its own UUID and nothing else is written",
      paths.path(opaque.pathID!)?.path.nodes.map(\.id) == ["../../escape", "a/b c"]
      && pathFiles.allSatisfy { $0.range(of: #"^[0-9a-f-]{36}\.json$"#, options: .regularExpression) != nil }
      && !libraryFiles.contains("escape") && !FileManager.default.fileExists(atPath: root.deletingLastPathComponent().appendingPathComponent("escape").path), "\(pathFiles)")

// MARK: Validator v3 text rules, the same cases the server gets below

struct TextCase { let name: String; let path: String; let want: String }
let joinedEmoji = String(repeating: #"👩\u200d💻"#, count: 26)
func pathText(title: String = #""Study""#, _ steps: String = #"{"id":"s","kind":"step","label":"Read"}"#) -> String {
    #"{"format":"sanguine-path/1","tree":null,"baseRevision":0,"title":\#(title),"steps":[\#(steps)]}"#
}
func reading(note: String) -> String { #"{"id":"r","kind":"reading","edition":"\#(H)","label":"Introduction","spine":1,"fragment":"","note":\#(note)}"# }
let textCases: [TextCase] = [
    TextCase(name: "Persian title with ZWNJ", path: pathText(title: #""می\u200cروم""#), want: "ok"),
    TextCase(name: "Hindi label with ZWJ", path: pathText(#"{"id":"s","kind":"step","label":"क्\u200dष"}"#), want: "ok"),
    TextCase(name: "emoji ZWJ sequence in a reading note", path: pathText(reading(note: #""👩\u200d💻""#)), want: "ok"),
    TextCase(name: "a title of joiners and a space only", path: pathText(title: #""\u200c \u200d""#), want: "invalid_text /title"),
    TextCase(name: "a label of one joiner", path: pathText(#"{"id":"s","kind":"step","label":"\u200d"}"#), want: "invalid_text /steps/0/label"),
    TextCase(name: "right-to-left override", path: pathText(title: #""A\u202eB""#), want: "invalid_text /title"),
    TextCase(name: "right-to-left isolate in a note", path: pathText(reading(note: #""x\u2067y""#)), want: "invalid_text /steps/0/note"),
    TextCase(name: "right-to-left mark", path: pathText(title: #""A\u200fB""#), want: "invalid_text /title"),
    TextCase(name: "zero width space", path: pathText(title: #""A\u200bB""#), want: "invalid_text /title"),
    TextCase(name: "80 scalars of joined emoji", path: pathText(title: "\"\(joinedEmoji)ab\""), want: "ok"),
    TextCase(name: "81 scalars of joined emoji", path: pathText(title: "\"\(joinedEmoji)abc\""), want: "invalid_text /title"),
    TextCase(name: "120-scalar label ending in e and a combining accent", path: pathText("{\"id\":\"s\",\"kind\":\"step\",\"label\":\"\(String(repeating: "海", count: 118))e\\u0301\"}"), want: "ok"),
    TextCase(name: "121-scalar label ending in e and a combining accent", path: pathText("{\"id\":\"s\",\"kind\":\"step\",\"label\":\"\(String(repeating: "海", count: 119))e\\u0301\"}"), want: "invalid_text /steps/0/label"),
    TextCase(name: "step ID in Persian with a space", path: pathText(#"{"id":"گام ۱","kind":"step","label":"Read"}"#), want: "ok"),
    TextCase(name: "step ID that looks like a path", path: pathText(#"{"id":"../../etc/passwd","kind":"step","label":"Read"}"#), want: "ok"),
    TextCase(name: "120-scalar step ID", path: pathText("{\"id\":\"\(String(repeating: "海", count: 120))\",\"kind\":\"step\",\"label\":\"Read\"}"), want: "ok"),
    TextCase(name: "121-scalar step ID", path: pathText("{\"id\":\"\(String(repeating: "海", count: 121))\",\"kind\":\"step\",\"label\":\"Read\"}"), want: "invalid_text /steps/0/id"),
    TextCase(name: "blank step ID", path: pathText(#"{"id":" ","kind":"step","label":"Read"}"#), want: "invalid_text /steps/0/id"),
    TextCase(name: "step ID with an override", path: pathText(#"{"id":"a\u202eb","kind":"step","label":"Read"}"#), want: "invalid_text /steps/0/id"),
    TextCase(name: "angle bracket", path: pathText(title: #""A<B""#), want: "invalid_text /title"),
    TextCase(name: "repeated key", path: #"{"format":"sanguine-path/1","tree":null,"baseRevision":0,"title":"A","title":"B","steps":[{"id":"s","kind":"step","label":"x"}]}"#, want: "not_allowed /title"),
    TextCase(name: "11 candidate authors", path: pathText(#"{"id":"c","kind":"reading","candidate":{"title":"Novel","authors":["a","a","a","a","a","a","a","a","a","a","a"]}}"#), want: "too_many_items /steps/0/candidate/authors"),
]
func localText(_ c: TextCase) -> String {
    guard let o = AgentJSON.parse(Data("{\"draftID\":\"2d000000-0000-4000-8000-0000000000ff\",\"path\":\(c.path)}".utf8)) else { return "unparsed" }
    switch PathDraftChecker.check(o, knownEdition: { $0 == H }, existing: { _ in nil }) {
    case .success: return "ok"
    case .failure(let e): return "\(e.code) \(e.pointer.hasPrefix("/path") ? String(e.pointer.dropFirst(5)) : e.pointer)"
    }
}
let textMisses = textCases.filter { localText($0) != $0.want }.map { "\($0.name): \(localText($0))" }
check("validator v3 text rules on this Mac: \(textCases.count) cases with joiners, controls and lengths", textMisses.isEmpty, textMisses.joined(separator: "; "))

let prefix198 = String(repeating: "海", count: 198)
let aria = { (t: String) in JacketCompiler.svg(fromHelper.checked!.spec, title: t, authors: [], theme: .named("Ink")) }
check("the jacket's accessible name keeps 200 scalars and cuts only between whole characters",
      aria(prefix198 + "e\u{301}").contains("aria-label=\"Jacket for \(prefix198)e\u{301}\"")
      && ["e\u{301}x", "👩\u{200d}💻x"].allSatisfy { aria(prefix198 + $0).contains("aria-label=\"Jacket for \(prefix198)…\"") })
let curves = String(repeating: " C 100.12 123.45 123.45 123.45 123.45 123.45", count: 46)
let dense = #"{"kind":"repeat","count":24,"shape":{"kind":"path","d":"M 0 0\#(curves)","stroke":"ink"}}"#
func drawing(_ shapes: String) -> Data { Data(#"{"format":"sanguine-jacket/1","edition":"\#(W)","seenRevision":4,"ground":"paper","title":"accent","shapes":[\#(shapes)]}"#.utf8) }
let twoDense = JacketCompiler.check(drawing("\(dense),\(dense)")), sevenDense = JacketCompiler.check(drawing(Array(repeating: dense, count: 7).joined(separator: ",")))
check("a dense drawing is refused before its SVG passes the server's 120 KiB budget", (try? twoDense.get().shapes) == 48 && dupRefusal(sevenDense) == "svg_too_large /shapes/2",
      dupRefusal(sevenDense))

// MARK: Owner review against a disposable server
// With --server URL SETUP_CODE_FILE: the server must hold copies of the same three EPUBs. The owner side uses the app's
// AccessClient (an owner pairing in device.json), ServerJacketReview and ServerPathReview. The agent side is this check calling the real /v1/agent routes with grant
// tokens it connects itself; it stands in for an agent CLI.

if let si = args.firstIndex(of: "--server"), si + 2 < args.count {
    // A real owner: the server's one-time setup code, a device code, and the device token, saved as this Mac's
    // device.json (mode 600) and loaded the way the app loads it. No legacy token.
    let base = URL(string: args[si + 1])!
    func form(_ p: String, _ pairs: [(String, String)]) async throws -> (Int, [String: Any]) {
        var req = URLRequest(url: base.appendingPathComponent(p))
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(pairs.map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")" }.joined(separator: "&").utf8)
        let (d, r) = try await URLSession(configuration: .ephemeral).data(for: req)
        return ((r as! HTTPURLResponse).statusCode, (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:])
    }
    func deviceToken(_ approve: (String) async throws -> Void) async throws -> [String: Any] {
        let (_, asked) = try await form("oauth/device_authorization", [("client_id", "sanguine-desktop"), ("device_name", "Check Mac")])
        try await approve(asked["user_code"] as? String ?? "")
        for _ in 0..<20 {
            let (code, t) = try await form("oauth/token", [("grant_type", "urn:ietf:params:oauth:grant-type:device_code"),
                                                          ("device_code", asked["device_code"] as? String ?? ""), ("client_id", "sanguine-desktop")])
            if code == 200 { return t }
            try await Task.sleep(nanoseconds: 5_500_000_000)
        }
        return [:]
    }
    func pairedDevice(_ t: [String: Any], at dir: URL) throws -> PairedDevice? {
        let info = t["sanguine"] as? [String: Any] ?? [:]
        let json: [String: Any] = ["origins": [args[si + 1]], "libraryName": "Disposable", "deviceID": info["device_id"] as? String ?? "",
                                   "name": info["name"] as? String ?? "", "role": info["role"] as? String ?? "", "scopes": info["scopes"] as? [String] ?? [],
                                   "pairedAt": ISO8601DateFormatter().string(from: Date()), "token": t["access_token"] as? String ?? ""]
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = PairedDevice.fileURL(root: dir)
        FileManager.default.createFile(atPath: url.path, contents: try JSONSerialization.data(withJSONObject: json), attributes: [.posixPermissions: 0o600])
        let device = try PairedDevice.load(root: dir)
        try device?.save(root: dir)  // as the app saves it: records that this Mac paired
        return device
    }
    let setupCode = try String(contentsOfFile: args[si + 2], encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    let ownerToken = try await deviceToken { userCode in
        var req = URLRequest(url: base.appendingPathComponent("v1/setup"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["setup_code": setupCode, "user_code": userCode])
        _ = try await URLSession(configuration: .ephemeral).data(for: req)
    }
    let ownerDevice = try pairedDevice(ownerToken, at: root)
    let legacy = try ServerConfig.loadLegacy(root: root)
    check("a real owner pairs with the server's setup code; no legacy token", ownerDevice?.isOwner == true && legacy == nil,
          "\(ownerDevice?.role ?? "none")")
    let owner = AccessClient.owner(root: root)!
    let review = ServerJacketReview(client: owner)
    func ownerJSON(_ m: String, _ p: String, _ body: Any? = nil) async throws -> (Int, [String: Any]) {
        let r = try await owner.send(m, String(p.dropFirst()), json: try body.map { try JSONSerialization.data(withJSONObject: $0) })
        return (r.status, (try? JSONSerialization.jsonObject(with: r.body) as? [String: Any]) ?? [:])
    }
    // A reader: another device, approved by the owner with sync only.
    let readerToken = try await deviceToken { userCode in
        let r = try await owner.send("GET", "v1/pairings", query: [URLQueryItem(name: "code", value: userCode)])
        let found = (try? JSONSerialization.jsonObject(with: r.body) as? [String: Any]) ?? [:]
        _ = try await ownerJSON("POST", "/v1/pairings/\(found["id"] as? String ?? "")/approve", ["name": "Reader Mac", "scopes": ["sync"]])
    }
    let readerDevice = try pairedDevice(readerToken, at: root.appendingPathComponent("reader-mac"))
    check("a reader pairs and gets no owner client on its Mac", readerDevice?.role == "reader" && AccessClient.owner(root: root.appendingPathComponent("reader-mac")) == nil,
          "\(readerDevice?.role ?? "none")")

    // The owner rule at owner review's entry point, AccessClient.owner(root:), the call the Jackets and Paths screens
    // make. Every home but the never-paired control also holds a valid legacy server.json, whose token reaches only a
    // local counter. Each home asks the way the screens do: list drafts if, and only if, it gets an owner client. Sync
    // must not fall back to that token either.
    let legacyCounter = try LegacyCounter()
    let legacyURL = "http://127.0.0.1:\(legacyCounter.port)"
    let legacyToken = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    func home(_ name: String) throws -> URL {
        let h = root.appendingPathComponent("owner-rule/\(name)")
        try FileManager.default.createDirectory(at: h, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let tokenFile = h.appendingPathComponent("legacy-token")
        FileManager.default.createFile(atPath: tokenFile.path, contents: Data(legacyToken.utf8), attributes: [.posixPermissions: 0o600])
        try JSONSerialization.data(withJSONObject: ["url": legacyURL, "tokenFile": tokenFile.path]).write(to: h.appendingPathComponent("server.json"))
        return h
    }
    /// Pairs a home the way the app does: `save` records that this Mac paired, then writes device.json.
    func paired(_ name: String, as device: PairedDevice) throws -> URL { let h = try home(name); try device.save(root: h); return h }
    @discardableResult func screensAsk(_ h: URL) async -> Bool {
        guard let c = AccessClient.owner(root: h) else { return false }
        _ = try? await ServerJacketReview(client: c).list(editions: { _ in nil })
        _ = try? await ServerPathReview.list(client: c)
        return true
    }
    func syncUsesLegacy(_ h: URL) -> Bool { ((try? ServerConfig.load(root: h)) ?? nil)?.url.absoluteString.hasPrefix(legacyURL) == true }

    // A second reader, removed by the owner on the server: its device.json stays on its Mac.
    let revokedToken = try await deviceToken { userCode in
        let r = try await owner.send("GET", "v1/pairings", query: [URLQueryItem(name: "code", value: userCode)])
        let found = (try? JSONSerialization.jsonObject(with: r.body) as? [String: Any]) ?? [:]
        _ = try await ownerJSON("POST", "/v1/pairings/\(found["id"] as? String ?? "")/approve", ["name": "Removed Mac", "scopes": ["sync"]])
    }
    let revokedDevice = try pairedDevice(revokedToken, at: root.appendingPathComponent("removed-mac"))!
    try await owner.remove(revokedDevice.deviceID)
    let revokedRefused = (try? await AccessClient(device: revokedDevice).send("GET", "v1/paths/drafts"))?.status == 401

    var cases: [(String, URL)] = []
    cases.append(("reader", try paired("reader", as: readerDevice!)))
    let gone = try paired("disconnected", as: readerDevice!)
    try PairedDevice.forget(root: gone)
    cases.append(("disconnected", gone))
    cases.append(("disconnected, read again as after a restart", gone))
    // A pairing an older build wrote without the paired-before record, on a Mac whose folder now refuses new files:
    // forget cannot record it, so it deletes nothing and the pairing stays.
    let old = try home("old-build")
    FileManager.default.createFile(atPath: PairedDevice.fileURL(root: old).path, contents: try Data(contentsOf: PairedDevice.fileURL(root: root.appendingPathComponent("reader-mac"))), attributes: [.posixPermissions: 0o600])
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: old.path)
    let oldForgetRefused = (try? PairedDevice.forget(root: old)) == nil
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: old.path)
    cases.append(("old-build pairing whose forget was refused", old))
    cases.append(("reader removed on the server", try paired("removed", as: revokedDevice)))
    let garbled = try home("unreadable")
    FileManager.default.createFile(atPath: PairedDevice.fileURL(root: garbled).path, contents: Data("{not json".utf8), attributes: [.posixPermissions: 0o600])
    cases.append(("unreadable device.json", garbled))
    let open = try paired("group-readable", as: ownerDevice!)
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: PairedDevice.fileURL(root: open).path)
    cases.append(("owner device.json readable by others", open))
    var granted: [String] = []
    for (name, h) in cases where await screensAsk(h) || syncUsesLegacy(h) { granted.append(name) }
    check("owner review gets no owner client beside a valid legacy token: \(cases.map(\.0).joined(separator: ", "))",
          granted.isEmpty && oldForgetRefused && FileManager.default.fileExists(atPath: PairedDevice.fileURL(root: old).path) && revokedRefused,
          "granted: \(granted.joined(separator: ", ")); forget refused \(oldForgetRefused); removed device refused \(revokedRefused)")
    check("zero legacy-token requests from those Macs", legacyCounter.count == 0, "\(legacyCounter.count)")
    let ownerHome = try paired("paired-owner", as: ownerDevice!)
    let ownerListed = (try? await ServerJacketReview(client: AccessClient.owner(root: ownerHome)!).list(editions: { _ in nil })) != nil
    check("control: a paired owner beside a legacy token reviews with its pairing, not the token", ownerListed && legacyCounter.count == 0,
          "\(legacyCounter.count)")
    let neverHome = try home("never-paired")
    check("control: a Mac that never paired still uses its legacy owner token", await screensAsk(neverHome) && legacyCounter.count >= 1, "\(legacyCounter.count)")
    func agentJSON(_ token: String?, _ m: String, _ p: String, _ body: Any? = nil) async throws -> (Int, [String: Any]) {
        var req = URLRequest(url: URL(string: args[si + 1] + p)!)
        req.httpMethod = m
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body { req.httpBody = try JSONSerialization.data(withJSONObject: body); req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (d, r) = try await URLSession(configuration: .ephemeral).data(for: req)
        return ((r as! HTTPURLResponse).statusCode, (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:])
    }
    let items = (try await ownerJSON("GET", "/v1/books")).1["items"] as? [[String: Any]] ?? []
    var serverBook: [String: [String: Any]] = [:]
    for it in items { if let id = it["id"] as? Int, let one = try? await ownerJSON("GET", "/v1/books/\(id)").1, let dg = one["digest"] as? String { serverBook[dg] = one } }
    check("the server holds the same three editions", [hia, moby, wp].allSatisfy { serverBook[$0.digest] != nil }, "\(serverBook.keys.sorted())")
    let wpID = serverBook[wp.digest]!["id"] as! Int, mobyID = serverBook[moby.digest]!["id"] as! Int
    var tokens: [String] = []
    for name in ["Jacket helper", "Night owl"] {
        let (s, issued) = try await ownerJSON("POST", "/v1/agents", ["name": name, "operations": ["books.details", "jackets.draft"],
                                                                     "editions": [wp.digest, moby.digest], "expires_in": 3600])
        let code = issued["code"] as? String ?? ""
        let (c, conn) = try await agentJSON(nil, "POST", "/v1/agent/connect", ["code": code])
        if s == 201 && c == 201, let t = conn["token"] as? String { tokens.append(t) }
    }
    check("two grants connect through the real routes", tokens.count == 2)
    func draft(_ id: String, _ book: Int, _ edition: String, _ shape: [String: Any]) -> [String: Any] {
        ["draftID": id, "book": book, "spec": ["format": "sanguine-jacket/1", "edition": edition, "seenRevision": 0, "ground": "paper", "title": "accent", "shapes": [shape]]]
    }
    let circle: [String: Any] = ["kind": "circle", "cx": 70, "cy": 56, "r": 30, "fill": "accent"]
    let bar: [String: Any] = ["kind": "rect", "x": 0, "y": 80, "w": 140, "h": 32, "fill": "ink"]
    let posts = [try await agentJSON(tokens[0], "POST", "/v1/agent/jackets/drafts", draft("6f0b0000-0000-4000-8000-000000000001", wpID, wp.digest, circle)),
                 try await agentJSON(tokens[1], "POST", "/v1/agent/jackets/drafts", draft("6f0b0000-0000-4000-8000-000000000001", mobyID, moby.digest, bar)),
                 try await agentJSON(tokens[0], "POST", "/v1/agent/jackets/drafts", draft("6f0b0000-0000-4000-8000-000000000002", mobyID, moby.digest, circle))]
    check("agents send three drafts", posts.map(\.0) == [201, 201, 201], "\(posts)")
    let editionsByBook: [Int: Set<String>] = Dictionary(uniqueKeysWithValues: serverBook.values.compactMap { b in
        (b["id"] as? Int).map { ($0, Set([b["digest"] as? String ?? "", b["edition"] as? String ?? ""].filter { !$0.isEmpty })) } })
    let pending = try await review.list(editions: { editionsByBook[$0] })
    check("the owner sees three drafts, each with its own review ID, two named with one draft ID", pending.count == 3 && Set(pending.map(\.id)).count == 3
          && pending.filter { $0.draftID == "6f0b0000-0000-4000-8000-000000000001" }.count == 2, "\(pending.map { "\($0.id) \($0.draftID)" })")
    check("this Mac checks every listed spec again", pending.allSatisfy { if case .success = $0.checked { return true }; return false })
    let asReader = ServerJacketReview(client: AccessClient(origin: base, token: Secret(readerToken["access_token"] as? String ?? ""), transport: PinnedTransport(pin: nil)))
    var readerList = "listed", readerDecide = "decided"
    do { _ = try await asReader.list(editions: { _ in nil }) } catch { readerList = "\(error)" }
    do { _ = try await asReader.decide([(pending[0], true)]) } catch { readerDecide = "\(error)" }
    let untouched = try await review.list(editions: { editionsByBook[$0] })
    check("the library refuses a reader's jacket list and decision, with the owner-only message, and nothing changes",
          readerList == readerDecide && readerList.contains("Only an owner device") && untouched.map(\.id) == pending.map(\.id), "\(readerList) | \(readerDecide)")
    let catalog = try await review.books()
    check("the owner reads every server book with its raw title and author list", catalog.count == serverBook.count
          && catalog.allSatisfy { b in serverBook[b.digest]?["title"] as? String == b.title && serverBook[b.digest]?["authors"] as? [String] ?? [] == b.authors },
          "\(catalog.count) of \(serverBook.count)")
    let a = pending.first { $0.draftID == "6f0b0000-0000-4000-8000-000000000001" && $0.book == wpID }!, b = pending.first { $0.draftID == "6f0b0000-0000-4000-8000-000000000001" && $0.book == mobyID }!
    let decisionID = UUID().uuidString.lowercased()
    let dec = try await review.decide([(a, true), (b, true)], decisionID: decisionID)
    let replay = try await review.decide([(a, true), (b, true)], decisionID: decisionID)
    check("bulk accept is one decision and a retry gets the first receipt", dec.changed.count == 2 && replay == dec, "\(dec)")
    let wpInfo = serverBook[wp.digest]!
    let serverSVG = try await review.svg(book: wpID, theme: "Night")
    if case .success(let c) = a.checked {
        let mine = JacketCompiler.svg(c.spec, title: wpInfo["title"] as? String ?? "", authors: wpInfo["authors"] as? [String] ?? [], theme: .named("Night"))
        check("the server's jacket SVG equals this Mac's compile, byte for byte", serverSVG == Data(mine.utf8),
              "server \(serverSVG?.count ?? -1) bytes, mine \(mine.utf8.count)")
    }
    try await review.useOriginal(book: mobyID)
    let undone = try await review.undo(decisionID)
    check("undo restores War and Peace and leaves Moby-Dick, changed later, untouched", undone.untouched == [mobyID]
          && undone.changed == [.init(book: wpID, from: a.id, to: nil)], "\(undone)")
    let afterUndo = try await review.svg(book: wpID, theme: "Blood")
    check("War and Peace is back to its original cover", afterUndo == nil)
    let again = try await review.list(editions: { editionsByBook[$0] })
    check("the restored draft waits again; the untouched one stays accepted", Set(again.map(\.id)) == Set(pending.map(\.id)).subtracting([b.id]),
          "\(again.map(\.id)) vs \(pending.map(\.id))")
    let status = try await agentJSON(tokens[0], "GET", "/v1/agent/jackets/drafts/6f0b0000-0000-4000-8000-000000000001")
    check("the agent sees only its draft's status", status.0 == 200 && status.1["status"] as? String == "pending" && status.1["spec"] == nil, "\(status)")
    let skip = try await review.decide([(again.first { $0.draftID == "6f0b0000-0000-4000-8000-000000000002" }!, false)])
    let left = try await review.list(editions: { editionsByBook[$0] })
    check("skip is a decision too", skip.changed.isEmpty && left.map(\.id) == [a.id], "\(left.map(\.id))")

    // Path drafts: the same text cases as above, through the real agent route, must get the same answer.
    func agentRaw(_ token: String, _ p: String, _ body: String) async throws -> (Int, [String: Any]) {
        var req = URLRequest(url: URL(string: args[si + 1] + p)!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(body.utf8)
        let (d, r) = try await URLSession(configuration: .ephemeral).data(for: req)
        return ((r as! HTTPURLResponse).statusCode, (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:])
    }
    let (gs, pg) = try await ownerJSON("POST", "/v1/agents", ["name": "Path parity", "operations": ["books.contents", "paths.draft"],
                                                             "editions": [hia.digest], "expires_in": 3600])
    let pathToken = try await agentJSON(nil, "POST", "/v1/agent/connect", ["code": pg["code"] as? String ?? ""]).1["token"] as? String ?? ""
    check("a path grant connects", gs == 201 && !pathToken.isEmpty)
    var serverMisses: [String] = [], sentOK: [String] = []
    for c in textCases {
        let id = UUID().uuidString.lowercased()
        let (code, reply) = try await agentRaw(pathToken, "/v1/agent/paths/drafts", "{\"draftID\":\"\(id)\",\"path\":\(c.path)}")
        let got = code == 201 ? "ok" : "\(reply["code"] as? String ?? "?") \(reply["pointer"] as? String ?? "?")"
        if got != c.want || got != localText(c) { serverMisses.append("\(c.name): server \(code) \(got), Mac \(localText(c))") }
        if code == 201 { sentOK.append(id) }
    }
    check("validator v3 parity: the server and this Mac give the same answer in all \(textCases.count) text cases", serverMisses.isEmpty,
          serverMisses.joined(separator: "; "))

    // Path drafts from the server reach owner review on this Mac, keyed by the server's review ID.
    let studyID = "2d000000-0000-4000-8000-0000000000aa"
    let study = #"{"draftID":"\#(studyID)","path":{"format":"sanguine-path/1","tree":null,"baseRevision":0,"title":"From the server","steps":[{"id":"b","kind":"branch","label":"Hiawatha"},{"id":"r","kind":"reading","parent":"b","edition":"\#(H)","label":"Introduction","spine":1,"fragment":"","quote":"With their frequent repetitions,"},{"id":"q","kind":"reading","parent":"b","edition":"\#(H)","label":"Introduction","spine":1,"fragment":"","quote":"the"}]}}"#
    let posted = try await agentRaw(pathToken, "/v1/agent/paths/drafts", study)
    let listed = try await ServerPathReview.list(client: owner)
    let took = ServerPathReview.take(listed, store: paths, knownEdition: { $0 == H })
    let fromServer = paths.drafts.first { $0.draftID == studyID }
    check("the owner lists server path drafts and takes them with the server's review ID and the agent's name",
          posted.0 == 201 && took.received == sentOK.count + 1 && fromServer != nil
          && listed.contains { $0.reviewID == fromServer!.reviewID } && fromServer!.from == "agent \u{201C}Path parity\u{201D}", "\(posted) \(took)")
    let retook = ServerPathReview.take(try await ServerPathReview.list(client: owner), store: paths, knownEdition: { $0 == H })
    check("taking the list again adds nothing", retook.received == 0 && retook.known == took.received, "\(retook)")
    if let fs = fromServer {
        let sc = resolver.check(fs.steps)
        check("this Mac resolves the server draft: the unique quote verifies, the repeated one is unresolved",
              sc["r"]?.state == .verified && sc["q"]?.state == .unresolved, "\(sc.mapValues(\.state))")
        let dec = try paths.accept(fs.reviewID, keep: Set(fs.steps.map(\.id)), checks: sc)
        check("accepting it writes a path on this Mac with only the verified place", paths.path(dec.pathID!)?.path.nodes.map(\.id) == ["b", "r"])
        let pathCount = paths.paths.count
        let again = ServerPathReview.take(try await ServerPathReview.list(client: owner), store: paths, knownEdition: { $0 == H })
        check("refreshing the still-pending server list never accepts it twice on this Mac", again.received == 0 && paths.paths.count == pathCount
              && paths.draft(fs.reviewID)?.status == "partlyAccepted" && !paths.pending.contains { $0.reviewID == fs.reviewID }, "\(again)")
        let agentView = try await agentJSON(pathToken, "GET", "/v1/agent/paths/drafts/\(studyID)")
        check("missing route: the server has no path decision route, so the agent still sees pending", agentView.1["status"] as? String == "pending", "\(agentView)")
    }

    // A long escaped title that crosses the 200-scalar boundary in the middle of a joined emoji, and one that ends
    // exactly at 200 with a combining accent: the server's SVG must equal this Mac's compile byte for byte.
    for (prefix, want) in [("Tom & Jerry's \"<Odd>\" cut", "…"), ("Tom & Jerry's \"<Odd>\" exact", "e\u{301}")] {
        guard let book = serverBook.values.first(where: { ($0["title"] as? String ?? "").hasPrefix(prefix) }), let id = book["id"] as? Int,
              let digest = book["digest"] as? String, let title = book["title"] as? String else {
            check("the server holds the \(prefix) EPUB from scripts/retitle-epub.py", false, "import it with the server's books"); continue
        }
        let (_, jg) = try await ownerJSON("POST", "/v1/agents", ["name": "Long title", "operations": ["jackets.draft"], "editions": [digest], "expires_in": 3600])
        let jt = try await agentJSON(nil, "POST", "/v1/agent/connect", ["code": jg["code"] as? String ?? ""]).1["token"] as? String ?? ""
        let sent = try await agentJSON(jt, "POST", "/v1/agent/jackets/drafts", draft(UUID().uuidString.lowercased(), id, digest, circle))
        let mine = try await review.list(editions: { $0 == id ? [digest] : nil }).first { $0.book == id }
        guard sent.0 == 201, let mine, case .success(let c) = mine.checked else { check("the \(prefix) jacket draft arrives", false, "\(sent)"); continue }
        _ = try await review.decide([(mine, true)])
        let server = try await review.svg(book: id, theme: "Night")
        let local = JacketCompiler.svg(c.spec, title: title, authors: book["authors"] as? [String] ?? [], theme: .named("Night"))
        let label = String(decoding: server ?? Data(), as: UTF8.self).components(separatedBy: "aria-label=\"").dropFirst().first?.components(separatedBy: "\"").first ?? ""
        check("\(prefix): \(title.unicodeScalars.count) scalars, the server's SVG equals this Mac's byte for byte", server == Data(local.utf8)
              && label.unicodeScalars.count <= 11 + 200 * 6 && label.hasSuffix(want == "…" ? "…" : "e\u{301}"),
              "server \(server?.count ?? -1) bytes, mine \(local.utf8.count), label ends \(label.suffix(3))")
    }
}

// MARK: Nothing touched the books or the reader's places

check("library.json, with every chosen position, is unchanged", (try? Data(contentsOf: root.appendingPathComponent("library.json"))) == progressBefore)
check("every original EPUB still matches its digest", [hia, moby, wp].allSatisfy { (try? store.verify($0.digest)) != nil })

print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)

/// Counts HTTP requests that carry the legacy token, on a loopback port. Answers every request with an empty object.
final class LegacyCounter: @unchecked Sendable {
    private let listener: NWListener
    private let lock = NSLock()
    private var seen = 0
    private let queue = DispatchQueue(label: "legacy-counter")
    var count: Int { lock.withLock { seen } }
    var port: UInt16 { listener.port?.rawValue ?? 0 }

    init() throws {
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { [unowned self] conn in
            conn.start(queue: self.queue)
            conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, _, _ in
                if let data, let text = String(data: data, encoding: .utf8),
                   text.range(of: "\r\nauthorization: bearer ", options: .caseInsensitive) != nil { self.lock.withLock { self.seen += 1 } }
                let reply = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}"
                conn.send(content: Data(reply.utf8), completion: .contentProcessed { _ in conn.cancel() })
            }
        }
        listener.start(queue: queue)
        for _ in 0..<100 where listener.port == nil || listener.port?.rawValue == 0 { Thread.sleep(forTimeInterval: 0.02) }
    }
}
