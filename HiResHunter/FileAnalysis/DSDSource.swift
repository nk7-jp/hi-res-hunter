import Foundation

/// Reads DSF and DSDIFF (DFF) files and converts the 1-bit DSD stream to PCM at 176.4 kHz
/// (or 192 kHz for 48 kHz-family DSD) with a windowed-sinc low-pass decimator.
///
/// The filter is applied with per-byte lookup tables: for each group of 8 taps, the
/// contribution of all 256 possible byte values is precomputed, so one output sample
/// costs (taps / 8) table lookups instead of `taps` multiplies.
final class DSDSource: AudioSource {
    enum Container { case dsf, dff }

    let info: SourceInfo

    private let handle: FileHandle
    private let container: Container
    private let channels: Int
    private let lsbFirst: Bool
    private let dataStart: UInt64
    private let dataBytes: UInt64            // per file, all channels
    private let dsfBlockSize: Int            // DSF: bytes per channel per block
    private let totalOutputFrames: Int64
    private var outputFramesDone: Int64 = 0
    private var bytesRead: UInt64 = 0

    private let decimation: Int              // input bits per output sample
    private let stepBytes: Int               // decimation / 8
    private let tableCount: Int              // taps / 8
    private let tables: [[Float]]            // [tableCount][256]
    private var pending: [[UInt8]]           // per channel, not yet consumed
    private var leftOut: [Float] = []
    private var rightOut: [Float] = []

    init(url: URL, container: Container) throws {
        self.container = container
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            throw AudioSourceError.corrupt("開けません")
        }
        self.handle = handle
        let fileSize = Int64((try? handle.seekToEnd()) ?? 0)
        try handle.seek(toOffset: 0)

        var rate = 0
        var ch = 0
        var lsb = true
        var start: UInt64 = 0
        var bytes: UInt64 = 0
        var blockSize = 4096
        var samplesPerChannel: UInt64 = 0

        switch container {
        case .dsf:
            let header = try Self.read(handle, 28)
            guard header.prefix(4) == Data("DSD ".utf8) else { throw AudioSourceError.corrupt("DSF ヘッダーがありません") }
            let fmt = try Self.read(handle, 52)
            guard fmt.prefix(4) == Data("fmt ".utf8) else { throw AudioSourceError.corrupt("fmt チャンクがありません") }
            ch = Int(fmt.le32(24))
            rate = Int(fmt.le32(28))
            lsb = fmt.le32(32) == 1
            samplesPerChannel = fmt.le64(36)
            blockSize = Int(fmt.le32(44))
            let fmtSize = fmt.le64(4)
            try handle.seek(toOffset: 28 + fmtSize)
            let dataHeader = try Self.read(handle, 12)
            guard dataHeader.prefix(4) == Data("data".utf8) else { throw AudioSourceError.corrupt("data チャンクがありません") }
            start = 28 + fmtSize + 12
            bytes = dataHeader.le64(4) - 12

        case .dff:
            let frm = try Self.read(handle, 16)
            guard frm.prefix(4) == Data("FRM8".utf8), frm.subdata(in: 12..<16) == Data("DSD ".utf8) else {
                throw AudioSourceError.corrupt("DSDIFF ヘッダーがありません")
            }
            var offset: UInt64 = 16
            let end = UInt64(fileSize)
            lsb = false
            while offset + 12 <= end {
                try handle.seek(toOffset: offset)
                let ck = try Self.read(handle, 12)
                let id = String(decoding: ck.prefix(4), as: UTF8.self)
                let size = ck.be64(4)
                let body = offset + 12
                if id == "PROP" {
                    // 'SND ' then sub-chunks.
                    var sub = body + 4
                    while sub + 12 <= body + size {
                        try handle.seek(toOffset: sub)
                        let sck = try Self.read(handle, 12)
                        let sid = String(decoding: sck.prefix(4), as: UTF8.self)
                        let ssize = sck.be64(4)
                        if sid == "FS  " {
                            rate = Int(try Self.read(handle, 4).be32(0))
                        } else if sid == "CHNL" {
                            ch = Int(try Self.read(handle, 2).be16(0))
                        } else if sid == "CMPR" {
                            let type = try Self.read(handle, 4)
                            guard type == Data("DSD ".utf8) else { throw AudioSourceError.unsupported("DST 圧縮の DFF") }
                        }
                        sub += 12 + ssize + (ssize & 1)
                    }
                } else if id == "DSD " {
                    start = body
                    bytes = size
                    break
                }
                offset = body + size + (size & 1)
            }
            guard start > 0 else { throw AudioSourceError.corrupt("DSD データがありません") }
            samplesPerChannel = ch > 0 ? bytes / UInt64(ch) * 8 : 0
        }

        guard ch >= 1, rate >= 2_822_400 else { throw AudioSourceError.corrupt("チャンネル数かサンプルレートが不正です") }
        channels = ch
        lsbFirst = lsb
        dataStart = start
        dataBytes = bytes
        dsfBlockSize = blockSize

        // Output at 176.4 kHz (44.1k family) or 192 kHz (48k family).
        let family = rate % 44_100 == 0 ? 44_100 : 48_000
        let outRate = family * 4
        decimation = rate / outRate
        stepBytes = decimation / 8
        totalOutputFrames = Int64(samplesPerChannel) / Int64(decimation)

        // Low-pass at ~80 kHz, 16 output periods long.
        let taps = decimation * 16
        tableCount = taps / 8
        tables = Self.makeTables(taps: taps, cutoff: 80_000 / Double(rate), lsbFirst: lsb)
        pending = Array(repeating: [], count: ch)

        let dsdName = "DSD\(rate / family / 64 * 64)"
        info = SourceInfo(
            url: url,
            formatName: "\(dsdName) (\(container == .dsf ? "DSF" : "DFF"))",
            sampleRate: Double(outRate),
            fileSampleRate: Double(rate),
            bitsPerSample: nil,
            isLossy: false,
            isDSD: true,
            channels: ch,
            frames: totalOutputFrames,
            fileSize: fileSize
        )
        try handle.seek(toOffset: start)
    }

    deinit { try? handle.close() }

    func read(maxFrames: Int, left: inout [Float], right: inout [Float]) throws -> Bool {
        left.removeAll(keepingCapacity: true)
        right.removeAll(keepingCapacity: true)
        while left.count < maxFrames, outputFramesDone < totalOutputFrames {
            guard try fillPending() else { break }
            decode(into: &left, &right, limit: maxFrames - left.count)
        }
        return !left.isEmpty
    }

    // MARK: - Private

    /// Reads the next chunk of raw DSD bytes into `pending`. Returns false at end of data.
    private func fillPending() throws -> Bool {
        guard bytesRead < dataBytes else { return false }
        switch container {
        case .dsf:
            let groupSize = UInt64(dsfBlockSize * channels)
            let n = Int(min(groupSize, dataBytes - bytesRead))
            let data = try handle.read(upToCount: n) ?? Data()
            guard !data.isEmpty else { return false }
            bytesRead += UInt64(data.count)
            data.withUnsafeBytes { raw in
                let p = raw.bindMemory(to: UInt8.self)
                for c in 0..<channels {
                    let from = c * dsfBlockSize
                    let to = min(from + dsfBlockSize, p.count)
                    if from < to { pending[c].append(contentsOf: p[from..<to]) }
                }
            }
        case .dff:
            let chunk = UInt64(4096 * channels)
            let n = Int(min(chunk, dataBytes - bytesRead))
            let data = try handle.read(upToCount: n) ?? Data()
            guard !data.isEmpty else { return false }
            bytesRead += UInt64(data.count)
            data.withUnsafeBytes { raw in
                let p = raw.bindMemory(to: UInt8.self)
                let frames = p.count / channels
                for c in 0..<channels {
                    pending[c].reserveCapacity(pending[c].count + frames)
                    for i in 0..<frames { pending[c].append(p[i * channels + c]) }
                }
            }
        }
        return true
    }

    private func decode(into left: inout [Float], _ right: inout [Float], limit: Int) {
        let rightChannel = channels > 1 ? 1 : 0
        var produced = 0
        var pos = 0
        let available = pending[0].count
        while pos + tableCount <= available,
              produced < limit,
              outputFramesDone < totalOutputFrames {
            left.append(filter(pending[0], at: pos))
            right.append(filter(pending[rightChannel], at: pos))
            pos += stepBytes
            produced += 1
            outputFramesDone += 1
        }
        if pos > 0 {
            for c in 0..<channels { pending[c].removeFirst(min(pos, pending[c].count)) }
        }
    }

    @inline(__always)
    private func filter(_ bytes: [UInt8], at pos: Int) -> Float {
        var acc: Float = 0
        for k in 0..<tableCount {
            acc += tables[k][Int(bytes[pos + k])]
        }
        return acc
    }

    private static func makeTables(taps: Int, cutoff: Double, lsbFirst: Bool) -> [[Float]] {
        let beta = 9.0
        func besselI0(_ x: Double) -> Double {
            var sum = 1.0, term = 1.0
            for k in 1..<40 {
                term *= (x / (2 * Double(k))) * (x / (2 * Double(k)))
                sum += term
            }
            return sum
        }
        let center = Double(taps - 1) / 2
        var h = [Double](repeating: 0, count: taps)
        for i in 0..<taps {
            let t = Double(i) - center
            let sinc = t == 0 ? 2 * cutoff : sin(2 * Double.pi * cutoff * t) / (Double.pi * t)
            let r = t / center
            h[i] = sinc * besselI0(beta * sqrt(max(0, 1 - r * r))) / besselI0(beta)
        }
        let sum = h.reduce(0, +)
        h = h.map { $0 / sum } // unity gain at DC: a full-scale DSD stream (all 1s) maps to 1.0

        var tables = [[Float]](repeating: [Float](repeating: 0, count: 256), count: taps / 8)
        for k in 0..<(taps / 8) {
            for value in 0..<256 {
                var acc = 0.0
                for j in 0..<8 {
                    let bit = lsbFirst ? (value >> j) & 1 : (value >> (7 - j)) & 1
                    acc += h[k * 8 + j] * (bit == 1 ? 1 : -1)
                }
                tables[k][value] = Float(acc)
            }
        }
        return tables
    }

    private static func read(_ handle: FileHandle, _ count: Int) throws -> Data {
        guard let d = try handle.read(upToCount: count), d.count == count else {
            throw AudioSourceError.corrupt("ファイルが途中で終わっています")
        }
        return d
    }
}

private extension Data {
    func le32(_ o: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(self[startIndex + o + $1]) << (8 * $1) } }
    func le64(_ o: Int) -> UInt64 { (0..<8).reduce(0) { $0 | UInt64(self[startIndex + o + $1]) << (8 * $1) } }
    func be16(_ o: Int) -> UInt16 { (0..<2).reduce(0) { $0 << 8 | UInt16(self[startIndex + o + $1]) } }
    func be32(_ o: Int) -> UInt32 { (0..<4).reduce(0) { $0 << 8 | UInt32(self[startIndex + o + $1]) } }
    func be64(_ o: Int) -> UInt64 { (0..<8).reduce(0) { $0 << 8 | UInt64(self[startIndex + o + $1]) } }
}
