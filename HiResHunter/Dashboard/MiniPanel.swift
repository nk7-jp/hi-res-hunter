import AppKit
import Observation
import SwiftUI

/// A small always-on-top panel that can be dragged anywhere and snaps to screen edges.
@Observable
final class MiniPanelController {
    private(set) var isVisible = false
    private(set) var isClickThrough = false
    var opacity: Double = 0.92 { didSet { panel?.alphaValue = opacity } }

    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored private var resizeObserver: NSObjectProtocol?
    @ObservationIgnored private var dragStartMouse: NSPoint?
    @ObservationIgnored private var dragStartOrigin: NSPoint?
    @ObservationIgnored private let originKey = "jp.nk7.HiResHunter.miniPanel.origin"

    func toggle(engine: AnalysisEngine, store: LayoutStore, settings: ViewSettings) {
        isVisible ? hide() : show(engine: engine, store: store, settings: settings)
    }

    func show(engine: AnalysisEngine, store: LayoutStore, settings: ViewSettings) {
        if panel == nil {
            let root = MiniPanelView(controller: self)
                .environment(engine)
                .environment(store)
                .environment(settings)
            let hosting = NSHostingController(rootView: root)
            hosting.sizingOptions = [.preferredContentSize]

            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 280, height: 200),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.contentViewController = hosting
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.alphaValue = opacity
            self.panel = panel
            // Size the panel to its content first; positions are computed from its frame.
            hosting.view.layoutSubtreeIfNeeded()
            panel.setContentSize(hosting.view.fittingSize)
            restorePosition()
            // Choosing more blocks makes the panel grow, so keep it on screen afterwards.
            resizeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResizeNotification, object: panel, queue: .main
            ) { [weak self] _ in self?.keepOnScreen() }
        }
        panel?.orderFrontRegardless()
        isVisible = true
    }

    func hide() {
        panel?.orderOut(nil)
        isVisible = false
    }

    /// When on, clicks pass through the panel to whatever is behind it.
    /// Turn it off again from the main window or the menu (⌘⇧T).
    func toggleClickThrough() {
        isClickThrough.toggle()
        panel?.ignoresMouseEvents = isClickThrough
    }

    // MARK: - Dragging and snapping (called from the panel's SwiftUI view)

    func dragChanged() {
        guard let panel else { return }
        let mouse = NSEvent.mouseLocation
        if dragStartMouse == nil {
            dragStartMouse = mouse
            dragStartOrigin = panel.frame.origin
        }
        guard let startMouse = dragStartMouse, let startOrigin = dragStartOrigin else { return }
        panel.setFrameOrigin(NSPoint(x: startOrigin.x + mouse.x - startMouse.x,
                                     y: startOrigin.y + mouse.y - startMouse.y))
    }

    func dragEnded() {
        dragStartMouse = nil
        dragStartOrigin = nil
        snapToEdges()
        savePosition()
    }

    private func snapToEdges() {
        guard let panel, let screen = panel.screen ?? NSScreen.main else { return }
        let area = screen.visibleFrame
        let threshold: CGFloat = 24
        let margin: CGFloat = 8
        var f = panel.frame
        if abs(f.minX - area.minX) < threshold { f.origin.x = area.minX + margin }
        if abs(area.maxX - f.maxX) < threshold { f.origin.x = area.maxX - f.width - margin }
        if abs(f.minY - area.minY) < threshold { f.origin.y = area.minY + margin }
        if abs(area.maxY - f.maxY) < threshold { f.origin.y = area.maxY - f.height - margin }
        // Keep it on screen.
        f.origin.x = min(max(f.origin.x, area.minX), area.maxX - f.width)
        f.origin.y = min(max(f.origin.y, area.minY), area.maxY - f.height)
        panel.setFrame(f, display: true, animate: true)
    }

    private func keepOnScreen() {
        guard let panel, dragStartMouse == nil, let area = (panel.screen ?? NSScreen.main)?.visibleFrame else { return }
        let f = panel.frame
        let origin = NSPoint(x: max(area.minX, min(f.minX, area.maxX - f.width)),
                             y: max(area.minY, min(f.minY, area.maxY - f.height)))
        if origin != f.origin { panel.setFrameOrigin(origin) }
    }

    private func savePosition() {
        guard let origin = panel?.frame.origin else { return }
        UserDefaults.standard.set([origin.x, origin.y], forKey: originKey)
    }

    private func restorePosition() {
        guard let panel else { return }
        if let xy = UserDefaults.standard.array(forKey: originKey) as? [CGFloat], xy.count == 2 {
            panel.setFrameOrigin(NSPoint(x: xy[0], y: xy[1]))
            snapToEdges()
        } else if let area = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: area.maxX - panel.frame.width - 8, y: area.maxY - panel.frame.height - 8))
        }
    }
}

/// Contents of the mini panel: the blocks chosen for it, stacked, in compact form.
struct MiniPanelView: View {
    let controller: MiniPanelController
    @Environment(LayoutStore.self) private var store
    @Environment(AnalysisEngine.self) private var engine

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal").foregroundStyle(Theme.label)
                Text("Hi-Res Hunter").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.label)
                Spacer()
                Text(String(format: "%.1f kHz", engine.sampleRate / 1000))
                    .font(.system(size: 9, design: .monospaced)).foregroundStyle(Theme.label)
            }
            if store.panelKinds.isEmpty {
                Text("右クリックで表示するブロックを選べます").font(.system(size: 10)).foregroundStyle(Theme.label)
            }
            ForEach(store.panelKinds) { kind in
                BlockContent(kind: kind, compact: true)
                    .frame(height: height(for: kind))
            }
        }
        .padding(10)
        .frame(width: 280)
        .background(Theme.panel.opacity(0.96), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.white.opacity(0.08)))
        .preferredColorScheme(.dark)
        .environment(\.interactiveFrequencyViews, false)
        .gesture(
            DragGesture(minimumDistance: 1)
                .onChanged { _ in controller.dragChanged() }
                .onEnded { _ in controller.dragEnded() }
        )
        .contextMenu {
            Section("表示するブロック") {
                ForEach(BlockKind.allCases) { kind in
                    Button {
                        store.togglePanelKind(kind)
                    } label: {
                        Label(kind.japaneseName, systemImage: store.panelKinds.contains(kind) ? "checkmark" : "")
                    }
                }
            }
            Divider()
            Button("クリックを透過する（⌘⇧T で解除）") { controller.toggleClickThrough() }
            Button("パネルを隠す") { controller.hide() }
        }
    }

    private func height(for kind: BlockKind) -> CGFloat {
        switch kind {
        case .level: 44
        case .loudness: 34
        case .spectrum, .spectrogram, .oscilloscope: 90
        case .stereo: 120
        case .spectrumWaterfall: 160
        case .radar: 200
        }
    }
}
