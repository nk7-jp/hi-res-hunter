import Foundation
import Observation

/// The kinds of analysis blocks that can be placed on the dashboard or the mini panel.
enum BlockKind: String, Codable, CaseIterable, Identifiable {
    case spectrum, spectrogram, spectrumWaterfall, level, loudness, stereo, oscilloscope, radar

    var id: String { rawValue }

    var title: String {
        switch self {
        case .spectrum: "Spectrum"
        case .spectrogram: "Spectrogram"
        case .level: "Level"
        case .loudness: "Loudness (EBU R128)"
        case .stereo: "Stereo"
        case .oscilloscope: "Oscilloscope"
        case .spectrumWaterfall: "Spectrum + Waterfall"
        case .radar: "Loudness Radar"
        }
    }

    var japaneseName: String {
        switch self {
        case .spectrum: "スペクトラム"
        case .spectrogram: "スペクトログラム"
        case .level: "レベル"
        case .loudness: "ラウドネス"
        case .stereo: "ステレオ"
        case .oscilloscope: "オシロスコープ"
        case .spectrumWaterfall: "スペクトラム＋ウォーターフォール"
        case .radar: "ラウドネスレーダー"
        }
    }

    /// Smallest size on the dashboard grid, in cells.
    var minSize: (w: Int, h: Int) {
        switch self {
        case .level: (3, 2)
        case .loudness: (3, 4)
        case .stereo: (3, 3)
        case .spectrumWaterfall: (4, 4)
        case .radar: (3, 3)
        default: (2, 2)
        }
    }

    /// Default size when added from the block library.
    var defaultSize: (w: Int, h: Int) {
        switch self {
        case .spectrum, .spectrogram, .oscilloscope: (6, 3)
        case .level: (3, 4)
        case .loudness: (4, 4)
        case .stereo: (4, 4)
        case .spectrumWaterfall: (8, 6)
        case .radar: (4, 4)
        }
    }
}

/// A block placed on the grid. Coordinates are in grid cells from the top-left.
struct PlacedBlock: Codable, Identifiable, Equatable {
    var id = UUID()
    var kind: BlockKind
    var x: Int
    var y: Int
    var w: Int
    var h: Int
}

struct DashboardLayout: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var blocks: [PlacedBlock]
}

/// Saved dashboard layouts, the current one, and which blocks the mini panel shows.
@Observable
final class LayoutStore {
    static let columns = 12
    static let rows = 8

    var layouts: [DashboardLayout] { didSet { save() } }
    var currentID: UUID { didSet { save() } }
    var panelKinds: [BlockKind] { didSet { save() } }
    var isEditing = false

    private static let key = "jp.nk7.HiResHunter.layouts.v1"

    private struct Stored: Codable {
        var layouts: [DashboardLayout]
        var currentID: UUID
        var panelKinds: [BlockKind]
        /// Set once the radar has been put on the standard layout (added after the first release).
        var radarOnStandard: Bool?
        /// Set once the standard layout's loudness block has been narrowed to the radar's width.
        var narrowLoudness: Bool?
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let stored = try? JSONDecoder().decode(Stored.self, from: data),
           !stored.layouts.isEmpty {
            layouts = stored.layouts
            currentID = stored.layouts.contains { $0.id == stored.currentID } ? stored.currentID : stored.layouts[0].id
            panelKinds = stored.panelKinds
            if stored.radarOnStandard != true { addRadarToStandardLayout() }
            if stored.narrowLoudness != true { replaceUntouchedStandard(Self.radarStandard) }
            if stored.radarOnStandard != true || stored.narrowLoudness != true { save() }
        } else {
            let presets = Self.presets
            layouts = presets
            currentID = presets[0].id
            panelKinds = [.loudness, .level, .spectrum]
        }
    }

    var current: DashboardLayout {
        get { layouts.first { $0.id == currentID } ?? layouts[0] }
        set {
            guard let i = layouts.firstIndex(where: { $0.id == newValue.id }) else { return }
            layouts[i] = newValue
        }
    }

    // MARK: - Editing

    func add(_ kind: BlockKind) {
        var layout = current
        // Fall back to the smallest size before letting the new block cover another one.
        var size = kind.defaultSize
        var spot = firstFreeSpot(in: layout, w: size.w, h: size.h)
        if spot == nil, let small = firstFreeSpot(in: layout, w: kind.minSize.w, h: kind.minSize.h) {
            size = kind.minSize
            spot = small
        }
        let (x, y) = spot ?? (0, 0)
        layout.blocks.append(PlacedBlock(kind: kind, x: x, y: y, w: size.w, h: size.h))
        current = layout
    }

    func remove(_ id: UUID) {
        var layout = current
        layout.blocks.removeAll { $0.id == id }
        current = layout
    }

    func update(_ block: PlacedBlock) {
        var layout = current
        guard let i = layout.blocks.firstIndex(where: { $0.id == block.id }) else { return }
        var b = block
        let minSize = b.kind.minSize
        b.w = min(Self.columns, max(minSize.w, b.w))
        b.h = min(Self.rows, max(minSize.h, b.h))
        b.x = min(Self.columns - b.w, max(0, b.x))
        b.y = min(Self.rows - b.h, max(0, b.y))
        layout.blocks[i] = b
        current = layout
    }

    /// Brings a block to the front (drawn last).
    func bringToFront(_ id: UUID) {
        var layout = current
        guard let i = layout.blocks.firstIndex(where: { $0.id == id }), i != layout.blocks.count - 1 else { return }
        layout.blocks.append(layout.blocks.remove(at: i))
        current = layout
    }

    func newLayout() {
        let layout = DashboardLayout(name: "レイアウト \(layouts.count + 1)", blocks: [])
        layouts.append(layout)
        currentID = layout.id
        isEditing = true
    }

    func duplicateCurrent() {
        var copy = current
        copy.id = UUID()
        copy.name = current.name + " のコピー"
        copy.blocks = copy.blocks.map { var b = $0; b.id = UUID(); return b }
        layouts.append(copy)
        currentID = copy.id
    }

    func rename(_ id: UUID, to name: String) {
        guard let i = layouts.firstIndex(where: { $0.id == id }), !name.isEmpty else { return }
        layouts[i].name = name
    }

    func deleteCurrent() {
        guard layouts.count > 1 else { return }
        let id = currentID
        layouts.removeAll { $0.id == id }
        currentID = layouts[0].id
    }

    func resetPresets() {
        layouts = Self.presets
        currentID = layouts[0].id
    }

    func togglePanelKind(_ kind: BlockKind) {
        if let i = panelKinds.firstIndex(of: kind) {
            panelKinds.remove(at: i)
        } else {
            panelKinds.append(kind)
        }
    }

    // MARK: - Private

    private func save() {
        let stored = Stored(layouts: layouts, currentID: currentID, panelKinds: panelKinds, radarOnStandard: true, narrowLoudness: true)
        if let data = try? JSONEncoder().encode(stored) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }

    private func firstFreeSpot(in layout: DashboardLayout, w: Int, h: Int) -> (Int, Int)? {
        for y in 0...(Self.rows - h) {
            for x in 0...(Self.columns - w) {
                let free = layout.blocks.allSatisfy { b in
                    x + w <= b.x || b.x + b.w <= x || y + h <= b.y || b.y + b.h <= y
                }
                if free { return (x, y) }
            }
        }
        return nil
    }

    private static let standardName = "リアルタイム監視"

    private static var standardBlocks: [PlacedBlock] {
        [
            PlacedBlock(kind: .spectrum, x: 0, y: 0, w: 6, h: 4),
            PlacedBlock(kind: .radar, x: 6, y: 0, w: 3, h: 4),
            PlacedBlock(kind: .level, x: 9, y: 0, w: 3, h: 4),
            PlacedBlock(kind: .spectrogram, x: 0, y: 4, w: 6, h: 4),
            PlacedBlock(kind: .loudness, x: 6, y: 4, w: 3, h: 4),
            PlacedBlock(kind: .stereo, x: 9, y: 4, w: 3, h: 4),
        ]
    }

    /// The standard layout when the radar first joined it (loudness 4 wide).
    private static let radarStandard: [(BlockKind, Int, Int, Int, Int)] = [
        (.spectrum, 0, 0, 6, 4), (.radar, 6, 0, 3, 4), (.level, 9, 0, 3, 4),
        (.spectrogram, 0, 4, 5, 4), (.loudness, 5, 4, 4, 4), (.stereo, 9, 4, 3, 4),
    ]

    /// The standard layout before the radar joined it, to recognise an untouched one.
    private static let oldStandard: [(BlockKind, Int, Int, Int, Int)] = [
        (.spectrum, 0, 0, 9, 4), (.level, 9, 0, 3, 4), (.spectrogram, 0, 4, 5, 4),
        (.loudness, 5, 4, 4, 4), (.stereo, 9, 4, 3, 4),
    ]

    /// Puts the radar on the standard layout of an existing install. An untouched layout gets the
    /// new arrangement; an edited one gets the radar in free space if there is room, and is left alone otherwise.
    private func addRadarToStandardLayout() {
        guard let i = layouts.firstIndex(where: { $0.name == Self.standardName }),
              !layouts[i].blocks.contains(where: { $0.kind == .radar }) else { return }
        if isStandard(layouts[i].blocks, Self.oldStandard) {
            layouts[i].blocks = Self.standardBlocks
        } else if let (x, y) = firstFreeSpot(in: layouts[i], w: BlockKind.radar.minSize.w, h: BlockKind.radar.minSize.h) {
            layouts[i].blocks.append(PlacedBlock(kind: .radar, x: x, y: y,
                                                 w: BlockKind.radar.minSize.w, h: BlockKind.radar.minSize.h))
        }
    }

    private func isStandard(_ blocks: [PlacedBlock], _ old: [(BlockKind, Int, Int, Int, Int)]) -> Bool {
        blocks.count == old.count && zip(blocks, old).allSatisfy { b, o in
            b.kind == o.0 && b.x == o.1 && b.y == o.2 && b.w == o.3 && b.h == o.4
        }
    }

    /// Gives an untouched standard layout (still arranged as `old`) the current arrangement.
    private func replaceUntouchedStandard(_ old: [(BlockKind, Int, Int, Int, Int)]) {
        guard let i = layouts.firstIndex(where: { $0.name == Self.standardName }),
              isStandard(layouts[i].blocks, old) else { return }
        layouts[i].blocks = Self.standardBlocks
    }

    private static var presets: [DashboardLayout] {
        [
            DashboardLayout(name: Self.standardName, blocks: Self.standardBlocks),
            DashboardLayout(name: "ラウドネス重視", blocks: [
                PlacedBlock(kind: .loudness, x: 0, y: 0, w: 5, h: 5),
                PlacedBlock(kind: .level, x: 5, y: 0, w: 3, h: 5),
                PlacedBlock(kind: .stereo, x: 8, y: 0, w: 4, h: 5),
                PlacedBlock(kind: .oscilloscope, x: 0, y: 5, w: 12, h: 3),
            ]),
            DashboardLayout(name: "スペクトル精査", blocks: [
                PlacedBlock(kind: .spectrogram, x: 0, y: 0, w: 12, h: 5),
                PlacedBlock(kind: .spectrum, x: 0, y: 5, w: 9, h: 3),
                PlacedBlock(kind: .level, x: 9, y: 5, w: 3, h: 3),
            ]),
        ]
    }
}
