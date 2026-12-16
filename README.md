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
