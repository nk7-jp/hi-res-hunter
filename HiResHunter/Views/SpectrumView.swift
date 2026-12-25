import AppKit
import SwiftUI

/// Spectrum with peak hold. Follows the shared frequency scale and zoom, shows the
/// frequency under the cursor, and zooms with a pinch (or ⌥ + scroll) and pans by dragging.
struct SpectrumView: View {
    let snapshot: AnalysisSnapshot
    var floorDB: Float = -120
    @Environment(ViewSettings.self) private var settings

    var body: some View {
        let axis = FrequencyAxis(scale: settings.scale, nyquist: snapshot.sampleRate / 2)
        let zoom = settings.zoom
        ZStack {
            // The grid depends only on the axis and zoom, so it is a separate view
            // that SwiftUI does not redraw on every frame.
            SpectrumGrid(axis: axis, zoom: zoom, floorDB: floorDB).equatable()
            curves(axis: axis, zoom: zoom)
            HoverOverlay(axis: axis, spectrum: snapshot.spectrum,
                         sampleRate: snapshot.sampleRate, fftSize: snapshot.fftSize)
        }
        .frequencyInteractions(axis: axis)
    }

    private func curves(axis: FrequencyAxis, zoom: ClosedRange<Double>) -> some View {
        Canvas { context, size in
            if !snapshot.spectrumPeak.isEmpty {
                context.stroke(path(snapshot.spectrumPeak, size, axis, zoom), with: .color(Theme.peak.opacity(0.7)), lineWidth: 1)
            }
            if !snapshot.spectrum.isEmpty {
                let line = path(snapshot.spectrum, size, axis, zoom)
                var fill = line
                fill.addLine(to: CGPoint(x: size.width, y: size.height))
                fill.addLine(to: CGPoint(x: 0, y: size.height))
                fill.closeSubpath()
                context.fill(fill, with: .linearGradient(
                    Gradient(colors: [Theme.accent.opacity(0.35), Theme.accent.opacity(0.02)]),
                    startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                context.stroke(line, with: .color(Theme.accent), lineWidth: 1.2)
            }
        }
    }

    private func y(_ db: Float, _ height: CGFloat) -> CGFloat {
        let t = (min(0, max(floorDB, db)) - floorDB) / -floorDB
        return height * CGFloat(1 - t)
    }

    /// One point per horizontal pixel. Where a pixel spans several bins it takes their max;
    /// where several pixels share a bin (low frequencies, or zoomed in) it interpolates.
    private func path(_ mags: [Float], _ size: CGSize, _ axis: FrequencyAxis, _ zoom: ClosedRange<Double>) -> Path {
        var p = Path()
        let binHz = snapshot.sampleRate / Double(snapshot.fftSize)
        let columns = max(1, Int(size.width))
        let last = mags.count - 1
        let span = zoom.upperBound - zoom.lowerBound
        func fractionalBin(_ x: Int) -> Double {
            axis.frequency(zoom.lowerBound + span * Double(x) / Double(columns)) / binHz
        }
        for x in 0...columns {
            let fb = min(Double(last), max(0, fractionalBin(x)))
            let next = min(Double(last), fractionalBin(x + 1))
            var v: Float
            if next - fb > 1 {
                let lo = Int(fb), hi = min(last, Int(next))
                v = mags[lo]
                for b in lo...hi { v = max(v, mags[b]) }
            } else {
                let lo = Int(fb), hi = min(last, lo + 1)
                let t = Float(fb - Double(lo))
                v = mags[lo] + (mags[hi] - mags[lo]) * t
            }
            let point = CGPoint(x: CGFloat(x), y: y(v, size.height))
            if x == 0 { p.move(to: point) } else { p.addLine(to: point) }
        }
        return p
    }
}

/// Static dB / frequency grid behind the spectrum.
struct SpectrumGrid: View, Equatable {
    let axis: FrequencyAxis
    let zoom: ClosedRange<Double>
    let floorDB: Float

    var body: some View {
        Canvas { context, size in drawGrid(context, size) }
    }

    private func y(_ db: Float, _ height: CGFloat) -> CGFloat {
        let t = (min(0, max(floorDB, db)) - floorDB) / -floorDB
        return height * CGFloat(1 - t)
    }

    private func drawGrid(_ context: GraphicsContext, _ size: CGSize) {
        for db in stride(from: 0, through: Int(floorDB), by: floorDB < -150 ? -40 : floorDB > -70 ? -10 : -20) {
            let yy = y(Float(db), size.height)
            context.stroke(Path { $0.move(to: CGPoint(x: 0, y: yy)); $0.addLine(to: CGPoint(x: size.width, y: yy)) },
                           with: .color(Theme.grid))
            // The bottom label sits above its line so it is not cut off.
            let atBottom = yy > size.height - 12
            context.draw(Text("\(db)").font(.system(size: 9)).foregroundStyle(Theme.label),
                         at: CGPoint(x: 2, y: atBottom ? yy - 2 : yy + 2), anchor: atBottom ? .bottomLeading : .topLeading)
        }
        let span = zoom.upperBound - zoom.lowerBound
        var lastLabelX = -CGFloat.infinity
        for f in frequencyTicks(axis: axis, zoom: zoom) {
            let u = (axis.position(f) - zoom.lowerBound) / span
            guard u >= 0, u <= 1 else { continue }
            let xx = size.width * u
            context.stroke(Path { $0.move(to: CGPoint(x: xx, y: 0)); $0.addLine(to: CGPoint(x: xx, y: size.height)) },
                           with: .color(Theme.grid))
            guard xx - lastLabelX >= 36 else { continue }
            lastLabelX = xx
            let nearEdge = size.width - xx < 28
            context.draw(Text(Format.hz(f)).font(.system(size: 9)).foregroundStyle(Theme.label),
                         at: CGPoint(x: nearEdge ? xx - 2 : xx + 2, y: size.height - 2),
                         anchor: nearEdge ? .bottomTrailing : .bottomLeading)
        }
    }
}

/// Tick frequencies for the visible range: the axis's own grid, refined when zoomed in.
func frequencyTicks(axis: FrequencyAxis, zoom: ClosedRange<Double>) -> [Double] {
    let lo = axis.frequency(zoom.lowerBound), hi = axis.frequency(zoom.upperBound)
    let span = hi - lo
    guard zoom != 0...1, span > 0 else { return axis.gridFrequencies }
    if axis.scale == .log && hi / max(lo, 1) > 8 { return axis.gridFrequencies }
    // 1-2-5 steps giving roughly 8 ticks.
    let raw = span / 8
    let mag = pow(10, floor(log10(raw)))
    let step = [1.0, 2, 5, 10].map { $0 * mag }.first { $0 >= raw } ?? raw
    return Array(stride(from: (lo / step).rounded(.up) * step, through: hi, by: step))
}

/// Crosshair and readout for the frequency under the cursor (shared across linked views).
struct HoverOverlay: View {
    let axis: FrequencyAxis
    let spectrum: [Float]
    let sampleRate: Double
    let fftSize: Int
    @Environment(ViewSettings.self) private var settings

    var body: some View {
        GeometryReader { geo in
            if let f = settings.hoverFrequency {
                let u = settings.visible(f, axis: axis)
                if u >= 0, u <= 1 {
                    let x = geo.size.width * u
                    Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: geo.size.height)) }
                        .stroke(Color.white.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    readout(f)
                        .position(x: min(max(x, 80), max(80, geo.size.width - 80)), y: 14)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func readout(_ f: Double) -> some View {
        let binHz = sampleRate / Double(max(fftSize, 1))
        let bin = Int((f / binHz).rounded())
        let db: Float? = bin >= 0 && bin < spectrum.count ? spectrum[bin] : nil
        let hz = f >= 1000 ? String(format: "%.2f kHz", f / 1000) : String(format: "%.1f Hz", f)
        let level = db.map { Format.dB($0) + " dB" } ?? ""
        return Text("\(hz)  \(level)  \(NoteName.of(f))")
            .font(.system(size: 10, design: .monospaced))
            .foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Color.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 4))
            .fixedSize()
    }
}

extension View {
    /// Hover readout, pinch / ⌥-scroll zoom, drag to pan, double-click to reset — for a
    /// view whose x axis is frequency.
    func frequencyInteractions(axis: FrequencyAxis) -> some View {
        modifier(FrequencyInteractions(axis: axis))
    }
}

private struct FrequencyInteractions: ViewModifier {
    let axis: FrequencyAxis
    @Environment(ViewSettings.self) private var settings
    @Environment(\.interactiveFrequencyViews) private var interactive
    @State private var lastMagnification: CGFloat = 1
    @State private var lastDrag: CGFloat = 0
    @State private var width: CGFloat = 1
    @State private var hoverX: CGFloat = 0

    @ViewBuilder func body(content: Content) -> some View {
        if interactive { interactiveBody(content) } else { content }
    }

    private func interactiveBody(_ content: Content) -> some View {
        content
            .background(GeometryReader { g in
                Color.clear
                    .onAppear { width = g.size.width }
                    .onChange(of: g.size) { _, new in width = new.width }
            })
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case let .active(p):
                    hoverX = p.x
                    settings.hoverFrequency = settings.frequency(atVisible: Double(p.x / max(width, 1)), axis: axis)
                case .ended:
                    settings.hoverFrequency = nil
                }
            }
            .gesture(
                MagnifyGesture()
                    .onChanged { value in
                        let factor = value.magnification / lastMagnification
                        lastMagnification = value.magnification
                        settings.zoom(by: Double(factor), anchor: Double(hoverX / max(width, 1)))
                    }
                    .onEnded { _ in lastMagnification = 1 }
            )
            .simultaneousGesture(
                DragGesture(minimumDistance: 3)
                    .onChanged { value in
                        let dx = value.translation.width - lastDrag
                        lastDrag = value.translation.width
                        settings.pan(by: Double(dx / max(width, 1)))
                    }
                    .onEnded { _ in lastDrag = 0 }
            )
            .onTapGesture(count: 2) { settings.resetZoom() }
            .background(ScrollZoomCatcher { delta in
                settings.zoom(by: delta > 0 ? 1.15 : 1 / 1.15, anchor: Double(hoverX / max(width, 1)))
            })
    }
}

/// Catches ⌥ + scroll-wheel over a view (SwiftUI has no scroll-wheel gesture on macOS).
private struct ScrollZoomCatcher: NSViewRepresentable {
    let onZoom: (CGFloat) -> Void

    func makeNSView(context: Context) -> CatcherView {
        let v = CatcherView()
        v.onZoom = onZoom
        return v
    }

    func updateNSView(_ v: CatcherView, context: Context) { v.onZoom = onZoom }

    final class CatcherView: NSView {
        var onZoom: ((CGFloat) -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      event.modifierFlags.contains(.option) else { return event }
                let p = self.convert(event.locationInWindow, from: nil)
                guard self.bounds.contains(p), event.scrollingDeltaY != 0 else { return event }
                self.onZoom?(event.scrollingDeltaY)
                return nil
            }
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}

/// Scrolling spectrogram, frequency on the vertical axis.
struct SpectrogramView: View {
    let snapshot: AnalysisSnapshot
    @Environment(ViewSettings.self) private var settings

    var body: some View {
        let axis = FrequencyAxis(scale: settings.scale, nyquist: snapshot.sampleRate / 2)
        let zoom = settings.zoom
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                SpectrogramLayer(image: crop(snapshot.spectrogram, zoom: zoom, vertical: true))
                ForEach(frequencyTicks(axis: axis, zoom: zoom), id: \.self) { f in
                    let u = (axis.position(f) - zoom.lowerBound) / (zoom.upperBound - zoom.lowerBound)
                    if u > 0.03, u < 0.97 {
                        Text(Format.hz(f))
                            .font(.system(size: 9))
                            .foregroundStyle(.white.opacity(0.7))
                            .position(x: 16, y: geo.size.height * (1 - u))
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}

/// Waterfall: frequency on the horizontal axis (shared with the spectrum above it),
/// newest at the top, time flowing down.
struct WaterfallView: View {
    let image: CGImage?
    let sampleRate: Double
    @Environment(ViewSettings.self) private var settings

    var body: some View {
        let axis = FrequencyAxis(scale: settings.scale, nyquist: sampleRate / 2)
        ZStack {
            SpectrogramLayer(image: crop(image, zoom: settings.zoom, vertical: false))
            HoverOverlay(axis: axis, spectrum: [], sampleRate: sampleRate, fftSize: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .frequencyInteractions(axis: axis)
    }
}

/// Crops a spectrogram image to the zoomed part of the frequency axis (no pixel copy).
func crop(_ image: CGImage?, zoom: ClosedRange<Double>, vertical: Bool) -> CGImage? {
    guard let image, zoom != 0...1 else { return image }
    if vertical {
        let h = Double(image.height)
        let top = (1 - zoom.upperBound) * h, bottom = (1 - zoom.lowerBound) * h
        return image.cropping(to: CGRect(x: 0, y: top.rounded(.down), width: Double(image.width),
                                         height: max(1, (bottom - top).rounded(.up))))
    } else {
        let w = Double(image.width)
        let left = zoom.lowerBound * w, right = zoom.upperBound * w
        return image.cropping(to: CGRect(x: left.rounded(.down), y: 0, width: max(1, (right - left).rounded(.up)),
                                         height: Double(image.height)))
    }
}

/// Shows a spectrogram through a CALayer so scaling and color matching happen in
/// Core Animation on the GPU, instead of SwiftUI converting a new image every frame.
struct SpectrogramLayer: NSViewRepresentable {
    let image: CGImage?

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        let layer = CALayer()
        layer.backgroundColor = NSColor.black.cgColor
        layer.contentsGravity = .resize
        layer.magnificationFilter = .nearest
        layer.minificationFilter = .linear
        layer.actions = ["contents": NSNull()] // no implicit cross-fade between frames
        view.layer = layer
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        view.layer?.contents = image
    }
}
