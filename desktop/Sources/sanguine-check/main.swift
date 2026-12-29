import CryptoKit
import Foundation
import SanguineCore

// sanguine-check DESK FONT_PREFIX EPUB [--server]
// Exercises the desk protocol, the spread logic, the library store and, with --server, sync against the server
// named by SANGUINE_SERVER_CONFIG. Uses SANGUINE_HOME (required) for all library state. Prints one line per check.

signal(SIGPIPE, SIG_IGN)
let args = CommandLine.arguments
guard args.count >= 4, let home = ProcessInfo.processInfo.environment["SANGUINE_HOME"] else {
    FileHandle.standardError.write("usage: SANGUINE_HOME=DIR sanguine-check DESK FONT_PREFIX EPUB [--server]\n".data(using: .utf8)!)
    exit(2)
}
let desk = URL(fileURLWithPath: args[1]), fonts = args[2], epub = URL(fileURLWithPath: args[3])
let withServer = args.contains("--server")
var failures = 0

func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    print("\(ok ? "PASS" : "FAIL")  \(name)\(detail.isEmpty ? "" : "  — \(detail)")")
    if !ok { failures += 1 }
}

func hash(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

let s600 = PageSettings(width: 600, height: 800, size: 24, margin: 32)

// Library: immutable copy keyed by digest, deduplicated, verified.
let store = try LibraryStore(root: URL(fileURLWithPath: home))
let rec = try store.admit(epub)
let again = try store.admit(epub)
let digest = try LibraryStore.sha256(epub)
check("library copy is named by SHA-256", rec.digest == digest && FileManager.default.fileExists(atPath: store.fileURL(digest).path))
check("same bytes admitted twice keep one record", again.digest == rec.digest && store.books.filter { $0.digest == digest }.count == 1)
let mode = (try FileManager.default.attributesOfItem(atPath: store.fileURL(digest).path)[.posixPermissions] as? Int) ?? 0
check("stored copy is read-only", mode & 0o222 == 0, String(mode, radix: 8))
check("metadata read from the package", !rec.title.isEmpty, "\(rec.title) / \(rec.author)")
do {
    _ = try store.admit(epub, expected: String(repeating: "0", count: 64))
    check("wrong expected digest refused", false)
} catch { check("wrong expected digest refused", "\(error)".contains("fingerprint")) }
check("verify passes on the stored copy", (try? store.verify(digest)) != nil)

// Engine protocol.
let e = try DeskEngine(executable: desk, epub: store.fileURL(digest), fontPrefix: fonts)
let first = try e.open(s600, progress: "")
check("open draws 600 × 800 grayscale", first.width == 600 && first.height == 800 && first.pixels.count == 480_000)
let inked = first.pixels.filter { $0 < 128 }.count
check("first page has ink on white", inked > 500 && first.pixels.filter { $0 == 255 }.count > 200_000, "\(inked) dark pixels")
let atStart = try e.back()
check("back at the start returns the same page", atStart.progress == first.progress && atStart.pixels == first.pixels)
let p2 = try e.next()
check("next moves", p2.progress != first.progress, p2.progress)
let p3 = try e.next()
let p2b = try e.back()
check("back returns the same pixels", p2b.pixels == p2.pixels && p2b.progress == p2.progress)
_ = p3
let noteMiss = try e.note(x: 1, y: 1)
check("note at an empty corner is empty", noteMiss.text.isEmpty && !noteMiss.link)
let small = PageSettings(width: 480, height: 640, size: 30, margin: 28)
let r1 = try e.resize(small)
check("resize answers at the new size", r1.width == 480 && r1.height == 640 && r1.pixels.count == 480 * 640)
let back600 = try e.resize(s600)
check("resize back keeps the passage", back600.spine == p2.spine, "\(back600.progress)")
do { _ = try e.open(s600, progress: "sanguine:1:0:0:" + String(repeating: "f", count: 64)); check("a wrong chapter fingerprint is refused", false) }
catch let err as EngineError { check("a wrong chapter fingerprint is refused", err.isRefusal, "\(err)") }
do { _ = try e.open(s600, progress: "/body/DocFragment[3]"); check("a foreign locator is refused", false) }
catch let err as EngineError { check("a foreign locator is refused", err.isRefusal, "\(err)") }
let bigStart = Date()
let big = try e.resize(PageSettings(width: 1872, height: 2530, size: 40, margin: 64))
let bigMs = Int(Date().timeIntervalSince(bigStart) * 1000)
check("a 1872 × 2530 page arrives quickly", big.pixels.count == 1872 * 2530 && bigMs < 300, "\(bigMs) ms")
e.close()
check("EOF ends the engine", !e.isRunning)
check("plain HTTP only to private hosts", ServerConfig.isPrivateHost("100.87.43.63") && ServerConfig.isPrivateHost("127.0.0.1")
      && !ServerConfig.isPrivateHost("100.128.0.1") && !ServerConfig.isPrivateHost("example.com") && !ServerConfig.isPrivateHost("8.8.8.8"))

// Spread: two facing pages, deliberate turns, resize around the left page.
let e2 = try DeskEngine(executable: desk, epub: store.fileURL(digest), fontPrefix: fonts)
let sp = Spread(engine: e2)
try sp.open(s600, progress: "", twoUp: true)
check("spread opens two pages", sp.left?.progress == first.progress && sp.right?.progress == p2.progress)
var turns = 0
var seen = Set<String>()
while try sp.next() { turns += 1; seen.insert(sp.left!.progress); if turns > 400 { break } }
let movedPastEnd = try sp.next()
check("spread reaches the end and stops", turns > 0 && turns < 400 && !movedPastEnd, "\(turns) turns")
var backs = 0
while try sp.back() { backs += 1; if backs > 400 { break } }
check("spread returns to the first page", sp.left?.progress == first.progress, "\(backs) turns back")
try sp.next()
let leftBefore = sp.left!.progress
try sp.resize(PageSettings(width: 500, height: 700, size: 26, margin: 30), twoUp: false)
check("single-page resize anchors the left page", sp.right == nil && sp.left!.width == 500 && sp.left!.spine == spineOf(leftBefore))
e2.close()

// Restart: a saved position reopens the same page in a fresh process.
let e3 = try DeskEngine(executable: desk, epub: store.fileURL(digest), fontPrefix: fonts)
_ = try e3.open(s600, progress: "")
_ = try e3.next(); let saved = try e3.next()
e3.close()
var r = store.record(digest)!
r.progress = saved.progress; r.percentage = saved.percentage
store.update(r)
let store2 = try LibraryStore(root: URL(fileURLWithPath: home))
let restored = store2.record(digest)!.progress!
_ = try store2.verify(digest)
let e4 = try DeskEngine(executable: desk, epub: store2.fileURL(digest), fontPrefix: fonts)
let resumed = try e4.open(s600, progress: restored)
check("restart resumes the same page", resumed.progress == saved.progress && hash(resumed.pixels) == hash(saved.pixels), restored)
e4.close()

func spineOf(_ p: String) -> Int { Int(p.split(separator: ":")[2]) ?? -1 }

// Hostile metadata is cleaned before display.
check("metadata cleaning strips controls and overrides", EPUBMetadata.clean("A\u{202E}b\u{0007}c\n\n  d") == "Abc d")
check("metadata cleaning caps length", EPUBMetadata.clean(String(repeating: "x", count: 5000)).count == 200)

if withServer {
    let sema = DispatchSemaphore(value: 0)
    Task {
        defer { sema.signal() }
        do {
            guard let config = try ServerConfig.load(root: store.root) else { check("server configured", false); return }
            let client = SyncClient(config: config, root: store.root)
            try await client.refreshCatalog()
            let books = client.snapshot().books.values.sorted { $0.id < $1.id }
            check("server lists books", !books.isEmpty, books.map { $0.title }.joined(separator: " | "))
            try await client.pull()
            check("change log pulled to a cursor", client.snapshot().cursor != nil)
            guard let book = books.first(where: { $0.digest == digest }) ?? books.first else { return }
            let tmp = try await client.download(book, into: store.root)
            let admitted = try store.admit(tmp, expected: book.digest, serverID: book.id, title: book.title, author: book.authors)
            try? FileManager.default.removeItem(at: tmp)
            check("download admitted only with the server digest", admitted.digest == book.digest)
            // Choose a position and push it; the receipt confirms it.
            let e5 = try DeskEngine(executable: desk, epub: store.fileURL(book.digest), fontPrefix: fonts)
            _ = try e5.open(s600, progress: "")
            let chosen = try e5.next()
            e5.close()
            try client.choose(book, progress: chosen.progress, percentage: chosen.percentage)
            try await client.push()
            let head = client.snapshot().heads[book.progressID]
            check("pushed choice is confirmed", head?.progress == chosen.progress && client.snapshot().inflight.isEmpty, "revision \(head?.revision ?? -1)")
            // Exact retry of the same operation returns the same receipt and writes nothing.
            // Then a stale choice (old base revision) must come back for review, not overwrite.
            var s = client.snapshot()
            let staleID = UUID().uuidString.lowercased()
            let stale = PendingOperation(operationID: staleID, progress: first.progress, percentage: 0,
                                         baseRevision: 0, body: try JSONSerialization.data(withJSONObject: [
                                            "operationID": staleID, "deviceID": s.deviceID, "entityID": book.progressID,
                                            "baseRevision": 0, "kind": "progress", "action": "upsert", "edition": book.edition,
                                            "patch": ["percentage": 0, "progress": first.progress]], options: [.sortedKeys]))
            if (head?.revision ?? 0) > 0 {
                try client.mutateForCheck { $0.inflight[book.progressID] = stale }
                try await client.push()
                s = client.snapshot()
                check("stale choice becomes a visible conflict", s.conflicts[book.progressID] != nil && s.heads[book.progressID]?.progress == chosen.progress)
                try client.resolve(book, keepMine: false)
                try await client.pull()
                check("resolving keeps the confirmed position", client.snapshot().heads[book.progressID]?.progress == chosen.progress && client.snapshot().conflicts.isEmpty)
            }
            try await annotationChecks(client, book)
            try await busyChecks(book)
        } catch {
            check("server round trip", false, "\(error)")
        }
    }
    sema.wait()
}

/// Highlight sync against the live server. Writes only to the disposable test server.
func annotationChecks(_ client: SyncClient, _ book: ServerBook) async throws {
    let hash = "704f0fb0dd187d67c6b8b2ef75a175bc9cce2fc9417d5f46d0b69998fcfbf98c"
    let hs = HighlightStore(libraryRoot: store.root)
    let h = Highlight(id: UUID().uuidString.lowercased(), start: Position.make(spine: 1, offset: 0, hash: hash),
                      end: Position.make(spine: 1, offset: 40, hash: hash), quote: "Should you ask me, whence these stories?",
                      spine: 1, color: "yellow", created: Date(), updated: Date(), extra: nil)
    check("highlight satisfies the contract", h.isValid && h.quote.utf8.count == 40)
    try hs.put(book.digest, h)
    check("highlight persists by digest", HighlightStore(libraryRoot: store.root).get(book.digest, h.id)?.sameContent(h) == true)
    let bad = Highlight(id: "x", start: h.start, end: Position.make(spine: 2, offset: 4, hash: hash), quote: "q", spine: 1,
                        color: "pink", created: Date(), updated: Date(), extra: nil)
    check("cross-chapter or unknown-color highlight refused", !bad.isValid)

    try client.queueAnnotation(id: h.id, edition: book.edition, action: "upsert", patch: h.patch)
    try await client.push()
    var s = client.snapshot()
    let rev1 = s.annBase[h.id] ?? -1
    check("highlight upsert confirmed", rev1 > 0 && s.annInflight.isEmpty && s.annQueued.isEmpty, "revision \(rev1)")
    let head = s.annotations[h.id]?.object ?? [:]
    let loc = head["locator"] as? [String: Any]
    check("server stores quote, spine, color and locator", head["quote"] as? String == h.quote && (head["spine"] as? Int) == 1
          && head["color"] as? String == "yellow" && loc?["start"] as? String == h.start && loc?["end"] as? String == h.end)

    // A lost reply: the same request again must give the same receipt and write nothing new.
    var recolored = h
    recolored.color = "green"
    try client.queueAnnotation(id: h.id, edition: book.edition, action: "upsert", patch: recolored.patch)
    try await client.push()
    let rev2 = client.snapshot().annBase[h.id] ?? -1
    check("recolor confirmed on a newer revision", rev2 > rev1, "\(rev1) → \(rev2)")

    // Another device changes the color; this Mac then sends a stale color change from revision rev2's base.
    let other = try await otherDevice(client, entity: h.id, edition: book.edition, base: rev2, patch: ["color": "blue"])
    try client.mutateForCheck { s in s.annQueued[h.id] = QueuedAnnotation(action: "upsert", edition: book.edition,
        patch: try? JSONSerialization.data(withJSONObject: ["quote": h.quote, "spine": 1, "color": "red", "locator": h.locator], options: [.sortedKeys])) }
    try await client.push()
    s = client.snapshot()
    check("stale color change kept for review, not applied", s.annConflicts[h.id] != nil, "other device revision \(other)")
    try await client.pull()
    s = client.snapshot()
    let serverColor = s.annotations[h.id]?.object["color"] as? String
    check("server still holds the other device's color", serverColor == "blue", serverColor ?? "-")
    try client.resolveAnnotation(id: h.id, keepMine: false)
    let changed = try client.drainAnnotationChanges()
    check("choosing the other version marks it for the app", changed.contains(h.id) && client.snapshot().annConflicts.isEmpty)

    // Exact retry with the same operation ID returns the original receipt.
    let opID = UUID().uuidString.lowercased()
    let body = try JSONSerialization.data(withJSONObject: ["operationID": opID, "deviceID": s.deviceID, "entityID": h.id,
        "baseRevision": s.annotations[h.id]?.revision ?? 0, "kind": "annotation", "action": "upsert", "edition": book.edition,
        "patch": ["color": "purple"]], options: [.sortedKeys])
    try client.mutateForCheck { $0.annInflight[h.id] = PendingAnnotation(operationID: opID, action: "upsert", edition: book.edition, patch: nil, body: body) }
    try await client.push()
    let first = client.snapshot().annBase[h.id]
    try client.mutateForCheck { $0.annInflight[h.id] = PendingAnnotation(operationID: opID, action: "upsert", edition: book.edition, patch: nil, body: body) }
    try await client.push()
    check("retry of a sent change reuses its receipt", client.snapshot().annBase[h.id] == first && first != nil, "\(first ?? -1)")

    // A Calibre-style annotation from elsewhere is listed but never changed.
    let foreignID = UUID().uuidString.lowercased()
    _ = try await otherDevice(client, entity: foreignID, edition: book.edition, base: 0,
                              patch: ["quote": "Foreign quote", "spine": 1, "color": "yellow", "locator": ["cfi": "epubcfi(/6/4!/4/2)"]])
    try await client.pull()
    s = client.snapshot()
    check("foreign annotation is not a Sanguine highlight", s.annotations[foreignID] != nil
          && Highlight.fromServer(id: foreignID, data: s.annotations[foreignID]!.object) == nil)
    check("nothing queued for the foreign annotation", s.annQueued[foreignID] == nil && s.annInflight[foreignID] == nil)

    // Delete.
    try client.queueAnnotation(id: h.id, edition: book.edition, action: "delete", patch: nil)
    try await client.push()
    try await client.pull()
    check("delete reaches the server", client.snapshot().annotations[h.id]?.deleted == true)
    // A never-synced highlight deleted locally sends nothing.
    let local = UUID().uuidString.lowercased()
    try client.queueAnnotation(id: local, edition: book.edition, action: "upsert", patch: h.patch)
    try client.queueAnnotation(id: local, edition: book.edition, action: "delete", patch: nil)
    check("unsent highlight deleted locally sends nothing", client.snapshot().annQueued[local] == nil)

    let h2 = Highlight(id: UUID().uuidString.lowercased(), start: h.start, end: h.end, quote: h.quote, spine: 1, color: "yellow",
                       created: Date(), updated: Date(), extra: nil)
    func full(_ color: String) -> [String: Any] { var p = h2.patch; p["color"] = color; return p }
    // The newest local intent survives a review: an edit made while a stale write is in flight, or while it waits for review.
    func plantStale(_ id: String, color: String, base: Int, send: Bool) async throws -> String {
        let op = UUID().uuidString.lowercased()
        let body = try JSONSerialization.data(withJSONObject: ["operationID": op, "deviceID": client.snapshot().deviceID, "entityID": id,
            "baseRevision": base, "kind": "annotation", "action": "upsert", "edition": book.edition, "patch": full(color)], options: [.sortedKeys])
        try client.mutateForCheck { $0.annInflight[id] = PendingAnnotation(operationID: op, action: "upsert", edition: book.edition,
            patch: try? JSONSerialization.data(withJSONObject: full(color), options: [.sortedKeys]), body: body) }
        if send { _ = try await client.request("POST", "v1/operations", body: body) }  // sent, reply lost
        return op
    }
    func serverHead(_ id: String) async throws -> AnnotationHead? { try await client.pull(); return client.snapshot().annotations[id] }
    func conflictColor(_ id: String) -> String? {
        client.snapshot().annConflicts[id]?.patch.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["color"] as? String
    }
    try client.queueAnnotation(id: h2.id, edition: book.edition, action: "upsert", patch: h2.patch)
    try await client.push()
    var cur = try await serverHead(h2.id)?.revision ?? 0
    _ = try await otherDevice(client, entity: h2.id, edition: book.edition, base: cur, patch: ["color": "blue"])
    _ = try await plantStale(h2.id, color: "red", base: cur, send: false)
    try client.queueAnnotation(id: h2.id, edition: book.edition, action: "upsert", patch: full("green"))
    try await client.push()
    check("edit made while a stale write was in flight is the one under review", conflictColor(h2.id) == "green"
          && client.snapshot().annQueued[h2.id] == nil, conflictColor(h2.id) ?? "-")
    try client.queueAnnotation(id: h2.id, edition: book.edition, action: "upsert", patch: full("purple"))
    try await client.push()
    let stillBlue = try await serverHead(h2.id)?.object["color"] as? String
    check("edit made during review replaces the reviewed version and sends nothing", conflictColor(h2.id) == "purple"
          && client.snapshot().annQueued[h2.id] == nil && stillBlue == "blue", stillBlue ?? "-")
    try client.resolveAnnotation(id: h2.id, keepMine: true)
    try await client.push()
    let kept = try await serverHead(h2.id)?.object["color"] as? String
    check("keeping this Mac's sends the newest edit", kept == "purple", kept ?? "-")

    // Lost reply found on replay, with a later edit queued meanwhile.
    cur = try await serverHead(h2.id)?.revision ?? 0
    _ = try await otherDevice(client, entity: h2.id, edition: book.edition, base: cur, patch: ["color": "blue"])
    _ = try await plantStale(h2.id, color: "red", base: cur, send: true)
    try client.queueAnnotation(id: h2.id, edition: book.edition, action: "upsert", patch: full("yellow"))
    try await client.pull()
    let replayed = client.snapshot()
    check("replayed review keeps the later edit", conflictColor(h2.id) == "yellow" && replayed.annInflight[h2.id] == nil
          && replayed.annQueued[h2.id] == nil, conflictColor(h2.id) ?? "-")

    // Delete during review, then keep this Mac's: the delete wins, not the older color.
    try client.queueAnnotation(id: h2.id, edition: book.edition, action: "delete", patch: nil)
    check("delete during review becomes the reviewed version", client.snapshot().annConflicts[h2.id]?.action == "delete")
    try client.resolveAnnotation(id: h2.id, keepMine: true)
    try await client.push()
    let gone = try await serverHead(h2.id)?.deleted
    check("keeping this Mac's after a delete deletes on the server", gone == true)
}

/// A busy server (SANGUINE_CHECK_BUSY_URL answers every request with 503 or 429): sent requests keep their operation IDs.
func busyChecks(_ book: ServerBook) async throws {
    guard let url = ProcessInfo.processInfo.environment["SANGUINE_CHECK_BUSY_URL"] else { return }
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("sanguine-busy-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let tokenPath = dir.appendingPathComponent("token").path
    FileManager.default.createFile(atPath: tokenPath, contents: Data("busy-test".utf8), attributes: [.posixPermissions: 0o600])
    try JSONSerialization.data(withJSONObject: ["url": url, "tokenFile": tokenPath]).write(to: dir.appendingPathComponent("server.json"))
    let saved = ProcessInfo.processInfo.environment["SANGUINE_SERVER_CONFIG"]
    unsetenv("SANGUINE_SERVER_CONFIG")
    defer { if let saved { setenv("SANGUINE_SERVER_CONFIG", saved, 1) } }
    guard let config = try ServerConfig.load(root: dir) else { check("busy server configured", false); return }
    let busy = SyncClient(config: config, root: dir)
    try busy.mutateForCheck { $0.books[book.id] = book; $0.annBase["busy"] = 1 }

    try busy.queueAnnotation(id: "busy", edition: book.edition, action: "upsert", patch: ["color": "red"])
    var codes: [String] = []
    for _ in 0..<2 { do { try await busy.push() } catch { codes.append("\(error)") } }
    let a1 = busy.snapshot().annInflight["busy"]
    check("annotation request kept across 503 and 429", a1 != nil && codes.count == 2 && codes.allSatisfy { $0.hasPrefix("Offline") }, codes.joined(separator: "; "))
    try busy.mutateForCheck { $0.annInflight = [:] }

    try busy.choose(book, progress: Position.make(spine: 1, offset: 0, hash: String(repeating: "a", count: 64)), percentage: 0.1)
    do { try await busy.push() } catch {}
    let p1 = busy.snapshot().inflight[book.progressID]?.operationID
    do { try await busy.push() } catch {}
    let p2 = busy.snapshot().inflight[book.progressID]?.operationID
    check("progress request keeps its operation ID across busy replies", p1 != nil && p1 == p2)
}

/// A second client: one annotation operation with its own device ID. Returns the receipt revision.
func otherDevice(_ client: SyncClient, entity: String, edition: String, base: Int, patch: [String: Any]) async throws -> Int {
    let body = try JSONSerialization.data(withJSONObject: ["operationID": UUID().uuidString.lowercased(), "deviceID": "europa-test-client",
        "entityID": entity, "baseRevision": base, "kind": "annotation", "action": "upsert", "edition": edition, "patch": patch], options: [.sortedKeys])
    let (code, data) = try await client.request("POST", "v1/operations", body: body)
    guard code == 200 || code == 201, let r = try JSONSerialization.jsonObject(with: data) as? [String: Any], let rev = r["revision"] as? Int else {
        throw SyncError.http(code, SyncClient.message(data))
    }
    return rev
}

print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
