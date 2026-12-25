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
    @State private var showLan = false
    @Environment(LanAudio.self) private var lan
    @Environment(Updater.self) private var updater
    @State private var confirmUpdate = false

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
        .task {
            // 起動時と、そのあと6時間ごとに新しい版を探す
            while !Task.isCancelled {
                await updater.check()
                try? await Task.sleep(for: .seconds(6 * 3600))
            }
        }
        .alert("Hi-Res Hunter \(updater.availableVersion ?? "") に更新しますか？", isPresented: $confirmUpdate) {
            Button("更新して開き直す") { Task { await updater.install() } }
            Button("あとで", role: .cancel) {}
        } message: {
            Text("ダウンロードして入れ替え、開き直します。開き直したあと「システムオーディオ録音」の許可をもう一度聞かれるので、「許可」を押してください。")
        }
        .alert("レイアウト名を変更", isPresented: $renaming) {
            TextField("名前", text: $newName)
            Button("変更") { store.rename(store.currentID, to: newName) }
            Button("キャンセル", role: .cancel) {}
        }
    }

    /// Uses icons instead of labels when the window is too narrow for everything.
    private var header: some View {
        ViewThatFits(in: .horizontal) {
            header(compact: false)
            header(compact: true)
        }
    }

    private func header(compact: Bool) -> some View {
        HStack(spacing: compact ? 8 : 12) {
            if !compact {
                Text("Hi-Res Hunter")
                    .font(.system(size: 13, weight: .bold))
                    .fixedSize()
            }
            Picker("モード", selection: $mode) {
                Text("リアルタイム").tag(Mode.realtime)
                Text("ファイル").tag(Mode.file)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 180)
            // The system-audio status would be confused with the file's own rate in file mode.
            if mode == .realtime {
                if compact {
                    statusBadge.labelStyle(.iconOnly)
                } else {
                    statusBadge.lineLimit(1)
                }
                if engine.state == .running {
                    Text(String(format: "%.1f kHz", engine.sampleRate / 1000))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.label)
                        .fixedSize()
                        .help("Mac の出力デバイスのサンプルレート")
                }
            }
            Spacer()

            if mode == .realtime {
                scaleControls
                layoutControls(compact: compact)
            }

            if let version = updater.availableVersion {
                Button {
                    confirmUpdate = true
                } label: {
                    headerLabel("更新 \(version)", "arrow.down.circle.fill", compact)
                        .foregroundStyle(Theme.accent)
                }
                .help("新しい版 \(version) があります（いまは \(updater.currentVersion)）")
            } else if updater.state == .downloading {
                ProgressView().controlSize(.small)
                    .help("新しい版をダウンロードしています")
            }

            Button {
                showLan.toggle()
            } label: {
                // Icon only, so the header still fits with labels at the usual window width.
                Label("LAN音声", systemImage: lan.isSending || lan.isReceiving ? "dot.radiowaves.left.and.right" : "network")
                    .labelStyle(.iconOnly)
                    .foregroundStyle(lan.isSending || lan.isReceiving ? Theme.accent : Color.primary)
            }
            .help("このMacの音をLANで別のPCへ送る・LANの音を受け取って鳴らす（VBAN）")
            .popover(isPresented: $showLan, arrowEdge: .bottom) { LanAudioView().environment(lan).environment(engine) }

            Toggle(isOn: $explain) {
                headerLabel("説明", "questionmark.circle", compact)
            }
            .toggleStyle(.button)
            .help("各ブロックと数値の意味を表示する。数値にカーソルを合わせても説明が出る")

            Button {
                miniPanel.toggle(engine: engine, store: store, settings: settings)
            } label: {
                headerLabel("常時表示", miniPanel.isVisible ? "pip.fill" : "pip", compact)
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
                Image(systemName: "minus.magnifyingglass")
            }
            .help("周波数の拡大を元に戻す（グラフをダブルクリックでも戻る）")
        }
    }

    @ViewBuilder private func headerLabel(_ title: String, _ icon: String, _ compact: Bool) -> some View {
        if compact {
            Label(title, systemImage: icon).labelStyle(.iconOnly)
        } else {
            Label(title, systemImage: icon).fixedSize()
        }
    }

    @ViewBuilder private func layoutControls(compact: Bool) -> some View {
        @Bindable var store = store
        Picker("レイアウト", selection: $store.currentID) {
            ForEach(store.layouts) { layout in
                Text(layout.name).tag(layout.id)
            }
        }
        .labelsHidden()
        .frame(width: compact ? 140 : 170)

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
                headerLabel("ブロックを追加", "plus", compact)
            }
            .frame(width: compact ? 50 : 140)
        }

        Toggle(isOn: $store.isEditing) {
            headerLabel("編集", "square.and.pencil", compact)
        }
        .toggleStyle(.button)
        .keyboardShortcut("e", modifiers: .command)
    }

    @ViewBuilder private var statusBadge: some View {
        if let remote = engine.viewing {
            Label("\(remote.name) の解析を表示中", systemImage: "display.2")
                .font(.system(size: 11)).foregroundStyle(Theme.peak)
                .help("LAN の別の PC の解析を見ています。地球マークの「解析を見る」で このMac に戻せます")
        } else {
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
}
