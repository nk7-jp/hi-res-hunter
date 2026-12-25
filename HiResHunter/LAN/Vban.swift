import Foundation

/// VBAN (VB-Audio's LAN audio format) audio packets, compatible with VoiceMeeter and
/// the Windows version of Hi-Res Hunter. A 28-byte header ("VBAN", rate, samples per
/// packet, channels, format, 16-byte stream name, frame counter) followed by
/// uncompressed PCM. UDP port 6980, at most 256 samples and 1436 data bytes per packet.
enum Vban {
    static let port: UInt16 = 6980
    static let headerSize = 28
    static let maxData = 1436
    static let maxSamples = 256

    private static let rates: [Int] = [
        6000, 12000, 24000, 48000, 96000, 192000, 384000,
        8000, 16000, 32000, 64000, 128000, 256000, 512000,
        11025, 22050, 44100, 88200, 176400, 352800, 705600,
    ]

    static func rateIndex(_ rate: Int) -> Int? { rates.firstIndex(of: rate) }

    enum Format: UInt8 {
        case int16 = 1, int24 = 2, int32 = 3, float32 = 4
        var bytes: Int { self == .int16 ? 2 : self == .int24 ? 3 : 4 }
    }

    struct Header: Equatable {
        var sampleRate: Int
        var samples: Int
        var channels: Int
        var format: Format
        var streamName: String
        var counter: UInt32
    }

    /// Reads the header of a PCM audio packet; nil for anything else.
    static func parse(_ p: UnsafeRawBufferPointer) -> Header? {
        guard p.count >= headerSize, p[0] == 0x56, p[1] == 0x42, p[2] == 0x41, p[3] == 0x4E else { return nil } // "VBAN"
        guard p[4] & 0xE0 == 0, p[7] & 0xF0 == 0 else { return nil } // audio sub-protocol, PCM codec
        let ri = Int(p[4] & 0x1F)
        guard ri < rates.count, let format = Format(rawValue: p[7] & 0x07) else { return nil }
        let samples = Int(p[5]) + 1, channels = Int(p[6]) + 1
        guard p.count >= headerSize + samples * channels * format.bytes else { return nil }
        var nameBytes = [UInt8](p[8..<24])
        if let end = nameBytes.firstIndex(of: 0) { nameBytes.removeSubrange(end...) }
        let counter = UInt32(p[24]) | UInt32(p[25]) << 8 | UInt32(p[26]) << 16 | UInt32(p[27]) << 24
        return Header(sampleRate: rates[ri], samples: samples, channels: channels, format: format,
                      streamName: String(decoding: nameBytes, as: UTF8.self), counter: counter)
    }

    /// Decodes the PCM into left/right floats. Mono goes to both sides; extra channels are dropped.
    static func decode(_ p: UnsafeRawBufferPointer, _ h: Header, left: inout [Float], right: inout [Float]) {
        let bps = h.format.bytes, stride = bps * h.channels
        if left.count < h.samples { left = [Float](repeating: 0, count: h.samples); right = left }
        for i in 0..<h.samples {
            let at = headerSize + i * stride
            left[i] = sample(p, at, h.format)
            right[i] = h.channels > 1 ? sample(p, at + bps, h.format) : left[i]
        }
    }

    private static func sample(_ p: UnsafeRawBufferPointer, _ at: Int, _ f: Format) -> Float {
        switch f {
        case .int16:
            return Float(Int16(bitPattern: UInt16(p[at]) | UInt16(p[at + 1]) << 8)) / 32768
        case .int24:
            let v = Int32(bitPattern: UInt32(p[at]) << 8 | UInt32(p[at + 1]) << 16 | UInt32(p[at + 2]) << 24) >> 8
            return Float(v) / 8_388_608
        case .int32:
            let v = Int32(bitPattern: UInt32(p[at]) | UInt32(p[at + 1]) << 8 | UInt32(p[at + 2]) << 16 | UInt32(p[at + 3]) << 24)
            return Float(Double(v) / 2_147_483_648)
        case .float32:
            return Float(bitPattern: UInt32(p[at]) | UInt32(p[at + 1]) << 8 | UInt32(p[at + 2]) << 16 | UInt32(p[at + 3]) << 24)
        }
    }

    static func samplesPerPacket(channels: Int, format: Format) -> Int {
        min(maxSamples, maxData / (channels * format.bytes))
    }
}

/// Packs stereo floats into VBAN packets (24-bit PCM by default).
final class VbanPacketizer {
    private var packet: [UInt8]
    private let perPacket: Int
    private let format: Vban.Format
    private var filled = 0
    private var counter: UInt32 = 0

    init?(streamName: String, sampleRate: Int, format: Vban.Format = .int24) {
        guard let ri = Vban.rateIndex(sampleRate) else { return nil }
        self.format = format
        perPacket = Vban.samplesPerPacket(channels: 2, format: format)
        packet = [UInt8](repeating: 0, count: Vban.headerSize + perPacket * 2 * format.bytes)
        packet[0] = 0x56; packet[1] = 0x42; packet[2] = 0x41; packet[3] = 0x4E
        packet[4] = UInt8(ri)
        packet[5] = UInt8(perPacket - 1)
        packet[6] = 1
        packet[7] = format.rawValue
        for (i, b) in Array(streamName.utf8.prefix(16)).enumerated() { packet[8 + i] = b }
    }

    func write(left: UnsafeBufferPointer<Float>, right: UnsafeBufferPointer<Float>, send: ([UInt8]) -> Void) {
        let bps = format.bytes
        for i in 0..<left.count {
            let at = Vban.headerSize + filled * 2 * bps
            put(at, left[i])
            put(at + bps, right[i])
            filled += 1
            guard filled == perPacket else { continue }
            packet[24] = UInt8(truncatingIfNeeded: counter)
            packet[25] = UInt8(truncatingIfNeeded: counter >> 8)
            packet[26] = UInt8(truncatingIfNeeded: counter >> 16)
            packet[27] = UInt8(truncatingIfNeeded: counter >> 24)
            counter &+= 1
            send(packet)
            filled = 0
        }
    }

    private func put(_ at: Int, _ value: Float) {
        let v = max(-1, min(1, value.isFinite ? value : 0))
        switch format {
        case .int16:
            let x = Int16(max(-32768, min(32767, (v * 32768).rounded())))
            let u = UInt16(bitPattern: x)
            packet[at] = UInt8(u & 0xFF); packet[at + 1] = UInt8(u >> 8)
        case .int24:
            let x = Int32(max(-8_388_608, min(8_388_607, (v * 8_388_608).rounded())))
            let u = UInt32(bitPattern: x)
            packet[at] = UInt8(u & 0xFF); packet[at + 1] = UInt8((u >> 8) & 0xFF); packet[at + 2] = UInt8((u >> 16) & 0xFF)
        case .int32:
            let x = Int32(max(-2_147_483_648, min(2_147_483_647, (Double(v) * 2_147_483_648).rounded())))
            let u = UInt32(bitPattern: x)
            for k in 0..<4 { packet[at + k] = UInt8((u >> (8 * k)) & 0xFF) }
        case .float32:
            let u = v.bitPattern
            for k in 0..<4 { packet[at + k] = UInt8((u >> (8 * k)) & 0xFF) }
        }
    }
}

/// Passes audio from the network to the output device. Packets arrive on the sender's
/// clock, so when the fill drifts from the target the read speed changes by up to ±0.5 %
/// (linear interpolation). `rateRatio` converts between different sample rates.
final class DriftBuffer: @unchecked Sendable {
    private var l: [Float], r: [Float]
    private let capacity: Int
    private(set) var target: Int
    private var written = 0
    private var readPos = 0.0
    private var primed = false
    private let lock = NSLock()
    var rateRatio = 1.0

    init(targetFrames: Int) {
        target = max(64, targetFrames)
        capacity = target * 8
        l = [Float](repeating: 0, count: capacity)
        r = l
    }

    var fill: Int { lock.withLock { written - Int(readPos) } }

    func write(_ left: [Float], _ right: [Float], count: Int) {
        lock.withLock {
            for i in 0..<count {
                let idx = written % capacity
                l[idx] = left[i]; r[idx] = right[i]
                written += 1
            }
            if written - Int(readPos) > capacity - 2 { readPos = Double(written - target) }
        }
    }

    /// Fills `frames` samples; silence (and re-priming) when the network falls behind.
    func read(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        lock.withLock {
            let fill = Double(written) - readPos
            if !primed {
                if fill < Double(target) {
                    left.update(repeating: 0, count: frames); right.update(repeating: 0, count: frames)
                    return
                }
                primed = true
            }
            let ratio = rateRatio * (1 + max(-0.005, min(0.005, (fill - Double(target)) / Double(target) * 0.01)))
            for i in 0..<frames {
                let i0 = Int(readPos.rounded(.down))
                if i0 + 1 >= written {
                    (left + i).update(repeating: 0, count: frames - i)
                    (right + i).update(repeating: 0, count: frames - i)
                    primed = false
                    return
                }
                let t = Float(readPos - Double(i0))
                let a = i0 % capacity, b = (i0 + 1) % capacity
                left[i] = l[a] + (l[b] - l[a]) * t
                right[i] = r[a] + (r[b] - r[a]) * t
                readPos += ratio
            }
        }
    }
}
