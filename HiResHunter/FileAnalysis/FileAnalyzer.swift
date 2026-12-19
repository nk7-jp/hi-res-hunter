import Accelerate
import CoreGraphics
import Foundation

/// Everything the file report shows.
struct FileReport {
    var info: SourceInfo

    // Spectrum
    var averageSpectrum: [Float] = []   // dBFS per bin, power average over the file
    var maxSpectrum: [Float] = []       // dBFS per bin, max over the file
    var fftSize = 8192
    var spectrogram: CGImage?           // linear frequency, whole file
    /// Same data with frequency across (0 Hz on the left) and time running down.
    var waterfall: CGImage?
    /// dB per spectrogram cell, `spectrogramColumns` columns of `spectrogramRows` values, row 0 = 0 Hz.
    var spectrogramDB: [Float] = []
    /// Goniometer of the whole file as a density map: side across, mid up, green where samples gather.
    var stereoDensity: CGImage?
    var spectrogramColumns = 0
    var spectrogramRows = 0
    var cutoffHz: Double?               // highest frequency with real content
    var cutoffSteepness: Double = 0     // dB drop at the cutoff, 0 if the signal fades out gradually
    var verdict = Verdict(level: .unknown, title: "", detail: "")

    // Bits
    var effectiveBits: Int?             // bits actually in use (trailing zero bits removed)
    var bitUsage: [Double] = []         // fraction of samples with each bit set, MSB first
    var bitsChecked: Int = 0            // source depth used for the check

    // Levels
    var samplePeak: Float = 0           // linear, max of both channels
    var truePeak: Float = 0
    var rms: Float = 0                  // linear, both channels
    var clippedRuns = 0                 // runs of ≥3 consecutive full-scale samples
    var dynamicRange: Int?              // DR value (TT DR meter method)
    /// Crest factor as MusicScope shows it: the average over 50 ms blocks of peak minus RMS.
    /// A single loud transient barely moves it, unlike the whole-file peak against the whole-file RMS.
    var crestFactorDB: Float = 0
    /// Peak-to-loudness ratio, averaged the same way: block peak minus the momentary loudness.
    var plrDB: Float = 0

    // Loudness
    var loudness = LoudnessMeter.Values()

    var momentaryHistory: [Float] = []  // LUFS, evenly spaced over the file (≤ 3600 points)
    var shortTermHistory: [Float] = []
    var peakHistory: [Float] = []       // dBFS sample peak over the same windows as momentaryHistory
    /// Level at a point of the spectrogram: `x` is time and `y` frequency, both 0…1.
    func spectrogramLevel(time x: Double, frequency y: Double) -> Float? {
        guard spectrogramColumns > 0, spectrogramRows > 0 else { return nil }
        let c = min(spectrogramColumns - 1, max(0, Int(x * Double(spectrogramColumns))))
        let r = min(spectrogramRows - 1, max(0, Int(y * Double(spectrogramRows))))
        return spectrogramDB[c * spectrogramRows + r]
    }

    /// Seconds between two history points.
    var historyInterval: Double = 0.1

    // Stereo
    var correlation: Float = 0
    var sideToMidDB: Float = -.infinity
    var balanceDB: Float = 0            // L minus R, dB

    // Overview
    var waveformMin: [Float] = []       // per column, mono
    var waveformMax: [Float] = []

    var elapsed: Double = 0

    struct Verdict {
        enum Level { case genuine, suspicious, lossy, unknown }
        var level: Level
        var title: String
        var detail: String
    }
}

/// Streams a file once and runs every analysis on it.
final class FileAnalyzer {
    static let spectrogramWidth = 1200
    static let spectrogramHeight = 400
    static let waveformColumns = 1200

    /// - Parameter progress: called with 0…1 from the analysis thread.
    static func analyze(url: URL, progress: @escaping (Double) -> Void, isCancelled: () -> Bool) throws -> FileReport {
        let start = Date()
        let source = try openAudioSource(url)
        let info = source.info
        var report = FileReport(info: info)

        let rate = info.sampleRate
        let fftSize = rate > 100_000 ? 32768 : rate > 50_000 ? 16384 : 8192
        report.fftSize = fftSize
        let half = fftSize / 2
        let totalFrames = max(Int64(1), info.frames)

        // FFT setup
        let dft = try vDSP.DiscreteFourierTransform(count: fftSize, direction: .forward, transformType: .complexComplex, ofType: Float.self)
        let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: fftSize, isHalfWindow: false)
        let windowSum = window.reduce(0, +)
        let zeros = [Float](repeating: 0, count: fftSize)
        var ring = [Float](repeating: 0, count: fftSize)       // mono history
        var ringFill = 0
        var powerSum = [Double](repeating: 0, count: half)
        var powerMax = [Float](repeating: 0, count: half)
        var fftCount = 0
        let hop = fftSize / 2
        var sinceLastFFT = 0

        // Spectrogram: one column per (totalFrames / width) frames, linear frequency.
        let sgW = spectrogramWidth, sgH = spectrogramHeight
        var sgPixels = [UInt32](repeating: 0xFF00_0000, count: sgW * sgH)
        var sgDB = [Float](repeating: -200, count: sgW * sgH)
        var nextColumn = 0

        // Waveform overview
        var wMin = [Float](repeating: 0, count: waveformColumns)
        var wMax = [Float](repeating: 0, count: waveformColumns)

        // Bits
        let bits = info.bitsPerSample.map { min($0, 24) }
        let scale: Float = bits.map { Float(1 << ($0 - 1)) } ?? 0
        var orBits: UInt32 = 0
        var bitCounts = [Int](repeating: 0, count: 24)
        var bitSamples = 0

        // Levels, loudness, DR
        let loudness = LoudnessMeter(sampleRate: rate)
        let tpL = TruePeakDetector(), tpR = TruePeakDetector()
        var peak: Float = 0, truePeak: Float = 0
        var sumSq: Double = 0
        var clipRunL = 0, clipRunR = 0, clippedRuns = 0
        let drBlock = Int(rate * 3)
        var drSumL = 0.0, drSumR = 0.0, drPeakL: Float = 0, drPeakR: Float = 0, drCount = 0
        var drRmsL: [Double] = [], drRmsR: [Double] = []
        // Sample peak per 100 ms block, for the radar.
        let peakBlockLength = max(1, Int(rate / 10))
        var blockPeak: Float = 0, blockCount = 0
        var blockPeaks: [Float] = []
        // 50 ms blocks for the crest factor and PLR.
        let crestBlockLength = max(1, Int(rate / 20))
        var crestPeak: Float = 0, crestSum = 0.0, crestCount = 0
        var crestBlocks: [(peak: Float, power: Double)] = []
        var drPeaksL: [Float] = [], drPeaksR: [Float] = []

        // Stereo
        var sLL = 0.0, sRR = 0.0, sLR = 0.0, sM = 0.0, sS = 0.0
        let gonioSize = 160
        var gonio = [UInt32](repeating: 0, count: gonioSize * gonioSize)
        var gonioTick = 0

        func countBits(_ v: Float) {
            let q = Int32(max(-8_388_608, min(8_388_607, (v * scale).rounded())))
            var x = UInt32(bitPattern: q) & 0x00FF_FFFF
            orBits |= x
            var b = 0
            while x != 0 {
                bitCounts[b] &+= Int(x & 1)
                x >>= 1; b += 1
            }
        }
        var nextColumnFrame: Int64 = 0

        var left: [Float] = [], right: [Float] = []
        var framesDone: Int64 = 0
        var lastProgress = 0.0

        while try source.read(maxFrames: 65536, left: &left, right: &right) {
            if isCancelled() { throw CancellationError() }
            let n = min(left.count, right.count)

            loudness.process(left: left, right: right)
            truePeak = max(truePeak, tpL.process(left), tpR.process(right))

            for i in 0..<n {
                let l = left[i], r = right[i]
                let al = abs(l), ar = abs(r)
                peak = max(peak, max(al, ar))
                blockPeak = max(blockPeak, max(al, ar))
                crestPeak = max(crestPeak, max(al, ar))
                crestSum += Double(l * l + r * r)
                crestCount += 1
                if crestCount == crestBlockLength {
                    crestBlocks.append((crestPeak, crestSum / Double(2 * crestCount)))
                    crestPeak = 0; crestSum = 0; crestCount = 0
                }
                blockCount += 1
                if blockCount == peakBlockLength {
                    blockPeaks.append(blockPeak)
                    blockPeak = 0; blockCount = 0
                }
                sumSq += Double(l * l + r * r)

                // Clipping: three or more consecutive samples at full scale.
                clipRunL = al >= 0.99997 ? clipRunL + 1 : 0
                clipRunR = ar >= 0.99997 ? clipRunR + 1 : 0
                if clipRunL == 3 { clippedRuns += 1 }
                if clipRunR == 3 { clippedRuns += 1 }

                // Stereo
                let dl = Double(l), dr = Double(r)
                sLL += dl * dl; sRR += dr * dr; sLR += dl * dr
                let m = (dl + dr) * 0.5, s = (dl - dr) * 0.5
                sM += m * m; sS += s * s
                // Every 4th sample is plenty for the density map. Full scale on one side reaches the edge.
                gonioTick &+= 1
                if gonioTick & 3 == 0 {
                    let half = Double(gonioSize) / 2
                    let gx = Int(half + (dr - dl) * 0.7071 * half / 1.05)
                    let gy = Int(half - (dl + dr) * 0.7071 * half / 1.05)
                    if gx >= 0, gx < gonioSize, gy >= 0, gy < gonioSize { gonio[gy * gonioSize + gx] &+= 1 }
                }

                // DR blocks
                drSumL += dl * dl; drSumR += dr * dr
                drPeakL = max(drPeakL, al); drPeakR = max(drPeakR, ar)
                drCount += 1
                if drCount == drBlock {
                    drRmsL.append(sqrt(2 * drSumL / Double(drCount))); drRmsR.append(sqrt(2 * drSumR / Double(drCount)))
                    drPeaksL.append(drPeakL); drPeaksR.append(drPeakR)
                    drSumL = 0; drSumR = 0; drPeakL = 0; drPeakR = 0; drCount = 0
                }

                // Bits
                if bits != nil {
                    countBits(l); countBits(r)
                    bitSamples += 2
                }

                // Waveform overview
                let col = Int((framesDone + Int64(i)) * Int64(waveformColumns) / totalFrames)
                if col < waveformColumns {
                    let mono = (l + r) * 0.5
                    wMin[col] = min(wMin[col], mono)
                    wMax[col] = max(wMax[col], mono)
                }

                // FFT ring
                ring[ringFill % fftSize] = (l + r) * 0.5
                ringFill += 1
                sinceLastFFT += 1
                let frameIndex = framesDone + Int64(i)
                let wantColumn = nextColumn < sgW && frameIndex >= nextColumnFrame && ringFill >= fftSize
                if (sinceLastFFT >= hop && ringFill >= fftSize) || wantColumn {
                    sinceLastFFT = 0
                    // Unroll the ring into time order.
                    let startIdx = ringFill % fftSize
                    var frame = [Float](repeating: 0, count: fftSize)
                    for k in 0..<fftSize { frame[k] = ring[(startIdx + k) % fftSize] }
                    let mags = spectrumPower(frame, dft: dft, window: window, windowSum: windowSum, zeros: zeros)
                    for k in 0..<half {
                        powerSum[k] += Double(mags[k])
                        powerMax[k] = max(powerMax[k], mags[k])
                    }
                    fftCount += 1
                    while nextColumn < sgW && frameIndex >= nextColumnFrame {
                        drawColumn(&sgPixels, &sgDB, x: nextColumn, width: sgW, height: sgH, power: mags)
                        nextColumn += 1
                        nextColumnFrame = Int64(nextColumn) * totalFrames / Int64(sgW)
                    }
                }
            }

            framesDone += Int64(n)
            let p = min(1, Double(framesDone) / Double(totalFrames))
            if p - lastProgress >= 0.01 { lastProgress = p; progress(p) }
        }

        // Finish DR with the last partial block if it is long enough (≥ 1 s).
        if drCount >= Int(rate) {
            drRmsL.append(sqrt(2 * drSumL / Double(drCount))); drRmsR.append(sqrt(2 * drSumR / Double(drCount)))
            drPeaksL.append(drPeakL); drPeaksR.append(drPeakR)
        }

        // Spectrum results
        let avg = powerSum.map { fftCount > 0 ? Float($0 / Double(fftCount)) : 0 }
        report.averageSpectrum = avg.map { $0 > 1e-20 ? 10 * log10($0) : -200 }
        report.maxSpectrum = powerMax.map { $0 > 1e-20 ? 10 * log10($0) : -200 }
        report.spectrogram = makeImage(sgPixels, width: sgW, height: sgH)
        // Transpose: column x becomes row x, and the top row (Nyquist) goes to the right.
        var wfPixels = [UInt32](repeating: 0xFF00_0000, count: sgW * sgH)
        for x in 0..<sgW {
            for y in 0..<sgH { wfPixels[x * sgH + (sgH - 1 - y)] = sgPixels[y * sgW + x] }
        }
        report.waterfall = makeImage(wfPixels, width: sgH, height: sgW)
        report.spectrogramDB = sgDB
        report.stereoDensity = Self.densityImage(gonio, size: gonioSize)
        report.spectrogramColumns = sgW
        report.spectrogramRows = sgH
        let (cutoff, steep) = detectCutoff(report.averageSpectrum, sampleRate: rate, fftSize: fftSize)
        // DSD noise shaping fills the top of the band, so a cutoff means nothing there.
        report.cutoffHz = info.isDSD ? nil : cutoff
        report.cutoffSteepness = steep

        // Bits
        if let bits {
            report.bitsChecked = bits
            if orBits == 0 {
                report.effectiveBits = 0
            } else {
                let tz = orBits.trailingZeroBitCount
                report.effectiveBits = bits - tz
            }
            report.bitUsage = (0..<bits).reversed().map { b in
                bitSamples > 0 ? Double(bitCounts[b]) / Double(bitSamples) : 0
            }
        }

        // Levels
        report.samplePeak = peak
        report.truePeak = max(truePeak, peak)
        let totalSamples = Double(max(1, framesDone * 2))
        report.rms = Float(sqrt(sumSq / totalSamples))
        report.clippedRuns = clippedRuns
        report.dynamicRange = drValue(rmsL: drRmsL, rmsR: drRmsR, peaksL: drPeaksL, peaksR: drPeaksR)

        // Loudness: force the final gated values.
        report.loudness = loudness.finalValues()
        let (mh, sh) = loudness.histories()
        let stride = max(1, mh.count / 3600)
        report.momentaryHistory = Swift.stride(from: 0, to: mh.count, by: stride).map { mh[$0] }
        report.shortTermHistory = Swift.stride(from: 0, to: sh.count, by: stride).map { sh[$0] }
        // Momentary point k covers the 400 ms ending at block k + 3; use the same window for the peak,
        // and the loudest one when several points are merged.
        if blockCount > 0 { blockPeaks.append(blockPeak) }
        report.peakHistory = Swift.stride(from: 0, to: mh.count, by: stride).map { start in
            let lo = min(start, blockPeaks.count), hi = min(blockPeaks.count, start + stride + 3)
            let p = blockPeaks[lo..<hi].max() ?? 0
            return p > 0 ? 20 * log10(p) : -.infinity
        }
        report.historyInterval = 0.1 * Double(stride)

        // Crest factor and PLR, MusicScope style (checked against it with test tones and music).
        var crestTotal = 0.0, plrTotal = 0.0, crestN = 0, plrN = 0
        for (j, b) in crestBlocks.enumerated() where b.peak > 0 && b.power > 1e-7 {   // skip below -70 dB
            let peakDB = 20 * log10(Double(b.peak))
            crestTotal += peakDB - 10 * log10(b.power)
            crestN += 1
            // Momentary point k is the 400 ms ending at (k + 4) × 100 ms.
            let k = (j + 1) / 2 - 4
            if k >= 0, k < mh.count, mh[k].isFinite, mh[k] > -70 {
                plrTotal += peakDB - Double(mh[k])
                plrN += 1
            }
        }
        report.crestFactorDB = crestN > 0 ? Float(crestTotal / Double(crestN)) : 0
        report.plrDB = plrN > 0 ? Float(plrTotal / Double(plrN)) : 0

        // Stereo
        let denom = sqrt(sLL * sRR)
        report.correlation = denom > 1e-12 ? Float(sLR / denom) : 0
        report.sideToMidDB = sM > 0 && sS > 0 ? Float(10 * log10(sS / sM)) : -.infinity
        report.balanceDB = sLL > 0 && sRR > 0 ? Float(10 * log10(sLL / sRR)) : 0

        report.waveformMin = wMin
        report.waveformMax = wMax
        report.verdict = verdict(for: report)
        report.elapsed = Date().timeIntervalSince(start)
        progress(1)
        return report
    }

    // MARK: - Helpers

    /// Power spectrum (linear, full-scale sine = 1.0) of one frame.
    private static func spectrumPower(_ frame: [Float], dft: vDSP.DiscreteFourierTransform<Float>,
                                      window: [Float], windowSum: Float, zeros: [Float]) -> [Float] {
        let real = vDSP.multiply(frame, window)
        var outR = [Float](repeating: 0, count: frame.count)
        var outI = [Float](repeating: 0, count: frame.count)
        dft.transform(inputReal: real, inputImaginary: zeros, outputReal: &outR, outputImaginary: &outI)
        let half = frame.count / 2
        let scale = 2 / windowSum
        var p = [Float](repeating: 0, count: half)
        for k in 0..<half {
            let re = outR[k] * scale, im = outI[k] * scale
            p[k] = re * re + im * im
        }
        return p
    }

    private static func drawColumn(_ pixels: inout [UInt32], _ dbGrid: inout [Float], x: Int, width: Int, height: Int, power: [Float]) {
        let bins = power.count
        let floorDB: Float = -130
        for y in 0..<height {
            // y = 0 is the top row (Nyquist). Each row takes the max of its bins.
            let lo = (height - 1 - y) * bins / height
            let hi = max(lo + 1, (height - y) * bins / height)
            var m: Float = 0
            for b in lo..<min(hi, bins) { m = max(m, power[b]) }
            let db = m > 1e-20 ? 10 * log10(m) : -200
            pixels[y * width + x] = SpectrogramBuffer.color(for: (db - floorDB) / -floorDB)
            dbGrid[x * height + (height - 1 - y)] = db
        }
    }

    /// Log-scaled counts as a green glow on black.
    private static func densityImage(_ counts: [UInt32], size: Int) -> CGImage? {
        let top = Double(counts.max() ?? 0)
        guard top > 0 else { return nil }
        let pixels = counts.map { c -> UInt32 in
            guard c > 0 else { return 0xFF00_0000 }
            let t = log(1 + Double(c)) / log(1 + top)          // 0…1
            let g = UInt32(min(255, 40 + 215 * t))
            let r = UInt32(min(255, 120 * t * t)), b = UInt32(min(255, 40 * t))
            return 0xFF00_0000 | (r << 16) | (g << 8) | b
        }
        return makeImage(pixels, width: size, height: size)
    }

    private static func makeImage(_ pixels: [UInt32], width: Int, height: Int) -> CGImage? {
        let data = pixels.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// Finds where the high end stops.
    ///
    /// Resampling and lossy encoders leave a wall: the level collapses within about 1 kHz and stays
    /// down up to Nyquist. A natural recording fades out gradually instead, so only a wall counts as
    /// evidence; without one, the result is the frequency where the signal sinks into the noise floor.
    /// - Returns: the frequency in Hz (nil for silence) and the height of the wall in dB (0 if none).
    static func detectCutoff(_ spectrumDB: [Float], sampleRate: Double, fftSize: Int) -> (Double?, Double) {
        let binHz = sampleRate / Double(fftSize)
        let n = spectrumDB.count
        guard n > 16 else { return (nil, 0) }

        var sums = [Double](repeating: 0, count: n + 1)
        for i in 0..<n { sums[i + 1] = sums[i] + Double(spectrumDB[i]) }
        func bin(_ hz: Double) -> Int { min(n, max(0, Int(hz / binHz))) }
        func mean(_ from: Double, _ to: Double) -> Double {
            let lo = min(bin(from), n - 1), hi = max(lo + 1, bin(to))
            return (sums[hi] - sums[lo]) / Double(hi - lo)
        }

        let nyquist = sampleRate / 2
        let reference = mean(1000, 4000)
        guard reference > -150 else { return (nil, 0) } // silence, or nothing but a few tones

        // Level in 700 Hz bands on both sides of each candidate; the gap skips the filter slope.
        let step = 50.0
        let candidates = Array(stride(from: 8000.0, through: nyquist - 600, by: step))
        var wall: (hz: Double, drop: Double)?
        var loudestAbove = -Double.infinity
        for f in candidates.reversed() {
            let below = mean(f - 1000, f - 300), above = mean(f + 300, f + 1000)
            loudestAbove = max(loudestAbove, above)
            let drop = below - above
            if drop >= 20, below - loudestAbove >= 15, drop > (wall?.drop ?? 0) { wall = (f, drop) }
        }
        if let wall { return (wall.hz, wall.drop) }

        // No wall: walk down from Nyquist until the level leaves the noise floor.
        let bands = stride(from: 1000.0, to: nyquist - 250, by: 250).map { (hz: $0, level: mean($0, $0 + 250)) }
        let floor = bands.map(\.level).sorted()[bands.count / 20]
        // A band counts as signal when it stands out of the floor, or, for a full spectrum (not a
        // few tones), when it is still within 40 dB of the mids: a steadily falling spectrum such as
        // pink noise never flattens into a floor.
        let dense = reference > -100
        let top = bands.last { $0.level > floor + 3 || (dense && $0.level > reference - 40) }
        return (min(nyquist, (top?.hz ?? nyquist) + 250), 0)
    }

    /// TT DR meter: per channel, RMS of the loudest 20 % of 3-second blocks against the
    /// second-highest block peak; the file's DR is the rounded mean of the channels.
    private static func drValue(rmsL: [Double], rmsR: [Double], peaksL: [Float], peaksR: [Float]) -> Int? {
        func dr(_ rms: [Double], _ peaks: [Float]) -> Double? {
            guard rms.count >= 1, peaks.count >= 1 else { return nil }
            let top = rms.sorted(by: >)
            let k = max(1, Int(Double(top.count) * 0.2))
            let r = sqrt(top.prefix(k).map { $0 * $0 }.reduce(0, +) / Double(k))
            let p = peaks.sorted(by: >)
            let second = Double(p.count > 1 ? p[1] : p[0])
            guard r > 0, second > 0 else { return nil }
            return 20 * log10(second / r)
        }
        guard let l = dr(rmsL, peaksL), let r = dr(rmsR, peaksR) else { return nil }
        return Int(((l + r) / 2).rounded())
    }

    private static func verdict(for r: FileReport) -> FileReport.Verdict {
        let info = r.info
        let nyquist = info.sampleRate / 2
        if info.isDSD {
            return .init(level: .genuine, title: "DSD",
                         detail: "DSD は 20 kHz より上に量子化ノイズが増えるため、高域の境目では判定しません。")
        }
        guard let cutoff = r.cutoffHz else {
            return .init(level: .unknown, title: "判定できません", detail: "無音か、音の成分が少なすぎて高域を調べられませんでした。")
        }
        let kHz = String(format: "%.1f kHz", cutoff / 1000)
        let steep = r.cutoffSteepness >= 20
        if info.isLossy {
            return .init(level: .lossy, title: "非可逆圧縮（\(info.formatName)）",
                         detail: (steep ? "\(kHz) で高域が切れています。" : "") + "圧縮形式なので、ハイレゾではありません。")
        }
        // Lossy encoders cut somewhere between 16 and 20 kHz, depending on the bit rate.
        if steep && (15_000...20_600).contains(cutoff) {
            return .init(level: .lossy, title: "MP3 / AAC などが元になっている疑い",
                         detail: "\(kHz) で急に切れています。非可逆圧縮の音源を変換したときの典型的な形です。")
        }
        if info.sampleRate > 50_000 {
            // A wall just below the Nyquist frequency of a lower standard rate points to that rate.
            let source = [44_100.0, 48_000, 88_200, 96_000].first { cutoff <= $0 / 2 * 1.02 }
            if steep, let source, source < info.sampleRate * 0.9, cutoff >= source / 2 * 0.85 {
                return .init(level: .suspicious, title: "アップサンプリングの疑い",
                             detail: "\(Int(info.sampleRate / 1000)) kHz のファイルですが、\(kHz) より上がほぼ空です。\(String(format: "%g", source / 1000)) kHz の音源を変換した可能性があります。")
            }
            if cutoff <= 24_500 {
                return .init(level: .unknown, title: "高域の情報は少なめ",
                             detail: "\(kHz) あたりで自然にノイズへ埋もれています。不自然な切れ目はないので、アップサンプリングとは言い切れません。")
            }
            return .init(level: .genuine, title: "高域まで情報あり",
                         detail: "\(kHz) まで信号があります（ナイキスト \(String(format: "%.1f", nyquist / 1000)) kHz）。ハイレゾらしい特徴です。")
        }
        return .init(level: .genuine, title: "CD 品質相当",
                     detail: "\(kHz) まで信号があります。\(String(format: "%.1f", info.sampleRate / 1000)) kHz のファイルとして自然な形です。")
    }
}
