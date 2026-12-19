import SwiftUI

enum Theme {
    static let background = Color(red: 0.06, green: 0.07, blue: 0.08)
    static let panel = Color(red: 0.10, green: 0.11, blue: 0.13)
    static let grid = Color.white.opacity(0.08)
    static let label = Color.white.opacity(0.45)
    static let value = Color.white.opacity(0.92)
    static let accent = Color(red: 0.25, green: 0.85, blue: 0.75)
    static let peak = Color(red: 1.0, green: 0.75, blue: 0.25)
    static let warning = Color(red: 1.0, green: 0.35, blue: 0.3)
    static let mono = Font.system(.body, design: .monospaced)
}

/// A titled panel that every analysis block sits in.
struct BlockPanel<Content: View>: View {
    let title: String
    var explanation: String? = nil
    var trailing: AnyView? = nil
    @ViewBuilder var content: Content
    @Environment(\.explainMode) private var explainMode

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title.uppercased())
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(1.2)
                    .foregroundStyle(Theme.label)
                Spacer()
                trailing
            }
            if explainMode, let explanation {
                Text(explanation)
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.value.opacity(0.85))
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
                    .fixedSize(horizontal: false, vertical: true)
            }
            content
                // Zero minimums keep the panel at its own size even if the content is wider.
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        }
        .padding(10)
        .background(Theme.panel)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

enum Format {
    static func dB(_ value: Float, digits: Int = 1) -> String {
        dB(Double(value), digits: digits)
    }

    static func dB(_ value: Double, digits: Int = 1) -> String {
        guard value.isFinite else { return "-∞" }
        let s = String(format: "%.\(digits)f", value)
        // A tiny negative value rounds to "-0.0"; show it as 0.
        return Double(s) == 0 ? String(format: "%.\(digits)f", 0.0) : s
    }

    static func hz(_ f: Double) -> String {
        f >= 1000 ? (f.truncatingRemainder(dividingBy: 1000) == 0 ? "\(Int(f / 1000))k" : String(format: "%.1fk", f / 1000)) : "\(Int(f))"
    }
}

/// Maps a frequency to 0…1 on a log axis.
func logPosition(_ f: Double, min fMin: Double = 20, max fMax: Double) -> Double {
    guard f > 0 else { return 0 }
    return log(f / fMin) / log(fMax / fMin)
}
