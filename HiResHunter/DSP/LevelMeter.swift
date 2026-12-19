import Accelerate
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
    private let tpL: TruePeakDetector, tpR: TruePeakDetector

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
        }
        let tpMaxL = tpL.process(l)
        let tpMaxR = tpR.process(r)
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

/// 4x polyphase interpolator (48 taps, Kaiser-windowed sinc). Returns the largest
/// absolute inter-sample value in each batch. Each phase is one vDSP correlation, which
/// gives the same set of phases as a convolution because the prototype filter is symmetric.
final class TruePeakDetector {
    private static let phases = 4
    private static let tapsPerPhase = 12
    private static let kernels: [[Float]] = {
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
        return (0..<phases).map { p in (0..<tapsPerPhase).map { k in Float(h[k * phases + p]) } }
    }()

    private var history = [Float](repeating: 0, count: tapsPerPhase - 1)
    private var extended: [Float] = []

    func process(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        extended.removeAll(keepingCapacity: true)
        extended.append(contentsOf: history)
        extended.append(contentsOf: samples)
        extended.append(0) // vDSP.convolve returns count - kernel.count outputs; pad to get one per input sample
        var peak: Float = 0
        for kernel in Self.kernels {
            let out = vDSP.convolve(extended, withKernel: kernel)
            peak = max(peak, vDSP.maximumMagnitude(out))
        }
        history = Array(extended.dropLast().suffix(Self.tapsPerPhase - 1))
        return peak
    }
}

extension Float {
    /// Linear amplitude to dBFS (−∞ for silence).
    var dBFS: Float { self > 0 ? 20 * log10(self) : -.infinity }
}
