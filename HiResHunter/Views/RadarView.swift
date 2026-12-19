import SwiftUI

/// Loudness radar: time runs clockwise from 12 o'clock, distance from the centre is loudness.
/// Short-term loudness (3 s) is drawn as filled wedges, momentary (400 ms) as a thin line.
struct RadarCanvas: View {
    let momentary: [Float]
    let shortTerm: [Float]
    /// Slot that will be written next (realtime), or nil for a finished file.
    let head: Int?
    let integrated: Double
    var target: Double = -14
    var caption: String = ""

    static let minLUFS: Float = -50
    static let maxLUFS: Float = 0

    var body: some View {
        Canvas { context, size in
            let side = min(size.width, size.height)
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let R = side / 2 - 14
            let inner = R * 0.18
            func radius(_ l: Float) -> CGFloat {
                guard l.isFinite else { return inner }
                let t = (min(Self.maxLUFS, max(Self.minLUFS, l)) - Self.minLUFS) / (Self.maxLUFS - Self.minLUFS)
                return inner + CGFloat(t) * (R - inner)
            }
            let n = max(shortTerm.count, 1)
            func angle(_ i: Int) -> CGFloat { -.pi / 2 + 2 * .pi * CGFloat(i) / CGFloat(n) }

            // Rings
            for l in [-40, -30, -23, -18, -14, -9, 0] {
                let r = radius(Float(l))
                let isTarget = Double(l) == target
                context.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)),
                               with: .color(isTarget ? Theme.accent.opacity(0.6) : Theme.grid),
                               lineWidth: isTarget ? 1.5 : 1)
                context.draw(Text("\(l)").font(.system(size: 8)).foregroundStyle(isTarget ? Theme.accent : Theme.label),
                             at: CGPoint(x: c.x + 2, y: c.y - r - 1), anchor: .bottomLeading)
            }

            // Short-term wedges, coloured against the target.
            for i in 0..<shortTerm.count {
                let l = shortTerm[i]
                guard l.isFinite, l > Self.minLUFS else { continue }
                let r = radius(l)
                var wedge = Path()
                wedge.move(to: c)
                wedge.addArc(center: c, radius: r, startAngle: .radians(Double(angle(i))),
                             endAngle: .radians(Double(angle(i + 1)) + 0.002), clockwise: false)
                wedge.closeSubpath()
                let diff = Double(l) - target
                let color: Color = diff > 3 ? Theme.warning : diff > -1 ? Theme.peak : Theme.accent
                // Older slots fade (realtime only).
                var alpha = 0.55
                if let head {
                    let age = (head - i + n) % n
                    alpha = 0.2 + 0.5 * (1 - Double(age) / Double(n))
                }
                context.fill(wedge, with: .color(color.opacity(alpha)))
            }

            // Momentary line.
            var line = Path()
            var started = false
            for i in 0..<momentary.count {
                let l = momentary[i]
                if let head, i == head { started = false } // break the line at the sweep
                guard l.isFinite, l > Self.minLUFS else { started = false; continue }
                let a = angle(i), r = radius(l)
                let p = CGPoint(x: c.x + cos(a) * r, y: c.y + sin(a) * r)
                if started { line.addLine(to: p) } else { line.move(to: p); started = true }
            }
            context.stroke(line, with: .color(Color.white.opacity(0.75)), lineWidth: 1)

            // Sweep hand.
            if let head {
                let a = angle(head)
                context.stroke(Path { $0.move(to: c); $0.addLine(to: CGPoint(x: c.x + cos(a) * R, y: c.y + sin(a) * R)) },
                               with: .color(Color.white.opacity(0.6)), lineWidth: 1)
            }

            // Centre readout.
            context.fill(Path(ellipseIn: CGRect(x: c.x - inner, y: c.y - inner, width: 2 * inner, height: 2 * inner)),
                         with: .color(Theme.panel))
            context.draw(Text(Format.dB(integrated)).font(.system(size: max(10, inner * 0.55), weight: .semibold, design: .monospaced))
                            .foregroundStyle(Theme.accent),
                         at: CGPoint(x: c.x, y: c.y - 2))
            context.draw(Text("LUFS I").font(.system(size: 8)).foregroundStyle(Theme.label),
                         at: CGPoint(x: c.x, y: c.y + inner * 0.45))
            if !caption.isEmpty {
                context.draw(Text(caption).font(.system(size: 9)).foregroundStyle(Theme.label),
                             at: CGPoint(x: 2, y: size.height - 2), anchor: .bottomLeading)
            }
            context.draw(Text("■ ショートターム  ─ モーメンタリ").font(.system(size: 9)).foregroundStyle(Theme.label),
                         at: CGPoint(x: size.width - 2, y: size.height - 2), anchor: .bottomTrailing)
        }
    }
}

/// Realtime radar block with a revolution-length menu.
struct RadarBlock: View {
    let model: RadarModel

    var body: some View {
        RadarCanvas(momentary: model.momentary, shortTerm: model.shortTerm, head: model.head,
                    integrated: model.integrated, caption: "1周 \(model.revolution / 60) 分")
            .contextMenu {
                ForEach(RadarModel.revolutionSeconds, id: \.self) { s in
                    Button("1周 \(s / 60) 分") { model.revolution = s }
                }
                Button("消去") { model.reset() }
            }
    }
}
