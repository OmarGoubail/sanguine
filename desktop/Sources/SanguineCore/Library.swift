import CryptoKit
import Foundation

/// A book in the local library: one immutable EPUB copy, named by the SHA-256 of its bytes.
public struct BookRecord: Codable, Identifiable, Equatable, Sendable {
    public var id: String { digest }
    public let digest: String
    public var title: String
    public var author: String
    public var size: Int
    public var added: Date
    public var opened: Date?
    /// The chosen reading position on this Mac, as the engine wrote it. Nil starts at the beginning.
    public var progress: String?
    public var percentage: Double?
    /// The library server book this copy belongs to, when the digest matches one.
    public var serverID: Int?
}

public enum LibraryError: Error, CustomStringConvertible {
    case notEPUB
    case tooLarge
    case digestMismatch(expected: String, actual: String)
    case missingCopy

    public var description: String {
        switch self {
        case .notEPUB: return "This file is not a readable EPUB."
        case .tooLarge: return "This file is larger than 1 GiB."
        case .digestMismatch: return "The stored copy no longer matches its fingerprint. Import the book again."
        case .missingCopy: return "The stored copy is missing. Import the book again."
        }
    }
}

/// The library on disk. Paths:
///   books/<sha256>/book.epub   immutable copy (read-only)
///   library.json               records, replaced atomically
/// Not thread-safe; use it from the main actor.
public final class LibraryStore {
    public let root: URL
    public private(set) var books: [BookRecord] = []
    static let maxSize = 1 << 30

    /// `SANGUINE_HOME` overrides the location, for tests.
    public static func defaultRoot() -> URL {
        if let home = ProcessInfo.processInfo.environment["SANGUINE_HOME"], !home.isEmpty {
            return URL(fileURLWithPath: home, isDirectory: true)
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("Sanguine", isDirectory: true)
    }

    public init(root: URL = LibraryStore.defaultRoot()) throws {
        self.root = root
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("books"), withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        if let data = try? Data(contentsOf: recordsURL) {
            books = (try? JSONDecoder.sanguine.decode([BookRecord].self, from: data)) ?? []
        }
    }

    var recordsURL: URL { root.appendingPathComponent("library.json") }

    public func fileURL(_ digest: String) -> URL {
        root.appendingPathComponent("books/\(digest)/book.epub")
    }

    public func record(_ digest: String) -> BookRecord? { books.first { $0.digest == digest } }

    /// Copies a file into the library, or returns the existing record with the same bytes.
    /// With `expected`, refuses bytes whose SHA-256 differs; the partial copy is removed.
    @discardableResult
    public func admit(_ source: URL, expected: String? = nil, serverID: Int? = nil, title: String? = nil, author: String? = nil) throws -> BookRecord {
        let fm = FileManager.default
        let tmp = root.appendingPathComponent("incoming-\(UUID().uuidString).epub")
        defer { try? fm.removeItem(at: tmp) }
        let digest = try Self.copyHashing(source, to: tmp)
        if let expected, expected.lowercased() != digest {
            throw LibraryError.digestMismatch(expected: expected, actual: digest)
        }
        let dest = fileURL(digest)
        if fm.fileExists(atPath: dest.path), (try? Self.sha256(dest)) == digest {
            // Same bytes already stored.
        } else {
            guard let meta = EPUBMetadata.read(tmp) else { throw LibraryError.notEPUB }
            _ = meta
            try? fm.removeItem(at: dest.deletingLastPathComponent())
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            try fm.moveItem(at: tmp, to: dest)
            try fm.setAttributes([.posixPermissions: 0o444, .immutable: false], ofItemAtPath: dest.path)
        }
        if var existing = record(digest) {
            if let serverID, existing.serverID == nil { existing.serverID = serverID; update(existing) }
            return existing
        }
        let meta = EPUBMetadata.read(dest)
        let fallback = EPUBMetadata.clean(source.deletingPathExtension().lastPathComponent)
        let size = (try? fm.attributesOfItem(atPath: dest.path)[.size] as? Int) ?? 0
        let rec = BookRecord(digest: digest,
                             title: nonEmpty(title.map { EPUBMetadata.clean($0) }) ?? nonEmpty(meta?.title) ?? fallback,
                             author: nonEmpty(author.map { EPUBMetadata.clean($0) }) ?? meta?.author ?? "",
                             size: size, added: Date(), opened: nil, progress: nil, percentage: nil, serverID: serverID)
        books.append(rec)
        try save()
        return rec
    }

    /// Checks the stored copy against its name before the app trusts a position in it.
    public func verify(_ digest: String) throws -> URL {
        let url = fileURL(digest)
        guard FileManager.default.fileExists(atPath: url.path) else { throw LibraryError.missingCopy }
        let actual = try Self.sha256(url)
        guard actual == digest else { throw LibraryError.digestMismatch(expected: digest, actual: actual) }
        return url
    }

    public func update(_ rec: BookRecord) {
        guard let i = books.firstIndex(where: { $0.digest == rec.digest }) else { return }
        books[i] = rec
        try? save()
    }

    public func save() throws {
        let data = try JSONEncoder.sanguine.encode(books)
        try data.write(to: recordsURL, options: [.atomic])
    }

    static func copyHashing(_ source: URL, to dest: URL) throws -> String {
        let fm = FileManager.default
        fm.createFile(atPath: dest.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let out = try FileHandle(forWritingTo: dest)
        defer { try? out.close() }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        var hasher = SHA256()
        var total = 0
        while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
            total += chunk.count
            if total > maxSize { throw LibraryError.tooLarge }
            hasher.update(data: chunk)
            try out.write(contentsOf: chunk)
        }
        try out.synchronize()
        return hasher.finalize().hex
    }

    public static func sha256(_ url: URL) throws -> String {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var hasher = SHA256()
        while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().hex
    }
}

private func nonEmpty(_ s: String?) -> String? {
    guard let s, !s.isEmpty else { return nil }
    return s
}

extension Digest {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}

extension JSONEncoder {
    static var sanguine: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }
}

extension JSONDecoder {
    static var sanguine: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
