import Accelerate
import Foundation

/// Hann-windowed FFT of the most recent samples (mono sum of L and R).
/// Magnitudes are in dBFS, scaled so a full-scale sine reads 0 dB.
final class SpectrumAnalyzer {
    let size: Int
    let sampleRate: Double

    private let dft: vDSP.DiscreteFourierTransform<Float>
    private let window: [Float]
    private let scale: Float
    private var history: [Float]
    private var zeros: [Float]

    init(size: Int = 8192, sampleRate: Double) {
        self.size = size
        self.sampleRate = sampleRate
        dft = try! vDSP.DiscreteFourierTransform(count: size, direction: .forward, transformType: .complexComplex, ofType: Float.self)
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
        scale = 2 / window.reduce(0, +)
        history = [Float](repeating: 0, count: size)
        zeros = [Float](repeating: 0, count: size)
    }

    /// Frequency of bin `i` in Hz.
    func frequency(ofBin i: Int) -> Double { Double(i) * sampleRate / Double(size) }

    var binCount: Int { size / 2 }

    func push(left: [Float], right: [Float]) {
        let n = min(left.count, right.count)
        guard n > 0 else { return }
        var mono = [Float](repeating: 0, count: n)
        vDSP.add(left[0..<n], right[0..<n], result: &mono)
        mono = vDSP.multiply(0.5, mono)
        if n >= size {
            history = Array(mono.suffix(size))
        } else {
            history.removeFirst(n)
            history.append(contentsOf: mono)
        }
    }

    /// Current magnitude spectrum, `binCount` values in dBFS.
    func magnitudes() -> [Float] {
        let real = vDSP.multiply(history, window)
        var outReal = [Float](repeating: 0, count: size)
        var outImag = [Float](repeating: 0, count: size)
        dft.transform(inputReal: real, inputImaginary: zeros, outputReal: &outReal, outputImaginary: &outImag)

        let half = binCount
        var mags = [Float](repeating: 0, count: half)
        for i in 0..<half {
            let m = (outReal[i] * outReal[i] + outImag[i] * outImag[i]).squareRoot() * scale
            mags[i] = m > 1e-10 ? 20 * log10(m) : -200
        }
        return mags
    }
}

/// Keeps a scrolling spectrogram image (log-frequency rows, newest column on the right).
final class SpectrogramBuffer {
    let width: Int
    let height: Int
    let minFrequency: Double = 20
    let floorDB: Float = -120
    private(set) var pixels: [UInt32]

    init(width: Int = 600, height: Int = 300) {
        self.width = width
        self.height = height
        pixels = [UInt32](repeating: 0xFF00_0000, count: width * height)
    }

    func add(column mags: [Float], sampleRate: Double, fftSize: Int) {
        let nyquist = sampleRate / 2
        // Shift left by one column.
        pixels.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            for y in 0..<height {
                let row = base + y * width
                memmove(row, row + 1, (width - 1) * MemoryLayout<UInt32>.stride)
            }
        }
        let binHz = sampleRate / Double(fftSize)
        for y in 0..<height {
            // y = 0 is the top row (highest frequency).
            let t = 1 - Double(y) / Double(height - 1)
            let f = minFrequency * pow(nyquist / minFrequency, t)
            let bin = min(mags.count - 1, max(0, Int((f / binHz).rounded())))
            let db = mags[bin]
            pixels[y * width + width - 1] = Self.color(for: (db - floorDB) / -floorDB)
        }
    }

    func clear() {
        for i in pixels.indices { pixels[i] = 0xFF00_0000 }
    }

    /// Dark → blue → magenta → orange → yellow → white, packed as 0xAARRGGBB
    /// (BGRA bytes in memory, the native layout for Core Graphics on Apple silicon).
    static func color(for value: Float) -> UInt32 {
        let v = min(1, max(0, value))
        let stops: [(Float, Float, Float)] = [
            (0, 0, 0), (0.05, 0.05, 0.35), (0.45, 0.05, 0.55), (0.9, 0.35, 0.1), (1, 0.85, 0.2), (1, 1, 1),
        ]
        let pos = v * Float(stops.count - 1)
        let i = min(stops.count - 2, Int(pos))
        let f = pos - Float(i)
        let a = stops[i], b = stops[i + 1]
        let r = UInt32((a.0 + (b.0 - a.0) * f) * 255)
        let g = UInt32((a.1 + (b.1 - a.1) * f) * 255)
        let bl = UInt32((a.2 + (b.2 - a.2) * f) * 255)
        return 0xFF00_0000 | (r << 16) | (g << 8) | bl
    }
}
