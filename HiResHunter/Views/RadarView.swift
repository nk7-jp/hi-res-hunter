import SwiftUI

/// Loudness history drawn around a circle, after MusicScope's History view.
///
/// Time runs clockwise from 12 o'clock. Three lines share one dB scale: the peak level (green,
/// red where it reaches full scale), the short-term loudness (orange) and the PLR (peak minus
/// momentary loudness), drawn at minus its value so that it sits between the rings like the other two.
struct RadarCanvas: View {
    let peak: [Float]          // dBFS per slot
    let shortTerm: [Float]     // LUFS per slot
    let momentary: [Float]     // LUFS per slot
    /// Slot that will be written next (realtime), or nil for a finished file.
    let head: Int?
    /// Length of one slot in seconds.
    let slotSeconds: Double
    let integrated: Double
    var caption: String = ""
    var showPLR = true
    var showMomentary = false

    @State private var hoverAngle: Double?   // 0…1 clockwise from 12 o'clock

    /// Ring values from the centre outwards. The spacing is not linear, so loud music,
    /// where the differences matter, gets most of the radius.
    /// The level at the centre: -60 (default), -40 or -24. A higher centre spreads loud music wider.
    var center = -60
    static let centers = [-60, -40, -24]
    private static let ringSets: [Int: (rings: [Float], positions: [CGFloat])] = [
        -60: ([-60, -40, -24, -12, -6, 0, 3], [0.16, 0.34, 0.55, 0.73, 0.84, 0.95, 1.0]),
        -40: ([-40, -30, -20, -12, -6, 0, 3], [0.16, 0.32, 0.5, 0.68, 0.82, 0.95, 1.0]),
        -24: ([-24, -18, -12, -8, -4, 0, 3], [0.16, 0.32, 0.5, 0.68, 0.82, 0.95, 1.0]),
    ]
    private var ringSet: (rings: [Float], positions: [CGFloat]) { Self.ringSets[center] ?? Self.ringSets[-60]! }
    var rings: [Float] { ringSet.rings }
    private var ringPositions: [CGFloat] { ringSet.positions }

    static let peakColor = Color(red: 0.35, green: 0.8, blue: 0.3)
    static let loudnessColor = Color(red: 1.0, green: 0.62, blue: 0.2)
    static let plrColor = Color(red: 0.45, green: 0.82, blue: 1.0)

    /// 0…1 of the radius for a level, piecewise linear between the rings.
    func position(_ db: Float) -> CGFloat {
        let set = ringSet, rings = set.rings, ringPositions = set.positions
        guard db.isFinite else { return ringPositions[0] * 0.5 }
        if db <= rings[0] { return ringPositions[0] * max(0, 1 + CGFloat(db - rings[0]) / 40) }
        for i in 1..<rings.count where db <= rings[i] {
            let t = CGFloat((db - rings[i - 1]) / (rings[i] - rings[i - 1]))
            return ringPositions[i - 1] + t * (ringPositions[i] - ringPositions[i - 1])
        }
        return 1
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let R = min(size.width, size.height) / 2 - 12
            Canvas { context, _ in draw(&context, size: size, c: c, R: R) }
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let p):
                        let dx = p.x - c.x, dy = p.y - c.y
                        guard hypot(dx, dy) <= R + 8 else { hoverAngle = nil; return }
                        // atan2 from 12 o'clock, clockwise.
                        var a = atan2(dx, -dy) / (2 * .pi)
                        if a < 0 { a += 1 }
                        hoverAngle = a
                    case .ended:
                        hoverAngle = nil
                    }
                }
        }
    }

    private var count: Int { max(shortTerm.count, peak.count, 1) }

    private func value(_ a: [Float], _ i: Int) -> Float { i < a.count ? a[i] : -.infinity }

    /// Peak minus momentary loudness, as MusicScope draws it: it follows a sudden level change at once.
    private func plr(_ i: Int) -> Float {
        let p = value(peak, i), s = value(momentary, i)
        guard p.isFinite, s.isFinite, s > -70 else { return -.infinity }
        return p - s
    }

    private func draw(_ context: inout GraphicsContext, size: CGSize, c: CGPoint, R: CGFloat) {
        let n = count
        func angle(_ i: Int) -> CGFloat { -.pi / 2 + 2 * .pi * CGFloat(i) / CGFloat(n) }
        func point(_ i: Int, _ db: Float) -> CGPoint {
            let a = angle(i), r = position(db) * R
            return CGPoint(x: c.x + cos(a) * r, y: c.y + sin(a) * r)
        }
        func circle(_ r: CGFloat) -> Path { Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)) }

        // Rings: 0 and +3 in red, the rest grey. Labels sit on the vertical axis.
        for l in rings {
            let r = position(l) * R
            let hot = l >= 0
            context.stroke(circle(r), with: .color(hot ? Theme.warning.opacity(0.55) : Color.white.opacity(0.16)),
                           lineWidth: hot ? 1.2 : 1)
            if (l != 3 || R > 90) && l != rings[0] {
                context.draw(Text("\(Int(l))").font(.system(size: 8, design: .monospaced))
                                .foregroundStyle(hot ? Theme.warning : Theme.label),
                             at: CGPoint(x: c.x, y: c.y - r), anchor: .center)
            }
        }

        // Lines. A gap in the data, or the realtime sweep, breaks the line. Segments are gathered
        // into one path per colour and age step, so a 10-minute revolution is still a handful of strokes.
        func polyline(_ values: (Int) -> Float, hot: (Float) -> Bool, color: Color, hotColor: Color, width: CGFloat) {
            let ageSteps = head == nil ? 1 : 5
            var paths = [[Path]](repeating: [Path(), Path()], count: ageSteps)
            var prev: CGPoint?
            for i in 0..<n {
                if let head, i == head { prev = nil; continue }
                let v = values(i)
                guard v.isFinite, v > rings[0] - 20 else { prev = nil; continue }
                let p = point(i, v)
                if let q = prev {
                    var step = 0
                    if let head { step = min(ageSteps - 1, (head - i + n) % n * ageSteps / n) }
                    let h = hot(v) ? 1 : 0
                    paths[step][h].move(to: q)
                    paths[step][h].addLine(to: p)
                }
                prev = p
            }
            for step in 0..<ageSteps {
                // Older slots fade.
                let alpha = 1 - 0.6 * Double(step) / Double(max(1, ageSteps - 1))
                context.stroke(paths[step][0], with: .color(color.opacity(alpha)), lineWidth: width)
                context.stroke(paths[step][1], with: .color(hotColor.opacity(alpha)), lineWidth: width)
            }
        }
        if showMomentary {
            polyline({ value(momentary, $0) }, hot: { _ in false }, color: Color.white.opacity(0.35), hotColor: .clear, width: 0.8)
        }
        polyline({ value(peak, $0) }, hot: { $0 >= -0.1 }, color: Self.peakColor, hotColor: Theme.warning, width: 1)
        polyline({ value(shortTerm, $0) }, hot: { _ in false }, color: Self.loudnessColor, hotColor: .clear, width: 1.2)
        if showPLR {
            polyline({ -plr($0) }, hot: { _ in false }, color: Self.plrColor, hotColor: .clear, width: 1)
        }

        // Realtime sweep.
        if let head {
            let a = angle(head)
            context.stroke(Path { $0.move(to: c); $0.addLine(to: CGPoint(x: c.x + cos(a) * R, y: c.y + sin(a) * R)) },
                           with: .color(Color.white.opacity(0.5)), lineWidth: 1)
        }

        // Centre: integrated loudness.
        let inner = ringPositions[0] * R * 0.7
        context.fill(circle(inner), with: .color(Theme.panel))
        if R > 50 {
            context.draw(Text(Format.dB(integrated)).font(.system(size: max(9, inner * 0.55), weight: .semibold, design: .monospaced))
                            .foregroundStyle(Self.loudnessColor),
                         at: CGPoint(x: c.x, y: c.y))
            if inner > 16 {
                context.draw(Text("LUFS I").font(.system(size: 7)).foregroundStyle(Theme.label),
                             at: CGPoint(x: c.x, y: c.y + inner * 0.6))
            }
        }

        let r60 = position(rings[0]) * R
        context.draw(Text("\(Int(rings[0]))").font(.system(size: 8, design: .monospaced)).foregroundStyle(Theme.label),
                     at: CGPoint(x: c.x, y: c.y - r60), anchor: .center)

        // Legend
        let legend = Text("━ ").foregroundStyle(Self.peakColor) + Text("ピーク  ").foregroundStyle(Theme.label)
            + Text("━ ").foregroundStyle(Self.loudnessColor) + Text("ショートターム").foregroundStyle(Theme.label)
            + (showPLR ? Text("  ━ ").foregroundStyle(Self.plrColor) + Text("PLR").foregroundStyle(Theme.label) : Text(""))
        context.draw(legend.font(.system(size: 9)), at: CGPoint(x: size.width - 2, y: size.height - 2), anchor: .bottomTrailing)
        if !caption.isEmpty {
            context.draw(Text(caption).font(.system(size: 9)).foregroundStyle(Theme.label),
                         at: CGPoint(x: 2, y: 2), anchor: .topLeading)
        }

        // Cursor: a needle at the hovered time and the values there.
        if let hoverAngle {
            let i = min(n - 1, Int(hoverAngle * Double(n)))
            let a = angle(i)
            context.stroke(Path { $0.move(to: c); $0.addLine(to: CGPoint(x: c.x + cos(a) * R, y: c.y + sin(a) * R)) },
                           with: .color(Color.white.opacity(0.7)), lineWidth: 1)
            let time: String
            if let head {
                let ago = Double((head - i + n) % n) * slotSeconds
                time = "-" + Self.clock(ago)
            } else {
                time = Self.clock(Double(i) * slotSeconds)
            }
            let lines = Text(time + "\n").foregroundStyle(Theme.value)
                + Text("ピーク " + Format.dB(value(peak, i)) + "\n").foregroundStyle(Self.peakColor)
                + Text("S " + Format.dB(value(shortTerm, i)) + "\n").foregroundStyle(Self.loudnessColor)
                + Text("PLR " + Format.dB(plr(i))).foregroundStyle(Self.plrColor)
            context.draw(lines.font(.system(size: 9, design: .monospaced)),
                         at: CGPoint(x: size.width - 2, y: 2), anchor: .topTrailing)
        }
    }

    static func clock(_ seconds: Double) -> String {
        let s = Int(seconds.rounded(.down))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Realtime radar block with a revolution-length menu.
struct RadarBlock: View {
    let model: RadarModel
    @AppStorage("radarShowPLR") private var showPLR = true
    @AppStorage("radarShowMomentary") private var showMomentary = false
    @AppStorage("jp.nk7.HiResHunter.radarCenter") private var center = -60

    var body: some View {
        RadarCanvas(peak: model.peak, shortTerm: model.shortTerm, momentary: model.momentary,
                    head: model.head, slotSeconds: 0.1, integrated: model.integrated,
                    caption: "1周 \(model.revolution / 60) 分", showPLR: showPLR, showMomentary: showMomentary,
                    center: RadarCanvas.centers.contains(center) ? center : -60)
            .overlay(alignment: .topTrailing) {
                TextToggles(choices: RadarCanvas.centers.map { ($0, "中心 \($0)") }, selection: $center,
                            help: "円の中心の値。-40 や -24 にすると、大きい音の差が広がって見やすくなる")
            }
            .contextMenu {
                ForEach(RadarModel.revolutionSeconds, id: \.self) { s in
                    Button("1周 \(s / 60) 分") { model.revolution = s }
                }
                Divider()
                Toggle("PLR の線", isOn: $showPLR)
                Toggle("モーメンタリの線", isOn: $showMomentary)
                Divider()
                Button("消去") { model.reset() }
            }
    }
}
