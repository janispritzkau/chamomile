import ChmKit
import Foundation

func usage() -> Never {
    print("""
    usage: chmtool ls <file.chm>
           chmtool cat <file.chm> <path>
           chmtool info <file.chm>
           chmtool toc <file.chm>
           chmtool verify <file-or-dir>...     decompress every entry of every CHM
           chmtool index <file.chm> [query]    build the search index and optionally query it
           chmtool preview <file.chm> <out-dir>  write the Quick Look HTML + attachments
    """)
    exit(2)
}

let args = CommandLine.arguments
guard args.count >= 3 else { usage() }

func open(_ p: String) throws -> ChmArchive { try ChmArchive(url: URL(fileURLWithPath: p)) }

do {
    switch args[1] {
    case "ls":
        for e in try open(args[2]).entries { print("\(e.section)\t\(e.offset)\t\(e.length)\t\(e.name)") }
    case "cat":
        guard args.count >= 4 else { usage() }
        FileHandle.standardOutput.write(try open(args[2]).read(args[3]))
    case "info":
        let book = try ChmBook(url: URL(fileURLWithPath: args[2]))
        print("title:", book.title)
        print("lcid:", String(format: "0x%04X", book.archive.lcid), "charset:", book.charset)
        print("default topic:", book.defaultTopic ?? "-")
        print("contents file:", book.contentsFile ?? "-", "index file:", book.indexFile ?? "-")
        print("toc nodes:", book.toc.reduce(0) { $0 + $1.count }, "index nodes:", book.index.reduce(0) { $0 + $1.count })
    case "toc":
        let book = try ChmBook(url: URL(fileURLWithPath: args[2]))
        book.resolveMerges { name in
            let dir = book.url.deletingLastPathComponent()
            let items = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            guard let m = items.first(where: { $0.lowercased() == name.lowercased() }) else { return nil }
            return try? ChmBook(url: dir.appendingPathComponent(m))
        }
        func dump(_ nodes: [TocNode], _ depth: Int) {
            for n in nodes {
                print(String(repeating: "  ", count: depth) + n.title + (n.local.map { "  → \($0)" } ?? ""))
                dump(n.children, depth + 1)
            }
        }
        dump(book.toc, 0)
    case "verify":
        var files: [URL] = []
        for a in args.dropFirst(2) {
            let u = URL(fileURLWithPath: a)
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: a, isDirectory: &isDir)
            if isDir.boolValue {
                let en = FileManager.default.enumerator(at: u, includingPropertiesForKeys: nil)
                while let f = en?.nextObject() as? URL { if f.pathExtension.lowercased() == "chm" { files.append(f) } }
            } else { files.append(u) }
        }
        var ok = 0, bad = 0, bytes = 0
        let t0 = Date()
        for f in files.sorted(by: { $0.path < $1.path }) {
            do {
                let a = try ChmArchive(url: f)
                let sorted = a.entries.sorted { ($0.section, $0.offset) < ($1.section, $1.offset) }
                for e in sorted {
                    let d = try a.read(e)
                    if d.count != e.length { throw ChmError.corrupt("length mismatch \(e.name)") }
                    bytes += d.count
                }
                _ = try ChmBook(url: f)
                ok += 1
            } catch {
                bad += 1
                print("FAIL \(f.path): \(error)")
            }
        }
        print("ok \(ok), failed \(bad), \(bytes / 1_000_000) MB in \(String(format: "%.1f", Date().timeIntervalSince(t0)))s")
    case "index":
        let book = try ChmBook(url: URL(fileURLWithPath: args[2]))
        let t0 = Date()
        let idx = try SearchIndex.open(for: book, directory: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("chmtool-index"))
        if !idx.isComplete {
            try idx.build(book) { done, total in if done % 500 == 0 { print("\(done)/\(total)") } }
        }
        print("indexed in \(String(format: "%.1f", Date().timeIntervalSince(t0)))s")
        if args.count >= 4 {
            for h in try idx.search(args[3]).prefix(15) { print("\(h.title)  [\(h.path)]\n    \(h.snippet)") }
        }
    case "preview":
        guard args.count >= 4 else { usage() }
        let book = try ChmBook(url: URL(fileURLWithPath: args[2]))
        let p = try PreviewBuilder(book: book).build()
        let out = URL(fileURLWithPath: args[3])
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        var html = p.html
        for (name, a) in p.attachments {
            try a.data.write(to: out.appendingPathComponent(name))
            html = html.replacingOccurrences(of: "cid:\(name)", with: name)
        }
        try html.write(to: out.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        print("wrote \(out.path)/index.html with \(p.attachments.count) attachments")
    default:
        usage()
    }
} catch {
    FileHandle.standardError.write("error: \(error)\n".data(using: .utf8)!)
    exit(1)
}
