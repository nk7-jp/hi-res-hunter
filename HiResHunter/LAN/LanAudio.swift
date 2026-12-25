import AVFoundation
import CoreAudio
import Darwin
import Foundation
import Observation

/// A VBAN stream seen on the LAN.
struct VbanStream: Hashable, Identifiable {
    var name: String
    var source: String
    var sampleRate: Int
    var channels: Int
    var id: String { "\(name)@\(source)" }
    var label: String {
        let ch = channels == 1 ? "モノラル" : channels == 2 ? "ステレオ" : "\(channels) ch"
        return "\(name)（\(source)・\(String(format: "%g", Double(sampleRate) / 1000)) kHz・\(ch)）"
    }
}

/// Sends the Mac's playback to another PC as VBAN, and plays a VBAN stream from the LAN.
/// Works with the Windows version of Hi-Res Hunter and with VoiceMeeter.
@Observable final class LanAudio {
    enum Latency: Int, CaseIterable, Identifiable {
        case music = 100, video = 30
        var id: Int { rawValue }
        var label: String { self == .music ? "音楽（0.1 秒）" : "動画（0.03 秒）" }
    }

    private static let defaults = UserDefaults.standard
    private static func key(_ k: String) -> String { "jp.nk7.HiResHunter.lan.\(k)" }

    // MARK: Sending
    var sendTo: String = defaults.string(forKey: key("sendTo")) ?? "" {
        didSet { Self.defaults.set(sendTo, forKey: Self.key("sendTo")) }
    }
    var sendName: String = defaults.string(forKey: key("sendName")) ?? "Mac" {
        didSet { Self.defaults.set(sendName, forKey: Self.key("sendName")) }
    }
    private(set) var isSending = false
    private(set) var sendStatus = ""

    // MARK: Receiving
    private(set) var isReceiving = false
    private(set) var streams: [VbanStream] = []
    var selected: String = defaults.string(forKey: key("selected")) ?? "" {
        didSet {
            Self.defaults.set(selected, forKey: Self.key("selected"))
            if isReceiving { restartPlayer() }
        }
    }
    var latency: Latency = Latency(rawValue: defaults.integer(forKey: key("latency"))) ?? .music {
        didSet {
            Self.defaults.set(latency.rawValue, forKey: Self.key("latency"))
            if isReceiving { restartPlayer() }
        }
    }
    var volume: Float = 1 { didSet { player?.volume = volume } }
    private(set) var receiveStatus = ""
    private(set) var receivePeak: Float = 0

    @ObservationIgnored private let tap = SystemAudioTap()
    @ObservationIgnored private var sender: VbanSender?
    @ObservationIgnored private var receiver: VbanReceiver?
    @ObservationIgnored private var player: LanPlayer?
    @ObservationIgnored private var statusTimer: Timer?

    init() {
        // Both the tap and the player follow the default output, so start them again when it changes.
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main) { [weak self] _, _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                guard let self else { return }
                self.restartSending()
                if self.isReceiving { self.restartPlayer() }
            }
        }
    }

    // MARK: - Sending

    func startSending() {
        guard !isSending else { return }
        let host = sendTo.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else { sendStatus = "送り先の IP を入れてください。"; return }
        do {
            var sender: VbanSender?
            try tap.start(excludeSelf: true) { l, r in sender?.write(left: l, right: r) }
            let rate = Int(tap.sampleRate)
            guard let s = VbanSender(host: host, name: sendName.isEmpty ? "Mac" : sendName, sampleRate: rate) else {
                tap.stop()
                sendStatus = "送り先が見つからないか、\(rate) Hz は VBAN で送れません。"
                return
            }
            sender = s
            self.sender = s
            isSending = true
            sendStatus = "\(s.target) へ送信中（\(String(format: "%g", Double(rate) / 1000)) kHz・24 bit）"
        } catch {
            sendStatus = "再生中の音を取れませんでした: \(error.localizedDescription)"
        }
    }

    func stopSending() {
        tap.stop()
        sender = nil
        isSending = false
        sendStatus = ""
    }

    /// Restarts sending, e.g. after the output device or the target changed.
    func restartSending() {
        guard isSending else { return }
        stopSending()
        startSending()
    }

    // MARK: - Receiving

    func startReceiving() {
        guard !isReceiving else { return }
        guard let rx = VbanReceiver() else {
            receiveStatus = "UDP \(Vban.port) 番を開けませんでした。ほかのアプリが使っていないか確かめてください。"
            return
        }
        rx.onPacket = { [weak self] data, header, source in self?.player?.feed(data, header, source) }
        receiver = rx
        isReceiving = true
        restartPlayer()
        // This app only becomes a Core Audio process once it plays. Restart sending so the
        // tap can leave our own playback out and not send the received audio back.
        if isSending {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.restartSending() }
        }
        statusTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func stopReceiving() {
        statusTimer?.invalidate()
        statusTimer = nil
        player?.stop()
        player = nil
        receiver?.close()
        receiver = nil
        isReceiving = false
        streams = []
        receivePeak = 0
        receiveStatus = ""
    }

    private func restartPlayer() {
        player?.stop()
        player = LanPlayer(stream: selected, latencyMs: latency.rawValue, volume: volume)
        if let error = player?.error { receiveStatus = error }
    }

    private func refresh() {
        guard let receiver else { return }
        let seen = receiver.streams
        if seen != streams { streams = seen }
        // Pick the first stream when none was chosen (or the chosen one is gone for good).
        if selected.isEmpty, let first = seen.first { selected = first.id }
        guard let player else { return }
        receivePeak = player.peak
        if let error = player.error {
            receiveStatus = error
        } else if !seen.contains(where: { $0.id == selected }) {
            receiveStatus = seen.isEmpty ? "LAN から届いていません。送る側の宛先がこの Mac の IP になっているか確かめてください。"
                                         : "選んだ流れが届いていません。"
        } else if let rate = player.sourceRate, rate != Int(player.outputRate) {
            receiveStatus = "\(String(format: "%g", Double(rate) / 1000)) kHz を \(String(format: "%g", player.outputRate / 1000)) kHz に変換して再生中（送る側と Mac の出力の周波数をそろえると変換しません）"
        } else {
            receiveStatus = "再生中"
        }
    }
}

// MARK: - Sockets

/// Sends stereo floats as VBAN over UDP.
final class VbanSender: @unchecked Sendable {
    private let fd: Int32
    private var address = sockaddr_in()
    private let packetizer: VbanPacketizer
    let target: String

    init?(host: String, name: String, sampleRate: Int) {
        guard let packetizer = VbanPacketizer(streamName: name, sampleRate: sampleRate),
              let ip = Self.resolve(host) else { return nil }
        self.packetizer = packetizer
        target = ip
        fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = Vban.port.bigEndian
        inet_pton(AF_INET, ip, &address.sin_addr)
    }

    deinit { Darwin.close(fd) }

    /// Called on the tap's I/O queue. Drops packets rather than blocking when the network is busy.
    func write(left: UnsafeBufferPointer<Float>, right: UnsafeBufferPointer<Float>) {
        packetizer.write(left: left, right: right) { packet in
            packet.withUnsafeBytes { bytes in
                withUnsafePointer(to: &address) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        _ = sendto(fd, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }
    }

    private static func resolve(_ host: String) -> String? {
        var addr = in_addr()
        if inet_pton(AF_INET, host, &addr) == 1 { return host }
        var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_DGRAM, ai_protocol: 0,
                             ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &result) == 0, let info = result else { return nil }
        defer { freeaddrinfo(result) }
        var sin = info.pointee.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        inet_ntop(AF_INET, &sin.sin_addr, &buf, socklen_t(INET_ADDRSTRLEN))
        return String(cString: buf)
    }
}

/// Listens for VBAN audio on UDP 6980 and remembers which streams are arriving.
final class VbanReceiver: @unchecked Sendable {
    private let fd: Int32
    private let lock = NSLock()
    private var seen: [String: (stream: VbanStream, time: Date)] = [:]
    private var closed = false
    /// Called on the receive thread.
    var onPacket: ((UnsafeRawBufferPointer, Vban.Header, String) -> Void)?

    init?() {
        fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))
        var size: Int32 = 1 << 20
        setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &size, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 0, tv_usec: 500_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = Vban.port.bigEndian
        address.sin_addr.s_addr = INADDR_ANY
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0 else { Darwin.close(fd); return nil }
        let thread = Thread { [weak self] in self?.loop() }
        thread.name = "VBAN 受信"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    var streams: [VbanStream] {
        lock.withLock {
            seen.values.filter { $0.time.timeIntervalSinceNow > -5 }.map(\.stream).sorted { $0.id < $1.id }
        }
    }

    func close() {
        lock.withLock { closed = true }
        Darwin.close(fd)
    }

    private func loop() {
        var buffer = [UInt8](repeating: 0, count: 2048)
        var from = sockaddr_in()
        var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        while !lock.withLock({ closed }) {
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = buffer.withUnsafeMutableBytes { b in
                withUnsafeMutablePointer(to: &from) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, b.baseAddress, b.count, 0, $0, &len) }
                }
            }
            guard n > 0 else {
                if n < 0, errno != EAGAIN, errno != EWOULDBLOCK, errno != EINTR { return }
                continue
            }
            inet_ntop(AF_INET, &from.sin_addr, &ipBuf, socklen_t(INET_ADDRSTRLEN))
            let source = String(cString: ipBuf)
            buffer.withUnsafeBytes { all in
                let packet = UnsafeRawBufferPointer(rebasing: all[0..<n])
                guard let h = Vban.parse(packet) else { return }
                let stream = VbanStream(name: h.streamName, source: source, sampleRate: h.sampleRate, channels: h.channels)
                lock.withLock { seen[stream.id] = (stream, Date()) }
                onPacket?(packet, h, source)
            }
        }
    }
}

// MARK: - Playback

/// Plays one VBAN stream on the default output through AVAudioEngine.
final class LanPlayer: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let buffer: DriftBuffer
    private let streamID: String
    private var l = [Float](repeating: 0, count: 256), r = [Float](repeating: 0, count: 256)
    private var nextCounter: UInt32 = 0
    private var lastPacket = Date.distantPast
    private let lock = NSLock()
    private var _peak: Float = 0
    private(set) var sourceRate: Int?
    let outputRate: Double
    private(set) var error: String?

    var volume: Float {
        get { engine.mainMixerNode.outputVolume }
        set { engine.mainMixerNode.outputVolume = newValue }
    }

    /// Peak since the last read (linear), for the meter.
    var peak: Float { lock.withLock { let p = _peak; _peak = 0; return p } }

    init(stream: String, latencyMs: Int, volume: Float) {
        streamID = stream
        outputRate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        buffer = DriftBuffer(targetFrames: Int(outputRate) * latencyMs / 1000)
        let format = AVAudioFormat(standardFormatWithSampleRate: outputRate, channels: 2)!
        let source = AVAudioSourceNode(format: format) { [buffer] _, _, frames, list -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(list)
            guard abl.count >= 2, let left = abl[0].mData?.assumingMemoryBound(to: Float.self),
                  let right = abl[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            buffer.read(left: left, right: right, frames: Int(frames))
            return noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = volume
        do { try engine.start() } catch { self.error = "再生を始められませんでした: \(error.localizedDescription)" }
    }

    func stop() { engine.stop() }

    /// Called on the receive thread for every packet.
    func feed(_ packet: UnsafeRawBufferPointer, _ h: Vban.Header, _ source: String) {
        guard "\(h.streamName)@\(source)" == streamID else { return }
        // Fill lost packets with silence so timing stays right.
        let lost = h.counter &- nextCounter
        if lastPacket.timeIntervalSinceNow > -0.5, lost > 0, lost < 8 {
            let zeros = [Float](repeating: 0, count: h.samples)
            for _ in 0..<lost { buffer.write(zeros, zeros, count: h.samples) }
        }
        nextCounter = h.counter &+ 1
        lastPacket = Date()
        sourceRate = h.sampleRate
        buffer.rateRatio = Double(h.sampleRate) / outputRate
        Vban.decode(packet, h, left: &l, right: &r)
        var p: Float = 0
        for i in 0..<h.samples { p = max(p, abs(l[i]), abs(r[i])) }
        lock.withLock { _peak = max(_peak, p) }
        buffer.write(l, r, count: h.samples)
    }
}
