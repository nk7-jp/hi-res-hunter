import SwiftUI

/// Main window: header with layout controls, then the block dashboard.
struct ContentView: View {
    enum Mode: String { case realtime, file }

    @Environment(AnalysisEngine.self) private var engine
    @Environment(LayoutStore.self) private var store
    @Environment(MiniPanelController.self) private var miniPanel
    @AppStorage("jp.nk7.HiResHunter.mode") private var mode = Mode.realtime
    @State private var renaming = false
    @State private var newName = ""

    var body: some View {
        VStack(spacing: 8) {
            header
            switch mode {
            case .realtime: DashboardView()
            case .file: FileAnalysisView()
            }
        }
        .padding(8)
        .background(Theme.background)
        .preferredColorScheme(.dark)
        .frame(minWidth: 1000, minHeight: 600)
        .onAppear { engine.start() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeScreenNotification)) { note in
            engine.updateColorSpace(for: (note.object as? NSWindow)?.screen)
        }
        .alert("レイアウト名を変更", isPresented: $renaming) {
            TextField("名前", text: $newName)
            Button("変更") { store.rename(store.currentID, to: newName) }
            Button("キャンセル", role: .cancel) {}
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("Hi-Res Hunter")
                .font(.system(size: 13, weight: .bold))
            Picker("モード", selection: $mode) {
                Text("リアルタイム").tag(Mode.realtime)
                Text("ファイル").tag(Mode.file)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 180)
            statusBadge
            if engine.state == .running {
                Text(String(format: "%.1f kHz", engine.sampleRate / 1000))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.label)
                    .help("Mac の出力デバイスのサンプルレート")
            }
            Spacer()

            if mode == .realtime { layoutControls }

            Button {
                miniPanel.toggle(engine: engine, store: store)
            } label: {
                Label("常時表示", systemImage: miniPanel.isVisible ? "pip.fill" : "pip")
            }
            .help("画面の好きな位置に置ける小さなパネル（⌘⇧P）")

            Button(engine.state == .running ? "停止" : "開始") {
                engine.state == .running ? engine.stop() : engine.start()
            }
            .keyboardShortcut(.space, modifiers: [])
        }
        .padding(.horizontal, 4)
    }

    @ViewBuilder private var layoutControls: some View {
        @Bindable var store = store
        Picker("レイアウト", selection: $store.currentID) {
            ForEach(store.layouts) { layout in
                Text(layout.name).tag(layout.id)
            }
        }
        .labelsHidden()
        .frame(width: 170)

        Menu {
            Button("新しいレイアウト") { store.newLayout() }
            Button("複製") { store.duplicateCurrent() }
            Button("名前を変更…") {
                newName = store.current.name
                renaming = true
            }
            Divider()
            Button("このレイアウトを削除", role: .destructive) { store.deleteCurrent() }
                .disabled(store.layouts.count < 2)
            Button("初期レイアウトに戻す") { store.resetPresets() }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .frame(width: 28)

        if store.isEditing {
            Menu {
                ForEach(BlockKind.allCases) { kind in
                    Button(kind.japaneseName) { store.add(kind) }
                }
            } label: {
                Label("ブロックを追加", systemImage: "plus")
            }
            .frame(width: 140)
        }

        Toggle(isOn: $store.isEditing) {
            Label("編集", systemImage: "square.and.pencil")
        }
        .toggleStyle(.button)
        .keyboardShortcut("e", modifiers: .command)
    }

    @ViewBuilder private var statusBadge: some View {
        switch engine.state {
        case .running:
            Label("システム音声を解析中", systemImage: "waveform")
                .font(.system(size: 11)).foregroundStyle(Theme.accent)
        case .stopped:
            Label("停止中", systemImage: "pause.circle")
                .font(.system(size: 11)).foregroundStyle(Theme.label)
        case let .failed(message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 11)).foregroundStyle(Theme.warning)
                .help("システム設定 › プライバシーとセキュリティ › 画面収録とシステムオーディオ録音 で許可されているか確認してください")
        }
    }
}
