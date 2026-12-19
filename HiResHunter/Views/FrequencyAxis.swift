import Foundation
import Observation

enum FrequencyScale: String, CaseIterable, Codable {
    case log, linear

    var label: String { self == .log ? "対数" : "リニア" }
}

/// Maps frequency ⇄ a normalized position 0…1 across the full axis (20 Hz or 0 Hz … Nyquist).
struct FrequencyAxis: Equatable {
    var scale: FrequencyScale
    var nyquist: Double
    static let logMin = 20.0

    func position(_ f: Double) -> Double {
        switch scale {
        case .log:
            guard f > 0 else { return 0 }
            return log(f / Self.logMin) / log(nyquist / Self.logMin)
        case .linear:
            return f / nyquist
        }
    }

    func frequency(_ t: Double) -> Double {
        switch scale {
        case .log: return Self.logMin * pow(nyquist / Self.logMin, t)
        case .linear: return t * nyquist
        }
    }

    /// Grid frequencies suited to the scale.
    var gridFrequencies: [Double] {
        switch scale {
        case .log:
            return [20, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000, 40000, 80000].filter { $0 <= nyquist }
        case .linear:
            let step: Double = nyquist > 50_000 ? 10_000 : nyquist > 30_000 ? 5_000 : 2_000
            return Array(stride(from: step, to: nyquist, by: step))
        }
    }
}

/// Settings shared by every frequency view, so they stay linked: the scale,
/// the visible (zoomed) part of the axis, and the frequency under the cursor.
@Observable
final class ViewSettings {
    var scale: FrequencyScale {
        didSet { UserDefaults.standard.set(scale.rawValue, forKey: "jp.nk7.HiResHunter.freqScale"); zoom = 0...1 }
    }
    /// Visible part of the axis, as normalized positions.
    var zoom: ClosedRange<Double> = 0...1
    /// Frequency under the mouse in any linked view, or nil.
    var hoverFrequency: Double?

    init() {
        scale = FrequencyScale(rawValue: UserDefaults.standard.string(forKey: "jp.nk7.HiResHunter.freqScale") ?? "") ?? .log
    }

    var isZoomed: Bool { zoom != 0...1 }

    /// Visible fraction u (0…1 across the view) → frequency.
    func frequency(atVisible u: Double, axis: FrequencyAxis) -> Double {
        axis.frequency(zoom.lowerBound + u * (zoom.upperBound - zoom.lowerBound))
    }

    /// Frequency → visible fraction (may be outside 0…1 when zoomed).
    func visible(_ f: Double, axis: FrequencyAxis) -> Double {
        (axis.position(f) - zoom.lowerBound) / (zoom.upperBound - zoom.lowerBound)
    }

    /// Zooms by `factor` (>1 zooms in) keeping the point at visible fraction `anchor` fixed.
    func zoom(by factor: Double, anchor: Double) {
        let width = zoom.upperBound - zoom.lowerBound
        let newWidth = min(1, max(0.01, width / factor))
        let center = zoom.lowerBound + anchor * width
        var lo = center - anchor * newWidth
        lo = min(max(0, lo), 1 - newWidth)
        zoom = lo...(lo + newWidth)
    }

    /// Pans by a fraction of the visible width.
    func pan(by fraction: Double) {
        let width = zoom.upperBound - zoom.lowerBound
        let lo = min(max(0, zoom.lowerBound - fraction * width), 1 - width)
        zoom = lo...(lo + width)
    }

    func resetZoom() { zoom = 0...1 }
}

enum NoteName {
    private static let names = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]

    /// "A4 +3¢" style name for a frequency (A4 = 440 Hz).
    static func of(_ f: Double) -> String {
        guard f > 8 else { return "" }
        let midi = 69 + 12 * log2(f / 440)
        let nearest = Int(midi.rounded())
        let cents = Int(((midi - Double(nearest)) * 100).rounded())
        let name = names[((nearest % 12) + 12) % 12] + "\(nearest / 12 - 1)"
        return cents == 0 ? name : String(format: "%@ %+d¢", name, cents)
    }
}
