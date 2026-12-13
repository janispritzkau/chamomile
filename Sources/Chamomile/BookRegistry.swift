import ChmKit
import Foundation

/// Process-wide registry of open books, addressed by the host part of `chm://` URLs.
final class BookRegistry: @unchecked Sendable {
    static let shared = BookRegistry()
    private let lock = NSLock()
    private var byID: [String: ChmBook] = [:]

    static func id(for url: URL) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in url.standardizedFileURL.path.lowercased().utf8 { h ^= UInt64(b); h = h &* 0x100000001b3 }
        return "b" + String(h, radix: 16)
    }

    func book(at url: URL) throws -> ChmBook {
        let id = Self.id(for: url)
        lock.lock()
        if let b = byID[id] { lock.unlock(); return b }
        lock.unlock()
        let b = try ChmBook(url: url)
        lock.lock(); defer { lock.unlock() }
        if let existing = byID[id] { return existing }
        byID[id] = b
        return b
    }

    func book(id: String) -> ChmBook? {
        lock.lock(); defer { lock.unlock() }
        return byID[id.lowercased()]
    }

    /// Finds `name` (case-insensitively) next to `book` on disk.
    static func siblingURL(named name: String, of book: ChmBook) -> URL? {
        let dir = book.url.deletingLastPathComponent()
        let target = name.lowercased()
        if let items = try? FileManager.default.contentsOfDirectory(atPath: dir.path),
           let match = items.first(where: { $0.lowercased() == target }) {
            return dir.appendingPathComponent(match)
        }
        return nil
    }

    func sibling(named name: String, of book: ChmBook) -> ChmBook? {
        if name.lowercased() == book.url.lastPathComponent.lowercased() { return book }
        guard let u = Self.siblingURL(named: name, of: book) else { return nil }
        return try? self.book(at: u)
    }
}

/// A reference to another CHM file: "Other.chm::/topic.htm", "ms-its:x.chm::/a.htm", "mk:@MSITStore:...".
struct CrossLink {
    let fileName: String
    let path: String

    init?(_ s: String) {
        let decoded = s.removingPercentEncoding ?? s
        guard let r = decoded.range(of: ".chm::", options: .caseInsensitive) else { return nil }
        let before = decoded[..<r.lowerBound]
        let base = before.split(whereSeparator: { "/\\:".contains($0) }).last.map(String.init) ?? ""
        guard !base.isEmpty else { return nil }
        fileName = base + ".chm"
        var p = String(decoded[r.upperBound...])
        if !p.hasPrefix("/") { p = "/" + p }
        path = p
    }
}

enum ChmURL {
    static func make(bookID: String, path: String) -> URL? {
        var p = path
        var fragment: String?
        if let i = p.firstIndex(of: "#") { fragment = String(p[p.index(after: i)...]); p = String(p[..<i]) }
        var c = URLComponents()
        c.scheme = "chm"
        c.host = bookID
        c.path = ChmArchive.normalize(p)
        c.fragment = fragment
        return c.url
    }
}
