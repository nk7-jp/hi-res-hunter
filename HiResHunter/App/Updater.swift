import AppKit
import CryptoKit
import Foundation
import Observation

/// GitHub の Releases から新しい Mac 版を探して、入れ替える。
///
/// api.github.com は使わない（認証なしだと IP アドレスごとに1時間60回まで）。
/// 代わりに、最新の Release に置いた HiResHunter-mac.zip.json（版と SHA-256）を読む。Windows 版と同じ方式。
///
/// 署名が ad hoc なので、入れ替えたあとは macOS が「システムオーディオ録音」の許可をもう一度聞く。
@MainActor @Observable
final class Updater {
    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(String)
        case downloading
        case failed(String)
    }

    private(set) var state: State = .idle

    static let releases = URL(string: "https://github.com/nk7-jp/hi-res-hunter/releases/")!
    private static let assetName = "HiResHunter-mac.zip"
    private var lastCheck: Date?
    private var latest: (version: String, sha256: String)?

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    var availableVersion: String? {
        if case .available(let v) = state { return v }
        return nil
    }

    /// 起動時と、そのあと6時間ごとに呼ぶ。手動の確認では quiet を false にして、結果を必ず出す。
    func check(quiet: Bool = true) async {
        if quiet, let lastCheck, Date().timeIntervalSince(lastCheck) < 6 * 3600 { return }
        if state == .downloading { return }
        lastCheck = Date()
        let before = state
        state = .checking
        do {
            let url = Self.releases.appendingPathComponent("latest/download/\(Self.assetName).json")
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            request.setValue("Hi-Res Hunter/\(currentVersion)", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: request)
            // 最新の Release にまだ Mac 版が載っていないときは、新しい版はないものとして扱う
            if (response as? HTTPURLResponse)?.statusCode == 404 { state = .upToDate; return }
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let version = json["version"] as? String,
                  let sha = json["sha256"] as? String
            else { throw UpdateError("更新の情報を読めませんでした") }
            latest = (version, sha)
            state = Self.isNewer(version, than: currentVersion) ? .available(version) : .upToDate
        } catch {
            // 自動の確認でつながらないときは黙っておく（オフラインなど）
            state = quiet ? (before == .checking ? .idle : before) : .failed(error.localizedDescription)
        }
    }

    /// メニューの「更新を確認…」。結果をダイアログで出し、新しい版があればそのまま更新できる。
    func checkAndReport() async {
        await check(quiet: false)
        let alert = NSAlert()
        switch state {
        case .available(let v):
            alert.messageText = "Hi-Res Hunter \(v) があります"
            alert.informativeText = "いまは \(currentVersion) です。更新すると入れ替えて開き直します。開き直したあと「システムオーディオ録音」の許可をもう一度聞かれるので、「許可」を押してください。"
            alert.addButton(withTitle: "更新して開き直す")
            alert.addButton(withTitle: "あとで")
            if alert.runModal() == .alertFirstButtonReturn { await install() }
            return
        case .upToDate:
            alert.messageText = "最新の版です（\(currentVersion)）"
        case .failed(let message):
            alert.messageText = "更新を確認できませんでした"
            alert.informativeText = message
        default:
            return
        }
        alert.runModal()
    }

    /// ダウンロードして確かめ、終了後に入れ替えて開き直す。
    func install() async {
        guard let latest else { return }
        let appURL = Bundle.main.bundleURL
        let parent = appURL.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parent.path) else {
            // 書き込めない場所にあるときは、ダウンロードだけ案内する
            NSWorkspace.shared.open(Self.releases.appendingPathComponent("latest"))
            return
        }
        state = .downloading
        do {
            let work = FileManager.default.temporaryDirectory.appendingPathComponent("HiResHunterUpdate-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            let zipURL = Self.releases.appendingPathComponent("download/v\(latest.version)/\(Self.assetName)")
            let (tmp, response) = try await URLSession.shared.download(from: zipURL)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError("ダウンロードに失敗しました") }
            let zip = work.appendingPathComponent(Self.assetName)
            try FileManager.default.moveItem(at: tmp, to: zip)
            let digest = SHA256.hash(data: try Data(contentsOf: zip)).map { String(format: "%02x", $0) }.joined()
            guard digest == latest.sha256.lowercased() else { throw UpdateError("ダウンロードしたファイルが壊れています") }

            try run("/usr/bin/ditto", ["-x", "-k", zip.path, work.path])
            guard let newApp = try FileManager.default.contentsOfDirectory(at: work, includingPropertiesForKeys: nil)
                .first(where: { $0.pathExtension == "app" }),
                  Bundle(url: newApp)?.bundleIdentifier == Bundle.main.bundleIdentifier
            else { throw UpdateError("中身が Hi-Res Hunter ではありません") }

            // 自分が動いている間は入れ替えられないので、終わるのを待ってから入れ替える小さなスクリプトに任せる
            let script = """
            while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done
            rm -rf "$1" && mv "$2" "$1" && xattr -dr com.apple.quarantine "$1" 2>/dev/null
            open "$1"
            rm -rf "$3"
            """
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", script, "sh", appURL.path, newApp.path, work.path]
            try p.run()
            NSApp.terminate(nil)
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    private func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw UpdateError("zip を開けませんでした") }
    }

    /// "0.2.10" > "0.2.9" のように数字ごとに比べる
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }
        let y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }
}

private struct UpdateError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
