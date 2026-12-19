import Foundation

/// Sample peak, RMS, true peak (4x oversampling, BS.1770 Annex 2 style) and clip count per channel.
final class LevelMeter {
    struct Channel {
        var peak: Float = 0          // linear, current display window
        var rms: Float = 0           // linear, ~300 ms window
        var truePeak: Float = 0      // linear, current display window
        var maxPeak: Float = 0       // linear, since reset
        var maxTruePeak: Float = 0   // linear, since reset
        var clips = 0                // samples at or above 0 dBFS since reset
    }

    private(set) var left = Channel()
    private(set) var right = Channel()

    private let rmsLength: Int
    private var rmsBufL: [Float], rmsBufR: [Float]
    private var rmsIndex = 0
    private var rmsSumL: Double = 0, rmsSumR: Double = 0
    private var tpL: TruePeakDetector, tpR: TruePeakDetector

    init(sampleRate: Double) {
        rmsLength = max(1, Int(sampleRate * 0.3))
        rmsBufL = [Float](repeating: 0, count: rmsLength)
        rmsBufR = [Float](repeating: 0, count: rmsLength)
        tpL = TruePeakDetector()
        tpR = TruePeakDetector()
    }

    func reset() {
        left = Channel()
        right = Channel()
    }

    /// Processes one batch. `peak` and `truePeak` describe this batch only.
    func process(left l: [Float], right r: [Float]) {
        var peakL: Float = 0, peakR: Float = 0
        var tpMaxL: Float = 0, tpMaxR: Float = 0
        for i in 0..<min(l.count, r.count) {
            let a = l[i], b = r[i]
            let absA = abs(a), absB = abs(b)
            peakL = max(peakL, absA)
            peakR = max(peakR, absB)
            if absA >= 1 { left.clips += 1 }
            if absB >= 1 { right.clips += 1 }

            let oldA = rmsBufL[rmsIndex], oldB = rmsBufR[rmsIndex]
            rmsSumL += Double(a * a) - Double(oldA * oldA)
            rmsSumR += Double(b * b) - Double(oldB * oldB)
            rmsBufL[rmsIndex] = a
            rmsBufR[rmsIndex] = b
            rmsIndex += 1
            if rmsIndex == rmsLength { rmsIndex = 0 }

            tpMaxL = max(tpMaxL, tpL.process(a))
            tpMaxR = max(tpMaxR, tpR.process(b))
        }
        // Guard against drift from the running sum.
        if rmsIndex == 0 {
            rmsSumL = rmsBufL.reduce(0) { $0 + Double($1 * $1) }
            rmsSumR = rmsBufR.reduce(0) { $0 + Double($1 * $1) }
        }
        left.peak = peakL
        right.peak = peakR
        left.truePeak = max(tpMaxL, peakL)
        right.truePeak = max(tpMaxR, peakR)
        left.rms = Float(sqrt(max(0, rmsSumL) / Double(rmsLength)))
        right.rms = Float(sqrt(max(0, rmsSumR) / Double(rmsLength)))
        left.maxPeak = max(left.maxPeak, peakL)
        right.maxPeak = max(right.maxPeak, peakR)
        left.maxTruePeak = max(left.maxTruePeak, left.truePeak)
        right.maxTruePeak = max(right.maxTruePeak, right.truePeak)
    }
}

/// 4x polyphase interpolator (48 taps, Kaiser-windowed sinc) that returns the largest
/// absolute inter-sample value for each input sample.
struct TruePeakDetector {
    private static let phases = 4
    private static let tapsPerPhase = 12
    private static let coefficients: [[Float]] = {
        let n = phases * tapsPerPhase
        let beta = 8.0
        func besselI0(_ x: Double) -> Double {
            var sum = 1.0, term = 1.0
            for k in 1..<30 {
                term *= (x / (2 * Double(k))) * (x / (2 * Double(k)))
                sum += term
            }
            return sum
        }
        var h = [Double](repeating: 0, count: n)
        let center = Double(n - 1) / 2
        for i in 0..<n {
            let t = (Double(i) - center) / Double(phases)
            let sinc = t == 0 ? 1 : sin(Double.pi * t) / (Double.pi * t)
            let r = (Double(i) - center) / center
            let window = besselI0(beta * sqrt(max(0, 1 - r * r))) / besselI0(beta)
            h[i] = sinc * window
        }
        var table = [[Float]](repeating: [Float](repeating: 0, count: tapsPerPhase), count: phases)
        for p in 0..<phases {
            for k in 0..<tapsPerPhase {
                table[p][k] = Float(h[k * phases + p])
            }
        }
        return table
    }()

    private var history = [Float](repeating: 0, count: tapsPerPhase)
    private var index = 0

    mutating func process(_ x: Float) -> Float {
        history[index] = x
        index = (index + 1) % Self.tapsPerPhase
        var peak: Float = 0
        for p in 0..<Self.phases {
            let c = Self.coefficients[p]
            var acc: Float = 0
            var j = index
            for k in stride(from: Self.tapsPerPhase - 1, through: 0, by: -1) {
                acc += c[k] * history[j]
                j += 1
                if j == Self.tapsPerPhase { j = 0 }
            }
            peak = max(peak, abs(acc))
        }
        return peak
    }
}

extension Float {
    /// Linear amplitude to dBFS (−∞ for silence).
    var dBFS: Float { self > 0 ? 20 * log10(self) : -.infinity }
}
