import Foundation

public enum ChmEncoding {
    /// Maps a Windows LCID to the ANSI code page CHM content was compiled with,
    /// returned as an IANA charset name.
    public static func charset(forLCID lcid: Int) -> String {
        let lang = lcid & 0x3FF
        switch lcid & 0xFFFF {
        case 0x0404, 0x0C04, 0x1404: return "big5"           // zh-TW, zh-HK, zh-MO
        case 0x0804, 0x1004: return "gbk"                    // zh-CN, zh-SG
        default: break
        }
        switch lang {
        case 0x11: return "shift_jis"
        case 0x12: return "euc-kr"
        case 0x04: return "gbk"
        case 0x19, 0x22, 0x23, 0x02, 0x2F, 0x40, 0x43, 0x44, 0x45, 0x50, 0x6D, 0x3F, 0x28: return "windows-1251"
        case 0x15, 0x05, 0x1B, 0x0E, 0x24, 0x18, 0x1C: return "windows-1250"
        case 0x1A:
            // Serbian/Croatian/Bosnian share the primary id; Cyrillic variants use 1251.
            return [0x0C1A, 0x1C1A, 0x201A].contains(lcid & 0xFFFF) ? "windows-1251" : "windows-1250"
        case 0x08: return "windows-1253"
        case 0x1F: return "windows-1254"
        case 0x0D: return "windows-1255"
        case 0x01, 0x20, 0x29: return "windows-1256"
        case 0x25, 0x26, 0x27: return "windows-1257"
        case 0x2A: return "windows-1258"
        case 0x1E: return "windows-874"
        default: return "windows-1252"
        }
    }

    public static func stringEncoding(forCharset name: String) -> String.Encoding? {
        let n = name.trimmingCharacters(in: .whitespaces).lowercased()
        if n == "utf-8" || n == "utf8" { return .utf8 }
        let cf = CFStringConvertIANACharSetNameToEncoding(n as CFString)
        guard cf != kCFStringEncodingInvalidId else { return nil }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
    }

    /// Finds a charset declared by a <meta> tag (or BOM) near the top of an HTML document.
    public static func declaredCharset(in data: Data) -> String? {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return "utf-8" }
        if data.starts(with: [0xFF, 0xFE]) { return "utf-16le" }
        if data.starts(with: [0xFE, 0xFF]) { return "utf-16be" }
        let head = data.prefix(4096)
        let lower = String(decoding: head.map { ($0 >= 0x41 && $0 <= 0x5A) ? $0 + 32 : $0 }, as: UTF8.self)
        var search = lower.startIndex
        while let r = lower.range(of: "charset", range: search..<lower.endIndex) {
            search = r.upperBound
            // Only accept matches inside a <meta ...> tag.
            guard let tagStart = lower.range(of: "<", options: .backwards, range: lower.startIndex..<r.lowerBound),
                  lower[tagStart.upperBound...].hasPrefix("meta") else { continue }
            var i = r.upperBound
            while i < lower.endIndex, lower[i] == " " { i = lower.index(after: i) }
            guard i < lower.endIndex, lower[i] == "=" else { continue }
            i = lower.index(after: i)
            while i < lower.endIndex, lower[i] == " " || lower[i] == "\"" || lower[i] == "'" { i = lower.index(after: i) }
            var j = i
            while j < lower.endIndex, !" \"';>/".contains(lower[j]) { j = lower.index(after: j) }
            let name = String(lower[i..<j])
            if !name.isEmpty { return name }
        }
        return nil
    }

    /// Decodes bytes using the given charset, falling back gracefully.
    public static func decode(_ data: Data, charset: String) -> String {
        if let enc = stringEncoding(forCharset: charset), let s = String(data: data, encoding: enc) { return s }
        if let s = String(data: data, encoding: .utf8) { return s }
        if let enc = stringEncoding(forCharset: charset) {
            // Lossy path for documents with a few invalid sequences.
            let ns = NSString(data: data, encoding: enc.rawValue)
            if let ns { return ns as String }
        }
        return String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self)
    }

    /// Decodes an HTML document: declared charset first, then the book's charset.
    public static func decodeHTML(_ data: Data, fallback: String) -> String {
        var d = data
        if d.starts(with: [0xEF, 0xBB, 0xBF]) { d = d.dropFirst(3) }
        let cs = declaredCharset(in: data) ?? fallback
        if cs.hasPrefix("utf-16"), let s = String(data: data, encoding: .utf16) { return s }
        return decode(d, charset: cs)
    }
}
