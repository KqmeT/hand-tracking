# ハンドトラッキング

スマホのカメラで手の骨格（21点・両手）をリアルタイムに追跡するアプリです。

## ブラウザ版（`docs/`）

- MediaPipe Hand Landmarker（`@mediapipe/tasks-vision` 1.2.3）を同梱しているので、外部CDNなしで動きます。
- GitHub Pages（`main` ブランチの `/docs`）で公開します。カメラを使うため https で開く必要があります。
- iPhoneの Safari で開き、共有ボタン →「ホーム画面に追加」でアプリのように起動できます。
- 映像は端末の中だけで処理され、外部には送信されません。

## iPhoneアプリ版（`ios/`）

- SwiftUI + AVFoundation + Apple の Vision フレームワーク（`VNDetectHumanHandPoseRequest`）で作っています。外部ライブラリは使っていません。
- 前後カメラの切り替え、両手の検出、左右の判定、fps表示に対応しています。
- iOS 16 以降。

### iPhone に入れるには

アプリを実機に入れるには、Mac と Xcode が必要です（Apple の仕組み上、スマホだけではインストールできません）。

1. Mac に Xcode と [XcodeGen](https://github.com/yonaskolb/XcodeGen) を入れる（`brew install xcodegen`）
2. `cd ios && xcodegen generate` で `HandTracking.xcodeproj` を作る
3. Xcode で開き、Signing & Capabilities で自分の Apple ID のチームを選ぶ（現在はチーム 8C2S5GYYQZ・バンドルID `local.hand.tracking` に設定済み）
4. iPhone をケーブルでつなぎ、実行する

TestFlight で配布する場合は Apple Developer Program（有料）への登録が必要です。

`ios/` を変更すると、GitHub Actions がシミュレータ向けにビルドできるかを自動で確認します。

## デスクトップアプリ HandLink（Windows / Mac）

iPhone から届いた手のデータを受け取り、SteamVR（Virtual Motion Tracker 経由）と Unreal Engine（OSC）へ送るアプリです（`pc/hand_link.py`）。

- 受け取り: **USBケーブル**（おすすめ）と **Wi-Fi**（UDP 9100 番）を同時に待ち受けます
- 画面: 接続の状態、受信回数、両手の骨格、指の曲がり・ピンチの強さを表示
- SteamVR: 手の位置の調整（距離・動く幅・高さ）、なめらかさ、手の大きさからの奥行き推定、親指と人差し指のピンチでトリガー、左右の入れ替え
- UE: 届いた OSC をそのまま 9000 番へ転送
- 設定は自動で保存されます（Windows: `%APPDATA%\HandLink`、Mac: `~/Library/Application Support/HandLink`）

### インストール

GitHub の Actions →「HandLink desktop app」→ 最新の実行 → Artifacts からインストーラーを取れます（`desktop-v0.2.0` のようなタグを付けると Releases にも載ります）。

- **Windows**: `HandLink-Setup-Windows.exe` をダブルクリック → 画面の指示どおり進めるとインストールされ、スタートメニュー（とデスクトップ）に HandLink ができます。管理者権限は不要です。署名していないので、初回は SmartScreen の「詳細情報」→「実行」を押してください。アンインストールは「設定 → アプリ」から。
- **Mac**: `HandLink-Setup-Mac-AppleSilicon.pkg`（M1 以降）か `HandLink-Setup-Mac-Intel.pkg` をダブルクリック → インストーラーが開き「アプリケーション」に HandLink が入ります。署名していないので、初回に「開けません」と出たら「システム設定 → プライバシーとセキュリティ」の下の方にある「このまま開く」を押してから、もう一度ダブルクリックしてください。

Python で直接動かす場合: `python pc/hand_link.py`（標準ライブラリだけで動きます。Linux では `python3-tk` が必要）

### 使い方

1. Windows では「Apple Devices」アプリ（Microsoft Store）か iTunes を入れておく（USB を使う場合。Mac は不要）
2. Windows PC に [Virtual Motion Tracker](https://github.com/gpsnmeajp/VirtualMotionTracker) を入れ、SteamVR を起動
3. HandLink を起動し、iPhone を USB でつなぐ（Wi-Fi の場合は画面に出る IP とポート 9100 を iPhone に入れる）
4. iPhone アプリの「PC連携」で送信先を **「OSC（UE など）」** にして送信をオン
5. HandLink に「受信中」と出て、SteamVR に左右のコントローラー（Index 互換）が現れ指が動きます

送信先を「SteamVR（VMT）」にしても動きますが、そのときは iPhone 側で作った動きをそのまま渡すので、HandLink の調整は効きません。

### Mac について

Valve は 2020 年に SteamVR の macOS 対応を終了しており、Mac では SteamVR 自体が動きません。Mac 版 HandLink は次の用途で使えます。

- iPhone を Mac に USB でつなぎ、SteamVR が動いている **Windows PC の IP** を「送り先」に入れて送る
- Mac 上の Unreal Engine などへ OSC で送る

## PC連携（iPhoneアプリ → PC）

iPhoneアプリの「PC連携」ボタンから、PCへ手のデータを OSC で送れます。つなぎ方は2通りです。

### USBケーブル（おすすめ）

1. Windows では「Apple Devices」アプリ（Microsoft Store）か iTunes を入れておく（macOS は不要）
2. iPhone を USB で PC につなぎ、「このコンピュータを信頼」を許可
3. PC で HandLink を起動（画面なしの中継ツール `python pc/usb_bridge.py` も使えます。`usb_bridge.exe` は HandLink の Windows 版 zip に入っています）
4. アプリの「PC連携」で「USBケーブル」を選び、「PCへ送信する」をオン

中継ツールは届いたデータを PC 内の 9000 番（OSC / UE 用）と 39570 番（VMT / SteamVR 用）へ自動で振り分けます。

### Wi-Fi

PCのIPアドレスとポートを入れて「PCへ送信する」をオンにしてください。初回は「ローカルネットワーク」の許可を求められます。

### OSC（Unreal Engine など）・既定ポート 9000

| アドレス | 中身 |
|---|---|
| `/hand/left/landmarks`, `/hand/right/landmarks` | 21点 × (x, y, z) = 63個の float。x, y は画像左上を原点とした 0〜1、z は現在 0 |
| `/hand/<left/right>/curl` | 指の曲がり具合 5個（親指〜小指、0 = 伸ばす、1 = 曲げる） |
| `/hand/<left/right>/present` | 見えている間 1、見失ったとき 0 を1回 |

- 点の順番は MediaPipe と同じ（0 手首、1〜4 親指、5〜8 人差し指、9〜12 中指、13〜16 薬指、17〜20 小指）
- UE では Plugins の **OSC** を有効にし、Blueprint で `Create OSC Server`（ポート 9000）→ `On OSC Message Received` で受け取れます
- 受信できているかは `python pc/osc_monitor.py 9000` で確認できます

### SteamVR（Virtual Motion Tracker）・既定ポート 39570

1. PC に [Virtual Motion Tracker](https://github.com/gpsnmeajp/VirtualMotionTracker) を入れて SteamVR を起動
2. アプリで送信先を「SteamVR（VMT）」にする
3. 左手は VMT の index 1（左コントローラー・Index 互換）、右手は index 2 として現れ、指の曲げ伸ばしが反映されます

奥行きはまだ推定していないので、手の位置はヘッドセットの前 40cm の平面に追従する簡易版です。
