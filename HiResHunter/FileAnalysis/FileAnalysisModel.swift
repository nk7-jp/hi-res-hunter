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
    @ObservationIgnored private var cancelled = false

    static let supportedExtensions = ["wav", "aif", "aiff", "aifc", "caf", "flac", "m4a", "alac", "mp3", "aac", "mp4", "dsf", "dff"]

    func analyze(_ url: URL) {
        cancel()
        cancelled = false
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
                            guard let self, case .analyzing = self.state else { return }
                            self.state = .analyzing(name: name, progress: p)
                        }
                    },
                    isCancelled: { [weak self] in self?.cancelled ?? true }
                )
                await MainActor.run { [weak self] in self?.state = .done(report) }
            } catch is CancellationError {
                await MainActor.run { [weak self] in self?.state = .idle }
            } catch {
                await MainActor.run { [weak self] in self?.state = .failed(error.localizedDescription) }
            }
        }
    }

    func cancel() {
        cancelled = true
        task?.cancel()
        task = nil
    }

    func reset() {
        cancel()
        state = .idle
    }
}
