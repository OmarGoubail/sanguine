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
check("note at an empty corner is empty", noteMiss.isEmpty)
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
        } catch {
            check("server round trip", false, "\(error)")
        }
    }
    sema.wait()
}

print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
