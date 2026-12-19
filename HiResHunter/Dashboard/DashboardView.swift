import SwiftUI

/// The block grid. In edit mode blocks can be dragged, resized from the bottom-right
/// corner, brought to front and removed; positions snap to a 12 × 8 grid.
struct DashboardView: View {
    @Environment(LayoutStore.self) private var store
    private let gap: CGFloat = 8

    var body: some View {
        GeometryReader { geo in
            let cell = CGSize(width: geo.size.width / CGFloat(LayoutStore.columns),
                              height: geo.size.height / CGFloat(LayoutStore.rows))
            ZStack(alignment: .topLeading) {
                if store.isEditing { gridGuide(cell) }
                ForEach(store.current.blocks) { block in
                    BlockFrame(block: block, cell: cell, gap: gap)
                }
                if store.current.blocks.isEmpty {
                    emptyState.frame(width: geo.size.width, height: geo.size.height)
                }
            }
        }
    }

    private func gridGuide(_ cell: CGSize) -> some View {
        Canvas { context, size in
            var p = Path()
            for c in 0...LayoutStore.columns {
                let x = CGFloat(c) * cell.width
                p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: size.height))
            }
            for r in 0...LayoutStore.rows {
                let y = CGFloat(r) * cell.height
                p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.stroke(p, with: .color(Color.white.opacity(0.06)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        }
        .allowsHitTesting(false)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "square.grid.3x3.square").font(.system(size: 28)).foregroundStyle(Theme.label)
            Text("右上の「ブロックを追加」から並べてください").foregroundStyle(Theme.label)
        }
    }
}

/// One placed block, with its edit-mode handles.
private struct BlockFrame: View {
    let block: PlacedBlock
    let cell: CGSize
    let gap: CGFloat
    @Environment(LayoutStore.self) private var store
    // GestureState resets itself when a drag ends or is cancelled.
    @GestureState private var dragOffset: CGSize = .zero
    @GestureState private var resizeDelta: CGSize = .zero

    var body: some View {
        let frame = rect
        BlockPanel(title: block.kind.title, explanation: Explain.block(block.kind)) {
            BlockContent(kind: block.kind)
                .allowsHitTesting(!store.isEditing)
        }
        .overlay {
            if store.isEditing { editOverlay }
        }
        .frame(width: frame.width, height: frame.height)
        .offset(x: frame.minX, y: frame.minY)
    }

    private var rect: CGRect {
        let x = CGFloat(block.x) * cell.width + gap / 2 + dragOffset.width
        let y = CGFloat(block.y) * cell.height + gap / 2 + dragOffset.height
        let minW = CGFloat(block.kind.minSize.w) * cell.width - gap
        let minH = CGFloat(block.kind.minSize.h) * cell.height - gap
        let w = max(minW, CGFloat(block.w) * cell.width - gap + resizeDelta.width)
        let h = max(minH, CGFloat(block.h) * cell.height - gap + resizeDelta.height)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private var editOverlay: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Theme.accent.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
                .gesture(moveGesture)
                .onTapGesture { store.bringToFront(block.id) }

            Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                .font(.system(size: 18))
                .foregroundStyle(Theme.accent.opacity(0.8))
                .allowsHitTesting(false)

            VStack {
                HStack {
                    Spacer()
                    Button { store.remove(block.id) } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 16))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.warning)
                    .help("このブロックを外す")
                }
                Spacer()
                HStack {
                    Spacer()
                    Image(systemName: "arrow.down.right.square.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(Theme.accent)
                        .contentShape(Rectangle())
                        .gesture(resizeGesture)
                        .help("ドラッグでサイズ変更")
                }
            }
            .padding(6)
        }
    }

    // Both gestures measure in global space: the block itself moves during the drag,
    // so a translation in its local space would feed back into itself.
    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .updating($dragOffset) { value, offset, _ in offset = value.translation }
            .onEnded { value in
                var b = block
                b.x += Int((value.translation.width / cell.width).rounded())
                b.y += Int((value.translation.height / cell.height).rounded())
                store.update(b)
                store.bringToFront(b.id)
            }
    }

    private var resizeGesture: some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .updating($resizeDelta) { value, delta, _ in delta = value.translation }
            .onEnded { value in
                var b = block
                b.w += Int((value.translation.width / cell.width).rounded())
                b.h += Int((value.translation.height / cell.height).rounded())
                store.update(b)
            }
    }
}
