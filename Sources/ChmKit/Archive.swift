import Foundation

/// Random-access reader for an ITSF (.chm) container.
public final class ChmArchive: @unchecked Sendable {
    public struct Entry: Sendable {
        public let name: String
        public let section: Int
        public let offset: Int
        public let length: Int
    }

    private struct LZXInfo {
        let windowBits: Int
        let framesPerReset: Int
        let resetTable: [Int]       // compressed offset per 32k frame
        let uncompressedLength: Int
        let compressedLength: Int
        let contentStart: Int       // absolute file offset of the compressed stream
    }

    public let url: URL
    public let lcid: Int
    private let data: Data
    private let contentOffset: Int
    public private(set) var entries: [Entry] = []
    private var byLowerName: [String: Int] = [:]
    private var lzx: LZXInfo?

    private let lock = NSLock()
    private var cache: [Int: [UInt8]] = [:]
    private var cacheOrder: [Int] = []
    private let cacheCapacity = 24
    private var decoder: LZXDecoder?

    public init(url: URL) throws {
        self.url = url
        data = try Data(contentsOf: url, options: [.alwaysMapped])
        guard data.count >= 0x58, data.prefix(4) == Data("ITSF".utf8) else { throw ChmError.notAChm }
        let version = data.u32(4)
        let headerLen = data.u32(8)
        lcid = data.u32(20)
        let dirOffset = data.u64(72)
        let dirLength = data.u64(80)
        if version >= 3 && headerLen >= 0x60 {
            contentOffset = data.u64(88)
        } else {
            contentOffset = dirOffset + dirLength
        }
        guard dirOffset > 0, dirOffset + 0x54 <= data.count, contentOffset <= data.count else {
            throw ChmError.corrupt("bad header")
        }
        try parseDirectory(at: dirOffset, length: dirLength)
        try setupCompression()
    }

    // MARK: Directory

    private func parseDirectory(at offset: Int, length: Int) throws {
        guard data.range(offset, 4) == Data("ITSP".utf8) else { throw ChmError.corrupt("missing ITSP") }
        let headerLen = data.u32(offset + 8)
        let chunkSize = data.u32(offset + 16)
        let numChunks = data.u32(offset + 44)
        guard chunkSize >= 32, chunkSize <= 1 << 20 else { throw ChmError.corrupt("bad chunk size") }
        let chunksStart = offset + headerLen
        let pmgl = Data("PMGL".utf8)
        for i in 0..<numChunks {
            let c = chunksStart + i * chunkSize
            guard c + chunkSize <= data.count else { break }
            guard data.range(c, 4) == pmgl else { continue }
            let free = data.u32(c + 4)
            let end = c + chunkSize - min(free, chunkSize - 20)
            var p = c + 20
            while p < end {
                guard let nameLen = data.encint(&p), p + nameLen <= end else { break }
                let nameBytes = data.range(p, nameLen)
                p += nameLen
                guard let section = data.encint(&p), let off = data.encint(&p), let len = data.encint(&p) else { break }
                let name = String(data: nameBytes, encoding: .utf8) ?? String(decoding: nameBytes, as: UTF8.self)
                byLowerName[name.lowercased()] = entries.count
                entries.append(Entry(name: name, section: section, offset: off, length: len))
            }
        }
        guard !entries.isEmpty else { throw ChmError.corrupt("empty directory") }
    }

    private func setupCompression() throws {
        guard let content = entry("::DataSpace/Storage/MSCompressed/Content"),
              let control = entry("::DataSpace/Storage/MSCompressed/ControlData"),
              let reset = entry("::DataSpace/Storage/MSCompressed/Transform/{7FC28940-9D31-11D0-9B27-00A0C91E9C7C}/InstanceData/ResetTable")
        else { return } // archive without compressed section
        let cd = try readSection0(control)
        guard cd.count >= 0x18, cd.range(4, 4) == Data("LZXC".utf8) else { throw ChmError.corrupt("bad LZXC") }
        var resetInterval = cd.u32(0x0C)
        var windowSize = cd.u32(0x10)
        if cd.u32(0x08) == 2 {
            resetInterval *= lzxFrameSize
            windowSize *= lzxFrameSize
        }
        guard resetInterval >= lzxFrameSize, resetInterval % lzxFrameSize == 0 else { throw ChmError.corrupt("bad reset interval") }
        var windowBits = 15
        while (1 << windowBits) < windowSize && windowBits < 21 { windowBits += 1 }

        let rt = try readSection0(reset)
        guard rt.count >= 0x28 else { throw ChmError.corrupt("bad reset table") }
        let count = rt.u32(4)
        let entrySize = rt.u32(8)
        let tableOffset = rt.u32(12)
        let uncompressed = rt.u64(0x10)
        let compressed = rt.u64(0x18)
        var table: [Int] = []
        table.reserveCapacity(count)
        for i in 0..<count {
            let p = tableOffset + i * entrySize
            guard p + entrySize <= rt.count else { break }
            table.append(entrySize == 4 ? rt.u32(p) : rt.u64(p))
        }
        let start = contentOffset + content.offset
        guard start + content.length <= data.count else { throw ChmError.corrupt("content out of range") }
        lzx = LZXInfo(windowBits: windowBits, framesPerReset: resetInterval / lzxFrameSize,
                      resetTable: table, uncompressedLength: uncompressed,
                      compressedLength: min(compressed, content.length), contentStart: start)
    }

    // MARK: Lookup

    /// Normalizes a path inside the archive ("foo.htm" → "/foo.htm").
    public static func normalize(_ path: String) -> String {
        var p = path.replacingOccurrences(of: "\\", with: "/")
        if !p.hasPrefix("/") && !p.hasPrefix("::") { p = "/" + p }
        return p
    }

    public func entry(_ path: String) -> Entry? {
        let key = Self.normalize(path).lowercased()
        if let i = byLowerName[key] { return entries[i] }
        return nil
    }

    public func contains(_ path: String) -> Bool { entry(path) != nil }

    /// All user-visible files (not internal metadata), e.g. "/index.htm".
    public var files: [Entry] {
        entries.filter { $0.name.hasPrefix("/") && !$0.name.hasSuffix("/") && !$0.name.hasPrefix("/#") && !$0.name.hasPrefix("/$") }
    }

    public func read(_ path: String) throws -> Data {
        guard let e = entry(path) else { throw ChmError.notFound(path) }
        return try read(e)
    }

    public func read(_ e: Entry) throws -> Data {
        if e.length == 0 { return Data() }
        switch e.section {
        case 0: return try readSection0(e)
        case 1: return try readCompressed(offset: e.offset, length: e.length)
        default: throw ChmError.corrupt("unknown section \(e.section)")
        }
    }

    private func readSection0(_ e: Entry) throws -> Data {
        let start = contentOffset + e.offset
        guard start >= 0, start + e.length <= data.count else { throw ChmError.corrupt("entry out of range: \(e.name)") }
        return data.subdata(in: start..<(start + e.length))
    }

    // MARK: Compressed section

    private func readCompressed(offset: Int, length: Int) throws -> Data {
        guard let lzx else { throw ChmError.corrupt("no compressed section") }
        guard offset + length <= lzx.uncompressedLength else { throw ChmError.corrupt("entry beyond compressed data") }
        let groupBytes = lzx.framesPerReset * lzxFrameSize
        var out = Data(capacity: length)
        var cursor = offset
        let end = offset + length
        while cursor < end {
            let g = cursor / groupBytes
            let block = try group(g, lzx)
            let inGroup = cursor - g * groupBytes
            let n = min(end - cursor, block.count - inGroup)
            guard n > 0 else { throw ChmError.corrupt("short LZX group") }
            block.withUnsafeBufferPointer { out.append($0.baseAddress! + inGroup, count: n) }
            cursor += n
        }
        return out
    }

    private func group(_ g: Int, _ lzx: LZXInfo) throws -> [UInt8] {
        lock.lock()
        defer { lock.unlock() }
        if let hit = cache[g] {
            if let i = cacheOrder.firstIndex(of: g) { cacheOrder.remove(at: i); cacheOrder.append(g) }
            return hit
        }
        let firstFrame = g * lzx.framesPerReset
        guard firstFrame < lzx.resetTable.count else { throw ChmError.corrupt("reset table too short") }
        let cStart = lzx.resetTable[firstFrame]
        let nextFrame = firstFrame + lzx.framesPerReset
        let cEnd = nextFrame < lzx.resetTable.count ? lzx.resetTable[nextFrame] : lzx.compressedLength
        guard cStart <= cEnd, cEnd <= lzx.compressedLength else { throw ChmError.corrupt("bad reset table entry") }
        let groupBytes = lzx.framesPerReset * lzxFrameSize
        let outLen = min(groupBytes, lzx.uncompressedLength - g * groupBytes)
        let input = [UInt8](data[(lzx.contentStart + cStart)..<(lzx.contentStart + cEnd)])
        if decoder == nil { decoder = try LZXDecoder(windowBits: lzx.windowBits) }
        let out = try decoder!.decode(input, outputLength: outLen, startOffset: g * groupBytes)
        cache[g] = out
        cacheOrder.append(g)
        if cacheOrder.count > cacheCapacity { cache[cacheOrder.removeFirst()] = nil }
        return out
    }
}

// MARK: - Byte helpers

extension Data {
    @inline(__always) func u32(_ o: Int) -> Int {
        guard o >= 0, o + 4 <= count else { return 0 }
        return Int(self[startIndex + o]) | Int(self[startIndex + o + 1]) << 8 | Int(self[startIndex + o + 2]) << 16 | Int(self[startIndex + o + 3]) << 24
    }

    @inline(__always) func u16(_ o: Int) -> Int {
        guard o >= 0, o + 2 <= count else { return 0 }
        return Int(self[startIndex + o]) | Int(self[startIndex + o + 1]) << 8
    }

    @inline(__always) func u64(_ o: Int) -> Int {
        let lo = u32(o), hi = u32(o + 4)
        return hi > 0x7FFF_FFFF ? 0 : lo | hi << 32
    }

    func range(_ o: Int, _ n: Int) -> Data {
        guard o >= 0, n >= 0, o + n <= count else { return Data() }
        return subdata(in: (startIndex + o)..<(startIndex + o + n))
    }

    /// Reads a CHM "encint" (7 bits per byte, big-endian, high bit = continue).
    func encint(_ p: inout Int) -> Int? {
        var v = 0
        for _ in 0..<9 {
            guard p < count else { return nil }
            let b = Int(self[startIndex + p])
            p += 1
            v = (v << 7) | (b & 0x7F)
            if b & 0x80 == 0 { return v }
        }
        return nil
    }
}
