import Foundation

/// Analysis results shared between Hi-Res Hunter instances on the LAN (UDP multicast
/// 239.255.77.77:47877), byte-compatible with the Windows version's ShareProtocol.
/// No audio is sent: numbers every 100 ms and graphs (spectrum in 0.5 dB steps, vectorscope) ~15 fps.
enum ShareProtocol {
    static let group = "239.255.77.77"
    static let port: UInt16 = 47877
    static let maxBins = 8192
    static let maxPoints = 256
    private static let version: UInt8 = 1, numbersType: UInt8 = 1, graphType: UInt8 = 2

    struct Numbers {
        var sampleRate: Double
        var format: String
        var left: LevelMeter.Channel
        var right: LevelMeter.Channel
        var loudness: LoudnessMeter.Values
        var stereo: StereoAnalyzer.Values
        var slotPeakDb: Float
    }

    struct Graph {
        var sampleRate: Double
        var spectrum: [Float]          // dBFS per bin
        var points: [SIMD2<Float>]
        var scopeGain: Float
        var fftSize: Int { spectrum.count * 2 }
    }

    struct Packet {
        var sender: [UInt8]   // 16 bytes
        var name: String
        var sequence: UInt32
        var numbers: Numbers?
        var graph: Graph?
    }

    static func encode(sender: [UInt8], name: String, seq: UInt32, _ n: Numbers) -> [UInt8] {
        var w = Writer()
        header(&w, sender, name, seq, numbersType)
        w.f64(n.sampleRate)
        w.str(n.format)
        channel(&w, n.left)
        channel(&w, n.right)
        let l = n.loudness
        for v in [l.momentary, l.shortTerm, l.integrated, l.range, l.maxMomentary, l.maxShortTerm] { w.f32(Float(v)) }
        let s = n.stereo
        for v in [s.correlation, s.leftRMS, s.rightRMS, s.midRMS, s.sideRMS] { w.f32(v) }
        w.f32(n.slotPeakDb)
        return w.bytes
    }

    static func encode(sender: [UInt8], name: String, seq: UInt32, sampleRate: Double, spectrum: [Float],
                       points: [SIMD2<Float>], scopeGain: Float) -> [UInt8] {
        var w = Writer()
        header(&w, sender, name, seq, graphType)
        w.f64(sampleRate)
        let factor = max(1, (spectrum.count + maxBins - 1) / maxBins)
        let bins = spectrum.count / factor
        w.u16(UInt16(bins))
        for i in 0..<bins {
            var m = -Float.infinity
            for k in 0..<factor { m = max(m, spectrum[i * factor + k]) }
            w.u8(dbToByte(m))
        }
        w.f32(scopeGain)
        let step = max(1, (points.count + maxPoints - 1) / maxPoints)
        let count = points.count / step
        w.u16(UInt16(count))
        for i in 0..<count {
            let p = points[i * step]
            w.i8(Int8(max(-127, min(127, (p.x * 127).rounded()))))
            w.i8(Int8(max(-127, min(127, (p.y * 127).rounded()))))
        }
        return w.bytes
    }

    /// nil for anything that is not ours (or is from a newer version).
    static func decode(_ data: [UInt8]) -> Packet? {
        var r = Reader(data: data)
        guard let magic = r.bytes(3), magic == [0x48, 0x52, 0x48], r.u8() == version,
              let type = r.u8(), let sender = r.bytes(16), let seq = r.u32(), let name = r.str() else { return nil }
        if type == numbersType {
            guard let rate = r.f64(), let format = r.str(), let left = readChannel(&r), let right = readChannel(&r) else { return nil }
            var f = [Float]()
            for _ in 0..<12 { guard let v = r.f32() else { return nil }; f.append(v) }
            let loud = LoudnessMeter.Values(momentary: Double(f[0]), shortTerm: Double(f[1]), integrated: Double(f[2]),
                                            range: Double(f[3]), maxMomentary: Double(f[4]), maxShortTerm: Double(f[5]))
            let stereo = StereoAnalyzer.Values(correlation: f[6], leftRMS: f[7], rightRMS: f[8], midRMS: f[9], sideRMS: f[10])
            return Packet(sender: sender, name: name, sequence: seq,
                          numbers: Numbers(sampleRate: rate, format: format, left: left, right: right,
                                           loudness: loud, stereo: stereo, slotPeakDb: f[11]), graph: nil)
        }
        if type == graphType {
            guard let rate = r.f64(), let bins = r.u16(), let raw = r.bytes(Int(bins)), let gain = r.f32(), let count = r.u16() else { return nil }
            var points = [SIMD2<Float>]()
            points.reserveCapacity(Int(count))
            for _ in 0..<count {
                guard let x = r.i8(), let y = r.i8() else { return nil }
                points.append(SIMD2(Float(x) / 127, Float(y) / 127))
            }
            return Packet(sender: sender, name: name, sequence: seq, numbers: nil,
                          graph: Graph(sampleRate: rate, spectrum: raw.map(byteToDb), points: points, scopeGain: gain))
        }
        return nil
    }

    static func dbToByte(_ db: Float) -> UInt8 {
        db.isFinite ? UInt8(max(0, min(255, ((db + 127.5) * 2).rounded()))) : 0
    }

    static func byteToDb(_ b: UInt8) -> Float { b == 0 ? -200 : Float(b) / 2 - 127.5 }

    private static func header(_ w: inout Writer, _ sender: [UInt8], _ name: String, _ seq: UInt32, _ type: UInt8) {
        w.raw([0x48, 0x52, 0x48])
        w.u8(version)
        w.u8(type)
        w.raw(sender)
        w.u32(seq)
        w.str(name)
    }

    private static func channel(_ w: inout Writer, _ c: LevelMeter.Channel) {
        w.f32(c.peak); w.f32(c.rms); w.f32(c.truePeak); w.f32(c.maxPeak); w.f32(c.maxTruePeak); w.i32(Int32(clamping: c.clips))
    }

    private static func readChannel(_ r: inout Reader) -> LevelMeter.Channel? {
        guard let a = r.f32(), let b = r.f32(), let c = r.f32(), let d = r.f32(), let e = r.f32(), let n = r.i32() else { return nil }
        return LevelMeter.Channel(peak: a, rms: b, truePeak: c, maxPeak: d, maxTruePeak: e, clips: Int(n))
    }

    private struct Writer {
        var bytes: [UInt8] = []
        mutating func raw(_ b: [UInt8]) { bytes += b }
        mutating func u8(_ v: UInt8) { bytes.append(v) }
        mutating func i8(_ v: Int8) { bytes.append(UInt8(bitPattern: v)) }
        mutating func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { bytes += $0 } }
        mutating func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { bytes += $0 } }
        mutating func i32(_ v: Int32) { withUnsafeBytes(of: v.littleEndian) { bytes += $0 } }
        mutating func f32(_ v: Float) { u32(v.bitPattern) }
        mutating func f64(_ v: Double) { withUnsafeBytes(of: v.bitPattern.littleEndian) { bytes += $0 } }
        mutating func str(_ s: String) {
            let b = Array(Array(s.utf8).prefix(255))
            u8(UInt8(b.count))
            raw(b)
        }
    }

    private struct Reader {
        let data: [UInt8]
        var p = 0
        mutating func bytes(_ n: Int) -> [UInt8]? {
            guard n >= 0, p + n <= data.count else { return nil }
            defer { p += n }
            return Array(data[p..<p + n])
        }
        mutating func u8() -> UInt8? { bytes(1)?[0] }
        mutating func i8() -> Int8? { u8().map { Int8(bitPattern: $0) } }
        mutating func u16() -> UInt16? { bytes(2).map { UInt16($0[0]) | UInt16($0[1]) << 8 } }
        mutating func u32() -> UInt32? {
            bytes(4).map { UInt32($0[0]) | UInt32($0[1]) << 8 | UInt32($0[2]) << 16 | UInt32($0[3]) << 24 }
        }
        mutating func i32() -> Int32? { u32().map { Int32(bitPattern: $0) } }
        mutating func f32() -> Float? { u32().map { Float(bitPattern: $0) } }
        mutating func f64() -> Double? {
            guard let b = bytes(8) else { return nil }
            var v: UInt64 = 0
            for (i, x) in b.enumerated() { v |= UInt64(x) << (8 * UInt64(i)) }
            return Double(bitPattern: v)
        }
        mutating func str() -> String? {
            guard let n = u8(), let b = bytes(Int(n)) else { return nil }
            return String(decoding: b, as: UTF8.self)
        }
    }
}

/// Sends and receives `ShareProtocol` packets on the LAN multicast group.
final class LanShare: @unchecked Sendable {
    let id: [UInt8] = (0..<16).map { _ in UInt8.random(in: 0...255) }
    let name: String
    private var recvFD: Int32 = -1
    private var sendFD: Int32 = -1
    private var seq: UInt32 = 0
    private var group = sockaddr_in()
    /// Directed broadcast of each LAN interface. Some Wi-Fi access points drop multicast
    /// between wired and wireless, so packets go out both ways.
    private var broadcasts: [sockaddr_in] = []
    /// Last sequence per sender, to drop the second copy (touched only on the receive thread).
    private var lastSeq: [[UInt8]: UInt32] = [:]
    private let lock = NSLock()
    private var closed = false
    var sending = true
    /// Called on the receive thread for packets from other PCs.
    var onPacket: ((ShareProtocol.Packet) -> Void)?
    private(set) var error: String?

    init(name: String) { self.name = name }

    func start() {
        group.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        group.sin_family = sa_family_t(AF_INET)
        group.sin_port = ShareProtocol.port.bigEndian
        inet_pton(AF_INET, ShareProtocol.group, &group.sin_addr)

        sendFD = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        var on: Int32 = 1
        setsockopt(sendFD, SOL_SOCKET, SO_BROADCAST, &on, socklen_t(MemoryLayout<Int32>.size))
        broadcasts = Self.localInterfaces().map { iface in
            var b = sockaddr_in()
            b.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            b.sin_family = sa_family_t(AF_INET)
            b.sin_port = ShareProtocol.port.bigEndian
            b.sin_addr.s_addr = iface.address.s_addr | ~iface.mask.s_addr
            return b
        }
        var ttl: UInt8 = 1
        setsockopt(sendFD, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, socklen_t(MemoryLayout<UInt8>.size))
        _ = fcntl(sendFD, F_SETFL, fcntl(sendFD, F_GETFL) | O_NONBLOCK)

        recvFD = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        var yes: Int32 = 1
        setsockopt(recvFD, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(recvFD, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 0, tv_usec: 500_000)
        setsockopt(recvFD, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var any = sockaddr_in()
        any.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        any.sin_family = sa_family_t(AF_INET)
        any.sin_port = ShareProtocol.port.bigEndian
        any.sin_addr.s_addr = INADDR_ANY
        let bound = withUnsafePointer(to: &any) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(recvFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0 else { error = "LAN の受信を始められませんでした（\(errno)）"; return }
        // Join on every IPv4 interface that is up (Wi-Fi and wired).
        var joined = false
        for iface in Self.localInterfaces() {
            var mreq = ip_mreq(imr_multiaddr: group.sin_addr, imr_interface: iface.address)
            if setsockopt(recvFD, IPPROTO_IP, IP_ADD_MEMBERSHIP, &mreq, socklen_t(MemoryLayout<ip_mreq>.size)) == 0 { joined = true }
        }
        if !joined {
            var mreq = ip_mreq(imr_multiaddr: group.sin_addr, imr_interface: in_addr(s_addr: INADDR_ANY))
            setsockopt(recvFD, IPPROTO_IP, IP_ADD_MEMBERSHIP, &mreq, socklen_t(MemoryLayout<ip_mreq>.size))
        }
        let thread = Thread { [weak self] in self?.loop() }
        thread.name = "LAN 共有"
        thread.start()
    }

    func stop() {
        lock.withLock { closed = true }
        if recvFD >= 0 { Darwin.close(recvFD) }
        if sendFD >= 0 { Darwin.close(sendFD) }
        recvFD = -1; sendFD = -1
    }

    func send(_ n: ShareProtocol.Numbers) {
        guard sending else { return }
        seq &+= 1
        send(ShareProtocol.encode(sender: id, name: name, seq: seq, n))
    }

    func send(sampleRate: Double, spectrum: [Float], points: [SIMD2<Float>], scopeGain: Float) {
        guard sending else { return }
        seq &+= 1
        send(ShareProtocol.encode(sender: id, name: name, seq: seq, sampleRate: sampleRate, spectrum: spectrum,
                                  points: points, scopeGain: scopeGain))
    }

    private func send(_ data: [UInt8]) {
        guard sendFD >= 0 else { return }
        for var to in [group] + broadcasts {
            data.withUnsafeBytes { b in
                withUnsafePointer(to: &to) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        _ = sendto(sendFD, b.baseAddress, b.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }
    }

    /// Passes each packet once (it may come by multicast and by broadcast); a big step back means the sender restarted.
    private func isNew(_ p: ShareProtocol.Packet) -> Bool {
        if let last = lastSeq[p.sender], p.sequence <= last, last - p.sequence < 1000 { return false }
        lastSeq[p.sender] = p.sequence
        return true
    }

    private func loop() {
        var buffer = [UInt8](repeating: 0, count: 65536)
        while !lock.withLock({ closed }) {
            let n = buffer.withUnsafeMutableBytes { recv(recvFD, $0.baseAddress, $0.count, 0) }
            guard n > 0 else {
                if n < 0, errno != EAGAIN, errno != EWOULDBLOCK, errno != EINTR { return }
                continue
            }
            if let p = ShareProtocol.decode(Array(buffer[0..<n])), p.sender != id, isNew(p) { onPacket?(p) }
        }
    }

    /// IPv4 LAN interfaces that are up (Wi-Fi, wired; also virtual ones such as Parallels).
    private static func localInterfaces() -> [(address: in_addr, mask: in_addr)] {
        var list: [(address: in_addr, mask: in_addr)] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0 else { return [] }
        defer { freeifaddrs(ifaddr) }
        var p = ifaddr
        while let i = p {
            let flags = Int32(i.pointee.ifa_flags)
            if let a = i.pointee.ifa_addr, a.pointee.sa_family == sa_family_t(AF_INET),
               flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0, flags & IFF_MULTICAST != 0 {
                let address = a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                let mask = i.pointee.ifa_netmask?.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                    ?? in_addr(s_addr: 0xFFFF_FFFF)
                list.append((address, mask))
            }
            p = i.pointee.ifa_next
        }
        return list
    }
}
