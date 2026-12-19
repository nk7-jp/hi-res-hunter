import Foundation

/// Phase correlation, L/R and M/S balance, and goniometer points over a sliding window.
final class StereoAnalyzer {
    struct Values {
        var correlation: Float = 0   // −1 … +1
        var leftRMS: Float = 0       // linear
        var rightRMS: Float = 0
        var midRMS: Float = 0
        var sideRMS: Float = 0
    }

    private(set) var values = Values()
    /// Recent samples for the vectorscope: x = (R − L)/√2 (side), y = (L + R)/√2 (mid).
    private(set) var points: [SIMD2<Float>] = []
    /// Auto gain for the vectorscope so quiet material still fills the display (1 … 32).
    private(set) var scopeGain: Float = 1
    private var scopeLevel: Float = 0

    private let windowLength: Int
    private let maxPoints = 2048
    private var ll: [Float] = [], rr: [Float] = []

    init(sampleRate: Double) {
        windowLength = max(1, Int(sampleRate * 0.3))
    }

    func process(left: [Float], right: [Float]) {
        ll.append(contentsOf: left)
        rr.append(contentsOf: right)
        if ll.count > windowLength {
            ll.removeFirst(ll.count - windowLength)
            rr.removeFirst(rr.count - windowLength)
        }

        var sLL: Double = 0, sRR: Double = 0, sLR: Double = 0, sM: Double = 0, sS: Double = 0
        for i in 0..<ll.count {
            let l = Double(ll[i]), r = Double(rr[i])
            sLL += l * l
            sRR += r * r
            sLR += l * r
            let m = (l + r) * 0.5, s = (l - r) * 0.5
            sM += m * m
            sS += s * s
        }
        let n = Double(max(ll.count, 1))
        let denom = sqrt(sLL * sRR)
        values.correlation = denom > 1e-12 ? Float(sLR / denom) : 0
        values.leftRMS = Float(sqrt(sLL / n))
        values.rightRMS = Float(sqrt(sRR / n))
        values.midRMS = Float(sqrt(sM / n))
        values.sideRMS = Float(sqrt(sS / n))

        let k: Float = 1 / Float(2).squareRoot()
        let count = min(left.count, right.count)
        let start = max(0, count - maxPoints)
        var newPoints: [SIMD2<Float>] = []
        newPoints.reserveCapacity(count - start)
        for i in start..<count {
            newPoints.append(SIMD2((right[i] - left[i]) * k, (left[i] + right[i]) * k))
        }
        points = newPoints

        // Fast attack, slow release on the largest point radius.
        var level: Float = 0
        for p in newPoints { level = max(level, max(abs(p.x), abs(p.y))) }
        scopeLevel = level > scopeLevel ? level : scopeLevel * 0.98 + level * 0.02
        scopeGain = scopeLevel > 1e-4 ? min(32, max(1, 0.8 / scopeLevel)) : scopeGain
    }
}
