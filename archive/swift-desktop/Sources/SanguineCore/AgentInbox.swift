import Foundation

/// Local drafts: request bodies that a tool on this Mac leaves in `agent/inbox/<folder>/NAME.json`, as an agent
/// would POST them to `/v1/agent/jackets/drafts` or `/v1/agent/paths/drafts`. No grant stands behind a local file:
/// any process of this user can write one, for any book, with no expiry or revoke. So every local draft shows as
/// "Local file, unverified", the folder name is never shown, and it only keeps two folders' draft IDs apart.
/// The owner still checks every draft in full before it can be accepted. Each file is taken once and then removed;
/// a refused file is recorded with its error pointer. Files over 64 KiB and symbolic links are refused unread.
public enum AgentInbox {
    /// What the owner is told about the sender of any local draft.
    public static let unverified = "Local file, unverified"

    public struct Summary: Equatable, Sendable {
        public var jackets = 0
        public var paths = 0
        public var replays = 0
        public var rejected = 0
    }

    public static func folder(_ libraryRoot: URL) -> URL {
        libraryRoot.appendingPathComponent("agent/inbox", isDirectory: true)
    }

    public static func take(libraryRoot: URL, jackets: JacketReviewStore, paths: PathStore, books: [AgentBook]) -> Summary {
        let fm = FileManager.default
        let inbox = folder(libraryRoot)
        try? fm.createDirectory(at: inbox, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var sum = Summary()
        let grants = ((try? fm.contentsOfDirectory(at: inbox, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let editions = Set(books.flatMap(\.editions))
        for g in grants {
            let folder = g.lastPathComponent
            let files = ((try? fm.contentsOfDirectory(at: g, includingPropertiesForKeys: [.fileSizeKey, .isSymbolicLinkKey])) ?? [])
                .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            for f in files {
                defer { try? fm.removeItem(at: f) }
                let name = f.lastPathComponent
                guard AgentIDs.valid(folder), folder.count <= 40 else {
                    jackets.reject(AgentInputError("/", "comes from a folder with an unusable name", code: "bad_folder", status: 400), inbox: "-", file: name, draftID: nil)
                    sum.rejected += 1; continue
                }
                let v = try? f.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey])
                guard v?.isSymbolicLink != true, (v?.fileSize ?? 0) <= PathDraftChecker.bodyLimit, let data = try? Data(contentsOf: f) else {
                    jackets.reject(AgentInputError("/", "is larger than 64 KiB or not a plain file", code: "too_large", status: 413), inbox: folder, file: name, draftID: nil)
                    sum.rejected += 1; continue
                }
                let json = AgentJSON.parse(data)
                let draftID = json?["draftID"]?.string
                if json?["path"] != nil {
                    switch paths.receive(data, inbox: folder, knownEdition: { editions.contains($0) }) {
                    case .success(let r): if r.replay { sum.replays += 1 } else { sum.paths += 1 }
                    case .failure(let e): paths.reject(e, inbox: folder, file: name, draftID: draftID); sum.rejected += 1
                    }
                } else {
                    switch jackets.receive(data, inbox: folder, books: books) {
                    case .success(let r): if r.replay { sum.replays += 1 } else { sum.jackets += 1 }
                    case .failure(let e): jackets.reject(e, inbox: folder, file: name, draftID: draftID); sum.rejected += 1
                    }
                }
            }
        }
        return sum
    }
}
