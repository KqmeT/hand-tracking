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

## PC連携（iPhoneアプリ → PC）

iPhoneアプリの「PC連携」ボタンから、PCへ手のデータを OSC で送れます。つなぎ方は2通りです。

### USBケーブル（おすすめ）

1. Windows では「Apple Devices」アプリ（Microsoft Store）か iTunes を入れておく（macOS は不要）
2. iPhone を USB で PC につなぎ、「このコンピュータを信頼」を許可
3. PC で中継ツールを起動: `python pc/usb_bridge.py`（Windows 用の `usb_bridge.exe` は GitHub Actions の「PC bridge」の成果物からダウンロードできます）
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
