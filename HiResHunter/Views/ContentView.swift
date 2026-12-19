import SwiftUI

/// Main window: header with layout controls, then the block dashboard.
struct ContentView: View {
    enum Mode: String { case realtime, file }

    @Environment(AnalysisEngine.self) private var engine
    @Environment(LayoutStore.self) private var store
    @Environment(MiniPanelController.self) private var miniPanel
    @Environment(ViewSettings.self) private var settings
    @AppStorage("jp.nk7.HiResHunter.explain") private var explain = false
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
        .environment(\.explainMode, explain)
        .background(Theme.background)
        .preferredColorScheme(.dark)
        .frame(minWidth: 1000, minHeight: 600)
        .onAppear {
            engine.setFrequencyScale(settings.scale)
            engine.start()
        }
        .onChange(of: settings.scale) { _, scale in engine.setFrequencyScale(scale) }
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

            if mode == .realtime {
                scaleControls
                layoutControls
            }

            Toggle(isOn: $explain) {
                Label("説明", systemImage: "questionmark.circle")
            }
            .toggleStyle(.button)
            .help("各ブロックと数値の意味を表示する。数値にカーソルを合わせても説明が出る")

            Button {
                miniPanel.toggle(engine: engine, store: store, settings: settings)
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

    @ViewBuilder private var scaleControls: some View {
        @Bindable var settings = settings
        Picker("周波数軸", selection: $settings.scale) {
            ForEach(FrequencyScale.allCases, id: \.self) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: 110)
        .help("周波数軸を対数かリニアにする。スペクトラムとスペクトログラムが連動する")
        if settings.isZoomed {
            Button {
                settings.resetZoom()
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right.magnifyingglass")
            }
            .help("周波数の拡大を元に戻す（グラフをダブルクリックでも戻る）")
        }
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
