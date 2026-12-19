import SwiftUI

@main
struct HiResHunterApp: App {
    @State private var engine = AnalysisEngine()

    var body: some Scene {
        WindowGroup("Hi-Res Hunter") {
            ContentView()
                .environment(engine)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 760)
    }
}
