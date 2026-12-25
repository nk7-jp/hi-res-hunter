import SwiftUI

@main
struct HiResHunterApp: App {
    @State private var engine = AnalysisEngine()
    @State private var store = LayoutStore()
    @State private var miniPanel = MiniPanelController()
    @State private var fileModel = FileAnalysisModel()
    @State private var viewSettings = ViewSettings()
    @State private var lanAudio = LanAudio()

    var body: some Scene {
        WindowGroup("Hi-Res Hunter") {
            ContentView()
                .environment(engine)
                .environment(store)
                .environment(miniPanel)
                .environment(fileModel)
                .environment(viewSettings)
                .environment(lanAudio)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 760)
        .commands {
            CommandMenu("表示パネル") {
                Button(miniPanel.isVisible ? "常時表示パネルを隠す" : "常時表示パネルを表示") {
                    miniPanel.toggle(engine: engine, store: store, settings: viewSettings)
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])

                Button(miniPanel.isClickThrough ? "クリック透過を解除" : "クリックを透過する") {
                    miniPanel.toggleClickThrough()
                }
                .keyboardShortcut("t", modifiers: [.command, .shift])

                Menu("不透明度") {
                    ForEach([1.0, 0.9, 0.75, 0.6, 0.45], id: \.self) { value in
                        Button("\(Int(value * 100))%") { miniPanel.opacity = value }
                    }
                }
            }
        }
    }
}
