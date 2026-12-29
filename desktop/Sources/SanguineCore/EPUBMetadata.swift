import Compression
import Foundation

/// Title and author read from an EPUB's package document. Everything here is untrusted input: sizes are bounded,
/// external XML entities are off, and the text is cleaned before display.
public struct EPUBMetadata: Equatable, Sendable {
    public var title: String
    public var author: String

    static let maxEntries = 20_000
    static let maxCentralDirectory = 8 << 20
    static let maxXML = 2 << 20

    /// Reads the metadata, or nil when the file is not a readable EPUB. Never throws on hostile input.
    public static func read(_ url: URL) -> EPUBMetadata? {
        guard let zip = try? ZipIndex(url) else { return nil }
        guard let container = zip.read("META-INF/container.xml"),
              let opfPath = RootfileFinder.find(container),
              let opf = zip.read(opfPath) else { return nil }
        let meta = OPFReader.read(opf)
        return EPUBMetadata(title: clean(meta.title), author: clean(meta.creators.joined(separator: ", ")))
    }

    /// Removes control and bidirectional override characters, collapses whitespace and caps the length.
    public static func clean(_ s: String, limit: Int = 200) -> String {
        let banned: Set<UInt32> = [0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E,
                                   0x2066, 0x2067, 0x2068, 0x2069, 0xFEFF]
        var out = String.UnicodeScalarView()
        var space = false
        for u in s.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(u) {
                space = !out.isEmpty
                continue
            }
            if CharacterSet.controlCharacters.contains(u) { continue }
            if banned.contains(u.value) || (u.properties.generalCategory == .format) { continue }
            if space { out.append(" "); space = false }
            out.append(u)
        }
        var text = String(out)
        if text.count > limit { text = String(text.prefix(limit - 1)) + "…" }
        return text
    }
}

/// The central directory of a ZIP file, read without loading the archive.
struct ZipIndex {
    struct Entry { let method: UInt16; let compressed: Int; let size: Int; let offset: Int }
    let handle: FileHandle
    let length: Int
    var entries: [String: Entry] = [:]

    init(_ url: URL) throws {
        handle = try FileHandle(forReadingFrom: url)
        length = Int(try handle.seekToEnd())
        let tail = min(length, 65_557)
        let end = try bytes(at: length - tail, count: tail)
        guard let eocd = Self.lastIndex(of: [0x50, 0x4B, 0x05, 0x06], in: end), eocd + 22 <= end.count else { throw CocoaError(.fileReadCorruptFile) }
        let count = Int(end.u16(eocd + 10))
        let dirSize = Int(end.u32(eocd + 12))
        let dirOffset = Int(end.u32(eocd + 16))
        guard count <= EPUBMetadata.maxEntries, dirSize <= EPUBMetadata.maxCentralDirectory,
              dirOffset >= 0, dirOffset + dirSize <= length else { throw CocoaError(.fileReadCorruptFile) }
        let dir = try bytes(at: dirOffset, count: dirSize)
        var p = 0
        for _ in 0..<count {
            guard p + 46 <= dir.count, dir.u32(p) == 0x0201_4B50 else { break }
            let method = dir.u16(p + 10)
            let csize = Int(dir.u32(p + 20)), usize = Int(dir.u32(p + 24))
            let nlen = Int(dir.u16(p + 28)), xlen = Int(dir.u16(p + 30)), clen = Int(dir.u16(p + 32))
            let offset = Int(dir.u32(p + 42))
            guard p + 46 + nlen <= dir.count else { break }
            if let name = String(data: dir[(p + 46)..<(p + 46 + nlen)], encoding: .utf8) {
                entries[name] = Entry(method: method, compressed: csize, size: usize, offset: offset)
            }
            p += 46 + nlen + xlen + clen
        }
    }

    /// The bytes of a small entry, or nil when it is missing, too large or damaged.
    func read(_ name: String) -> Data? {
        guard let e = entries[name], e.size <= EPUBMetadata.maxXML, e.compressed <= EPUBMetadata.maxXML,
              e.offset >= 0, e.offset + 30 <= length,
              let header = try? bytes(at: e.offset, count: 30), header.u32(0) == 0x0403_4B50 else { return nil }
        let start = e.offset + 30 + Int(header.u16(26)) + Int(header.u16(28))
        guard start + e.compressed <= length, let raw = try? bytes(at: start, count: e.compressed) else { return nil }
        switch e.method {
        case 0: return raw.count == e.size ? raw : nil
        case 8: return Self.inflate(raw, size: e.size)
        default: return nil
        }
    }

    private func bytes(at offset: Int, count: Int) throws -> Data {
        try handle.seek(toOffset: UInt64(offset))
        guard let d = try handle.read(upToCount: count), d.count == count else { throw CocoaError(.fileReadCorruptFile) }
        return d
    }

    static func inflate(_ raw: Data, size: Int) -> Data? {
        if size == 0 { return Data() }
        var out = Data(count: size)
        let n = out.withUnsafeMutableBytes { dst in
            raw.withUnsafeBytes { src in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, size,
                                          src.bindMemory(to: UInt8.self).baseAddress!, raw.count, nil, COMPRESSION_ZLIB)
            }
        }
        return n == size ? out : nil
    }

    static func lastIndex(of needle: [UInt8], in data: Data) -> Int? {
        guard data.count >= needle.count else { return nil }
        var i = data.count - needle.count
        while i >= 0 {
            if data[i] == needle[0] && data[i + 1] == needle[1] && data[i + 2] == needle[2] && data[i + 3] == needle[3] { return i }
            i -= 1
        }
        return nil
    }
}

private extension Data {
    func u16(_ i: Int) -> UInt16 { UInt16(self[startIndex + i]) | UInt16(self[startIndex + i + 1]) << 8 }
    func u32(_ i: Int) -> UInt32 { UInt32(u16(i)) | UInt32(u16(i + 2)) << 16 }
}

/// Finds the package document path in `META-INF/container.xml`.
private final class RootfileFinder: NSObject, XMLParserDelegate {
    var path: String?

    static func find(_ xml: Data) -> String? {
        let f = RootfileFinder()
        let p = XMLParser(data: xml)
        p.shouldResolveExternalEntities = false
        p.delegate = f
        p.parse()
        guard let path = f.path, !path.hasPrefix("/"), !path.contains(".."), path.utf8.count < 1024 else { return nil }
        return path
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        if path == nil, name.hasSuffix("rootfile"), let p = attributes["full-path"] { path = p; parser.abortParsing() }
    }
}

/// Reads `dc:title` and `dc:creator` from a package document.
private final class OPFReader: NSObject, XMLParserDelegate {
    var title = ""
    var creators: [String] = []
    private var current: String?
    private var text = ""

    static func read(_ xml: Data) -> OPFReader {
        let r = OPFReader()
        let p = XMLParser(data: xml)
        p.shouldResolveExternalEntities = false
        p.delegate = r
        p.parse()
        return r
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        let local = name.split(separator: ":").last.map(String.init) ?? name
        if local == "title" || local == "creator" { current = local; text = "" }
        if local == "manifest" { parser.abortParsing() }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if current != nil && text.utf8.count < 4096 { text += string }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        guard let c = current else { return }
        if c == "title" && title.isEmpty { title = text }
        if c == "creator" && creators.count < 8 { creators.append(text) }
        current = nil
    }
}
