import Foundation
import Observation

@Observable
final class FileAnalysisModel {
    enum State {
        case idle
        case analyzing(name: String, progress: Double)
        case done(FileReport)
        case failed(String)
    }

    private(set) var state: State = .idle
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Each run has its own flag, so starting a new file cannot revive the previous run.
    @ObservationIgnored private var currentRun: Run?

    private final class Run: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false
        var isCancelled: Bool { lock.withLock { flag } }
        func cancel() { lock.withLock { flag = true } }
    }

    static let supportedExtensions = ["wav", "aif", "aiff", "aifc", "caf", "flac", "m4a", "alac", "mp3", "aac", "mp4", "dsf", "dff"]

    func analyze(_ url: URL) {
        cancel()
        let run = Run()
        currentRun = run
        state = .analyzing(name: url.lastPathComponent, progress: 0)
        let name = url.lastPathComponent
        task = Task.detached(priority: .userInitiated) { [weak self] in
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                let report = try FileAnalyzer.analyze(
                    url: url,
                    progress: { p in
                        Task { @MainActor [weak self] in
                            guard let self, !run.isCancelled, case .analyzing = self.state else { return }
                            self.state = .analyzing(name: name, progress: p)
                        }
                    },
                    isCancelled: { run.isCancelled }
                )
                await MainActor.run { [weak self] in if !run.isCancelled { self?.state = .done(report) } }
            } catch is CancellationError {
                // Whoever cancelled the run has already set the next state.
            } catch {
                await MainActor.run { [weak self] in if !run.isCancelled { self?.state = .failed(error.localizedDescription) } }
            }
        }
    }

    func cancel() {
        currentRun?.cancel()
        currentRun = nil
        task?.cancel()
        task = nil
    }

    func reset() {
        cancel()
        state = .idle
    }
}
