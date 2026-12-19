# Hi-Res Hunter

Mac で再生中の音や音声ファイルを解析する、自分用のオーディオアナライザ。MusicScope の代わりを目指す。

- 対応: macOS 14.2 以降、Apple シリコン
- 言語: Swift / SwiftUI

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
