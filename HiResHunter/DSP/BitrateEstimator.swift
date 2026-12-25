import Foundation

/// The guessed compression of the source, from the last 30 seconds of sound.
struct BitrateGuess: Equatable {
    var title: String
    var detail: String
    var cutoffHz: Double?
    /// 0 = still measuring or can't tell, 1 = low, 2 = medium, 3 = high.
    var confidence: Int
    /// Seconds with sound used for the guess (at most 30).
    var seconds: Int
    /// true: lossy, false: lossless, nil: unknown.
    var lossy: Bool?

    static let waiting = BitrateGuess(title: "測定中…", detail: "音が鳴ると、直近 30 秒から推定します。",
                                      cutoffHz: nil, confidence: 0, seconds: 0, lossy: nil)

    var confidenceText: String {
        switch confidence {
        case 3: "確からしさ 高"
        case 2: "確からしさ 中"
        case 1: "確からしさ 低"
        default: ""
        }
    }
}

/// Guesses the source bit rate from the last 30 seconds of what is playing.
///
/// MP3, AAC and the like drop everything above a frequency that is lower the lower the bit rate
/// (LAME: about 16 kHz at 128 kbps, 19 kHz at 192 kbps, 20 kHz at 320 kbps). This keeps 30 one-second
/// average spectra and looks for that wall: where it is, how high it is, and how little it moves.
/// It is a guess from the sound itself: 320 kbps vs lossless, and songs with little treble, can be wrong.
/// Same logic as the Windows version (BitrateEstimator.cs).
final class BitrateEstimator {
    static let windowSeconds = 30
    private static let bandHz = 100.0
    private static let minSeconds = 5

    private struct Slot {
        var sum: [Double] = []
        var count = 0
    }

    private var slots: [Slot] = []
    private var current = Slot()
    private var slotStarted: Double?
    private var sampleRate = 0.0

    /// Adds one spectrum column: dBFS from 0 Hz to Nyquist (FFT bins, or a decimated copy).
    func add(_ spectrumDB: [Float], sampleRate: Double, time: Double) {
        guard spectrumDB.count >= 32, sampleRate > 0 else { return }
        if sampleRate != self.sampleRate { reset(); self.sampleRate = sampleRate }

        let bandHz = Self.bandHz
        let binHz = sampleRate / 2 / Double(spectrumDB.count)
        let bands = Int(sampleRate / 2 / bandHz)
        if current.sum.count != bands { current = Slot(sum: [Double](repeating: 0, count: bands)) }

        // Mean dB per band. Columns without mids (silence, gaps between songs) don't count.
        var col = [Double](repeating: -200, count: bands)
        for b in 0..<bands {
            let lo = Int(Double(b) * bandHz / binHz)
            let hi = min(spectrumDB.count, max(lo + 1, Int(Double(b + 1) * bandHz / binHz)))
            guard lo < hi else { col[b] = b > 0 ? col[b - 1] : -200; continue }
            var s = 0.0
            for i in lo..<hi { s += Double(max(-200, spectrumDB[i])) }
            col[b] = s / Double(hi - lo)
        }
        let m0 = Int(1000 / bandHz), m1 = Int(4000 / bandHz)
        let mid = col[m0..<m1].reduce(0, +) / Double(m1 - m0)

        if slotStarted == nil { slotStarted = time }
        if mid > -90 {
            for b in 0..<bands { current.sum[b] += col[b] }
            current.count += 1
        }
        if let started = slotStarted, time - started >= 1 {
            if current.count > 0 {
                slots.append(current)
                if slots.count > Self.windowSeconds { slots.removeFirst(slots.count - Self.windowSeconds) }
            }
            current = Slot(sum: [Double](repeating: 0, count: bands))
            slotStarted = time
        }
    }

    func reset() {
        slots = []
        current = Slot()
        slotStarted = nil
    }

    func estimate() -> BitrateGuess {
        let seconds = slots.count
        if seconds < Self.minSeconds {
            var g = BitrateGuess.waiting
            if seconds > 0 {
                g.detail = "音のあった \(seconds) 秒ぶん。\(Self.minSeconds) 秒たまると推定します。"
                g.seconds = seconds
            }
            return g
        }
        let bands = slots[0].sum.count
        var avg = [Double](repeating: 0, count: bands)
        var total = 0
        for s in slots where s.sum.count == bands {
            for b in 0..<bands { avg[b] += s.sum[b] }
            total += s.count
        }
        for b in 0..<bands { avg[b] /= Double(total) }

        let (cutoff, drop) = Self.detectCutoff(avg, bandHz: Self.bandHz)
        guard let cutoff else { var g = BitrateGuess.waiting; g.seconds = seconds; return g }

        // How much the wall moves from second to second. A lossy encoder's wall hardly moves.
        var perSlot: [Double] = []
        for s in slots where s.sum.count == bands && s.count > 0 {
            let one = s.sum.map { $0 / Double(s.count) }
            let (c, d) = Self.detectCutoff(one, bandHz: Self.bandHz)
            if let c, d > 0 { perSlot.append(c) }
        }
        let spread: Double
        if perSlot.count >= 3 {
            let sorted = perSlot.sorted()
            spread = sorted[Int(Double(sorted.count) * 0.8)] - sorted[Int(Double(sorted.count) * 0.2)]
        } else {
            spread = .infinity
        }
        return Self.classify(cutoff: cutoff, drop: drop, sampleRate: sampleRate, seconds: seconds,
                             spread: spread, steadyShare: Double(perSlot.count) / Double(seconds))
    }

    static func classify(cutoff: Double, drop: Double, sampleRate: Double, seconds: Int, spread: Double, steadyShare: Double) -> BitrateGuess {
        let nyquist = sampleRate / 2
        let kHz = String(format: "%.1f kHz", cutoff / 1000)
        let wall = drop >= 20
        var conf = !wall ? 2 : (drop >= 35 && spread < 400 && steadyShare > 0.6) ? 3 : drop >= 25 ? 2 : 1
        if seconds < 15 { conf = min(conf, wall ? 2 : 1) }

        if wall && cutoff < 21_200 {
            // Above 16 kHz encoders differ at the same bit rate (Apple AAC 128 kbps keeps up to about 17.6 kHz),
            // so even when it is surely lossy, the number gets at most "medium".
            if cutoff >= 16_400 { conf = min(conf, 2) }
            let rate: String
            switch cutoff {
            case ..<11_500: rate = "96 kbps 以下"
            case ..<14_500: rate = "96〜128 kbps"
            case ..<16_400: rate = "128 kbps 前後"
            case ..<18_200: rate = "128〜192 kbps"
            case ..<19_400: rate = "192〜256 kbps"
            case ..<20_300: rate = "256〜320 kbps"
            default: rate = "320 kbps 前後"
            }
            return BitrateGuess(title: "MP3 / AAC \(rate) 相当",
                                detail: "\(kHz) より上が壁のように切れています（\(Int(drop.rounded())) dB）。非可逆圧縮の典型的な形です。",
                                cutoffHz: cutoff, confidence: conf, seconds: seconds, lossy: true)
        }
        if wall && cutoff < nyquist - 600 {
            // A 44.1 / 48 kHz source played at a higher rate leaves a wall just below its own Nyquist.
            let source = [44_100.0, 48_000, 88_200, 96_000]
                .filter { $0 < sampleRate * 0.95 }
                .first { cutoff <= $0 / 2 * 1.02 && cutoff >= $0 / 2 * 0.9 }
            let from = source.map { String(format: "%g kHz の音源", $0 / 1000) } ?? "\(kHz) までの音源"
            return BitrateGuess(title: "ロスレスらしい（\(from)）",
                                detail: "\(kHz) まで音があり、そこで切れています。\(from)を \(String(format: "%g", sampleRate / 1000)) kHz で鳴らしている形です。",
                                cutoffHz: cutoff, confidence: min(conf, 2), seconds: seconds, lossy: false)
        }
        if cutoff >= 21_000 {
            let hiRes = cutoff > 24_500
            return BitrateGuess(title: hiRes ? "ハイレゾ（ロスレス）らしい" : "ロスレスらしい（320 kbps の可能性も）",
                                detail: hiRes ? "\(kHz) まで音があります。ハイレゾの音源らしい形です。"
                                    : "\(kHz) まで音があり、はっきりした切れ目がありません。高いビットレートの圧縮とは見分けにくいことがあります。",
                                cutoffHz: cutoff, confidence: hiRes ? min(conf, 2) : 1, seconds: seconds, lossy: false)
        }
        return BitrateGuess(title: "判定しにくい曲", detail: "\(kHz) あたりで自然に小さくなっています。高域の少ない曲で、切れ目が見えません。",
                            cutoffHz: cutoff, confidence: 0, seconds: seconds, lossy: nil)
    }

    /// Where the treble stops (same idea as the file verdict): a wall (20 dB or more within about 1 kHz, low
    /// all the way up) gives its frequency and height; otherwise where the signal sinks into the floor, and 0.
    static func detectCutoff(_ bandsDB: [Double], bandHz: Double) -> (Double?, Double) {
        let n = bandsDB.count
        guard n >= 40 else { return (nil, 0) }
        var sums = [Double](repeating: 0, count: n + 1)
        for i in 0..<n { sums[i + 1] = sums[i] + bandsDB[i] }
        func bin(_ hz: Double) -> Int { min(n, max(0, Int(hz / bandHz))) }
        func mean(_ from: Double, _ to: Double) -> Double {
            let lo = min(bin(from), n - 1), hi = max(lo + 1, bin(to))
            return (sums[hi] - sums[lo]) / Double(hi - lo)
        }

        let nyquist = Double(n) * bandHz
        let reference = mean(1000, 4000)
        guard reference >= -110 else { return (nil, 0) }

        var wall: (hz: Double, drop: Double)?
        var loudestAbove = -Double.infinity
        var f = ((nyquist - 1100) / 100).rounded(.down) * 100
        while f >= 8000 {
            let below = mean(f - 1000, f - 200), above = mean(f + 200, f + 1000)
            loudestAbove = max(loudestAbove, above)
            let drop = below - above
            if drop >= 20, below - loudestAbove >= 15, drop > (wall?.drop ?? 0) { wall = (f, drop) }
            f -= 100
        }
        if let wall { return (wall.hz, wall.drop) }

        let levels = stride(from: 1000.0, to: nyquist - 250, by: 250).map { (hz: $0, level: mean($0, $0 + 250)) }
        let floor = levels.map(\.level).sorted()[levels.count / 20]
        let dense = reference > -100
        let top = levels.last { $0.level > floor + 3 || (dense && $0.level > reference - 40) }
        return (min(nyquist, (top?.hz ?? nyquist) + 250), 0)
    }
}

/// Crest factor, PLR and L/R balance over the last 3 seconds, from the ~100 ms readouts
/// (this Mac's own, or another PC's over the LAN). Same as DynamicsTracker.cs.
struct DynamicsTracker {
    private static let size = 30
    private var peak = [Float](repeating: 0, count: size)
    private var truePeak = [Float](repeating: 0, count: size)
    private var powL = [Float](repeating: 0, count: size)
    private var powR = [Float](repeating: 0, count: size)
    private var count = 0, next = 0

    mutating func push(left: LevelMeter.Channel, right: LevelMeter.Channel) {
        peak[next] = max(left.peak, right.peak)
        truePeak[next] = max(left.truePeak, right.truePeak)
        powL[next] = left.rms * left.rms
        powR[next] = right.rms * right.rms
        next = (next + 1) % Self.size
        count = min(Self.size, count + 1)
    }

    mutating func reset() { count = 0; next = 0 }

    private var window: (peak: Double, truePeak: Double, powL: Double, powR: Double) {
        var p = 0.0, tp = 0.0, l = 0.0, r = 0.0
        for i in 0..<count {
            p = max(p, Double(peak[i])); tp = max(tp, Double(truePeak[i]))
            l += Double(powL[i]); r += Double(powR[i])
        }
        let n = Double(max(1, count))
        return (p, tp, l / n, r / n)
    }

    private static func db(_ v: Double) -> Double { v > 1e-10 ? 20 * log10(v) : -.infinity }
    private static func powDB(_ p: Double) -> Double { p > 1e-20 ? 10 * log10(p) : -.infinity }

    /// Peak minus RMS over the last 3 s (dB); NaN in silence.
    var crest: Double {
        let w = window
        let rms = Self.powDB((w.powL + w.powR) / 2)
        return rms.isFinite && rms > -70 ? Self.db(w.peak) - rms : .nan
    }

    /// True peak over the last 3 s minus short-term loudness (LU); NaN in silence.
    func plr(shortTerm: Double) -> Double {
        let tp = Self.db(window.truePeak)
        return tp.isFinite && shortTerm.isFinite && shortTerm > -70 ? tp - shortTerm : .nan
    }

    /// Left minus right RMS over the last 3 s (dB, positive: left louder); NaN in silence.
    var balance: Double {
        let w = window
        let l = Self.powDB(w.powL), r = Self.powDB(w.powR)
        return l.isFinite && r.isFinite && max(l, r) > -70 ? l - r : .nan
    }
}
