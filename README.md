# Hi-Res Hunter

Mac で再生中の音や音声ファイルを解析する、自分用のオーディオアナライザ。MusicScope の代わりを目指す。

- 対応: macOS 14.2 以降、Apple シリコン
- 言語: Swift / SwiftUI
- Windows 版（再生中の音のリアルタイム解析）は [`windows/`](#windows-版) にある

## ビルド方法

Xcode のプロジェクトファイルは [XcodeGen](https://github.com/yonaskolb/XcodeGen) で `project.yml` から作る。

```sh
brew install xcodegen
git clone https://github.com/nk7-jp/hi-res-hunter.git
cd hi-res-hunter
xcodegen generate
open HiResHunter.xcodeproj
```

Xcode で ⌘R を押すと起動する。署名は「Sign to Run Locally」なので、Apple Developer Program は不要。

初回の起動時に「システムオーディオ録音」の許可を求められる。許可しないと解析が始まらない。あとから変える場合は、システム設定 › プライバシーとセキュリティ › 画面収録とシステムオーディオ録音 で設定する。ビルドし直すと署名が変わり、もう一度許可を求められることがある。

## 今できること（フェーズ1）

Core Audio のプロセスタップで、Mac から出ている音をそのまま解析する。音のコピーを受け取るだけなので、再生中の音には手を加えない。

| ブロック | 内容 |
| --- | --- |
| Spectrum | 8192点 FFT（Hann 窓）、対数周波数軸、ピークホールド |
| Spectrogram | 流れるスペクトログラム（対数周波数） |
| Level | L/R のピーク、RMS（300ms）、トゥルーピーク（4倍オーバーサンプリング）、最大値、クリップ数 |
| Loudness | ITU-R BS.1770 / EBU R128 のモーメンタリ、ショートターム、インテグレーテッド、LRA。Spotify・Apple Music・YouTube・EBU の基準との差 |
| Stereo | ゴニオメーター、位相相関、L/R と M/S のレベル |

スペースキーで開始と停止。ラウドネスの「リセット」で、インテグレーテッドと最大値、クリップ数を消す。

## 構成

- `HiResHunter/Audio`: システム音声の取得（`SystemAudioTap`）と、解析スレッドへの受け渡し
- `HiResHunter/DSP`: 各解析（FFT、レベル、ラウドネス、ステレオ）
- `HiResHunter/Analysis`: 解析をまとめて約60fpsで画面に渡す `AnalysisEngine`
- `HiResHunter/Views`: 各ブロックの表示

## ファイル解析（フェーズ3）

上の「ファイル」に切り替えて、音声ファイルをドロップする（⌘O でも開ける）。対応形式は WAV・AIFF・FLAC・ALAC・MP3・AAC・DSD（DSF / DFF）。DSD は 176.4 kHz（48k 系は 192 kHz）の PCM に変換してから解析する。Ogg / Opus は未対応。

| 項目 | 内容 |
| --- | --- |
| ハイレゾ判定 | 平均スペクトルから高域の境目を探し、急な落ち込み（MP3/AAC 由来）や、ハイレゾなのに 22〜24 kHz で空になる形（アップサンプリング）を判定 |
| 有効ビット数 | 全サンプルで常に 0 の下位ビットを数える。ビットごとの使用率も表示 |
| ラウドネス | インテグレーテッド、LRA、最大モーメンタリ・ショートターム |
| ダイナミクス | DR（TT DR メーター方式）、サンプルピーク、トゥルーピーク、RMS、クレストファクタ、クリップ数 |
| ステレオ | 位相相関、S/M 比、L/R バランス |
| 表示 | 全体のスペクトログラム（リニア周波数）、平均・最大スペクトル、波形 |

## LAN で解析を見る・共有する

地球マークの「解析を見る・共有する」から。同じ LAN で Hi-Res Hunter を開いている PC（Windows 版も）の解析を、この画面に出せる（音は送らない。UDP マルチキャスト 239.255.77.77:47877、Windows 版と同じ形式）。「このMacの解析を共有する」をオンにすると、ほかの PC からこの Mac の解析が見える。

## LAN で音を送る・受け取る（VBAN）

ヘッダーの「LAN音声」から。Mac で鳴っている音を宛先の IP へ VBAN（圧縮なし 24 bit、UDP 6980）で送る。このアプリが受け取って鳴らしている音は送らない（送り返しを防ぐ）。受け取る側は、LAN に届いている流れを選んで既定の出力で鳴らす。遅れは「音楽（0.1 秒）」「動画（0.03 秒）」。Windows 版のミキサーや VoiceMeeter とやりとりできる。初めて使うとき、macOS が「ローカルネットワーク」の許可を聞く。

## Windows 版

`windows/` にある、再生中の音をリアルタイムで解析する Windows 版。C# / .NET 10 / Avalonia で書き直したもので、解析の計算は Mac 版と同じ。

- 対応: Windows 10 / 11（x64）
- 取り込み: WASAPI のループバック（共有モード）。選んだ出力デバイスで Windows が混ぜたあとの音を取り込む。形式はそのデバイスの「既定の形式」になる。VB-Audio などの仮想デバイスも選べる。排他モードや ASIO で再生した音は Windows を通らないので取り込めない
- 画面: スペクトラム、円形グラフ（ラウドネスの履歴、1周1分〜10分）、レベル、スペクトログラム、ラウドネス、ステレオ、アプリごとの音量。並びは「リアルタイム監視」（標準）「ラウドネス」「周波数」「ミキサー」から選ぶ。説明モード、最前面、いつも手前に出るミニパネル（端に吸い付く）
- アプリごとの音量: 取り込んでいる出力デバイスに音を出しているアプリの一覧、メーター、音量、ミュート。Windows の音量ミキサーと同じ設定を操作する
- ミキサー: マイクや VB-CABLE などの入力と、出力デバイスで鳴っている音（ループバック）を何本か混ぜて、選んだ出力へ流す。入力ごとに音量・ミュート・3 バンド EQ（100 Hz・1 kHz・8 kHz）・コンプ。デバイスどうしの時計のずれは、読み出す速さを少し変えて吸収する。Windows に新しいデバイスは作らない（ドライバの署名が要るため）ので、アプリの音を入れるには VB-CABLE などを通す
- 「LAN音声」ボタン: Mac 版と同じく、送る（宛先・名前・スイッチ）と受け取る（スイッチ・流れ・遅れ・音量）だけのかんたんな画面。送るのは「取り込む出力」で鳴っている音、受け取った音は既定の出力で鳴らす。UDP 6980 番はミキサーと共有する
- 音声の LAN 送受信（VBAN、ミキサー）: ミキサーで混ぜた音を、宛先の IP へ VBAN（VB-Audio の方式、圧縮なし 24 bit）で送る。LAN で届いている VBAN の流れは「入力を追加」に並び、入力として混ぜられる。VoiceMeeter の VBAN と互換。受け取りの遅れは「音楽（0.1 秒）」と「動画（0.03 秒）」から選ぶ。出力を「なし（LANに送るだけ）」にすると、この PC では鳴らさずに送る。UDP 6980 番を使うので、VoiceMeeter の VBAN を同じ PC で受信中だと受け取りは開けない
- LAN の共有: 同じ LAN の Hi-Res Hunter どうしで、解析結果（数値・円形グラフ・スペクトラム。音そのものは送らない）をやりとりする。「表示する音」で「このPC」かほかの PC を選ぶ。送るのは「解析を共有」がオンのとき。UDP マルチキャスト（239.255.77.77:47877）で、家の外とはつながらない。初めて開くと Windows のファイアウォールが許可を聞くので、「プライベート ネットワーク」を許可する
- 更新: 画面右下の「更新を確認」、または起動時に自動で確認。新しい版があると右上に更新ボタンが出る
- 設定は `%APPDATA%\HiResHunter\settings.json`

### 入手と公開

GitHub Actions の「Windows版」が、PR ごとにテストと 1 つの exe へのビルドをする。`windows/src/HiResHunter.App/HiResHunter.App.csproj` の `Version` を上げて main にマージすると、Releases に `HiResHunter.exe` と `HiResHunter.exe.json`（更新の確認用）を公開する。署名はないので、スマート アプリ コントロールがオンの PC では開けない。

### 開発

```sh
cd windows
dotnet test                     # 解析の計算のテスト
dotnet run --project src/HiResHunter.App
```

Windows 以外では音を取り込めない。画面を確かめるときは `HIRESHUNTER_DEMO=1` を付けて起動すると、作った音を流して解析する。

- `windows/src/HiResHunter.Core`: 解析（FFT、レベルとトゥルーピーク、ラウドネス、ステレオ、円形グラフの履歴、並び）と LAN の共有（`ShareProtocol.cs`・`LanShare.cs`）。OS に依存しない。Mac 版に入れるときもこの形に合わせる
- `windows/src/HiResHunter.App`: 取り込み（`Audio/LoopbackCapture.cs`）、解析スレッド（`Audio/AnalysisEngine.cs`）、画面（`Views/`）、更新（`Services/Updater.cs`）
- `windows/tests`: EBU の 1 kHz / -23 dBFS が -23 LUFS になるか、トゥルーピーク、FFT、取り込み形式の読み替えなど
