import Foundation

public final class TocNode: @unchecked Sendable, Identifiable {
    public let id: Int
    public let title: String
    /// Normalized archive path (with optional "#fragment"), "other.chm::/path" for
    /// topics in a sibling file, or nil for pure folders.
    public internal(set) var local: String?
    /// "other.chm::/toc.hhc" for entries that splice in another file's contents.
    public internal(set) var merge: String?
    public internal(set) var children: [TocNode] = []
    public internal(set) weak var parent: TocNode?
    /// Additional (title, path) targets; used by index keywords with several topics.
    public internal(set) var targets: [(title: String, local: String)] = []

    init(id: Int, title: String, local: String?) {
        self.id = id
        self.title = title
        self.local = local
    }

    /// Number of nodes in this subtree including self.
    public var count: Int { 1 + children.reduce(0) { $0 + $1.count } }
}

/// A CHM file with its metadata, table of contents and keyword index.
public final class ChmBook: @unchecked Sendable {
    public let archive: ChmArchive
    public let url: URL
    public private(set) var title: String
    public private(set) var defaultTopic: String?
    public private(set) var contentsFile: String?
    public private(set) var indexFile: String?
    public let charset: String
    public private(set) var toc: [TocNode] = []
    public private(set) var index: [TocNode] = []
    /// Sibling files whose contents were spliced in by `resolveMerges`.
    public private(set) var mergedBooks: [ChmBook] = []
    private var nextNodeID = 0
    private var mergesResolved = false
    private let mergeLock = NSLock()

    public init(url: URL) throws {
        self.url = url
        archive = try ChmArchive(url: url)
        var lcid = archive.lcid
        title = url.deletingPathExtension().lastPathComponent

        // #SYSTEM: titles, default topic, contents/index files, language.
        var sysStrings: [Int: Data] = [:]
        if let sys = try? archive.read("/#SYSTEM"), sys.count > 4 {
            var p = 4
            while p + 4 <= sys.count {
                let code = sys.u16(p), len = sys.u16(p + 2)
                p += 4
                guard p + len <= sys.count else { break }
                let d = sys.range(p, len)
                if code == 4, d.count >= 4 { let l = d.u32(0); if l != 0 { lcid = l } }
                else { sysStrings[code] = d }
                p += len
            }
        }
        charset = ChmEncoding.charset(forLCID: lcid)
        func str(_ d: Data?) -> String? {
            guard var d else { return nil }
            if let z = d.firstIndex(of: 0) { d = d[d.startIndex..<z] }
            let s = ChmEncoding.decode(Data(d), charset: charset).trimmingCharacters(in: .whitespacesAndNewlines)
            return s.isEmpty ? nil : s
        }
        if let t = str(sysStrings[3]) { title = t }
        defaultTopic = str(sysStrings[2])
        contentsFile = str(sysStrings[0])
        indexFile = str(sysStrings[1])

        // #WINDOWS fallback for contents/index/default.
        if contentsFile == nil || indexFile == nil || defaultTopic == nil,
           let win = try? archive.read("/#WINDOWS"), let strings = try? archive.read("/#STRINGS"),
           win.u32(0) > 0, win.count >= 8 + 0x70 {
            func s(_ off: Int) -> String? {
                let o = win.u32(8 + off)
                guard o > 0, o < strings.count else { return nil }
                return str(strings[o...].prefix(1024))
            }
            contentsFile = contentsFile ?? s(0x60)
            indexFile = indexFile ?? s(0x64)
            defaultTopic = defaultTopic ?? s(0x68)
            if title == url.deletingPathExtension().lastPathComponent, let t = s(0x14) { title = t }
        }

        // Last resort: any .hhc / .hhk in the archive root.
        let files = archive.files
        if contentsFile == nil || !archive.contains(contentsFile!) {
            contentsFile = files.first { $0.name.lowercased().hasSuffix(".hhc") }?.name
        }
        if indexFile == nil || !archive.contains(indexFile!) {
            indexFile = files.first { $0.name.lowercased().hasSuffix(".hhk") }?.name
        }

        var nextID = 0
        if let f = contentsFile, let d = try? archive.read(f) {
            toc = Sitemap.parse(ChmEncoding.decodeHTML(d, fallback: charset), base: f, nextID: &nextID, isIndex: false)
        }
        if let f = indexFile, let d = try? archive.read(f) {
            index = Sitemap.parse(ChmEncoding.decodeHTML(d, fallback: charset), base: f, nextID: &nextID, isIndex: true)
        }
        nextNodeID = nextID

        if let d = defaultTopic, !archive.contains(Self.stripFragment(d)) { defaultTopic = nil }
        if defaultTopic == nil {
            defaultTopic = Self.firstLocal(toc)
                ?? files.first { ["index.htm", "index.html", "default.htm", "default.html"].contains($0.name.lowercased().split(separator: "/").last.map(String.init) ?? "") }?.name
                ?? files.first { $0.name.lowercased().hasSuffix(".htm") || $0.name.lowercased().hasSuffix(".html") }?.name
        }
        if let d = defaultTopic { defaultTopic = ChmArchive.normalize(d) }
    }

    /// Replaces "Merge" entries with the contents of the referenced sibling files.
    /// `open` returns the sibling book for a file name (e.g. "circuitworks.chm").
    /// Runs once; later calls return immediately.
    public func resolveMerges(open: (String) -> ChmBook?) {
        mergeLock.lock(); defer { mergeLock.unlock() }
        guard !mergesResolved else { return }
        mergesResolved = true
        var visited: Set<String> = [url.lastPathComponent.lowercased()]
        var merged: [ChmBook] = []

        func copy(_ n: TocNode, prefix: String, parent: TocNode?) -> TocNode {
            let c = TocNode(id: nextNodeID, title: n.title, local: n.local.map { Self.prefixed($0, prefix) })
            nextNodeID += 1
            c.parent = parent
            c.merge = n.merge.map { Self.prefixed($0, prefix) }
            c.children = n.children.map { copy($0, prefix: prefix, parent: c) }
            return c
        }

        func resolve(_ nodes: [TocNode], depth: Int) -> [TocNode] {
            var out: [TocNode] = []
            for n in nodes {
                if let m = n.merge {
                    guard depth < 4, let r = m.range(of: ".chm::", options: .caseInsensitive) else { continue }
                    let file = String(m[..<r.lowerBound]).split(whereSeparator: { "/\\:".contains($0) }).last.map { $0 + ".chm" } ?? ""
                    guard !visited.contains(file.lowercased()), let other = open(file) else { continue }
                    visited.insert(file.lowercased())
                    merged.append(other)
                    let prefix = other.url.lastPathComponent + "::"
                    let kids = other.toc.map { copy($0, prefix: prefix, parent: n) }
                    n.merge = nil
                    n.children = resolve(n.children, depth: depth) + resolve(kids, depth: depth + 1)
                    if n.local == nil { n.local = Self.firstLocal(n.children) }
                    for k in n.children { k.parent = n }
                    out.append(n)
                } else {
                    n.children = resolve(n.children, depth: depth)
                    out.append(n)
                }
            }
            return out
        }
        toc = resolve(toc, depth: 0)
        mergedBooks = merged
    }

    static func prefixed(_ local: String, _ prefix: String) -> String {
        if local.range(of: ".chm::", options: .caseInsensitive) != nil || local.contains("://") { return local }
        return prefix + local
    }

    /// Reads just the title from #SYSTEM, without parsing contents or index.
    public static func title(of url: URL) -> String? {
        guard let archive = try? ChmArchive(url: url), let sys = try? archive.read("/#SYSTEM"), sys.count > 4 else { return nil }
        var lcid = archive.lcid
        var titleData: Data?
        var p = 4
        while p + 4 <= sys.count {
            let code = sys.u16(p), len = sys.u16(p + 2)
            p += 4
            guard p + len <= sys.count else { break }
            if code == 3 { titleData = sys.range(p, len) }
            if code == 4, len >= 4 { let l = sys.u32(p); if l != 0 { lcid = l } }
            p += len
        }
        guard var d = titleData else { return nil }
        if let z = d.firstIndex(of: 0) { d = d[d.startIndex..<z] }
        let s = ChmEncoding.decode(Data(d), charset: ChmEncoding.charset(forLCID: lcid)).trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }

    static func firstLocal(_ nodes: [TocNode]) -> String? {
        for n in nodes {
            if let l = n.local { return l }
            if let l = firstLocal(n.children) { return l }
        }
        return nil
    }

    public static func stripFragment(_ path: String) -> String {
        var p = path
        if let i = p.firstIndex(where: { $0 == "#" || $0 == "?" }) { p = String(p[..<i]) }
        return p
    }

    /// HTML topics, in archive order.
    public var topics: [ChmArchive.Entry] {
        archive.files.filter {
            let n = $0.name.lowercased()
            return n.hasSuffix(".htm") || n.hasSuffix(".html")
        }
    }

    /// Resolves `relative` against the directory of the archive path `base`.
    public static func resolve(_ relative: String, against base: String) -> String {
        var rel = relative.replacingOccurrences(of: "\\", with: "/")
        if rel.hasPrefix("/") { return normalizeDots(rel) }
        if let r = rel.range(of: ".chm::", options: .caseInsensitive) { // other file: leave as is
            _ = r
            return rel
        }
        var dir = base
        if let slash = dir.lastIndex(of: "/") { dir = String(dir[...slash]) } else { dir = "/" }
        rel = dir + rel
        return normalizeDots(rel)
    }

    static func normalizeDots(_ path: String) -> String {
        var out: [Substring] = []
        for comp in path.split(separator: "/", omittingEmptySubsequences: true) {
            if comp == "." { continue }
            if comp == ".." { if !out.isEmpty { out.removeLast() }; continue }
            out.append(comp)
        }
        return "/" + out.joined(separator: "/")
    }
}

enum Sitemap {
    /// Parses a .hhc / .hhk sitemap.
    static func parse(_ html: String, base: String, nextID: inout Int, isIndex: Bool) -> [TocNode] {
        let root = TocNode(id: -1, title: "", local: nil)
        var stack: [TocNode] = [root]
        var lastAdded: TocNode?
        var inObject = false
        var names: [String] = []
        var locals: [String] = []
        var merge: String?
        var id = nextID

        HTMLScanner.scan(html, onTag: { tag in
            switch tag.name {
            case "ul":
                stack.append(lastAdded ?? stack.last!)
                lastAdded = nil
            case "/ul":
                if stack.count > 1 { lastAdded = stack.removeLast() }
            case "object":
                if (tag.attributes["type"] ?? "").lowercased() == "text/sitemap" {
                    inObject = true; names = []; locals = []; merge = nil
                }
            case "param":
                guard inObject else { return }
                let n = (tag.attributes["name"] ?? "").lowercased()
                let v = tag.attributes["value"] ?? ""
                if n == "name" { names.append(v) }
                else if n == "merge" { merge = v.trimmingCharacters(in: .whitespaces) }
                else if n == "local" || (n == "url" && locals.isEmpty) {
                    let trimmed = v.trimmingCharacters(in: .whitespaces)
                    if !trimmed.isEmpty { locals.append(resolveLocal(trimmed, base: base)) }
                }
            case "/object":
                guard inObject else { return }
                inObject = false
                let title = names.first.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
                guard !title.isEmpty || !locals.isEmpty || merge != nil else { return }
                let node = TocNode(id: id, title: title.isEmpty ? (locals.first ?? "") : title, local: locals.first)
                node.merge = merge
                id += 1
                if isIndex && locals.count > 0 {
                    // hhk: Name, (Name, Local)* — second and later names label each target.
                    let labels = Array(names.dropFirst())
                    node.targets = locals.enumerated().map { (i, l) in
                        (i < labels.count ? labels[i] : title, l)
                    }
                }
                let parent = stack.last!
                node.parent = parent === root ? nil : parent
                parent.children.append(node)
                lastAdded = node
            default:
                break
            }
        })
        nextID = id
        return root.children
    }

    static func resolveLocal(_ v: String, base: String) -> String {
        var s = v
        // Strip "ms-its:foo.chm::" style prefixes that point at this very file.
        for prefix in ["ms-its:", "mk:@msitstore:", "its:"] where s.lowercased().hasPrefix(prefix) {
            s = String(s.dropFirst(prefix.count))
        }
        if let r = s.range(of: ".chm::", options: .caseInsensitive) {
            // Keep cross-file links in "file.chm::/path" form.
            let file = s[..<r.lowerBound].split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
            return file + ".chm::" + ChmArchive.normalize(String(s[r.upperBound...]))
        }
        if s.contains("://") { return s }
        return ChmBook.resolve(s, against: base)
    }
}
