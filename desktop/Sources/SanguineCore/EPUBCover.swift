import Foundation

/// The original cover image inside an EPUB, read only. The file is never changed. EPUB 3 marks it with
/// `properties="cover-image"`; EPUB 2 names it in `<meta name="cover" content="ID">`. Returns nil when the book
/// has none, or when the image is larger than 2 MiB or not JPEG, PNG or GIF.
public enum EPUBCover {
    public static func read(_ url: URL) -> Data? {
        guard let zip = try? ZipIndex(url),
              let container = zip.read("META-INF/container.xml"),
              let opfPath = RootfileFinder.find(container),
              let opf = zip.read(opfPath) else { return nil }
        let m = ManifestReader.read(opf)
        let id = m.coverImage ?? m.coverMeta
        guard let href = id.flatMap({ m.items[$0] }), let path = resolve(href, relativeTo: opfPath),
              let data = zip.read(path), isImage(data) else { return nil }
        return data
    }

    static func resolve(_ href: String, relativeTo opf: String) -> String? {
        guard let decoded = href.split(separator: "#").first.map(String.init)?.removingPercentEncoding,
              !decoded.hasPrefix("/"), !decoded.contains(":") else { return nil }
        var parts = opf.split(separator: "/").dropLast().map(String.init)
        for c in decoded.split(separator: "/") {
            if c == "." { continue }
            if c == ".." { guard !parts.isEmpty else { return nil }; parts.removeLast(); continue }
            parts.append(String(c))
        }
        return parts.joined(separator: "/")
    }

    static func isImage(_ d: Data) -> Bool {
        d.starts(with: [0xFF, 0xD8, 0xFF]) || d.starts(with: [0x89, 0x50, 0x4E, 0x47]) || d.starts(with: Array("GIF8".utf8))
    }
}

private final class ManifestReader: NSObject, XMLParserDelegate {
    var items: [String: String] = [:]
    var coverImage: String?
    var coverMeta: String?

    static func read(_ xml: Data) -> ManifestReader {
        let r = ManifestReader()
        let p = XMLParser(data: xml)
        p.shouldResolveExternalEntities = false
        p.delegate = r
        p.parse()
        return r
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
        let local = name.split(separator: ":").last.map(String.init) ?? name
        if local == "item", let id = a["id"], let href = a["href"], items.count < 20_000 {
            items[id] = href
            if (a["properties"] ?? "").split(separator: " ").contains("cover-image") { coverImage = id }
        }
        if local == "meta", a["name"] == "cover", let c = a["content"] { coverMeta = c }
    }
}
