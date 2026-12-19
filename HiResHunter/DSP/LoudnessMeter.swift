import Foundation

/// Direct form I biquad in Double precision.
struct Biquad {
    var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
    private var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0

    init(b0: Double, b1: Double, b2: Double, a1: Double, a2: Double) {
        self.b0 = b0; self.b1 = b1; self.b2 = b2; self.a1 = a1; self.a2 = a2
    }

    mutating func process(_ x: Double) -> Double {
        let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
        x2 = x1; x1 = x
        y2 = y1; y1 = y
        return y
    }
}

/// ITU-R BS.1770-4 / EBU R128 loudness: momentary (400 ms), short-term (3 s),
/// integrated (gated) and loudness range (EBU Tech 3342). Stereo, L/R weights 1.0.
final class LoudnessMeter {
    struct Values {
        var momentary: Double = -.infinity
        var shortTerm: Double = -.infinity
        var integrated: Double = -.infinity
        var range: Double = 0
        var maxMomentary: Double = -.infinity
        var maxShortTerm: Double = -.infinity
    }

    private(set) var values = Values()

    private let sampleRate: Double
    private var shelfL: Biquad, shelfR: Biquad, hpL: Biquad, hpR: Biquad
    private let blockLength: Int // 100 ms
    private var blockSum = 0.0
    private var blockCount = 0
    private var recentBlocks: [Double] = [] // mean-square per 100 ms block, newest last (max 30)
    private var momentaryPowers: [Double] = [] // gating blocks for integrated loudness
    private var shortTermPowers: [Double] = [] // for loudness range

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
        blockLength = max(1, Int((sampleRate * 0.1).rounded()))
        let (shelf, hp) = Self.kWeighting(sampleRate: sampleRate)
        shelfL = shelf; shelfR = shelf; hpL = hp; hpR = hp
    }

    func reset() {
        values = Values()
        recentBlocks.removeAll()
        momentaryPowers.removeAll()
        shortTermPowers.removeAll()
        blockSum = 0
        blockCount = 0
    }

    func process(left: [Float], right: [Float]) {
        for i in 0..<min(left.count, right.count) {
            let l = hpL.process(shelfL.process(Double(left[i])))
            let r = hpR.process(shelfR.process(Double(right[i])))
            blockSum += l * l + r * r
            blockCount += 1
            if blockCount == blockLength { finishBlock() }
        }
    }

    private func finishBlock() {
        recentBlocks.append(blockSum / Double(blockLength))
        if recentBlocks.count > 30 { recentBlocks.removeFirst(recentBlocks.count - 30) }
        blockSum = 0
        blockCount = 0

        if recentBlocks.count >= 4 {
            let p = recentBlocks.suffix(4).reduce(0, +) / 4
            momentaryPowers.append(p)
            values.momentary = Self.lufs(p)
            values.maxMomentary = max(values.maxMomentary, values.momentary)
        }
        if recentBlocks.count >= 30 {
            let p = recentBlocks.reduce(0, +) / 30
            shortTermPowers.append(p)
            values.shortTerm = Self.lufs(p)
            values.maxShortTerm = max(values.maxShortTerm, values.shortTerm)
        }
        // Gated values are recomputed once per second to keep the cost low.
        if momentaryPowers.count % 10 == 0 {
            values.integrated = Self.gatedLoudness(momentaryPowers, relativeGate: -10)
            values.range = Self.loudnessRange(shortTermPowers)
        }
    }

    /// Values with integrated loudness and range computed from everything so far
    /// (they are otherwise refreshed once per second).
    func finalValues() -> Values {
        var v = values
        v.integrated = Self.gatedLoudness(momentaryPowers, relativeGate: -10)
        v.range = Self.loudnessRange(shortTermPowers)
        return v
    }

    /// Momentary and short-term loudness every 100 ms since the start (LUFS),
    /// aligned so index i is the same moment in both.
    func histories() -> (momentary: [Float], shortTerm: [Float]) {
        let m = momentaryPowers.map { Float(Self.lufs($0)) }
        // Before 3 s have passed, use the loudness of what there is so far (the mean of the
        // momentary blocks), so the line starts at the beginning like MusicScope's.
        let pad = max(0, m.count - shortTermPowers.count)
        var early: [Float] = []
        var sum = 0.0
        for i in 0..<min(pad, momentaryPowers.count) {
            sum += momentaryPowers[i]
            early.append(Float(Self.lufs(sum / Double(i + 1))))
        }
        early += [Float](repeating: -.infinity, count: pad - early.count)
        let st = early + shortTermPowers.map { Float(Self.lufs($0)) }
        return (m, st)
    }

    static func lufs(_ power: Double) -> Double {
        power > 0 ? -0.691 + 10 * log10(power) : -.infinity
    }

    private static func power(ofLUFS l: Double) -> Double { pow(10, (l + 0.691) / 10) }

    private static func gatedLoudness(_ powers: [Double], relativeGate: Double) -> Double {
        let absGate = power(ofLUFS: -70)
        let aboveAbs = powers.filter { $0 > absGate }
        guard !aboveAbs.isEmpty else { return -.infinity }
        let relGate = power(ofLUFS: lufs(aboveAbs.reduce(0, +) / Double(aboveAbs.count)) + relativeGate)
        let gated = aboveAbs.filter { $0 > relGate }
        guard !gated.isEmpty else { return -.infinity }
        return lufs(gated.reduce(0, +) / Double(gated.count))
    }

    private static func loudnessRange(_ powers: [Double]) -> Double {
        let absGate = power(ofLUFS: -70)
        let aboveAbs = powers.filter { $0 > absGate }
        guard aboveAbs.count > 1 else { return 0 }
        let relGate = power(ofLUFS: lufs(aboveAbs.reduce(0, +) / Double(aboveAbs.count)) - 20)
        let gated = aboveAbs.filter { $0 > relGate }.map(lufs).sorted()
        guard gated.count > 1 else { return 0 }
        func percentile(_ p: Double) -> Double {
            gated[min(gated.count - 1, max(0, Int((Double(gated.count - 1) * p).rounded())))]
        }
        return percentile(0.95) - percentile(0.10)
    }

    /// K-weighting filters for any sample rate (same derivation as libebur128).
    private static func kWeighting(sampleRate fs: Double) -> (Biquad, Biquad) {
        var f0 = 1681.974450955533
        let g = 3.999843853973347
        var q = 0.7071752369554196
        var k = tan(Double.pi * f0 / fs)
        let vh = pow(10, g / 20)
        let vb = pow(vh, 0.4996667741545416)
        var a0 = 1 + k / q + k * k
        let shelf = Biquad(
            b0: (vh + vb * k / q + k * k) / a0,
            b1: 2 * (k * k - vh) / a0,
            b2: (vh - vb * k / q + k * k) / a0,
            a1: 2 * (k * k - 1) / a0,
            a2: (1 - k / q + k * k) / a0
        )

        f0 = 38.13547087602444
        q = 0.5003270373238773
        k = tan(Double.pi * f0 / fs)
        a0 = 1 + k / q + k * k
        let hp = Biquad(b0: 1, b1: -2, b2: 1, a1: 2 * (k * k - 1) / a0, a2: (1 - k / q + k * k) / a0)
        return (shelf, hp)
    }
}
