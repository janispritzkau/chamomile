import Foundation

/// Minimal, forgiving HTML tokenizer: just enough for sitemaps and text extraction.
struct HTMLTag {
    var name: String          // lowercased, "/ul" for end tags
    var attributes: [String: String]
}

enum HTMLScanner {
    /// Calls `onTag` for every tag and `onText` for text between tags.
    /// Contents of <script>/<style> and comments are skipped.
    static func scan(_ html: String, onTag: (HTMLTag) -> Void, onText: ((Substring) -> Void)? = nil) {
        let s = html.utf8
        var i = s.startIndex
        var textStart = i
        let end = s.endIndex
        func flushText(_ upTo: String.UTF8View.Index) {
            if let onText, textStart < upTo { onText(html[textStart..<upTo]) }
        }
        while i < end {
            guard s[i] == UInt8(ascii: "<") else { i = s.index(after: i); continue }
            flushText(i)
            // comment
            if html[i...].hasPrefix("<!--") {
                if let r = html.range(of: "-->", range: i..<html.endIndex) { i = r.upperBound } else { i = end }
                textStart = i
                continue
            }
            var j = s.index(after: i)
            guard j < end else { break }
            let c = s[j]
            let isLetter = (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A)
            if !(isLetter || c == UInt8(ascii: "/") || c == UInt8(ascii: "!") || c == UInt8(ascii: "?")) {
                i = j
                continue // stray '<' is text
            }
            // find end of tag, respecting quotes
            var quote: UInt8 = 0
            while j < end {
                let b = s[j]
                if quote != 0 { if b == quote { quote = 0 } }
                else if b == UInt8(ascii: "\"") || b == UInt8(ascii: "'") { quote = b }
                else if b == UInt8(ascii: ">") { break }
                j = s.index(after: j)
            }
            let inner = html[s.index(after: i)..<j]
            i = j < end ? s.index(after: j) : end
            textStart = i
            let tag = parseTag(inner)
            onTag(tag)
            if tag.name == "script" || tag.name == "style" {
                if let r = html.range(of: "</\(tag.name)", options: .caseInsensitive, range: i..<html.endIndex) {
                    i = r.lowerBound
                } else { i = end }
                textStart = i
            }
        }
        flushText(end)
    }

    static func parseTag(_ inner: Substring) -> HTMLTag {
        var chars = inner[...]
        var name = ""
        while let c = chars.first, !c.isWhitespace, c != ">" {
            if c == "/" && !name.isEmpty { break }
            name.append(c)
            chars = chars.dropFirst()
        }
        var attrs: [String: String] = [:]
        while true {
            chars = chars.drop { $0.isWhitespace || $0 == "/" }
            guard !chars.isEmpty else { break }
            var key = ""
            while let c = chars.first, !c.isWhitespace, c != "=", c != "/" { key.append(c); chars = chars.dropFirst() }
            chars = chars.drop { $0.isWhitespace }
            var value = ""
            if chars.first == "=" {
                chars = chars.dropFirst().drop { $0.isWhitespace }
                if let q = chars.first, q == "\"" || q == "'" {
                    chars = chars.dropFirst()
                    if let e = chars.firstIndex(of: q) {
                        value = String(chars[..<e]); chars = chars[chars.index(after: e)...]
                    } else { value = String(chars); chars = chars[chars.endIndex...] }
                } else {
                    while let c = chars.first, !c.isWhitespace { value.append(c); chars = chars.dropFirst() }
                }
            }
            if !key.isEmpty { attrs[key.lowercased()] = decodeEntities(value) }
            if key.isEmpty && value.isEmpty { chars = chars.dropFirst() }
        }
        return HTMLTag(name: name.lowercased(), attributes: attrs)
    }

    static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{A0}",
        "copy": "©", "reg": "®", "trade": "™", "hellip": "…", "mdash": "—", "ndash": "–",
        "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”", "bull": "•", "middot": "·",
        "deg": "°", "times": "×", "divide": "÷", "plusmn": "±", "laquo": "«", "raquo": "»",
        "euro": "€", "pound": "£", "yen": "¥", "sect": "§", "para": "¶", "micro": "µ",
        "auml": "ä", "ouml": "ö", "uuml": "ü", "Auml": "Ä", "Ouml": "Ö", "Uuml": "Ü", "szlig": "ß",
        "eacute": "é", "egrave": "è", "aacute": "á", "agrave": "à", "ccedil": "ç", "ntilde": "ñ",
        "rarr": "→", "larr": "←", "uarr": "↑", "darr": "↓", "le": "≤", "ge": "≥", "ne": "≠",
    ]

    static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = ""
        out.reserveCapacity(s.count)
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            if c == "&", let semi = s[i...].prefix(12).firstIndex(of: ";") {
                let body = s[s.index(after: i)..<semi]
                var rep: String?
                if body.hasPrefix("#x") || body.hasPrefix("#X") {
                    if let v = UInt32(body.dropFirst(2), radix: 16), let u = Unicode.Scalar(v) { rep = String(Character(u)) }
                } else if body.hasPrefix("#") {
                    if let v = UInt32(body.dropFirst()), let u = Unicode.Scalar(v) { rep = String(Character(u)) }
                } else {
                    rep = namedEntities[String(body)]
                }
                if let rep { out += rep; i = s.index(after: semi); continue }
            }
            out.append(c)
            i = s.index(after: i)
        }
        return out
    }

    /// Extracts (title, plain text) from an HTML document.
    static func extractText(_ html: String) -> (title: String?, text: String) {
        var title: String?
        var inTitle = false
        var titleText = ""
        var parts: [Substring] = []
        scan(html, onTag: { tag in
            if tag.name == "title" { inTitle = true; titleText = "" }
            else if tag.name == "/title" { inTitle = false; if title == nil { title = titleText } }
        }, onText: { text in
            if inTitle { titleText += text } else { parts.append(text) }
        })
        let text = decodeEntities(parts.joined(separator: " "))
            .split(whereSeparator: { $0.isWhitespace || $0 == "\u{A0}" })
            .joined(separator: " ")
        let t = title.map { decodeEntities($0).trimmingCharacters(in: .whitespacesAndNewlines) }
        return (t?.isEmpty == false ? t : nil, text)
    }
}
