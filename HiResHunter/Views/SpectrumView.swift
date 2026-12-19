import SwiftUI

/// Log-frequency spectrum with peak hold.
struct SpectrumView: View {
    let snapshot: AnalysisSnapshot
    var floorDB: Float = -120

    private var nyquist: Double { snapshot.sampleRate / 2 }
    private let gridFrequencies: [Double] = [20, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 16000, 20000, 22050, 24000, 32000, 44100, 48000, 96000]

    var body: some View {
        Canvas { context, size in
            drawGrid(context, size)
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

    /// One point per horizontal pixel, taking the max of the bins that fall in it.
    private func path(_ mags: [Float], _ size: CGSize) -> Path {
        var p = Path()
        let binHz = snapshot.sampleRate / Double(snapshot.fftSize)
        let columns = max(1, Int(size.width))
        var lastBin = 1
        for x in 0...columns {
            let f = 20 * pow(nyquist / 20, Double(x) / Double(columns))
            let bin = min(mags.count - 1, max(1, Int(f / binHz)))
            var v = mags[bin]
            if bin > lastBin { for b in lastBin...bin { v = max(v, mags[b]) } }
            lastBin = bin + 1
            let point = CGPoint(x: CGFloat(x), y: y(v, size.height))
            if x == 0 { p.move(to: point) } else { p.addLine(to: point) }
        }
        return p
    }

    private func drawGrid(_ context: GraphicsContext, _ size: CGSize) {
        for db in stride(from: 0, through: Int(floorDB), by: -20) {
            let yy = y(Float(db), size.height)
            context.stroke(Path { $0.move(to: CGPoint(x: 0, y: yy)); $0.addLine(to: CGPoint(x: size.width, y: yy)) },
                           with: .color(Theme.grid))
            context.draw(Text("\(db)").font(.system(size: 9)).foregroundStyle(Theme.label),
                         at: CGPoint(x: 2, y: yy + 2), anchor: .topLeading)
        }
        for f in gridFrequencies where f <= nyquist {
            let xx = size.width * logPosition(f, max: nyquist)
            context.stroke(Path { $0.move(to: CGPoint(x: xx, y: 0)); $0.addLine(to: CGPoint(x: xx, y: size.height)) },
                           with: .color(Theme.grid))
            context.draw(Text(Format.hz(f)).font(.system(size: 9)).foregroundStyle(Theme.label),
                         at: CGPoint(x: xx + 2, y: size.height - 2), anchor: .bottomLeading)
        }
    }
}

/// Scrolling spectrogram, log-frequency vertical axis.
struct SpectrogramView: View {
    let snapshot: AnalysisSnapshot

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                if let image = snapshot.spectrogram {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.none)
                } else {
                    Color.black
                }
                let nyquist = snapshot.sampleRate / 2
                ForEach([100.0, 1000, 5000, 10000, 16000, 20000, 40000], id: \.self) { f in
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
