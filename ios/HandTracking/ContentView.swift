import SwiftUI

private let handColors: [Color] = [Color(red: 0.18, green: 0.95, blue: 0.77), Color(red: 1, green: 0.36, blue: 0.54)]
private let tipIndices: Set<Int> = [4, 8, 12, 16, 20]

struct ContentView: View {
    @StateObject private var tracker = HandTracker()
    @AppStorage("streamEnabled") private var streamEnabled = false
    @AppStorage("streamHost") private var streamHost = ""
    @AppStorage("streamPort") private var streamPort = 9000
    @AppStorage("streamMode") private var streamModeRaw = StreamMode.osc.rawValue
    @AppStorage("streamTransport") private var streamTransportRaw = StreamTransport.usb.rawValue
    @AppStorage("swapSides") private var swapSides = false
    @State private var showSettings = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            CameraPreview(session: tracker.session)
                .ignoresSafeArea()
            GeometryReader { geo in
                Canvas { ctx, size in
                    for hand in tracker.hands {
                        let color = color(hand)
                        let pts = hand.points.map { $0.map { map($0, imageSize: tracker.imageSize, viewSize: size) } }
                        var path = Path()
                        for (a, b) in handConnections {
                            if let p = pts[a], let q = pts[b] { path.move(to: p); path.addLine(to: q) }
                        }
                        ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        for (k, p) in pts.enumerated() {
                            guard let p else { continue }
                            let r: CGFloat = tipIndices.contains(k) ? 7 : 4.5
                            ctx.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)),
                                     with: .color(tipIndices.contains(k) ? .white : color))
                        }
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .ignoresSafeArea()

            VStack {
                HStack {
                    Text("ハンドトラッキング").font(.headline.weight(.heavy))
                    Spacer()
                    Text("\(tracker.fps) fps").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, 12)

                HStack(spacing: 8) {
                    if tracker.hands.isEmpty {
                        tag("手が見つかりません", color: .gray)
                    }
                    ForEach(tracker.hands) { hand in
                        tag(label(hand), color: color(hand))
                    }
                    Spacer()
                }
                .padding(.horizontal, 12)

                Spacer()

                if let msg = tracker.errorMessage {
                    Text(msg).font(.callout).padding(12)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                        .padding(.horizontal, 12)
                }

                HStack(spacing: 8) {
                    Button {
                        tracker.flipCamera()
                    } label: {
                        Label("カメラ切替", systemImage: "arrow.triangle.2.circlepath.camera")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 50)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(handColors[0])
                    .foregroundStyle(.black)

                    Button {
                        showSettings = true
                    } label: {
                        Label(isSending ? "PCへ送信中" : "PC連携", systemImage: "desktopcomputer")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 50)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(isSending ? handColors[1] : Color(white: 0.25))
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }
        }
        .sheet(isPresented: $showSettings, onDismiss: applyStreaming) {
            StreamSettingsView(swapSides: $swapSides, enabled: $streamEnabled, transportRaw: $streamTransportRaw, host: $streamHost, port: $streamPort, modeRaw: $streamModeRaw)
        }
        .onAppear { tracker.start(); applyStreaming() }
        .onDisappear { tracker.stop() }
    }

    private var isSending: Bool {
        streamEnabled && (streamTransportRaw == StreamTransport.usb.rawValue || !streamHost.isEmpty)
    }

    private func applyStreaming() {
        tracker.setSwapSides(swapSides)
        let mode = StreamMode(rawValue: streamModeRaw) ?? .osc
        let transport = StreamTransport(rawValue: streamTransportRaw) ?? .usb
        tracker.setStreaming(enabled: streamEnabled, transport: transport, host: streamHost.trimmingCharacters(in: .whitespaces),
                             port: UInt16(clamping: streamPort), mode: mode)
    }

    /// Left hand and right hand always get their own color.
    private func color(_ hand: TrackedHand) -> Color {
        switch hand.isLeft {
        case .some(true): return handColors[0]
        case .some(false): return handColors[1]
        case .none: return .white
        }
    }

    private func label(_ hand: TrackedHand) -> String {
        switch hand.isLeft {
        case .some(true): return "左手"
        case .some(false): return "右手"
        case .none: return "手"
        }
    }

    private func tag(_ text: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 10, height: 10)
            Text(text).font(.footnote)
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(.ultraThinMaterial, in: Capsule())
    }

    /// Maps a normalized image point onto the view, matching the preview's aspect-fill crop.
    private func map(_ p: CGPoint, imageSize: CGSize, viewSize: CGSize) -> CGPoint {
        let scale = max(viewSize.width / imageSize.width, viewSize.height / imageSize.height)
        let w = imageSize.width * scale, h = imageSize.height * scale
        return CGPoint(x: p.x * w - (w - viewSize.width) / 2, y: p.y * h - (h - viewSize.height) / 2)
    }
}
