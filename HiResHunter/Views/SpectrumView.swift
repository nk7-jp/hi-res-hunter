import AppKit
import SwiftUI

/// Log-frequency spectrum with peak hold.
struct SpectrumView: View {
    let snapshot: AnalysisSnapshot
    var floorDB: Float = -120

    private var nyquist: Double { snapshot.sampleRate / 2 }
    var body: some View {
        ZStack {
            // The grid only depends on the sample rate, so it is a separate view
            // that SwiftUI does not redraw on every frame.
            SpectrumGrid(nyquist: nyquist, floorDB: floorDB).equatable()
            curves
        }
    }

    private var curves: some View {
        Canvas { context, size in
            if !snapshot.spectrumPeak.isEmpty {
                context.stroke(path(snapshot.spectrumPeak, size), with: .color(Theme.peak.opacity(0.7)), lineWidth: 1)
            }
            if !snapshot.spectrum.isEmpty {
                var fill = path(snapshot.spectrum, size)
                fill.addLine(to: CGPoint(x: size.width, y: size.height))
                fill.addLine(to: CGPoint(x: 0, y: size.height))
                fill.closeSubpath()
                context.fill(fill, with: .linearGradient(
                    Gradient(colors: [Theme.accent.opacity(0.35), Theme.accent.opacity(0.02)]),
                    startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                context.stroke(path(snapshot.spectrum, size), with: .color(Theme.accent), lineWidth: 1.2)
            }
        }
    }

    private func y(_ db: Float, _ height: CGFloat) -> CGFloat {
        let t = (min(0, max(floorDB, db)) - floorDB) / -floorDB
        return height * CGFloat(1 - t)
    }

    /// One point per horizontal pixel. Where a pixel spans several bins it takes their max;
    /// at low frequencies, where several pixels share a bin, it interpolates between bins.
    private func path(_ mags: [Float], _ size: CGSize) -> Path {
        var p = Path()
        let binHz = snapshot.sampleRate / Double(snapshot.fftSize)
        let columns = max(1, Int(size.width))
        let last = mags.count - 1
        func fractionalBin(_ x: Int) -> Double {
            20 * pow(nyquist / 20, Double(x) / Double(columns)) / binHz
        }
        for x in 0...columns {
            let fb = min(Double(last), max(1, fractionalBin(x)))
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
    let nyquist: Double
    let floorDB: Float
    private let gridFrequencies: [Double] = [20, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000, 40000, 80000]

    static func == (a: SpectrumGrid, b: SpectrumGrid) -> Bool {
        a.nyquist == b.nyquist && a.floorDB == b.floorDB
    }

    var body: some View {
        Canvas { context, size in drawGrid(context, size) }
    }

    private func y(_ db: Float, _ height: CGFloat) -> CGFloat {
        let t = (min(0, max(floorDB, db)) - floorDB) / -floorDB
        return height * CGFloat(1 - t)
    }

    private func drawGrid(_ context: GraphicsContext, _ size: CGSize) {
        for db in stride(from: 0, through: Int(floorDB), by: -20) {
            let yy = y(Float(db), size.height)
            context.stroke(Path { $0.move(to: CGPoint(x: 0, y: yy)); $0.addLine(to: CGPoint(x: size.width, y: yy)) },
                           with: .color(Theme.grid))
            context.draw(Text("\(db)").font(.system(size: 9)).foregroundStyle(Theme.label),
                         at: CGPoint(x: 2, y: yy + 2), anchor: .topLeading)
        }
        var lastLabelX = -CGFloat.infinity
        for f in gridFrequencies where f <= nyquist {
            let xx = size.width * logPosition(f, max: nyquist)
            context.stroke(Path { $0.move(to: CGPoint(x: xx, y: 0)); $0.addLine(to: CGPoint(x: xx, y: size.height)) },
                           with: .color(Theme.grid))
            // Skip labels that would collide with the previous one or run off the right edge.
            guard xx - lastLabelX >= 36 else { continue }
            lastLabelX = xx
            // Near the right edge, put the label on the left side of its line.
            let nearEdge = size.width - xx < 28
            context.draw(Text(Format.hz(f)).font(.system(size: 9)).foregroundStyle(Theme.label),
                         at: CGPoint(x: nearEdge ? xx - 2 : xx + 2, y: size.height - 2),
                         anchor: nearEdge ? .bottomTrailing : .bottomLeading)
        }
    }
}

/// Scrolling spectrogram, log-frequency vertical axis.
struct SpectrogramView: View {
    let snapshot: AnalysisSnapshot

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                SpectrogramLayer(image: snapshot.spectrogram)
                let nyquist = snapshot.sampleRate / 2
                ForEach([100.0, 1000, 5000, 10000, 20000, 40000], id: \.self) { f in
                    if f < nyquist {
                        Text(Format.hz(f))
                            .font(.system(size: 9))
                            .foregroundStyle(.white.opacity(0.7))
                            .position(x: 16, y: geo.size.height * (1 - logPosition(f, max: nyquist)))
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}

/// Shows the spectrogram through a CALayer so scaling and color matching happen in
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
