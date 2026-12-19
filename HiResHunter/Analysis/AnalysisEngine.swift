import AppKit
import CoreGraphics
import Foundation
import Observation

/// Everything the UI draws for one frame.
struct AnalysisSnapshot {
    var sampleRate: Double = 48_000
    var spectrum: [Float] = []          // dBFS per FFT bin
    var spectrumPeak: [Float] = []      // peak-hold, dBFS per bin
    var fftSize: Int = 8192
    var spectrogram: CGImage?
    var left = LevelMeter.Channel()
    var right = LevelMeter.Channel()
    var loudness = LoudnessMeter.Values()
    var stereo = StereoAnalyzer.Values()
    var vectorscope: [SIMD2<Float>] = []
    var vectorscopeGain: Float = 1
}

/// Runs the system-audio tap and all realtime analysis off the main thread,
/// then publishes a snapshot to the UI about 60 times a second.
@Observable
final class AnalysisEngine {
    enum State: Equatable {
        case stopped
        case running
        case failed(String)
    }

    private(set) var state: State = .stopped
    private(set) var snapshot = AnalysisSnapshot()

    @ObservationIgnored private let tap = SystemAudioTap()
    @ObservationIgnored private let fifo = StereoFIFO()
    @ObservationIgnored private let queue = DispatchQueue(label: "jp.nk7.HiResHunter.analysis", qos: .userInitiated)
    @ObservationIgnored private var timer: DispatchSourceTimer?

    // Analysis state, touched only on `queue`.
    @ObservationIgnored private var spectrum: SpectrumAnalyzer?
    @ObservationIgnored private var spectrogram = SpectrogramBuffer()
    @ObservationIgnored private var levels: LevelMeter?
    @ObservationIgnored private var loudness: LoudnessMeter?
    @ObservationIgnored private var stereo: StereoAnalyzer?
    @ObservationIgnored private var peakHold: [Float] = []
    @ObservationIgnored private var bufL: [Float] = []
    @ObservationIgnored private var bufR: [Float] = []
    @ObservationIgnored private var tickCount = 0
    /// Color space of the spectrogram image. Matching the display's own space lets
    /// Core Animation show it without a per-frame color conversion. Touched only on `queue`.
    @ObservationIgnored private var imageColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    @ObservationIgnored private var screenObserver: NSObjectProtocol?

    init() {
        updateColorSpace()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.updateColorSpace() }
    }

    /// Call on the main thread, e.g. when the window moves to another screen.
    func updateColorSpace(for screen: NSScreen? = nil) {
        guard let space = (screen ?? NSScreen.main)?.colorSpace?.cgColorSpace,
              space.model == .rgb else { return }
        queue.async { [self] in imageColorSpace = space }
    }

    func start() {
        guard state != .running else { return }
        fifo.reset()
        do {
            try tap.start { [fifo] l, r in fifo.write(l, r) }
        } catch {
            state = .failed(error.localizedDescription)
            return
        }
        let rate = tap.sampleRate
        queue.sync {
            spectrum = SpectrumAnalyzer(size: 8192, sampleRate: rate)
            levels = LevelMeter(sampleRate: rate)
            loudness = LoudnessMeter(sampleRate: rate)
            stereo = StereoAnalyzer(sampleRate: rate)
            spectrogram.clear()
            peakHold = []
        }

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(16), leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
        state = .running
    }

    func stop() {
        timer?.cancel()
        timer = nil
        tap.stop()
        state = .stopped
    }

    /// Clears integrated loudness, max values and clip counters.
    func resetStatistics() {
        queue.async { [self] in
            levels?.reset()
            loudness?.reset()
            peakHold = []
        }
    }

    // MARK: - Analysis queue

    private func tick() {
        guard let spectrum, let levels, let loudness, let stereo else { return }
        fifo.drain(into: &bufL, &bufR)
        guard !bufL.isEmpty else { return }

        levels.process(left: bufL, right: bufR)
        loudness.process(left: bufL, right: bufR)
        stereo.process(left: bufL, right: bufR)
        spectrum.push(left: bufL, right: bufR)

        let mags = spectrum.magnitudes()
        if peakHold.count != mags.count {
            peakHold = mags
        } else {
            for i in mags.indices {
                peakHold[i] = max(mags[i], peakHold[i] - 0.5) // ~30 dB/s fall
            }
        }
        spectrogram.add(column: mags, sampleRate: spectrum.sampleRate, fftSize: spectrum.size)

        // Analysis runs every ~16 ms; the UI is refreshed at half that rate (~30 fps).
        tickCount += 1
        guard tickCount % 2 == 0 else { return }

        var snap = AnalysisSnapshot()
        snap.sampleRate = spectrum.sampleRate
        snap.fftSize = spectrum.size
        snap.spectrum = mags
        snap.spectrumPeak = peakHold
        snap.spectrogram = makeImage(spectrogram)
        snap.left = levels.left
        snap.right = levels.right
        snap.loudness = loudness.values
        snap.stereo = stereo.values
        snap.vectorscope = stereo.points
        snap.vectorscopeGain = stereo.scopeGain

        DispatchQueue.main.async { [weak self] in self?.snapshot = snap }
    }

    private func makeImage(_ buffer: SpectrogramBuffer) -> CGImage? {
        let data = buffer.pixels.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: buffer.width,
            height: buffer.height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: buffer.width * 4,
            space: imageColorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }
}
