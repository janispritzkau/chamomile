// LZX decompressor for the CHM ("MSCompressed") variant.
//
// Written from the public format descriptions (MS-PATCH LZXD, the unofficial
// CHM specification) with libmspack's lzxd.c behaviour as the reference for
// frame alignment and reset semantics. Every decode call starts from a reset
// point, so the decoder only ever handles a single reset interval.

import Foundation

public enum ChmError: Error, CustomStringConvertible {
    case notAChm
    case corrupt(String)
    case notFound(String)

    public var description: String {
        switch self {
        case .notAChm: return "Not a CHM file"
        case .corrupt(let s): return "Corrupt CHM: \(s)"
        case .notFound(let s): return "Not found: \(s)"
        }
    }
}

let lzxFrameSize = 32768

private let extraBits: [Int] = (0..<51).map { $0 < 4 ? 0 : min(($0 - 2) / 2, 17) }
private let positionBase: [Int] = {
    var b = [Int](repeating: 0, count: 51)
    for i in 1..<51 { b[i] = b[i - 1] + (1 << extraBits[i - 1]) }
    return b
}()

/// Canonical Huffman table with a single flat lookup level.
private struct Huffman {
    var lens: [UInt8]
    var table: [UInt16] = []
    var maxLen = 0

    init(count: Int) { lens = [UInt8](repeating: 0, count: count) }

    var isEmpty: Bool { maxLen == 0 }

    mutating func build() throws {
        maxLen = Int(lens.max() ?? 0)
        guard maxLen > 0 else { table = []; return }
        var counts = [Int](repeating: 0, count: 17)
        for l in lens where l > 0 { counts[Int(l)] += 1 }
        var left = 1
        for len in 1...maxLen {
            left = (left << 1) - counts[len]
            if left < 0 { throw ChmError.corrupt("over-subscribed Huffman table") }
        }
        var next = [Int](repeating: 0, count: 18)
        var code = 0
        for bits in 1...maxLen {
            code = (code + counts[bits - 1]) << 1
            next[bits] = code
        }
        // counts[0] must not contribute to code assignment.
        // (counts[0] is always 0 since we skip zero lengths above.)
        table = [UInt16](repeating: 0xFFFF, count: 1 << maxLen)
        for (sym, l8) in lens.enumerated() where l8 > 0 {
            let l = Int(l8)
            let c = next[l]
            next[l] += 1
            let shift = maxLen - l
            let start = c << shift
            let n = 1 << shift
            for i in start..<(start + n) { table[i] = UInt16(sym) }
        }
    }
}

final class LZXDecoder {
    private let windowSize: Int
    private let mainElements: Int
    private var window: [UInt8]

    // bitstream
    private var input: [UInt8] = []
    private var pos = 0
    private var buf: UInt64 = 0
    private var nbits = 0

    // state
    private var r0 = 1, r1 = 1, r2 = 1
    private var main = Huffman(count: 256 + 50 * 8)
    private var length = Huffman(count: 249)
    private var aligned = Huffman(count: 8)
    private var pretree = Huffman(count: 20)
    private var blockType = 0
    private var blockRemaining = 0
    private var blockLength = 0
    private var intelFileSize = 0
    private var intelStarted = false

    init(windowBits: Int) throws {
        guard (15...21).contains(windowBits) else { throw ChmError.corrupt("bad LZX window \(windowBits)") }
        windowSize = 1 << windowBits
        let slots: Int
        switch windowBits {
        case 20: slots = 42
        case 21: slots = 50
        default: slots = windowBits * 2
        }
        mainElements = 256 + slots * 8
        window = [UInt8](repeating: 0, count: windowSize)
        main = Huffman(count: mainElements)
    }

    // MARK: bits

    @inline(__always) private func ensure(_ k: Int) {
        while nbits < k {
            var w: UInt64 = 0
            if pos + 1 < input.count {
                w = UInt64(input[pos]) | (UInt64(input[pos + 1]) << 8)
            } else if pos < input.count {
                w = UInt64(input[pos])
            }
            pos += 2
            buf = (buf << 16) | w
            nbits += 16
        }
    }

    @inline(__always) private func peek(_ k: Int) -> Int {
        Int((buf >> UInt64(nbits - k)) & ((1 << UInt64(k)) - 1))
    }

    @inline(__always) private func remove(_ k: Int) {
        nbits -= k
        buf &= nbits == 0 ? 0 : (UInt64(1) << UInt64(nbits)) - 1
    }

    @inline(__always) private func read(_ k: Int) -> Int {
        if k == 0 { return 0 }
        ensure(k)
        let v = peek(k)
        remove(k)
        return v
    }

    @inline(__always) private func symbol(_ h: inout Huffman) throws -> Int {
        guard h.maxLen > 0 else { throw ChmError.corrupt("empty Huffman table used") }
        ensure(h.maxLen)
        let s = Int(h.table[peek(h.maxLen)])
        if s == 0xFFFF { throw ChmError.corrupt("invalid Huffman code") }
        remove(Int(h.lens[s]))
        return s
    }

    private func readLengths(_ lens: inout [UInt8], from first: Int, to last: Int) throws {
        for i in 0..<20 { pretree.lens[i] = UInt8(read(4)) }
        try pretree.build()
        var x = first
        while x < last {
            let z = try symbol(&pretree)
            switch z {
            case 17:
                var y = read(4) + 4
                while y > 0 && x < last { lens[x] = 0; x += 1; y -= 1 }
            case 18:
                var y = read(5) + 20
                while y > 0 && x < last { lens[x] = 0; x += 1; y -= 1 }
            case 19:
                var y = read(1) + 4
                let z2 = try symbol(&pretree)
                var v = Int(lens[x]) - z2
                if v < 0 { v += 17 }
                while y > 0 && x < last { lens[x] = UInt8(v); x += 1; y -= 1 }
            default:
                var v = Int(lens[x]) - z
                if v < 0 { v += 17 }
                lens[x] = UInt8(v)
                x += 1
            }
        }
    }

    private func reset() {
        r0 = 1; r1 = 1; r2 = 1
        blockType = 0
        blockRemaining = 0
        blockLength = 0
        intelStarted = false
        for i in 0..<main.lens.count { main.lens[i] = 0 }
        for i in 0..<length.lens.count { length.lens[i] = 0 }
        main.maxLen = 0
        length.maxLen = 0
    }

    private func readBlockHeader() throws {
        if blockType == 3 && (blockLength & 1) == 1 { pos += 1 }
        blockType = read(3)
        let hi = read(16), lo = read(8)
        blockLength = (hi << 8) | lo
        blockRemaining = blockLength
        switch blockType {
        case 2:
            for i in 0..<8 { aligned.lens[i] = UInt8(read(3)) }
            try aligned.build()
            fallthrough
        case 1:
            try readLengths(&main.lens, from: 0, to: 256)
            try readLengths(&main.lens, from: 256, to: mainElements)
            try main.build()
            if main.lens[0xE8] != 0 { intelStarted = true }
            try readLengths(&length.lens, from: 0, to: 249)
            try length.build()
        case 3:
            intelStarted = true
            ensure(16)
            if nbits > 16 { pos -= 2 }
            nbits = 0
            buf = 0
            guard pos + 12 <= input.count else { throw ChmError.corrupt("truncated uncompressed block") }
            func le32(_ p: Int) -> Int {
                Int(input[p]) | Int(input[p + 1]) << 8 | Int(input[p + 2]) << 16 | Int(input[p + 3]) << 24
            }
            r0 = le32(pos); r1 = le32(pos + 4); r2 = le32(pos + 8)
            pos += 12
        default:
            throw ChmError.corrupt("bad LZX block type \(blockType)")
        }
    }

    /// Decodes `outputLength` bytes from a stream that begins at a reset point.
    /// `startOffset` is the absolute uncompressed offset (for E8 translation).
    func decode(_ data: [UInt8], outputLength: Int, startOffset: Int) throws -> [UInt8] {
        input = data
        pos = 0; buf = 0; nbits = 0
        reset()
        var out = [UInt8]()
        out.reserveCapacity(outputLength)

        if read(1) == 1 {
            let hi = read(16), lo = read(16)
            intelFileSize = (hi << 16) | lo
        } else {
            intelFileSize = 0
        }

        var windowPos = 0
        let mask = windowSize - 1
        while out.count < outputLength {
            let frameSize = min(lzxFrameSize, outputLength - out.count)
            if windowPos >= windowSize { windowPos = 0 }
            let frameStart = windowPos
            let frameEnd = frameStart + frameSize

            while windowPos < frameEnd {
                if blockRemaining == 0 { try readBlockHeader() }
                if pos > input.count + 32 { throw ChmError.corrupt("LZX input overrun") }

                if blockType == 3 {
                    let run = min(blockRemaining, frameEnd - windowPos)
                    guard pos + run <= input.count else { throw ChmError.corrupt("truncated uncompressed data") }
                    for i in 0..<run { window[windowPos + i] = input[pos + i] }
                    pos += run
                    windowPos += run
                    blockRemaining -= run
                    continue
                }

                let isAligned = blockType == 2
                while windowPos < frameEnd && blockRemaining > 0 {
                    let mainElement = try symbol(&main)
                    if mainElement < 256 {
                        window[windowPos] = UInt8(mainElement)
                        windowPos += 1
                        blockRemaining -= 1
                        continue
                    }
                    let m = mainElement - 256
                    var matchLength = m & 7
                    if matchLength == 7 { matchLength += try symbol(&length) }
                    matchLength += 2
                    var matchOffset = m >> 3

                    if matchOffset > 2 {
                        let extra = extraBits[matchOffset]
                        if isAligned {
                            var off = positionBase[matchOffset] - 2
                            if extra > 3 {
                                off += read(extra - 3) << 3
                                off += try symbol(&aligned)
                            } else if extra == 3 {
                                off += try symbol(&aligned)
                            } else if extra > 0 {
                                off += read(extra)
                            } else {
                                off = 1
                            }
                            matchOffset = off
                        } else {
                            if matchOffset != 3 {
                                matchOffset = positionBase[matchOffset] - 2 + read(extra)
                            } else {
                                matchOffset = 1
                            }
                        }
                        r2 = r1; r1 = r0; r0 = matchOffset
                    } else if matchOffset == 0 {
                        matchOffset = r0
                    } else if matchOffset == 1 {
                        matchOffset = r1; r1 = r0; r0 = matchOffset
                    } else {
                        matchOffset = r2; r2 = r0; r0 = matchOffset
                    }

                    if windowPos + matchLength > windowSize || matchLength > blockRemaining {
                        throw ChmError.corrupt("LZX match overrun")
                    }
                    var src = (windowPos - matchOffset) & mask
                    for _ in 0..<matchLength {
                        window[windowPos] = window[src]
                        windowPos += 1
                        src = (src + 1) & mask
                    }
                    blockRemaining -= matchLength
                }
            }
            // The final frame may be cut short by the declared length while the
            // encoder's last match runs past it; that tail is simply discarded.
            let isLastFrame = out.count + frameSize >= outputLength
            if windowPos != frameEnd && !(isLastFrame && windowPos > frameEnd) {
                throw ChmError.corrupt("LZX frame overrun")
            }

            var frame = Array(window[frameStart..<frameEnd])
            let absolute = startOffset + out.count
            if intelStarted && intelFileSize != 0 && absolute / lzxFrameSize < 32768 && frameSize > 10 {
                e8(&frame, curpos: absolute)
            }
            out.append(contentsOf: frame)

            // Re-align the bitstream to 16 bits at each frame boundary.
            if nbits > 0 {
                let r = nbits & 15
                if r > 0 { remove(r) }
            }
        }
        input = []
        return out
    }

    private func e8(_ data: inout [UInt8], curpos start: Int) {
        var curpos = start
        var i = 0
        let end = data.count - 10
        let fileSize = intelFileSize
        while i < end {
            if data[i] != 0xE8 { i += 1; curpos += 1; continue }
            i += 1
            let abs = Int(Int32(bitPattern: UInt32(data[i]) | UInt32(data[i + 1]) << 8 | UInt32(data[i + 2]) << 16 | UInt32(data[i + 3]) << 24))
            if abs >= -curpos && abs < fileSize {
                let rel = abs >= 0 ? abs - curpos : abs + fileSize
                let u = UInt32(bitPattern: Int32(truncatingIfNeeded: rel))
                data[i] = UInt8(u & 0xFF); data[i + 1] = UInt8((u >> 8) & 0xFF)
                data[i + 2] = UInt8((u >> 16) & 0xFF); data[i + 3] = UInt8(u >> 24)
            }
            i += 4
            curpos += 5
        }
    }
}
