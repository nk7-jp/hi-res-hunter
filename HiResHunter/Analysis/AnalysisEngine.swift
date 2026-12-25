import AppKit
import CoreAudio
import CoreGraphics
import Foundation
import Observation

/// Values a block view draws. Block wrappers fill only the fields their view reads.
struct AnalysisSnapshot {
    var sampleRate: Double = 48_000
    var spectrum: [Float] = []
    var spectrumPeak: [Float] = []
    var fftSize: Int = 8192
    var spectrogram: CGImage?
    var left = LevelMeter.Channel()
    var right = LevelMeter.Channel()
    var loudness = LoudnessMeter.Values()
    var stereo = StereoAnalyzer.Values()
    var vectorscope: [SIMD2<Float>] = []
    var vectorscopeGain: Float = 1
}

/// Per-block models. Each block view reads only its own model, so SwiftUI redraws
/// a block only when that block's data changes, at that block's own rate.
@Observable final class SpectrumModel {
    var spectrum: [Float] = []       // dBFS per FFT bin
    var peak: [Float] = []           // peak-hold, dBFS per bin
    var sampleRate: Double = 48_000
    var fftSize = 8192
}

@Observable final class SpectrogramModel {
    var image: CGImage?        // vertical: frequency on y
    var waterfall: CGImage?    // horizontal: frequency on x, time flowing down
    var sampleRate: Double = 48_000
}

/// Loudness history for the radar: one value pair every 100 ms, wrapping around
/// after one revolution.
@Observable final class RadarModel {
    static let revolutionSeconds = [60, 180, 300, 600]
    private static let revolutionKey = "jp.nk7.HiResHunter.radarRevolution"
    /// One revolution in seconds. Remembered between launches; 1 minute unless chosen otherwise.
    var revolution: Int = {
        let saved = UserDefaults.standard.integer(forKey: RadarModel.revolutionKey)
        return RadarModel.revolutionSeconds.contains(saved) ? saved : 60
    }() {
        didSet {
            UserDefaults.standard.set(revolution, forKey: Self.revolutionKey)
            reset()
        }
    }
    var momentary: [Float] = []    // LUFS per slot, -inf when not yet written
    var shortTerm: [Float] = []
    var peak: [Float] = []         // dBFS true peak per slot
    var head = 0                   // next slot to write
    var integrated: Double = -.infinity

    var slots: Int { revolution * 10 }

    func reset() {
        momentary = [Float](repeating: -.infinity, count: slots)
        shortTerm = [Float](repeating: -.infinity, count: slots)
        peak = [Float](repeating: -.infinity, count: slots)
        head = 0
    }

    init() { reset() }

    func push(momentary m: Double, shortTerm st: Double, peak p: Float, steps: Int) {
        guard momentary.count == slots else { reset(); return }
        for _ in 0..<max(1, steps) {
            momentary[head] = Float(m)
            shortTerm[head] = Float(st)
            peak[head] = p
            head = (head + 1) % slots
        }
    }
}

@Observable final class MeterModel {
    var left = LevelMeter.Channel()
    var right = LevelMeter.Channel()
    var loudness = LoudnessMeter.Values()
}

@Observable final class StereoModel {
    var values = StereoAnalyzer.Values()
    var points: [SIMD2<Float>] = []
    var gain: Float = 1
}

@Observable final class WaveformModel {
    var left: [Float] = []
    var right: [Float] = []
}

/// Runs the system-audio tap and all realtime analysis off the main thread,
/// then publishes to the per-block models: graphs at ~30 fps, numbers at ~10 fps.
@Observable
final class AnalysisEngine {
    enum State: Equatable {
        case stopped
        case running
        case failed(String)
    }

    private(set) var state: State = .stopped
    private(set) var sampleRate: Double = 48_000

    let spectrumModel = SpectrumModel()
    let spectrogramModel = SpectrogramModel()
    let radarModel = RadarModel()
    let meterModel = MeterModel()
    let stereoModel = StereoModel()
    let waveformModel = WaveformModel()

    @ObservationIgnored private let tap = SystemAudioTap()
    @ObservationIgnored private let fifo = StereoFIFO()
    @ObservationIgnored private let queue = DispatchQueue(label: "jp.nk7.HiResHunter.analysis", qos: .userInitiated)
    @ObservationIgnored private var timer: DispatchSourceTimer?

    // Analysis state, touched only on `queue`.
    @ObservationIgnored private var spectrum: SpectrumAnalyzer?
    @ObservationIgnored private var spectrogram = SpectrogramBuffer()
    @ObservationIgnored private var waterfall = SpectrogramBuffer(width: 512, height: 220, orientation: .horizontal)
    @ObservationIgnored private var levels: LevelMeter?
    @ObservationIgnored private var loudness: LoudnessMeter?
    @ObservationIgnored private var stereo: StereoAnalyzer?
    @ObservationIgnored private var peakHold: [Float] = []
    @ObservationIgnored private var bufL: [Float] = []
    @ObservationIgnored private var bufR: [Float] = []
    @ObservationIgnored private var tickCount = 0
    /// Highest true peak since the last radar slot (linear). Touched only on `queue`.
    @ObservationIgnored private var radarPeak: Float = 0
    /// Color space of the spectrogram image. Matching the display's own space lets
    /// Core Animation show it without a per-frame color conversion. Touched only on `queue`.
    @ObservationIgnored private var imageColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    @ObservationIgnored private var screenObserver: NSObjectProtocol?
    @ObservationIgnored private var rateListener: (AudioObjectID, AudioObjectPropertyListenerBlock)?
    /// How many views show each image. Building an image nobody shows costs a few % of CPU.
    @ObservationIgnored private let viewers = ViewerCount()

    enum ImageKind { case spectrogram, waterfall }

    /// Called by the views that show an image, on appear (+1) and disappear (-1).
    func setViewing(_ image: ImageKind, _ delta: Int) {
        viewers.add(image, delta)
    }

    init() {
        listenForOutputDeviceChanges()
        updateColorSpace()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.updateColorSpace() }
    }

    /// The tap is tied to the output device that was current when it started, so
    /// restart capture when the user switches output (e.g. AirPods ↔ built-in speakers).
    private func listenForOutputDeviceChanges() {
        for selector in [kAudioHardwarePropertyDefaultOutputDevice] {
            var address = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main) { [weak self] _, _ in
                self?.restartIfRunning()
            }
        }
    }

    /// Restart when the current output device changes its sample rate (Audio MIDI Setup,
    /// or a player that switches rates).
    private func watchSampleRate(of device: AudioObjectID) {
        unwatchSampleRate()
        guard device != kAudioObjectUnknown else { return }
        var address = Self.nominalRateAddress
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.restartIfRunning() }
        if AudioObjectAddPropertyListenerBlock(device, &address, .main, block) == noErr {
            rateListener = (device, block)
        }
    }

    private func unwatchSampleRate() {
        guard let listener = rateListener else { return }
        var address = Self.nominalRateAddress
        AudioObjectRemovePropertyListenerBlock(listener.0, &address, .main, listener.1)
        rateListener = nil
    }

    private static let nominalRateAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyNominalSampleRate,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )

    private func restartIfRunning() {
        guard state == .running else { return }
        stop()
        // Give Core Audio a moment to settle on the new device.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.start() }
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
        watchSampleRate(of: tap.outputDeviceID)
        // Keep roughly 6 Hz resolution at any rate: 8192 @ 48k, 16384 @ 96k, 32768 @ 192k.
        let fftSize = rate > 100_000 ? 32768 : rate > 50_000 ? 16384 : 8192
        queue.sync {
            spectrum = SpectrumAnalyzer(size: fftSize, sampleRate: rate)
            levels = LevelMeter(sampleRate: rate)
            loudness = LoudnessMeter(sampleRate: rate)
            stereo = StereoAnalyzer(sampleRate: rate)
            spectrogram.clear()
            waterfall.clear()
            peakHold = []
        }

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(16), leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
        sampleRate = rate
        state = .running
    }

    func stop() {
        unwatchSampleRate()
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
        radarModel.reset()
    }

    /// Switches the frequency axis of both spectrogram images (their history is cleared).
    func setFrequencyScale(_ scale: FrequencyScale) {
        queue.async { [self] in
            spectrogram.scale = scale
            waterfall.scale = scale
        }
    }

    // MARK: - Analysis queue

    private func tick() {
        guard let spectrum, let levels, let loudness, let stereo else { return }
        fifo.drain(into: &bufL, &bufR)
        guard !bufL.isEmpty else { return }

        levels.process(left: bufL, right: bufR)
        radarPeak = max(radarPeak, levels.left.truePeak, levels.right.truePeak)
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
        waterfall.add(column: mags, sampleRate: spectrum.sampleRate, fftSize: spectrum.size)

        // Analysis runs every ~16 ms. Graphs refresh every 2nd tick (~30 fps),
        // numeric readouts every 6th tick (~10 fps).
        tickCount += 1
        let publishGraphs = tickCount % 2 == 0
        let publishNumbers = tickCount % 6 == 0
        guard publishGraphs || publishNumbers else { return }

        let rate = spectrum.sampleRate
        let fftSize = spectrum.size
        let peak = peakHold
        let image = publishGraphs && viewers.isViewed(.spectrogram) ? makeImage(spectrogram) : nil
        let waterfallImage = publishGraphs && viewers.isViewed(.waterfall) ? makeImage(waterfall) : nil
        let points = stereo.points
        let gain = stereo.scopeGain
        let waveL = Array(bufL.suffix(2048)), waveR = Array(bufR.suffix(2048))
        let left = levels.left, right = levels.right
        let slotPeak = radarPeak > 0 ? 20 * log10(radarPeak) : -Float.infinity
        if publishNumbers { radarPeak = 0 }
        let loud = loudness.values
        let stereoValues = stereo.values

        DispatchQueue.main.async { [self] in
            if publishGraphs {
                spectrumModel.spectrum = mags
                spectrumModel.peak = peak
                if spectrumModel.sampleRate != rate { spectrumModel.sampleRate = rate }
                if spectrumModel.fftSize != fftSize { spectrumModel.fftSize = fftSize }
                if let image { spectrogramModel.image = image }
                if let waterfallImage { spectrogramModel.waterfall = waterfallImage }
                if spectrogramModel.sampleRate != rate { spectrogramModel.sampleRate = rate }
                stereoModel.points = points
                stereoModel.gain = gain
                waveformModel.left = waveL
                waveformModel.right = waveR
            }
            if publishNumbers {
                meterModel.left = left
                meterModel.right = right
                meterModel.loudness = loud
                // Numbers are published every ~100 ms: one radar slot each.
                radarModel.push(momentary: loud.momentary, shortTerm: loud.shortTerm, peak: slotPeak, steps: 1)
                radarModel.integrated = loud.integrated
                stereoModel.values = stereoValues
            }
        }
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

/// Thread-safe count of the views showing each image.
final class ViewerCount: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [AnalysisEngine.ImageKind: Int] = [:]

    func add(_ image: AnalysisEngine.ImageKind, _ delta: Int) {
        lock.withLock { counts[image, default: 0] = max(0, counts[image, default: 0] + delta) }
    }

    func isViewed(_ image: AnalysisEngine.ImageKind) -> Bool {
        lock.withLock { counts[image, default: 0] > 0 }
    }
}
