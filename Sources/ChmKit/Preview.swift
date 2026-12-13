import Foundation

public enum MimeType {
    public static func forPath(_ path: String, data: Data) -> String {
        let ext = (path as NSString).pathExtension.lowercased()
        switch ext {
        case "htm", "html", "hhc", "hhk": return "text/html"
        case "css": return "text/css"
        case "js": return "text/javascript"
        case "xml", "xsl", "xslt": return "text/xml"
        case "txt": return "text/plain"
        case "svg": return "image/svg+xml"
        case "gif": return "image/gif"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "bmp": return "image/bmp"
        case "ico": return "image/x-icon"
        case "webp": return "image/webp"
        case "woff": return "font/woff"
        case "woff2": return "font/woff2"
        case "ttf": return "font/ttf"
        default: return sniff(data)
        }
    }

    public static func sniff(_ d: Data) -> String {
        if d.starts(with: Array("GIF8".utf8)) { return "image/gif" }
        if d.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if d.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if d.starts(with: Array("BM".utf8)) { return "image/bmp" }
        if d.starts(with: [0x00, 0x00, 0x01, 0x00]) { return "image/x-icon" }
        if d.count > 12, d.starts(with: Array("RIFF".utf8)), d.range(8, 4) == Data("WEBP".utf8) { return "image/webp" }
        let head = String(decoding: d.prefix(256), as: UTF8.self).lowercased()
        if head.contains("<svg") { return "image/svg+xml" }
        if head.contains("<html") || head.contains("<!doctype") || head.contains("<body") { return "text/html" }
        return "application/octet-stream"
    }

    public static func isText(_ mime: String) -> Bool {
        mime.hasPrefix("text/") || mime == "image/svg+xml"
    }
}

/// Builds a self-contained HTML preview (default topic, inlined CSS, images as
/// attachments) for Quick Look's data-based previews.
public struct PreviewBuilder {
    public struct Attachment {
        public let data: Data
        public let mime: String
    }

    public struct Result {
        public let html: String
        public let attachments: [String: Attachment]
    }

    let book: ChmBook
    public init(book: ChmBook) { self.book = book }

    public func build(maxAttachmentBytes: Int = 8_000_000) throws -> Result {
        var attachments: [String: Attachment] = [:]
        var cidFor: [String: String] = [:]
        var budget = maxAttachmentBytes

        func cid(for path: String) -> String? {
            let p = ChmBook.stripFragment(path)
            if let c = cidFor[p.lowercased()] { return c }
            guard let d = try? book.archive.read(p), d.count <= budget else { return nil }
            budget -= d.count
            let name = "a\(attachments.count)." + ((p as NSString).pathExtension.isEmpty ? "bin" : (p as NSString).pathExtension)
            attachments[name] = Attachment(data: d, mime: MimeType.forPath(p, data: d))
            cidFor[p.lowercased()] = name
            return name
        }

        func rewriteCSS(_ css: String, base: String) -> String {
            replace(css, pattern: #"url\(\s*['"]?([^'")]+)['"]?\s*\)"#) { m in
                let ref = m[1]
                if ref.hasPrefix("data:") || ref.contains("://") { return m[0] }
                if let c = cid(for: ChmBook.resolve(ref, against: base)) { return "url(cid:\(c))" }
                return m[0]
            }
        }

        var body = "<p class=\"chm-empty\">This help file has no default topic.</p>"
        var headExtras = ""
        if let topic = book.defaultTopic, let data = try? book.archive.read(ChmBook.stripFragment(topic)) {
            var html = ChmEncoding.decodeHTML(data, fallback: book.charset)
            let base = ChmBook.stripFragment(topic)
            html = replace(html, pattern: #"(?is)<script\b.*?</script\s*>"#) { _ in "" }
            html = replace(html, pattern: #"(?is)<meta[^>]+charset[^>]*>"#) { _ in "" }
            html = replace(html, pattern: #"(?is)<object\b.*?</object\s*>"#) { _ in "" }
            // Inline stylesheets.
            html = replace(html, pattern: #"(?is)<link\b[^>]*>"#) { m in
                let tag = HTMLScanner.parseTag(Substring(m[0].dropFirst().dropLast()))
                guard (tag.attributes["rel"] ?? "").lowercased().contains("stylesheet"), let href = tag.attributes["href"] else { return m[0] }
                let path = ChmBook.resolve(href, against: base)
                guard let d = try? book.archive.read(path) else { return "" }
                let css = ChmEncoding.decode(d, charset: book.charset)
                return "<style>\n\(rewriteCSS(css, base: path))\n</style>"
            }
            html = replace(html, pattern: #"(?is)(<style\b[^>]*>)(.*?)(</style\s*>)"#) { m in m[1] + rewriteCSS(m[2], base: base) + m[3] }
            // Images and backgrounds.
            html = replace(html, pattern: #"(?i)\b(src|background)\s*=\s*(["']?)([^"'\s>]+)\2"#) { m in
                let ref = HTMLScanner.decodeEntities(m[3])
                if ref.hasPrefix("data:") || ref.contains("://") { return m[0] }
                if let c = cid(for: ChmBook.resolve(ref, against: base)) { return "\(m[1])=\"cid:\(c)\"" }
                return m[0]
            }
            body = html
        } else {
            headExtras = ""
        }

        let header = """
        <div style="all:initial;display:block;font:13px -apple-system,system-ui,sans-serif;color:#555;background:#f5f5f7;\
        border-bottom:1px solid #ddd;padding:10px 16px;margin:0 0 8px 0">\
        <b style="color:#111;font-weight:600">\(escape(book.title))</b>\
        <span style="float:right">\(book.topics.count) topics</span></div>
        """
        let html: String
        if let r = body.range(of: #"<body\b[^>]*>"#, options: [.regularExpression, .caseInsensitive]) {
            html = body.replacingCharacters(in: r, with: body[r] + header)
        } else {
            html = header + body
        }
        var out = html
        if let r = out.range(of: "<head>", options: .caseInsensitive) {
            out.replaceSubrange(r, with: "<head><meta charset=\"utf-8\">" + headExtras)
        }
        // Many generated help pages hide <body> until a script reveals it; previews run no scripts.
        let reveal = "<style>body{visibility:visible!important}</style>"
        if let r = out.range(of: "</head>", options: .caseInsensitive) {
            out.replaceSubrange(r, with: reveal + "</head>")
        } else {
            out = "<meta charset=\"utf-8\">" + out
        }
        return Result(html: out, attachments: attachments)
    }

    private func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
    }
}

/// Regex replace with a closure receiving capture groups (index 0 = whole match).
func replace(_ s: String, pattern: String, _ transform: ([String]) -> String) -> String {
    guard let re = try? NSRegularExpression(pattern: pattern) else { return s }
    let ns = s as NSString
    var out = ""
    var last = 0
    for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
        out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
        let groups = (0..<m.numberOfRanges).map { i -> String in
            let r = m.range(at: i)
            return r.location == NSNotFound ? "" : ns.substring(with: r)
        }
        out += transform(groups)
        last = m.range.location + m.range.length
    }
    out += ns.substring(from: last)
    return out
}
